// SPDX-License-Identifier: Apache-2.0

///|
/// Each value names its own position, so a wrong pixel is visible.
fn numbered(width : Int32, height : Int32) -> FixedArray[Float] {
  FixedArray::makei(width * height * 3, i => Float::from_int(i))
}

///|
test "an unedited full-size view returns the scene exactly" {
  let data = numbered(7, 5)
  let scene = Scene::new(7, 5, data)
  let view = scene.view(Geometry::whole().mapping(7, 5), 7, 5)
  assert_eq(view.data, data)
  // A detail raster placed inside the photograph lands on the same pixels.
  let part = FixedArray::makei(3 * 2 * 3, i => {
    data[((i / 9 + 2) * 7 + 3) * 3 + i % 9]
  })
  let detail = Scene::new(3, 2, part, x=3.0, y=2.0, pyramid=false)
  let view = detail.view(Geometry::whole().mapping(7, 5), 3, 2, x=3.0, y=2.0)
  assert_eq(view.data, part)
}

///|
test "a view builds only the needed levels and reuses them after zooming" {
  let pixels = numbered(67, 49)
  let scene = Scene::new(67, 49, pixels)
  let m = Geometry::whole().mapping(67, 49)
  ignore(scene.view(m, 34, 25, scale=0.5))
  assert_eq(scene.levels.length(), 1)
  let small = scene.view(m, 11, 8, scale=0.16)
  assert_eq(scene.levels.length(), 3)
  let reduced = scene.levels[2]
  assert_eq(reduced.data, scene.levels[0].halve().halve().data)
  ignore(scene.view(m, 67, 49))
  assert_eq(scene.view(m, 11, 8, scale=0.16).data, small.data)
  assert_true(physical_equal(reduced.data, scene.levels[2].data))
  let detail = Scene::new(67, 49, pixels, pyramid=false)
  ignore(detail.view(m, 11, 8, scale=0.16))
  assert_eq(detail.levels.length(), 1)
}

///|
test "quarter turns and the mirror move whole pixels" {
  let scene = Scene::new(3, 2, numbered(3, 2))
  fn pixels(turns : Int32, mirror : Bool) -> Array[Int32] {
    let g = { ..Geometry::whole(), quarter_turns: turns, mirror, }
    let (w, h) = g.output_size(3, 2)
    let view = scene.view(g.mapping(3, 2), w, h)
    Array::makei(w * h, i => (view.data[i * 3] / 3.0F).to_int())
  }

  //  0 1 2
  //  3 4 5
  assert_eq(pixels(0, false), [0, 1, 2, 3, 4, 5])
  assert_eq(pixels(1, false), [3, 0, 4, 1, 5, 2])
  assert_eq(pixels(2, false), [5, 4, 3, 2, 1, 0])
  assert_eq(pixels(3, false), [2, 5, 1, 4, 0, 3])
  assert_eq(pixels(0, true), [2, 1, 0, 5, 4, 3])
  assert_eq(pixels(1, true), [5, 2, 4, 1, 3, 0])
}

///|
test "a crop keeps pixel edges and straightening keeps a flat field flat" {
  let scene = Scene::new(8, 8, numbered(8, 8))
  let g = {
    ..Geometry::whole(),
    center_x: 0.5,
    center_y: 0.25,
    width: 0.5,
    height: 0.25,
  }
  assert_eq(g.output_size(8, 8), (4, 2))
  let view = scene.view(g.mapping(8, 8), 4, 2)
  assert_eq(Array::makei(8, i => (view.data[i * 3] / 3.0F).to_int()), [
    10, 11, 12, 13, 18, 19, 20, 21,
  ])
  let flat = Scene::new(40, 30, FixedArray::make(3600, 0.25F))
  let g = { ..g, angle: 7.5, width: 0.6, height: 0.6, center_y: 0.5, }
  let (w, h) = g.output_size(40, 30)
  for scale in [1.0, 0.5, 0.2] {
    let view = flat.view(
      g.mapping(40, 30),
      (w.to_double() * scale).to_int(),
      (h.to_double() * scale).to_int(),
      scale~,
    )
    for v in view.data {
      assert_true((v - 0.25F).abs() < 1.0e-6F)
    }
  }
}

///|
test "axis-aligned reduction matches four direct reads including the borders" {
  let pixels = FixedArray::makei(17 * 13 * 3, i => {
    Float::from_int(i * 131 % 251) / 251.0F
  })
  let scene = Scene::new(17, 13, pixels)
  for mirror in [false, true] {
    for turns in [0, 2] {
      let g = { ..Geometry::whole(), quarter_turns: turns, mirror, }
      let m = g.mapping(17, 13)
      let scale = 0.61
      let v = scene.view(m, 13, 10, x=-1.2, y=-0.7, scale~)
      let expected = FixedArray::make(v.data.length(), 0.0F)
      for row in 0..<10 {
        let y = m.d * -0.7 + m.ty + m.d / scale * (row.to_double() + 0.5)
        for col in 0..<13 {
          for q in [-0.25, 0.25] {
            for p in [0.25, 0.75] {
              let x = m.a * -1.2 + m.tx + m.a / scale * (col.to_double() + p)
              scene.levels[0].bilinear(
                x,
                y + m.d / scale * q,
                0.25F,
                expected,
                (row * 13 + col) * 3,
              )
            }
          }
        }
      }
      assert_eq(v.data, expected)
    }
  }
}

///|
test "reduced views preserve the average brightness" {
  let data = FixedArray::makei(64 * 48 * 3, i => {
    let p = i / 3
    if (p % 64 / 4 + p / 64 / 4) % 2 == 0 {
      1.0F
    } else {
      0.0F
    }
  })
  let scene = Scene::new(64, 48, data)
  for scale in [0.5, 0.37, 0.125] {
    let w = (64.0 * scale).round().to_int()
    let h = (48.0 * scale).round().to_int()
    let view = scene.view(Geometry::whole().mapping(64, 48), w, h, scale~)
    let mean = view.data.fold(init=0.0, (s, v) => s + v.to_double()) /
      view.data.length().to_double()
    assert_true((mean - 0.5).abs() < 0.03)
  }
}

///|
test "pyramid reduction averages all four pixels and repeats the last column" {
  let level = Level::{
    width: 3,
    height: 2,
    data: [0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 1],
  }.halve()
  assert_eq((level.width, level.height), (2, 1))
  assert_eq(level.data, [0, 0.25, 0, 0.5, 0, 0.5])
}

///|
test "probe coordinates include the tile origin and the sampling step" {
  let scene = Scene::new(3, 1, [1, 0, 0, 0, 1, 0, 0, 0, 1], x=10, y=4, step=2)
  assert_eq(scene.average(13, 5, 0), [0, 1, 0])
}
