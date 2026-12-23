// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.
// JPEG XL bitstream decoding uses suica/jxl (MIT). See NOTICE.

///|
// DNG 1.7.1 pp. 97–98. These are optional hints about the encoder, not
// instructions to apply another transform or change the sample precision.
fn Ifd::jxl_parameters(self : Ifd) -> (Double?, Int32?, Int32?) raise DngError {
  let distance = if self.entries.contains(52553) {
    let (_, _, pos) = self.field(52553, [11], count=1)
    let d = Float::reinterpret_from_int(self.file.word(pos)).to_double()
    guard d.is_finite() && d >= 0.0 else {
      raise Invalid("invalid JXLDistance")
    }
    Some(d)
  } else {
    None
  }
  fn hint(tag : Int32, name : String, limit : Int32) -> Int32? raise DngError {
    if !self.entries.contains(tag) {
      return None
    }
    let n = self.ints(tag, 1, types=[4])[0]
    guard n >= 1 && n <= limit else { raise Invalid("invalid \{name}") }
    Some(n)
  }
  (distance, hint(52554, "JXLEffort", 9), hint(52555, "JXLDecodeSpeed", 4))
}

///|
// ISO/IEC 18181-2. Pass just the codestream to the decoder. A DNG block
// must be self-contained: the streaming reader would otherwise accept a
// missing final box or consume metadata belonging to another TIFF block.
fn jxl_codestream(block : BytesView) -> BytesView raise DngError {
  if block.length() >= 2 && block[:2] == @container.codestream_sig {
    return block
  }
  guard block.length() >= 12 && block[:12] == @container.container_sig else {
    raise Invalid("bad JPEG XL signature")
  }
  let mut pos = 12
  let mut single : BytesView? = None
  let mut part = 0
  let mut last = false
  let fragments = @buffer.Buffer()
  while pos < block.length() {
    let parsed = @container.ContainerBoxHeader::parse(block[pos:]) catch {
      _ => raise Invalid("bad JPEG XL box header")
    }
    guard parsed is Done(header~, header_size~) else {
      raise Invalid("truncated JPEG XL box header")
    }
    let ty = header.ty.bytes()
    guard (pos == 12) == (ty == b"ftyp") && ty != b"JXL " else {
      raise Invalid("misplaced JPEG XL signature or file type")
    }
    pos += header_size
    let left = (block.length() - pos).to_uint64()
    let size = header.box_size.unwrap_or(left)
    guard size <= left else { raise Invalid("JPEG XL box outside block") }
    let payload = block[pos:pos + size.to_int()]
    pos += size.to_int()
    if ty == b"ftyp" {
      guard payload.length() >= 12 &&
        payload.length() % 4 == 0 &&
        payload[:4] == b"jxl " else {
        raise Invalid("invalid JPEG XL file type")
      }
    } else if ty == b"jxlc" {
      guard single is None && part == 0 else {
        raise Invalid("multiple JPEG XL codestreams")
      }
      single = Some(payload)
    } else if ty == b"jxlp" {
      guard !last && single is None && payload.length() >= 4 else {
        raise Invalid("invalid partial JPEG XL codestream")
      }
      let index = Tiff::{ data: payload.data(), le: false, }.word(
        payload.start_offset(),
      )
      guard (index & 0x7fffffff) == part else {
        raise Invalid("out-of-order JPEG XL fragment")
      }
      last = index < 0
      part += 1
      fragments.write_bytesview(payload[4:])
    }
  }
  if single is Some(stream) {
    return stream
  }
  guard last else { raise Invalid("incomplete JPEG XL container") }
  fragments.to_bytes()[:]
}

