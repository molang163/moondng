// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// The display pass returns linear values. Apply the sRGB transfer once.
fn srgb8(value : Float) -> Int32 {
  let v = value.to_double().clamp(min=0.0, max=1.0)
  let code = if v <= 0.0031308 {
    v * 12.92
  } else {
    1.055 * @math.pow(v, 1.0 / 2.4) - 0.055
  }
  (code * 255.0 + 0.5).to_int()
}

///|
// Verify that a viewport uses the same neighbors as the full photograph.
fn check_window(raw : @dng.RawImage, frame : @dng.SceneTile) -> Unit raise {
  let x = frame.width / 3
  let y = frame.height / 3
  let width = (frame.width - x).min(167)
  let height = (frame.height - y).min(93)
  let window = raw.scene(x~, y~, width~, height~)
  for j in 0..<height {
    let start = 3 * ((y + j) * frame.width + x)
    for i in 0..<(3 * width) {
      assert_eq(window.data[j * 3 * width + i], frame.data[start + i])
    }
  }
}

///|
// A slider change only needs new color settings and a fresh copy of
// each row. Here the reference is the unedited 8-bit develop() result.
fn compare(raw : @dng.RawImage) -> Unit raise {
  let reference = raw.develop()
  let frame = raw.scene()
  let color = raw.scene_color()
  let (w, h) = raw.scene_size()
  assert_eq((w, h), (reference.width, reference.height))
  assert_eq((w, h), (frame.width, frame.height))
  check_window(raw, frame)
  let row = FixedArray::make(3 * w, 0.0F)
  let mut changed = 0
  let mut max_error = 0
  for y in 0..<h {
    let start = 3 * y * w
    frame.data.blit_to(row, src_offset=start, dst_offset=0, len=3 * w)
    let v = y.to_double() + 0.5
    color.to_linear(row, w, 0.5, v, 1.0, 0.0, recovery=frame.recovery_row(y))
    // Linear exposure edits go here, before the display look.
    color.to_display(row, w, 0.5, v, 1.0, 0.0)
    for i in 0..<(3 * w) {
      let delta = (srgb8(row[i]) - reference.pixels[start + i].to_int()).abs()
      if delta > 0 {
        changed += 1
      }
      max_error = max_error.max(delta)
    }
  }
  println(
    "\{raw.meta.model} \{w}x\{h}  window exact  \{changed}/\{reference.pixels.length()} channels differ  max=\{max_error}",
  )
  assert_true(max_error <= 1)
}

///|
async fn main {
  guard @env.args()[1:] is [input] else {
    @stdio.stderr.text.write(
      "usage: moon run examples/scene --target wasm -- INPUT.dng\n",
    )
    @env.exit(2)
  }
  compare(@dng.decode(@fs.read_binary(input))) catch {
    e => {
      @stdio.stderr.text.write("scene: \{e}\n")
      @env.exit(1)
    }
  }
}
