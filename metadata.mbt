// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
fn Ifd::crop_origin(
  self : Ifd,
  issues : Array[CompatibilityIssue],
) -> Array[Double] raise DngError {
  if !self.entries.contains(50719) {
    return [0.0, 0.0]
  }
  // Some cameras write a zero-filled RATIONAL pair for the default origin.
  // Keep this established sentinel quiet. Report other undefined entries.
  let (kind, _, pos) = self.field(50719, [3, 4, 5], count=2)
  if kind == 5 && self.file.data[pos:pos + 16].iter().all(b => b == 0) {
    return [0.0, 0.0]
  }
  self.numbers(50719, 2, [3, 4, 5], recover=("DefaultCropOrigin", issues))
}

///|
// Enhanced IFDs inherit dimensions from the main image. An incomplete
// scale inherits both axes. An explicit crop requires two defined axes.
fn Ifd::inherits(
  self : Ifd,
  tag : Int32,
  field : String,
  issues : Array[CompatibilityIssue],
) -> Bool raise DngError {
  guard self.entries.contains(tag) else { return true }
  let n = if tag == 50780 { 1 } else { 2 }
  let (kind, _, at) = self.field(
    tag,
    if tag == 50720 {
      [3, 4, 5]
    } else {
      [5]
    },
    count=n,
  )
  guard kind == 5 else { return false }
  let mut undefined = 0
  for i in 0..<n {
    let pos = at + 8 * i
    if self.file.word(pos + 4) == 0 {
      undefined += 1
    } else if self.file.word(pos) == 0 {
      raise Invalid("\{field} must be positive")
    }
  }
  guard undefined > 0 else { return false }
  if tag == 50720 && undefined != 2 {
    raise Invalid("incomplete enhanced DefaultCropSize")
  }
  issues.push({
    field,
    message: "zero denominator, inheriting the main image setting",
  })
  true
}

///|
fn Ifd::geometry(
  self : Ifd,
  width : Int32,
  height : Int32,
  issues~ : Array[CompatibilityIssue] = [],
  enhanced? : Metadata,
) -> (Rect, Rect, Array[Double], Array[Double]) raise DngError {
  let bounds = if self.entries.contains(50829) {
    let area = self.ints(50829, 4)
    // dng_ifd::PostParse recognizes the exact zero rectangle, not
    // arbitrary empty or inverted bounds.
    if area is [0, 0, 0, 0] {
      issues.push({
        field: "ActiveArea",
        message: "all-zero rectangle, using the full image",
      })
      [0, 0, height, width]
    } else {
      area
    }
  } else {
    [0, 0, height, width]
  }
  let active = Rect::{
    x: bounds[1],
    y: bounds[0],
    width: bounds[3] - bounds[1],
    height: bounds[2] - bounds[0],
  }
  guard bounds[3] <= width &&
    bounds[2] <= height &&
    active.width > 0 &&
    active.height > 0 else {
    raise Invalid("invalid ActiveArea")
  }
  // The SDK's ReadEnhancedImage inherits the crop as a pair in pixels.
  // Only an explicit size starts a new crop, with a default origin of zero.
  let inherited = enhanced is Some(_) &&
    self.inherits(50720, "DefaultCropSize", issues)
  let (origin, size) = if inherited && enhanced is Some(m) {
    (m.default_crop_origin.copy(), m.default_crop_size.copy())
  } else {
    (
      self.crop_origin(issues),
      self.numbers(
        50720,
        2,
        [3, 4, 5],
        default=[active.width.to_double(), active.height.to_double()],
        recover=("DefaultCropSize", issues),
      ),
    )
  }
  // DNG stores horizontal/vertical offsets relative to ActiveArea. Check the
  // original coordinates before snapping both edges to whole pixels.
  guard inherited ||
    (
      origin[0] + size[0] <= active.width.to_double() &&
      origin[1] + size[1] <= active.height.to_double()
    ) else {
    raise Invalid("DefaultCrop outside ActiveArea")
  }
  let (left, w) = crop_source(origin[0], size[0], active.width)
  let (top, h) = crop_source(origin[1], size[1], active.height)
  let x = left.round().to_int()
  let y = top.round().to_int()
  let crop = Rect::{
    x: active.x + x,
    y: active.y + y,
    width: (left + w).round().to_int() - x,
    height: (top + h).round().to_int() - y,
  }
  guard crop.width > 0 && crop.height > 0 else {
    raise Invalid("empty DefaultCrop")
  }
  (active, crop, origin, size)
}

///|
// The SDK reads a complete matrix or vector using its actual numeric
// type. A short CameraCalibration is not a list of diagonal coefficients.
// CalibrationIlluminant is a scalar, even if the writer stored a list.
fn Ifd::color_values(
  self : Ifd,
  tag : Int32,
  count : Int32,
  types : Array[Int32],
  field : String,
  issues : Array[CompatibilityIssue],
  recover? : (String, Array[CompatibilityIssue]),
  first~ : Bool = false,
) -> Array[Double] raise DngError {
  guard self.entries.get(tag) is Some(at) else { return [] }
  let n = self.entry_count(at)
  let kind = self.file.short(at + 2)
  if !first && n != count.to_uint64() {
    issues.push({
      field,
      message: "expected \{count} values, found \{n}, ignoring tag",
    })
    return []
  }
  if kind == 2 || kind == 7 || tiff_type_size(kind, self.big) == 0 {
    issues.push({
      field,
      message: "non-numeric TIFF type \{kind}, ignoring tag",
    })
    return []
  }
  let alternate = !types.contains(kind)
  let values = self.numbers(tag, count, [kind], recover?, first~) catch {
    Invalid(reason) if alternate && self.payload(at, kind) is Some(_) => {
      issues.push({ field, message: "\{reason}, ignoring tag", })
      return []
    }
    e => raise e
  }
  if alternate &&
    !first &&
    (
      values.all(x => x == 0.0) ||
      (tag == 50727 && values.any(x => x <= 0.0)) ||
      (tag == 50728 && values.any(x => x < 0.0))
    ) {
    issues.push({
      field,
      message: "invalid values in TIFF type \{kind}, ignoring tag",
    })
    return []
  }
  if first && n != 1 {
    issues.push({ field, message: "found \{n} values, using the first", })
  } else if alternate {
    issues.push({ field, message: "using nonstandard TIFF type \{kind}", })
  }
  values
}

