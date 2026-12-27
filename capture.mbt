// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// A metadata packet's directory, tag and byte count. Use `tag_bytes` to
/// read the payload, keeping in mind that a MakerNote may refer to offsets
/// in the original file.
///
/// ```mbt check
/// test {
///   let packets = @moondng.inspect_dng(example_dng()).capture.packets
///   let originals = packets.filter(p => p.kind == "original")
///   assert_eq(originals.map(p => p.tag), [50828])
/// }
/// ```
#derive(Debug, ToJson)
pub struct MetadataPacket {
  directory : String
  tag : Int32
  kind : String
  byte_count : UInt64
}

///|
/// GPS coordinates in signed decimal degrees, altitude in meters above sea
/// level and date as stored. Unknown coordinates (0/0 or missing hemisphere)
/// and interrupted fixes (status "V") omit the location. Use `tag_bytes` to
/// read the original fields.
///
/// ```mbt check
/// test {
///   let gps = @moondng.inspect_dng(example_dng()).capture.gps
///   assert_eq(gps.bind(fix => fix.latitude), None)
/// }
/// ```
#derive(Debug, ToJson)
pub struct GpsInfo {
  status : String?
  latitude : Double?
  longitude : Double?
  altitude : Double?
  date : String?
}

///|
/// Camera and exposure metadata, with dedicated Exif values taking precedence
/// over TIFF/EP fields in IFD0. Exposure time is in seconds, exposure bias
/// in EV and focal lengths in mm.
///
/// When present, `lens_info` gives the shortest and longest focal lengths
/// followed by their respective f-numbers. `copyright` and `editor_copyright`
/// hold the photographer's and editor's notices.
///
/// When `iso` comes from an extended Exif field, pair `iso_tag` with `iso`
/// to pass the original sensitivity to `Caption::exif` in the edit package.
///
/// ```mbt check
/// test {
///   let capture = @moondng.inspect_dng(example_dng()).capture
///   assert_eq(capture.unique_camera_model, Some("Test"))
///   let sensitivity = match (capture.iso_tag, capture.iso) {
///     (Some(tag), Some(value)) => Some((tag, value))
///     _ => None
///   }
///   assert_eq(sensitivity, None)
/// }
/// ```
#derive(Debug, ToJson)
pub struct CaptureInfo {
  unique_camera_model : String?
  localized_camera_model : String?
  camera_serial_number : String?
  lens_info : Array[Double?]
  lens_make : String?
  lens_model : String?
  lens_serial_number : String?
  exposure_time : Double?
  f_number : Double?
  iso : UInt32?
  /// Extended Exif field used for iso, if any: SOS (34865), REI (34866)
  /// or ISO speed (34867). A plain PhotographicSensitivity has no such tag.
  iso_tag : Int32?
  exposure_bias : Double?
  focal_length : Double?
  focal_length_35mm : Int32?
  flash : Int32?
  metering_mode : Int32?
  date_time_original : String?
  offset_time_original : String?
  date_time : String?
  description : String?
  software : String?
  artist : String?
  copyright : String?
  editor_copyright : String?
  gps : GpsInfo?
  maker_note_safe : Bool
  private_owner : String?
  raw_data_unique_id : String?
  raw_image_digest : String?
  new_raw_image_digest : String?
  original_raw_file_digest : String?
  original_raw_file_name : String?
  packets : Array[MetadataPacket]
  iptc : Array[IptcDataset]
}

///|
fn Ifd::nonempty(self : Ifd, tag : Int32) -> Bool {
  self.entries.get(tag) is Some(at) && self.entry_count(at) > 0
}

///|
fn Ifd::label(self : Ifd, tag : Int32) -> String? raise DngError {
  guard self.nonempty(tag) else { return None }
  let text = self.text(tag)
  if text.is_empty() {
    None
  } else {
    Some(text)
  }
}

///|
// Exif 2.32 §4.6.4, Copyright: a single space in the first slot
// means only an editor's notice follows the NUL.
fn Ifd::copyrights(self : Ifd) -> (String?, String?) raise DngError {
  guard self.nonempty(33432) else { return (None, None) }
  let notices = self.text(33432, multiple=true).split("\u0000")
  fn notice() -> String? {
    guard notices.next() is Some(value) && !value.trim().is_empty() else {
      return None
    }
    Some(value.to_owned())
  }
  let photographer = notice()
  (photographer, notice())
}

///|
fn report_signed_ratio(
  issues : Array[CompatibilityIssue],
  field : String,
) -> Unit {
  issues.push({ field, message: "expected RATIONAL, read SRATIONAL", })
}

///|
fn Tiff::magnitude(
  self : Tiff,
  pos : Int32,
  tag : Int32,
  kind : Int32,
) -> Double? raise DngError {
  let result = self.optional_ratio(pos, tag, signed=kind == 10)
  if result is Some(x) && x < 0.0 {
    raise Invalid("negative magnitude in tag \{tag}")
  }
  result
}

