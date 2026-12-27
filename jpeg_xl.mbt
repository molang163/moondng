// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.
// JPEG XL uses a local fork of suica/jxl 0.1.1 (MIT). See NOTICE.

///|
// DNG 1.7.1 pp. 97–98. These are optional hints about the encoder, not
// instructions to apply another transform or change the sample precision.
fn Ifd::jxl_parameters(
  self : Ifd,
  compression : Int32,
  issues : Array[CompatibilityIssue],
) -> (Double?, Int32?, Int32?) {
  guard compression == 52546 else { return (None, None, None) }
  let distance = annotation(issues, "JXLDistance", None, () => {
    guard self.entries.contains(52553) else { return None }
    let (_, _, pos) = self.field(52553, [11], count=1)
    let d = Float::reinterpret_from_int(self.file.word(pos)).to_double()
    guard d.is_finite() && d >= 0.0 else {
      raise Invalid("invalid JXLDistance")
    }
    Some(d)
  })
  fn hint(tag : Int32, name : String, limit : Int32) -> Int32? {
    annotation(issues, name, None, () => {
      guard self.entries.contains(tag) else { return None }
      let n = self.ints(tag, 1, types=[4])[0]
      guard n >= 1 && n <= limit else { raise Invalid("invalid \{name}") }
      Some(n)
    })
  }
  (distance, hint(52554, "JXLEffort", 9), hint(52555, "JXLDecodeSpeed", 4))
}

