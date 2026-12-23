// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
priv struct BadPixels {
  marker : UInt32?
  sites : Map[Int32, Unit]
  point_count : Int32
  rect_count : Int32
  required : Bool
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
) -> Double raise DngError {
  let w = self.meta.width
  let h = self.meta.height
  for radius = 2; radius <= 8; radius = radius + 2 {
    let mut sum = 0.0
    let mut count = 0
    for dy = -radius; dy <= radius; dy = dy + 2 {
      let row = y + dy
      if row < 0 || row >= h {
        continue
      }
      for dx = -radius; dx <= radius; dx = dx + 2 {
        let col = x + dx
        if col < 0 || col >= w || (dx.abs() != radius && dy.abs() != radius) {
          continue
        }
        let i = row * w + col
        let v = self.data[i]
        let usable = match bad.marker {
          Some(marker) => v != marker.to_double()
          None => !bad.sites.contains(i)
        }
        if usable {
          sum += v
          count += 1
        }
      }
    }
    if count > 0 {
      let mean = sum / count.to_double()
      return if self.meta.sample_format == 3 { mean } else { mean.round() }
    }
  }
  if bad.required {
    raise Unsupported("no valid same-phase neighbor for bad pixel")
  }
  self.data[y * w + x]
}

///|
fn Tiff::bad_pixels_constant(
  self : Tiff,
  pos : Int32,
  n : Int32,
  required : Bool,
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
    required,
    sites: Map([]),
    point_count: 0,
    rect_count: 0,
  }
}

///|
// DNG 1.7.1 p.112. Coordinates refer to the full stored plane. Keep masked
// sites in the exclusion set even though only active pixels are rendered.
fn Tiff::bad_pixels_list(
  self : Tiff,
  pos : Int32,
  n : Int32,
  width : Int32,
  height : Int32,
  required : Bool,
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
  let mut remaining = 1_000_000 - point_count
  guard remaining >= 0 else { raise Unsupported("FixBadPixelsList too large") }
  let sites = Map([])
  let mut at = pos + 12
  for _ in 0..<point_count {
    let y = self.word(at)
    let x = self.word(at + 4)
    guard y >= 0 && y < height && x >= 0 && x < width else {
      raise Invalid("FixBadPixelsList point outside image")
    }
    sites[y * width + x] = ()
    at += 8
  }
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
    for y in top..<bottom {
      for x in left..<right {
        sites[y * width + x] = ()
      }
    }
    at += 16
  }
  { marker: None, sites, point_count, rect_count, required, }
}