///|
fn Ifd::lens_info(
  self : Ifd,
  tag : Int32,
  issues : Array[CompatibilityIssue],
) -> Array[Double?] raise DngError {
  guard self.nonempty(tag) else { return [] }
  let (kind, _, pos) = self.field(tag, [5, 10], count=4)
  let lens = Array::makei(4, i => self.file.magnitude(pos + 8 * i, tag, kind))
  if kind == 10 {
    report_signed_ratio(issues, "LensInfo")
  }
  lens
}

///|
fn Ifd::gps_info(
  self : Ifd,
  issues : Array[CompatibilityIssue],
) -> GpsInfo? raise DngError {
  let mut invalid_axes = 0
  fn degrees(
    tag : Int32,
    plus : String,
    minus : String,
    limit : Double,
  ) -> Double? raise DngError {
    guard self.nonempty(tag) &&
      self.label(tag - 1) is Some(direction) &&
      (direction == plus || direction == minus) else {
      return None
    }
    let (kind, _, at) = self.field(tag, [5, 10], count=3)
    let signed = kind == 10
    guard self.file.optional_ratio(at, tag, signed~) is Some(d) &&
      self.file.optional_ratio(at + 8, tag, signed~) is Some(m) &&
      self.file.optional_ratio(at + 16, tag, signed~) is Some(s) else {
      return None
    }
    let value = d + (m + s / 60.0) / 60.0
    guard d >= 0.0 &&
      m >= 0.0 &&
      m < 60.0 &&
      s >= 0.0 &&
      s < 60.0 &&
      value <= limit else {
      invalid_axes += 1
      raise Invalid("out-of-range GPS coordinate")
    }
    if signed {
      report_signed_ratio(
        issues,
        if tag == 2 {
          "GPSLatitude"
        } else {
          "GPSLongitude"
        },
      )
    }
    Some(if direction == minus { -value } else { value })
  }
  let status = self.label(9)
  let date = annotation(issues, "GPSDateStamp", None, () => self.label(29))
  if status is Some("V") {
    return Some({
      status,
      latitude: None,
      longitude: None,
      altitude: None,
      date,
    })
  }
  fn altitude() -> Double? raise DngError {
    guard self.nonempty(6) else { return None }
    let (kind, _, pos) = self.field(6, [5, 10], count=1)
    let code = if self.nonempty(5) {
      self.ints(5, 1, types=[1, 3])[0]
    } else {
      0
    }
    let a = self.file.magnitude(pos, 6, kind)
    if kind == 10 {
      report_signed_ratio(issues, "GPSAltitude")
    }
    match code {
      0 => a
      1 => a.map(v => -v)
      _ => None
    }
  }
  let latitude = annotation(issues, "GPSLatitude", None, () => {
    degrees(2, "N", "S", 90.0)
  })
  let longitude = annotation(issues, "GPSLongitude", None, () => {
    degrees(4, "E", "W", 180.0)
  })
  // Some drones store the same sentinel in all three coordinates while
  // waiting for a fix. Do not present that sentinel as a measured altitude.
  guard invalid_axes < 2 else { return None }
  Some({
    status,
    latitude,
    longitude,
    altitude: annotation(issues, "GPSAltitude", None, altitude),
    date,
  })
}

///|
fn Ifd::identifier(self : Ifd, tag : Int32) -> String? raise DngError {
  guard self.entries.contains(tag) else { return None }
  let types = if tag is (50972 | 50973 | 51111) { [1, 7] } else { [1] }
  let (_, _, pos) = self.field(tag, types, count=16)
  Some(@hex.encode(self.file.data[pos:pos + 16]))
}

///|
// A malformed annotation must not suppress either the pixels or unrelated
// fields. Commands that explicitly verify or extract data use strict readers.
fn[T] annotation(
  issues : Array[CompatibilityIssue],
  field : String,
  fallback : T,
  read : () -> T raise DngError,
) -> T {
  read() catch {
    Invalid(message) | Unsupported(message) | InvalidOption(message) => {
      issues.push({ field, message, })
      fallback
    }
  }
}

///|
// An opaque payload can be extracted even if it has no valid manufacturer
// header. Real Samsung and DJI files include unstructured binary data.
fn private_owner(prefix : BytesView) -> String? {
  guard prefix.find(b"\x00") is Some(n) &&
    n > 0 &&
    prefix[:n].iter().all(b => b >= 32 && b <= 126) else {
    return None
  }
  Some(@utf8.decode_lossy(prefix[:n]))
}

