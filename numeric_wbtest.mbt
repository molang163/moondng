// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
fn numeric_fixture(
  bits : Int32,
  format : Int32,
  payload : Bytes,
  be~ : Bool = false,
  version~ : Array[Int32] = [1, 4, 0, 0],
  extra~ : Map[Int32, (Int32, Array[Int32])] = Map([]),
) -> Bytes {
  let tags = {
    258: (3, [bits]),
    339: (3, [format]),
    273: (4, [700]),
    278: (4, [5]),
    279: (4, [payload.length()]),
  }
  for k, v in extra {
    tags[k] = v
  }
  let out = @buffer.Buffer()
  out.write_bytesview(
    container_fixture(
      be~,
      omit=[50713, 50714],
      root_extra={ 50706: (1, version) },
      extra=tags,
    ),
  )
  out.write_bytesview(payload)
  out.to_bytes()
}

///|
test "older DNGVersion is reported without hiding decodable sample formats" {
  let zeros = Bytes::make(30 * 4, 0)
  let compressed = @zlib.compress(zeros)
  for
    (data, minor, notices) in [
      (numeric_fixture(32, 3, zeros), 3, 1),
      (zip_fixture(32, 1, 1, compressed), 3, 1),
      (zip_fixture(32, 3, 1, compressed), 3, 2),
      (dct_fixture(), 3, 1),
      (jxl_fixture(jxl_mono), 6, 1),
    ] {
    let (index, _) = TagIndex::open(data)
    let (_, _, pos) = index.root.field(50706, [1])
    let bytes = data.to_array()
    bytes[pos + 1] = minor.to_byte()
    let old = decode(Bytes::from_array(bytes))
    assert_eq(old.to_le_bytes(), decode(data).to_le_bytes())
    let issues = old.meta.compatibility.issues
    assert_eq(issues.filter(i => i.field == "DNGVersion").length(), notices)
    assert_true(issues.any(i => i.field == "DNGBackwardVersion"))
  }
}

///|
test "FP24 without byte prediction follows TIFF order, unlike packed UINT24" {
  for be in [false, true] {
    let bytes = @buffer.Buffer()
    for _ in 0..<30 {
      bytes.write_bytesview(if be { b"\x3f\x00\x00" } else { b"\x00\x00\x3f" })
    }
    let data = bytes.to_bytes()
    assert_eq(decode(numeric_fixture(24, 3, data, be~)).data[0], 1.0)
    assert_eq(
      decode(zip_fixture(24, 3, 1, @zlib.compress(data), be~)).data[0],
      1.0,
    )
    assert_eq(
      decode(numeric_fixture(24, 1, data, be~)).data[0],
      if be {
        4128768.0
      } else {
        63.0
      },
    )
  }
}

///|
test "17 through 31 bits read MSB first and skip end-of-row padding" {
  let row = b"\xde\xca\xfb\xad\xab\xcd\xef\x01\x23\x45\x67\x89\xab\xff\xfe\x01\x07\x88\xee\x1f\x44\x21\x55\x55"
  for bits in 17..<=31 {
    let bytes = (bits * 6 + 7) / 8
    let payload = @buffer.Buffer()
    for _ in 0..<5 {
      payload.write_bytesview(row[:bytes])
    }
    for be in [true, false] {
      let raw = decode(numeric_fixture(bits, 1, payload.to_bytes(), be~))
      assert_eq(raw.meta.white, (0xffffffffU >> (32 - bits)).to_double())
      assert_true(raw.data is U32(_))
      for x in 0..<6 {
        let mut v = 0
        for i in (x * bits)..<((x + 1) * bits) {
          v = v * 2 + ((row[i / 8].to_int() >> (7 - i % 8)) & 1)
        }
        for y in 0..<5 {
          assert_eq(raw.value_at(x, y), Some(v.to_double()))
        }
      }
    }
  }
}

