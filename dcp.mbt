// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// Standalone profiles use the same CR header as ExtraCameraProfiles.
// Copy only profile fields. In particular, camera calibration, white
// balance, exposure and all image or private offsets stay with the DNG.
let dcp_fields : Array[Int32] = [
  50708, 50721, 50722, 50725, 50726, 50778, 50779, 50932, 50936, 50937, 50938, 50939,
  50940, 50941, 50942, 50964, 50965, 50981, 50982, 51107, 51108, 51109, 51110, 52529,
  52531, 52532, 52533, 52534, 52535, 52537, 52538, 52543, 52544, 52549, 52551, 52552,
]

///|
fn CameraProfile::check_dcp(
  self : CameraProfile,
  planes : Int32,
) -> Unit raise DngError {
  check_profile(self.camera.profile1, planes)
  if self.camera.profile2 is Some(second) {
    check_profile(second, planes)
  }
  if self.camera.profile3 is Some(third) {
    check_profile(third, planes)
  }
}

///|
fn DngFile::export_dcp(self : DngFile, index : Int32?) -> Bytes raise DngError {
  let i = index.unwrap_or(self.main.meta.selected_profile)
  guard i >= 0 && i < self.main.profiles.length() else {
    raise InvalidOption("camera profile index out of range")
  }
  let profile = self.main.profiles[i]
  // DNG 1.7.1 pp. 51–52. Policies 1 and 2 do not grant permission to
  // extract an embedded profile for processing a different negative.
  guard profile.info.embed_policy is (0 | 3) else {
    raise Unsupported(
      "ProfileEmbedPolicy does not allow copying this camera profile",
    )
  }
  profile.check_dcp(self.main.meta.color_planes)
  if profile.ignored_gain2 {
    raise Invalid("invalid ProfileGainTableMap2")
  }
  let dir = if profile.slot == 0 {
    self.root
  } else {
    self.extra[profile.slot - 1]
  }
  let fields = []
  for tag in dcp_fields {
    // An extra profile may be in the opposite byte order. Only the
    // byte string identifying the camera ever comes from another IFD.
    let source = if tag == 50708 && !dir.entries.contains(tag) {
      self.root
    } else {
      dir
    }
    if source.entries.get(tag) is Some(at) {
      let kind = source.file.short(at + 2)
      guard (tag != 50708 || kind is (1 | 2)) &&
        kind <= 12 &&
        source.payload(at, kind) is Some((count, pos, size)) else {
        raise Invalid("invalid camera profile field \{tag}")
      }
      fields.push((tag, kind, count, source.file.data[pos:pos + size]))
    }
  }
  let le = dir.file.le
  let out = @buffer.Buffer()
  fn short(v : Int32) -> Unit {
    if le {
      out.write_uint16_le(v.to_uint16())
    } else {
      out.write_uint16_be(v.to_uint16())
    }
  }
  fn word(v : Int32) -> Unit {
    if le {
      out.write_int_le(v)
    } else {
      out.write_int_be(v)
    }
  }
  short(if le { 0x4949 } else { 0x4d4d })
  short(0x4352)
  word(8)
  short(fields.length())
  let mut offset = 8 + 2 + 12 * fields.length() + 4
  for (tag, kind, count, bytes) in fields {
    short(tag)
    short(kind)
    word(count)
    if bytes.length() <= 4 {
      out.write_bytesview(bytes)
      for _ in bytes.length()..<4 {
        out.write_byte(0)
      }
    } else {
      guard bytes.length() <= 0x7ffffffe - offset else {
        raise Unsupported("camera profile too large")
      }
      word(offset)
      offset += bytes.length() + (bytes.length() & 1)
    }
  }
  word(0)
  for (_, _, _, bytes) in fields {
    if bytes.length() > 4 {
      out.write_bytesview(bytes)
      if bytes.length() % 2 != 0 {
        out.write_byte(0)
      }
    }
  }
  out.to_bytes()
}

///|
/// Extract one embedded DNG camera profile into a standalone DCP. The
/// zero-based index defaults to the selected profile. Only profiles with
/// a usable color matrix and a copying policy of 0 or 3 can be exported.
/// A malformed ProfileGainTableMap2 also prevents export.
pub fn export_dcp(source : Bytes, index? : Int32) -> Bytes raise DngError {
  DngFile::open(source).export_dcp(index)
}

