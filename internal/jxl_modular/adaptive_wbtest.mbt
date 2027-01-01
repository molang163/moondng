// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// At the bottom right of a 5x5 image, only the low bands have a sample.
// The shared tree predicts 7 for local channel zero and 9 for the rest.
test "empty edge bands do not consume local Modular channel numbers" {
  let model : Model = {
    nodes: [Split(0, 0, 1), Leaf(0, 0, 9, 1), Leaf(1, 0, 7, 1)],
    code: Reader::new(b"\xf2\x01").entropy(2, 0),
    weights: None,
    first_error: 0,
    error_codes: [],
  }
  let band = (w, h) => Channel::{
    data: FixedArray::make(w * h, 0),
    start: 0,
    w,
    h,
    shift: 257,
  }
  let bands = [band(2, 3), band(3, 3), band(3, 2), band(3, 3)]
  let grid : BandGrid = { steps: [], bands, sections: [[], bands], }
  let r = Reader::new(b"\x03")
  grid.read(r, Some(model), 8, 1, 24, 5, 4, 3)
  r.end_section()
  assert_eq(bands[1].data[8], 7)
  assert_eq(bands[3].data[8], 9)
}

///|
// Original 6x4 pattern sent through cjxl at effort 7. One input forces
// predictor 6, the other lets the encoder choose its own model.
test "adaptive RGB streams reconstruct all three channels" {
  let weighted = b"\xff\x0a\x18\x40\x10\x50\x5c\x08\x08\x00\x01\x00\x7c\x01\x4b\x18" +
    b"\x8b\x15\x92\x58\x43\xdd\xd8\xcd\x79\x33\x4b\x5e\x5e\xbb\x80\x00" +
    b"\xfc\x02\x81\x01\x1c\x40\x62\x64\x46\x61\x64\x46\x62\x64\x46\x61" +
    b"\xc4\x14\xcc\xc5\x8e\x15\xe5\x0d\x06\xa6\xad\x54\x1f\xdb\x0c\xff" +
    b"\xb4\x1d\x52\x2d\x7d\xfd\x3c\x48\x33\xd7\x27\xf7\xb7\x58\xe6\x5b" +
    b"\x9d\x77\x7c\x91\x81\xc7\x1a\x1b\xb7\x15\x46\xe7\x4d\x74\x97\x56" +
    b"\x9a\xf8\x88\x55\x94\x42\x4b\x57\xec\x08\x91\x89\x2b"
  let automatic = b"\xff\x0a\x18\x40\x10\x50\x5c\x08\x08\x00\x01\x00\x2c\x01\x4b\x18" +
    b"\x93\x8e\x83\x83\x99\x22\x24\x3b\x01\xe7\x1d\x8e\x2b\x2e\x26\x94" +
    b"\x4d\xcc\xed\xc0\x7b\x81\xc0\x00\x46\x44\x45\x74\xc4\x4b\x44\x47" +
    b"\x54\x44\x47\xbc\x44\x7c\x73\x2e\xc4\x1e\x73\xfe\x20\xf6\xe0\x37" +
    b"\xb1\x07\xab\x81\x7d\x38\x7f\xae\x9f\xf3\xe7\xfa\x39\x7f\x30\x3e" +
    b"\x9f\x11\x08\xc4\xf6\xf7\x37\x04\x41"
  for data in [weighted, automatic] {
    let image = decode(data)
    for y in 0..<4 {
      for x in 0..<6 {
        let i = (y * 6 + x) * 3
        assert_eq(image.samples[i].to_int(), x + 1)
        assert_eq(image.samples[i + 1].to_int(), 40 * y)
        assert_eq(image.samples[i + 2].to_int(), 255 * ((x + y) % 2))
      }
    }
  }
}

///|
// One gradient leaf, equiprobable tokens 0 and 2. Forty-eight symbols
// force three 16-bit renormalizations before the final state check.
let ans_row : Bytes = b"\xff\x0a\x00\x00\x5e\xe0\x07\x28\x5a\x04\x08\x02\x01\x00\x48\x00" +
  b"\x89\xfc\x52\xa1\x82\xbc\x01\x80\x49\x90\x13\x00\x24\x23\xc2\x92\x00\x4a"

