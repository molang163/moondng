// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// Trace the top left pixel to the nearest site under the green-channel warp.
/// Sensor coordinates include masked margins. The mosaic starts after trims.
fn probe(data : Bytes) -> Unit raise @dng.DngError {
  let photo = @dng.decode(data)
  let meta = photo.meta
  guard photo.source_position(0, 0) is Some((x, y)) else { return }
  guard photo.value_at(x, y) is Some(value) else { return }
  println("\{meta.model}  \{meta.width}x\{meta.height}  \{meta.bayer}")
  let report = meta.compatibility
  let suffix = if report.backward_version_explicit { "" } else { " (default)" }
  println(
    "DNG \{report.file_version}  backward=\{report.backward_version}\{suffix}  minimum reader=\{report.minimum_reader}",
  )
  for item in report.requirements {
    println("  \{item.feature}  minimum=\{item.version}")
  }
  for issue in report.issues {
    println("  \{issue.field}: \{issue.message}")
  }
  for index, profile in meta.camera_profiles {
    let mark = if index == meta.selected_profile { "*" } else { " " }
    let name = if profile.name.is_empty() { "(unnamed)" } else { profile.name }
    let lights = profile.illuminants.map(n => n.to_string()).join(", ")
    println(
      "\{mark} profile \{index}: \{name}  lights=[\{lights}]  tone points=\{profile.tone_points}",
    )
  }
  for layer in meta.auxiliary {
    let role = ToJson::to_json(layer.role).stringify()
    let label = if layer.semantic_name.is_empty() {
      ""
    } else {
      "  " + layer.semantic_name
    }
    println(
      "  image \{layer.index}  \{role}  \{layer.width}x\{layer.height}\{label}",
    )
  }
  if meta.color_planes == 1 {
    println("display (0, 0) -> sensor (\{x}, \{y})  gray=\{value}")
    return
  }
  if meta.samples_per_pixel > 1 &&
    (meta.bayer != NoCFA || meta.samples_per_pixel != 3) {
    let readings = Array::makei(meta.samples_per_pixel, c => {
      photo.data[(y * meta.width + x) * meta.samples_per_pixel + c]
    })
    let values = readings.map(v => v.to_string()).join(", ")
    println("display (0, 0) -> sensor (\{x}, \{y})  samples=(\{values})")
    return
  }
  if meta.bayer == NoCFA {
    guard photo.value_at(x, y, plane=1) is Some(g) &&
      photo.value_at(x, y, plane=2) is Some(b) else {
      return
    }
    println("display (0, 0) -> sensor (\{x}, \{y})  RGB=(\{value}, \{g}, \{b})")
    return
  }
  guard photo.mosaic_site(x, y) is Some((sx, sy)) else {
    println("display (0, 0) -> nearest sensor (\{x}, \{y})  code=\{value}")
    return
  }
  guard meta.color_at(sx, sy) is Some(code) else { return }
  let channel = ["R", "G", "B", "C", "M", "Y", "W"][code]
  println("display (0, 0) -> sensor (\{x}, \{y})  \{channel}=\{value}")
  guard meta.bayer.is_bayer() else { return }
  let mosaic = photo.linearize()
  if mosaic.bilinear(sx, sy) is Some((r, g, b)) {
    println(
      "bilinear camera RGB at this site before white balance = (\{r}, \{g}, \{b})",
    )
  }
}

///|
// Read the camera settings without unpacking the sensor samples.
fn info(data : Bytes) -> Unit raise @dng.DngError {
  let meta = @dng.inspect_dng(data)
  println("\{meta.model}  \{meta.width}x\{meta.height}  \{meta.bits} bits")
  if meta.capture.iso is Some(iso) {
    println("ISO \{iso}")
  }
  if meta.capture.lens_model is Some(lens) {
    println("Lens \{lens}")
  }
}

///|
async fn main {
  try {
    match @env.args()[1:] {
      ["--info", path] => info(@fs.read_binary(path))
      [path] if path != "--info" => probe(@fs.read_binary(path))
      _ => {
        @stdio.stderr.text.write("usage: probe [--info] INPUT.dng\n")
        @env.exit(2)
      }
    }
  } catch {
    e => {
      @stdio.stderr.text.write("probe: \{e}\n")
      @env.exit(1)
    }
  }
}