///|
fn TagIndex::packets(
  self : TagIndex,
  issues : Array[CompatibilityIssue],
  compact~ : Bool,
) -> Array[MetadataPacket] raise DngError {
  let packets = []
  for directory, dir in self.dirs {
    // Numbers in interoperability and manufacturer IFDs have their own
    // meaning. They remain accessible by directory and tag.
    if directory != "ifd0" &&
      directory != "raw" &&
      directory != "exif" &&
      !(directory.has_prefix("aux-") && !directory.contains(".")) {
      continue
    }
    for
      (tag, kind) in [
        (700, "xmp"),
        (33723, "iptc"),
        (37500, "maker-note"),
        (50740, "private"),
        (50828, "original"),
      ] {
      // OriginalRawFileDigest and the validated archive refer to IFD0.
      // A field with the same number elsewhere remains available by tag.
      if tag == 50828 && directory != "ifd0" {
        continue
      }
      guard dir.entries.get(tag) is Some(at) && dir.entry_count(at) != 0 else {
        continue
      }
      let ty = dir.file.short(at + 2)
      let ok = match tag {
        33723 => ty is (1 | 4 | 7)
        50828 => ty == 7
        50740 => ty == 1
        _ => ty is (1 | 7)
      }
      guard ok else {
        issues.push({
          field: "\{directory}.\{tag}",
          message: "invalid type for \{kind} packet",
        })
        continue
      }
      guard compact || dir.payload(at, ty) is Some(_) else {
        raise Invalid("\{kind} packet outside file")
      }
      let byte_count = dir.entry_count(at) *
        tiff_type_size(ty, dir.big).to_uint64()
      packets.push(MetadataPacket::{ directory, tag, kind, byte_count, })
    }
  }
  packets
}

