// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
priv struct BadPixels {
  marker : UInt32?
  mono_phase : Int32?
  sites : Map[Int32, BadSite]
  point_count : Int32
  rect_count : Int32
  required : Bool
}

///|
// Keep the original LONG for metadata and Bayer. The SDK compares
// the low word on monochrome images, whose repair buffer is uint16.
fn BadPixels::marker_code(self : BadPixels) -> UInt32? {
  if self.mono_phase is Some(_) {
    self.marker.map(m => m & 65535U)
  } else {
    self.marker
  }
}

///|
fn BadPixels::defective(
  self : BadPixels,
  i : Int32,
  value : Double,
  normalized : Bool,
) -> Bool {
  match self.marker_code() {
    Some(marker) => {
      let code = if normalized { (value * 65535.0).round() } else { value }
      code == marker.to_double()
    }
    None => self.sites.contains(i)
  }
}

///|
// OpcodeList1 precedes LinearizationTable. Always read the untouched plane
// so adjacent defects cannot inherit values repaired earlier in scan order.
// Search matching Bayer sites, including the same of the two green phases.
fn RawImage::repair(
  self : RawImage,
  x : Int32,
  y : Int32,
  bad : BadPixels,
  sample : Int32,
) -> Double raise DngError {
  let frame : Rect = {
    x: 0,
    y: 0,
    width: self.meta.width,
    height: self.meta.height,
  }
  bad.repair(x, y, frame, self.meta.width, self.meta.sample_format != 3, i => {
    self.data[i * self.meta.samples_per_pixel + sample]
  })
}

///|
fn BadPixels::repair(
  self : BadPixels,
  x : Int32,
  y : Int32,
  bounds : Rect,
  w : Int32,
  integer : Bool,
  read : (Int32) -> Double,
  normalized~ : Bool = false,
  valid? : (Int32) -> Bool,
) -> Double raise DngError {
  if self.mono_phase is Some(phase) {
    let even = phase == 0 || phase == 3
    let diagonal = (((x + y) & 1) == 0) == even
    let scale = if normalized { 65535.0 } else { 1.0 }
    fn code(i : Int32) -> Int32 {
      (read(i) * scale).round().clamp(min=0.0, max=65535.0).to_int()
    }
    if self.marker is None {
      return self
        .mono_list(x, y, w, bounds.height, even, code, valid)
        .to_double() /
        scale
    }
    let marker = code(y * w + x)
    let mut sum = 0
    let mut count = 0
    fn add(dx : Int32, dy : Int32) -> Unit {
      let i = mono_edge(y + dy, bounds.height) * w + mono_edge(x + dx, w)
      let v = code(i)
      if v != marker && valid.map_or(true, defined => defined(i)) {
        sum += v
        count += 1
      }
    }
    if diagonal {
      add(-1, -1)
      add(-1, 1)
      add(1, -1)
      add(1, 1)
    } else {
      add(-2, 0)
      add(2, 0)
      add(0, -2)
      add(0, 2)
    }
    let value = if count == 0 { marker } else { (sum + count / 2) / count }
    return value.to_double() / scale
  }
  for radius = 2; radius <= 8; radius = radius + 2 {
    let mut sum = 0.0
    let mut count = 0
    for dy = -radius; dy <= radius; dy = dy + 2 {
      let row = y + dy
      if row < bounds.y || row >= bounds.y + bounds.height {
        continue
      }
      for dx = -radius; dx <= radius; dx = dx + 2 {
        let col = x + dx
        if col < bounds.x ||
          col >= bounds.x + bounds.width ||
          (dx.abs() != radius && dy.abs() != radius) {
          continue
        }
        let i = row * w + col
        let v = read(i)
        if !self.defective(i, v, normalized) &&
          valid.map_or(true, defined => defined(i)) {
          sum += v
          count += 1
        }
      }
    }
    if count > 0 {
      let mean = sum / count.to_double()
      return if integer { mean.round() } else { mean }
    }
  }
  if self.required {
    raise Unsupported("no valid same-phase neighbor for bad pixel")
  }
  read(y * w + x)
}

///|
// Extend the outermost two rows/columns periodically, preserving phase.
fn mono_edge(i : Int32, size : Int32) -> Int32 {
  if size == 1 {
    0
  } else if i < 0 {
    i & 1
  } else if i >= size {
    size - 2 + ((i - size) & 1)
  } else {
    i
  }
}

