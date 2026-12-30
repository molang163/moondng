// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
let signature : Bytes = b"\x00\x00\x00\x0cJXL \x0d\x0a\x87\x0a\x00\x00\x00\x14ftypjxl \x00\x00\x00\x00jxl "

///|
test "bit fields are little-endian and cannot borrow from the next section" {
  let r = Reader::new(b"\x02\xd3\xa7\x41\x55\xff"[1:5])
  assert_eq(r.take(5), 19)
  assert_eq(r.take(9), 318)
  assert_eq(r.take(2), 2)
  assert_eq(r.take(16), 0x5541)
  assert_true((Ok(r.take(1)) catch { e => Err(e) }) is Err(Truncated(_)))
}

///|
test "the encoder's single-group header survives boxed and split streams" {
  for (ch, floating) in [(1, false), (3, false), (3, true)] {
    let data = @enc.encode(
      FixedArray::make(5 * 2 * ch, 3),
      5,
      2,
      ch,
      16,
      floating~,
    )
    let box = signature + b"\x00\x00\x00\x00jxlc" + data
    let split = signature +
      b"\x00\x00\x00\x0djxlp\x00\x00\x00\x00\xff" +
      b"\x00\x00\x00\x08free\x00\x00\x00\x00jxlp\x80\x00\x00\x01" +
      data[1:].to_owned()
    for raw in [data, box, split] {
      let header = read_header(raw)
      assert_eq((header.width, header.height, header.channels), (5, 2, ch))
      assert_eq((header.bit_depth, header.floating), (16, floating))
      assert_eq((header.group_size, header.groups), (256, 1))
      assert_eq(parse(raw).section(0), parse(data).section(0))
    }
  }
}

///|
// The directory of a cjxl -d 0 -e 1 grayscale ramp, with dummy payload.
test "a short last column still has a separate group and bounded TOC entry" {
  let head = b"\xff\x0a\x08\x80\x00\x04\x08\x8a\x0b\x01\x08\x02\x01\x00\x88\x02\x00\x00\x80\x02\x28\x80\x00"
  let bytes = head + Bytes::make(184, 0)
  let frame = parse(bytes)
  assert_eq(
    (frame.header.width, frame.header.height, frame.header.groups),
    (513, 2, 3),
  )
  assert_eq(frame.section(0).length(), 162)
  assert_eq(frame.section(5).length(), 2)
  assert_true(
    (Ok(read_header(bytes[:bytes.length() - 1])) catch { e => Err(e) })
    is Err(Truncated(_)),
  )
}

///|
test "VarDCT is out of scope even when there is a Modular substream" {
  let bytes = @enc.encode_lossy(FixedArray::make(64, 0), 8, 8, 1, 1.0)
  assert_true(
    (Ok(read_header(bytes)) catch { e => Err(e) }) is Err(Unsupported(_)),
  )
}

///|
test "unsupported features are reported before any dependent fields" {
  let stream = @enc.encode(FixedArray::make(6, 0), 2, 1, 3, 16)
  // Fixed 9-bit dimensions and explicit integer depth in this encoder.
  let animation = stream[:5].to_owned() + b"\x08\x02"
  let extra = stream[:6].to_owned() + b"\x47"
  let passes = stream[:11].to_owned() + b"\x0a"
  for
    (data, reason) in [
      (animation, "preview or animation"),
      (extra, "extra channels"),
      (passes, "multiple passes"),
    ] {
    let err = try {
      ignore(read_header(data))
      ""
    } catch {
      Unsupported(s) => s
      e => raise e
    }
    assert_eq(err, reason)
  }
}
