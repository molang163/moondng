// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// 6x5 single-channel lossless JPEG XL, value 17 + index * 251.
// Encoded with imagecodecs.jpegxl_encode(..., lossless=True), uint16.
// The samples fit 13 bits and exercise both low bits of a wider stream.
let jxl_mono : Bytes = b"\xff\x0a\x20\x20\xfc\x00\x45\x8b\x08\x00\x01\x00\xcc\x00\x4b\x18\x8b\x15\x01\x12\x5e\x18\x51\xb7\x5f\x40\xe8\x32\x65\x0c\x73\x05\xfb\xbf\x05\x57\x50\x06\x38\x52\x76\xf8\xeb\x9c\x73\xb1\x30\xec\x39\xd4\x39\xec\x43\x85\x3d\x7b\x30\x75\xce\x13\xc4\xc3\xb0\xc7\x01"

///|
fn jxl_fixture(
  block : Bytes,
  be~ : Bool = false,
  bits~ : Int32 = 16,
  extra~ : Map[Int32, (Int32, Array[Int32])] = Map([]),
) -> Bytes {
  let tags = {
    258: (3, [bits]),
    259: (3, [52546]),
    273: (4, [700]),
    278: (4, [5]),
    279: (4, [block.length()]),
  }
  for k, v in extra {
    tags[k] = v
  }
  container_fixture(be~, root_extra={ 50706: (1, [1, 7, 1, 0]) }, extra=tags) +
  block
}

///|
test "JPEG XL extracts right-aligned codes, preserves empty SHORT LUT and exposes only present encoder hints" {
  for be in [false, true] {
    let raw = decode(
      jxl_fixture(jxl_mono, be~, bits=13, extra={
        50712: (3, []),
        50717: (4, [7800]),
        52553: (11, [0]),
        52554: (4, [9]),
        52555: (4, [4]),
      }),
    )
    let m = raw.meta
    assert_eq(m.bits, 13)
    assert_eq(m.jxl_bits, Some(16))
    assert_eq(m.linearization_entries, 0)
    assert_eq(m.jxl_distance, Some(0.0))
    assert_eq(m.jxl_effort, Some(9))
    assert_eq(m.jxl_decode_speed, Some(4))
    for i in 0..<30 {
      assert_eq(raw.samples[i].to_int(), 17 + i * 251)
    }
  }
  let meta = inspect_dng(jxl_fixture(jxl_mono, bits=13))
  assert_eq(meta.white, 8191.0)
  let expanded = decode(
    jxl_fixture(jxl_mono, bits=13, extra={
      50712: (3, [0, 65528]),
      50717: (4, [65528]),
    }),
  )
  assert_eq(expanded.samples[0], 17)
  assert_eq(expanded.to_le_bytes(linearized=true)[:2].to_owned(), b"\xf8\xff")
  assert_false(ToJson::to_json(meta).stringify().contains("jxl_distance"))
  assert_false(
    ToJson::to_json(inspect_dng(container_fixture()))
    .stringify()
    .contains("jxl_"),
  )
}

///|
test "JPEG XL precision and optional tag validation" {
  for
    extra in [
      { 50712: (4, []) },
      { 50717: (4, [8192]) },
      { 52553: (11, [0x7f800000]) },
      { 52553: (11, [0x7fc00000]) },
      { 52553: (11, [Float::from_double(-1.0).reinterpret_as_int()]) },
      { 52553: (4, [0]) },
      { 52554: (4, [0]) },
      { 52554: (4, [10]) },
      { 52555: (4, [5]) },
      { 52555: (3, [1]) },
      { 52555: (4, [1, 2]) },
    ] {
    assert_true(
      container_error(jxl_fixture(jxl_mono, bits=13, extra~)) is Invalid(_),
    )
  }
  assert_true(container_error(jxl_fixture(jxl_mono, bits=8)) is Invalid(_))
  let above = jxl_fixture(jxl_mono, bits=12)
  assert_eq(inspect_dng(above).jxl_bits, Some(16))
  guard (Ok(decode(above)) catch { e => Err(e) }) is Err(Invalid(msg)) else {
    fail("accepted a code larger than the DNG depth allows")
  }
  assert_true(msg.contains("BitsPerSample"))
}

