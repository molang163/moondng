// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
priv struct LossyBand {
  tiles : Array[FixedArray[UInt16]]
  mut received : Int32
}

///|
priv struct Lossy {
  distance : Double
  alternative : LosslessOption?
  bayer : Bool
  active : @dng.Rect
  tables : Array[FixedArray[UInt16]]
  ranges : Array[(Int32, Int32)]
  span : Double
  bands : Map[Int32, LossyBand]
  deferred : Map[Int32, Array[Bytes]]
}

///|
/// Distance selected for a new lossy JPEG XL encode, if requested.
pub fn Encoder::lossy_distance(self : Encoder) -> Double? {
  self.lossy.map(plan => plan.distance)
}

///|
fn validate_lossy(
  m : @dng.Metadata,
  distance : Double,
) -> Unit raise @dng.DngError {
  guard distance.is_finite() && distance >= 0.1 && distance <= 3.0 else {
    raise @dng.InvalidOption("lossy JPEG XL distance must be in [0.1, 3]")
  }
  let bayer = m.bayer.is_bayer()
  guard m.sample_format == 1 &&
    m.bits >= 8 &&
    m.bits <= 16 &&
    (
      (bayer && m.samples_per_pixel == 1 && m.cfa_repeat_dim == [2, 2]) ||
      (m.bayer is NoCFA && m.samples_per_pixel is (1 | 3))
    ) else {
    raise @dng.Unsupported("lossy JPEG XL needs 8–16 bit Bayer or linear RAW")
  }
  guard m.opcode_lists[0].is_empty() &&
    m.black_repeat_dim[0] <= 2 &&
    m.black_repeat_dim[1] <= 2 &&
    m.black_delta_h.is_empty() &&
    m.black_delta_v.is_empty() else {
    raise @dng.Unsupported(
      "lossy JPEG XL needs a simple black pattern and no OpcodeList1",
    )
  }
}

///|
fn start_lossy(
  file : Container,
  reader : @dng.RawRows,
  distance : Double,
  alternative : LosslessOption?,
  rows~ : (Int32) -> Unit,
) -> Encoder raise @dng.DngError {
  let m = reader.meta
  let layout = sensor_layout(m, Unsigned(16), LosslessJPEGXL, false)
  // Even a single short tile must contain whole 8x8 transform blocks.
  let l = {
    ..layout,
    tw: ceil_div(layout.tw, 16) * 16,
    th: ceil_div(layout.th, 16) * 16,
  }
  let tables = linear_tables(m, file)
  let ranges = compand(reader, tables, rows~)
  let mut total = 0
  for range in ranges {
    total += range.1 - range.0
  }
  let plan = Lossy::{
    distance,
    alternative,
    bayer: m.bayer.is_bayer(),
    active: m.active,
    tables,
    ranges,
    span: total.to_double() / (65535.0 * ranges.length().to_double()),
    bands: Map([]),
    deferred: Map([]),
  }
  start(file, l, Some(m), lossy=plan)
}

///|
fn Lossy::configure(self : Lossy, file : Container) -> Unit raise @dng.DngError {
  let root = file.dirs[0].fields
  let raw = file.raw.fields
  // The old raw identifier, signed manifest and image statistics expire.
  for tag in [50781, 52545, 52550] {
    root.remove(tag)
    raw.remove(tag)
  }
  for tag in [50712, 50713, 50714, 50715, 50716] {
    raw.remove(tag)
  }
  raw[50717] = longs(file.le, Array::make(self.ranges.length(), 65535))
  if self.bayer {
    raw[50975] = longs(file.le, [2])
    raw[52547] = longs(file.le, [2])
  }
  let hint = @buffer.Buffer()
  if file.le {
    hint.write_float_le(Float::from_double(self.distance))
  } else {
    hint.write_float_be(Float::from_double(self.distance))
  }
  raw[52553] = Field(11, 1, hint.to_bytes()[:])
  raw[51009] = restore_curve(self.active, self.ranges, raw.get(51009))
}

///|
// Split the four CFA phases using Row/ColumnInterleaveFactor=2. Even
// rows arrive alongside odd rows, so queue finished lower-half bands in
// compressed form until the earlier file offsets can be emitted.
fn Lossy::push(
  self : Lossy,
  enc : Encoder,
  src : @dng.Samples,
  rows : Int32,
  chunks : Array[Bytes],
) -> Unit raise @dng.DngError {
  let l = enc.l
  if self.alternative is Some(option) && option.jpeg is Some(jpeg) {
    option.minimum += jpeg.min_bytes(src, rows)
  }
  let stride = l.tw * l.planes
  let half = ceil_div(l.width, 2)
  for row in 0..<rows {
    let y = enc.y
    let sy = if self.bayer {
      y / 2 + (y & 1) * ceil_div(l.height, 2)
    } else {
      y
    }
    let id = sy / l.th
    let band = match self.bands.get(id) {
      Some(band) => band
      None => {
        let band = LossyBand::{
          tiles: Array::makei(l.across, _ => {
            FixedArray::make(stride * l.th, (0).to_uint16())
          }),
          received: 0,
        }
        self.bands[id] = band
        band
      }
    }
    let phase_y = ((y - self.active.y) & 1) * 2
    for j, tile in band.tiles {
      let mut out = sy % l.th * stride
      for col in 0..<l.tw {
        let sx = (j * l.tw + col).min(l.width - 1)
        let x = if !self.bayer {
          sx
        } else if sx < half {
          sx * 2
        } else {
          (sx - half) * 2 + 1
        }
        let i = (row * l.width + x) * l.planes
        let cell = (phase_y + ((x - self.active.x) & 1)) * l.planes
        for c in 0..<l.planes {
          tile[out] = self.tables[cell + c][src[i + c].to_int()]
          out += 1
        }
      }
    }
    enc.y += 1
    band.received += 1
    let height = l.th.min(l.height - id * l.th)
    if band.received == height {
      self.bands.remove(id)
      self.deferred[id] = band.tiles.map(tile => {
        for r in height..<l.th {
          tile.blit_to(
            tile,
            src_offset=(height - 1) * stride,
            dst_offset=r * stride,
            len=stride,
          )
        }
        @jxl_encode.encode_lossy(
          tile,
          l.tw,
          l.th,
          l.planes,
          self.distance,
          span=self.span,
        )
      })
      while self.deferred.get(enc.sizes.length() / l.across) is Some(blocks) {
        self.deferred.remove(enc.sizes.length() / l.across)
        for block in blocks {
          enc.digest.block(block)
          enc.emit(chunks, block)
        }
      }
    }
  }
}
