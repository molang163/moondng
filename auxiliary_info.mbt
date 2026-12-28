// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// The image purpose recorded in NewSubFileType (DNG 1.7.1, p. 20).
/// A `Preview` can contain camera samples. An `Alternative` must be selected
/// by index.
///
/// ```mbt check
/// test {
///   let images = @moondng.inspect_dng(example_dng()).auxiliary
///   assert_true(images[0].role is @moondng.Preview)
/// }
/// ```
#derive(Eq, Debug)
pub(all) enum ImageRole {
  Preview
  Alternative
  Transparency
  ReducedTransparency
  Depth
  ReducedDepth
  Enhanced
  Semantic
}

///|
/// Encode an image role as a lowercase JSON string with underscores.
///
/// ```mbt check
/// test {
///   let role = @moondng.ImageRole::ReducedDepth
///   assert_eq(ToJson::to_json(role), Json::string("reduced_depth"))
/// }
/// ```
pub impl ToJson for ImageRole with fn to_json(self) {
  let name = match self {
    Preview => "preview"
    Alternative => "alternative"
    Transparency => "transparency"
    ReducedTransparency => "reduced_transparency"
    Depth => "depth"
    ReducedDepth => "reduced_depth"
    Enhanced => "enhanced"
    Semantic => "semantic"
  }
  ToJson::to_json(name)
}

///|
fn image_role(value : Int32) -> ImageRole? {
  match value {
    1 => Some(Preview)
    65537 => Some(Alternative)
    4 => Some(Transparency)
    5 => Some(ReducedTransparency)
    8 => Some(Depth)
    9 => Some(ReducedDepth)
    16 => Some(Enhanced)
    65540 => Some(Semantic)
    _ => None
  }
}

///|
/// Preview application, settings and gain (DNG pp. 53–55, 66–67).
/// `color_space` applies only to rendered pixels, even when a reduced RAW
/// carries the same tag.
///
/// ```mbt check
/// test {
///   let info = @moondng.inspect_dng(example_dng()).auxiliary[0]
///   assert_eq(info.preview.map(p => p.color_space), Some(2)) // sRGB
/// }
/// ```
#derive(Debug, ToJson)
pub struct PreviewInfo {
  application : String
  version : String
  settings : String
  digest : Array[Int32]
  date_time : String
  color_space : Int32
  raw_to_preview_gain : Double
}

///|
fn preview_default_space(photo : Int32) -> Int32 {
  match photo {
    0 | 1 => 1
    2 | 6 => 2
    _ => 0
  }
}

///|
fn Ifd::preview_info(
  self : Ifd,
  photo : Int32,
  issues : Array[CompatibilityIssue],
) -> PreviewInfo raise DngError {
  let mut gain = if self.entries.contains(51112) {
    let (_, _, pos) = self.field(51112, [12], count=1)
    self.file.real64(pos)
  } else {
    1.0
  }
  if gain <= 0.0 && photo is (0 | 1 | 2 | 6) {
    // A rendered preview is already in its display space. Only a reduced
    // RAW development path divides samples by this factor.
    issues.push({
      field: "RawToPreviewGain",
      message: "ignoring nonpositive gain on a rendered preview",
    })
    gain = 1.0
  }
  guard gain > 0.0 else { raise Invalid("RawToPreviewGain must be positive") }
  {
    application: annotation(issues, "PreviewApplicationName", "", () => {
      self.text(50966)
    }),
    version: annotation(issues, "PreviewApplicationVersion", "", () => {
      self.text(50967)
    }),
    settings: annotation(issues, "PreviewSettingsName", "", () => {
      self.text(50968)
    }),
    digest: annotation(issues, "PreviewSettingsDigest", [], () => {
      guard self.entries.contains(50969) else { return [] }
      let (kind, _, pos) = self.field(50969, [1, 7], count=16)
      if kind == 7 {
        issues.push({
          field: "PreviewSettingsDigest",
          message: "expected BYTE, using 16 UNDEFINED bytes",
        })
      }
      Array::makei(16, i => self.file.data[pos + i].to_int())
    }),
    date_time: annotation(issues, "PreviewDateTime", "", () => self.text(50971)),
    color_space: self.scalar(50970, default=preview_default_space(photo)),
    raw_to_preview_gain: gain,
  }
}

