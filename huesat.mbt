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
  lights : Array[Int32]
  tables : Array[Array[Double]]
}

///|
fn Ifd::hue_sat_data(
  self : Ifd,
  tag : Int32,
  count : Int32,
  sats : Int32,
  report : (String) -> Unit,
) -> Array[Double] raise DngError {
  let (_, n, pos) = self.field(tag, [11])
  let compact = n == count - count / sats
  guard compact || n == count else {
    raise Invalid(
      "expected \{count} HSV values or \{count - count / sats} without zero saturation, got \{n}",
    )
  }
  let row = 3 * sats
  let mut repaired = false
  let data = Array::makei(count, i => {
    // Some profiles omit the zero-saturation entry of every (value, hue)
    // row. Use the first colored neighbor's shift and scale, with value 1.
    let column = i % row
    let source = if compact {
      i - 3 * (i / row) - (if column < 3 { 0 } else { 3 })
    } else {
      i
    }
    let x = Float::reinterpret_from_int(self.file.word(pos + 4 * source)).to_double()
    guard x.is_finite() && (i % 3 == 0 || x >= 0.0) else {
      raise Invalid("invalid HSV table shift or scale at value \{source + 1}")
    }
    if column == 2 && x != 1.0 {
      repaired = true
      1.0
    } else {
      x
    }
  })
  if compact {
    report("reconstructed omitted zero-saturation entries")
  } else if repaired {
    report("reset value scales at zero saturation to 1")
  }
  data
}

