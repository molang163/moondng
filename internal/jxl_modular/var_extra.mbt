// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// G.1 and H.2. A VarDCT frame carries its extra samples as Modular data.
// Only spot plates survive until colour conversion. Other planes still
// participate in entropy decoding, palette expansion and end checks.
priv struct Extras {
  main : Group
  spots : FixedArray[FixedArray[Int32]]
}

///|
fn Group::extra_tile(
  self : Group,
  r : Reader,
  stream : Int32,
  w : Int32,
  h : Int32,
  channels : Int32,
) -> FixedArray[Int32] raise DecodeError {
  let area = w * h
  let mut size = self.planes * area
  let mut stride = w
  for p in self.palettes {
    size += p.entries.length()
    stride = stride.max(p.colors)
  }
  let codes = self.model.code.start(r, size~, stride~)
  let count = self.palettes.length()
  for i in 0..<count {
    let p = self.palettes[count - 1 - i]
    self.model
    .aux_plane(codes, p.colors, p.count, i, stream)
    .blit_to(p.entries, len=p.entries.length())
  }
  let data = FixedArray::make(channels * area, 0)
  if area > 0 {
    for c in 0..<self.planes {
      self.model
      .aux_plane(codes, w, h, count + c, stream)
      .blit_to(data, dst_offset=c * area, len=area)
    }
  }
  codes.finish()
  if area > 0 {
    self.expand(data, area)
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
  guard self.last &&
    self.source < 0 &&
    (self.groups == 1 || self.shifts.length() == 1) else {
    raise Unsupported("multi-pass extra channels")
  }
  let mut planes = 3
  for channel in channels {
    if !channel.rgb.is_empty() {
      planes += 1
    }
  }
  let w = self.width
  let h = self.height
  guard w <= MAX_SAMPLES / planes / h else {
    raise Unsupported("spot colour storage")
  }
  let n = channels.length()
  let main = r.group(tree, n, general=true)
  let spots : FixedArray[FixedArray[Int32]] = FixedArray::makei(n, i => {
    if channels[i].rgb.is_empty() {
      []
    } else {
      FixedArray::make(w * h, 0)
    }
  })
  let result : Extras = { main, spots, }
  if self.groups == 1 {
    result.store(main.extra_tile(r, 0, w, h, n), w, 0, 0, w, h)
  } else {
    ignore(main.extra_tile(r, 0, 0, 0, n))
  }
  Some(result)
}

///|
fn Extras::read_group(
  self : Extras,
  r : Reader,
  f : VFrame,
  tree : Model?,
  group : Int32,
  gx : Int32,
  gy : Int32,
) -> Unit raise DecodeError {
  let x = gx * 256
  let y = gy * 256
  let w = (f.width - x).min(256)
  let h = (f.height - y).min(256)
  let stream = 1 + 4 * f.low_groups + 17 + f.groups + group
  let g = r.group(tree, self.main.planes, general=true)
  let data = g.extra_tile(r, stream, w, h, self.spots.length())
  self.main.expand(data, w * h)
  self.store(data, f.width, x, y, w, h)
}