///|
test "ANS reloads the low word and checks the terminal state" {
  let image = decode(ans_row)
  assert_eq(image.samples.length(), 48)
  for i, v in image.samples {
    assert_eq(v.to_int(), (i + 2) / 3)
  }
  let altered = ans_row[:33].to_owned() + b"\x4b"
  assert_true(
    (Ok(decode(altered)) catch { e => Err(e) })
    is Err(Invalid("ANS final state")),
  )
}

///|
// An error above zero selects the {2,6} histogram, otherwise {4,5}.
// The predictor sees all four edges, including at a width of seven.
test "weighted prediction chooses an ANS distribution for each sample" {
  let data = b"\xff\x0a\x38\x00\x0c\xe0\x07\x28\x5a\x04\x08\x02\x01\x00\x68\x00" +
    b"\x89\xfc\x04\x09\x0c\x9c\x20\x98\xb2\x1f\x25\x00\x5e\x54\x00\x38" +
    b"\x48\x00\x36\xe1\x46\xa4\xad\x0c\x28\x07"
  let expected : FixedArray[UInt16] = [
    2, 4, 6, 8, 10, 12, 14, 6, 9, 12, 10, 14, 17, 19, 10, 14, 16, 17, 14, 19, 23,
    14, 18, 21, 23, 18, 22, 27, 19, 18, 22, 25, 19, 25, 31, 22, 18, 24, 27, 24, 24,
    33, 25, 23, 28, 31, 31, 26, 35, 27, 29, 28, 32, 35, 27, 38,
  ]
  assert_true(decode(data).samples == expected)
  // Same residuals, using the 4/2/0 HybridUint configuration.
  let mixed = b"\xff\x0a\x38\x00\x0c\xe0\x07\x28\x5a\x04\x08\x02\x01\x00\x6c\x00" +
    b"\x89\xfc\x04\x09\x0c\x9c\x20\x98\xa2\xa0\x78\x94\x00\x78\x51\x01" +
    b"\xe0\x20\x01\xd8\x84\x1b\x91\xb6\x32\xa0\x1c"
  assert_true(decode(mixed).samples == expected)
}

///|
// Two histograms with tokens 16/22 and 25/29. Every token has extra
// bits, even the ones that first require the low 16 bits of ANS state.
test "adaptive ANS refills precede the hybrid integer extension" {
  let data = b"\xff\x0a\x38\x00\x0c\xe0\x07\x28\x5a\x04\x08\x02\x01\x00\xdc\x00" +
    b"\x89\xfc\x04\x09\x0c\x9c\x20\x98\xa2\xa0\x38\x21\x0d\x00\xcf\xcc" +
    b"\x06\xc0\x7a\x02\x82\x09\x43\x65\x07\xa1\x43\xcd\xb2\x1d\x0f\xf1" +
    b"\x50\xf1\x41\x3c\xac\x2c\x55\xf5\x88\x0e\x2a\x07\x71\x54\x0e\xcc" +
    b"\xf2\x10\x72\xa8\xec\x41\x12"
  let expected : FixedArray[UInt16] = [
    43, 87, 132, 178, 225, 265, 306, 121, 105, 192, 325, 377, 327, 351, 146, 172,
    196, 332, 453, 447, 388, 204, 233, 272, 306, 499, 546, 492, 184, 226, 283, 389,
    427, 540, 599, 207, 231, 345, 408, 471, 521, 633, 267, 404, 360, 436, 522, 644,
    600, 403, 453, 525, 477, 599, 714, 703,
  ]
  assert_true(decode(data).samples == expected)
  let short = data[:14].to_owned() + b"\xd8\x00" + data[16:70].to_owned()
  assert_true((Ok(decode(short)) catch { e => Err(e) }) is Err(Truncated(_)))
}