///|
/// Stored dimensions in pixels before orientation and a zero-based image
/// index shared by buffer and range reads. `mask_sub_area` gives [top, left,
/// full width, full height] in mask space. JPEG XL hints come from this
/// directory alone, without reading the codestream.
///
/// ```mbt check
/// test {
///   let file = example_dng()
///   let info = @moondng.inspect_dng(file).auxiliary[0]
///   let layer = @moondng.decode_auxiliary(file, index=info.index)
///   assert_eq(layer.info.ifd_offset, info.ifd_offset)
/// }
/// ```
#derive(Debug, ToJson)
pub struct AuxiliaryInfo {
  index : Int32
  role : ImageRole
  subfile_type : Int32
  ifd_offset : Int64
  width : Int32
  height : Int32
  samples_per_pixel : Int32
  bits : Int32
  sample_format : Int32
  compression : Int32
  jxl_distance : Double?
  jxl_effort : Int32?
  jxl_decode_speed : Int32?
  photometric : Int32
  orientation : Int32
  preview : PreviewInfo?
  enhance_params : String
  semantic_name : String
  semantic_instance_id : String
  mask_sub_area : Array[Double]
}

///|
/// Return true for CFA or LinearRaw samples in camera space, including
/// reduced RAW previews and enhanced images.
///
/// ```mbt check
/// test {
///   let preview = @moondng.inspect_dng(example_dng()).auxiliary[0]
///   assert_false(preview.is_raw())
/// }
/// ```
pub fn AuxiliaryInfo::is_raw(self : AuxiliaryInfo) -> Bool {
  self.photometric is (32803 | 34892)
}

///|
/// Return the index of the largest primary rendered preview, falling back
/// to the largest primary reduced RAW. Return `None` if neither exists,
/// even if the file contains alternatives or enhanced images.
///
/// ```mbt check
/// test {
///   let meta = @moondng.inspect_dng(example_dng())
///   assert_eq(meta.preferred_preview(), Some(0))
/// }
/// ```
pub fn Metadata::preferred_preview(self : Metadata) -> Int32? {
  let mut best : AuxiliaryInfo? = None
  for info in self.auxiliary {
    if info.role != Preview || info.width <= 0 || info.height <= 0 {
      continue
    }
    if best is Some(prev) {
      if prev.is_raw() != info.is_raw() {
        if info.is_raw() {
          continue
        }
      } else if prev.width.to_int64() * prev.height.to_int64() >=
        info.width.to_int64() * info.height.to_int64() {
        continue
      }
    }
    best = Some(info)
  }
  best.map(image => image.index)
}

///|
fn Ifd::mask_area(
  self : Ifd,
  width : Int32,
  height : Int32,
) -> Array[Double] raise DngError {
  let w = width.to_double()
  let h = height.to_double()
  if self.entries.contains(52536) {
    let area = self.numbers(52536, 4, [4])
    // The four LONGs describe a virtual canvas. Ignore out-of-bounds
    // rectangles as specified on p. 74, without allocating that canvas.
    if area[0] + h <= area[3] && area[1] + w <= area[2] {
      return area
    }
  }
  [0.0, 0.0, w, h]
}

///|
fn Ifd::first_component(
  self : Ifd,
  tag : Int32,
  fallback : Int32,
) -> Int32 raise DngError {
  if !self.entries.contains(tag) {
    return fallback
  }
  let (_, n, _) = self.field(tag, [3, 4])
  guard n <= 16 else { raise Unsupported("too many components for tag \{tag}") }
  self.ints(tag, n)[0]
}

///|
fn Ifd::single_preview_strip(self : Ifd) -> Bool {
  self.entries.get(273) is Some(offsets) &&
  self.entry_count(offsets) == 1UL &&
  self.entries.get(279) is Some(counts) &&
  self.entry_count(counts) == 1UL
}

///|
// Some phone JPEG previews store one LONG with value 1 in place of
// the six ReferenceBlackWhite rationals.
fn Ifd::preview_range_placeholder(self : Ifd) -> Bool {
  self.entries.contains(532) &&
  (self.ints(532, 1, types=[4]) catch { _ => [] }) == [1]
}

