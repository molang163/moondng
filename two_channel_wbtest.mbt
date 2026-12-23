// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
test "two planes survive scaling, streaming and buffered warps, hue maps and preview edits" {
  for tangential in [0.0, 0.01] {
    let warp = one_opcode(1, warp_payload([1.0, 0.75], tangential~))
    let raw = decode(
      container_fixture(
        omit=[33421, 33422, 50713, 50714, 50829],
        root_extra={
          274: (3, [1]),
          50721: (10, [3, 6, 2, 6, 1, 6, 1, 6, 2, 6, 3, 6]),
          50723: (10, [1, 1, 0, 1, 0, 1, 1, 1]),
          50728: (3, [1, 1]),
          50730: (10, [0, 1]),
          50964: (10, [7, 10, 2642, 10000, 1, 2, 1, 2, 15, 100, 6749, 10000]),
          50937: (4, [1, 2, 1]),
          50938: (11, [0, 0x3f800000, 0x3f800000, 0, 0x3f800000, 0x3f800000]),
        },
        extra={
          256: (4, [3]),
          257: (4, [2]),
          258: (3, [8, 8]),
          262: (3, [34892]),
          273: (4, [664]),
          277: (3, [2]),
          278: (4, [2]),
          279: (4, [12]),
          50718: (5, [2, 1, 2, 1]),
          50719: (3, [0, 0]),
          50720: (3, [3, 2]),
          51022: (7, warp),
        },
      ),
    )
    raw.samples.fill(64)
    let image = raw.develop(tone=Linear, preview_edge=6)
    assert_eq((image.width, image.height), (6, 4))
    assert_eq(image.pixels, Bytes::make(6 * 4 * 3, 64))
    guard image.preview is Some(p) else { fail("missing preview") }
    assert_eq(p.sample_white(2, 1).gains, [1.0, 1.0])
    let adjusted = p.adjust(temperature=4200.0, tint=12.0)
    assert_eq(adjusted, raw.develop(temperature=4200.0, tint=12.0).pixels)
    assert_true(adjusted != p.adjust())
    let diagnostic = raw.develop(stage=Demosaic, tone=Linear)
    assert_eq(diagnostic.pixels[:3].to_owned(), b"\x40\x40\x00")
  }
}

///|
test "a single ForwardMatrix can balance two channels without an estimated temperature" {
  let camera = {
    ..color_fixture(),
    analog: [1.0, 1.0],
    neutral: [0.75, 1.0],
    profile1: {
      ..color_fixture().profile1,
      color: [1.0, 0.0, 0.0, 0.0, 1.0, 0.0],
      calibration: [1.0, 0.0, 0.0, 1.0],
      forward: [0.7, 0.2642, 0.5, 0.5, 0.15, 0.6749],
    },
  }
  let t = color_transform(camera)
  assert_eq(t.temperature, 0.0)
  assert_eq(t.gains, [4.0 / 3.0, 1.0])
  check_rgb(multiply(t.matrix, [1.0, 1.0], 2), [1.0, 1.0, 1.0])
  assert_true(
    (Ok(color_transform(camera, tint=12.0)) catch { e => Err(e) })
    is Err(Invalid(_)),
  )
  let no_forward = { ..camera, profile1: { ..camera.profile1, forward: [], }, }
  assert_true(
    (Ok(color_transform(no_forward)) catch { e => Err(e) }) is Err(Invalid(_)),
  )
  assert_eq(color_transform(no_forward, temperature=5100.0).temperature, 5100.0)
}
