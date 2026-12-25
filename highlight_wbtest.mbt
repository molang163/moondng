// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
test "only clean, coherent neighbors can estimate a truly clipped green" {
  let raw = decode(
    container_fixture(extra={ 50714: (3, [0, 0]), 50717: (3, [100]) }),
  )
  let gains : Array[Double] = [2.0, 1.0, 2.0]
  // One clipped G at active (1,1) in GBRG. Four independent adjacent
  // red or blue readings of 60% map to green 1.2 under these shot gains.
  raw.samples.fill(60)
  raw.samples[14] = 100
  let plane = raw.linearize(gains~)
  assert_true(raw.recover_green(plane, gains, gains))
  assert_true((plane.values[6] - 1.2).abs() < 1.0e-9)
  assert_eq(raw.samples[14], 100)
  for neighbor in [10, 100] {
    raw.samples[13] = neighbor.to_uint16()
    let plane = raw.linearize(gains~)
    assert_false(raw.recover_green(plane, gains, gains))
    assert_eq(plane.values[6], 1.0)
  }
  // A gain map can clip an otherwise usable green. Check actual raw codes.
  raw.samples.fill(60)
  let lit = raw.linearize(gains~)
  lit.values[6] = 1.0
  assert_false(raw.recover_green(lit, gains, gains))
  assert_eq(lit.values[6], 1.0)
  // A compensated but originally clipped neighbor is still unusable.
  raw.samples[14] = 100
  raw.samples[13] = 100
  assert_false(raw.recover_green(lit, gains, gains))
  assert_eq(lit.values[6], 1.0)
}

///|
test "enabling recovery only opens SDR headroom for estimated green" {
  let raw = decode(
    container_fixture(extra={ 50714: (3, [0, 0]), 50717: (3, [100]) }),
  )
  let camera = { ..color_fixture(), neutral: [0.5, 1.0, 0.5], }
  let image = { ..raw, meta: { ..raw.meta, camera, }, }
  for code in [80, 100] {
    image.samples.fill(code.to_uint16())
    for tone in [Clip, Natural] {
      let original = image.develop(tone~, exposure=-1.0)
      let restored = image.develop(
        tone~,
        highlights=true,
        preview_edge=8,
        exposure=-1.0,
      )
      assert_eq(restored.pixels, original.pixels)
      assert_eq(
        restored.preview.unwrap().adjust(tone~, exposure=-1.0),
        original.pixels,
      )
    }
  }
  // At the first output pixel R and B both support G=1.2. The user
  // can pull this estimate back below white by reducing exposure.
  image.samples.fill(60)
  image.samples[14] = 100
  let restored = image.develop(
    orientation=1,
    exposure=-1.0,
    tone=Clip,
    highlights=true,
    preview_edge=8,
  )
  assert_eq(restored.pixels[:3].to_owned(), b"\xcb\xcb\xcb")
  assert_eq(
    restored.preview.unwrap().adjust(exposure=-1.0, tone=Clip),
    restored.pixels,
  )
  let original = image.develop(orientation=1, exposure=-1.0, tone=Clip)
  assert_eq(original.pixels[:3].to_owned(), b"\xbc\xbc\xbc")
}

///|
test "a distant recovered patch cannot turn interpolation overshoot into a highlight" {
  let w = 64
  let h = 32
  for scale in [1, 2] {
    let raw = decode(
      numeric_fixture(16, 1, b"\x00".repeat(w * h * 2), extra={
        256: (4, [w]),
        257: (4, [h]),
        278: (4, [h]),
        33422: (1, [2, 1, 1, 0]),
        50717: (3, [100]),
        50718: (5, [scale, 1, scale, 1]),
        50719: (3, [0, 0]),
        50720: (3, [w, h]),
        50829: (3, [0, 0, h, w]),
      }),
    )
    let camera = { ..color_fixture(), neutral: [0.5, 1.0, 0.5], }
    let image = { ..raw, meta: { ..raw.meta, camera, }, }
    for y in 0..<h {
      for x in 0..<w {
        let green = (x + y) % 2 == 1
        image.samples[y * w + x] = if x < 16 {
          if green {
            100
          } else {
            60
          }
        } else if green {
          90
        } else {
          45
        }
      }
    }
    // The isolated red dot produces G > 1 by ringing. All nearby raw
    // codes are below white. Only the left quarter can be recovered.
    image.samples[15 * w + 47] = 75
    for algorithm in [Malvar, AHD] {
      fn render(highlights : Bool) -> Image raise DngError {
        image.develop(
          algorithm~,
          orientation=1,
          exposure=-1.0,
          tone=Clip,
          highlights~,
          preview_edge=128,
        )
      }
      let plain = render(false)
      let restored = render(true)
      assert_true(plain.pixels != restored.pixels)
      for y in 0..<restored.height {
        let start = (y * restored.width + restored.width / 2) * 3
        let end = (y + 1) * restored.width * 3
        assert_eq(plain.pixels[start:end], restored.pixels[start:end])
      }
      assert_eq(
        restored.preview.unwrap().adjust(tone=Clip, exposure=-1.0),
        restored.pixels,
      )
    }
  }
}