///|
test "RGB palette entries are stored by component, output by pixel" {
  let data = b"\xff\x0a\x18\x40\x10\x50\x5c\x08\x08\x00\x01\x00\x44\x00\x59\x20" +
    b"\x04\x00\xf9\xa5\x42\x85\x3f\xa4\x04\x64\xab\xaa\xaa\xaa\x2a"
  let image = decode(data)
  assert_eq(image.samples.length(), 72)
  for i, v in image.samples {
    assert_eq(v.to_int(), 1 + i / 3 % 2 + i % 3)
  }
}

///|
// Grayscale ramps through cjxl 0.13 at distance 0 and effort 7.
// The 7×5 streams use automatic selection and predictor 13. The 63×30
// ramp changes direction between regions and causes a mixed tree.
test "per-pixel Modular rules include predictor 13 and adaptive errors" {
  let automatic = b"\xff\x0a\x20\x40\x10\x14\x17\x02\x08\x00\x01\x00\x68\x00\x4b\x28" +
    b"\x36\x46\x1f\xdf\x14\x14\x24\x89\x64\xa8\xde\x10\x00\x05\xfe\x79" +
    b"\x71\xf5\x16\x93\x98\xc4\x24\x26"
  let average = b"\xff\x0a\x20\x40\x10\x14\x17\x02\x08\x00\x01\x00\x88\x00\x4b\x28" +
    b"\x14\x68\x21\x89\x64\xa0\x9e\xdc\xf8\x17\x43\x4b\xbf\x59\x55\xfd" +
    b"\x9e\xf5\x1b\x8c\xbe\xd1\x80\x74\x1d\x00\xd2\x75\x00\x48\xd7\x01"
  let mixed = b"\xff\x0a\xe8\x00\x7c\x80\xa0\xb8\x10\x08\x00\x01\x00\x3c\x01\x4b" +
    b"\x28\x32\xdd\x84\xbd\x36\x0a\x33\x85\x83\x6f\x0a\x07\x5f\x15\x14" +
    b"\x94\x44\x51\x30\x02\x1b\x2e\x06\x21\x4e\x0c\x66\x0d\xdd\xa4\x18" +
    b"\x63\x44\x8c\x88\xc1\x14\xc7\x60\xa5\xa8\x11\x63\xc6\xa0\x1c\x60" +
    b"\xfc\x1b\x42\xc3\x36\x32\xb0\xf8\x89\xba\xdd\xc3\xd5\xf3\x01\x9b" +
    b"\x3a\xf0\xbd\x8f\x42\x58\x40\xda\x0e\xf4\x32\x09\x01\x02"
  for b in [automatic, average] {
    let image = decode(b)
    assert_eq(image.samples.length(), 35)
    for i, v in image.samples {
      let x = i % 7
      let y = i / 7
      assert_eq(v.to_int(), 2 * x + 7 * y + (if x % 5 < 3 { 25 } else { 0 }))
    }
  }
  let wide = decode(mixed)
  assert_eq(wide.samples.length(), 63 * 30)
  for i, v in wide.samples {
    let x = i % 63
    let y = i / 63
    assert_eq(
      v.to_int(),
      if y > 18 {
        x / 10 * 35
      } else {
        (x * 3 + y * 4) % 256
      },
    )
  }
}

///|
// Hand-packed streams from the DNG palette fixtures. Both use West.
// In the second stream the stored one at (x,y) is a difference.
test "palette deltas predict only the selected entries" {
  let lookup = b"\xff\x0a\x20\x20\xfc\x00\x45\x8b\x08\x00\x01\x00\x24\x00\xcb\x02\x58\xc0\x10\x5e\x00\x04\x08"
  let delta = b"\xff\x0a\x20\x20\xfc\x00\x45\x8b\x08\x00\x01\x00\x28\x00\xcb\x02\x58\xc0\x10\x5e\x00\x04\x0a\x08"
  for (input, step) in [(lookup, 0), (delta, 1)] {
    let image = decode(input)
    for y in 0..<5 {
      for x in 0..<6 {
        assert_eq(image.samples[6 * y + x].to_int(), 1 + step * (x + y))
      }
    }
  }
}

