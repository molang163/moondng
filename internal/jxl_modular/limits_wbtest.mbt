// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
let signature : Bytes = b"\x00\x00\x00\x0cJXL \x0d\x0a\x87\x0a\x00\x00\x00\x14ftypjxl \x00\x00\x00\x00jxl "

///|
test "every byte truncation of a bare or boxed ANS stream fails" {
  for bytes in [ans_row, signature + b"\x00\x00\x00\x00jxlc" + ans_row] {
    assert_eq(decode(bytes).samples.length(), 48)
    for n in 0..<bytes.length() {
      assert_true((Ok(decode(bytes[:n])) catch { e => Err(e) }) is Err(_))
    }
  }
  // Correct the TOC to conceal the missing low byte of the last ANS refill.
  let short = ans_row[:14].to_owned() + b"\x44\x00" + ans_row[16:33].to_owned()
  assert_eq(read_header(short).width, 48)
  assert_true((Ok(decode(short)) catch { e => Err(e) }) is Err(Truncated(_)))
}

///|
test "image dimensions and sample count are bounded before entropy parsing" {
  for
    (prefix, reason) in [
      (b"\xff\x0a\x06\x00\x80\x00\x20\x00\x00\x00\x02", "height"),
      (b"\xff\x0a\x04\x00\x00\x03\x00\x40\x00\x00\x02", "width"),
      (b"\xff\x0a\xfc\xff\x01\xfe\xff\x00\x20", "sample count"),
      (b"\xff\x0a\x54\xd0\x00\xfe\x7c\x00\x20", "sample count"),
    ] {
    let status = try {
      ignore(decode(prefix))
      ""
    } catch {
      LimitExceeded(s) => s
      e => raise e
    }
    assert_eq(status, reason)
  }
  // An 8000x6666 RGB header is below the cap; it needs the next field.
  let below = b"\xff\x0a\x4c\xd0\x00\xfe\x7c\x00\x20"
  assert_true((Ok(decode(below)) catch { e => Err(e) }) is Err(Truncated(_)))
}

///|
test "image groups must own bytes even for a one-pixel final group" {
  let missing = b"\xff\x0a\x00\x80\x00\x04\x08\x8a\x0b\x01\x08\x02" +
    b"\x01\x00\x38\x00\x00\x00\x40\x00\x04\x00\x00\xcb" +
    b"\x2f\x15\x2a\x02\xce\xff\x91\x3b\x14\x00\xee\x71\x00\x23\x23"
  assert_true(
    (Ok(read_header(missing)) catch { e => Err(e) }) is Err(Invalid(_)),
  )
  let huge = ans_row[:14].to_owned() + b"\xff\xff\xff\xff"
  assert_true(
    (Ok(read_header(huge)) catch { e => Err(e) }) is Err(Truncated(_)),
  )
  let extra = ans_row + b"\x00"
  assert_true((Ok(read_header(extra)) catch { e => Err(e) }) is Err(Invalid(_)))
}

///|
test "a fragment cannot wrap an offset or change the part order" {
  let part = b"\x00\x00\x00\x0djxlp\x00\x00\x00\x00\xff"
  let last = b"\x00\x00\x00\x00jxlp\x80\x00\x00\x02" + ans_row[1:].to_owned()
  for
    box in [
      b"\x00\x00\x00\x01jxlc\xff\xff\xff\xff\xff\xff\xff\xff",
      b"\x00\x00\x00\x07free",
      b"\x00\x00\x00\x01jxlc\x00\x00\x00\x00\x00\x00\x00\x0f",
      part,
      part + last,
      part + b"\x00\x00\x00\x00jxlc" + ans_row,
    ] {
    assert_true(
      (Ok(read_header(signature + box)) catch { e => Err(e) }) is Err(_),
    )
  }
}

///|
test "new section readers cannot reset the model allocation budget" {
  let section = parse(ans_row).section(0)
  let first = Reader::new(section, budget={ entries: 5000, })
  ignore(first.take(2))
  ignore(first.group(None, 1))
  let next = Reader::new(section, budget=first.budget)
  ignore(next.take(2))
  assert_true(
    (Ok(next.group(None, 1)) catch { e => Err(e) })
    is Err(LimitExceeded("model storage")),
  )
}

///|
// Each 256 × 1 group starts with +1 or +2, followed by 255
// zeroes. The complete code has depths 1..14, 15, 15. Only one such
// table needs to be live even though the image has 64 local trees.
test "independent group prefix tables fit the same workspace" {
  let stream = @buffer.Buffer()
  stream.write_bytesview(
    b"\xff\x0a\x00\x00\xff\x7f\xc0\x0f\x50\xb4\x08\x08\x02\x01\x00\x18",
  )
  for _ in 0..<14 {
    stream.write_byte(b'\x00')
  }
  for _ in 0..<32 {
    stream.write_bytesview(b"\xd0\x00\x0d")
  }
  stream.write_bytesview(b"\x89\xfc\x52\xa1\x42\x09")
  for i in 0..<64 {
    stream.write_bytesview(b"\x22\xbf\x54\xa8\x50\x72\x4e\x55\x11\x55\x55\x21")
    // Swap the lengths of tokens 2 and 4 between adjacent groups.
    stream.write_bytesview(if i % 2 == 0 { b"\xb1\xa8" } else { b"\xa9\xb0" })
    stream.write_bytesview(b"\x79\x64\xf5\xec\xfd\x0f")
    for _ in 0..<32 {
      stream.write_byte(b'\x00')
    }
  }
  let image = decode(stream.to_bytes())
  assert_eq(image.header.groups, 64)
  assert_eq(image.samples.length(), 16384)
  for i, sample in image.samples {
    assert_eq(sample.to_int(), 1 + i / 256 % 2)
  }
}