///|
fn Ifd::profile(
  self : Ifd,
  root : Ifd,
  profile_index : Int32,
  index : Int32,
  matched : Bool,
  channels : Int32,
  issues : Array[CompatibilityIssue],
) -> Profile raise DngError {
  let (ci, cm, cc, fm, rm) = if index == 2 {
    (52529, 52531, 52530, 52532, 52538)
  } else {
    (50778 + index, 50721 + index, 50723 + index, 50964 + index, 50725 + index)
  }
  let slot = index + 1
  let repairs = []
  fn matrix(
    dir : Ifd,
    tag : Int32,
    field : String,
    count : Int32,
  ) -> Array[Double] raise DngError {
    let field = profile_field(profile_index, field)
    let values = dir.color_values(
      tag,
      count,
      [10],
      field,
      issues,
      recover=(field, repairs),
    )
    if !values.is_empty() && values.all(x => x == 0.0) {
      raise Invalid("empty \{field} matrix")
    }
    values
  }
  let stored = if matched {
    matrix(root, cc, "CameraCalibration\{slot}", channels * channels)
  } else {
    []
  }
  let calibration = if !stored.is_empty() {
    stored
  } else {
    Array::makei(channels * channels, i => {
      if i / channels == i % channels {
        1.0
      } else {
        0.0
      }
    })
  }
  let name = profile_field(profile_index, "CalibrationIlluminant\{slot}")
  let codes = self.color_values(
    ci,
    1,
    [3],
    name,
    issues,
    first=true,
    recover=(name, issues),
  )
  let illuminant = match codes {
    [x] if x >= 0.0 && x <= 65535.0 => (x + 0.5).to_int()
    _ => 0
  }
  let profile = Profile::{
    illuminant,
    illuminant_xy: self.illuminant_xy(slot, illuminant),
    color: matrix(self, cm, "ColorMatrix\{slot}", channels * 3),
    calibration,
    forward: matrix(self, fm, "ForwardMatrix\{slot}", channels * 3),
    reduction: if channels <= 3 {
      []
    } else {
      matrix(self, rm, "ReductionMatrix\{slot}", channels * 3)
    },
  }
  // Validate recovered coefficients before selecting the profile. A
  // singular extra profile must still fall back to the main one.
  if !repairs.is_empty() {
    if channels >= 2 && !profile.color.is_empty() {
      check_profile(profile, channels)
      if !profile.reduction.is_empty() {
        ignore(
          inverse3(
            multiply(profile.reduction, profile.color, channels),
            "ReductionMatrix * ColorMatrix",
          ),
        )
      }
    }
    issues.append(repairs)
  }
  profile
}

///|
// DNG 1.7.1 p. 36. The YI M1 writes 0/0 for the default exposure.
// Keep the original diagnostic for that common sentinel.
fn Ifd::baseline_exposure(
  self : Ifd,
  issues : Array[CompatibilityIssue],
) -> Double raise DngError {
  guard self.entries.get(50730) is Some(at) else { return 0.0 }
  if self.file.short(at + 2) is (5 | 10) && self.entry_count(at) == 1 {
    let (_, _, pos) = self.field(50730, [5, 10], count=1)
    if self.file.uint64(pos) == 0 {
      issues.push({
        field: "BaselineExposure",
        message: "zero over zero, using the default 0 EV",
      })
      return 0.0
    }
  }
  self.exposure_value(50730, "BaselineExposure", issues)
}

///|
fn Ifd::exposure_value(
  self : Ifd,
  tag : Int32,
  field : String,
  issues : Array[CompatibilityIssue],
) -> Double raise DngError {
  let values = self.color_values(
    tag,
    1,
    [5, 10],
    field,
    issues,
    recover=(field, issues),
  )
  values.get(0).unwrap_or(0.0)
}

///|
// These tags belong to IFD 0 and apply to every embedded profile.
fn Ifd::as_shot(
  self : Ifd,
  camera : Camera,
  issues : Array[CompatibilityIssue],
) -> Camera raise DngError {
  let channels = camera.analog.length()
  let neutral = self.color_values(
    50728,
    channels,
    [3, 5],
    "AsShotNeutral",
    issues,
    recover=("AsShotNeutral", issues),
  )
  let white_xy = self.numbers(50729, 2, [5], recover=("AsShotWhiteXY", issues))
  let balance = self.color_values(50727, channels, [5], "AnalogBalance", issues)
  let analog = if balance.is_empty() { camera.analog } else { balance }
  guard analog.all(v => v > 0.0) else { raise Invalid("invalid AnalogBalance") }
  // An empty response supplies no illuminant. Keep partial measurements
  // intact until the color matrix has been selected for this white.
  let neutral = if neutral.contains(0.0) {
    let peak = neutral.fold(init=0.0, (a, b) => a.max(b))
    if !issues.any(i => i.field == "AsShotNeutral") {
      issues.push({
        field: "AsShotNeutral",
        message: if peak == 0.0 {
          "ignoring an all-zero neutral"
        } else {
          "zero response, limiting gain to 1000"
        },
      })
    }
    if peak == 0.0 {
      []
    } else {
      neutral
    }
  } else {
    neutral
  }
  let white_xy = if white_xy.contains(0.0) {
    if !issues.any(i => i.field == "AsShotWhiteXY") {
      issues.push({
        field: "AsShotWhiteXY",
        message: "ignoring a white point with a zero coordinate",
      })
    }
    []
  } else {
    white_xy
  }
  if white_xy is [x, y] {
    guard neutral.is_empty() else {
      raise Invalid("conflicting as-shot white balance tags")
    }
    guard x > 0.0 && y > 0.0 && x + y < 1.0 else {
      raise Invalid("invalid AsShotWhiteXY")
    }
  }
  {
    ..camera,
    neutral,
    white_xy,
    analog,
    baseline_ev: self.baseline_exposure(issues),
  }
}

