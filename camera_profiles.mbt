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
  // Index before skipping malformed profiles.
  slot : Int32
  info : CameraProfileInfo
  camera : Camera
  color_error : DngError?
  preview_gain : Double
  hue_sat : HueSatMaps?
  gain : ProfileGainTable?
  ignored_gain2 : Bool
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
// A file can point many profiles at the same payload. Charge every table
// before expanding any of them, including the v1 map in a separate raw IFD.
fn Ifd::check_profile_budget(
  root : Ifd,
  raw : Ifd,
  extra : Array[Ifd],
  limit : Int32,
) -> Unit raise DngError {
  let mut remaining = limit
  fn charge(dir : Ifd, tag : Int32) -> Unit raise DngError {
    if dir.entries.get(tag) is Some(at) &&
      dir.payload(at, dir.file.short(at + 2)) is Some((_, _, n)) {
      guard n <= remaining else {
        raise Unsupported("camera profile tables exceed 128 MiB")
      }
      remaining -= n
    }
  }
  if raw.position != root.position {
    charge(raw, 52525)
  }
  for dir in [root] + extra {
    for tag in profile_table_tags {
      charge(dir, tag)
    }
  }
}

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
// A damaged primary calibration still describes an image with a known
// number of planes. Do not invent a color transform for it.
fn Camera::uncalibrated(planes : Int32) -> Camera {
  {
    analog: Array::make(planes, 1.0),
    neutral: [],
    white_xy: [],
    baseline_ev: 0.0,
    profile1: {
      illuminant: 0,
      illuminant_xy: [],
      color: [],
      calibration: [],
      forward: [],
      reduction: [],
    },
    profile2: None,
    profile3: None,
  }
}

///|
fn Ifd::profile_code(
  self : Ifd,
  tag : Int32,
  field : String,
  issues : Array[CompatibilityIssue],
) -> Int32 raise DngError {
  guard self.entries.get(tag) is Some(at) else { return 0 }
  let value = self.ints(tag, 1, types=[3, 4])[0]
  if self.file.short(at + 2) == 3 {
    issues.push({ field, message: "using SHORT in place of LONG", })
  }
  value
}

///|
// A profile may live in IFD 0, in an embedded CR directory, or in a
// separate DCP file. Camera calibration and white balance come from the
// negative in all three cases.
priv struct ProfileReader {
  root : Ifd
  raw : Ifd
  planes : Int32
  colors : Array[Int32]
  active : Rect
  preview_gain : Double
  signature : String?
  common : Camera
  common_error : DngError?
}

