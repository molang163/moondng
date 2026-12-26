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
pub fn inspect_render(size : Int32, draft : Bool) -> Int32 {
  let settings = read_json(size)
  fn n(key : String) -> Double {
    number(settings, key)
  }

  fn i(key : String) -> Int32 {
    n(key).to_int()
  }

  let result = if draft {
    @inspect.draft(
      n("exposure"),
      i("tone"),
      n("temperature"),
      n("tint"),
      i("single"),
      n("brightness"),
      n("saturation"),
      i("hueSat"),
      i("profileGain"),
      i("look"),
    )
  } else {
    @inspect.render(
      i("stage"),
      n("exposure"),
      i("orientation"),
      i("tone"),
      i("algorithm"),
      n("temperature"),
      n("tint"),
      i("single"),
      i("lens"),
      n("brightness"),
      n("saturation"),
      i("bits"),
      i("previewEdge"),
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
    )
  }
  write_bytes(result)
}

///|
#export_name("inspect_pixels")
pub fn inspect_pixels(draft : Bool) -> Int32 {
  write_bytes(if draft { @inspect.draft_pixels() } else { @inspect.pixels() })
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
#export_name("inspect_white")
pub fn inspect_white(x : Int32, y : Int32, single : Bool) -> Int32 {
  write_bytes(@inspect.sample_white(x, y, if single { 1 } else { 0 }))
}

///|
#export_name("inspect_close")
pub fn inspect_close() -> Unit {
  @inspect.attach(None, b"")
}