///|
fn Ifd::camera(
  self : Ifd,
  dir : Ifd,
  profile_index : Int32,
  common : Camera,
  matched : Bool,
  issues : Array[CompatibilityIssue],
) -> Camera raise DngError {
  let channels = common.analog.length()
  // Unused reduction matrices must not create a second or third light.
  if channels <= 3 {
    for i, tag in [50725, 50726, 52538] {
      if dir.entries.get(tag) is Some(at) &&
        (
          channels < 3 ||
          dir.entry_count(at) != 9 ||
          dir.file.short(at + 2) != 10
        ) {
        issues.push({
          field: profile_field(profile_index, "ReductionMatrix\{i + 1}"),
          message: "unexpected reduction matrix for \{channels} planes, ignoring tag",
        })
      }
    }
  }
  let profile1 = dir.profile(self, profile_index, 0, matched, channels, issues)
  let profile2 = if [50722, 50779, 50965].any(tag => dir.entries.contains(tag)) ||
    (channels > 3 && dir.entries.contains(50726)) ||
    (profile_index == 0 && self.entries.contains(50724)) {
    let second = dir.profile(self, profile_index, 1, matched, channels, issues)
    if (
        !second.color.is_empty() ||
        (dir.entries.contains(50778) && dir.entries.contains(50779))
      ) &&
      (profile1.kelvin() == 0.0 || second.kelvin() == 0.0) {
      let slot = if profile1.kelvin() == 0.0 { 1 } else { 2 }
      let field = profile_field(profile_index, "CalibrationIlluminant\{slot}")
      if !issues.any(i => i.field == field) {
        issues.push({
          field,
          message: "unknown illuminant, disabling interpolation",
        })
      }
      // For a broken pair the SDK retains the first color matrix.
      if profile1.color.is_empty() {
        Some(second)
      } else {
        None
      }
    } else {
      Some(second)
    }
  } else {
    None
  }
  let profile3 = if dir.entries.contains(52529) || dir.entries.contains(52531) {
    let third = dir.profile(self, profile_index, 2, matched, channels, issues)
    if profile2 is Some(second) &&
      !profile1.color.is_empty() &&
      !second.color.is_empty() &&
      !third.color.is_empty() &&
      profile1.illuminant != 0 &&
      second.illuminant != 0 &&
      third.illuminant != 0 {
      // Count usable matrices. A short third matrix can have a directory
      // entry even though the transform cannot use it.
      for
        (family, a, b, c) in [
          ("ForwardMatrix", profile1.forward, second.forward, third.forward),
          (
            "ReductionMatrix",
            profile1.reduction,
            second.reduction,
            third.reduction,
          ),
        ] {
        if a.length() != b.length() || a.length() != c.length() {
          if profile_index > 0 {
            raise Invalid("incomplete triple-illuminant calibration")
          }
          issues.push({
            field: profile_field(profile_index, family),
            message: "three calibrations require matching sets of matrices",
          })
        }
      }
      ignore(calibration_points(profile1, second, third))
      Some(third)
    } else {
      // Missing or unreadable third light/matrix: interpolate the original
      // pair instead of passing an empty matrix to the three-light solver.
      let name = if third.color.is_empty() {
        "ColorMatrix3"
      } else {
        "CalibrationIlluminant3"
      }
      let field = profile_field(profile_index, name)
      if !issues.any(i => i.field == field) {
        issues.push({
          field,
          message: "incomplete three-light calibration, ignoring third group",
        })
      }
      None
    }
  } else {
    if dir.entries.contains(52532) ||
      (channels > 3 && dir.entries.contains(52538)) {
      issues.push({
        field: profile_field(profile_index, "CalibrationIlluminant3"),
        message: "missing third light, ignoring its matrices",
      })
    }
    None
  }
  {
    ..common,
    profile1,
    profile2,
    profile3,
    // The selected embedded profile shifts the camera exposure in stops.
    baseline_ev: common.baseline_ev +
    dir.exposure_value(
      51109,
      profile_field(profile_index, "BaselineExposureOffset"),
      issues,
    ),
  }
}

///|
// DNG 1.7.1 pp. 27, 99. The entries are SHORTs, but the indices can
// exceed 16 bits. Validate the full range here and defer the copy to decode.
fn Ifd::linearization(self : Ifd) -> (Int32, Int32) raise DngError {
  guard self.entries.contains(50712) else { return (0, 0) }
  let (_, n, pos) = self.field(50712, [3])
  (n, pos)
}

///|
// A short final strip ends at the image boundary. TIFF tiles always
// include padding out to their full dimensions, even when compressed.
fn Storage::stored_rows(
  self : Storage,
  i : Int32,
  image_height : Int32,
) -> Int32 {
  if self.tiled {
    self.height
  } else {
    self.height.min(image_height - i % self.blocks_per_plane * self.height)
  }
}

///|
fn Storage::row_bytes(self : Storage, bits : Int32, planes : Int32) -> Int32 {
  (self.width * planes * bits + 7) / 8
}

///|
fn Storage::sector(self : Storage, i : Int32) -> Int32 {
  let pos = if self.source_offsets.is_empty() {
    self.offsets[i]
  } else {
    (self.source_offsets[i] % 4096UL).to_int()
  }
  jpeg_alignment(pos, self.counts[i])
}