///|
test "highlight estimation checks linearized codes and leaves diagnostics unchanged" {
  let gains : Array[Double] = [2.0, 1.0, 2.0]
  let raw = decode(
    container_fixture(extra={
      50712: (3, [0, 60, 100]),
      50714: (3, [0, 0]),
      50717: (3, [100]),
    }),
  )
  raw.samples.fill(1)
  raw.samples[14] = 2
  let plane = raw.linearize(gains~)
  assert_true(raw.recover_green(plane, gains, gains))
  assert_true((plane.values[6] - 1.2).abs() < 1.0e-9)
  for stage in [Sensor, Demosaic] {
    assert_eq(
      raw.develop(stage~, highlights=true).pixels,
      raw.develop(stage~).pixels,
    )
  }
}

///|
test "a required RGB opcode clips its own output but cannot erase a separately estimated highlight" {
  // Identity vignette, geometry and RGB gain still clamp to [0,1].
  let grid = @buffer.Buffer()
  for n in [0, 0, 4, 5, 0, 3, 1, 1, 1, 1] {
    grid.write_int_be(n)
  }
  for v in [1.0, 1.0, 0.0, 0.0] {
    grid.write_double_be(v)
  }
  grid.write_int_be(1)
  grid.write_float_be(1.0F)
  for
    code in [
      one_opcode(3, Bytes::make(56, 0)),
      one_opcode(1, warp_payload([1.0])),
      one_opcode(9, grid.to_bytes()),
    ] {
    let raw = decode(
      container_fixture(extra={
        50714: (3, [0, 0]),
        50717: (3, [100]),
        51022: (7, code),
      }),
    )
    let camera = { ..color_fixture(), neutral: [0.5, 1.0, 0.5], }
    let image = { ..raw, meta: { ..raw.meta, camera, }, }
    image.samples.fill(60)
    image.samples[14] = 100
    // At crop (0,0), R and B indicate 1.2. With -1 EV, linear neutral
    // RGB should be 0.6 in every channel. The unedited green stays clipped.
    let restored = image.develop(
      orientation=1,
      exposure=-1.0,
      tone=Linear,
      highlights=true,
    )
    let original = image.develop(orientation=1, exposure=-1.0, tone=Linear)
    assert_eq(restored.pixels[:3].to_owned(), b"\x99\x99\x99")
    assert_true(original.pixels[:3] != restored.pixels[:3])
    assert_eq(original.pixels[18:], restored.pixels[18:])
  }
}

///|
test "green recovery scales the shot ratios and clipping threshold with edited white balance" {
  let raw = decode(
    container_fixture(extra={ 50714: (3, [0, 0]), 50717: (3, [100]) }),
  )
  raw.samples.fill(60)
  raw.samples[14] = 100
  // Under the shot light the neighbors imply green at 120% of saturation.
  // A cooler edit can put the green clipping point above display white.
  let shot = [2.0, 1.0, 2.0]
  let edited = [1.0, 1.5, 3.0]
  let plane = raw.linearize(gains=edited)
  assert_true(raw.recover_green(plane, edited, shot))
  assert_true((plane.values[6] - 1.8).abs() < 1.0e-9)
  // When blue itself saturates first these neighbors cannot restore green.
  let dim = raw.linearize(gains=edited)
  assert_false(raw.recover_green(dim, edited, edited))
  assert_eq(dim.values[6], 1.5)
}
