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
  lossy? : Ref[Bool],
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
  for ec in m.ec_info {
    if ec.ty is NonOptional {
      raise Unsupported("unsupported JPEG XL extra channel")
    }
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
      // A 16-bit stream can hold right-aligned TIFF codes. In the reverse
      // direction the SDK requests full-range uint16 samples from libjxl.
      guard depth == bits ||
        (depth == 16 && bits >= 9 && bits < 16) ||
        (bits == 16 && depth >= 9 && depth < 16) else {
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
  // TIFF describes the canvas. Individual frames can cover just a part of it
  // or extend past its edges. Check every frame and its TOC before rendering.
  let mut lf_levels = 0
  let mut remaining = stream.length()
  if m.have_preview {
    remaining -= @frame.first_frame_offset(bs, header, remaining) catch {
      _ => raise Invalid("invalid JPEG XL preview frame")
    }
  }
  while true {
    let reader = if remaining == stream.length() {
      bs
    } else {
      @bitstream.Bitstream::new_range(
        stream.data(),
        stream.start_offset() + stream.length() - remaining,
        remaining,
      )
    }
    let frame = try {
      reader.zero_pad_to_byte()
      @frame.FrameHeader::parse(reader, header)
    } catch {
      _ => raise Invalid("invalid JPEG XL frame header")
    }
    // A ProRAW may omit JXLDistance. Both XYB and VarDCT imply loss
    // even if the hint is absent or the other tiles are Modular.
    if lossy is Some(flag) && (m.xyb_encoded || frame.encoding == VarDct) {
      flag.val = true
    }
    guard fits_image_size(frame.width, frame.height) else {
      raise Unsupported("JPEG XL frame outside size limits")
    }
    guard !frame.is_last || frame.is_keyframe() else {
      raise Invalid("missing final JPEG XL display frame")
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
  }
  guard remaining == 0 else { raise Invalid("trailing JPEG XL frame data") }
  depth
}

///|
// The same truncating instruction as Double::to_int in core. This call
// follows a [0, 1) check and a scale of at most 65535. No NaN, infinity
// or out-of-range value reaches it.
fn jxl_truncate_code(v : Double) -> Int32 = "%f64_to_i32"

///|
#inline
fn jxl_code(v : Float, scale : Double) -> Int32 {
  @modular.sample_code(v, scale)
}

///|
// When widening, match libjxl's binary32 scaling and round ties to even.
fn jxl_expand_u16(v : Float) -> Int32 {
  guard v >= 0.0F && v < 1.0F else { return jxl_code(v, 65535.0) }
  let scaled = v * 65535.0F
  let lower = scaled.to_int()
  let fraction = scaled - Float::from_int(lower)
  if fraction > 0.5F || (fraction == 0.5F && (lower & 1) != 0) {
    lower + 1
  } else {
    lower
  }
}

///|
// The nonlinear part starts between 2^-9 and 2^-8. Use 1024 equal
// intervals within each octave and evaluate pow only near a half code.
let jxl_srgb_cache : Ref[FixedArray[Double]?] = { val: None, }

///|
fn jxl_srgb_table() -> FixedArray[Double] {
  if jxl_srgb_cache.val is Some(table) {
    return table
  }
  let table = FixedArray::makei(9 * 1024 + 1, i => {
    let x = Float::reinterpret_from_int(0x3b000000 + (i << 13))
    1.055 * @math.pow(x.to_double(), 1.0 / 2.4) - 0.055
  })
  jxl_srgb_cache.val = Some(table)
  table
}

///|
fn jxl_srgb_code(
  v : Float,
  scale : Double,
  table : FixedArray[Double],
) -> Int32 {
  if v.reinterpret_as_uint() >= 0x3f800000U {
    return jxl_code(v, scale)
  }
  let x = v.to_double()
  if x <= 0.0031308 {
    return jxl_code(Float::from_double(12.92 * x), scale)
  }
  let bits = v.reinterpret_as_int() - 0x3b000000
  let i = bits >> 13
  let t = (bits & 8191).to_double() / 8192.0
  let y = table[i] + t * (table[i + 1] - table[i])
  // For f(x) = 1.055*x^(5/12)-0.055 and interval width h <= x/1024,
  // max |f''| h² / 8 <= 1.055*(5/12)*(7/12)/(8*1024²) < 3.1e-8.
  // Allow another 3e-8 for the original Float rounding before scaling.
  let code = y * scale
  let rounded = jxl_truncate_code(code + 0.5)
  if (code - rounded.to_double()).abs() < 0.5 - 6.5e-8 * scale {
    return rounded
  }
  jxl_code(Float::from_double(1.055 * @math.pow(x, 1.0 / 2.4) - 0.055), scale)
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
// Only decode_all lends pixels after put_block copies them. VarDCT
// planes are private to the renderer and never reach a DecodedBlock.
priv struct JxlScratch {
  mut pixels : Samples?
  planes : FixedArray[FixedArray[Float]]
}

///|
fn JxlScratch::new() -> JxlScratch {
  { pixels: None, planes: [[], [], []], }
}

///|
fn decode_jxl(
  block : BytesView,
  width : Int32,
  height : Int32,
  bits : Int32,
  planes : Int32,
  dither8~ : Bool = false,
  scratch? : JxlScratch,
) -> Samples raise DngError {
  let n = width * height * planes
  let out = match scratch {
    Some(work) if work.pixels is Some(buf) && buf.length() == n => buf
    _ => make_samples(n)
  }
  decode_jxl_into(
    block,
    width,
    height,
    planes,
    Integer(out, bits),
    dither8~,
    scratch?,
  )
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
#cfg(target="js")
impl @modular.Output for Samples with fn capacity(self) {
  self.length()
}

///|
#cfg(target="js")
impl @modular.Output for Samples with fn op_set(self, i, value) {
  self.set(i, value)
}

///|
// Expand the original binary16 words directly into the returned raster.
priv struct JxlHalf(FixedArray[Float])

///|
impl @modular.Output for JxlHalf with fn capacity(self) {
  self.0.length()
}

///|
impl @modular.Output for JxlHalf with fn op_set(self, i, value) {
  self.0[i] = expand_float(value.to_int(), 16)
}

///|
// The TIFF preflight still checks every header. On Unsupported the general
// decoder below overwrites the entire tile, even after a late group fallback.
fn jxl_modular(
  input : BytesView,
  width : Int32,
  height : Int32,
  planes : Int32,
  output : JxlOutput,
) -> Bool raise DngError {
  let h = try {
    match output {
      Integer(out, _) => @modular.decode_into(input, out)
      Floating(out) => @modular.decode_into(input, JxlHalf(out))
    }
  } catch {
    @modular.Unsupported(_) => return false
    @modular.LimitExceeded(_) =>
      raise Unsupported("JPEG XL decoder memory limit exceeded")
    _ => raise Invalid("invalid or incomplete JPEG XL data")
  }
  guard h.width == width &&
    h.height == height &&
    h.channels == planes &&
    h.floating == (output is Floating(_)) else {
    raise Invalid("JPEG XL raster disagrees with TIFF block")
  }
  match output {
    Integer(out, 16) if h.bit_depth < 16 => {
      let inv = 1.0F / Float::from_int((1 << h.bit_depth) - 1)
      for i in 0..<out.length() {
        out[i] = jxl_expand_u16(Float::from_int(out[i].to_int()) * inv).to_uint16()
      }
    }
    Integer(_, _) => ()
    Floating(out) =>
      for v in out {
        guard v.is_finite() else { raise Invalid("non-finite JPEG XL sample") }
      }
  }
  true
}

///|
// Normalising a <=16-bit code to binary32 and rounding back is exact.
// Only a 16-bit TIFF requests expansion of a narrower codestream.
fn jxl_pack_plane(
  grid : @grid.Grid[Int32],
  out : Samples,
  base : Int32,
  width : Int32,
  planes : Int32,
  max_code : Int32,
  widen : Bool,
) -> Unit {
  let src = grid.buf()
  let inv = 1.0F / Float::from_int(max_code)
  for y in 0..<grid.height {
    let start = base + y * width * planes
    let row = y * grid.width
    if widen {
      for i in 0..<grid.width {
        let v = Float::from_int(src[row + i]) * inv
        out[start + i * planes] = jxl_expand_u16(v).to_uint16()
      }
    } else {
      for i in 0..<grid.width {
        out[start + i * planes] = src[row + i]
          .clamp(min=0, max=max_code)
          .to_uint16()
      }
    }
  }
}

///|
// VarDCT pixels have not been clipped, rounded or oriented. The TIFF
// sample representation controls the last conversion, including the
// single rounding on widening and the dither for 8-bit previews.
fn jxl_vardct(
  input : BytesView,
  width : Int32,
  height : Int32,
  channels : Int32,
  output : JxlOutput,
  dither8 : Bool,
  reuse : FixedArray[FixedArray[Float]]?,
) -> Bool raise DngError {
  let dest : Samples? = match output {
    Integer(out, _) if !dither8 => Some(out)
    _ => None
  }
  let f = @modular.decode_vardct(input, dest, reuse?) catch {
    @modular.Unsupported(_) => return false
    @modular.LimitExceeded(_) => return false
    _ => raise Invalid("invalid or incomplete JPEG XL data")
  }
  guard f.width == width &&
    f.height == height &&
    f.channels == channels &&
    f.floating == (output is Floating(_)) else {
    raise Invalid("JPEG XL raster disagrees with TIFF block")
  }
  if f.icc is Some(icc) {
    ignore(icc_tags(icc[:]))
    let signature = if channels == 1 { b"GRAY" } else { b"RGB " }
    guard icc[16:20] == signature[:] else {
      raise Invalid("JPEG XL channels disagree with ICC profile")
    }
  }
  if f.packed {
    return true
  }
  let scale = ((1 << f.depth) - 1).to_double()
  let widen = output is Integer(_, 16) && f.depth < 16
  let count = width * height
  for c in 0..<channels {
    let p = f.planes[c]
    if f.transfer == 13 && !widen && !dither8 && output is Integer(out, _) {
      let table = jxl_srgb_table()
      for i in 0..<count {
        let code = jxl_srgb_code(p[i], scale, table)
        guard code >= 0 else { raise Invalid("non-finite JPEG XL sample") }
        out[i * channels + c] = code.to_uint16()
      }
      continue
    }
    if f.transfer == 13 {
      for i in 0..<count {
        p[i] = @modular.srgb_encode(p[i]) catch {
          _ => raise Invalid("non-finite JPEG XL sample")
        }
      }
    }
    match output {
      Floating(out) =>
        for i in 0..<count {
          let v = p[i]
          guard v.is_finite() else {
            raise Invalid("non-finite JPEG XL sample")
          }
          out[i * channels + c] = v
        }
      Integer(out, _) =>
        for i in 0..<count {
          let code = if widen {
            jxl_expand_u16(p[i])
          } else if dither8 {
            jxl_code8(p[i], i, width, c)
          } else {
            jxl_code(p[i], scale)
          }
          guard code >= 0 else { raise Invalid("non-finite JPEG XL sample") }
          out[i * channels + c] = code.to_uint16()
        }
    }
  }
  true
}

///|
fn decode_jxl_into(
  block : BytesView,
  width : Int32,
  height : Int32,
  planes : Int32,
  output : JxlOutput,
  dither8~ : Bool = false,
  scratch? : JxlScratch,
) -> Unit raise DngError {
  let input = jxl_codestream(block)
  if jxl_modular(input, width, height, planes, output) {
    return
  }
  let reuse = scratch.map(work => work.planes)
  if jxl_vardct(input, width, height, planes, output, dither8, reuse) {
    return
  }
  let image = @jxl.JxlImage::builder()
    .alloc_tracker(@grid.AllocTracker::with_limit(1_073_741_824L, reuse?))
    .read_codestream(input, apply_orientation=false) catch {
      e => raise jxl_error(e)
    }
  let last = image.num_loaded_keyframes() - 1
  guard image.is_loading_done() &&
    last >= 0 &&
    image.frame_by_keyframe(last) is Some(indexed) else {
    raise Invalid("incomplete JPEG XL image")
  }
  let m = image.image_header().metadata
  let frame = indexed.header()
  let source = if m.xyb_encoded {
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
    Some(@color.SourceTransform::new(m, enc))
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
  let max_code = (1 << m.bit_depth.bits_per_sample()) - 1
  let widen = output is Integer(_, 16) && max_code < 65535
  if indexed.index() == 0 &&
    frame.width == width &&
    frame.height == height &&
    frame.encoded_color_channels() == planes &&
    output is Integer(out, _) &&
    m.bit_depth is IntegerSample(bits_per_sample=depth) &&
    depth <= 16 {
    let done = indexed
      .frame()
      .decode_modular_groups((x, y, grids) => {
        let base = (y * width + x) * planes
        for c, grid in grids {
          jxl_pack_plane(grid, out, base + c, width, planes, max_code, widen)
        }
      }) catch {
        e => raise jxl_error(e)
      }
    if done {
      return
    }
  }
  // DNG SDK writes each displayed frame into the same output buffer. Decode
  // in order so even an unreferenced earlier frame must be valid. The renderer
  // applies clipping, blend modes and saved references to the final canvas.
  for i in 0..<last {
    ignore(image.render_frame(i)) catch {
      e => raise jxl_error(e)
    }
  }
  let render = image.render_frame(last) catch { e => raise jxl_error(e) }
  // Blending happens in the signalled color space. Its result has already
  // left XYB, even though we requested the unconverted planes above.
  let transforms = if render.color_transform_done() { None } else { source }
  // Like DNG SDK stage 1, request just the gray or RGB color planes.
  // Alpha still participates in frame blending. Keep premultiplied codes.
  let stream = render.stream_no_alpha()
  // A blended frame has already left XYB. For unconverted frames apply
  // spots after the inverse XYB matrix, before the transfer function.
  let blend = if transforms is Some(_) {
    stream.defer_spot_colors()
  } else {
    None
  }
  let channels = stream.channels()
  guard stream.width() == width &&
    stream.height() == height &&
    (
      (transforms is None && channels == planes) ||
      (channels == 3 && (m.xyb_encoded || frame.encoding == VarDct))
    ) else {
    raise Invalid("unexpected JPEG XL output layout")
  }
  let pixels = width * height
  let grids = stream.dense_grids()
  if grids is Some(ch) &&
    transforms is None &&
    output is Integer(out, _) &&
    m.bit_depth is IntegerSample(bits_per_sample=depth) &&
    depth <= 16 &&
    ch.iter().all(g => g is I32(_)) {
    for c in 0..<planes {
      guard ch[c] is I32(grid) else { abort("expected integer channel") }
      jxl_pack_plane(grid, out, c, width, planes, max_code, widen)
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
    if transforms is Some(transform) {
      // For linear RGB, round directly into the block instead of writing
      // and reading another three full planes of floating-point samples.
      if !widen &&
        !dither8 &&
        blend is None &&
        transform.encoding.tf == Linear &&
        planes == 3 &&
        output is Integer(out, _) {
        let bias = transform.bias
        let matrix = transform.matrix
        let x = buf[0]
        let y = buf[1]
        let b = buf[2]
        let rl = matrix[0]
        let rm = matrix[1]
        let rs = matrix[2]
        let gl = matrix[3]
        let gm = matrix[4]
        let gs = matrix[5]
        let bl = matrix[6]
        let bm = matrix[7]
        let bs = matrix[8]
        let scale = max_code.to_double()
        // Validate the complete span before reading the three planes.
        guard count <= x.length() &&
          count <= y.length() &&
          count <= b.length() &&
          pos + count <= out.length() / 3 else {
          raise Invalid("short JPEG XL output")
        }
        let mut seen = 0
        for i in 0..<count {
          let @color.MixedLms(l, m, s) = bias.mixed_lms(
            x.unsafe_get(i),
            y.unsafe_get(i),
            b.unsafe_get(i),
          )
          let red = rl * l + rm * m + rs * s
          let green = gl * l + gm * m + gs * s
          let blue = bl * l + bm * m + bs * s
          let r = jxl_code(red, scale)
          let g = jxl_code(green, scale)
          let blue_code = jxl_code(blue, scale)
          seen = seen | r | g | blue_code
          let j = (pos + i) * 3
          out[j] = r.to_uint16()
          out[j + 1] = g.to_uint16()
          out[j + 2] = blue_code.to_uint16()
        }
        // The block stays private until validation. A negative sentinel
        // flags a non-finite sample.
        guard seen >= 0 else { raise Invalid("non-finite JPEG XL sample") }
        pos += count
        continue
      }
      // The sRGB table rounds at the codestream depth. Widening instead
      // needs the transformed float before the single 16-bit rounding.
      if !widen &&
        !dither8 &&
        blend is None &&
        transform.encoding.tf == Srgb &&
        output is Integer(out, _) {
        transform.to_linear(buf, count)
        let scale = max_code.to_double()
        let table = jxl_srgb_table()
        for c in 0..<planes {
          let src = buf[c]
          let base = pos * planes + c
          for i in 0..<count {
            let code = jxl_srgb_code(src[i], scale, table)
            guard code >= 0 else { raise Invalid("non-finite JPEG XL sample") }
            out[base + i * planes] = code.to_uint16()
          }
        }
        pos += count
        continue
      }
      ignore(transform.apply(buf, count, blend?, offset=pos)) catch {
        e => raise jxl_error(e)
      }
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
        Integer(out, _) => {
          let scale = max_code.to_double()
          for i in 0..<count {
            let code = if widen {
              jxl_expand_u16(src[i])
            } else if dither8 {
              jxl_code8(src[i], pos + i, width, c)
            } else {
              jxl_code(src[i], scale)
            }
            guard code >= 0 else { raise Invalid("non-finite JPEG XL sample") }
            out[base + i * planes] = code.to_uint16()
          }
        }
      }
    }
    pos += count
  }
}