///|
fn short_active_strip(
  width : Int32,
  height : Int32,
  active : Rect,
  declared : UInt64,
  to_eof : UInt64,
) -> Bool {
  active.x == 0 &&
  active.width < width &&
  active.height == height &&
  declared == (2 * active.width * height).to_uint64() &&
  to_eof == (2 * width * height).to_uint64()
}

///|
fn Ifd::layout(
  self : Ifd,
  width : Int32,
  height : Int32,
  bits : Int32,
  compression : Int32,
  active : Rect,
  tables : Array[(Int32, Int32)],
  samples_per_pixel : Int32,
  planar : Bool,
  sample_format : Int32,
  source_offsets : Array[UInt64],
  registered_preview~ : Bool = false,
  baseline_preview~ : Bool = false,
  skip_payload~ : Bool = false,
  file_size? : Int32,
  copied? : Parsed,
  chroma? : Chroma,
  issues? : Array[CompatibilityIssue],
) -> (Storage, Sof3Info?, Int32?) raise DngError {
  let planes = if planar { 1 } else { samples_per_pixel }
  // DNG 1.7.1 p. 21 restricts the image, not just each JPEG XL stream.
  if compression == 52546 && !(samples_per_pixel is (1 | 3)) {
    raise Unsupported("JPEG XL requires one or three image planes")
  }
  // DNG pp. 18, 21. Only the semantic-mask use of 34892 mandates SOF0.
  let baseline_only = compression == 34892 && self.scalar(262) == 52527
  let tiled = [322, 323, 324, 325].any(tag => self.entries.contains(tag))
  let (w, h) = if tiled {
    guard ![273, 278, 279].any(tag => self.entries.contains(tag)) else {
      raise Invalid("mixed TIFF strip and tile tags")
    }
    let w = self.scalar(322)
    let h = self.scalar(323)
    guard w > 0 && h > 0 else { raise Invalid("zero tile dimension") }
    // A single padded tile can be larger than the whole sensor.
    guard fits_image_size(w, h) else {
      raise Unsupported("tile too large: \{w}x\{h}")
    }
    (w, h)
  } else {
    // Missing RowsPerStrip or UINT32_MAX means a single strip.
    let r = self.numbers(278, 1, [3, 4], default=[height.to_double()])[0]
    let rows = r.min(height.to_double()).to_int()
    guard rows > 0 else { raise Invalid("zero RowsPerStrip") }
    // A few phones set RowsPerStrip to 1 for one full-frame JPEG.
    // DctFrame::open still checks its dimensions against the IFD below.
    if baseline_preview &&
      !planar &&
      rows < height &&
      self.single_preview_strip() {
      (width, height)
    } else {
      (width, rows)
    }
  }
  guard w <= MAX_IMAGE_SAMPLES / h / planes else {
    raise Unsupported("too many samples in padded tile")
  }
  // The number of blocks cannot exceed the validated sensor sample count.
  let across = 1 + (width - 1) / w
  let blocks_per_plane = across * (1 + (height - 1) / h)
  let n = if planar {
    blocks_per_plane * samples_per_pixel
  } else {
    blocks_per_plane
  }
  guard n <= 1_000_000 else { raise Unsupported("too many tiles") }
  let offsets = self.ints(if tiled { 324 } else { 273 }, n)
  let counts = self.ints(if tiled { 325 } else { 279 }, n)
  let length = file_size.unwrap_or(self.file.data.length())
  if file_size is Some(_) {
    // A writer can read back the prefix separately from the main image.
    // All directories, other images and tables must fit in the prefix.
    guard (!planar || copied is Some(_)) &&
      compression is (1 | 7 | 8 | 34892 | 52546) &&
      offsets.is_sorted() &&
      offsets[0] == self.file.data.length() else {
      raise Unsupported(
        "expected ordered image blocks immediately after the header",
      )
    }
  }
  // Some cameras count only active columns despite storing the complete
  // sensor. Accept this exact mismatch only when the offset and EOF also
  // prove the full stride. Check the *entire* span against all IFDs below.
  let recovered_strip_size = file_size is None &&
    planes == 1 &&
    !tiled &&
    n == 1 &&
    compression == 1 &&
    bits == 16 &&
    short_active_strip(
      width,
      height,
      active,
      counts[0].to_uint64(),
      (self.file.data.length() - offsets[0]).to_uint64(),
    )
  if recovered_strip_size {
    counts[0] = 2 * width * height
  } else if self.nv21_bytes > 0 {
    counts[0] = self.nv21_bytes
  }
  // Some Blackmagic tiles store two CFA rows per 12-bit SOF1 scanline.
  // Require the same frame type and geometry for every tile.
  let cfa_dct = compression == 7 &&
    bits == 12 &&
    tiled &&
    samples_per_pixel == 1 &&
    self.scalar(262) == 32803 &&
    (if file_size is Some(_) {
      copied is Some(src) && src.layout.cfa_dct
    } else {
      jpeg_frame_marker(self.file.data, offsets[0], counts[0]) == 0xc1
    })
  // Compression 7 also carries lossless RGB previews. Read the marker
  // before choosing DCT tables and validate every block with that codec.
  let dct_preview = baseline_preview &&
    (
      self.scalar(262) != 2 ||
      jpeg_frame_marker(self.file.data, offsets[0], counts[0]) != 0xc3
    )
  let layout = Storage::{
    wider_sof3: false,
    lossy_jxl: false,
    // Match the SDK's 8-bit stage 1 output for camera pixels. A rendered
    // preview still needs its color conversion, which can amplify noise.
    dither_jxl8: compression == 52546 &&
    bits == 8 &&
    self.scalar(262) is (32803 | 34892),
    jpeg_tables: if compression is (7 | 34892) {
      self.jpeg_tables(compression == 7 && !dct_preview && !cfa_dct, cfa_dct~)
    } else {
      None
    },
    baseline_preview: dct_preview,
    cfa_dct,
    chroma,
    tiled,
    width: w,
    height: h,
    across,
    blocks_per_plane,
    block_planes: planes,
    offsets,
    source_offsets,
    counts,
    recovered_strip_size,
  }
  let kind = if tiled { "tile" } else { "strip" }
  if compression == 1 &&
    chroma is Some(k) &&
    (width % k.sx != 0 || height % k.sy != 0 || w % k.sx != 0 || h % k.sy != 0) {
    raise Invalid("unaligned YCbCr image or block dimensions")
  }
  // NV21 stores a full luma plane followed by half as many chroma bytes.
  let stride = if self.nv21_bytes > 0 {
    w / 2 * 3
  } else {
    layout.row_bytes(bits, planes)
  }
  // Preserve scan order for decoding, even when stored out of order.
  let physical = Array::makei(n, i => i)
  if !offsets.is_sorted() {
    physical.sort_by_key(i => offsets[i])
  }
  if !registered_preview {
    tables.sort_by_key(interval => interval.0)
  }
  let mut index = 0
  let mut first = None
  let mut wider_sof3 = false
  // The writer stores narrow codes right-aligned in a full byte or word.
  // Each arriving JPEG XL block must match this declared output layout.
  let mut jxl_bits = if file_size is Some(_) && compression == 52546 {
    // Only a prefix is available. The caller will compare each block and
    // re-check its frame precision before decoding it.
    if copied is Some(src) {
      src.meta.jxl_bits
    } else {
      Some(if bits == 8 { 8 } else { 16 })
    }
  } else {
    None
  }
  let padded = Ref(false)
  let lossy_jxl = Ref(false)
  let mut end = 8
  for i in physical {
    let offset = offsets[i]
    let count = counts[i]
    guard count > 0 && offset >= 8 && offset <= length - count else {
      raise Invalid("\{kind} \{i} outside file or empty")
    }
    guard offset >= end else { raise Invalid("overlapping \{kind}s") }
    end = offset + count
    while index < tables.length() && tables[index].1 <= offset {
      index += 1
    }
    // The raw layout sorted all reservations, including each auxiliary image's
    // own blocks. Skip exactly one matching range. A second or partial
    // overlap still belongs to metadata or a different image.
    if registered_preview {
      guard index < tables.length() && tables[index] == (offset, end) else {
        raise Invalid("auxiliary image overlaps TIFF metadata or a preview")
      }
      index += 1
    }
    guard index == tables.length() || end <= tables[index].0 else {
      raise Invalid("\{kind} \{i} overlaps TIFF metadata or a preview")
    }
    if compression == 1 {
      let rows = layout.stored_rows(i, height)
      let expected = if chroma is Some(k) && k.sx > 1 {
        let cells = w / k.sx * (rows / k.sy)
        let samples = if planar {
          if i < blocks_per_plane {
            w * rows
          } else {
            cells
          }
        } else {
          w * rows + 2 * cells
        }
        if k.nv16_offset > 0 {
          2 * k.nv16_offset
        } else {
          samples * (bits / 8)
        }
      } else {
        stride * rows
      }
      let extra = count - expected
      // Counts include any trailer. Only the stored dimensions determine
      // the row stride. The overlap and bounds checks cover the full count.
      guard extra >= 0 else {
        raise Invalid("invalid byte count for \{kind} \{i}")
      }
      // A shortened 4:4:4 or a padded semiplanar strip may look like
      // 4:2:0 with a trailer. Require the exact count for this layout.
      if extra > 0 &&
        chroma is Some(k) &&
        !tiled &&
        n == 1 &&
        (k.sx > 1 || !self.entries.contains(530)) {
        raise Invalid("ambiguous uncompressed YCbCr strip size")
      }
      // Preserve the established single packed strip convention.
      let packed_trailer = !tiled &&
        n == 1 &&
        bits < 16 &&
        extra < rows.min(stride)
      if extra > 0 && !packed_trailer {
        padded.val = true
      }
    } else if file_size is Some(_) || skip_payload {
      // Streaming and preview selection leave these blocks for decoding.
      continue
    } else if compression == 8 {
      check_deflate(
        self.file.data[offset:end],
        stride * layout.stored_rows(i, height),
      )
    } else if compression == 52546 {
      let depth = check_jxl(
        self.file.data[offset:end],
        w,
        layout.stored_rows(i, height),
        bits,
        planes,
        sample_format~,
        padded~,
        lossy=lossy_jxl,
      ) catch {
        Unsupported(msg) => raise Unsupported("\{kind} \{i}: \{msg}")
        Invalid(msg) => raise Invalid("\{kind} \{i}: \{msg}")
        e => raise e
      }
      if jxl_bits is Some(previous) && previous != depth {
        raise Invalid("inconsistent JPEG XL precision between blocks")
      }
      jxl_bits = Some(depth)
    } else if compression == 34892 || dct_preview || cfa_dct {
      let (width, rows) = layout.jpeg_size(i, layout.stored_rows(i, height))
      ignore(
        DctFrame::open(
          self.file.data,
          offset,
          count,
          width,
          rows,
          planes~,
          sector=layout.sector(i),
          preview=dct_preview,
          cfa_dct~,
          baseline_only~,
          shared?=layout.jpeg_tables,
        ),
      )
    } else {
      // Share the first-SOS checks between info and decode. A few bytes
      // of malformed JPEG must not trigger a full sensor allocation.
      let (width, rows) = layout.jpeg_size(i, layout.stored_rows(i, height))
      let header = check_sof3(
        self.file.data,
        offset,
        count,
        width,
        rows,
        bits,
        planes~,
        sector=layout.sector(i),
        shared?=layout.jpeg_tables,
        chroma?=layout.chroma,
        issues?,
      )
      wider_sof3 = wider_sof3 || header.precision > bits
      if i == 0 {
        first = Some(header)
      }
    }
  }
  if padded.val && issues is Some(notes) {
    layout.note_padding(notes)
  }
  ({ ..layout, wider_sof3, lossy_jxl: lossy_jxl.val, }, first, jxl_bits)
}

