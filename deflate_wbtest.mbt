// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
fn zip_fixture(
  bits : Int32,
  format : Int32,
  predictor : Int32,
  data : Bytes,
  be~ : Bool = false,
) -> Bytes {
  numeric_fixture(bits, format, data, be~, extra={
    259: (3, [8]),
    317: (3, [predictor]),
  })
}

///|
test "Deflate integer predictors reset each row and wrap modulo 2^32" {
  let row = [0xffff_ffffU, 0U, 1U, 0x7fff_ffffU, 0x8000_0000U, 7U]
  for
    (predictor, deltas) in [
      (1, row),
      (2, [0xffff_ffffU, 1U, 1U, 0x7fff_fffeU, 1U, 0x8000_0007U]),
      (34892, [0xffff_ffffU, 0U, 2U, 0x7fff_ffffU, 0x7fff_ffffU, 0x8000_0008U]),
      (34893, [0xffff_ffffU, 0U, 1U, 0x7fff_ffffU, 0x8000_0001U, 7U]),
    ] {
    for be in [true, false] {
      let p = @buffer.Buffer()
      for _ in 0..<5 {
        for v in deltas {
          if be {
            p.write_uint_be(v)
          } else {
            p.write_uint_le(v)
          }
        }
      }
      let raw = decode(
        zip_fixture(32, 1, predictor, @zlib.compress(p.to_bytes()), be~),
      )
      assert_eq(raw.meta.predictor, predictor)
      for i in 0..<30 {
        assert_eq(raw.data[i], row[i % 6].to_double())
      }
    }
  }
}

///|
test "Deflate reads nonstandard 8- and 16-bit unsigned RAW with a warning" {
  for bits in [8, 16] {
    let mask = (1 << bits) - 1
    let row = [mask, 0, 1, mask - 2, 15, 29]
    for (predictor, step) in [(1, 0), (2, 1), (34892, 2), (34893, 4)] {
      for be in [true, false] {
        let p = @buffer.Buffer()
        for _ in 0..<5 {
          for x, v in row {
            let code = if step == 0 || x < step {
              v
            } else {
              (v - row[x - step]) & mask
            }
            if bits == 8 {
              p.write_byte(code.to_byte())
            } else if be {
              p.write_uint16_be(code.to_uint16())
            } else {
              p.write_uint16_le(code.to_uint16())
            }
          }
        }
        let data = zip_fixture(
          bits,
          1,
          predictor,
          @zlib.compress(p.to_bytes()),
          be~,
        )
        let raw = reassemble(data)
        for i in 0..<30 {
          assert_eq(raw.data[i], row[i % 6].to_double())
        }
        let (report, _) = check_dng(data)
        assert_eq(
          report.issues.filter(i => i.field == "Compression").length(),
          1,
        )
      }
    }
  }
}

///|
test "floating predictors undo byte-plane differences across a plane boundary" {
  let row = [1.0, -0.5, 2.0, -1.0, 0.0, 0.25]
  for be in [true, false] {
    let plain = if be {
      b"\x3c\x00\xb8\x00\x40\x00\xbc\x00\x00\x00\x34\x00"
    } else {
      b"\x00\x3c\x00\xb8\x00\x40\x00\xbc\x00\x00\x00\x34"
    }
    for
      (predictor, deltas) in [
        (1, plain),
        (3, b"\x3c\x7c\x88\x7c\x44\x34\xcc\x00\x00\x00\x00\x00"),
        (34894, b"\x3c\xb8\x04\x04\xc0\x78\x00\xcc\x00\x00\x00\x00"),
        (34895, b"\x3c\xb8\x40\xbc\xc4\x7c\xc0\x44\x00\xcc\x00\x00"),
      ] {
      let p = @buffer.Buffer()
      for _ in 0..<5 {
        p.write_bytesview(deltas)
      }
      let raw = decode(
        zip_fixture(16, 3, predictor, @zlib.compress(p.to_bytes()), be~),
      )
      for i in 0..<30 {
        assert_eq(raw.data[i], row[i % 6])
      }
    }
  }
}

