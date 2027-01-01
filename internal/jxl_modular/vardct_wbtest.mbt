// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// P6, 19x18, RGB = (13x, 15y, 7x + 6y). Encoded by cjxl 0.13.0
// with -d 1 -e 7 and checked at both edges and inside with djxl -b 8.
let ramp = b"\xff\x0a\x88\x00\x24\x80\x84\xe2\x42\x00\x13\x88\x02\x00\x3c\x02\xb5\x9f\xe0\x25\x8c\xcd\xf6\xc2\x20\x21\xe1\x04\x3c\xb5\xf9\x07\x9a\xc1\x8f\x76\x84\xe3\xf7\x2e\x76\x8c\x81\xcb\x61\x14\xa5\x6d\xaa\x8b\x6c\xe2\x00\xe6\xba\x60\x26\x7d\x09\xb4\x3e\x62\x68\xe0\xf0\xe7\x7c\xfd\x3e\x00\x00\x00\x15\x52\x20\x09\x30\x5a\x95\xba\x18\x2f\xc6\x13\xef\xe2\xbd\x48\x42\xf1\xab\x98\x38\x0e\xac\x6f\xad\x0f\x1e\xac\x46\x73\x77\x6b\xcf\x6e\x1f\xba\x13\x72\x37\x04\xd1\x6b\x87\x9a\x1d\xbe\xf6\x64\x05\x71\xe4\xd9\x8a\xf6\xcf\x9d\x83\x5d\x74\xe7\xc6\xa7\x94\xb9\x22\x47\xd4\x3a\x69\x76\x26\xe2\x18\x3b\x1b\xcc\x86\x39\x9f\xe5\xae\x47\x3a\x7f\x17\x00\x11"

///|
test "VarDCT decodes an odd XYB ramp in storage order" {
  let pixels = decode_vardct(ramp[:], (None : FixedArray[UInt16]?))
  assert_eq((pixels.width, pixels.height, pixels.channels), (19, 18, 3))
  assert_eq(pixels.transfer, 13)
  for
    (x, y, r, g, b) in [
      (0, 0, 0, 4, 2),
      (18, 0, 230, 6, 127),
      (0, 17, 15, 254, 101),
      (18, 17, 236, 252, 221),
      (7, 9, 93, 135, 104),
      (15, 15, 193, 226, 196),
      (8, 16, 99, 240, 148),
      (2, 1, 23, 16, 18),
      (17, 3, 222, 49, 133),
      (9, 10, 116, 151, 122),
    ] {
    for c, v in [r, g, b] {
      let code = sample_code(srgb_encode(pixels.planes[c][19 * y + x]), 255.0)
      assert_true((code - v).abs() <= 1)
    }
  }
}

///|
test "VarDCT truncated entropy and invalid signatures are rejected" {
  for cut in [0, 1, 2, 3, 5, 14, 61, 108, ramp.length() - 1] {
    let rejected = try {
      ignore(decode_vardct(ramp[:cut], (None : FixedArray[UInt16]?)))
      false
    } catch {
      Truncated(_) | Invalid(_) => true
      _ => false
    }
    assert_true(rejected)
  }
}

///|
test "all transform scan orders visit every frequency once, LF first" {
  for shape in shapes {
    let w = 8 * shape.w.max(shape.h)
    let h = 8 * shape.w.min(shape.h)
    let seen = FixedArray::make(w * h, false)
    for i, k in zigzag(w, h) {
      assert_false(seen[k])
      seen[k] = true
      assert_eq(k / w < h / 8 && k % w < w / 8, i < w * h / 64)
    }
  }
}

///|
test "interpolation clips to the local range even on single-pixel planes" {
  let p = Planes::new(1, 1)
  for c in 0..<3 {
    p.data[c][0] = Float::from_int(c - 1)
  }
  for factor in [2, 4, 8] {
    let a = p.enlarge(factor, factor - 1, factor)
    for c in 0..<3 {
      for v in a.data[c] {
        assert_eq(v, p.data[c][0])
      }
    }
  }
}