///|
fn Ifd::hue_sat_maps(
  self : Ifd,
  hdr : Bool,
  profile : Int32,
  issues : Array[CompatibilityIssue],
  look~ : Bool = false,
) -> HueSatMaps? {
  let (dim, params, data_tags, name) = if look {
    (50981, 51108, [50982], "ProfileLookTable")
  } else {
    (50937, 51107, [50938, 50939, 52537], "ProfileHueSatMap")
  }
  guard data_tags.any(tag => self.entries.contains(tag)) else { return None }
  let dims_field = profile_field(profile, name + "Dims")
  guard self.entries.contains(dim) else {
    issues.push({
      field: dims_field,
      message: "ignored table data without dimensions",
    })
    return None
  }
  let dims = optional_profile_table(issues, dims_field, report => {
    let (kind, n, _) = self.field(dim, [3, 4])
    guard n == 2 || n == 3 else {
      raise Invalid("expected two or three HSV dimensions")
    }
    let d = self.ints(dim, n, types=[3, 4])
    let values = if n == 2 { 1 } else { d[2] }
    guard d[0] >= 1 && d[1] >= 2 && values >= 1 else {
      raise Invalid("invalid HSV table dimensions")
    }
    guard d[0] <= 1_000_000 / d[1] / values else {
      raise Unsupported("HSV table exceeds one million entries")
    }
    if n == 2 {
      report("only two dimensions, assuming one value division")
    } else if kind == 3 {
      report("using SHORT dimensions in place of LONG")
    }
    (d[0], d[1], values)
  })
  guard dims is Some((hues, sats, values)) else { return None }
  let count = 3 * hues * sats * values
  let tables = []
  let lights = []
  for i, tag in data_tags {
    guard self.entries.contains(tag) else { continue }
    let field = if look {
      "ProfileLookTableData"
    } else {
      "ProfileHueSatMapData\{i + 1}"
    }
    let data = optional_profile_table(issues, profile_field(profile, field), report => {
      guard tag != 52537 || self.entries.contains(52529) else {
        raise Invalid("missing CalibrationIlluminant3")
      }
      self.hue_sat_data(tag, count, sats, report)
    })
    if data is Some(table) {
      tables.push(table)
      lights.push(i)
    }
  }
  guard !tables.is_empty() else { return None }
  let encoding = if self.entries.contains(params) {
    let field = profile_field(profile, name + "Encoding")
    annotation(issues, field, 0, () => {
      let code = self.ints(params, 1, types=[4])[0]
      if code > 1 {
        issues.push({
          field,
          message: "unknown encoding \{code}, using linear encoding",
        })
        0
      } else if values == 1 {
        0
      } else {
        code
      }
    })
  } else {
    0
  }
  Some({ hues, sats, values, encoding, hdr, lights, tables, })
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
    // Keep the original two-light arithmetic. When one of three tables is
    // missing, renormalize the weights of the two surviving light indices.
    let w2 = profile.profile2_weight
    let w3 = profile.profile3_weight
    let weight = if w3 == 0.0 && self.lights[1] == 1 {
      w2
    } else {
      let weights = [(1.0 - w2 - w3).max(0.0), w2, w3]
      let a = weights[self.lights[0]]
      let b = weights[self.lights[1]]
      if b > 0.0 {
        b / (a + b)
      } else {
        0.0
      }
    }
    blend_matrix(self.tables[0], self.tables[1], weight)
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
#valtype
priv struct HueSatDelta(Double, Double, Double)

///|
fn HueSatTransform::lookup(
  self : HueSatTransform,
  hue : Double,
  sat : Double,
  value : Double,
) -> HueSatDelta {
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
  let low = self.plane(start, next_hue, fs, fh)
  if fv == 0.0 {
    low
  } else {
    low.mix(self.plane(start + stride, next_hue, fs, fh), fv)
  }
}

///|
// Keep all three table components together so that the address and the
// trilinear weights are shared, without allocating a closure per lookup.
#inline
fn HueSatDelta::mix(
  self : HueSatDelta,
  other : HueSatDelta,
  t : Double,
) -> HueSatDelta {
  HueSatDelta(
    self.0 + t * (other.0 - self.0),
    self.1 + t * (other.1 - self.1),
    self.2 + t * (other.2 - self.2),
  )
}

///|
#inline
fn HueSatTransform::entry(self : HueSatTransform, i : Int32) -> HueSatDelta {
  HueSatDelta(self.data[i], self.data[i + 1], self.data[i + 2])
}

///|
fn HueSatTransform::plane(
  self : HueSatTransform,
  i : Int32,
  next_hue : Int32,
  fs : Double,
  fh : Double,
) -> HueSatDelta {
  let j = i + next_hue
  let a = self.entry(i).mix(self.entry(i + 3), fs)
  let b = self.entry(j).mix(self.entry(j + 3), fs)
  a.mix(b, fh)
}

///|
fn HueSatTransform::map_rgb(
  self : HueSatTransform,
  r : Double,
  g : Double,
  b : Double,
) -> RGB {
  let peak = r.max(g).max(b)
  let chroma = peak - r.min(g).min(b)
  if chroma == 0.0 {
    let v = if self.maps.hdr { peak } else { peak.min(1.0) }
    return RGB(v, v, v)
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
  let HueSatDelta(shift, sat_scale, value_scale) = self.lookup(h, s, v)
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
    0 => RGB(v, low + t, low)
    1 => RGB(v - t, v, low)
    2 => RGB(low, v, low + t)
    3 => RGB(low, v - t, v)
    4 => RGB(low + t, low, v)
    _ => RGB(v, low, v - t)
  }
}

///|
fn HueSatTransform::apply(
  self : HueSatTransform,
  r : Double,
  g : Double,
  b : Double,
  preserve_ratios : Bool,
) -> RGB {
  let RGB(r, g, b) = matrix_rgb(self.to_prophoto, r, g, b)
  // SDR display calibration has a bounded input regardless of the look.
  // Linear full-profile exports retain ratios until adjusted V is clipped.
  let RGB(r, g, b) = if self.maps.hdr || preserve_ratios {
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
) -> RGB {
  let r = r.max(0.0)
  let g = g.max(0.0)
  let b = b.max(0.0)
  if !self.maps.hdr || self.maps.values == 1 {
    return self.map_rgb(r, g, b)
  }
  let RGB(r, g, b) = self.map_rgb(hdr_encode(r), hdr_encode(g), hdr_encode(b))
  RGB(hdr_decode(r), hdr_decode(g), hdr_decode(b))
}