///|
test "two-step prediction crosses odd-width FP24 and FP32 byte planes" {
  // Each plane has five samples, so the two histories swap places at
  // every plane boundary. The final sample is negative zero.
  for
    (bits, deltas) in [
      (24, b"\x3f\xbe\x02\x01\x3f\x53\x80\xee\x40\x00\xf4\x00\xce\x00\xfe"),
      (
        32, b"\x3f\xbf\x01\x00\x40\xca\x80\xf7\xa0\x80\x7a\x00\xe7\x00\xff\x01\x00\xff\x00\x00",
      ),
    ] {
    let p = @buffer.Buffer()
    let expected = @buffer.Buffer()
    for _ in 0..<5 {
      p.write_bytesview(deltas)
      expected.write_uint_le(if bits == 24 { 0x3f891a00U } else { 0x3f891a01U })
      for code in [0xbf000000U, 0x40800100U, 0xbfa00000U, 0x80000000U] {
        expected.write_uint_le(code)
      }
    }
    let dng = numeric_fixture(bits, 3, @zlib.compress(p.to_bytes()), extra={
      256: (4, [5]),
      259: (3, [8]),
      317: (3, [34894]),
      50829: (3, [0, 0, 5, 5]),
    })
    assert_eq(decode(dng).to_le_bytes(), expected.to_bytes())
  }
}

///|
test "a padded zlib stream crosses the incremental input boundary" {
  let data = Bytes::make(70000, 0x9e)
  let stored = @zlib.compress(data, strategy=Standard(level=0))
  assert_true(stored.length() > 65536)
  let block = stored + b"\x00\x00"
  assert_eq(padded_deflate(block[:], data.length()), data)
}

///|
test "padded Deflate can produce several chunks from a single input buffer" {
  let data = Bytes::make(3 * 65536, 0x9e)
  let block = @zlib.compress(data) + b"\xff"
  assert_true(block.length() < 65536)
  check_deflate(block[:], data.length())
  assert_eq(padded_deflate(block[:], data.length()), data)
  for size in [data.length() - 1, data.length() + 1] {
    let result = Ok(padded_deflate(block[:], size)) catch { e => Err(e) }
    assert_true(result is Err(Invalid(_)))
  }
}

///|
test "inspect rejects an impossible later Deflate strip before assembling the first" {
  let first = @zlib.compress(Bytes::make(4096 * 3 * 4, 0))
  let last = @zlib.compress(b"\x00") + b"\x00"
  let file = numeric_fixture(32, 1, first + last, extra={
    256: (4, [4096]),
    257: (4, [6]),
    259: (3, [8]),
    273: (4, [700, 700 + first.length()]),
    278: (4, [3]),
    279: (4, [first.length(), last.length()]),
  })
  assert_true(container_error(file) is Invalid("truncated Deflate stream"))
}

///|
test "Deflate rejects invalid combinations, bad checksums and the wrong decoded length" {
  let data = @zlib.compress(Bytes::make(60, 0))
  for
    (bits, format, predictor) in [
      (12, 1, 2),
      (24, 1, 1),
      (16, 1, 3),
      (32, 1, 3),
      (32, 3, 2),
      (16, 3, 34892),
      (32, 1, 34895),
      (16, 3, 42),
    ] {
    assert_true(
      container_error(zip_fixture(bits, format, predictor, data))
      is Unsupported(_),
    )
  }
  assert_true(
    container_error(container_fixture(extra={ 317: (3, [2]) })) is Invalid(_),
  )
  let damaged = data.to_array()
  damaged[damaged.length() - 1] = 0xff
  let padded = zip_fixture(16, 3, 1, data + b"\x00\x00\xff")
  let decoded = decode(padded)
  assert_eq(
    decoded.to_le_bytes(),
    reassemble(zip_fixture(16, 3, 1, data)).to_le_bytes(),
  )
  assert_true(
    decoded.meta.compatibility.issues.any(i => i.field == "StripByteCounts"),
  )
  assert_eq(reassemble(padded).to_le_bytes(), decoded.to_le_bytes())
  for
    bad in [
      b"\x78\x9c",
      b"broken",
      Bytes::from_array(damaged),
      data[:data.length() - 1].to_owned(),
      Bytes::from_array(damaged) + b"\x00\x00",
      data[:data.length() - 1].to_owned() + b"\x00\x00",
      @zlib.compress(Bytes::make(59, 0)),
      @zlib.compress(Bytes::make(61, 0)),
      @zlib.compress(Bytes::make(61, 0)) + b"\x00",
    ] {
    let result = Ok(decode(zip_fixture(16, 3, 1, bad))) catch { e => Err(e) }
    assert_true(result is Err(Invalid(_)))
  }
}
