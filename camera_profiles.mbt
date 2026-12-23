// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// The primary camera profile has index zero. Empty strings or lists
/// indicate missing tags. Names are taken directly from the file.
#derive(Debug, ToJson)
pub struct CameraProfileInfo {
  name : String
  group : String
  copyright : String
  embed_policy : Int32
  calibration_signature : String
  default_black_render : Int32
  baseline_ev : Double
  hdr : Bool
  max_output_hint : Double?
  illuminants : Array[Int32]
  hue_sat_maps : Int32
  look_dims : Array[Int32]
  tone_points : Int32
  profile_gain_version : Int32
  profile_gain_dims : Array[Int32]
  rgb_tables : Array[String]
  sequential : Bool
}

///|
priv struct CameraProfile {
  info : CameraProfileInfo
  camera : Camera
  hue_sat : HueSatMaps?
  gain : ProfileGainTable?
  look : HueSatMaps?
  curve : ProfileCurve?
  rgb : RgbTables?
}

///|
// DNG p. 48. Each embedded profile has a CR header, its own byte order
// and classic (32-bit) relative offsets, including inside BigTIFF files.
fn profile_header(data : Bytes, base : Int32) -> (Tiff, UInt64) raise DngError {
  guard base >= 0 && base <= data.length() - 8 else {
    raise Invalid("truncated camera profile header")
  }
  let le = match data[base:base + 2] {
    b"II" => true
    b"MM" => false
    _ => raise Invalid("invalid camera profile byte order")
  }
  let file = Tiff::{ data, le, }
  guard file.short(base + 2) == 0x4352 else {
    raise Invalid("invalid camera profile magic")
  }
  let pos = file.word(base + 4).reinterpret_as_uint().to_uint64()
  guard pos >= 8UL else {
    raise Invalid("invalid camera profile directory offset")
  }
  (file, pos)
}

///|
fn Ifd::profile_offsets(self : Ifd) -> Array[UInt64] raise DngError {
  guard self.entries.contains(50933) else { return [] }
  let (kind, n, pos) = self.field(50933, if self.big { [4, 16] } else { [4] })
  guard n <= 63 else { raise Unsupported("too many embedded camera profiles") }
  let addresses = []
  for i in 0..<n {
    let p = if kind == 16 {
      self.file.uint64(pos + 8 * i)
    } else {
      self.file.word(pos + 4 * i).reinterpret_as_uint().to_uint64()
    }
    guard p >= (if self.big { 16UL } else { 8UL }) && !addresses.contains(p) else {
      raise Invalid("invalid or repeated camera profile offset")
    }
    addresses.push(p)
  }
  addresses
}

///|
fn Ifd::extra_profiles(
  self : Ifd,
  tables : Array[(Int32, Int32)],
) -> Array[Ifd] raise DngError {
  let data = self.file.data
  self
  .profile_offsets()
  .map(p => {
    guard p <= data.length().to_uint64() else {
      raise Invalid("camera profile outside file")
    }
    let base = p.to_int()
    let (file, pos) = profile_header(data, base)
    guard pos <= (data.length() - base).to_uint64() else {
      raise Invalid("camera profile IFD outside file")
    }
    let dir = file.directory(base + pos.to_int(), false, base~)
    guard dir.next == 0 else {
      raise Invalid("unexpected chained camera profile IFD")
    }
    tables.push((base, base + 8))
    dir.reserve_metadata(tables)
    dir
  })
}

///|
let profile_table_tags : Array[Int32] = [
  50831, 50833, 50938, 50939, 52537, 50940, 50982, 52543, 52544, 52525,
]