///|
// Check uncompressed strips without decoding pixels. Each row ends on
// a byte boundary and the final strip of each plane can have fewer rows.
fn Ifd::check_auxiliary_strips(
  self : Ifd,
  image : AuxiliaryInfo,
) -> Unit raise DngError {
  let (w, h, bits, samples) = (
    image.width,
    image.height,
    image.bits,
    image.samples_per_pixel,
  )
  guard w > 0 &&
    h > 0 &&
    w <= MAX_IMAGE_SIDE &&
    h <= MAX_IMAGE_SIDE &&
    bits > 0 &&
    bits <= 32 &&
    samples > 0 &&
    samples <= 16 else {
    return
  }
  let rows = self.numbers(278, 1, [3, 4], default=[h.to_double()])[0]
    .min(h.to_double())
    .to_int()
  guard rows > 0 else { raise Invalid("zero RowsPerStrip") }
  let planes = if self.scalar(284, default=1) == 2 { samples } else { 1 }
  let row = (w * bits * (samples / planes) + 7) / 8
  let strips = 1 + (h - 1) / rows
  let counts = self.addresses(279, 1_000_000)
  guard counts.length() == planes * strips else {
    raise Invalid("wrong strip count")
  }
  for i, count in counts {
    let height = rows.min(h - i % strips * rows)
    guard count >= row.to_uint64() * height.to_uint64() else {
      raise Invalid("short uncompressed strip \{i}")
    }
  }
}

///|
// NewSubFileType 5 describes a reduced RAW. A rendered preview may have
// the same dimensions but does not carry its sensor geometry.
fn AuxiliaryInfo::reduced_partner(
  self : AuxiliaryInfo,
  images : Array[AuxiliaryInfo],
) -> Int32? {
  if self.role == ReducedTransparency {
    for image in images {
      if image.role is (Preview | Alternative) &&
        image.is_raw() &&
        image.width == self.width &&
        image.height == self.height {
        return Some(image.index)
      }
    }
  }
  None
}