///|
fn TagIndex::capture(
  self : TagIndex,
  issues : Array[CompatibilityIssue],
  compact~ : Bool = false,
  owner? : String,
) -> CaptureInfo raise DngError {
  let root = self.root
  if root.next_in_value {
    issues.push({
      field: "ifd0.next",
      message: "ignoring NextIFD inside a numeric tag value",
    })
  }
  for name, dir in self.dirs {
    if exif_directory(name) && dir.next != 0 {
      issues.push({
        field: "\{name}.next",
        message: "ignoring unexpected nonzero Exif NextIFD",
      })
    }
    dir.report_entries(name, issues)
  }
  fn source(tag : Int32) -> Ifd {
    if self.dirs.get("exif") is Some(dir) && dir.nonempty(tag) {
      dir
    } else {
      root
    }
  }
  fn number(tag : Int32) -> Double? raise DngError {
    let dir = source(tag)
    if !dir.nonempty(tag) {
      return None
    }
    if tag is (37377 | 37380) {
      return dir.numbers(tag, 1, [10, 5]).get(0)
    }
    let (kind, _, pos) = dir.field(tag, [5, 10], count=1)
    let value = if tag == 37378 {
      // An APEX aperture below zero is valid for a lens faster than f/1.
      dir.file.optional_ratio(pos, tag, signed=kind == 10)
    } else {
      dir.file.magnitude(pos, tag, kind)
    }
    if kind == 10 {
      let field = match tag {
        33434 => "ExposureTime"
        33437 => "FNumber"
        37378 => "ApertureValue"
        _ => "FocalLength"
      }
      report_signed_ratio(issues, field)
    }
    value
  }
  fn short(tag : Int32) -> Int32? raise DngError {
    let dir = source(tag)
    if !dir.nonempty(tag) {
      return None
    }
    let (_, count, pos) = dir.field(tag, [3])
    guard count == 1 || tag == 34855 else {
      raise Invalid("invalid count for Exif tag \{tag}")
    }
    Some(dir.file.short(pos))
  }
  // CIPA DC-X008 Annex G: a SHORT of 65535 may be saturated. Only use
  // long values designated by SensitivityType, never a different measure.
  fn sensitivity() -> (UInt32?, Int32?) raise DngError {
    let value = short(34855)
    if value is Some(n) && n > 0 && n < 65535 {
      return (Some(n.reinterpret_as_uint()), None)
    }
    let kind = short(34864).unwrap_or(0)
    let candidates = match kind {
      1 => [34865]
      2 => [34866]
      3 => [34867]
      4 => [34865, 34866]
      5 => [34867, 34865]
      6 => [34867, 34866]
      7 => [34867, 34865, 34866]
      _ => []
    }
    for tag in candidates {
      let dir = source(tag)
      if dir.nonempty(tag) {
        let (_, _, pos) = dir.field(tag, [4], count=1)
        let extended = dir.file.word(pos).reinterpret_as_uint()
        if extended > 0 && (value != Some(65535) || extended >= 65535) {
          return (Some(extended), Some(tag))
        }
      }
    }
    if value == Some(65535) {
      (Some(65535U), None)
    } else {
      (None, None)
    }
  }
  fn positive(tag : Int32) -> Double? raise DngError {
    guard number(tag) is Some(n) && n > 0.0 else { return None }
    Some(n)
  }
  // Prefer the measured quantities. Some cameras supply only APEX Tv or Av.
  let focal = annotation(issues, "FocalLength", None, () => positive(37386))
  fn exposure(tag : Int32, apex : Int32) -> Double? raise DngError {
    if positive(tag) is Some(n) {
      return Some(n)
    }
    guard number(apex) is Some(v) else { return None }
    // Lensless images often have zero for both aperture and focal length.
    if apex == 37378 && v == 0.0 && focal is None {
      return None
    }
    let n = @math.pow(2.0, if apex == 37377 { -v } else { v * 0.5 })
    if n.is_finite() && n > 0.0 {
      Some(n)
    } else {
      None
    }
  }
  fn maker_safe() -> Bool raise DngError {
    guard root.entries.contains(50741) else { return false }
    let safety = root.ints(50741, 1, types=[3])[0]
    guard safety <= 1 else { raise Invalid("invalid MakerNoteSafety") }
    safety == 1
  }
  let packets = self.packets(issues, compact~)
  fn has_packet(tag : Int32) -> Bool {
    packets.any(p => p.directory == "ifd0" && p.tag == tag)
  }
  let owner = if !compact && has_packet(50740) {
    let (_, n, pos) = root.field(50740, [1])
    private_owner(root.file.data[pos:pos + n.min(256)])
  } else {
    owner
  }
  let id = if root.entries.contains(50781) { root } else { self.raw }
  fn digest(tag : Int32, field : String) -> String? {
    let value = annotation(issues, field, None, () => root.identifier(tag))
    if value is Some(_) && root.file.short(root.entries[tag] + 2) == 7 {
      issues.push({ field, message: "expected BYTE, using 16 UNDEFINED bytes", })
    }
    value
  }
  fn label(dir : Ifd, tag : Int32) -> String? {
    annotation(issues, "tag \{tag}", None, () => dir.label(tag))
  }
  let (copyright, editor_copyright) = annotation(
    issues,
    "Copyright",
    (None, None),
    () => root.copyrights(),
  )
  let (iso, iso_tag) = annotation(issues, "ISO", (None, None), sensitivity)
  let gps = match self.dirs.get("gps") {
    Some(dir) =>
      annotation(issues, "GPSStatus", None, () => dir.gps_info(issues))
    None => None
  }
  {
    // VersionCheck reports this required field even if it is absent.
    unique_camera_model: root.label(50708) catch {
      _ => None
    },
    localized_camera_model: label(root, 50709),
    camera_serial_number: if root.nonempty(50735) {
      label(root, 50735)
    } else {
      label(source(42033), 42033)
    },
    lens_info: annotation(issues, "LensInfo", [], () => {
      if root.nonempty(50736) {
        root.lens_info(50736, issues)
      } else {
        source(42034).lens_info(42034, issues)
      }
    }),
    lens_make: label(source(42035), 42035),
    lens_model: label(source(42036), 42036),
    lens_serial_number: label(source(42037), 42037),
    exposure_time: annotation(issues, "ExposureTime", None, () => {
      exposure(33434, 37377)
    }),
    f_number: annotation(issues, "FNumber", None, () => exposure(33437, 37378)),
    iso,
    iso_tag,
    exposure_bias: annotation(issues, "ExposureBiasValue", None, () => {
      number(37380)
    }),
    focal_length: focal,
    focal_length_35mm: match
      annotation(issues, "FocalLengthIn35mmFilm", None, () => short(41989)) {
      Some(0) => None
      n => n
    },
    flash: annotation(issues, "Flash", None, () => short(37385)),
    metering_mode: annotation(issues, "MeteringMode", None, () => short(37383)),
    date_time_original: label(source(36867), 36867),
    offset_time_original: label(source(36881), 36881),
    date_time: label(root, 306),
    description: label(root, 270),
    software: label(root, 305),
    artist: label(root, 315),
    copyright,
    editor_copyright,
    gps,
    maker_note_safe: annotation(issues, "MakerNoteSafety", false, maker_safe),
    private_owner: owner,
    raw_data_unique_id: annotation(issues, "RawDataUniqueID", None, () => {
      id.identifier(50781)
    }),
    raw_image_digest: digest(50972, "RawImageDigest"),
    new_raw_image_digest: digest(51111, "NewRawImageDigest"),
    original_raw_file_digest: digest(50973, "OriginalRawFileDigest"),
    original_raw_file_name: label(root, 50827),
    packets,
    iptc: if has_packet(33723) {
      annotation(issues, "IPTC", [], () => root.iptc())
    } else {
      []
    },
  }
}
