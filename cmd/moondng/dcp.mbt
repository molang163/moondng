// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
async fn export_profile(
  path : String,
  output : String,
  args : ArrayView[String],
) -> Unit {
  guard output.to_lower().has_suffix(".dcp") else {
    raise Usage("export-profile output must end in .dcp")
  }
  let selected = match args {
    [] => None
    ["--camera-profile", name] if !name.is_empty() && !name.has_prefix("--") =>
      Some(name)
    _ =>
      raise Usage(
        "export-profile expects INPUT.dng OUTPUT.dcp [--camera-profile NAME|INDEX]",
      )
  }
  let profile = read_input(
    path,
    bytes => {
      let index = match selected {
        None => None
        Some(value) =>
          Some(@develop.profile_index(@dng.inspect_dng(bytes), value))
      }
      @dng.export_dcp(bytes, index?)
    },
    (size, read) => {
      let index = match selected {
        None => None
        Some(value) =>
          Some(@develop.profile_index(@dng.inspect_dng_at(size, read), value))
      }
      @dng.export_dcp_at(size, read, index?)
    },
  )
  save(output, profile)
}

///|
async fn read_for_develop(
  path : String,
  image : Int32?,
  selected : String?,
) -> @dng.RawImage {
  if selected is Some(name) && name.to_lower().has_suffix(".dcp") {
    // A literal embedded name, even one ending in .dcp, still wins.
    // Use ./name.dcp to disambiguate a file in the current directory.
    let meta = read_input(path, @dng.inspect_dng, @dng.inspect_dng_at)
    if !meta.camera_profiles.any(p => p.name == name) {
      let dcp = read_input(name, bytes => bytes, (_, _) => {
        raise FileError("camera profile exceeds the 512 MiB CLI limit")
      })
      let raw = read_input(
        path,
        bytes => @dng.decode_with_dcp(bytes, dcp, image?),
        (size, read) => @dng.decode_with_dcp_at(size, read, dcp, image?),
      )
      return warn_precision(raw)
    }
  }
  let raw = if image is Some(i) {
    @develop.camera_image(read_layer(path, Some(i)))
  } else {
    read_photo(path)
  }
  if selected is Some(name) {
    @develop.select_profile(raw, name)
  } else {
    raw
  }
}
