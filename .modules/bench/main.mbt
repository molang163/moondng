// SPDX-License-Identifier: Apache-2.0

///|
const WIDTH = 2048

///|
const HEIGHT = 1536

///|
// A 16-bit ramp with a small, repeatable high-frequency component.
fn sample(i : Int32, channels : Int32) -> UInt16 {
  let x = i / channels % WIDTH
  let y = i / channels / WIDTH
  let v = x * 29 + y * 17 + i % channels * 257
  (v ^ (((x * 151 + y * 731) ^ (x * y * 11)) & 255)).to_uint16()
}

///|
async fn report(us : Double) -> Unit {
  println(us)
  for line in @fs.read_lines("/proc/self/status") {
    if line.has_prefix("VmHWM:") {
      println(line)
      return
    }
  }
  abort("missing VmHWM")
}

///|
async fn main {
  guard @env.args()[1:] is [op, count, path] && count is ("1" | "3") else {
    abort("expected encode|decode|jxl|read-jxl 1|3 FILE")
  }
  let channels = if count == "1" { 1 } else { 3 }
  let n = WIDTH * HEIGHT * channels
  if op is ("decode" | "read-jxl") {
    let data = @fs.read_binary(path)
    let start = @clock.monotonic_clock_start()
    let samples = if op == "decode" {
      let image = @ljpeg.decode(data)
      report(@clock.monotonic_clock_end(start))
      let h = image.header
      guard h.width == WIDTH &&
        h.height == HEIGHT &&
        h.channels == channels &&
        h.bits == 16 &&
        h.predictor == 1 else {
        abort("wrong JPEG header")
      }
      image.samples
    } else {
      let image = @jxl.decode(data)
      report(@clock.monotonic_clock_end(start))
      let h = image.header
      guard h.width == WIDTH &&
        h.height == HEIGHT &&
        h.channels == channels &&
        h.bit_depth == 16 &&
        !h.floating else {
        abort("wrong JPEG XL header")
      }
      image.samples
    }
    guard samples.length() == n else { abort("wrong sample count") }
    for i, v in samples {
      guard sample(i, channels) == v else { abort("wrong decoded sample") }
    }
  } else {
    let src = FixedArray::makei(n, i => sample(i, channels))
    let start = @clock.monotonic_clock_start()
    let data = match op {
      "encode" =>
        @ljpeg.encode(
          src,
          width=WIDTH,
          height=HEIGHT,
          channels~,
          bits=16,
          predictor=1,
        )
      "jxl" => @jxl.encode(src, width=WIDTH, height=HEIGHT, channels~, bits=16)
      _ => abort("unknown mode")
    }
    report(@clock.monotonic_clock_end(start))
    @fs.write_binary(path, data, create_mode=CreateNew)
  }
}
