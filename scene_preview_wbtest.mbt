// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
fn preview_fixture() -> RawImage raise {
  let src = decode(
    container_fixture(extra={
      50714: (3, [0, 0]),
      50717: (3, [16383]),
      51009: (7, one_opcode(9, gain_grid())),
    }),
  )
  let active : Rect = { x: 0, y: 0, width: 137, height: 131, }
  let meta = {
    ..src.meta,
    width: active.width,
    height: active.height,
    active,
    camera: color_fixture(),
    default_crop_origin: [1.0, 2.0],
    default_crop_size: [134.0, 128.0],
  }
  let samples = make_samples(meta.width * meta.height)
  for i in 0..<samples.length() {
    samples[i] = (i * 37 % 6001).to_uint16()
  }
  guard src.lens.full.linear is [Multiply(map)] else {
    fail("missing test gain map")
  }
  let map = { ..map, area: { ..map.area, right: 135, bottom: 129, }, }
  let plan = { ..OpcodePlan::new(active), linear: [Multiply(map)], }
  let lens = { ..src.lens, full: plan, required: plan, }
  { ..src, meta, samples, data: U16(samples), lens, }
}

///|
test "preview bands preserve the gain grid across reversed rows and partial blocks" {
  let src = preview_fixture()
  let input = LinearSource::new(src, unity_rgb, true)
  let out = src.scene_color().out
  for orientation in 1..<=8 {
    let raw = { ..src, meta: { ..src.meta, orientation, }, }
    let bounds = raw.meta.render_geometry(false).unwrap().bounds
    let (w, h) = raw.scene_size()
    for step in [2, 3, 7, 65] {
      let tile = raw.scene(x=1, y=1, step~)
      for j in 0..<tile.height {
        for i in 0..<tile.width {
          let sum = FixedArray::make(3, 0.0)
          let n = FixedArray::make(3, 0)
          let x0 = 1 + i * step
          let y0 = 1 + j * step
          for y in y0..<(y0 + step).min(h) {
            for x in x0..<(x0 + step).min(w) {
              let (a, b) = bounds.sensor_position(x, y, orientation).unwrap()
              let c = src.meta.bayer.channel(a + 1, b + 2)
              sum[c] += input.channel(a + 1, b + 2, 0)
              n[c] += 1
            }
          }
          for c in 0..<3 {
            if n[c] > 0 {
              let expected = (sum[c] / n[c].to_double() * out.gains[c]).min(1.0)
              let got = tile.data[(j * tile.width + i) * 3 + c].to_double()
              assert_true((got - expected).abs() < 0.000001)
            }
          }
        }
      }
    }
  }
}
