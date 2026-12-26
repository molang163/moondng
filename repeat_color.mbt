// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// An 8-bit LinearRaw image can repeat the same camera triplet many times.
// For a position-independent transform only, render one exact copy and
// refer back to its destination. Keep the index bounded even for noise.
priv struct RepeatedColors {
  samples : Samples
  origin : Int32
  keys : FixedArray[Int32]
  offsets : FixedArray[Int32]
  copies : FixedArray[Int32]
}

///|
fn RenderSource::repeated_colors(
  self : RenderSource,
  out : OutputTransform,
  width : Int32,
) -> RepeatedColors? {
  guard self.warp is None &&
    self.source is FullColor(src) &&
    src.raw.meta.bits == 8 &&
    src.raw.data is U16(samples) &&
    src.planes.is_empty() &&
    src.raw.meta.black_repeat_dim == [1, 1] &&
    src.raw.meta.black_delta_h.is_empty() &&
    src.raw.meta.black_delta_v.is_empty() &&
    out.profile_gain is None &&
    !(out.look is Some({ rgb: Some(_), .. })) else {
    return None
  }
  let area = src.raw.meta.active
  for op in src.ops {
    let a = match op {
      Curve(p) => p.area
      Lookup(a, _) => a
      _ => return None
    }
    if a.top != 0 ||
      a.left != 0 ||
      a.bottom < area.height ||
      a.right < area.width ||
      a.row_pitch != 1 ||
      a.col_pitch != 1 {
      return None
    }
  }
  Some({
    samples,
    origin: area.y * src.raw.meta.width + area.x,
    keys: FixedArray::make(1 << 15, -1),
    offsets: FixedArray::make(1 << 15, 0),
    copies: FixedArray::make(width, -1),
  })
}

///|
// Compact misses into the normal camera row. The full key comparison
// makes collisions harmless. A reference always points to a pixel earlier
// in sensor order, even when orientation reverses the output stride.
fn RepeatedColors::gather(
  self : RepeatedColors,
  frame : RenderSource,
  out : OutputTransform,
  left : Int32,
  top : Int32,
  row : Int32,
  step : Int32,
  colors : FixedArray[Double],
) -> Int32 {
  let x = left - frame.origin_x
  let y = top - frame.origin_y
  let base = (self.origin + y * frame.meta.width + x) * 3
  let p = self.samples
  let mut count = 0
  for i in 0..<self.copies.length() {
    let j = base + 3 * i
    let r = p[j].to_int()
    let g = p[j + 1].to_int()
    let b = p[j + 2].to_int()
    if (r | g | b) <= 255 {
      let key = (r << 16) | (g << 8) | b
      let slot = ((key.reinterpret_as_uint() * 0x9e3779b9U) >> 17).reinterpret_as_int()
      if self.keys[slot] == key {
        self.copies[i] = self.offsets[slot]
        continue
      }
      self.keys[slot] = key
      self.offsets[slot] = (row + i * step) * 3
    }
    self.copies[i] = -1
    let RGB(r, g, b) = frame.camera_pixel(x + i, y, out)
    colors[count * 3] = r
    colors[count * 3 + 1] = g
    colors[count * 3 + 2] = b
    count += 1
  }
  count
}

///|
fn RepeatedColors::scatter(
  self : RepeatedColors,
  colors : FixedArray[Double],
  pixels : FixedArray[Byte],
  row : Int32,
  step : Int32,
  linear : Bool,
) -> Unit {
  let mut j = 0
  for i in 0..<self.copies.length() {
    let src = self.copies[i]
    let dst = (row + i * step) * 3
    if src >= 0 {
      pixels[dst] = pixels[src]
      pixels[dst + 1] = pixels[src + 1]
      pixels[dst + 2] = pixels[src + 2]
    } else {
      store_rgb(
        pixels,
        dst,
        8,
        linear,
        255,
        colors[j],
        colors[j + 1],
        colors[j + 2],
      )
      j += 3
    }
  }
}