///|
test "JPEG XL checks frame, channels and precision before sample allocation" {
  let mono8 = b"\xff\x0a\x20\x20\x10\x14\x37\x02\x08\x00\x01\x00\x44\x00\x4b\x18\x8b\x15\x0a\x15\x5b\xa0\x4f\xe0\xce\xe0\x25\x3d\xf0\x92\x00"
  let animated = b"\xff\x0a\x20\x20\x41\x13\x00\x08\x8a\x5b\x02\x08\x00\x01\x00\x44\x00\x4b\x18\x8b\x15\x0a\x15\x5b\xa0\x4f\xe0\xce\xe0\x25\x3d\xf0\x92\x00\x08\x00\x05\x00\x54\x00\x4b\x18\x8b\x15\x0a\x1d\x21\xf3\xb2\x27\x7c\xde\xc1\xba\x2e\x56\x89\xac\x14\x16\x11"
  let floating = b"\xff\x0a\x20\x20\x46\x40\xd1\x22\x08\x00\x01\x00\x38\x00\x4b\x18\x8b\x15\xc2\x79\xc1\x4f\x00\x1c\x00\x00\x00\x00"
  let alpha = b"\xff\x0a\x20\x20\xfc\x08\x7e\x00\x28\x5a\x04\x08\x00\x10\x00\xf8\x00\x4b\x38\x68\x98\xc2\x83\xf7\x25\x14\x02\x24\xbc\x32\xa8\x53\x65\x35\x14\xcc\xae\xe7\xea\x20\x17\x10\x0f\xe0\x8a\x0f\xfb\xcd\xd4\x7e\x35\x85\xae\x7d\xed\x6b\xcf\x52\x6a\xff\x0b\x3b\xa9\x7d\xed\x6b\x8f\x5e\x86\x87\x83\xa4\x11\x42\x8c\xf4\x32\x42\x08"
  assert_true(container_error(jxl_fixture(mono8)) is Invalid(_))
  assert_true(container_error(jxl_fixture(animated, bits=8)) is Unsupported(_))
  assert_true(container_error(jxl_fixture(floating)) is Unsupported(_))
  assert_true(container_error(jxl_fixture(alpha)) is Unsupported(_))
  assert_true(
    container_error(jxl_fixture(jxl_mono, extra={ 256: (4, [7]) }))
    is Invalid(_),
  )
  assert_true(
    (Ok(check_jxl(jxl_mono, 6, 5, 16, 3)) catch { e => Err(e) })
    is Err(Invalid(_)),
  )
  assert_eq(decode(jxl_fixture(mono8, bits=8)).samples[29], 29)
  for i in 1..<jxl_mono.length() {
    assert_true(
      container_error(jxl_fixture(jxl_mono[:i].to_owned())) is Invalid(_),
    )
  }
  assert_true(container_error(jxl_fixture(jxl_mono + b"\x00")) is Invalid(_))
}

///|
test "JPEG XL boxes, fragments, duplicates and incomplete streams" {
  let signature = b"\x00\x00\x00\x0c\x4a\x58\x4c\x20\x0d\x0a\x87\x0a\x00\x00\x00\x14\x66\x74\x79\x70\x6a\x78\x6c\x20\x00\x00\x00\x00\x6a\x78\x6c\x20"
  fn part(index : UInt32, data : BytesView) -> Bytes {
    let out = @buffer.Buffer()
    out.write_int_be(data.length() + 12)
    out.write_bytesview(b"jxlp")
    out.write_uint_be(index)
    out.write_bytesview(data)
    out.to_bytes()
  }
  let first = part(0, jxl_mono[:15])
  let last = part(0x80000001, jxl_mono[15:])
  let complete = b"\x00\x00\x00\x00jxlc" + jxl_mono
  let boxed = b"\x00\x00\x00\x49jxlc" + jxl_mono
  for
    stream in [
      first + last,
      complete,
      boxed,
      b"\x00\x00\x00\x01jxlc\x00\x00\x00\x00\x00\x00\x00\x51" + jxl_mono,
    ] {
    let dng = decode(jxl_fixture(signature + stream))
    assert_eq(dng.samples[29], 7296)
  }
  for
    stream in [
      first,
      last,
      first + first + last,
      first + last + first,
      first + complete,
      boxed + boxed,
      boxed + last,
      boxed + b"\x00",
      b"\x00\x00\x00\x01jxlc",
      b"\xff\xff\xff\xffjxlc",
      b"\x00\x00\x00\x01jxlc\xff\xff\xff\xff\xff\xff\xff\xff",
    ] {
    assert_true(container_error(jxl_fixture(signature + stream)) is Invalid(_))
  }
}

