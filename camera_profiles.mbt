// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// Summarizes an embedded camera profile, including its calibration
/// illuminants and baseline exposure in stops. The primary profile is at
/// index zero. Empty strings or lists indicate missing tags, and unnamed
/// profiles in a set use "Embedded".
///
/// ```mbt check
/// test {
///   let meta = @moondng.inspect_dng(example_dng())
///   let primary = meta.camera_profiles[0]
///   assert_eq(primary.illuminants, [21])
/// }
/// ```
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
  preview_gain : Double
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
fn ignored_profile(issues : Array[CompatibilityIssue], offset : UInt64) -> Unit {
  issues.push({
    field: "ExtraCameraProfiles",
    message: "ignored invalid or repeated profile at offset \{offset}",
  })
}

///|
fn Ifd::profile_offsets(
  self : Ifd,
  issues : Array[CompatibilityIssue],
) -> Array[UInt64] raise DngError {
  guard self.entries.contains(50933) else { return [] }
  let (kind, n, pos) = self.field(50933, if self.big { [4, 16] } else { [4] }) catch {
    Invalid(message) => {
      issues.push({ field: "ExtraCameraProfiles", message, })
      return []
    }
    e => raise e
  }
  guard n <= 63 else { raise Unsupported("too many embedded camera profiles") }
  let addresses = []
  for i in 0..<n {
    let p = if kind == 16 {
      self.file.uint64(pos + 8 * i)
    } else {
      self.file.word(pos + 4 * i).reinterpret_as_uint().to_uint64()
    }
    guard p >= (if self.big { 16UL } else { 8UL }) && !addresses.contains(p) else {
      ignored_profile(issues, p)
      continue
    }
    addresses.push(p)
  }
  addresses
}

///|
fn extra_profile(
  data : Bytes,
  p : UInt64,
  tables : Array[(Int32, Int32)],
) -> Ifd raise DngError {
  guard p <= data.length().to_uint64() else {
    raise Invalid("camera profile outside file")
  }
  let base = p.to_int()
  let (file, pos) = profile_header(data, base)
  tables.push((base, base + 8))
  guard pos <= (data.length() - base).to_uint64() else {
    raise Invalid("camera profile IFD outside file")
  }
  let dir = file.directory(base + pos.to_int(), false, base~)
  guard dir.next == 0 else {
    raise Invalid("unexpected chained camera profile IFD")
  }
  dir.reserve_metadata(tables)
  dir
}

///|
let profile_table_tags : Array[Int32] = [
  50831, 50833, 50938, 50939, 52537, 50940, 50982, 52543, 52544, 52525,
]

///|
fn profile_field(index : Int32, field : String) -> String {
  if index == 0 {
    field
  } else {
    "profile-\{index}.\{field}"
  }
}

///|
// Directory parsing has already checked each payload against the file.
// Recover locally from a malformed table inside that span, including in
// extra profiles. Keep the other calibration data.
fn[T] optional_profile_table(
  issues : Array[CompatibilityIssue],
  field : String,
  read : ((String) -> Unit) -> T raise DngError,
) -> T? {
  fn report(message : String) -> Unit {
    issues.push({ field, message, })
  }
  Some(read(report)) catch {
    Invalid(reason) | Unsupported(reason) | InvalidOption(reason) => {
      report("\{reason}, ignored table")
      None
    }
  }
}

