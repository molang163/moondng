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
fn Ifd::hue_sat_maps(
  self : Ifd,
  hdr : Bool,
  profile : Int32,
  issues : Array[CompatibilityIssue],
  look~ : Bool = false,
) -> HueSatMaps? raise DngError {
  let (dim, params, data_tags) = if look {
    (50981, 51108, [50982])
  } else {
    (50937, 51107, [50938, 50939, 52537])
  }
  let tags = data_tags.filter(tag => self.entries.contains(tag))
  if tags.is_empty() {
    guard !self.entries.contains(dim) else {
      raise Invalid("table dimensions without map data")
    }
    return None
  }
  guard look || !self.entries.contains(52537) || tags.length() == 3 else {
    raise Invalid("incomplete triple-illuminant ProfileHueSatMap")
  }
  let dims = self.ints(dim, 3, types=[4])
  let hues = dims[0]
  let sats = dims[1]
  let values = dims[2]
  guard hues >= 1 && sats >= 2 && values >= 1 else {
    raise Invalid("invalid HSV table dimensions")
  }
  // Limit decoded doubles and check by division before multiplying dimensions.
  guard hues <= 1_000_000 / sats / values else {
    raise Unsupported("HSV table exceeds one million entries")
  }
  let count = 3 * hues * sats * values
  let encoding = if values > 1 && self.entries.contains(params) {
    self.ints(params, 1, types=[4])[0]
  } else {
    0
  }
  let tables = tags.map(tag => {
    let (_, _, pos) = self.field(tag, [11], count~)
    let mut repaired = false
    let values = Array::makei(count, i => {
      let x = Float::reinterpret_from_int(self.file.word(pos + 4 * i)).to_double()
      guard x.is_finite() && (i % 3 == 0 || x >= 0.0) else {
        raise Invalid("invalid HSV table shift or scale")
      }
      // The zero-saturation column must preserve value, including when
      // interpolating between this column and its first colored neighbor.
      if i % (sats * 3) == 2 && x != 1.0 {
        repaired = true
        1.0
      } else {
        x
      }
    })
    if repaired {
      let field = match tag {
        50938 => "ProfileHueSatMapData1"
        50939 => "ProfileHueSatMapData2"
        52537 => "ProfileHueSatMapData3"
        _ => "ProfileLookTableData"
      }
      issues.push({
        field: if profile == 0 {
          field
        } else {
          "profile-\{profile}.\{field}"
        },
        message: "reset value scales at zero saturation to 1",
      })
    }
    values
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
  guard self.encoding <= 1 else {
    raise Unsupported("ProfileHueSatMapEncoding \{self.encoding}")
  }
  let data = if self.tables.length() == 1 {
    self.tables[0]
  } else if self.tables.length() == 3 {
    mix_calibrations(
      self.tables[0],
      self.tables[1],
      self.tables[2],
      profile.profile2_weight,
      profile.profile3_weight,
    )
  } else {
    blend_matrix(self.tables[0], self.tables[1], profile.profile2_weight)
  }
  let to_srgb = rimm_to_srgb()
  let inverse = inverse3(to_srgb, "ProPhoto RGB")
  // Non-three-plane profiles already projected their planes into linear sRGB.
  let to_prophoto = if profile.gains.length() != 3 {
    inverse
  } else {
    mul3(inverse, profile.matrix)
  }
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
  let v = value.min(1.0) * (m.values - 1).to_double()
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
    let v = if self.maps.hdr { peak } else { peak.min(1.0) }
    return (v, v, v)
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
  let v = if self.maps.hdr {
    v * value_scale
  } else {
    (v * value_scale).min(1.0)
  }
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
  preserve_ratios : Bool,
) -> (Double, Double, Double) {
  let (r, g, b) = matrix_rgb(self.to_prophoto, r, g, b)
  // SDR display calibration has a bounded input regardless of the look.
  // Linear full-profile exports retain ratios until adjusted V is clipped.
  let (r, g, b) = if self.maps.hdr || preserve_ratios {
    self.map_rimm(r, g, b)
  } else {
    self.map_rimm(r.min(1.0), g.min(1.0), b.min(1.0))
  }
  matrix_rgb(self.to_srgb, r, g, b)
}

///|
// DNG p. 103. HDR tables with one value plane leave the value domain
// linear. For deeper tables wrap the entire HSV operation in f and f⁻¹.
fn HueSatTransform::map_rimm(
  self : HueSatTransform,
  r : Double,
  g : Double,
  b : Double,
) -> (Double, Double, Double) {
  let r = r.max(0.0)
  let g = g.max(0.0)
  let b = b.max(0.0)
  if !self.maps.hdr || self.maps.values == 1 {
    return self.map_rgb(r, g, b)
  }
  let (r, g, b) = self.map_rgb(hdr_encode(r), hdr_encode(g), hdr_encode(b))
  (hdr_decode(r), hdr_decode(g), hdr_decode(b))
}