///|
// Hand-coded 16x16 linear 16-bit frame. One AC coefficient of 320 per
// 8x8 tile and plane, at successive positions in scan order. This uses
// distinct kernels per channel and all three EPF parameter overrides.
// Reference endpoints are from libjxl's interleaved float output.
test "VarDCT custom restoration values follow the encoded channel order" {
  let input = b"\xff\x0a\x03\x02\x7e\x22\x01\x00\x40\xfc\xd1\xf2\x11\xe2\xfa\xf2\x51\xe2\x7a\xa2\xf0\x72\x33\x19\x5c\x19\x00\x1a\x33\x9b\x66\x1c\x33\x1d\x00\x9e\x66\x9e\x00\x46\x00\x44\x00\x40\x2a\x00\x00\x00\x67\x76\x34\x77\x00\x8b\x00\x74\x00\x8c\x00\xff\xff\x26\x00\x00\x00\x00\x00\x01\x21\xf2\xf9\x16\xf9\xfc\xe3\x02\x07\xe0\x2b\x7f\x02\x4a\x00\x02\x00\xb4\xbb\x73\xce\x71\x1c\x87\xc3\x61"
  let f = decode_vardct(input[:], (None : FixedArray[UInt16]?))
  for c, start in [0.13932799F, 0.7802174F, 1.4730729F] {
    assert_true((f.planes[c][0] - start).abs() < 0.00001F)
  }
  for c, end in [0.19109866F, 1.0653533F, 2.5111856F] {
    assert_true((f.planes[c][255] - end).abs() < 0.00001F)
  }
}

///|
// A 16x16 direct-colour frame with no AC, a constant strength of 512,
// zero chroma correlation and LF codes (16, 32, 8) in Y, X, B order.
// Compare the corners before clipping with libjxl's binary32 output.
test "VarDCT grain uses the same reflected border for all three planes" {
  let input = b"\xff\x0a\x03\x02\x7e\x22\x01\x10\x00\x04\x00\x88\x00\x00\x02\x08\x20\x80\x00\x02\x08\x20\x80\xff\xff\x26\x00\x00\x00\x00\x00\x01\x21\xf2\xf9\x0d\x48\x08\x08\x58\xf5\x0f\x8b\x7c\xbe\xca\x07"
  let f = decode_vardct(input[:], (None : FixedArray[UInt16]?))
  for c, start in [0.00102781F, 0.09329121F, 0.001953125F] {
    assert_true((f.planes[c][0] - start).abs() < 0.000001F)
  }
  for c, end in [-0.00071607F, -0.00967905F, 0.001953125F] {
    assert_true((f.planes[c][255] - end).abs() < 0.000001F)
  }
}

///|
// 3x3 interior cutout of a direct-colour LF grid. Values are given in
// quantizer steps. The centre of the second plane controls all planes.
// libjxl float output, divided by the step of each plane.
test "VarDCT DC smoothing keeps unit gain before computing the gap" {
  let p = Planes::new(3, 3)
  let codes : Array[Array[Int32]] = [
    [9081, 9083, 9083, 9082, 9083, 9083, 9082, 9083, 9081],
    [9083, 9082, 9081, 9083, 9083, 9083, 9083, 9082, 9082],
    [9083, 9081, 9083, 9081, 9081, 9082, 9081, 9081, 9081],
  ]
  let scales : FixedArray[Float] = [65536.0F, 8192.0F, 4096.0F]
  for c, grid in codes {
    for i, n in grid {
      p.data[c][i] = Float::from_int(n) / scales[c]
    }
  }
  p.smooth([1.0F / scales[1], 1.0F / scales[0], 1.0F / scales[2]])
  for c, expected in [9082.640625F, 9082.5078125F, 9081.326171875F] {
    assert_eq(p.data[c][4] * scales[c], expected)
  }
}

///|
// Direct-colour LF codes (1032, 1203, 842) in Y, X, B order with
// non-constant noise strength. Reference values are unrounded float
// output from libjxl, before clipping to the requested bit depth.
test "VarDCT noise mixes red and green strengths at binary32 precision" {
  let input = b"\xff\x0a\x03\x02\x7e\x22\x01\x10\x00\x04\x00\x90\x00\x2f\x58\x95\x07\x1c\x4b\xdd\xe4\xb8\x3a\xff\xff\x26\x00\x00\x00\x00\x00\x01\x21\xf2\xf9\xd7\x2c\x49\x69\x10\x68\x96\x55\xff\xb0\xc8\xe7\xab\x7c"
  let f = decode_vardct(input[:], (None : FixedArray[UInt16]?))
  for
    (i, r, g) in [
      (0, 0.021421417594F, 0.154267326F),
      (119, 0.016732173041F, 0.10766495019F),
      (255, 0.017614437267F, 0.12233761698F),
    ] {
    assert_eq(f.planes[0][i], r)
    assert_eq(f.planes[1][i], g)
    assert_eq(f.planes[2][i], 0.20556640625F)
  }
}