///|
// ISO/IEC 18181-2. Pass just the codestream to the decoder. A DNG block
// must be self-contained: the streaming reader would otherwise accept a
// missing final box or consume metadata belonging to another TIFF block.
fn jxl_codestream(
  block : BytesView,
  padded? : Ref[Bool],
) -> BytesView raise DngError {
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
    // Only a bounded, complete box can end before TIFF alignment bytes.
    // A raw codestream or a size-zero box still owns every remaining byte.
    if (single is Some(_) || last) && block[pos:].iter().all(b => b == 0) {
      if padded is Some(flag) {
        flag.val = true
      }
      break
    }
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
  sample_format~ : Int32 = 1,
  padded? : Ref[Bool],
) -> Int32 raise DngError {
  let stream = jxl_codestream(block, padded?)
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
  guard !m.have_animation && m.num_extra == 0 else {
    raise Unsupported("JPEG XL animation or extra channel")
  }
  guard (planes == 1 && m.grayscale()) ||
    (planes == 3 && m.colour_encoding.colour_space() == Rgb) else {
    raise Invalid("JPEG XL channels disagree with SamplesPerPixel")
  }
  let depth = match m.bit_depth {
    IntegerSample(bits_per_sample=depth) => {
      guard sample_format == 1 else {
        raise Invalid("JPEG XL sample type disagrees with SampleFormat")
      }
      // Some cameras put right-aligned N-bit integers in a 16-bit codestream.
      // Do not rescale: check the actual values before returning the image.
      guard depth == bits || (depth == 16 && bits >= 9 && bits < 16) else {
        raise Invalid("JPEG XL precision disagrees with BitsPerSample")
      }
      depth
    }
    FloatSample(bits_per_sample=16, exp_bits=5) => {
      guard sample_format == 3 && bits == 16 else {
        raise Invalid(
          "JPEG XL half disagrees with SampleFormat or BitsPerSample",
        )
      }
      16
    }
    FloatSample(..) => raise Unsupported("JPEG XL float requires IEEE binary16")
  }
  if m.colour_encoding.want_icc() {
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
  if m.have_preview {
    let start = @frame.first_frame_offset(bs, header, remaining) catch {
      _ => raise Invalid("invalid or truncated JPEG XL preview")
    }
    remaining -= start
    reader = @bitstream.Bitstream::new_range(
      stream.data(),
      stream.start_offset() + start,
      remaining,
    )
  }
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
// Fold the scale into the matrix and consume the mixed LMS values directly.
// Requesting display RGB would clip intermediate wide-gamut samples and
// tone-map targets above 255.
// For monochrome, use the Y row of the RGB-to-XYZ transform.
fn jxl_xyb(
  m : @image.ImageMetadata,
  enc : @image.EnumColourEncoding,
) -> FixedArray[Float] {
  let oim = m.opsin_inverse_matrix
  let scale : Float = 255.0 / m.tone_mapping.intensity_target
  if m.use_fused_xyb() {
    return @color.opsin_to_linear(enc, oim.inv_mat, scale)
  }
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
  if enc.colour_space == Grey {
    @color.matmul3(FixedArray::makei(9, i => xyz[3 + i % 3]), opsin)
  } else if enc.white_point == D65 && enc.primaries == Srgb {
    opsin
  } else {
    let from_xyz = @color.xyz_to_primaries_mat(enc.primaries, enc.white_point)
    @color.matmul3(@color.matmul3(from_xyz, xyz), opsin)
  }
}

///|
// The same truncating instruction as Double::to_int in core. This call
// follows a [0, 1) check and a scale of at most 65535. No NaN, infinity
// or out-of-range value reaches it.
fn jxl_truncate_code(v : Double) -> Int32 = "%f64_to_i32"

///|
// Keep double precision here. Multiplying by the scale in binary32 can
// round a value up to a half-integer before the actual code rounding.
// Unsigned binary32 bits below 1.0 select [0, 1) in one comparison.
// Return -1 for non-finite input so RGB can check all three codes together.
#inline
fn jxl_code(v : Float, scale : Double) -> Int32 {
  if v.reinterpret_as_uint() < 0x3f800000U {
    jxl_truncate_code(v.to_double() * scale + 0.5)
  } else {
    jxl_clipped_code(v, scale)
  }
}

///|
#inline(never)
fn jxl_clipped_code(v : Float, scale : Double) -> Int32 {
  if !v.is_finite() {
    -1
  } else if v <= 0.0 {
    0
  } else {
    scale.to_int()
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
  if enc.tf == Pq {
    // Use the same piecewise approximation as libjxl. At 1000 nits
    // the exact ST 2084 curve can differ by seven codes near the join.
    for c in 0..<planes {
      @color.linear_to_pq(buf[c], Float::from_double(target), len=count)
    }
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
      // Negative reconstruction residuals survive in floating-point DNG.
      // sRGB uses the signed curve. BT.709 keeps its linear toe.
      let x = buf[c][i].to_double()
      if x == 0.0 {
        continue
      }
      let value = match enc.tf {
        Srgb => if x < 0 { -srgb_transfer(-x) } else { srgb_transfer(x) }
        Bt709 =>
          if x < 0.018 {
            4.5 * x
          } else {
            1.099 * @math.pow(x, 0.45) - 0.099
          }
        // libjxl's gamma stage clips reconstruction noise before raising
        // it to a fractional power, also for DCI's fixed exponent.
        Dci | Gamma(..) if x <= 1.0e-5 => 0.0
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
    InvalidFloat => Invalid("non-finite JPEG XL sample")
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
  let out = make_samples(width * height * planes)
  decode_jxl_into(block, width, height, planes, Integer(out, 1 << bits))
  out
}

///|
fn decode_jxl_float(
  block : BytesView,
  width : Int32,
  height : Int32,
  planes : Int32,
) -> FixedArray[Float] raise DngError {
  let out = FixedArray::make(width * height * planes, 0.0F)
  decode_jxl_into(block, width, height, planes, Floating(out))
  out
}

///|
priv enum JxlOutput {
  Integer(Samples, Int32)
  Floating(FixedArray[Float])
}

///|
fn decode_jxl_into(
  block : BytesView,
  width : Int32,
  height : Int32,
  planes : Int32,
  output : JxlOutput,
) -> Unit raise DngError {
  let input = jxl_codestream(block)
  let image = @jxl.JxlImage::builder()
    .alloc_tracker(@grid.AllocTracker::with_limit(1_073_741_824L))
    .read(input.to_owned(), apply_orientation=false) catch {
      e => raise jxl_error(e)
    }
  guard image.is_loading_done() &&
    image.num_loaded_keyframes() == 1 &&
    image.frame_by_keyframe(0) is Some(indexed) else {
    raise Invalid("incomplete JPEG XL image")
  }
  let m = image.image_header().metadata
  let frame = indexed.header()
  let transforms = if m.xyb_encoded {
    let enc = match m.colour_encoding {
      Enum(enc) => enc
      IccProfile(space) => {
        // In XYB the ICC describes the original input. Adobe DNG SDK and
        // libjxl return linear sRGB (linear gray for monochrome) by default.
        // Applying the input profile here would change the stage 1 samples.
        guard image.original_icc() is Some(profile) else {
          raise Invalid("missing JPEG XL ICC profile")
        }
        ignore(icc_tags(profile[:]))
        let signature = if space == Grey { b"GRAY" } else { b"RGB " }
        guard profile[16:20] == signature[:] else {
          raise Invalid("JPEG XL channels disagree with ICC profile")
        }
        {
          ..@image.EnumColourEncoding::srgb_linear(Relative),
          colour_space: space,
        }
      }
    }
    guard enc.tf != Unknown else {
      raise Unsupported("unknown JPEG XL transfer function")
    }
    image.request_color_encoding(@image.EnumColourEncoding::xyb(Perceptual))
    Some(
      (
        @color.XybBias::new(m.opsin_inverse_matrix.opsin_bias),
        jxl_xyb(m, enc),
        enc,
      ),
    )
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
  let render = image.render_frame(0) catch { e => raise jxl_error(e) }
  let stream = render.stream()
  let channels = stream.channels()
  guard stream.width() == width &&
    stream.height() == height &&
    (
      (!m.xyb_encoded && channels == planes) ||
      (channels == 3 && (m.xyb_encoded || frame.encoding == VarDct))
    ) else {
    raise Invalid("unexpected JPEG XL output layout")
  }
  let pixels = width * height
  let max_code = (1 << m.bit_depth.bits_per_sample()) - 1
  let grids = stream.dense_grids()
  if grids is Some(ch) &&
    transforms is None &&
    output is Integer(out, limit) &&
    m.bit_depth is IntegerSample(bits_per_sample=depth) &&
    depth <= 16 &&
    ch.iter().all(g => g is I32(_)) {
    // Normalising a <=16-bit code to binary32 and rounding back is exact.
    // Preserve clipping to the codestream range and the separate TIFF check.
    for c in 0..<planes {
      guard ch[c] is I32(grid) else { abort("expected integer channel") }
      let src = grid.buf()
      for i in 0..<pixels {
        let code = src[i].clamp(min=0, max=max_code)
        guard code < limit else {
          raise Invalid("JPEG XL sample exceeds BitsPerSample range")
        }
        out[i * planes + c] = code.to_uint16()
      }
    }
    return
  }
  // XYB transforms are pointwise and consume this render. Run them in the
  // decoder's own planes and interleave just once, into the DNG block.
  let direct = if grids is Some(ch) && ch.iter().all(g => g is F32(_)) {
    Some(ch.map(g => g.float().buf()))
  } else {
    None
  }
  let chunk = if direct is Some(_) { pixels } else { pixels.min(4096) }
  let buf = match direct {
    Some(buf) => buf
    None => Array::makei(channels, _ => FixedArray::make(chunk, 0.0F))
  }
  let tmp = FixedArray::make(
    if direct is None {
      chunk * channels
    } else {
      0
    },
    0.0F,
  )
  let mut pos = 0
  while pos < pixels {
    let count = chunk.min(pixels - pos)
    if direct is None {
      guard stream.write_to_buffer_f32(tmp) == count * channels else {
        raise Invalid("short JPEG XL output")
      }
      for c in 0..<channels {
        let dst = buf[c]
        for i in 0..<count {
          dst[i] = tmp[i * channels + c]
        }
      }
    }
    if transforms is Some((bias, matrix, enc)) {
      let x = buf[0]
      let y = buf[1]
      let b = buf[2]
      // Keep the matrix in locals across the whole block. Linear RGB needs
      // no transfer curve, so write its three codes directly to the DNG.
      let rl = matrix[0]
      let rm = matrix[1]
      let rs = matrix[2]
      let gl = matrix[3]
      let gm = matrix[4]
      let gs = matrix[5]
      let bl = matrix[6]
      let bm = matrix[7]
      let bs = matrix[8]
      let fused = m.use_fused_xyb()
      let pack = enc.tf == Linear && planes == 3 && output is Integer(_, _)
      let scale = max_code.to_double()
      for i in 0..<count {
        let @color.MixedLms(l, m, s) = bias.mixed_lms(x[i], y[i], b[i])
        if fused {
          x[i] = @color.mul_add_f32(rs, s, @color.mul_add_f32(rm, m, rl * l))
          y[i] = @color.mul_add_f32(gs, s, @color.mul_add_f32(gm, m, gl * l))
          b[i] = @color.mul_add_f32(bs, s, @color.mul_add_f32(bm, m, bl * l))
          continue
        }
        let red = rl * l + rm * m + rs * s
        let green = gl * l + gm * m + gs * s
        let blue = bl * l + bm * m + bs * s
        if pack && output is Integer(out, limit) {
          let r = jxl_code(red, scale)
          let g = jxl_code(green, scale)
          let blue_code = jxl_code(blue, scale)
          // limit is a power of two.
          let combined = r | g | blue_code
          guard combined >= 0 else {
            raise Invalid("non-finite JPEG XL sample")
          }
          guard combined < limit else {
            raise Invalid("JPEG XL sample exceeds BitsPerSample range")
          }
          let j = (pos + i) * 3
          out[j] = r.to_uint16()
          out[j + 1] = g.to_uint16()
          out[j + 2] = blue_code.to_uint16()
        } else {
          x[i] = red
          y[i] = green
          b[i] = blue
        }
      }
      if pack {
        pos += count
        continue
      }
      jxl_transfer(
        buf,
        count,
        enc,
        m.tone_mapping.intensity_target.to_double(),
        planes,
      )
    }
    // A grey VarDCT render may contain three channels. Keep the first.
    for c in 0..<planes {
      let src = buf[c]
      let base = pos * planes + c
      match output {
        Floating(out) =>
          for i in 0..<count {
            let v = src[i]
            guard v.is_finite() else {
              raise Invalid("non-finite JPEG XL sample")
            }
            out[base + i * planes] = v
          }
        Integer(out, limit) => {
          let scale = max_code.to_double()
          for i in 0..<count {
            let code = jxl_code(src[i], scale)
            guard code >= 0 else { raise Invalid("non-finite JPEG XL sample") }
            guard code < limit else {
              raise Invalid("JPEG XL sample exceeds BitsPerSample range")
            }
            out[base + i * planes] = code.to_uint16()
          }
        }
      }
    }
    pos += count
  }
}
