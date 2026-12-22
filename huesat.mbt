// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// DNG 1.7.1 pp. 49–51, 64–65, 94. Each table has the same dimensions
// and encoding, with saturation varying fastest, then hue, then value.
priv struct HueSatMaps {
  hues : Int32
  sats : Int32
  values : Int32
  encoding : Int32
  hdr : Bool
  tables : Array[Array[Double]]
}

///|
fn Ifd::hue_sat_maps(self : Ifd) -> HueSatMaps? raise DngError {
  let tags = [50938, 50939, 52537].filter(tag => self.entries.contains(tag))
  if tags.is_empty() {
    guard !self.entries.contains(50937) else {
      raise Invalid("ProfileHueSatMapDims without map data")
    }
    return None
  }
  guard !self.entries.contains(52537) || tags.length() == 3 else {
    raise Invalid("incomplete triple-illuminant ProfileHueSatMap")
  }
  let dims = self.ints(50937, 3, types=[4])
  let hues = dims[0]
  let sats = dims[1]
  let values = dims[2]
  guard hues >= 1 && sats >= 2 && values >= 1 else {
    raise Invalid("invalid ProfileHueSatMapDims")
  }
  // Limit decoded doubles and check by division before multiplying dimensions.
  guard hues <= 1_000_000 / sats / values else {
    raise Unsupported("ProfileHueSatMap exceeds one million entries")
  }
  let count = 3 * hues * sats * values
  let encoding = if values > 1 && self.entries.contains(51107) {
    self.ints(51107, 1, types=[4])[0]
  } else {
    0
  }
  let hdr = if self.entries.contains(52551) {
    let (_, _, pos) = self.field(52551, [7], count=8)
    let range = self.file.short(pos + 2)
    guard self.file.short(pos) == 1 && range <= 1 else {
      raise Unsupported("unknown ProfileDynamicRange")
    }
    let hint = Float::reinterpret_from_int(self.file.word(pos + 4)).to_double()
    guard hint.is_finite() && (range == 1 || hint <= 1.0) else {
      raise Invalid("invalid ProfileDynamicRange hint")
    }
    range == 1
  } else {
    false
  }
  let tables = tags.map(tag => {
    let (_, _, pos) = self.field(tag, [11], count~)
    Array::makei(count, i => {
      let x = Float::reinterpret_from_int(self.file.word(pos + 4 * i)).to_double()
      guard x.is_finite() && (i % 3 == 0 || x >= 0.0) else {
        raise Invalid("invalid ProfileHueSatMap shift or scale")
      }
      guard i % (sats * 3) != 2 || x == 1.0 else {
        raise Invalid("ProfileHueSatMap must preserve neutral values")
      }
      x
    })
  })
  Some({ hues, sats, values, encoding, hdr, tables, })
}

///|
// DNG 1.7.1 p. 103. Interpolate the table once per white balance, before
// applying it to any pixels. A single table applies at every temperature.
priv struct HueSatTransform {
  maps : HueSatMaps
  data : Array[Double]
  to_prophoto : Array[Double]
  to_srgb : Array[Double]
}

///|
fn HueSatMaps::prepare(
  self : HueSatMaps,
  profile : ColorTransform,
) -> HueSatTransform raise DngError {
  guard !self.hdr else { raise Unsupported("HDR ProfileHueSatMap") }
  guard self.tables.length() <= 2 else {
    raise Unsupported("triple-illuminant ProfileHueSatMap")
  }
  guard self.encoding <= 1 else {
    raise Unsupported("ProfileHueSatMapEncoding \{self.encoding}")
  }
  let data = if self.tables.length() == 1 {
    self.tables[0]
  } else {
    blend_matrix(self.tables[0], self.tables[1], profile.profile2_weight)
  }
  // Linear ProPhoto RGB to XYZ. Scale the ISO 22028-2 primary columns
  // (.7347, .2653), (.1596, .8404), (.0366, .0001) to sum to the D50
  // white (.34567, .35850) normalized to Y = 1. Use the camera pipeline's
  // Bradford adaptation and fold sRGB -> ProPhoto into the camera matrix.
  let to_srgb = xyz_to_srgb([
    0.7976672347917347, 0.13519223060072058, 0.031352529028744025, 0.28803745391349833,
    0.7118768834388821, 0.0000856626476195192, 0.0, 0.0, 0.8251882845188284,
  ])
  let to_prophoto = mul3(inverse3(to_srgb, "ProPhoto RGB"), profile.matrix)
  { maps: self, data, to_prophoto, to_srgb, }
}