///|
fn ProfileReader::read(
  self : ProfileReader,
  dir : Ifd,
  slot : Int32,
  profiles : Array[CameraProfile],
  issues : Array[CompatibilityIssue],
  multiple~ : Bool,
  shot~ : String = "",
) -> CameraProfile raise DngError {
  let {
    root,
    raw,
    planes,
    colors,
    active,
    preview_gain,
    signature,
    common,
    common_error,
  } = self
  let index = profiles.length()
  let label = annotation(issues, profile_field(index, "ProfileName"), "", () => {
    dir.text(50936)
  })
  let name = if label.is_empty() && multiple {
    if !dir.entries.contains(50936) ||
      !issues.any(i => i.field == profile_field(index, "ProfileName")) {
      issues.push({
        field: profile_field(index, "ProfileName"),
        message: "missing name in multi-profile DNG, using Embedded",
      })
    }
    "Embedded"
  } else {
    label
  }
  let policy_field = profile_field(index, "ProfileEmbedPolicy")
  let black_field = profile_field(index, "DefaultBlackRender")
  // A malformed policy must never confer permission to copy a profile.
  let policy = annotation(issues, policy_field, 2, () => {
    dir.profile_code(50941, policy_field, issues)
  })
  let black = annotation(issues, black_field, 0, () => {
    dir.profile_code(51110, black_field, issues)
  })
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
  let profile_signature = annotation(
    issues,
    profile_field(index, "ProfileCalibrationSignature"),
    None,
    () => Some(dir.text(50932)),
  )
  let matched = signature is Some(_) && signature == profile_signature
  // Only color conversion depends on these fields. Directory and payload
  // bounds have already been checked. A broken CR is skipped by the caller.
  let mut color_error = common_error
  let (camera, hdr, hint) = try {
    let camera = root
      .camera(dir, index, common, matched, issues)
      .rgb_order(colors)
    if index > 0 &&
      planes > 1 &&
      [50721, 50722, 52531].any(tag => dir.entries.contains(tag)) &&
      camera.profile1.color.is_empty() &&
      !(camera.profile2 is Some(second) && !second.color.is_empty()) {
      raise Invalid("no usable ColorMatrix")
    }
    let (hdr, hint) = dir.dynamic_range(index, issues)
    (camera, hdr, hint)
  } catch {
    e if index == 0 => {
      issues.push({ field: "CameraProfile", message: Show::to_string(e), })
      color_error = Some(e)
      (common.rgb_order(colors), false, None)
    }
    e => raise e
  }
  // Validate the default choice up front. Other named styles (including
  // monochrome projections) are checked only when explicitly requested.
  if planes >= 2 && (index == 0 || (!shot.is_empty() && name == shot)) {
    for light in [Some(camera.profile1), camera.profile2, camera.profile3] {
      if light is Some(p) && !p.color.is_empty() {
        check_profile(p, planes) catch {
          e if index == 0 =>
            issues.push({ field: "CameraProfile", message: Show::to_string(e), })
          e => raise e
        }
      }
    }
  }
  let lights = [camera.profile1.illuminant]
  if camera.profile2 is Some(b) {
    lights.push(b.illuminant)
  }
  if camera.profile3 is Some(c) {
    lights.push(c.illuminant)
  }
  let hue_sat = dir.hue_sat_maps(
    hdr,
    index,
    issues,
    triple=camera.profile3 is Some(_),
  )
  let look = dir.hue_sat_maps(hdr, index, issues, look=true)
  let curve = dir.profile_curve(hdr, index, issues)
  // DNG p. 88: the selected profile overrides IFD 0, which overrides
  // Raw IFD v1. Share the default tables when an override is absent.
  let has_gain2 = dir.entries.contains(52544)
  let mut gain = if has_gain2 {
    optional_profile_table(
      issues,
      profile_field(index, "ProfileGainTableMap2"),
      report => dir.profile_gain_table(active, 52544, report),
    )
  } else {
    None
  }
  // DCP export copies this directory, not the fallback used for rendering.
  let ignored_gain2 = has_gain2 && gain is None
  if gain is None {
    if index > 0 {
      gain = profiles[0].gain
    } else {
      let sources = if raw.position == root.position {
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
    calibration_signature: profile_signature.unwrap_or(""),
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
  {
    slot,
    info,
    camera,
    color_error,
    preview_gain,
    hue_sat,
    gain,
    ignored_gain2,
    look,
    curve,
    rgb,
  }
}

///|
fn Ifd::common_camera(
  root : Ifd,
  planes : Int32,
  issues : Array[CompatibilityIssue],
) -> (Camera, Int32, DngError?) {
  let empty = Camera::uncalibrated(planes)
  let mut common_error = None
  let common = root.as_shot(empty, issues) catch {
    e => {
      issues.push({ field: "Camera", message: Show::to_string(e), })
      common_error = Some(e)
      empty
    }
  }
  let reference = try {
    let code = if root.entries.contains(50879) {
      root.ints(50879, 1, types=[3])[0]
    } else {
      0
    }
    guard code <= 2 else { raise Invalid("invalid ColorimetricReference") }
    code
  } catch {
    e => {
      issues.push({
        field: "ColorimetricReference",
        message: Show::to_string(e),
      })
      common_error = Some(e)
      0
    }
  }
  (common, reference, common_error)
}

///|
fn Ifd::camera_profiles(
  root : Ifd,
  raw : Ifd,
  extra : Array[Ifd],
  signature : String?,
  shot : String,
  planes : Int32,
  colors : Array[Int32],
  active : Rect,
  issues : Array[CompatibilityIssue],
  preview_gain~ : Double = 1.0,
) -> (Array[CameraProfile], Int32, Array[Ifd], Int32) raise DngError {
  root.check_profile_budget(raw, extra, 134217728)
  let (common, reference, common_error) = root.common_camera(planes, issues)
  let reader = ProfileReader::{
    root,
    raw,
    planes,
    colors,
    active,
    preview_gain,
    signature,
    common,
    common_error,
  }
  let mut selected = 0
  let profiles : Array[CameraProfile] = []
  let dirs = []
  for slot, dir in [root] + extra {
    let warnings = []
    let profile = reader.read(
      dir,
      slot,
      profiles,
      warnings,
      multiple=!extra.is_empty(),
      shot~,
    ) catch {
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
  (profiles, selected, dirs, reference)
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
  let meta = self.meta.select_profile(self.profiles[index], index)
  { ..self, meta, pending: None, }
}

///|
fn Metadata::select_profile(
  self : Metadata,
  p : CameraProfile,
  index : Int32,
) -> Metadata {
  {
    ..self,
    selected_profile: index,
    camera: p.camera,
    hue_sat_maps: p.info.hue_sat_maps,
    profile_gain_dims: p.info.profile_gain_dims,
    profile_gain_version: p.info.profile_gain_version,
  }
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