///|
// 8x8 direct-colour black, each extra plane filled with 255 (one
// entropy cluster). Red at 1/2 solidity, depth, then green at 1/4.
// djxl -b 16 returns 0x6000, 0x4000, 0 on every pixel.
test "VarDCT spot channels composite in order with intervening depth" {
  let input = b"\xff\x0a\x01\x00\x7e\x1a\x04\x00\x00\x0f\x00\x00\x00\x00\x00\x8e\x00\x04\x00\x00\x00\x00\x0f\x00\x00\x00\x8d\x04\x00\x00\x00\x04\x00\x5c\x00\xff\xff\x26\x00\x00\x00\x00\x00\x01\x89\x7c\x7e\xf4\x0f\xff\x88\x7c\x3e\x91\xcf\x57\xf9\x00"
  let f = decode_vardct(input[:], (None : FixedArray[UInt16]?))
  for c, expected in [0.375F, 0.25F, 0.0F] {
    for v in f.planes[c] {
      assert_eq(v, expected)
    }
  }
}

///|
// Uniform RGB (31,71,127) and two synthetic spot plates. Encoded with
// JxlEncoder, effort 7. The first crosses a group boundary with one
// column left over. The second changes predictor inside each plate.
test "Modular plate indices and mixed predictors in a VarDCT frame" {
  let checker = b"\xff\x0a\x10\x01\x00\x82\x02\x01\x00\xc0\x03\x00\x00\x00\x60\x26" +
    b"\x43\x00\x00\x00\x00\xf0\x00\x00\x98\xd9\x4c\x00\x30\x01\x88\x02" +
    b"\x00\x34\x81\x0a\x0c\x40\x0b\x24\x00\xb5\x9f\xe0\x25\x14\x51\x8e" +
    b"\x8d\xab\x15\xeb\xa3\xe5\xc8\x40\x42\xe1\x36\xc7\x51\x50\x78\xe0" +
    b"\x46\xe1\xc1\x28\x28\x28\x28\x38\x10\x08\x03\x21\x50\x88\x20\xc2" +
    b"\x01\xbb\xf1\x77\x77\xe3\xb6\xa3\x51\xa0\x04\x10\x83\x78\x81\x03" +
    b"\x00\x0a\x00\x00\xc0\x04\x80\xdf\xfb\xbd\xdf\xfb\xbd\xdf\xf7\x7e" +
    b"\xef\xf7\x7e\xef\xf7\x3e\x0d\xa0\xdc\x06\x00\x10\x04\x28\xf0\xe7" +
    b"\x80\xa0\xc5\x10\x95\x0a\x15\x88\x21\xa4\x61\x31\x4f\x11\x26\x0f" +
    b"\x9b\xff\x68\xdb\x03\x00\x05\xe7\xe6\x3e\xac\x04\xd6\xdc\xb6\x16" +
    b"\x29\x49\x00\xd3\x21\x68\x2f\x90\x1a\x8d\xe1\x51\x54\x1c\x7a\x52" +
    b"\xa4\xa6\x5c\xfe\x28\xfb\xe2\x11\xa3\x20\xd2\xf3\x05\xb9\x30\x5b" +
    b"\x32\x1d\x94\x53\xfd\x36\x50\x03\x63\x8b\xb9\x9d\xf9\xc4\x41\x6b" +
    b"\xa3\x20\xd5\x52\x87\x24\x65\xdb\x57"
  let ramp = b"\xff\x0a\x20\x02\x8c\x80\x02\x01\x00\xc0\x03\x00\x00\x00\x60\x26" +
    b"\x43\x00\x00\x00\x00\xf0\x00\x00\x98\xd9\x4c\x00\x30\x01\x88\x02" +
    b"\x00\x80\x04\xb5\x9f\xe0\x25\x9c\xa0\x3a\x58\xb4\x3b\xe2\xcb\x2b" +
    b"\x1e\x1e\x48\x8c\xeb\xb8\x1e\x7c\xed\xba\x1e\xfc\xfd\xeb\x7a\x70" +
    b"\x35\xff\xf1\x0a\x0a\xeb\xaa\xa0\xa0\xa0\xa0\xa0\xa0\xa0\x70\x70" +
    b"\xa1\xa0\xe0\x40\x84\xb1\x2a\x5a\x0a\x8c\x14\x8c\x14\x8c\x38\xe0" +
    b"\x2e\x8a\x99\x19\xf3\xd3\x56\x24\xec\x74\xb1\x37\x9c\x2b\xb0\xd3" +
    b"\x31\x46\xc6\x20\xc5\x18\x11\x83\x25\x63\x30\x8b\x03\x69\x58\x01" +
    b"\x90\xef\x24\xdf\x97\x30\x47\x80\xf7\x5c\x4b\xfe\x8f\xd5\x7b\xef" +
    b"\x4b\xef\x3d\xf8\xb5\xf7\xde\x5b\xd6\x7b\xcf\x5c\xee\xfd\x64\x84" +
    b"\xf7\xde\x93\x2b\x7a\xef\xbf\x2d\x7d\x85\x85\xf7\xde\xd7\x2c\x78" +
    b"\xef\x01\x99\xbd\xa7\x90\xf2\xde\x9f\xdb\x78\xef\xeb\xb7\xb5\x1f" +
    b"\xe2\x33\x69\xbd\xf7\xee\xd3\xd8\x7b\xef\xfd\x38\xb5\xf7\xde\x7b" +
    b"\xef\xd7\x8c\xbd\xf7\xde\xfb\x2e\x59\xef\xbd\xf7\xde\x7b\x74\x56" +
    b"\xef\xbd\xf7\xde\xf5\x85\x7a\xef\xbd\xf7\xce\xef\xdc\x7b\xef\xbd" +
    b"\x7b\x73\xf5\xde\x7b\xef\xbd\x77\x3a\xf7\xde\x7b\xef\x5d\xca\xb5" +
    b"\xf7\x5e\xa7\xde\x89\xee\x7a\xef\xbd\xf7\xae\x51\xde\x7b\xef\xbd" +
    b"\xf7\x04\x9f\xde\x7b\xef\xbd\x77\x40\xca\xde\x7b\x6f\x02\xa5\x06" +
    b"\x00\x80\x80\x40\xe5\x88\x34\x44\x2c\xdc\x6f\x45\x0c\x16\x84\xc4" +
    b"\x8c\x82\xf8\x01\x20\x85\x90\x13\x2a\x93\xd9\x73\x77\xb1\xb2\xdb" +
    b"\x4a\x12\x00"
  for kind, input in [checker, ramp] {
    let (r, w, h, enc, icc) = var_canvas(input[:])
    let frame = VImage::open(r.layer(w, h, enc, icc))
    ignore(frame.reconstruct(None))
    guard frame.extra is Some(extra) else { fail("missing spot plates") }
    assert_eq(extra.spots.length(), 2)
    for c, plate in extra.spots {
      for y in 0..<h {
        for x in 0..<w {
          let value = if kind == 0 {
            (x / 5 + y / 3 + c) % 2 * 255
          } else {
            ((x + 3) * 7 + y * (2 + c * 3)) % 256
          }
          assert_eq(plate[y * w + x], value)
        }
      }
    }
  }
}

