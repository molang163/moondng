// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// DNG 1.7.1 pp. 75–81. Keep file order, including the optional background
// table, since a sequential composite can place it before any other table.
priv struct RgbTables {
  names : Array[String]
  sequential : Bool
  background : Int32
  tables : Array[RgbTable]
}

///|
priv struct RgbTable {
  divisions : Int32
  gamma : Int32
  gamut_extension : Bool
  to_table : Array[Double]
  to_srgb : Array[Double]
  data : FixedArray[Double]
}

///|
// Each column is a primary's (x,y,1-x-y). Scale the three columns so
// their sum is XYZ of D65. ProPhoto uses D50 and the same adaptation as
// the profile hue/saturation maps. Empty matrices denote linear sRGB.
fn rgb_table_to_srgb(primaries : Int32) -> Array[Double] raise DngError {
  let basis = match primaries {
    0 => return []
    1 => [0.64, 0.21, 0.15, 0.33, 0.71, 0.06, 0.03, 0.08, 0.79] // Adobe RGB
    2 => [0.68, 0.265, 0.15, 0.32, 0.69, 0.06, 0.0, 0.045, 0.79] // Display P3
    3 => [0.708, 0.170, 0.131, 0.292, 0.797, 0.046, 0.0, 0.033, 0.823] // Rec. 2020
    4 => return rimm_to_srgb()
    _ => raise Invalid("invalid RGBTables ColorPrimaries")
  }
  let d65 = [0.3127 / 0.329, 1.0, 0.3583 / 0.329]
  let scale = mul3(inverse3(basis, "RGBTables primaries"), d65)
  xyz_to_srgb(basis.mapi((i, v) => v * scale[i % 3]))
}

///|
fn Ifd::rgb_tables(self : Ifd) -> RgbTables? raise DngError {
  if !self.entries.contains(52543) {
    return None
  }
  let (_, length, start) = self.field(52543, [7])
  guard length >= 8 else { raise Invalid("truncated RGBTables header") }
  let f = self.file
  let count = f.word(start)
  let composite = f.word(start + 4)
  guard count >= 1 && count <= 20 && (composite == 0 || composite == 1) else {
    raise Invalid("invalid RGBTables table count or composite method")
  }
  let end = start + length
  let mut pos = start + 8
  let names = []
  let tables = []
  let mut background = -1
  for i in 0..<count {
    guard end - pos >= 7 else { raise Invalid("truncated RGBTables table") }
    let size = f.short(pos)
    pos += 2
    guard size <= end - pos - 5 else {
      raise Invalid("truncated RGBTables semantic name")
    }
    if size == 0 {
      guard background == -1 else {
        raise Invalid("multiple RGBTables backgrounds")
      }
      background = i
    }
    let name = f.data[pos:pos + size]
    guard name.iter().all(v => v > 0 && v < 128) else {
      raise Invalid("invalid RGBTables ASCII semantic name")
    }
    names.push(@utf8.decode_lossy(name))
    pos += size
    let divisions = f.data[pos].to_int()
    let kind = f.data[pos + 1].to_int()
    let gamma = f.data[pos + 2].to_int()
    let primaries = f.data[pos + 3].to_int()
    let extension = f.data[pos + 4].to_int()
    pos += 5
    guard divisions >= 2 &&
      divisions <= 32 &&
      kind <= 2 &&
      gamma <= 4 &&
      extension <= 1 else {
      raise Invalid(
        "invalid RGBTables dimensions, pixel type, gamma or gamut extension",
      )
    }
    // At most 32³ RGB triples per table. Check the entire span before
    // allocating or reading any entries, including unaligned SHORT/FLOAT.
    let n = divisions * divisions * divisions * 3
    let bytes = n << kind
    guard bytes <= end - pos else { raise Invalid("truncated RGBTables data") }
    let to_srgb = rgb_table_to_srgb(primaries)
    let to_table = if primaries == 0 {
      []
    } else {
      inverse3(to_srgb, "RGBTables")
    }
    let data = FixedArray::make(n, 0.0)
    for j in 0..<n {
      data[j] = match kind {
        0 => f.data[pos + j].to_int().to_double() / 255.0
        1 => f.short(pos + j * 2).to_double() / 65535.0
        _ => {
          let v = Float::reinterpret_from_int(f.word(pos + j * 4)).to_double()
          guard v >= 0.0 && v <= 1.0 else {
            raise Invalid("RGBTables FLOAT outside [0, 1]")
          }
          v
        }
      }
    }
    pos += bytes
    tables.push({
      divisions,
      gamma,
      gamut_extension: extension == 1,
      to_srgb,
      to_table,
      data,
    })
  }
  guard pos == end else { raise Invalid("unexpected trailing RGBTables data") }
  Some({ names, sequential: composite == 1, background, tables, })
}

///|
// BT.2020 Table 4, continuous solution for the linear/power join.
const REC2020_ALPHA : Double = 1.09929682680944

