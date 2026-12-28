// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
fn render_vardct(
  bytes : Bytes,
  width : Int32,
  height : Int32,
  planes : Int32,
) -> FixedArray[Float] raise {
  let image = @jxl.JxlImage::builder().read(bytes)
  let meta = image.image_header().metadata
  assert_eq(meta.bit_depth.bits_per_sample(), 16)
  guard meta.colour_encoding is Enum(profile) else {
    fail("missing colour description")
  }
  assert_true(profile.tf is Srgb && profile.white_point is D65)
  image.request_color_encoding(profile)
  assert_true(image.is_loading_done())
  let stream = image.render_frame(0).stream()
  assert_eq(
    (stream.width(), stream.height(), stream.channels()),
    (width, height, planes),
  )
  let samples = FixedArray::make(width * height * planes, 0.0F)
  assert_eq(stream.write_to_buffer_f32(samples), samples.length())
  samples
}

///|
test "VarDCT zero, stair steps and independent AC directions" {
  for planes in [1, 3] {
    let zero = vardct_stream(
      8,
      8,
      planes,
      2048,
      16,
      2,
      [1],
      FixedArray::make(192, 0),
    )
    let black = render_vardct(zero, 8, 8, planes)
    assert_true(black.iter().all(v => v.abs() < 0.00001F))
    let coeffs = FixedArray::make(6 * 192, 0)
    for block in 0..<6 {
      coeffs[192 * block + 64] = 8 + 11 * block
    }
    coeffs[64 + 8] = 2
    coeffs[192 + 64 + 1] = -3
    let b = vardct_stream(
      24,
      16,
      planes,
      4096,
      3,
      2,
      [4, 6, 256, 1, 2, 2],
      coeffs,
    )
    let s = render_vardct(b, 24, 16, planes)
    let x = fn(col, row) { s[(24 * row + col) * planes] }
    assert_true(x(0, 0) > x(7, 0))
    assert_eq(x(0, 0), x(0, 7))
    assert_true(x(8, 0) < x(8, 7))
    assert_eq(x(8, 0), x(15, 0))
    assert_true(x(16, 0) < x(0, 8) && x(0, 8) < x(8, 8) && x(8, 8) < x(16, 8))
  }
}

///|
test "VarDCT context map, varying AC counts and a full 256x256 group" {
  let blocks = 1024
  let coeffs = FixedArray::make(192 * blocks, 0)
  let quant = FixedArray::makei(blocks, i => 1 + i * 17 % 256)
  for i in 0..<blocks {
    coeffs[192 * i + 64] = 4096
    for c in 0..<3 {
      let n = i * (1 + 2 * c) % 64
      for k in 1..<=n {
        coeffs[192 * i + c * 64 + k] = if k % 2 == 0 {
          k % (c + 2) + 1
        } else {
          -1
        }
      }
    }
  }
  let bytes = vardct_stream(256, 256, 3, 32768, 32, 3, quant, coeffs)
  let image = render_vardct(bytes, 256, 256, 3)
  assert_true(image[0] > 0.0F)
  for i in 0..<64 {
    assert_eq(image[3 * (i / 8 * 256 + i % 8)], image[0])
  }
  let start = 3 * (248 * 256 + 248)
  assert_true(image[start] != image[start + 21])
}

///|
// A sparse tile has a single AC direction and a very skewed nonzero
// count. The binary ANS alphabet must leave at least one slot for it.
test "VarDCT retains a single weak AC among 1024 constant blocks" {
  let coeffs = FixedArray::make(192 * 1024, 0)
  for i in 0..<1024 {
    coeffs[192 * i + 64] = 4096
  }
  coeffs[192 * 1023 + 64 + 8] = 1
  let bytes = vardct_stream(
    256,
    256,
    1,
    32768,
    32,
    2,
    FixedArray::make(1024, 4),
    coeffs,
  )
  let image = render_vardct(bytes, 256, 256, 1)
  let last = 248 * 256 + 248
  assert_eq(image[0], image[last - 1])
  assert_true(image[last] > image[0] && image[0] > image[last + 7])
}