///|
fn auxiliary_info(
  dirs : Array[Ifd],
  orientation : Int32,
  versions? : VersionCheck,
) -> Array[AuxiliaryInfo] raise DngError {
  let items = []
  let issues = versions.map(v => v.issues).unwrap_or([])
  for dir in dirs {
    let code = dir.subfile_type()
    if code < 0 {
      issues.push({
        field: "NewSubfileType",
        message: "invalid role at offset \{dir.position}, ignoring image",
      })
      continue
    }
    guard image_role(code) is Some(role) else { continue }
    let label = "image \{items.length()}"
    if dir.auxiliary_issue is Some(message) {
      issues.push({ field: label, message, })
    }
    // Keep the directory index, but make malformed images unselectable.
    let (width, height, photo, compression, samples, bits, format) = annotation(
      issues,
      label,
      (0, 0, 0, 0, 0, 0, 0),
      () => {
        for (offset, count) in [(273, 279), (324, 325)] {
          if dir.entries.contains(offset) || dir.entries.contains(count) {
            for tag in [256, 257, 258, 262, offset, count] {
              guard dir.entries.contains(tag) else {
                raise Invalid("missing tag \{tag}")
              }
            }
          }
        }
        (
          dir.scalar(256, default=0),
          dir.scalar(257, default=0),
          dir.scalar(262, default=0),
          dir.scalar(259, default=1),
          dir.scalar(277, default=1),
          dir.first_component(258, 0),
          dir.first_component(339, 1),
        )
      },
    )
    // Inspection also works on a metadata-only source. Infer the layout
    // here, then require the actual JPEG frame to prove it on extraction.
    let mut planes = samples
    if role is (Preview | Alternative) &&
      compression == 7 &&
      bits == 8 &&
      format == 1 &&
      photo is (1 | 6) &&
      dir.single_preview_strip() &&
      (dir.scalar(284, default=1) catch { _ => 0 }) == 1 {
      let rows = dir.scalar(278, default=height) catch { _ => 0 }
      if rows > 0 && rows < height {
        issues.push({
          field: "RowsPerStrip",
          message: "\{label} reports \{rows} rows for a single JPEG strip, expecting a full-height frame",
        })
      }
      if photo == 6 &&
        samples == 1 &&
        (dir.ints(258, 3) catch { _ => [] }) == [8, 8, 8] {
        planes = 3
        issues.push({
          field: "SamplesPerPixel",
          message: "\{label} reports one sample for three YCbCr depths, expecting a three-component JPEG",
        })
      }
      if photo == 6 && dir.preview_range_placeholder() {
        issues.push({
          field: "ReferenceBlackWhite",
          message: "\{label} has a single value of 1, using full-range JPEG",
        })
      }
    }
    if role is (Preview | Alternative) &&
      photo == 0 &&
      samples == 1 &&
      compression == 1 &&
      format == 1 &&
      bits is (8 | 16) {
      issues.push({
        field: "PhotometricInterpretation",
        message: "using uncompressed WhiteIsZero in \{label}",
      })
    }
    if role is (Preview | Alternative) &&
      photo is (1 | 2) &&
      format == 1 &&
      (
        (compression == 8 && bits is (8 | 16)) ||
        (compression == 34892 && bits == 8)
      ) {
      issues.push({
        field: "Compression",
        message: "nonstandard compression \{compression} for \{bits}-bit preview in \{label}",
      })
    }
    if role is (Preview | Alternative) &&
      compression == 1 &&
      photo == 6 &&
      dir.nv21_bytes == 0 &&
      format == 1 &&
      samples == 3 &&
      bits is (8 | 16) {
      issues.push({
        field: label,
        message: if dir.implied_444(width, height, bits) {
          "uncompressed YCbCr without subsampling tag, using full-size 4:4:4 strip"
        } else {
          "uncompressed YCbCr preview, using TIFF sample arrangement"
        },
      })
    }
    let (jxl_distance, jxl_effort, jxl_decode_speed) = dir.jxl_parameters(
      compression, issues,
    )
    // A secondary IFD can override the main orientation. Leave invalid
    // overrides unselectable, without affecting the main image.
    let rotation = if versions is Some(check) &&
      dir.position == check.root_position {
      // IFD 0 already supplied the main orientation and its diagnostics.
      orientation
    } else {
      annotation(issues, "Orientation", 0, () => {
        dir.display_orientation(
          issues,
          fallback=orientation,
          location=" in \{label}",
        )
      })
    }
    let image = AuxiliaryInfo::{
      index: items.length(),
      role,
      subfile_type: code,
      ifd_offset: dir.position,
      width,
      height,
      samples_per_pixel: planes,
      bits: if dir.nv21_bytes > 0 {
        8
      } else {
        bits
      },
      sample_format: format,
      compression,
      jxl_distance,
      jxl_effort,
      jxl_decode_speed,
      photometric: photo,
      orientation: rotation,
      preview: if role is (Preview | Alternative) {
        annotation(issues, label, None, () => {
          Some(dir.preview_info(photo, issues))
        })
      } else {
        None
      },
      enhance_params: if role == Enhanced {
        dir.required_ascii(
          issues,
          51182,
          "EnhanceParams",
          "image \{items.length()}",
        )
      } else {
        ""
      },
      semantic_name: if role == Semantic {
        dir.required_ascii(
          issues,
          52526,
          "SemanticName",
          "image \{items.length()}",
        )
      } else {
        ""
      },
      semantic_instance_id: if role == Semantic {
        annotation(issues, "SemanticInstanceID", "", () => dir.text(52528))
      } else {
        ""
      },
      mask_sub_area: if role == Semantic {
        annotation(issues, "MaskSubArea", [], () => dir.mask_area(width, height))
      } else {
        []
      },
    }
    if compression == 1 &&
      photo != 6 &&
      dir.auxiliary_issue is None &&
      dir.entries.contains(273) &&
      dir.entries.contains(279) {
      annotation(issues, label, (), () => dir.check_auxiliary_strips(image))
    }
    if versions is Some(check) {
      check.image(image)
    }
    items.push(image)
  }
  for image in items {
    if image.role == ReducedTransparency && image.reduced_partner(items) is None {
      issues.push({
        field: "NewSubfileType",
        message: "image \{image.index} has no matching reduced RAW for alignment",
      })
    }
  }
  items
}