///|
// Two synthetic Modular fixtures from the DNG input checks. RGB is
// constant with a fourth depth plane. Gabor must preserve a lone pixel.
test "render Modular depth map and Gabor without a VarDCT payload" {
  let depth = b"\xff\x0a\x20\x20\x30\x01\x24\x08\x00\x10\x00\x50\x00\x4b\x12\xa5\x42\x85\x24\x0a\x8d\x88\x2f\x20\x03\xc0\x18\x43\xbd\x5e\x00\x00\x00"
  let pixel = b"\xff\x0a\x00\x10\xfc\x00\x45\x8b\x08\x00\x11\x00\x24\x00\x4b\x18\x8b\x15\xc2\x79\xfc\x00\x77"
  let a = decode_vardct(depth[:], (None : FixedArray[UInt16]?))
  assert_eq((a.width, a.height, a.channels), (6, 5, 3))
  for c in 0..<3 {
    for v in a.planes[c] {
      assert_eq(sample_code(v, 255), c + 1)
    }
  }
  let b = decode_vardct(pixel[:], (None : FixedArray[UInt16]?))
  assert_eq((b.width, b.height, b.channels), (1, 1, 1))
  assert_eq(sample_code(b.planes[0][0], 65535), 12000)
}

///|
// 6x6 synthetic binary16 fixture with YCoCg and default squeeze.
test "restore squeezed chroma before the colour transform and Gabor" {
  let f = decode_vardct(
    b"\xff\x0a\x28\x10\x46\x00\x45\x8b\x08\x00\x11\x00\xb4\x00\x4b\x38\x46\xdc\xed\x15\x84\x8a\x34\x28\x8b\x9b\x01\x9c\xe4\xc0\x49\x0e\xbc\xc9\x11\x00\x03\x51\xee\x02\x00\x69\x06\x09\x00\x28\xd2\x06\xfb\x1f\x10\xf9\x5f\xd5\x11\x02\x24\xc0\x0a"[:],
    (None : FixedArray[UInt16]?),
  )
  assert_eq((f.width, f.height, f.channels), (6, 6, 3))
  for c in 0..<3 {
    assert_true((f.planes[c][35] - 0.011006494F).abs() < 0.00000001F)
  }
}

