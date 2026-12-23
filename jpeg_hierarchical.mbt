// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// T.81 B.3, J. Each component has its own history. The final DHP grid
// determines output order and sampling, independently of the grouping of
// components in intermediate frames. DNG 34892 uses a lossy (DCT) base.
priv struct DctHierarchy {
  width : Int32
  height : Int32
  max_h : Int32
  max_v : Int32
  ids : Array[Int32]
  target : Array[DctPlane]
  previous : FixedArray[DctPlane?]
  mut finished : Int32
  mut expansion : Int32
  mut arithmetic : Bool?
}

///|
fn DctFrame::differential(self : DctFrame) -> Bool {
  self.sof is (0xc5..<=0xc7 | 0xcd..<=0xcf)
}

///|
fn DctFrame::residual(self : DctFrame) -> Bool {
  self.sof is (0xc7 | 0xcf)
}

///|
fn DctFrame::reset_frame(self : DctFrame) -> Unit {
  self.planes.clear()
  self.reader.ids.clear()
  self.reader.scanned = 0
  self.max_h = 0
  self.max_v = 0
  self.sof = 0
}

///|
fn DctFrame::hierarchy_header(
  self : DctFrame,
  p : BytesView,
) -> Unit raise DngError {
  guard self.hierarchy is None && self.sof == 0 && !self.baseline_only else {
    raise Invalid("unexpected JPEG DHP")
  }
  self.header(p, 0xde)
  self.hierarchy = Some({
    width: self.width,
    height: self.height,
    max_h: self.max_h,
    max_v: self.max_v,
    ids: self.reader.ids.copy(),
    target: self.planes.copy(),
    previous: FixedArray::make(self.planes.length(), None),
    finished: 0,
    expansion: 0,
    arithmetic: None,
  })
  self.reset_frame()
}

///|
fn DctFrame::expand_header(
  self : DctFrame,
  p : BytesView,
) -> Unit raise DngError {
  guard self.hierarchy is Some(grid) &&
    self.sof == 0 &&
    grid.expansion == 0 &&
    p.length() == 1 &&
    p[0] is (1 | 16 | 17) else {
    raise Invalid("misplaced or invalid JPEG EXP")
  }
  grid.expansion = p[0].to_int()
}

///|
fn DctHierarchy::check_frame(
  self : DctHierarchy,
  f : DctFrame,
) -> Unit raise DngError {
  // SOF0 is the sole exception to the common entropy coding rule.
  if f.sof != 0xc0 {
    if self.arithmetic is Some(mode) && mode != f.arithmetic() {
      raise Invalid("mixed JPEG hierarchical entropy coding")
    }
    self.arithmetic = Some(f.arithmetic())
  }
  guard self.expansion == 0 || f.differential() else {
    raise Invalid("JPEG EXP before non-differential frame")
  }
  for i, id in f.reader.ids {
    guard self.ids.search(id) is Some(k) && (self.finished & (1 << k)) == 0 else {
      raise Invalid("unknown or already finished hierarchical JPEG channel")
    }
    let p = f.planes[i]
    guard p.width <= self.target[k].width && p.height <= self.target[k].height else {
      raise Invalid("JPEG component exceeds DHP dimensions")
    }
    if self.previous[k] is Some(previous) {
      guard f.differential() &&
        p.width == previous.width << (self.expansion >> 4) &&
        p.height == previous.height << (self.expansion & 1) else {
        raise Invalid("JPEG differential frame does not match reference grid")
      }
    } else if f.differential() {
      raise Invalid("missing JPEG reference component")
    }
    if f.residual() {
      self.finished = self.finished | (1 << k)
    }
  }
}

///|
// Reference samples are reconstructed modulo 2^16. Keep signed differences
// through all intermediate frames, clipping only at the 8-bit output.
fn DctPlane::reference_value(p : DctPlane, i : Int32) -> Int32 {
  if p.reference is Some(buffer) {
    buffer[i]
  } else {
    p.pixels[i].to_int()
  }
}

///|
// J.1.1.2: replicate right/bottom, truncate horizontally before vertically.
// Reuse the preceding difference buffer if the grid has not changed.
fn DctPlane::expand(p : DctPlane, expansion : Int32) -> DctCoefficients {
  if expansion == 0 && p.reference is Some(old) {
    return old
  }
  let hx = expansion >> 4
  let vy = expansion & 1
  let w = p.width << hx
  let h = p.height << vy
  let out = DctCoefficients(make_samples(w * h))
  for y in 0..<p.height {
    let row = (y << vy) * w
    for x in 0..<p.width {
      let i = y * p.width + x
      let a = p.reference_value(i)
      out[row + (x << hx)] = a
      if hx != 0 {
        let b = if x + 1 < p.width { p.reference_value(i + 1) } else { a }
        out[row + 2 * x + 1] = (a + b) / 2
      }
    }
  }
  if vy != 0 {
    for y in 0..<p.height {
      let row = 2 * y * w
      let below = if y + 1 < p.height { row + 2 * w } else { row }
      for x in 0..<w {
        out[row + w + x] = (out[row + x] + out[below + x]) / 2
      }
    }
  }
  out
}