///|
// DNG 1.7.1 p. 21 requires lossless JPEG for RGB. Only check, not
// metadata inspection, may read a preview payload to tell the two apart.
fn DngFile::rgb_preview_headers(
  file : DngFile,
  size : UInt64,
) -> Array[(Int32, UInt64, UInt64)] {
  let headers = []
  for image in file.main.meta.auxiliary {
    guard image.role is (Preview | Alternative) &&
      image.compression == 7 &&
      image.photometric == 2 &&
      image.bits == 8 else {
      continue
    }
    let (dir, _) = file.select_image(Some(image.index)) catch { _ => continue }
    let tag = if dir.entries.contains(324) { 324 } else { 273 }
    let offsets = dir.addresses(tag, 1_000_000, first_only=true) catch {
      _ => continue
    }
    let counts = dir.addresses(
      if tag == 324 {
        325
      } else {
        279
      },
      1_000_000,
      first_only=true,
    ) catch {
      _ => continue
    }
    guard offsets is [pos] &&
      counts is [n] &&
      pos >= 8 &&
      pos <= size &&
      n >= 4 &&
      n <= size - pos else {
      continue
    }
    // A diagnostic should not load a multi-megapixel image. An incomplete
    // header remains undecided until the user actually extracts the layer.
    headers.push((image.index, pos, n.min(65536)))
  }
  headers
}

///|
fn DngFile::check_rgb_preview(
  file : DngFile,
  index : Int32,
  header : BytesView,
) -> Unit {
  let marker = jpeg_sof(header) catch { _ => return }
  if marker is (0xc0..<=0xc2 | 0xc9 | 0xca) {
    file.main.meta.compatibility.issues.push({
      field: "Compression",
      message: "RGB preview in image \{index} uses DCT instead of lossless JPEG",
    })
  }
}

///|
/// Depth calibration for linear or inverse maps (DNG pp. 68–70).
/// An endpoint of 0/0 means unknown, while 1/0 in DepthFar sets
/// `far_infinite` and leaves `far` empty.
///
/// ```mbt check
/// test {
///   let depth = @moondng.inspect_dng(example_dng()).depth
///   let infinite = depth.map(d => d.far_infinite).unwrap_or(false)
///   assert_false(infinite)
/// }
/// ```
#derive(Debug, ToJson)
pub struct DepthInfo {
  format : Int32
  near : Double?
  far : Double?
  far_infinite : Bool
  units : Int32
  measure_type : Int32
}

///|
/// Convert a normalized depth code in [0, 1] to distance in the recorded
/// units. Out-of-range codes and unknown distances return `None`, while an
/// infinite far endpoint gives positive infinity at 1.
///
/// ```mbt check
/// test {
///   let depth = @moondng.inspect_dng(example_dng()).depth
///   let distance = depth.bind(d => d.distance(128.0 / 255.0))
///   assert_eq(distance, None)
/// }
/// ```
pub fn DepthInfo::distance(self : DepthInfo, t : Double) -> Double? {
  guard t >= 0.0 && t <= 1.0 else { return None }
  if t == 0.0 {
    return self.near
  }
  if t == 1.0 {
    return if self.far_infinite { Some(@double.infinity) } else { self.far }
  }
  guard self.format != 0 && self.near is Some(n) else { return None }
  if self.far_infinite {
    return Some(n / (1.0 - t))
  }
  guard self.far is Some(f) else { return None }
  if self.format == 1 {
    Some(n + t * (f - n))
  } else {
    Some(1.0 / ((1.0 - t) / n + t / f))
  }
}

///|
fn Ifd::depth_endpoint(
  self : Ifd,
  tag : Int32,
) -> (Double?, Bool) raise DngError {
  if !self.entries.contains(tag) {
    return (None, false)
  }
  let (_, _, pos) = self.field(tag, [5], count=1)
  let a = self.file.word(pos).reinterpret_as_uint()
  let b = self.file.word(pos + 4).reinterpret_as_uint()
  if b == 0 {
    if a == 0 {
      return (None, false)
    }
    guard tag == 51179 && a == 1 else {
      raise Invalid("invalid depth endpoint in tag \{tag}")
    }
    return (None, true)
  }
  (Some(a.to_double() / b.to_double()), false)
}