///|
const REC2020_BETA : Double = 0.018053968510807

///|
fn RgbTable::encode(self : RgbTable, x : Double) -> Double {
  match self.gamma {
    0 => x
    1 => srgb_transfer(x)
    2 => @math.pow(x, 1.0 / 1.8)
    3 => @math.pow(x, 1.0 / 2.2)
    _ =>
      if x < REC2020_BETA {
        4.5 * x
      } else {
        REC2020_ALPHA * @math.pow(x, 0.45) - (REC2020_ALPHA - 1.0)
      }
  }
}

///|
fn RgbTable::decode(self : RgbTable, x : Double) -> Double {
  match self.gamma {
    0 => x
    1 => srgb_decode(x)
    2 => @math.pow(x, 1.8)
    3 => @math.pow(x, 2.2)
    _ =>
      if x < 4.5 * REC2020_BETA {
        x / 4.5
      } else {
        @math.pow((x + (REC2020_ALPHA - 1.0)) / REC2020_ALPHA, 1.0 / 0.45)
      }
  }
}

///|
// Trilinear interpolation, blue index fastest. The upper endpoint uses
// the last interval at fraction 1, keeping all eight vertices in range.
fn RgbTable::lookup(
  self : RgbTable,
  r : Double,
  g : Double,
  b : Double,
) -> (Double, Double, Double) {
  let n = self.divisions
  let scale = (n - 1).to_double()
  let r = self.encode(r) * scale
  let g = self.encode(g) * scale
  let b = self.encode(b) * scale
  let i = r.to_int().min(n - 2)
  let j = g.to_int().min(n - 2)
  let k = b.to_int().min(n - 2)
  let fr = r - i.to_double()
  let fg = g - j.to_double()
  let fb = b - k.to_double()
  let base = ((i * n + j) * n + k) * 3
  let grid = self.data
  fn plane(p : Int32) -> Double {
    let q = p + 3 * n
    let a = grid[p] + fb * (grid[p + 3] - grid[p])
    let b = grid[q] + fb * (grid[q + 3] - grid[q])
    a + fg * (b - a)
  }
  fn channel(p : Int32) -> Double {
    let a = plane(p)
    self.decode(a + fr * (plane(p + 3 * n * n) - a))
  }
  (channel(base), channel(base + 1), channel(base + 2))
}

///|
fn RgbTable::apply(
  self : RgbTable,
  r : Double,
  g : Double,
  b : Double,
  hdr : Bool,
) -> (Double, Double, Double) {
  let (r, g, b) = if self.to_table.is_empty() {
    (r, g, b)
  } else {
    matrix_rgb(self.to_table, r, g, b)
  }
  let (r, g, b) = if hdr {
    (hdr_encode(r), hdr_encode(g), hdr_encode(b))
  } else {
    (r, g, b)
  }
  let x = r.clamp(min=0.0, max=1.0)
  let y = g.clamp(min=0.0, max=1.0)
  let z = b.clamp(min=0.0, max=1.0)
  let (u, v, w) = self.lookup(x, y, z)
  // Restore the original excursion in table space, before HDR decoding.
  let (r, g, b) = if self.gamut_extension {
    (u + (r - x), v + (g - y), w + (b - z))
  } else {
    (u, v, w)
  }
  let (r, g, b) = if hdr {
    (hdr_decode(r), hdr_decode(g), hdr_decode(b))
  } else {
    (r, g, b)
  }
  if self.to_srgb.is_empty() {
    (r, g, b)
  } else {
    matrix_rgb(self.to_srgb, r, g, b)
  }
}

///|
// Weights follow names, with zero for unmatched masks. The background
// gets the remaining coverage, even if it precedes the named tables.
fn RgbTables::apply(
  self : RgbTables,
  r : Double,
  g : Double,
  b : Double,
  weights : FixedArray[Double],
  hdr : Bool,
) -> (Double, Double, Double) {
  let mut sum = 0.0
  for i in 0..<self.tables.length() {
    if i != self.background {
      sum += weights[i]
    }
  }
  let remaining = (1.0 - sum).max(0.0)
  // In a weighted sum an omitted background is the identity transform.
  let initial = if self.sequential {
    1.0
  } else if self.background == -1 {
    remaining
  } else {
    0.0
  }
  let mut x = initial * r
  let mut y = initial * g
  let mut z = initial * b
  for i, table in self.tables {
    let weight = if i == self.background { remaining } else { weights[i] }
    if weight == 0.0 {
      continue
    }
    if self.sequential {
      let (u, v, w) = table.apply(x, y, z, hdr)
      x += weight * (u - x)
      y += weight * (v - y)
      z += weight * (w - z)
    } else {
      let (u, v, w) = table.apply(r, g, b, hdr)
      x += weight * u
      y += weight * v
      z += weight * w
    }
  }
  if !self.sequential && sum > 1.0 {
    (x / sum, y / sum, z / sum)
  } else {
    (x, y, z)
  }
}