///|
// 6x5 cjxl -d 1 -e 3, 16-bit PNM. References are unscaled djxl
// outputs in the original Grey HLG, Rec. 2100 HLG and sRGB spaces.
test "JPEG XL original curves handle monochrome HLG, black and saturated sRGB" {
  fn check(
    stream : Bytes,
    planes : Int32,
    expected : Array[Int32],
  ) -> Unit raise {
    assert_eq(check_jxl(stream, 6, 5, 16, planes), 16)
    let samples = decode_jxl(stream, 6, 5, 16, planes)
    assert_eq(samples.length(), expected.length())
    for i, value in expected {
      assert_true((samples[i].to_int() - value).abs() <= 1)
    }
  }
  check(
    b"\xff\x0a\x20\x20\x01\x3f\x49\x19\x08\xf4\x18\x00\x00\x00\x00\x02\x00\x13\x08\x01\x00\xdc\x00\x67\x13\x28\x5d\x92\x28\x32\x8e\x4d\xd2\x09\x1c\x92\xc4\x42\x0d\x20\x0a\x9a\xb9\x07\x83\x55\x49\x62\x05\x28\x6f\xf7\x6f\xab\x21\x54\x09\x02\xda\xfd\xf9\xdd\xec\xf2\xed\xb1\x2a\x52\xee\x6d\x2d\xb0\x0c\x10\x39\x6c\x00\x01",
    1,
    [
      0, 4023, 5362, 6684, 8337, 11382, 13214, 15456, 17491, 19610, 21801, 24996,
      26917, 29362, 31461, 33563, 35706, 38492, 39472, 41852, 44066, 46230, 48447,
      50891, 53151, 55200, 57440, 59643, 61759, 63764,
    ],
  )
  check(
    b"\xff\x0a\x20\x20\x01\x3f\x09\x79\x06\x02\x3d\x06\x00\x00\x00\x80\x00\x13\x08\x01\x00\x70\x00\x67\x13\x28\x5d\x92\x28\x32\x8e\x4d\xd2\x09\x1c\x92\x44\x82\x06\x48\xc1\xcc\x61\xb0\x2a\x49\x94\x1a\x5a\x77\x0c",
    3,
    [
      0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1320, 1320, 1320, 1491,
      1491, 1491, 1491, 1491, 1491, 1491, 1491, 1491, 1491, 1491, 1491, 1491, 1491,
      1491, 3074, 3074, 3074, 3074, 3074, 3074, 3074, 3074, 3074, 3074, 3074, 3074,
      3074, 3074, 3074, 3074, 3074, 3074, 4000, 4000, 4000, 3966, 3966, 3966, 3966,
      3966, 3966, 3966, 3966, 3966, 3966, 3966, 3966, 3966, 3966, 3966, 4313, 4313,
      4313, 4338, 4338, 4338, 4338, 4338, 4338, 4338, 4338, 4338, 4338, 4338, 4338,
      4338, 4338, 4338,
    ],
  )
  check(
    b"\xff\x0a\x20\x20\xfc\x64\x02\x00\x13\x08\x01\x00\x84\x01\x67\x13\x28\x5d\x92\x28\x32\x8e\x4d\xd2\x09\x1c\x92\xc4\x2a\x8c\x71\x61\x6c\x00\x00\x00\x66\xee\x91\xc1\x5a\x21\x05\x12\x01\xd4\x2e\x23\x45\xc6\x18\x23\x25\x95\x31\x46\x4e\xbf\x01\x20\x50\xf8\x3d\xf3\x5f\x8c\xbf\x0e\xe5\xb6\xa4\xfe\x3d\xdd\xab\x1b\x43\xc1\x27\x98\x50\x0e\xcf\x97\x29\xf0\xad\xdc\x8a\xdd\x0c\xed\x5c\xf0\x20\x2c\xed\x5b\x8d\xa0\xb4\x21\x0d\x05\xd8\x52\x21\x8b\x14\xfc\x06",
    3,
    [
      202, 531, 1381, 4736, 5559, 6399, 5875, 9663, 10310, 10971, 13522, 14229, 16431,
      17318, 18130, 19051, 20372, 21176, 26204, 24627, 25618, 25440, 30666, 31334,
      34390, 32266, 33322, 28075, 40146, 40579, 50536, 39154, 40828, 39003, 47044,
      47659, 52949, 48181, 49447, 54069, 55110, 56082, 60505, 55778, 57062, 63012,
      59467, 60696, 60009, 15224, 22015, 10037, 3371, 5042, 7853, 9022, 9799, 10600,
      12857, 13576, 18474, 18196, 19080, 18280, 21707, 22411, 25093, 24873, 25786,
      27538, 30850, 31608, 29575, 34894, 35577, 37962, 37659, 38635, 44240, 40265,
      41460, 49968, 42954, 44342, 42398, 51970, 52539, 53767, 51771, 52892,
    ],
  )
}