///|
fn DctHierarchy::begin(self : DctHierarchy, f : DctFrame) -> Unit {
  if f.differential() {
    for i, id in f.reader.ids {
      let index = self.ids.search(id).unwrap()
      f.planes[i].reference = Some(
        self.previous[index].unwrap().expand(self.expansion),
      )
    }
  }
  self.expansion = 0
}

///|
fn DctHierarchy::save(self : DctHierarchy, f : DctFrame) -> Unit {
  for i, id in f.reader.ids {
    self.previous[self.ids.search(id).unwrap()] = Some(f.planes[i])
  }
  f.reset_frame()
}

///|
fn DctHierarchy::compose(
  self : DctHierarchy,
  f : DctFrame,
) -> Unit raise DngError {
  f.width = self.width
  f.height = self.height
  f.max_h = self.max_h
  f.max_v = self.max_v
  for i, dest in self.target {
    guard self.previous[i] is Some(p) &&
      p.width == dest.width &&
      p.height == dest.height else {
      raise Invalid("incomplete JPEG hierarchy at EOI")
    }
    dest.pixels = if p.reference is Some(samples) {
      FixedArray::makei(p.width * p.height, i => {
        samples[i].clamp(min=0, max=255).to_byte()
      })
    } else {
      p.pixels
    }
    f.planes.push(dest)
    f.reader.ids.push(self.ids[i])
  }
}

///|
// T.81 H.1.2.3 and J.2.3.2. Neighbouring difference classes, rather
// than reconstructed intensities, choose a 2D context for each decision.
fn JpegArith::lossless_delta(
  a : JpegArith,
  dc : Int32,
  left : Int32,
  above : Int32,
) -> (Int32, Int32) raise DngError {
  let base = dc * 158
  let s = base + left * 20 + above * 4
  if a.bit(s) == 0 {
    return (0, 0)
  }
  let sign = a.bit(s + 1)
  let x1 = base + (if above >= 3 { 129 } else { 100 })
  let value = a.magnitude(s + 2 + sign, x1, x1 + 1)
  (if sign == 0 { value } else { -value }, a.classify(dc, value, sign))
}

///|
// The final lossless difference has one sample per unit, no prediction,
// and restarts only at complete MCU rows, unlike the DCT frames above.
fn DctFrame::lossless_residual(
  f : DctFrame,
  scan : DctScan,
) -> Unit raise DngError {
  let jpeg = f.reader
  let arithmetic = if f.arithmetic() {
    Some(JpegArith::new(jpeg, f.dac))
  } else {
    None
  }
  let interleaved = scan.parts.length() > 1
  let (cols, rows) = if interleaved {
    ((f.width + f.max_h - 1) / f.max_h, (f.height + f.max_v - 1) / f.max_v)
  } else {
    (scan.parts[0].plane.width, scan.parts[0].plane.height)
  }
  guard jpeg.restart % cols == 0 else {
    raise Invalid("JPEG lossless restart splits an MCU row")
  }
  let interval = jpeg.restart / cols
  let context = scan.parts.map(part => {
    let h = if interleaved { part.plane.h } else { 1 }
    (
      FixedArray::make(4, 0),
      FixedArray::make(if f.arithmetic() { h * cols } else { 0 }, 0),
    )
  })
  let mut rst = 0
  for my in 0..<rows {
    let reset = interval > 0 && my > 0 && my % interval == 0
    if reset {
      if arithmetic is Some(a) {
        a.restart(rst)
      } else if jpeg.marker(allow_zero=false) != 0xd0 + rst {
        raise Invalid("out-of-sequence JPEG differential restart")
      }
      rst = (rst + 1) & 7
    }
    for mx in 0..<cols {
      for component, part in scan.parts {
        let p = part.plane
        let h = if interleaved { p.h } else { 1 }
        let v = if interleaved { p.v } else { 1 }
        let samples = p.reference.unwrap()
        let (left, above) = context[component]
        for dy in 0..<v {
          let y = my * v + dy
          for dx in 0..<h {
            let x = mx * h + dx
            let diff = if arithmetic is Some(a) {
              let (value, cls) = a.lossless_delta(
                part.dc,
                if x == 0 {
                  0
                } else {
                  left[dy]
                },
                if reset && dy == 0 {
                  0
                } else {
                  above[x]
                },
              )
              left[dy] = cls
              above[x] = cls
              value
            } else {
              let n = jpeg.dct_symbol(jpeg.tables[part.dc].unwrap())
              if n == 16 {
                -32768
              } else {
                jpeg_extend(jpeg.bits(n), n)
              }
            }
            if x < p.width && y < p.height {
              let i = y * p.width + x
              samples[i] = samples[i] + (diff << scan.al)
            }
          }
        }
      }
    }
  }
  if arithmetic is Some(a) {
    a.finish()
  }
}