///|
fn Tiff::bad_pixels_constant(
  self : Tiff,
  pos : Int32,
  n : Int32,
  required : Bool,
  mono~ : Bool,
) -> BadPixels raise DngError {
  guard n == 8 else { raise Invalid("invalid FixBadPixelsConstant size") }
  // DNG 1.7.1 p. 111 specifies an unsigned LONG, even for the
  // all-ones sentinel used by a 32-bit sensor.
  let marker = self.word(pos).reinterpret_as_uint()
  let phase = self.word(pos + 4)
  guard phase >= 0 && phase <= 3 else {
    raise Invalid("invalid FixBadPixelsConstant parameters")
  }
  {
    marker: Some(marker),
    mono_phase: if mono {
      Some(phase)
    } else {
      None
    },
    required,
    sites: Map([]),
    point_count: 0,
    rect_count: 0,
  }
}

///|
// DNG 1.7.1 p.112. Coordinates refer to the image at the given stage. Keep masked
// sites in the exclusion set even though only active pixels are rendered.
fn Tiff::bad_pixels_list(
  self : Tiff,
  pos : Int32,
  n : Int32,
  width : Int32,
  height : Int32,
  required : Bool,
  site_budget : Ref[Int32],
  mono~ : Bool,
) -> BadPixels raise DngError {
  guard n >= 12 else { raise Invalid("truncated FixBadPixelsList") }
  let phase = self.word(pos)
  let point_count = self.word(pos + 4)
  let rect_count = self.word(pos + 8)
  guard phase >= 0 && phase <= 3 else {
    raise Invalid("invalid FixBadPixelsList Bayer phase")
  }
  guard point_count >= 0 &&
    point_count <= (n - 12) / 8 &&
    rect_count >= 0 &&
    rect_count <= (n - 12) / 16 &&
    n - 12 - point_count * 8 == rect_count * 16 else {
    raise Invalid("invalid FixBadPixelsList counts")
  }
  // Bound the expansion of rectangles, including overlapping regions.
  let mut remaining = site_budget.val - point_count
  guard remaining >= 0 else { raise Unsupported("FixBadPixelsList too large") }
  let sites : Map[Int32, BadSite] = Map([])
  let mut at = pos + 12
  for _ in 0..<point_count {
    let y = self.word(at)
    let x = self.word(at + 4)
    guard y >= 0 && y < height && x >= 0 && x < width else {
      raise Invalid("FixBadPixelsList point outside image")
    }
    let i = y * width + x
    sites[i] = if mono && sites.contains(i) { Repeated } else { Point }
    at += 8
  }
  let lines = []
  for _ in 0..<rect_count {
    let top = self.word(at)
    let left = self.word(at + 4)
    let bottom = self.word(at + 8)
    let right = self.word(at + 12)
    guard top >= 0 &&
      left >= 0 &&
      bottom > top &&
      right > left &&
      bottom <= height &&
      right <= width else {
      raise Invalid("invalid FixBadPixelsList rectangle")
    }
    remaining -= (bottom - top) * (right - left)
    guard remaining >= 0 else {
      raise Unsupported("FixBadPixelsList too large")
    }
    let column = right == left + 1 && left >= 2 && right <= width - 2
    let row = bottom == top + 1 && top >= 2 && bottom <= height - 2
    let site = if mono && (column || row) {
      let line = Rect::{
        x: left,
        y: top,
        width: right - left,
        height: bottom - top,
      }
      lines.push(line)
      BadSite::Line(line, !column)
    } else {
      BadSite::Block
    }
    for y in top..<bottom {
      for x in left..<right {
        let i = y * width + x
        sites[i] = if mono && sites.get(i) is Some(Block | Line(_, _)) {
          Block
        } else {
          site
        }
      }
    }
    at += 16
  }
  for line in lines {
    if !line.isolated(sites, width, height) {
      for y in line.y..<(line.y + line.height) {
        for x in line.x..<(line.x + line.width) {
          sites[y * width + x] = Block
        }
      }
    }
  }
  site_budget.val = remaining
  {
    marker: None,
    mono_phase: if mono {
      Some(phase)
    } else {
      None
    },
    sites,
    point_count,
    rect_count,
    required,
  }
}