///|
fn Ifd::depth_info(
  self : Ifd,
  images : Array[AuxiliaryInfo],
) -> DepthInfo? raise DngError {
  if !images.any(i => i.role is (Depth | ReducedDepth)) &&
    ![51177, 51178, 51179, 51180, 51181].any(tag => self.entries.contains(tag)) {
    return None
  }
  let format = self.scalar(51177, default=0)
  let units = self.scalar(51180, default=0)
  let measure_type = self.scalar(51181, default=0)
  let (near, _) = self.depth_endpoint(51178)
  let (far, far_infinite) = self.depth_endpoint(51179)
  guard format <= 2 && units <= 1 && measure_type <= 2 else {
    raise Invalid("unknown depth encoding, units or geometry")
  }
  guard !far_infinite || format != 1 else {
    raise Invalid("linear depth cannot have infinite DepthFar")
  }
  if format == 2 && near is Some(0.0) {
    raise Invalid("inverse depth requires positive DepthNear")
  }
  if near is Some(n) && far is Some(f) && f <= n {
    raise Invalid("DepthFar must exceed DepthNear")
  }
  Some({ format, near, far, far_infinite, units, measure_type, })
}

///|
/// Original image sizes recorded by a DNG proxy as [width, height] in pixels.
/// Missing dimensions use the available original size or the proxy's crop
/// and scale.
///
/// ```mbt check
/// test {
///   let meta = @moondng.inspect_dng(example_dng())
///   let crop = meta.proxy.map(p => p.default_crop_size)
///   assert_eq(crop.unwrap_or(meta.default_crop_size), [4.0, 4.0])
/// }
/// ```
#derive(Debug, ToJson)
pub struct ProxyInfo {
  default_final_size : Array[Double]
  best_quality_final_size : Array[Double]
  default_crop_size : Array[Double]
}

///|
// Several camera writers reserve all-zero size tags, including 0/0 pairs
// (#1052, #3009). Only a completely empty field means "not supplied".
fn Ifd::proxy_pair(self : Ifd, tag : Int32) -> Array[Double]? raise DngError {
  if !self.entries.contains(tag) {
    return None
  }
  let types = if tag == 51091 { [3, 4, 5] } else { [3, 4] }
  let (kind, _, pos) = self.field(tag, types, count=2)
  let len = 2 * tiff_type_size(kind, self.big)
  for b in self.file.data[pos:pos + len] {
    if b != 0 {
      let pair = self.numbers(tag, 2, types)
      guard pair.all(n => n > 0.0) else {
        raise Invalid("empty proxy dimensions")
      }
      return Some(pair)
    }
  }
  None
}

///|
fn Ifd::proxy_info(
  self : Ifd,
  raw : Ifd,
  crop : Array[Double],
  scale : Array[Double],
  best : Double,
  issues : Array[CompatibilityIssue],
) -> ProxyInfo? {
  let first = if raw.entries.contains(51089) { raw } else { self }
  let second = if raw.entries.contains(51090) { raw } else { self }
  let original = annotation(issues, "OriginalDefaultFinalSize", None, () => {
    first.proxy_pair(51089)
  })
  let quality = annotation(issues, "OriginalBestQualityFinalSize", None, () => {
    second.proxy_pair(51090)
  })
  let original_crop = annotation(issues, "OriginalDefaultCropSize", None, () => {
    self.proxy_pair(51091)
  })
  if original is None && quality is None && original_crop is None {
    return None
  }
  let calculated = [crop[0] * scale[0], crop[1] * scale[1]]
  Some({
    default_final_size: original.unwrap_or(calculated.map(x => x.round())),
    best_quality_final_size: quality.unwrap_or(
      original.unwrap_or(calculated.map(x => (x * best).round())),
    ),
    default_crop_size: original_crop.unwrap_or(original.unwrap_or(crop)),
  })
}

///|
/// DNG PreviewSettingsDigest for the byte representation of the settings
/// that produced a preview. The application defines that representation.
///
/// ```mbt check
/// test {
///   assert_eq(@moondng.PreviewInfo::settings_digest(b"{}"[:]).length(), 16)
/// }
/// ```
pub fn PreviewInfo::settings_digest(settings : BytesView) -> Bytes {
  dng_md5(settings)
}
