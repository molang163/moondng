// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// Directory and length of a metadata packet. Read the original bytes
/// with tag_bytes. A MakerNote may depend on offsets in the original file.
#derive(Debug, ToJson)
pub struct MetadataPacket {
  directory : String
  tag : Int32
  kind : String
  byte_count : UInt64
}

///|
/// Signed decimal degrees, meters above sea level and the GPS date as stored.
/// Unknown coordinates (including 0/0 or absent hemisphere) stay absent.
/// An interrupted fix (status "V") has no usable location. Original
/// GPS fields are always available through tag_bytes.
#derive(Debug, ToJson)
pub struct GpsInfo {
  status : String?
  latitude : Double?
  longitude : Double?
  altitude : Double?
  date : String?
}

///|
/// Camera and capture fields. Dedicated Exif values take precedence over
/// TIFF/EP fields in IFD0. Exposure time is in seconds, lens lengths in mm.
/// lens_info is [shortest, longest, f-number at shortest, f-number at longest].
/// copyright and editor_copyright hold the photographer and editor notices.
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
fn Ifd::lens_info(self : Ifd, tag : Int32) -> Array[Double?] raise DngError {
  guard self.nonempty(tag) else { return [] }
  let (_, _, pos) = self.field(tag, [5], count=4)
  Array::makei(4, i => self.file.optional_ratio(pos + 8 * i, tag))
}

///|
fn Ifd::gps_info(self : Ifd) -> GpsInfo raise DngError {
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
    let (_, _, at) = self.field(tag, [5], count=3)
    guard self.file.optional_ratio(at, tag) is Some(d) &&
      self.file.optional_ratio(at + 8, tag) is Some(m) &&
      self.file.optional_ratio(at + 16, tag) is Some(s) else {
      return None
    }
    let value = d + (m + s / 60.0) / 60.0
    guard m < 60.0 && s < 60.0 && value <= limit else {
      raise Invalid("out-of-range GPS coordinate")
    }
    Some(if direction == minus { -value } else { value })
  }
  let status = self.label(9)
  let date = self.label(29)
  if status is Some("V") {
    return { status, latitude: None, longitude: None, altitude: None, date, }
  }
  let altitude = if self.nonempty(6) {
    let (_, _, pos) = self.field(6, [5], count=1)
    let code = if self.nonempty(5) {
      self.ints(5, 1, types=[1, 3])[0]
    } else {
      0
    }
    let a = self.file.optional_ratio(pos, 6)
    match code {
      0 => a
      1 => a.map(v => -v)
      _ => None
    }
  } else {
    None
  }
  {
    status,
    latitude: degrees(2, "N", "S", 90.0),
    longitude: degrees(4, "E", "W", 180.0),
    altitude,
    date,
  }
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
      guard ok else { raise Invalid("invalid type for \{kind} packet") }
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
  for name, dir in self.dirs {
    if exif_directory(name) && dir.next != 0 {
      issues.push({
        field: "\{name}.next",
        message: "ignoring unexpected nonzero Exif NextIFD",
      })
    }
    for at in dir.shadowed {
      issues.push({
        field: "\{name}.\{dir.file.short(at)}",
        message: "duplicate tag, using the last entry",
      })
    }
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
    let (_, _, pos) = dir.field(tag, [5], count=1)
    dir.file.optional_ratio(pos, tag)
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
  fn sensitivity() -> UInt32? raise DngError {
    let value = short(34855)
    if value is Some(n) && n > 0 && n < 65535 {
      return Some(n.reinterpret_as_uint())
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
          return Some(extended)
        }
      }
    }
    if value == Some(65535) {
      Some(65535U)
    } else {
      None
    }
  }
  fn positive(tag : Int32) -> Double? raise DngError {
    guard number(tag) is Some(n) && n > 0.0 else { return None }
    Some(n)
  }
  // Prefer the measured quantities. Some cameras supply only APEX Tv or Av.
  let focal = positive(37386)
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
  let safety = if root.entries.contains(50741) {
    root.ints(50741, 1, types=[3])[0]
  } else {
    0
  }
  guard safety <= 1 else { raise Invalid("invalid MakerNoteSafety") }
  let packets = self.packets(compact~)
  let owner = if !compact && root.nonempty(50740) {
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
  let (copyright, editor_copyright) = root.copyrights()
  let gps = match self.dirs.get("gps") {
    Some(dir) => Some(dir.gps_info())
    None => None
  }
  {
    unique_camera_model: root.label(50708),
    localized_camera_model: root.label(50709),
    camera_serial_number: if root.nonempty(50735) {
      root.label(50735)
    } else {
      source(42033).label(42033)
    },
    lens_info: if root.nonempty(50736) {
      root.lens_info(50736)
    } else {
      source(42034).lens_info(42034)
    },
    lens_make: source(42035).label(42035),
    lens_model: source(42036).label(42036),
    lens_serial_number: source(42037).label(42037),
    exposure_time: exposure(33434, 37377),
    f_number: exposure(33437, 37378),
    iso: sensitivity(),
    exposure_bias: number(37380),
    focal_length: focal,
    focal_length_35mm: match short(41989) {
      Some(0) => None
      n => n
    },
    flash: short(37385),
    metering_mode: short(37383),
    date_time_original: source(36867).label(36867),
    offset_time_original: source(36881).label(36881),
    date_time: root.label(306),
    description: root.label(270),
    software: root.label(305),
    artist: root.label(315),
    copyright,
    editor_copyright,
    gps,
    maker_note_safe: safety == 1,
    private_owner: owner,
    raw_data_unique_id: id.identifier(50781),
    raw_image_digest: digest(50972, "RawImageDigest"),
    new_raw_image_digest: digest(51111, "NewRawImageDigest"),
    original_raw_file_digest: digest(50973, "OriginalRawFileDigest"),
    original_raw_file_name: root.label(50827),
    packets,
    iptc: root.iptc(),
  }
}
