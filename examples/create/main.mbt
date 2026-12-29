// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// A synthetic RGGB sensor. Use the real camera's measured XYZ-to-camera
// matrix and neutral multipliers when writing photographic data.
fn ramp() -> Bytes raise {
  let (width, height) = (640, 480)
  let camera = @write.Camera::new(
    "Ramp",
    Bayer(RGGB),
    make="moondng",
    color_matrix=[0.65, -0.2, 0.04, -0.07, 1.1, 0.03, 0.1, 0.22, 0.7],
    neutral=[0.5, 1.0, 0.75],
    black=[64.0],
  )
  let codes = FixedArray::makei(width * height, i => {
    let (x, y) = (i % width, i / width)
    let signal = match @dng.RGGB.channel(x, y) {
      0 => x * 2000 / (width - 1)
      1 => y * 4000 / (height - 1)
      _ => (width - 1 - x) * 3000 / (width - 1)
    }
    (64 + signal).to_uint16()
  })
  let sensor = @dng.SampleData::U16(codes)
  let bytes = @write.encode(sensor, width~, height~, bits=12, camera~)
  guard @dng.decode(bytes).data.to_le_bytes() == sensor.to_le_bytes() else {
    fail("sample mismatch")
  }
  bytes
}

///|
async fn main {
  try {
    guard @env.args()[1:] is [path] else { fail("usage: create OUTPUT.dng") }
    @fs.write_binary(path, ramp(), create_mode=CreateNew)
    println("640 × 480 RGGB, 12 bits -> \{path}")
  } catch {
    e => {
      @stdio.stderr.text.write("create: \{e}\n")
      @env.exit(1)
    }
  }
}