///|
test "unsigned 32-bit values survive export, scaling and lookup without signed narrowing" {
  for be in [true, false] {
    let p = @buffer.Buffer()
    for _ in 0..<5 {
      for v in [0U, 1U, 0xffff_ffffU, 0x8000_0000U, 0x0123_4567U, 2U] {
        if be {
          p.write_uint_be(v)
        } else {
          p.write_uint_le(v)
        }
      }
    }
    let raw = decode(numeric_fixture(32, 1, p.to_bytes(), be~))
    assert_eq(raw.meta.white, 4294967295.0)
    assert_eq(raw.value_at(2, 2), Some(4294967295.0))
    assert_eq(raw.value_at(3, 2), Some(2147483648.0))
    assert_eq(raw.value_at(-1, 2), None)
    assert_eq(raw.value_at(0, 5), None)
    assert_eq(raw.value_at(0, 0, plane=1), None)
    assert_eq(raw.sample_at(2, 2), None)
    assert_eq(raw.samples.length(), 0)
    let bytes = raw.to_le_bytes()
    assert_eq(bytes.length(), 120)
    assert_eq(
      bytes[8:20].to_owned(),
      b"\xff\xff\xff\xff\x00\x00\x00\x80\x67\x45\x23\x01",
    )
    let m = raw.linearize()
    assert_eq(m.values[1], 1.0)
    assert_eq(m.values[2], 2147483648.0 / 4294967295.0)
    let lut = decode(
      numeric_fixture(32, 1, p.to_bytes(), be~, extra={
        50712: (3, [0, 500, 1000]),
        50717: (4, [1000]),
      }),
    )
    assert_eq(lut.linearize().values[0], 0.5)
    assert_eq(lut.linearize().values[2], 1.0)
    assert_eq(
      lut.to_le_bytes(linearized=true)[:8].to_owned(),
      b"\x00\x00\xf4\x01\xe8\x03\xe8\x03",
    )
  }
}

///|
test "binary16, Adobe FP24 and binary32 widen exactly including signed zero and subnormals" {
  for
    (bits, one, tiny) in [
      (16, 0x3c00, 0x33800000),
      (24, 0x3f0000, 0x18800000),
      (32, 0x3f800000, 1),
    ] {
    let sign = 1 << (bits - 1)
    let half = one -
      (1 << (if bits == 16 { 10 } else if bits == 24 { 16 } else { 23 }))
    for be in [true, false] {
      let p = @buffer.Buffer()
      let expected = @buffer.Buffer()
      for _ in 0..<5 {
        for v in [sign, 1, sign | 1, half, one, sign | one] {
          for i in 0..<(bits / 8) {
            let n = if be { bits / 8 - 1 - i } else { i }
            p.write_byte((v >> (8 * n)).to_byte())
          }
        }
        for
          v in [
            1 << 31,
            tiny,
            tiny | (1 << 31),
            0x3f000000,
            0x3f800000,
            -1082130432,
          ] {
          expected.write_int_le(v)
        }
      }
      let raw = decode(numeric_fixture(bits, 3, p.to_bytes(), be~))
      assert_true(raw.data is F32(_))
      assert_eq(raw.meta.white, 1.0)
      assert_eq(raw.sample_at(4, 1), None)
      assert_eq(raw.value_at(5, 4), Some(-1.0))
      assert_eq(raw.to_le_bytes(), expected.to_bytes())
      assert_eq(raw.to_le_bytes(linearized=true), expected.to_bytes())
      let m = raw.linearize()
      assert_eq(m.values[1], 0.0)
      assert_eq(m.values[2], 0.5)
      assert_eq(m.values[3], 1.0)
      assert_eq(m.values[4], 0.0)
    }
  }
}

///|
test "reject non-finite sensor codes in every floating format" {
  for (bits, inf) in [(16, 0x7c00), (24, 0x7f0000), (32, 0x7f800000)] {
    for v in [inf, inf + 1, inf | (1 << (bits - 1))] {
      let payload = Array::make(30 * bits / 8, b'\x00')
      for i in 0..<(bits / 8) {
        payload[i] = (v >> (8 * i)).to_byte()
      }
      let data = numeric_fixture(bits, 3, Bytes::from_array(payload))
      let err = Ok(decode(data)) catch { e => Err(e) }
      assert_true(err is Err(Invalid(_)))
    }
  }
}
