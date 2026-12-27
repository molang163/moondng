// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
fn decoded(
  bytes : Bytes,
  width : Int32,
  height : Int32,
  planes : Int32,
) -> FixedArray[Float] raise {
  let image = @jxl.JxlImage::builder().read(bytes)
  guard image.image_header().metadata.colour_encoding is Enum(profile) else {
    fail("missing colour encoding")
  }
  image.request_color_encoding(profile)
  assert_true(image.is_loading_done())
  let stream = image.render_frame(0).stream()
  assert_eq(
    (stream.width(), stream.height(), stream.channels()),
    (width, height, planes),
  )
  let values = FixedArray::make(width * height * planes, 0.0F)
  assert_eq(stream.write_to_buffer_f32(values), values.length())
  values
}

///|
test "lossless Modular covers tiny alphabets, unsigned limits and every TOC width" {
  let mut seed = 9936
  for (w, h) in [(1, 1), (1, 17), (13, 1), (32, 35), (256, 256)] {
    for (planes, bayer, bits) in [(1, true, 12), (1, false, 8), (3, false, 16)] {
      let src = FixedArray::makei(w * h * planes, i => {
        seed = seed * 1664525 + 1013904223
        let mask = (1 << bits) - 1
        (if i == 0 { mask } else if i == 1 { 0 } else { (seed >> 8) & mask }).to_uint16()
      })
      let bytes = @jxl_encode.encode(src, w, h, planes, bits, bayer~)
      let dst = decoded(bytes, w, h, planes)
      let max = if bits == 8 { 255.0F } else { 65535.0F }
      for i in 0..<src.length() {
        assert_eq((dst[i] * max + 0.5F).to_int(), src[i].to_int())
      }
    }
  }
  let zero : FixedArray[UInt16] = FixedArray::make(256 * 256, 0)
  let bytes = @jxl_encode.encode(zero, 256, 256, 1, 16)
  assert_true(bytes.length() < 64)
  let values = decoded(bytes, 256, 256, 1)
  assert_true(values.iter().all(v => v == 0.0F))
}

///|
test "binary16 preserves signs, subnormals and maximum finite samples" {
  let codes : FixedArray[UInt16] = [
    0, 32768, 1, 32769, 15360, 48128, 31743, 64511,
  ]
  let values : FixedArray[Float] = [
    0.0, -0.0, 0.000000059604644775390625, -0.000000059604644775390625, 1.0, -1.0,
    65504.0, -65504.0,
  ]
  let bytes = @jxl_encode.encode(codes, 4, 2, 1, 16, floating=true)
  let actual = decoded(bytes, 4, 2, 1)
  for i in 0..<values.length() {
    assert_eq(actual[i].reinterpret_as_int(), values[i].reinterpret_as_int())
  }
}

///|
test "RGB tiles use reversible colour differences only when smaller" {
  let (w, h) = (173, 83)
  let mut seed = 767
  let values = FixedArray::makei(w * h, _ => {
    seed = seed * 1664525 + 1013904223
    (seed >> 8) & 65535
  })
  let src = FixedArray::makei(w * h * 3, i => {
    // Two transitions between extreme red and blue force signed chroma
    // residuals outside the range of an untransformed 16-bit sample.
    let x = match i {
      0 | 5 | 6 => 65535
      1 | 2 | 3 | 4 | 7 | 8 => 0
      _ => (values[i / 3] + i % 3).min(65535)
    }
    x.to_uint16()
  })
  let bytes = @jxl_encode.encode(src, w, h, 3, 16)
  assert_true(bytes.length() < 4 * w * h)
  let actual = decoded(bytes, w, h, 3)
  for i in 0..<src.length() {
    assert_eq((actual[i] * 65535.0F + 0.5F).to_int(), src[i].to_int())
  }
}
