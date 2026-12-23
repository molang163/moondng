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
#derive(Debug, ToJson)
pub struct GpsInfo {
  latitude : Double?
  longitude : Double?
  altitude : Double?
  date : String?
}

///|
/// Camera and capture fields. Dedicated Exif values take precedence over
/// TIFF/EP fields in IFD0. Exposure time is in seconds, lens lengths in mm.
/// lens_info is [shortest, longest, f-number at shortest, f-number at longest].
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
  iso : Int32?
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
    latitude: degrees(2, "N", "S", 90.0),
    longitude: degrees(4, "E", "W", 180.0),
    altitude,
    date: self.label(29),
  }
}

///|
fn Ifd::identifier(self : Ifd, tag : Int32) -> String? raise DngError {
  guard self.entries.contains(tag) else { return None }
  let (_, _, pos) = self.field(tag, [1], count=16)
  Some(@hex.encode(self.file.data[pos:pos + 16]))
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
    for
      (tag, kind) in [
        (700, "xmp"),
        (33723, "iptc"),
        (37500, "maker-note"),
        (50740, "private"),
        (50828, "original"),
      ] {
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
  compact~ : Bool = false,
  owner? : String,
) -> CaptureInfo raise DngError {
  let root = self.root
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
    dir.numbers(tag, 1, if tag == 37380 { [10, 5] } else { [5] }).get(0)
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
    exposure_time: number(33434),
    f_number: number(33437),
    iso: short(34855),
    exposure_bias: number(37380),
    focal_length: number(37386),
    focal_length_35mm: short(41989),
    flash: short(37385),
    metering_mode: short(37383),
    date_time_original: source(36867).label(36867),
    offset_time_original: source(36881).label(36881),
    date_time: root.label(306),
    description: root.label(270),
    software: root.label(305),
    artist: root.label(315),
    copyright: root.label(33432),
    gps,
    maker_note_safe: safety == 1,
    private_owner: owner,
    raw_data_unique_id: id.identifier(50781),
    raw_image_digest: root.identifier(50972),
    new_raw_image_digest: root.identifier(51111),
    original_raw_file_digest: root.identifier(50973),
    original_raw_file_name: root.label(50827),
    packets,
    iptc: root.iptc(),
  }
}