///|
// Keep the original directories available during image selection only.
priv struct DngFile {
  root : Ifd
  raw : Ifd
  other : Array[Ifd]
  extra : Array[Ifd]
  reserved : Array[(Int32, Int32)]
  main : Parsed
}

///|
fn DngFile::open(data : Bytes) -> DngFile raise DngError {
  let (index, reserved) = TagIndex::open(data)
  index.parse_image(reserved)
}

///|
fn TagIndex::parse_image(
  index : TagIndex,
  reserved : Array[(Int32, Int32)],
  file_size? : Int32,
  copied? : Parsed,
) -> DngFile raise DngError {
  let { root, raw, other, .. } = index
  let issues = []
  let extra = []
  for base in root.profile_offsets(issues) {
    let dir = extra_profile(root.file.data, base, reserved) catch {
      Invalid(_) => {
        ignored_profile(issues, base)
        continue
      }
      e => raise e
    }
    extra.push(dir)
  }
  let main = parse_ifds(
    root,
    raw,
    reserved,
    extra~,
    other~,
    file_size?,
    copied?,
    capture=index.capture(issues),
  )
  main.meta.compatibility.issues.append(issues)
  { root, raw, reserved, extra, other, main, }
}

///|
fn parse_dng(
  data : Bytes,
  decode_masks~ : Bool = false,
) -> Parsed raise DngError {
  let file = DngFile::open(data)
  if decode_masks {
    file.with_masks()
  } else {
    file.main
  }
}

