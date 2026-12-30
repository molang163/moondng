// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// G.1.3. The direct path emits stored integer samples. Frames using
// colour conversion, extras or restoration join the renderer here,
// after Modular transforms but before Gabor and upsampling.
fn VFrame::modular_samples(
  f : VFrame,
  reuse : FixedArray[FixedArray[Float]]?,
) -> (Planes, Extras?) raise DecodeError {
  let enc = f.profile
  if f.shifts.length() > 1 {
    guard f.groups == 1 && f.parts[1:].all(r => r.input.is_empty()) else {
      raise Unsupported("Modular passes")
    }
  }
  let w = f.width
  let h = f.height
  let base = if enc.xyb || f.ycbcr { 3 } else { enc.channels }
  let n = base + enc.extra.length()
  guard w * h <= MAX_SAMPLES / n else {
    raise Unsupported("Modular plane count")
  }
  let r = f.parts[0]
  let units : FixedArray[Float] = [1.0F / 32.0F, 0.25F, 0.5F]
  if !r.flag() {
    for c in 0..<3 {
      units[c] = r.half()
    }
  }
  let shared = if r.flag() { Some(r.model()) } else { None }
  let main = r.group(shared, n, depth=enc.depth)
  let spot : FixedArray[FixedArray[Int32]] = FixedArray::makei(n - base, i => {
    if enc.extra[i].rgb.is_empty() && !f.keep_alpha() {
      []
    } else {
      FixedArray::make(w * h, 0)
    }
  })
  let side = f.modular_side
  let start = f.parts.length() - f.groups
  let p = Planes::new(w, h, reuse?)
  let inv = 1.0F / Float::from_int((1 << enc.depth) - 1)
  main.tiles(r, shared, w, h, n, side, f.groups, start, i => f.parts[i], (
    raw,
    x,
    y,
    tw,
    th,
  ) => {
    let size = tw * th
    main.expand(raw, tw, th)
    for row in 0..<th {
      let dest = (y + row) * w + x
      let src = row * tw
      for c, values in spot {
        if !values.is_empty() {
          raw.blit_to(
            values,
            src_offset=(base + c) * size + src,
            dst_offset=dest,
            len=tw,
          )
        }
      }
      for col in 0..<tw {
        let i = src + col
        let j = dest + col
        if enc.xyb {
          p.data[0][j] = Float::from_int(raw[i]) * (units[1] / 128.0F)
          p.data[1][j] = Float::from_int(raw[size + i]) * (units[0] / 128.0F)
          p.data[2][j] = Float::from_int(raw[i] + raw[2 * size + i]) *
            (units[2] / 128.0F)
        } else {
          // The filter planes are in Y/X/B order. RGB and Cb/Y/Cr
          // therefore both exchange their first two planes here.
          let a = modular_value(raw[i], enc.floating, inv)
          p.data[1][j] = a
          p.data[0][j] = if base == 1 {
            a
          } else {
            modular_value(raw[size + i], enc.floating, inv)
          }
          p.data[2][j] = if base == 1 {
            a
          } else {
            modular_value(raw[2 * size + i], enc.floating, inv)
          }
        }
      }
    }
  })
  let filter = f.filter
  if !filter.gabor.is_empty() {
    p.gabor(false, filter.gabor)
  }
  if filter.iterations > 0 && filter.sigma >= 0.3F {
    let cells = ((w + 7) >> 3) * ((h + 7) >> 3)
    p.restore(filter, FixedArray::make(cells, 1.0F / filter.sigma))
  }
  (
    p,
    if spot.is_empty() {
      None
    } else {
      Some(Extras::{ main, spots: spot, grid: None, })
    },
  )
}

///|
fn modular_value(
  value : Int32,
  floating : Bool,
  inv : Float,
) -> Float raise DecodeError {
  if !floating {
    return Float::from_int(value) * inv
  }
  guard value >= 0 && value < 65536 else {
    raise Unsupported("wide binary16 sample")
  }
  binary16(value, "non-finite JPEG XL sample")
}