///|
// Hue runs around a circle in six sectors. Saturation and value include
// both endpoints. A single value plane needs just bilinear interpolation.
fn HueSatTransform::lookup(
  self : HueSatTransform,
  hue : Double,
  sat : Double,
  value : Double,
) -> (Double, Double, Double) {
  let m = self.maps
  let h = hue * m.hues.to_double() / 6.0
  let s = sat * (m.sats - 1).to_double()
  let v = value * (m.values - 1).to_double()
  let h0 = h.to_int().min(m.hues - 1)
  let h1 = if h0 + 1 == m.hues { 0 } else { h0 + 1 }
  let s0 = s.to_int().min(m.sats - 2)
  let v0 = v.to_int()
  let fh = h - h0.to_double()
  let fs = s - s0.to_double()
  let fv = v - v0.to_double()
  let stride = 3 * m.hues * m.sats
  let start = v0 * stride + 3 * (h0 * m.sats + s0)
  let next_hue = 3 * (h1 - h0) * m.sats
  let grid = self.data
  fn plane(i : Int32) -> Double {
    let j = i + next_hue
    let a = grid[i] + fs * (grid[i + 3] - grid[i])
    let b = grid[j] + fs * (grid[j + 3] - grid[j])
    a + fh * (b - a)
  }
  fn sample(i : Int32) -> Double {
    let low = plane(i)
    if fv == 0.0 {
      low
    } else {
      low + fv * (plane(i + stride) - low)
    }
  }
  (sample(start), sample(start + 1), sample(start + 2))
}

///|
fn HueSatTransform::map_rgb(
  self : HueSatTransform,
  r : Double,
  g : Double,
  b : Double,
) -> (Double, Double, Double) {
  let peak = r.max(g).max(b)
  let chroma = peak - r.min(g).min(b)
  if chroma == 0.0 {
    return (peak, peak, peak)
  }
  let h = if peak == r {
    (g - b) / chroma + (if g < b { 6.0 } else { 0.0 })
  } else if peak == g {
    (b - r) / chroma + 2.0
  } else {
    (r - g) / chroma + 4.0
  }
  let s = chroma / peak
  // With encoding 1, both indexing and scaling operate on encoded V.
  let v = if self.maps.encoding == 1 { srgb_transfer(peak) } else { peak }
  let (shift, sat_scale, value_scale) = self.lookup(h, s, v)
  let h = (h + shift / 60.0) % 6.0
  let h = if h < 0.0 { h + 6.0 } else { h }
  let s = (s * sat_scale).min(1.0)
  let v = (v * value_scale).min(1.0)
  let v = if self.maps.encoding == 1 { srgb_decode(v) } else { v }
  let sector = h.to_int().min(5)
  let d = v * s
  let t = d * (h - sector.to_double())
  let low = v - d
  match sector {
    0 => (v, low + t, low)
    1 => (v - t, v, low)
    2 => (low, v, low + t)
    3 => (low, v - t, v)
    4 => (low + t, low, v)
    _ => (v, low, v - t)
  }
}

///|
fn HueSatTransform::apply(
  self : HueSatTransform,
  r : Double,
  g : Double,
  b : Double,
) -> (Double, Double, Double) {
  let (r, g, b) = matrix_rgb(self.to_prophoto, r, g, b)
  let (r, g, b) = self.map_rgb(
    r.clamp(min=0.0, max=1.0),
    g.clamp(min=0.0, max=1.0),
    b.clamp(min=0.0, max=1.0),
  )
  matrix_rgb(self.to_srgb, r, g, b)
}