///|
// Hand-packed binary16 images. The reference values are linear green
// samples from libjxl, before conversion back to binary16.
test "draw a spline with two control segments" {
  let code = b"\xff\x0a\x28\x10\x46\x00\x45\x8b\xd8\x03\x10\x00\x50\x01\xf2\x0f" +
    b"\x1a\x42\x10\x4a\x15\x00\x00\x00\x00\x00\x00\x00\x00\x03\x00\x00" +
    b"\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x03\x00\x00" +
    b"\x00\x00\x00\x00\x00\x4b\x38\x46\xdc\xed\x15\x84\x8a\x34\x28\x8b" +
    b"\x9b\x01\x9c\xe4\xc0\x49\x0e\xbc\xc9\x11\x00\x03\x51\xee\x02\x00" +
    b"\x69\x06\x09\x00\x28\xd2\x06\xfb\x1f\x10\xf9\x5f\xd5\x11\x02\x24" +
    b"\xc0\x0a"
  let f = decode_vardct(code[:], (None : FixedArray[UInt16]?))
  for e in [(0, 0.02889181F), (14, 0.10703016F), (35, 0.023796216F)] {
    let (at, value) = e
    assert_true((f.planes[1][at] - value).abs() < 0.0000005F)
  }
}

///|
test "copy a patch from a stored reference before resampling" {
  let code = b"\xff\x0a\x28\x10\x46\x00\x45\x8b\x0c\x40\x00\x00\xb4\x00\x4b\x38" +
    b"\x46\xdc\xed\x15\x84\x8a\x34\x28\x8b\x9b\x01\x9c\xe4\xc0\x49\x0e" +
    b"\xbc\xc9\x11\x00\x03\x51\xee\x02\x00\x69\x06\x09\x00\x28\xd2\x06" +
    b"\xfb\x1f\x10\xf9\x5f\xd5\x11\x02\x24\xc0\x0a\x58\x00\x10\x00\xd4" +
    b"\x00\xf2\x0f\x1a\x42\x90\x94\x02\x2e\xe1\x18\x71\xb7\x57\x10\x2a" +
    b"\xd2\xa0\x2c\x6e\x06\x70\x92\x03\x27\x39\xf0\x26\x47\x00\x0c\x44" +
    b"\xb9\x0b\x00\xa4\x19\x24\x00\xa0\x48\x1b\xec\x7f\x40\xe4\x7f\x55" +
    b"\x47\x08\x90\x00\x2b\x00"
  let f = decode_vardct(code[:], (None : FixedArray[UInt16]?))
  assert_eq(f.planes[1][7], f.planes[1][21])
  assert_true((f.planes[1][7] - 0.00035286F).abs() < 0.00000002F)
}

///|
test "custom 2x kernel reads the upper triangle in codestream order" {
  let code = b"\xff\x0a\x58\x10\x46\x00\x45\x0b\x81\xed\x80\x0d\x21\x22\x81\x2d" +
    b"\xe1\x38\x21\x42\xd1\x47\x81\x4d\x31\x53\xe1\x58\x91\x5e\x21\x62" +
    b"\xf9\x64\xd1\x67\xa9\x6a\x01\x88\x00\x01\x00\xb4\x00\x4b\x38\x46" +
    b"\xdc\xed\x15\x84\x8a\x34\x28\x8b\x9b\x01\x9c\xe4\xc0\x49\x0e\xbc" +
    b"\xc9\x11\x00\x03\x51\xee\x02\x00\x69\x06\x09\x00\x28\xd2\x06\xfb" +
    b"\x1f\x10\xf9\x5f\xd5\x11\x02\x24\xc0\x0a"
  let f = decode_vardct(code[:], (None : FixedArray[UInt16]?))
  assert_eq((f.width, f.height), (12, 12))
  assert_true((f.planes[1][106] - 0.0072441623F).abs() < 0.00000002F)
  assert_true((f.planes[1][72] - 0.00040334283F).abs() < 0.00000002F)
}