///|
// Validate every block before allocating the complete DNG image. A valid
// header alone is insufficient: a streaming decoder can show partial data.
fn check_jxl(
  block : BytesView,
  width : Int32,
  height : Int32,
  bits : Int32,
  planes : Int32,
) -> Int32 raise DngError {
  let stream = jxl_codestream(block)
  let bs = @bitstream.Bitstream::new_range(
    stream.data(),
    stream.start_offset(),
    stream.length(),
  )
  let header = @image.ImageHeader::parse(bs) catch {
    _ => raise Invalid("invalid JPEG XL image header")
  }
  let m = header.metadata
  guard header.size.width == width && header.size.height == height else {
    raise Invalid("JPEG XL dimensions disagree with TIFF block")
  }
  guard !m.have_animation &&
    !m.have_preview &&
    m.num_extra == 0 &&
    m.orientation == 1 else {
    raise Unsupported(
      "JPEG XL animation, preview, extra channel or orientation",
    )
  }
  guard (planes == 1 && m.grayscale()) ||
    (planes == 3 && m.colour_encoding.colour_space() == Rgb) else {
    raise Invalid("JPEG XL channels disagree with SamplesPerPixel")
  }
  guard m.bit_depth is IntegerSample(bits_per_sample=depth) else {
    raise Unsupported("floating-point JPEG XL")
  }
  // Some cameras put right-aligned N-bit integers in a 16-bit codestream.
  // Do not rescale: check the actual values before returning the image.
  guard depth == bits || (depth == 16 && bits >= 9 && bits < 16) else {
    raise Invalid("JPEG XL precision disagrees with BitsPerSample")
  }
  if m.colour_encoding.want_icc() {
    guard !m.xyb_encoded else {
      raise Unsupported("JPEG XL XYB with ICC profile")
    }
    ignore(@color.read_icc(bs)) catch {
      _ => raise Invalid("invalid JPEG XL ICC data")
    }
  } else if m.xyb_encoded && m.colour_encoding is Enum(enc) {
    match enc.tf {
      Unknown => raise Unsupported("unknown JPEG XL transfer function")
      Gamma(g~, inverted~) if g <= 0 || (inverted && g > 10000000) =>
        raise Invalid("invalid JPEG XL gamma")
      _ => ()
    }
  }
  // A still may have low-frequency helpers or reference-only patches.
  // Only one frame is displayed. Check every helper's geometry and TOC,
  // and don't let the decoder follow a missing low-frequency reference.
  let mut lf_levels = 0
  let mut reader = bs
  let mut remaining = stream.length()
  while true {
    let frame = try {
      reader.zero_pad_to_byte()
      @frame.FrameHeader::parse(reader, header)
    } catch {
      _ => raise Invalid("invalid JPEG XL frame header")
    }
    guard frame.width > 0 &&
      frame.height > 0 &&
      frame.width <= 100_000 &&
      frame.height <= 100_000 &&
      frame.width <= 100_000_000 / frame.height else {
      raise Unsupported("JPEG XL frame outside size limits")
    }
    guard frame.is_keyframe() == frame.is_last &&
      (
        !frame.is_last ||
        (
          frame.x0 == 0 &&
          frame.y0 == 0 &&
          frame.width == width &&
          frame.height == height
        )
      ) else {
      raise Unsupported("expected one complete JPEG XL frame per block")
    }
    if frame.flags.use_lf_frame() && (lf_levels & (1 << frame.lf_level)) == 0 {
      raise Invalid("missing JPEG XL low-frequency frame")
    }
    if frame.lf_level > 0 {
      lf_levels = lf_levels | (1 << (frame.lf_level - 1))
    }
    let toc = @frame.Toc::parse(reader, frame) catch {
      _ => raise Invalid("invalid JPEG XL table of contents")
    }
    remaining -= reader.num_read_bits() / 8
    for group in toc.iter_bitstream_order() {
      guard group.size >= 0 && group.size <= remaining else {
        raise Invalid("truncated JPEG XL frame data")
      }
      remaining -= group.size
    }
    if frame.is_last {
      break
    }
    reader = @bitstream.Bitstream::new_range(
      stream.data(),
      stream.start_offset() + stream.length() - remaining,
      remaining,
    )
  }
  guard remaining == 0 else { raise Invalid("trailing JPEG XL frame data") }
  depth
}

