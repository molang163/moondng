// SPDX-License-Identifier: Apache-2.0

///|
fn sample_edits() -> Edits {
  {
    ..Edits::new(),
    temperature: Some(5600.0),
    tint: -12.0,
    exposure: 1.25,
    brightness: -25.0,
    highlights: -60.0,
    curve: [{ x: 0.0, y: 0.02, }, { x: 0.4, y: 0.5, }, { x: 1.0, y: 1.0, }],
    mixer: Array::makei(8, i => {
      hue: i.to_double(),
      saturation: -5.0,
      luminance: 2.5,
    }),
    monochrome: true,
    shadow_tint: { hue: 210.0, strength: 20.0, luminance: -5.0, },
    geometry: {
      mirror: true,
      quarter_turns: 3,
      angle: -2.5,
      center_x: 0.45,
      center_y: 0.55,
      width: 0.8,
      height: 0.7,
    },
    locals: [
      {
        ..Local::new(Linear({ x: 0.5, y: 0.0, }, { x: 0.5, y: 0.6, })),
        exposure: -1.0,
      },
      {
        ..Local::new(
          Radial({ x: 0.3, y: 0.4, }, 0.2, 0.1, angle=30.0, feather=0.7),
        ),
        invert: true,
        warmth: 25.0,
      },
      {
        ..Local::new(
          Brush([
            {
              points: [{ x: 0.1, y: 0.2, }, { x: 0.3, y: 0.2, }],
              radius: 0.04,
              softness: 0.5,
              erase: false,
            },
          ]),
        ),
        enabled: false,
      },
      Local::new(Stored("sky")),
    ],
  }
}

///|
test "edits survive JSON text" {
  for edits in [Edits::new(), sample_edits()] {
    let text = edits.to_json().stringify()
    assert_eq(Edits::parse(@json.parse(text)), edits)
  }
}

///|
test "a narrow crop keeps its pixel dimensions when reopened" {
  let crop = Geometry::whole().with_frame(
    { x: 0.0, y: 0.0, width: 48.0, height: 4000.0, },
    6016,
    4000,
  )
  for geometry in [crop, crop.rotate(1)] {
    let edits = { ..Edits::new(), geometry, }
    let restored = Edits::parse(@json.parse(edits.to_json().stringify()))
    assert_eq(
      restored.geometry.output_size(6016, 4000),
      geometry.output_size(6016, 4000),
    )
    assert_eq(restored.geometry, geometry)
  }
}

///|
test "damaged or foreign presets fall back to no change" {
  for text in ["null", "[]", "{}", "{\"exposure\": \"a\", \"mixer\": 3}"] {
    assert_eq(Edits::parse(@json.parse(text)), Edits::new())
  }
  let edits = Edits::parse(
    @json.parse(
      (
        #|{"exposure": 99, "contrast": -1e9, "geometry": {"width": -3},
        #| "curve": [[1, 1], [0, 0], [0.001, 0.5], [2, 5], "x"],
        #| "locals": [{"shape": {"kind": "?"}}, 7]}
      ),
    ),
  )
  assert_eq(edits.exposure, 5.0)
  assert_eq(edits.contrast, -100.0)
  assert_eq(edits.geometry.width, 0.01)
  assert_eq(edits.curve, [{ x: 0.0, y: 0.0, }, { x: 1.0, y: 1.0, }])
  assert_eq(edits.locals.length(), 0)
}