///|
test "skip declared image extensions and check the end of the frame" {
  let code = b"\xff\x0a\x28\x10\x46\x00\x45\x2b\x48\x1a\x08\x00\x01\x00\xb4\x00" +
    b"\x4b\x38\x46\xdc\xed\x15\x84\x8a\x34\x28\x8b\x9b\x01\x9c\xe4\xc0" +
    b"\x49\x0e\xbc\xc9\x11\x00\x03\x51\xee\x02\x00\x69\x06\x09\x00\x28" +
    b"\xd2\x06\xfb\x1f\x10\xf9\x5f\xd5\x11\x02\x24\xc0\x0a"
  let accept_frame = (w, h) => w == 6 && h == 6
  assert_eq(inspect_stream(code[:], accept_frame~).bit_depth, 16)
  let short = code[:code.length() - 1]
  assert_true(
    (Ok(inspect_stream(short, accept_frame~)) catch { e => Err(e) }) is Err(_),
  )
}

///|
// Two synthetic RGB frames, the second replaces a 3x2 crop.
test "apply a partial frame over the preceding reference" {
  let code = b"\xff\x0a\x20\x20\x41\x31\x00\x58\x13\x08\x00\x90\x00\x00\x58\x00" +
    b"\x4b\x12\xa5\x42\x05\x52\x60\x03\x62\x24\x63\x30\x93\x07\x40\x10" +
    b"\xda\xc3\x04\xfc\xd4\x07\x08\x80\x10\x20\xc0\x00\x02\x22\x51\x01" +
    b"\x00\x48\x00\x4b\x12\xa5\x42\x85\x24\x16\x68\x60\xb0\xc0\x07\x60" +
    b"\x02\x01\xe0\x00\x00"
  let f = decode_vardct(code[:], (None : FixedArray[UInt16]?))
  assert_eq((f.width, f.height, f.channels), (6, 5, 3))
  for y in 0..<5 {
    for x in 0..<6 {
      let r = if x >= 2 && x < 5 && y >= 1 && y < 3 { 13 } else { 1 }
      for c in 0..<3 {
        assert_eq(sample_code(f.planes[c][y * 6 + x], 255.0), r + c)
      }
    }
  }
}

///|
// Both the target and the raw reference contain 0.0003528595 in green.
test "multiply a patch with clamping" {
  let code = b"\xff\x0a\x28\x10\x46\x00\x45\x8b\x0c\x40\x00\x00\xb4\x00\x4b\x38" +
    b"\x46\xdc\xed\x15\x84\x8a\x34\x28\x8b\x9b\x01\x9c\xe4\xc0\x49\x0e" +
    b"\xbc\xc9\x11\x00\x03\x51\xee\x02\x00\x69\x06\x09\x00\x28\xd2\x06" +
    b"\xfb\x1f\x10\xf9\x5f\xd5\x11\x02\x24\xc0\x0a\x58\x00\x10\x00\xd0" +
    b"\x00\xf2\xc7\x26\x27\xa5\xd4\x2e\xe1\x18\x71\xb7\x57\x10\x2a\xd2" +
    b"\xa0\x2c\x6e\x06\x70\x92\x03\x27\x39\xf0\x26\x47\x00\x0c\x44\xb9" +
    b"\x0b\x00\xa4\x19\x24\x00\xa0\x48\x1b\xec\x7f\x40\xe4\x7f\x55\x47" +
    b"\x08\x90\x00\x2b\x00"
  let f = decode_vardct(code[:], (None : FixedArray[UInt16]?))
  assert_true((f.planes[1][21] - 0.00000012450982F).abs() < 0.00000000001F)
}