///|
// ISO/IEC 18181-1:2024, L.2.2 (inverse XYB). For mixed LMS after
// the inverse nonlinearity, the linear result in the source primaries is
//   M_XYZ_to_source * adaptation * M_sRGB_to_XYZ * M_opsin^-1 * (255 / target).
// Fold this into the inverse matrix. The public XYB primitive at target 255
// then contributes a scale of one. Requesting display RGB directly would
// both clip intermediate wide-gamut samples and tone-map targets above 255.
// For monochrome, use the Y row of the RGB-to-XYZ transform.
fn jxl_xyb(
  m : @image.ImageMetadata,
  enc : @image.EnumColourEncoding,
) -> @color.ColorTransform raise DngError {
  let oim = m.opsin_inverse_matrix
  let scale : Float = 255.0 / m.tone_mapping.intensity_target
  let opsin = FixedArray::makei(9, i => oim.inv_mat[i / 3][i % 3] * scale)
  let mut xyz = @color.primaries_to_xyz_mat(
    @image.Primaries::Srgb,
    @image.WhitePoint::D65,
  )
  // Undo the encoding's adaptation to D65 even for Absolute intent.
  // Rendering intent applies to a subsequent profile conversion.
  if enc.white_point != D65 {
    xyz = @color.matmul3(
      @color.adapt_mat(@image.WhitePoint::D65, enc.white_point),
      xyz,
    )
  }
  let matrix = if enc.colour_space == Grey {
    @color.matmul3(FixedArray::makei(9, i => xyz[3 + i % 3]), opsin)
  } else if enc.white_point == D65 && enc.primaries == Srgb {
    opsin
  } else {
    let from_xyz = @color.xyz_to_primaries_mat(enc.primaries, enc.white_point)
    @color.matmul3(@color.matmul3(from_xyz, xyz), opsin)
  }
  let inv_mat = FixedArray::makei(3, r => {
    FixedArray::makei(3, c => matrix[3 * r + c])
  })
  let unit = { ..m.tone_mapping, intensity_target: 255.0, }
  @color.ColorTransform::xyb_to_enum(
    enc.rendering_intent,
    @image.EnumColourEncoding::srgb_linear(enc.rendering_intent),
    { ..oim, inv_mat, all_default: false, },
    unit,
  ) catch {
    _ => raise Unsupported("JPEG XL inverse XYB transform")
  }
}

///|
// Restore only the declared transfer function. Keep the standard curves
// here: display-oriented approximations can shift 16-bit sRGB codes.
// ITU-R BT.2100-3 Tables 4 and 5, Note 5i. The XYB inverse has already
// normalized display light by the source intensity target.
fn jxl_transfer(
  buf : Array[FixedArray[Float]],
  count : Int32,
  enc : @image.EnumColourEncoding,
  target : Double,
  planes : Int32,
) -> Unit raise DngError {
  if enc.tf == Linear {
    return
  }
  if enc.tf == Hlg {
    let y = @color.primaries_to_xyz_mat(enc.primaries, enc.white_point)
    let gamma = 1.2 * @math.pow(1.111, @math.log2(target / 1000.0))
    let exponent = 1.0 / gamma - 1.0
    for i in 0..<count {
      let luma = if planes == 1 {
        buf[0][i]
      } else {
        y[3] * buf[0][i] + y[4] * buf[1][i] + y[5] * buf[2][i]
      }
      // Black has no inverse power factor. Negative reconstruction
      // residuals must not feed a fractional power either.
      let scale = if luma > 0 {
        Float::from_double(@math.pow(luma.to_double(), exponent))
      } else {
        0.0
      }
      for c in 0..<planes {
        buf[c][i] *= scale
      }
    }
    for c in 0..<planes {
      @color.linear_to_hlg(buf[c], len=count)
    }
    return
  }
  for c in 0..<planes {
    for i in 0..<count {
      let x = buf[c][i].to_double()
      if x <= 0.0 {
        continue
      }
      let value = match enc.tf {
        Srgb => srgb_transfer(x)
        Pq => {
          let p = @math.pow(x * target / 10000.0, 2610.0 / 16384.0)
          @math.pow(
            (3424.0 + 2413.0 * 32.0 * p) / (4096.0 + 2392.0 * 32.0 * p),
            2523.0 / 32.0,
          )
        }
        Bt709 =>
          if x < 0.018 {
            4.5 * x
          } else {
            1.099 * @math.pow(x, 0.45) - 0.099
          }
        Dci => @math.pow(x, 1.0 / 2.6)
        Gamma(g~, inverted~) => {
          let g = g.to_double() / 1.0e7
          @math.pow(x, if inverted { g } else { 1.0 / g })
        }
        _ => raise Unsupported("JPEG XL transfer function")
      }
      buf[c][i] = Float::from_double(value)
    }
  }
}