///|
test "RCT 10 has green as base, blue and red differences" {
  let (_, ops, _) = Reader::new(b"\x01\x44").transforms(3)
  guard ops[0] is Mix(start, id) else { fail("expected RCT") }
  let data : FixedArray[Int32] = [10, 40, -6]
  undo_mix(data, 1, start, id)
  assert_eq((data[0], data[1], data[2]), (4, 10, 50))
}

///|
// Synthetic 6x4 RGB, one explicit colour plus signed palette deltas.
// Only the predictor changes. Check all 72 samples against weighted
// sums of the unscaled 8-bit RGB output from djxl.
test "relative palette entries use the selected predictor" {
  let stream = b"\xff\x0a\x18\x40\x10\x50\x5c\x08\x08\x00\x01\x00\x38\x01\x59\x20" +
    b"\x02\x00\xf9\xa1\x14\x4a\xd6\xa7\xaa\x88\xaa\xaa\xcc\xcc\xcc\xcc" +
    b"\xcc\xcc\xcc\xcc\xcc\xcc\xcc\xcc\xcc\xcc\xcc\xcc\xcc\xcc\xcc\xcc" +
    b"\xcc\xcc\xcc\xcc\xcc\xcc\xcc\xcc\xcc\xcc\xcc\xcc\x38\x1a\x82\x00" +
    b"\xba\xf0\x69\xe2\x02\x96\xc2\xfc\x8e\x2d\x30\x90\xcc\x41\xd0\x85" +
    b"\x4f\x13\x17\xb0\x14\xe6\x77\x6c\x81\x81\x64\x0e"
  let reference : FixedArray[Int32] = [
    59082, 220924, 212694, 209411, 213458, 212754, 200482, 206171, 212776, 234308,
    217879, 208094, 206878, 214005,
  ]
  for mode in 0..<14 {
    let code = stream[:17].to_owned() +
      Bytes::make(1, (mode << 3).to_byte()) +
      stream[18:].to_owned()
    let values = decode(code[:]).samples
    assert_eq(values.length(), 72)
    let mut sum = 0
    for i, v in values {
      sum += (i + 1) * v.to_int()
    }
    assert_eq(sum, reference[mode])
  }
}

///|
test "implicit palette delta signs, scaling and extra channels" {
  let p : Palette = {
    channel: 0,
    count: 4,
    colors: 0,
    deltas: 0,
    predictor: 0,
    entries: [],
  }
  let entries : Array[(Int32, Int32, Int32, Int32)] = [
    (20, -45, -45, -24),
    (28, -45, -24, 24),
    (31, 0, 0, -64),
    (52, 96, 96, 0),
  ]
  for e in entries {
    let (i, x, y, z) = e
    let k = -2 * i
    assert_eq((p.entry(k, 0, 8), p.entry(k, 1, 8), p.entry(k, 2, 8)), (x, y, z))
    assert_eq(p.entry(k - 1, 2, 10), -z * 4)
    assert_eq(p.entry(k, 3, 8), 0)
  }
}

///|
// A shared tree emits one when property 1 exceeds the threshold.
// At 257 pixels there is one LF group. At 2049 there are two.
test "Modular stream numbers reserve all LF sections and quantizers" {
  let narrow = b"\xff\x0a\x00\x00\x00\xe2\x07\x28\x5a\x04\x08\x02\x01\x00\x24\x00" +
    b"\x00\x00\x40\x00\x04\x00\xcb\x5f\x2a\x01\x41\x6d\x02\xc8\x37\x03" +
    b"\x03"
  let wide = b"\xff\x0a\x00\x80\x00\x10\x7e\x80\xa2\x45\x08\x02\x01\x00\x24\x00" +
    b"\x00\x00\x00\x00\x04\x40\x00\x04\x40\x00\x04\x40\x00\x04\x40\x00" +
    b"\x04\x00\xcb\x5f\x30\x01\x01\x6e\x02\xc8\x37\x03\x03\x03\x03\x03" +
    b"\x03\x03\x03\x03"
  for stream in [narrow, wide] {
    let image = decode(stream[:])
    for i, v in image.samples {
      assert_eq(v.to_int(), if i < 256 { 0 } else { 1 })
    }
  }
}