///|
fn Ifd::camera_profiles(
  root : Ifd,
  raw : Ifd,
  extra : Array[Ifd],
  planes : Int32,
  colors : Array[Int32],
  active : Rect,
  issues : Array[CompatibilityIssue],
  preview_gain~ : Double = 1.0,
) -> (Array[CameraProfile], Int32, Array[Ifd]) raise DngError {
  let shot = root.text(50934)
  let baseline = root.baseline_exposure(issues)
  let mut selected = 0
  let profiles : Array[CameraProfile] = []
  fn read(
    dir : Ifd,
    issues : Array[CompatibilityIssue],
  ) -> CameraProfile raise DngError {
    let index = profiles.length()
    let label = dir.text(50936)
    let name = if label.is_empty() && !extra.is_empty() {
      issues.push({
        field: profile_field(index, "ProfileName"),
        message: "missing name in multi-profile DNG, using Embedded",
      })
      "Embedded"
    } else {
      label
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
    // Report the actual code. In particular, an unknown embed policy
    // cannot be interpreted as permission to copy the profile.
    if policy > 3 {
      issues.push({
        field: profile_field(index, "ProfileEmbedPolicy"),
        message: "unknown embed policy \{policy}",
      })
    }
    if black > 1 {
      issues.push({
        field: profile_field(index, "DefaultBlackRender"),
        message: "unknown black render hint \{black}",
      })
    }
    let camera = root
      .camera(dir, index, planes, baseline, issues)
      .rgb_order(colors)
    // A malformed sole matrix in an extra profile must not hide the main
    // one. ICC-based profiles can omit ColorMatrix altogether.
    if index > 0 &&
      planes > 1 &&
      (dir.entries.contains(50721) || dir.entries.contains(50722)) &&
      camera.profile1.color.is_empty() &&
      !(camera.profile2 is Some(second) && !second.color.is_empty()) {
      raise Invalid("no usable ColorMatrix")
    }
    let lights = [camera.profile1.illuminant]
    if camera.profile2 is Some(b) {
      lights.push(b.illuminant)
    }
    if camera.profile3 is Some(c) {
      lights.push(c.illuminant)
    }
    let (hdr, hint) = dir.dynamic_range(index, issues)
    let hue_sat = dir.hue_sat_maps(hdr, index, issues)
    let look = dir.hue_sat_maps(hdr, index, issues, look=true)
    let curve = dir.profile_curve(hdr, index, issues)
    // DNG p. 88: the selected profile overrides IFD 0, which overrides
    // Raw IFD v1. Share the default tables when an override is absent.
    let mut gain = if dir.entries.contains(52544) {
      optional_profile_table(
        issues,
        profile_field(index, "ProfileGainTableMap2"),
        report => dir.profile_gain_table(active, 52544, report),
      )
    } else {
      None
    }
    if gain is None {
      if index > 0 {
        gain = profiles[0].gain
      } else {
        let sources = if raw.offset == root.offset {
          [raw]
        } else {
          [raw, root]
        }
        for source in sources {
          if source.entries.contains(52525) {
            gain = optional_profile_table(issues, "ProfileGainTableMap", report => {
              source.profile_gain_table(active, 52525, report)
            })
            if gain is Some(_) {
              break
            }
          }
        }
      }
    }
    let mut rgb = if dir.entries.contains(52543) {
      optional_profile_table(issues, profile_field(index, "RGBTables"), report => {
        dir.rgb_tables(report)
      })
    } else {
      None
    }
    if rgb is None && index > 0 {
      rgb = profiles[0].rgb
    }
    let info : CameraProfileInfo = {
      name,
      group: annotation(issues, profile_field(index, "ProfileGroupName"), "", () => {
        dir.text(52552)
      }),
      copyright: annotation(
        issues,
        profile_field(index, "ProfileCopyright"),
        "",
        () => dir.text(50942),
      ),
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
    { info, camera, preview_gain, hue_sat, gain, look, curve, rgb, }
  }
  // A small file can point many profiles at the same tables. Count even
  // discarded profiles toward the budget before expanding HSV values.
  let mut budget = 134217728
  let dirs = []
  for slot, dir in [root] + extra {
    for tag in profile_table_tags {
      if dir.entries.get(tag) is Some(at) &&
        dir.payload(at, dir.file.short(at + 2)) is Some((_, _, n)) {
        guard n <= budget else {
          raise Unsupported("camera profile tables exceed 128 MiB")
        }
        budget -= n
      }
    }
    let warnings = []
    let profile = read(dir, warnings) catch {
      Invalid(reason) | Unsupported(reason) if slot > 0 => {
        issues.push({
          field: "ExtraCameraProfiles",
          message: "ignored profile \{slot}: \{reason}",
        })
        continue
      }
      e => raise e
    }
    issues.append(warnings)
    if !shot.is_empty() &&
      profile.info.name == shot &&
      !profiles.any(p => p.info.name == shot) {
      selected = profiles.length()
    }
    dirs.push(dir)
    profiles.push(profile)
  }
  (profiles, selected, dirs)
}

///|
/// Select another embedded profile without re-reading or copying samples.
/// Indices correspond to meta.camera_profiles. The original stays usable.
/// An incomplete image gives a fresh header with no blocks received.
/// Raises InvalidOption if the profile index is out of range.
///
/// ```mbt check
/// test {
///   let raw = @moondng.decode(example_dng())
///   let primary = raw.with_profile(0)
///   assert_eq(primary.meta.selected_profile, 0)
/// }
/// ```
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
  { ..self, meta, pending: None, }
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