///|
fn jxl_error(err : @bitstream.JxlError) -> DngError {
  match err {
    OutOfMemory(_) => Unsupported("JPEG XL decoder memory limit exceeded")
    NotSupported(reason) => Unsupported("JPEG XL: \{reason}")
    _ => Invalid("invalid or incomplete JPEG XL data")
  }
}

///|
fn decode_jxl(
  block : BytesView,
  width : Int32,
  height : Int32,
  bits : Int32,
  planes : Int32,
) -> Samples raise DngError {
  let input = jxl_codestream(block)
  let image = @jxl.JxlImage::builder()
    .alloc_tracker(@grid.AllocTracker::with_limit(1_073_741_824L))
    .read(input.to_owned()) catch {
      e => raise jxl_error(e)
    }
  guard image.is_loading_done() && image.num_loaded_keyframes() == 1 else {
    raise Invalid("incomplete JPEG XL image")
  }
  let m = image.image_header().metadata
  let transforms = if m.xyb_encoded {
    guard m.colour_encoding is Enum(enc) && enc.tf != Unknown else {
      raise Unsupported("JPEG XL XYB requires an explicit color encoding")
    }
    image.request_color_encoding(@image.EnumColourEncoding::xyb(Perceptual))
    Some((jxl_xyb(m, enc), enc))
  } else {
    // Identical input and output profiles bypass color management entirely.
    match m.colour_encoding {
      Enum(enc) => image.request_color_encoding(enc)
      IccProfile(_) => {
        guard image.original_icc() is Some(profile) else {
          raise Invalid("missing JPEG XL ICC profile")
        }
        image.request_icc(profile) catch {
          e => raise jxl_error(e)
        }
      }
    }
    None
  }
  let stream = image.render_frame(0).stream() catch { e => raise jxl_error(e) }
  let channels = if m.xyb_encoded { 3 } else { planes }
  guard stream.width() == width &&
    stream.height() == height &&
    stream.channels() == channels else {
    raise Invalid("unexpected JPEG XL output layout")
  }
  let pixels = width * height
  let out = make_samples(pixels * planes)
  let max_code = ((1 << m.bit_depth.bits_per_sample()) - 1).to_double()
  let limit = 1 << bits
  // Keep scratch space bounded even for a full-resolution single strip.
  let chunk = pixels.min(4096)
  let tmp : FixedArray[Float] = FixedArray::make(chunk * channels, 0)
  let buf : Array[FixedArray[Float]] = if m.xyb_encoded {
    Array::makei(3, _ => FixedArray::make(chunk, 0))
  } else {
    []
  }
  let mut pos = 0
  while pos < pixels {
    let n = stream.write_to_buffer_f32(tmp)
    guard n == chunk.min(pixels - pos) * channels else {
      raise Invalid("short JPEG XL output")
    }
    let count = n / channels
    if transforms is Some((inverse, enc)) {
      for i in 0..<count {
        buf[0][i] = tmp[3 * i]
        buf[1][i] = tmp[3 * i + 1]
        buf[2][i] = tmp[3 * i + 2]
      }
      ignore(inverse.run(buf, len=count)) catch {
        e => raise jxl_error(e)
      }
      jxl_transfer(
        buf,
        count,
        enc,
        m.tone_mapping.intensity_target.to_double(),
        planes,
      )
      for i in 0..<count {
        for c in 0..<planes {
          tmp[planes * i + c] = buf[c][i]
        }
      }
    }
    for i in 0..<(count * planes) {
      let v = tmp[i].to_double()
      guard v.is_finite() else { raise Invalid("non-finite JPEG XL sample") }
      let code = (v.clamp(min=0.0, max=1.0) * max_code + 0.5).to_int()
      guard code < limit else {
        raise Invalid("JPEG XL sample exceeds BitsPerSample range")
      }
      out[pos * planes + i] = code.to_uint16()
    }
    pos += count
  }
  out
}
