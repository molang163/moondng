// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// G.1 and H.2. A VarDCT frame carries its extra samples as Modular data.
// Spot plates and blending alpha survive until conversion. Other planes
// participate in entropy decoding, palette expansion and end checks.
priv struct Extras {
  main : ModularGroup
  grid : BandGrid?
  spots : FixedArray[FixedArray[Int32]]
}

///|
fn ModularGroup::extra_tile(
  self : ModularGroup,
  r : Reader,
  stream : Int32,
  w : Int32,
  h : Int32,
  channels : Int32,
) -> FixedArray[Int32] raise DecodeError {
  let area = w * h
  let data = FixedArray::make(channels * area, 0)
  self.reconstruct(
    r,
    stream,
    w,
    h,
    if area == 0 {
      0
    } else {
      self.planes
    },
    data,
    end=false,
  )
  if area > 0 {
    self.expand(data, w, h)
  }
  data
}

///|
fn Extras::store(
  self : Extras,
  data : FixedArray[Int32],
  width : Int32,
  x : Int32,
  y : Int32,
  w : Int32,
  h : Int32,
) -> Unit {
  for c, plate in self.spots {
    if !plate.is_empty() {
      for j in 0..<h {
        data.blit_to(
          plate,
          src_offset=(c * h + j) * w,
          dst_offset=(y + j) * width + x,
          len=w,
        )
      }
    }
  }
}

///|
fn VFrame::read_extras(
  self : VFrame,
  r : Reader,
  tree : Model?,
) -> Extras? raise DecodeError {
  let channels = self.profile.extra
  if channels.is_empty() {
    return None
  }
  let mut planes = 3
  for channel in channels {
    if !channel.rgb.is_empty() || self.keep_alpha() {
      planes += 1
    }
  }
  let (w, h) = self.extra_size()
  guard self.region.w <= MAX_SAMPLES / planes / self.region.h else {
    raise Unsupported("spot colour storage")
  }
  let n = channels.length()
  let main = r.group(tree, n)
  let spots : FixedArray[FixedArray[Int32]] = FixedArray::makei(n, i => {
    if channels[i].rgb.is_empty() && !self.keep_alpha() {
      []
    } else {
      FixedArray::make(w * h, 0)
    }
  })
  if (w > 256 || h > 256) && main.transforms.last() is Some(Squeeze(steps)) {
    let shift = (self.extra_scale / self.scale).ctz()
    let grid = main.open_bands(
      steps,
      r,
      w,
      h,
      n,
      256,
      self.shifts.length(),
      self.extra_passes,
      shift,
    )
    return Some({ main, spots, grid: Some(grid), })
  }
  let result : Extras = { main, spots, grid: None, }
  if w <= 256 && h <= 256 {
    result.store(main.extra_tile(r, 0, w, h, n), w, 0, 0, w, h)
  } else {
    ignore(main.extra_tile(r, 0, 0, 0, n))
  }
  Some(result)
}

///|
fn VFrame::extra_size(f : VFrame) -> (Int32, Int32) {
  let k = f.extra_scale
  ((f.region.w + k - 1) / k, (f.region.h + k - 1) / k)
}

///|
// Groups cover the same rectangle in the output even when fewer
// samples are stored. At one eighth, use the LF group partition.
fn Extras::read_group(
  self : Extras,
  r : Reader,
  f : VFrame,
  tree : Model?,
  group : Int32,
  pass : Int32,
) -> Unit raise DecodeError {
  let step = f.extra_scale / f.scale
  let (width, height) = f.extra_size()
  if width <= 256 && height <= 256 {
    return
  }
  let lf = pass < 0
  let side = if lf { 2048 / step } else { 256 / step }
  let stream = if lf {
    1 + f.low_groups + group
  } else {
    modular_stream(f.low_groups, f.groups * pass + group)
  }
  if self.grid is Some(grid) {
    grid.read(r, tree, self.main.depth, pass + 1, stream, width, side, group)
    return
  }
  if pass != (if step == 8 { -1 } else { f.extra_passes[step.ctz()] }) {
    return
  }
  let cols = (width + side - 1) / side
  let x = group % cols * side
  let y = group / cols * side
  let w = (width - x).min(side)
  let h = (height - y).min(side)
  guard w > 0 && h > 0 else { raise Unsupported("extra group dimensions") }
  let g = r.group(tree, self.main.planes)
  let data = g.extra_tile(r, stream, w, h, self.spots.length())
  self.main.expand(data, w, h)
  self.store(data, width, x, y, w, h)
}

///|
fn VFrame::restore_extra(
  self : VFrame,
  raw : FixedArray[Int32],
  ink : Ink,
) -> FixedArray[Float] raise DecodeError {
  let (w, h) = self.extra_size()
  let inv = 1.0F / Float::from_int((1 << ink.depth) - 1)
  let plane = FixedArray::makei(w * h, i => {
    modular_value(raw[i], ink.floating, inv)
  })
  if self.extra_scale == 1 {
    return plane
  }
  let src : Planes = { w, h, data: [plane, [], []], }
  src.enlarge(
    self.region.w,
    self.region.h,
    self.extra_scale,
    custom=self.profile.kernels,
  ).data[0]
}

///|
// The caller does not return alpha. Only keep it for compositing.
fn VFrame::keep_alpha(self : VFrame) -> Bool {
  self.profile.extra.length() == 1 &&
  self.profile.extra[0].alpha &&
  (self.save >= 0 || self.region.colour.mode is (2 | 3))
}