///|
fn Ifd::camera_profiles(
  root : Ifd,
  raw : Ifd,
  extra : Array[Ifd],
  planes : Int32,
  colors : Array[Int32],
  active : Rect,
  preview_gain~ : Double = 1.0,
) -> (Array[CameraProfile], Int32) raise DngError {
  let shot = root.text(50934)
  let mut selected = 0
  let profiles : Array[CameraProfile] = []
  // A small file can point many profiles at the same tables. Limit the
  // combined payload before expanding HSV values into doubles.
  let mut budget = 134217728
  for index, dir in [root] + extra {
    let name = dir.text(50936)
    guard extra.is_empty() || !name.is_empty() else {
      raise Invalid("multiple embedded profiles require ProfileName")
    }
    if !shot.is_empty() &&
      name == shot &&
      !profiles.any(p => p.info.name == shot) {
      selected = index
    }
    for tag in profile_table_tags {
      if dir.entries.get(tag) is Some(at) &&
        dir.payload(at, dir.file.short(at + 2)) is Some((_, _, n)) {
        guard n <= budget else {
          raise Unsupported("camera profile tables exceed 128 MiB")
        }
        budget -= n
      }
    }
    let policy = if dir.entries.contains(50941) {
      dir.ints(50941, 1, types=[4])[0]
    } else {
      0
    }
    let black = if dir.entries.contains(51110) {
      dir.ints(51110, 1, types=[4])[0]
    } else {
      0
    }
    guard policy <= 3 && black <= 1 else {
      raise Invalid("invalid profile embed policy or black render hint")
    }
    let camera = root.camera(dir, planes).rgb_order(colors)
    // The reduced RAW already includes RawToPreviewGain (p. 67).
    // Remove it at rendering time, leaving decoded samples untouched.
    let camera = if preview_gain == 1.0 {
      camera
    } else {
      { ..camera, baseline_ev: camera.baseline_ev - @math.log2(preview_gain), }
    }
    let lights = [camera.profile1.illuminant]
    if camera.profile2 is Some(b) {
      lights.push(b.illuminant)
    }
    if camera.profile3 is Some(c) {
      lights.push(c.illuminant)
    }
    let (hdr, hint) = dir.dynamic_range()
    let hue_sat = dir.hue_sat_maps(hdr)
    let look = dir.hue_sat_maps(hdr, look=true)
    let curve = dir.profile_curve(hdr)
    // DNG p. 88: the selected profile overrides IFD 0, which overrides
    // Raw IFD v1. Share the default tables when an override is absent.
    let gain = if dir.entries.contains(52544) {
      dir.profile_gain_table(active)
    } else if index > 0 {
      profiles[0].gain
    } else if raw.entries.contains(52525) {
      raw.profile_gain_table(active)
    } else {
      root.profile_gain_table(active)
    }
    let rgb = if index > 0 && !dir.entries.contains(52543) {
      profiles[0].rgb
    } else {
      dir.rgb_tables()
    }
    let info : CameraProfileInfo = {
      name,
      group: dir.text(52552),
      copyright: dir.text(50942),
      embed_policy: policy,
      calibration_signature: dir.text(50932),
      default_black_render: black,
      baseline_ev: camera.baseline_ev,
      hdr,
      max_output_hint: hint,
      illuminants: lights,
      hue_sat_maps: hue_sat.map(m => m.tables.length()).unwrap_or(0),
      look_dims: look.map(m => [m.hues, m.sats, m.values]).unwrap_or([]),
      tone_points: curve.map(m => m.x.length()).unwrap_or(0),
      profile_gain_version: gain.map(m => m.version).unwrap_or(0),
      profile_gain_dims: gain.map(m => [m.rows, m.cols, m.levels]).unwrap_or([]),
      rgb_tables: rgb.map(m => m.names.copy()).unwrap_or([]),
      sequential: rgb.map(m => m.sequential).unwrap_or(false),
    }
    profiles.push({ info, camera, hue_sat, gain, look, curve, rgb, })
  }
  (profiles, selected)
}

///|
/// Select another embedded profile without re-reading or copying samples.
/// Indices correspond to meta.camera_profiles. The original stays usable.
pub fn RawImage::with_profile(
  self : RawImage,
  index : Int32,
) -> RawImage raise DngError {
  guard index >= 0 && index < self.profiles.length() else {
    raise InvalidOption("camera profile index out of range")
  }
  let p = self.profiles[index]
  let meta = {
    ..self.meta,
    selected_profile: index,
    camera: p.camera,
    hue_sat_maps: p.info.hue_sat_maps,
    profile_gain_dims: p.info.profile_gain_dims,
    profile_gain_version: p.info.profile_gain_version,
  }
  { ..self, meta, }
}

///|
fn RawImage::chosen(self : RawImage) -> CameraProfile {
  self.profiles[self.meta.selected_profile]
}

///|
fn Parsed::mask_names(self : Parsed) -> Array[String] {
  let names = []
  for profile in self.profiles {
    for name in profile.info.rgb_tables {
      if !name.is_empty() && !names.contains(name) {
        names.push(name)
      }
    }
  }
  names
}