///|
/// Export a DCP from a BigTIFF using the same ranges as inspect_dng_at.
pub async fn export_dcp_at(
  size : Int64,
  read_at : async (Int64, Int32) -> Bytes,
  index? : Int32,
) -> Bytes {
  let (_, file) = open_big(size, read_at)
  file.export_dcp(index)
}

///|
// Read while the file directories are still available. This keeps the
// negative's white balance and matching CameraCalibration matrices, and
// lets a DCP request semantic masks absent from the embedded profiles.
fn DngFile::with_dcp(
  self : DngFile,
  image : Parsed,
  dcp : Bytes,
) -> Parsed raise DngError {
  let dir = extra_profile(dcp, 0UL, [])
  let m = image.meta
  let model = dir.text(50708)
  guard model.is_empty() || m.capture.unique_camera_model == Some(model) else {
    raise InvalidOption("camera profile requires UniqueCameraModel '\{model}'")
  }
  self.root.check_profile_budget(self.raw, self.extra + [dir], 134217728)
  // The DNG reader already recorded any warnings about the shared fields.
  let (common, _, common_error) = self.root.common_camera(m.color_planes, [])
  let signature = annotation([], "CameraCalibrationSignature", None, () => {
    Some(self.root.text(50931))
  })
  let reader = ProfileReader::{
    root: self.root,
    raw: self.raw,
    planes: m.color_planes,
    colors: m.cfa_plane_color,
    active: m.active,
    preview_gain: image.profiles[0].preview_gain,
    signature,
    common,
    common_error,
  }
  let profile = reader.read(
    dir,
    -1,
    image.profiles,
    m.compatibility.issues,
    multiple=false,
  )
  profile.check_dcp(m.color_planes)
  let meta = { ..m, camera_profiles: m.camera_profiles + [profile.info], }
  {
    ..image,
    meta: meta.select_profile(profile, image.profiles.length()),
    profiles: image.profiles + [profile],
  }
}

///|
fn Parsed::decode_profiled(
  self : Parsed,
  data : Bytes,
  masks : Array[SemanticMask],
) -> RawImage raise DngError {
  let masks = masks.map(m => { ..m, active: self.meta.active, })
  { ..self, masks, }.decode_image(data)
}

///|
/// Decode a DNG using an external camera profile. The selected profile is
/// appended to meta.camera_profiles. Embedded profiles remain selectable
/// with with_profile. The optional image is a zero-based auxiliary RAW index.
/// A model restriction must match the DNG's UniqueCameraModel.
pub fn decode_with_dcp(
  source : Bytes,
  dcp : Bytes,
  image? : Int32,
) -> RawImage raise DngError {
  let file = DngFile::open(source)
  let layer = if image is Some(_) {
    let (dir, info) = file.select_image(image)
    guard info.is_raw() || info.role == Enhanced else {
      raise InvalidOption("expected a reduced RAW or enhanced image")
    }
    file.camera_layer(dir, info, [])
  } else {
    file.main
  }
  let parsed = file.with_dcp(layer, dcp)
  let masks = semantic_masks(
    file.other,
    parsed.mask_names(),
    file.main,
    reserved=file.reserved,
  )
  parsed.decode_profiled(source, masks)
}

///|
/// Decode a BigTIFF with an external camera profile using exact byte ranges.
pub async fn decode_with_dcp_at(
  size : Int64,
  read_at : async (Int64, Int32) -> Bytes,
  dcp : Bytes,
  image? : Int32,
) -> RawImage {
  let (source, file) = open_big(size, read_at)
  let (layer, data) = if image is Some(_) {
    let (dir, info) = file.select_image(image)
    guard info.is_raw() || info.role == Enhanced else {
      raise InvalidOption("expected a reduced RAW or enhanced image")
    }
    let (raw, offsets) = source.load(dir, auxiliary=true)
    (file.camera_layer(raw, info, offsets), raw.file.data)
  } else {
    (file.main, file.raw.file.data)
  }
  let parsed = file.with_dcp(layer, dcp)
  let masks = source.masks(file.other, {
    ..file.main,
    profiles: parsed.profiles,
  })
  parsed.decode_profiled(data, masks)
}