///|
// libjxl encoder, RGB(31,71,127), 23x11, red spot with opacity 0.2.
// The 6x3 spot grid is sampled at 1/4 the colour resolution. Compare
// the edge and interior to the reference linear red before sRGB.
test "restore a subsampled spot before mixing" {
  let code = b"\xff\x0a\x50\x00\x2c\x80\x11\x00\x00\x3c\x00\x00\x00\x00\x66\x32" +
    b"\x13\x00\x4e\x80\x28\x00\xdc\x00\xb5\x9f\xe0\x25\x8c\xcd\xf6\x5c" +
    b"\x28\x18\x24\x24\x1c\xc1\xa6\xe3\x85\xbe\x35\x6b\x14\xd7\x56\x17" +
    b"\x17\x06\x02\x91\x40\x20\xa0\xb5\xd6\x5a\x37\x1f\xd4\x30\xb0\x8b" +
    b"\x24\x08\x0f\x73\x00\x64\x40\x5c\x04\x68\xab\x2d\x95\x24\x00"
  let f = decode_vardct(code[:], (None : FixedArray[UInt16]?))
  assert_eq(f.transfer, 13)
  for
    pair in [
      (0, 0.04231705F),
      (60, 0.10757802F),
      (190, 0.0740869F),
      (252, 0.15706912F),
    ] {
    let (i, expected) = pair
    assert_true((f.planes[0][i] - expected).abs() < 0.000001F)
  }
}

///|
test "16-bit output rounds the binary32 product at every half code" {
  for i in 0..<65535 {
    let mid = ((Float::from_int(i) + 0.5F) / 65535.0F).reinterpret_as_int()
    for d in -1..<=1 {
      let v = Float::reinterpret_from_int(mid + d)
      let scaled = v * 65535.0F
      let lower = scaled.to_int()
      let fraction = scaled - Float::from_int(lower)
      let expected = if fraction > 0.5F ||
        (fraction == 0.5F && (lower & 1) != 0) {
        lower + 1
      } else {
        lower
      }
      assert_eq(sample_u16(v), expected)
    }
  }
  for v in [-2.0F, -0.0F, 0.0F] {
    assert_eq(sample_u16(v), 0)
  }
  for v in [1.0F, 1.5F] {
    assert_eq(sample_u16(v), 65535)
  }
  for bits in [0x7f800000U, 0xff800000U, 0x7fc12345U, 0xffc12345U] {
    assert_eq(sample_u16(Float::reinterpret_from_uint(bits)), -1)
  }
}

///|
// Y, X and B after filtering pixel (25,129) in the 16-bit linear Rec.2100
// dark ramp from verify_jxl_depth.py. djxl gives (26, 0, 166). Rounding
// the cube before subtracting the bias can send red above 26.5 instead.
test "packed linear RGB16 keeps the same near-black codes as the planes" {
  let enc : Appearance = {
    preview: None,
    kernels: [],
    opsin: None,
    animation: None,
    custom: None,
    extra: [],
    xyb: true,
    channels: 3,
    depth: 16,
    floating: false,
    primaries: 9,
    transfer: 8,
    nits: 255,
    icc: false,
  }
  let p = Planes::new(1, 1)
  p.data[0][0] = 0.003268015803769231F
  p.data[1][0] = 0.00033741144579835236F
  p.data[2][0] = 0.02006513625383377F
  let dest : FixedArray[UInt16] = [0, 0, 0]
  assert_true(p.to_rgb(enc, Some(dest)))
  assert_false(p.to_rgb(enc, (None : FixedArray[UInt16]?)))
  let expected = [26, 0, 166]
  for c in 0..<3 {
    assert_eq(sample_u16(p.data[c][0]), expected[c])
    assert_eq(dest[c].to_int(), expected[c])
  }
}

///|
// The ramp still contains chroma when its header requests linear gray.
// Reference values from djxl 0.13.0 --bits_per_sample=0.
test "linear gray projects non-neutral XYB onto the luminance row" {
  let input = b"\xff\x0a\x88\x00\x24\xe0\x27\x29\x5a\x04" + ramp[9:].to_owned()
  let g = decode_vardct(input[:], (None : FixedArray[UInt16]?))
  assert_eq((g.channels, g.depth, g.transfer), (1, 16, 8))
  for (i, wanted) in [(17, 11045), (189, 24921), (290, 36875), (331, 50350)] {
    assert_true((sample_code(g.planes[0][i], 65535) - wanted).abs() <= 1)
  }
}

///|
// A linear CFA sample just above black. At 1000 nits the reference is
// 514.49996 codes. One extra rounding can turn a signal of 2 into 3.
test "linear gray keeps a near-black CFA sample below the rounding boundary" {
  let enc : Appearance = {
    preview: None,
    kernels: [],
    opsin: None,
    animation: None,
    custom: None,
    extra: [],
    xyb: true,
    channels: 1,
    depth: 16,
    floating: false,
    primaries: 1,
    transfer: 8,
    nits: 1000,
    icc: false,
  }
  let p = Planes::new(1, 1)
  p.data[0][0] = 0.16984007F
  p.data[2][0] = 0.16984746F
  assert_false(p.to_rgb(enc, (None : FixedArray[UInt16]?)))
  assert_eq(sample_code(p.data[0][0], 65535), 514)
}

