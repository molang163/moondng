// SPDX-License-Identifier: Apache-2.0

///|
/// The camera is already decoded. Only masks and auxiliary images need a
/// second read of the file. Closing the inspector drops those bytes too.
#export_name("inspect_open")
pub fn inspect_open(index : Int32) -> Int32 {
  @inspect.attach(state.raw, take_file())
  if index < 0 {
    details()
  } else {
    write_bytes(@inspect.select_layer(index))
  }
}

///|
#export_name("inspect_render")
pub fn inspect_render(size : Int32) -> Int32 {
  let settings = read_json(size)
  fn i(key : String) -> Int32 {
    number(settings, key).to_int()
  }

  // Calibration weights are recorded on the preview. We only need the
  // transform, so keep one pixel for color stages with a DNG profile.
  let edge = if i("stage") >= 2 && i("mask") < 0 && i("icc") == 0 {
    1
  } else {
    0
  }
  write_bytes(
    @inspect.render(
      i("stage"),
      0.0, // exposure
      i("orientation"),
      i("tone"),
      i("algorithm"),
      0.0, // as-shot temperature
      0.0, // tint
      i("single"),
      i("lens"),
      0.0, // brightness
      1.0, // saturation
      i("bits"),
      edge,
      i("hueSat"),
      i("highlights"),
      i("profileGain"),
      i("sample"),
      i("bestQuality"),
      i("cameraProfile"),
      i("look"),
      i("icc"),
      i("align"),
      i("mask"),
      i("background"),
    ),
  )
}

///|
#export_name("inspect_pixels")
pub fn inspect_pixels() -> Int32 {
  write_bytes(@inspect.pixels())
}

///|
#export_name("inspect_alpha")
pub fn inspect_alpha() -> Int32 {
  write_bytes(@inspect.alpha())
}

///|
#export_name("inspect_save")
pub fn inspect_save(raw : Bool) -> Int32 {
  write_bytes(if raw { @inspect.samples() } else { @inspect.png() })
}

///|
#export_name("inspect_probe")
pub fn inspect_probe(
  x : Int32,
  y : Int32,
  stage : Int32,
  lens : Int32,
  sample : Int32,
) -> Int32 {
  write_bytes(@inspect.probe(x, y, stage, lens, sample))
}

///|
#export_name("inspect_close")
pub fn inspect_close() -> Unit {
  @inspect.attach(None, b"")
}
