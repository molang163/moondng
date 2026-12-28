// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// DNG 1.7.1 pp. 75–81. Keep file order, including the optional background
// table, since a sequential composite can place it before any other table.
priv struct RgbTables {
  names : Array[String]
  sequential : Bool
  shared_grid : Bool
  background : Int32
  tables : Array[RgbTable]
}

///|
priv struct RgbTable {
  divisions : Int32
  gamma : Int32
  gamut_extension : Bool
  to_table : RgbMatrix?
  to_srgb : RgbMatrix?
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
  let tables : Array[RgbTable] = []
  let mut background = -1
  let mut first_primaries = -1
  let mut shared_grid = composite == 0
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
    if i == 0 {
      first_primaries = primaries
    } else if primaries != first_primaries ||
      divisions != tables[0].divisions ||
      gamma != tables[0].gamma {
      shared_grid = false
    }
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
      to_srgb: if primaries == 0 {
        None
      } else {
        Some(RgbMatrix::new(to_srgb))
      },
      to_table: if primaries == 0 {
        None
      } else {
        Some(RgbMatrix::new(to_table))
      },
      data,
    })
  }
  guard pos == end else { raise Invalid("unexpected trailing RGBTables data") }
  Some({ names, sequential: composite == 1, shared_grid, background, tables, })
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
// Weighted tables in the same color space and grid can share all
// addressing and encoding, including the unclipped gamut excursion.
#valtype
priv struct GridPosition(Int32, Double, Double, Double, RGB)

///|
fn RgbTable::position(
  self : RgbTable,
  r : Double,
  g : Double,
  b : Double,
  hdr : Bool,
  quick : Bool,
) -> GridPosition {
  let RGB(r, g, b) = if self.to_table is Some(m) {
    m.apply(r, g, b)
  } else {
    RGB(r, g, b)
  }
  let RGB(r, g, b) = if hdr {
    RGB(hdr_encode(r), hdr_encode(g), hdr_encode(b))
  } else {
    RGB(r, g, b)
  }
  let x = r.clamp(min=0.0, max=1.0)
  let y = g.clamp(min=0.0, max=1.0)
  let z = b.clamp(min=0.0, max=1.0)
  let excursion = RGB(r - x, g - y, b - z)
  let n = self.divisions
  let scale = (n - 1).to_double()
  let RGB(r, g, b) = if quick {
    RGB(encode22.value(x), encode22.value(y), encode22.value(z))
  } else {
    RGB(self.encode(x), self.encode(y), self.encode(z))
  }
  let r = r * scale
  let g = g * scale
  let b = b * scale
  // Keep both vertices in range even when the fraction is one.
  let i = r.to_int().min(n - 2)
  let j = g.to_int().min(n - 2)
  let k = b.to_int().min(n - 2)
  let base = ((i * n + j) * n + k) * 3
  GridPosition(
    base,
    r - i.to_double(),
    g - j.to_double(),
    b - k.to_double(),
    excursion,
  )
}

///|
fn RgbTable::lookup(
  self : RgbTable,
  point : GridPosition,
  hdr : Bool,
  quick : Bool,
) -> RGB {
  let GridPosition(base, fr, fg, fb, RGB(dr, dg, db)) = point
  let n = self.divisions
  // Keep the eight corner loads scalar. Constructing an RGB for each
  // vertex and edge here creates short-lived objects on Wasm GC.
  let grid = self.data
  fn plane(p : Int32) -> Double {
    let q = p + 3 * n
    let a = grid[p] + fb * (grid[p + 3] - grid[p])
    let b = grid[q] + fb * (grid[q + 3] - grid[q])
    a + fg * (b - a)
  }
  fn channel(p : Int32) -> Double {
    let a = plane(p)
    a + fr * (plane(p + 3 * n * n) - a)
  }
  let x = channel(base)
  let y = channel(base + 1)
  let z = channel(base + 2)
  let RGB(u, v, w) = if quick {
    RGB(decode22.value(x), decode22.value(y), decode22.value(z))
  } else {
    RGB(self.decode(x), self.decode(y), self.decode(z))
  }
  // Restore the original excursion in table space, before HDR decoding.
  let RGB(r, g, b) = if self.gamut_extension {
    RGB(u + dr, v + dg, w + db)
  } else {
    RGB(u, v, w)
  }
  let RGB(r, g, b) = if hdr {
    RGB(hdr_decode(r), hdr_decode(g), hdr_decode(b))
  } else {
    RGB(r, g, b)
  }
  if self.to_srgb is Some(m) {
    m.apply(r, g, b)
  } else {
    RGB(r, g, b)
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
  quick~ : Bool = false,
) -> RGB {
  let mut sum = 0.0
  for i in 0..<self.tables.length() {
    if i != self.background {
      sum += weights[i]
    }
  }
  if self.background == -1 && sum == 0.0 {
    return RGB(r, g, b)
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
  let shared = if self.shared_grid {
    self.tables[0].position(r, g, b, hdr, quick)
  } else {
    GridPosition(0, 0.0, 0.0, 0.0, RGB(0.0, 0.0, 0.0))
  }
  let mut x = initial * r
  let mut y = initial * g
  let mut z = initial * b
  for i, table in self.tables {
    let weight = if i == self.background { remaining } else { weights[i] }
    if weight == 0.0 {
      continue
    }
    let position = if self.shared_grid {
      shared
    } else if self.sequential {
      table.position(x, y, z, hdr, false)
    } else {
      table.position(r, g, b, hdr, false)
    }
    let RGB(u, v, w) = table.lookup(position, hdr, quick)
    if self.sequential {
      x += weight * (u - x)
      y += weight * (v - y)
      z += weight * (w - z)
    } else {
      x += weight * u
      y += weight * v
      z += weight * w
    }
  }
  if !self.sequential && sum > 1.0 {
    RGB(x / sum, y / sum, z / sum)
  } else {
    RGB(x, y, z)
  }
}