///|
// Keep the frame of the ramp above and replace only the colour header.
// djxl --bits_per_sample=0, linear RGB16. The first header changes the three biases
// and all four quantization parameters. The second uses P3 primaries
// and an identity inverse matrix.
test "VarDCT custom XYB coefficients on packed and planar output" {
  for
    (header, mid, last) in [
      (
        b"\xff\x0a\x88\x00\x24\xe0\x27\xa1\x68\x01\x61\xd2\x3b\x72\x51\xac\xa0\xf0\x1a\x51\x51\x6c\xd4\x70\x5b\x50\xf2\x4f\x06\x66\x89\x66\x06\xe7\xcc\x4d\x33\x8e\x66\x0e\x52\x0d\x00",
        [0, 18260, 13512],
        [14642, 65535, 62471],
      ),
      (
        b"\xff\x0a\x88\x00\x24\xe0\x27\x21\x93\x16\x00\xf0\x00\x00\x00\x00\x00\x00\x00\xf0\x00\x00\x00\x00\x00\x00\x00\xf0\x14\x6f\x16\x6f\x16\x6f\xc6\xed\x40\xee\x68\xee\x90\xc2\x00",
        [12869, 13348, 10304],
        [60161, 60671, 53525],
      ),
    ] {
    let block = header + ramp[9:].to_owned()
    let out = FixedArray::make(19 * 18 * 3, (0 : UInt16))
    let packed = decode_vardct(block[:], Some(out))
    assert_true(packed.packed)
    let planar = decode_vardct(block[:], (None : FixedArray[UInt16]?))
    for i in 0..<342 {
      for c in 0..<3 {
        let value = out[3 * i + c].to_int()
        assert_eq(value, sample_u16(planar.planes[c][i]))
        if i == 178 || i == 341 {
          let wanted = if i == 178 { mid[c] } else { last[c] }
          assert_true((value - wanted).abs() <= 1)
        }
      }
    }
    let truncated = try {
      ignore(decode_vardct(block[:40], (None : FixedArray[UInt16]?)))
      false
    } catch {
      Truncated(_) => true
      _ => false
    }
    assert_true(truncated)
  }
}

///|
// Keep the same ramp. With the first absorbance bias set to -0.03
// the three offsets differ, even with gray output. In the sRGB case
// the quantization numerator is 0.5 instead of the default 0.145.
test "custom XYB gray weights and near-black sRGB" {
  let gray = b"\xff\x0a\x88\x00\x24\xe0\x27\x29\x5a\x40\x98\xf4\x8e\x5c\x14\x2b\x28\xbc\x46\x54\x14\x1b\x35\xdc\x16\x94\xfc\xe3\x7a\x5a\xbc\x59\xbc\x19\xb7\x03\xb9\xa3\xb9\x43\x0a\x03" +
    ramp[9:].to_owned()
  let g = decode_vardct(gray[:], (None : FixedArray[UInt16]?))
  assert_eq(g.channels, 1)
  for (i, wanted) in [(0, 19), (178, 10690), (287, 30772), (341, 53071)] {
    assert_true((sample_code(g.planes[0][i], 65535) - wanted).abs() <= 1)
  }
  let rgb = b"\xff\x0a\x88\x00\x24\xe0\x27\xa1\xb8\x01\x61\xd2\x3b\x72\x51\xac\xa0\xf0\x1a\x51\x51\x6c\xd4\x70\x5b\x50\xf2\x4f\xf1\x66\xf1\x66\xf1\x66\xdc\x0e\xe4\x8e\xe6\x0e\x00\x0e\x00" +
    ramp[9:].to_owned()
  let s = decode_vardct(rgb[:], (None : FixedArray[UInt16]?))
  assert_eq(s.transfer, 13)
  let red = srgb_encode(s.planes[0][15 * 19 + 2])
  assert_true((sample_code(red, 65535) - 211).abs() <= 1)
}

///|
test "all sixteen custom XYB fields must be finite" {
  for i in 0..<16 {
    let fields = Array::make(32, b'\x00')
    fields[2 * i + 1] = b'\x7c'
    let r = Reader::new(Bytes::from_array(fields))
    assert_true(
      (Ok(r.opsin()) catch { e => Err(e) }) is Err(Invalid("non-finite weight")),
    )
  }
}