///|
// cjxl 0.13.0 -e 8 -d 0 --patches=1. The 7x6 ReferenceOnly frame
// supplies patches for the only visible frame (36x36, Modular).
test "JPEG XL cropped patch reference in a still image" {
  fn check(stream : Bytes, planes : Int32) -> Unit raise {
    assert_eq(check_jxl(stream, 36, 36, 16, planes), 16)
    let decoded = decode_jxl(stream, 36, 36, 16, planes)
    for i in 0..<(36 * 36) {
      let x = i % 12
      let y = i / 36 % 12
      for c in 0..<planes {
        let value = if x >= 2 && x < 8 && y >= 2 && y < 8 {
          1234 + 1289 * ((y - 2) * 6 + x - 2) + 1000 * c
        } else {
          0
        }
        assert_eq(decoded[i * planes + c].to_int(), value)
      }
    }
  }
  check(
    b"\xff\x0a\x18\x11\xfc\x00\xc5\x85\x0c\xc8\x01\x06\x07\x00\x78\x00\x4b\x18\x8b\x0d\x01\x12\x5e\x19\x36\xc6\xa6\x27\x5c\xe3\x17\x34\x21\x4d\x24\x54\x1e\xfb\xb7\x6c\x7c\xb8\x5c\xe3\x4f\x2e\x58\x00\x10\x00\x70\x00\x12\x8a\x70\x9c\x76\x0c\xdb\x76\x90\x44\x28\x42\x85\xff\x44\x28\x42\x85\xff\x44\x28\x42\x2d\x61\x2c\x56\x08\x06",
    1,
  )
  check(
    b"\xff\x0a\x18\x11\xfc\x00\x14\x17\x02\x0c\xc8\x01\x06\x07\x00\xac\x00\x4b\x28\xb0\x6d\xb4\x8f\xc2\xef\x28\x28\x04\x48\x78\x67\xdd\xe1\x96\x58\xb4\xeb\x79\x8a\x74\x81\x20\x01\x4c\x1a\x4b\xe8\x9e\x0d\xfd\x13\x44\x18\x96\x2f\xb9\x94\xe0\x52\x09\x58\x00\x10\x00\x70\x00\x12\x8a\x70\x9c\x76\x0c\xdb\x76\x90\x44\x28\x42\x85\xff\x44\x28\x42\x85\xff\x44\x28\x42\x2d\x61\x2c\x56\x08\x06",
    3,
  )
}
