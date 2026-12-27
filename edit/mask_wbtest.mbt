// SPDX-License-Identifier: Apache-2.0

///|
test "a minimum brush dab between four mask samples affects the image" {
  let scene = Scene::new(64, 64, FixedArray::make(64 * 64 * 3, 0.1F), step=64.0)
  let photo = Photo::new(4096, 4096)
  let renderer = Renderer::new(
    photo,
    Analysis::new(scene, photo),
    scene,
    8,
    8,
    x=2044.0,
    y=2044.0,
  )
  let plain = renderer.render(Edits::new()).bytes()
  for softness in [0.0, 1.0] {
    let stroke : Stroke = {
      points: [{ x: 0.5, y: 0.5, }],
      radius: 0.0005,
      softness,
      erase: false,
    }
    let adjustment = { ..Local::new(Brush([stroke])), exposure: 2.0, }
    let edits = { ..Edits::new(), locals: [adjustment], }
    assert_not_eq(renderer.render(Edits::parse(edits.to_json())).bytes(), plain)
  }
}

///|
test "thin strokes cover both sides of a grid line and can be erased" {
  let line : Stroke = {
    points: [{ x: 0.25, y: 0.5, }, { x: 0.75, y: 0.5, }],
    radius: 0.0005,
    softness: 1.0,
    erase: false,
  }
  let soft = Bitmap::paint([line], 32, 16)
  let hard = Bitmap::paint([{ ..line, softness: 0.0, }], 32, 16)
  let erased = Bitmap::paint([line, { ..line, erase: true, }], 32, 16)
  for x in 8..<24 {
    let i = 7 * 32 + x
    assert_true(soft.data[i] > 0.0F && soft.data[i] < hard.data[i])
    assert_eq(soft.data[i], soft.data[i + 32])
    assert_true(erased.data[i] < soft.data[i])
    assert_eq(soft.data[i - 32], 0.0F)
  }
  // A three-pixel radius still puts the midpoint 1.5 pixels from the line.
  let wide = Bitmap::paint([{ ..line, radius: 3.0 / 32.0, }], 32, 16)
  assert_eq(wide.data[6 * 32 + 16], 0.5F)
}