///|
fn DngFile::with_masks(file : DngFile) -> Parsed raise DngError {
  let parsed = file.main
  {
    ..parsed,
    masks: semantic_masks(
      file.other,
      parsed.mask_names(),
      parsed,
      reserved=file.reserved,
    ),
  }
}

///|
fn parse_ifds(
  root : Ifd,
  raw : Ifd,
  tables : Array[(Int32, Int32)],
  capture~ : CaptureInfo,
  registered_preview~ : Bool = false,
  parent? : Metadata,
  profile_source? : Ifd,
  preview_gain~ : Double = 1.0,
  other~ : Array[Ifd] = [],
  extra~ : Array[Ifd] = [],
  source_offsets~ : Array[UInt64] = [],
  file_size? : Int32,
  copied? : Parsed,
) -> Parsed raise DngError {
  let position = raw.position
  let fits = position <= 0x7fffffffL
  let width = raw.scalar(256)
  let height = raw.scalar(257)
  let linear = raw.scalar(262) == 34892
  let planes = raw.scalar(277, default=1)
  let compression = raw.scalar(259, default=1)
  guard compression == 1 ||
    compression == 7 ||
    compression == 8 ||
    compression == 52546 ||
    (compression == 34892 && linear) else {
    let kind = if linear { "LinearRaw" } else { "CFA" }
    raise Unsupported(
      "compression \{compression} in \{width}x\{height} \{kind} image",
    )
  }
  guard planes > 0 && planes <= 16 else {
    raise Unsupported("unexpected SamplesPerPixel")
  }
  guard width <= MAX_IMAGE_SAMPLES / height / planes else {
    raise Unsupported("too many stored samples")
  }
  let depths = raw.ints(258, planes)
  let bits = depths[0]
  guard depths.all(d => d == bits) else {
    raise Unsupported("unequal channel depths")
  }
  guard compression != 34892 || bits == 8 else {
    raise Unsupported("lossy JPEG requires 8-bit LinearRaw")
  }
  let formats = if raw.entries.contains(339) {
    raw.ints(339, planes)
  } else {
    Array::make(planes, 1)
  }
  let sample_format = formats[0]
  guard formats.all(v => v == sample_format) else {
    raise Unsupported("mixed SampleFormat values")
  }
  match sample_format {
    1 => {
      guard bits >= 8 && bits <= 32 else {
        raise Unsupported("BitsPerSample \{bits}, expected 8 to 32")
      }
      guard compression != 8 || bits is (8 | 16 | 32) else {
        raise Unsupported(
          "Deflate integer RAW requires 8-, 16- or 32-bit samples",
        )
      }
      guard bits <= 16 || compression == 1 || compression == 8 else {
        raise Unsupported("JPEG integer samples must fit in 16 bits")
      }
    }
    3 => {
      guard bits == 16 || bits == 24 || bits == 32 else {
        raise Unsupported("floating-point samples require 16, 24 or 32 bits")
      }
      guard compression == 1 ||
        compression == 8 ||
        (compression == 52546 && bits == 16) else {
        raise Unsupported("floating-point compression \{compression}")
      }
    }
    _ => raise Unsupported("SampleFormat \{sample_format}")
  }
  guard raw.scalar(266, default=1) == 1 else {
    raise Unsupported("non-default FillOrder")
  }
  let planar_configuration = raw.scalar(284, default=1)
  guard planar_configuration is (1 | 2) else {
    raise Invalid("invalid PlanarConfiguration")
  }
  let sub_tile = if raw.entries.contains(50974) {
    raw.ints(50974, 2)
  } else {
    [1, 1]
  }
  let sub_tile_rows = sub_tile[0]
  let sub_tile_cols = sub_tile[1]
  guard sub_tile_rows > 0 && sub_tile_cols > 0 else {
    raise Invalid("zero SubTileBlockSize")
  }
  let predictor = raw.scalar(317, default=1)
  if predictor != 1 {
    guard compression == 8 else { raise Invalid("Predictor requires Deflate") }
    guard (sample_format == 1 && predictor is (2 | 34892 | 34893)) ||
      (sample_format == 3 && predictor is (3 | 34894 | 34895)) else {
      raise Unsupported(
        "Predictor \{predictor} with SampleFormat \{sample_format}",
      )
    }
  }
  let row_interleave_factor = raw.scalar(50975, default=1)
  let column_interleave_factor = raw.scalar(52547, default=1)
  guard row_interleave_factor >= 1 && row_interleave_factor <= height else {
    raise Invalid("RowInterleaveFactor outside image height")
  }
  guard column_interleave_factor >= 1 && column_interleave_factor <= width else {
    raise Invalid("ColumnInterleaveFactor outside image width")
  }
  let versions = root.version(
    row_interleave_factor,
    column_interleave_factor,
    sub_tile_rows > 1 || sub_tile_cols > 1,
    compression,
    sample_format,
  )
  let directory = if root.entries.contains(274) { root } else { raw }
  let orientation = directory.display_orientation(versions.issues)
  let cfa = if linear {
    Cfa::{ kind: NoCFA, dim: [], pattern: [], colors: [], layout: 1, }
  } else {
    raw.cfa()
  }
  let color_planes = if linear { planes } else { cfa.colors.length() }
  let bayer = cfa.kind
  let (active, crop, default_crop_origin, default_crop_size) = raw.geometry(
    width,
    height,
    issues=versions.issues,
    enhanced?=parent,
  )
  let default_scale = if parent is Some(m) &&
    raw.inherits(50718, "DefaultScale", versions.issues) {
    m.default_scale
  } else {
    raw.numbers(50718, 2, [5], default=[1.0, 1.0])
  }
  let best_quality_scale = if parent is Some(m) &&
    raw.inherits(50780, "BestQualityScale", versions.issues) {
    m.best_quality_scale
  } else {
    raw.numbers(50780, 1, [5], default=[1.0])[0]
  }
  guard default_scale.all(v => v > 0.0) && best_quality_scale > 0.0 else {
    raise Invalid("DefaultScale and BestQualityScale must be positive")
  }
  let levels = raw.levels(bits, planes, sample_format, active, versions.issues)
  let (linearization_entries, table_offset) = raw.linearization()
  guard sample_format != 3 || linearization_entries == 0 else {
    raise Unsupported("LinearizationTable requires integer indices")
  }
  let lens = raw.lens(
    active,
    width,
    height,
    planes~,
    bayer~,
    bits~,
    linear_u16=sample_format == 1 && bits <= 16,
    color_planes~,
  )
  let signature = annotation(
    versions.issues,
    "CameraCalibrationSignature",
    None,
    () => Some(root.text(50931)),
  )
  let shot = annotation(versions.issues, "AsShotProfileName", "", () => {
    root.text(50934)
  })
  let (profiles, selected_profile, profile_dirs, colorimetric_reference) = root.camera_profiles(
    profile_source.unwrap_or(raw),
    extra,
    signature,
    shot,
    color_planes,
    cfa.colors,
    active,
    versions.issues,
    preview_gain~,
  )
  let selected = profiles[selected_profile]
  let icc = root.embedded_icc(color_planes, cfa.colors, versions.issues)
  let (layout, first_sof3, jxl_bits) = raw.layout(
    width,
    height,
    bits,
    compression,
    active,
    tables,
    planes,
    planar_configuration == 2,
    sample_format,
    source_offsets,
    registered_preview~,
    file_size?,
    copied?,
    issues=versions.issues,
  )
  guard sub_tile_rows <= layout.height && sub_tile_cols <= layout.width else {
    raise Invalid("SubTileBlockSize exceeds block dimensions")
  }
  if layout.cfa_dct {
    versions.issues.push({
      field: "Compression",
      message: "nonstandard 12-bit CFA JPEG SOF1, expected lossless SOF3",
    })
  }
  if compression == 8 && sample_format == 1 && bits != 32 {
    // Adobe reports a DNG conformance error but decodes these TIFF widths.
    versions.issues.push({
      field: "Compression",
      message: "nonstandard \{bits}-bit integer Deflate RAW, expected 32 bits",
    })
  }
  if layout.jpeg_tables is Some(jpeg) && jpeg.has_dri {
    versions.issues.push({
      field: "JPEGTables",
      message: "ignored DRI because each JPEG block resets its restart interval",
    })
  }
  // WhiteLevel is measured *after* linearization (DNG 1.7.1 p. 99).
  // A table may expand narrow codes to the entire 16-bit range.
  if sample_format == 1 &&
    linearization_entries == 0 &&
    levels.white.any(v => v > (0xffff_ffffU >> (32 - bits)).to_double()) {
    if jxl_bits is Some(depth) && depth != bits {
      raise Invalid("JPEG XL WhiteLevel exceeds BitsPerSample")
    }
    versions.issues.push({
      field: "WhiteLevel",
      message: "exceeds BitsPerSample range without a LinearizationTable",
    })
  }
  let (jxl_distance, jxl_effort, jxl_decode_speed) = raw.jxl_parameters(
    compression,
    versions.issues,
  )
  let n = layout.offsets.length()
  let (rows_per_strip, strip_count, tile_width, tile_height, tile_count) = if layout.tiled {
    (0, 0, layout.width, layout.height, n)
  } else {
    (layout.height, n, 0, 0, 0)
  }
  let make = annotation(versions.issues, "Make", "", () => root.text(271))
  let model = annotation(versions.issues, "Model", "", () => root.text(272))
  let mut marker = None
  let mut points = 0
  let mut rectangles = 0
  for ops in [lens.full.stored, lens.full.linear, lens.full.rgb] {
    for op in ops {
      if op is Repair(b, _) {
        if marker is None {
          marker = b.marker
        }
        points += b.point_count
        rectangles += b.rect_count
      }
    }
  }
  let mut warp_planes = 0
  for op in lens.full.rgb {
    if op is Deform(w, _) {
      warp_planes = w.curves.length().max(warp_planes)
    }
  }
  fn sensor_bounds(plan : OpcodePlan) -> Rect? {
    let b = plan.bounds
    if b == active.raster() && plan.raw.x == 0 && plan.raw.y == 0 {
      None
    } else {
      Some({
        ..b,
        x: b.x + active.x + plan.raw.x,
        y: b.y + active.y + plan.raw.y,
      })
    }
  }
  if active.width != width || active.height != height {
    guard versions.reader >= 0x01010000U else {
      raise Invalid("non-default ActiveArea requires DNGBackwardVersion >= 1.1")
    }
    versions.uses("masked pixels", 0x01010000U)
  }
  if cfa.layout >= 6 {
    versions.uses("CFALayout", 0x01030000U)
  }
  if raw.entries.contains(52525) || root.entries.contains(52525) {
    versions.uses("ProfileGainTableMap", 0x01060000U, required=false)
  }
  versions.opcodes(lens.lists)
  versions.profiles(profile_dirs, profiles, color_planes)
  let auxiliary = auxiliary_info(other, orientation, versions~)
  // As in the SDK, a bad rectangle invalidates the entire optional list.
  // ActiveArea and the rectangle count limit remain strict.
  let masked_areas = raw.masked_areas(width, height, active) catch {
    Invalid(message) => {
      versions.issues.push({
        field: "MaskedAreas",
        message: "\{message}, ignoring all masked rectangles",
      })
      []
    }
    e => raise e
  }
  let compatibility = versions.report(root, raw)
  // Before 1.1, category 16 in lossless JPEG included extra bits.
  let legacy = versions.file < 0x01010000U
  let meta = Metadata::{
    make,
    model: if model.is_empty() {
      capture.unique_camera_model.unwrap_or("")
    } else {
      model
    },
    version: compatibility.file_version,
    compatibility,
    width,
    height,
    little_endian: raw.file.le,
    big_tiff: raw.big,
    ifd_offset: if fits {
      position.to_int()
    } else {
      -1
    },
    ifd_offset64: if fits {
      None
    } else {
      Some(position)
    },
    bits,
    sample_format,
    compression,
    predictor,
    planar_configuration,
    sub_tile_rows,
    sub_tile_cols,
    row_interleave_factor,
    column_interleave_factor,
    first_sof3,
    jxl_bits,
    jxl_distance,
    jxl_effort,
    jxl_decode_speed,
    recovered_strip_size: layout.recovered_strip_size,
    rows_per_strip,
    strip_count,
    tile_width,
    tile_height,
    tile_count,
    linearization_entries,
    hue_sat_maps: selected.info.hue_sat_maps,
    profile_gain_version: selected.info.profile_gain_version,
    profile_gain_dims: selected.info.profile_gain_dims,
    bad_pixel_constant: match marker {
      Some(code) if code <= 0x7fff_ffffU => Some(code.reinterpret_as_int())
      _ => None
    },
    bad_pixel_marker: marker,
    bad_point_count: points,
    bad_rect_count: rectangles,
    polynomial_count: lens.full.linear.filter(op => op is Curve(_)).length(),
    gain_map_count: lens.full.linear.filter(op => op is Multiply(_)).length(),
    vignette_count: lens.full.rgb.filter(op => op is Radial(_)).length(),
    rgb_gain_map_count: lens.full.rgb.filter(op => op is Multiply(_)).length(),
    warp_planes,
    opcode_lists: lens.lists,
    opcode_bounds: sensor_bounds(lens.full),
    required_bounds: sensor_bounds(lens.required),
    lens_optional: lens.lists.any(ops => {
      ops.any(op => op.applied && !op.required_only)
    }),
    lens_required: lens.lists.any(ops => ops.any(op => op.required_only)),
    samples_per_pixel: planes,
    color_planes,
    bayer,
    cfa_repeat_dim: cfa.dim,
    cfa_pattern: cfa.pattern,
    cfa_plane_color: cfa.colors,
    cfa_layout: cfa.layout,
    black: levels.base,
    black_repeat_dim: levels.repeat,
    black_delta_h: levels.horizontal,
    black_delta_v: levels.vertical,
    black_max: levels.peak,
    white: levels.white[0],
    white_levels: levels.white,
    active,
    crop,
    default_crop_origin,
    default_crop_size,
    default_user_crop: raw.user_crop(parent, versions.issues),
    masked_areas,
    hints: raw.sensor_hints(
      root,
      color_planes,
      versions.issues,
      main=profile_source is None,
    ),
    sequence: annotation(versions.issues, "ImageSequenceInfo", None, () => {
      root.image_sequence()
    }),
    capture,
    image_stats: annotation(versions.issues, "ImageStats", None, () => {
      raw.image_stats(color_planes)
    }),
    default_scale,
    best_quality_scale,
    orientation,
    camera: selected.camera,
    camera_calibration_signature: signature.unwrap_or(""),
    colorimetric_reference,
    as_shot_profile_name: shot,
    camera_profiles: profiles.map(p => p.info),
    selected_profile,
    as_shot_icc: icc.shot.map(p => p.info),
    current_icc: icc.current.map(p => p.info),
    icc_warnings: icc.warnings,
    auxiliary,
    depth: annotation(versions.issues, "DepthInfo", None, () => {
      root.depth_info(auxiliary)
    }),
    proxy: root.proxy_info(
      raw,
      default_crop_size,
      default_scale,
      best_quality_scale,
      versions.issues,
    ),
  }
  guard meta.render_geometry(false) is Some(_) &&
    meta.render_geometry(true) is Some(_) else {
    raise Unsupported("scaled crop is empty or exceeds image limits")
  }
  { meta, layout, legacy, lens, profiles, icc, masks: [], table_offset, }
}

///|
/// Read metadata and validate the main image layout without allocating a
/// pixel buffer. Malformed input raises `Invalid`, and unsupported features
/// of the main image raise `Unsupported` even if a preview is available.
///
/// ```mbt check
/// test {
///   let meta = @moondng.inspect_dng(example_dng())
///   assert_eq((meta.width, meta.height), (4, 4))
/// }
/// ```
pub fn inspect_dng(data : Bytes) -> Metadata raise DngError {
  parse_dng(data).meta
}
