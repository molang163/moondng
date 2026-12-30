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
  // Padding can invalidate a main mask or make a mismatched one appear valid.
  if bayer &&
    m.auxiliary.any(a => a.role is Transparency) &&
    (bayer_axis(m.width).1 != m.width || bayer_axis(m.height).1 != m.height) {
    raise @dng.Unsupported(
      "lossy JPEG XL cannot pad a Bayer RAW with a transparency mask",
    )
  }
}

///|
// Each of the four interleaved CFA planes must end on a tile boundary.
// TIFF tiles use multiples of 16 even when a plane fits in one tile.
fn bayer_axis(n : Int32) -> (Int32, Int32) {
  let half = ceil_div(n, 2)
  let side = ceil_div(tile_side(half, 256), 16) * 16
  (side, 2 * ceil_div(half, side) * side)
}

///|
fn Container::preserve_bounds(self : Container, m : @dng.Metadata) -> Unit {
  let raw = self.raw.fields
  // Never let an ignored rectangle become a black reference in the padding.
  if m.compatibility.issues.any(i => i.field == "MaskedAreas") {
    raw.remove(50830)
  }
  // Some readers otherwise use the padded dimensions as their default crop.
  let size = [m.active.width, m.active.height]
  if !raw.contains(50720) {
    raw[50720] = longs(self.le, size)
  } else if m.compatibility.issues.any(i => i.field == "DefaultCropSize") &&
    raw[50720] is Field(5, 2, values) {
    // A zero denominator defaults just that axis. Keep the other fraction exact.
    let out = @buffer.Buffer()
    for i, extent in size {
      let p = 8 * i
      if values[p + 4:p + 8] is [0, 0, 0, 0] {
        num(out, self.le, 4, extent.to_int64())
        num(out, self.le, 4, 1L)
      } else {
        out.write_bytesview(values[p:p + 8])
      }
    }
    raw[50720] = Field(5, 2, out.to_bytes()[:])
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
  let l = if m.bayer.is_bayer() {
    let (tw, width) = bayer_axis(m.width)
    let (th, height) = bayer_axis(m.height)
    guard width <= 100000 && height <= 100000 && width <= 256000000 / height else {
      raise @dng.Unsupported("padded Bayer image exceeds the DNG size limit")
    }
    if width != m.width || height != m.height {
      file.preserve_bounds(m)
    }
    // Keep the input stride and row count for push and the size comparison.
    let across = width / tw
    { ..layout, tw, th, across, blocks: across * (height / th), }
  } else {
    {
      ..layout,
      tw: ceil_div(layout.tw, 16) * 16,
      th: ceil_div(layout.th, 16) * 16,
    }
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
fn Lossy::configure(
  self : Lossy,
  file : Container,
  l : Layout,
) -> Unit raise @dng.DngError {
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
    let width = l.across * l.tw
    let height = l.blocks / l.across * l.th
    if width != l.width {
      raw[256] = longs(file.le, [width])
    }
    if height != l.height {
      raw[257] = longs(file.le, [height])
    }
    // Missing and all-zero ActiveArea both mean the entire input image.
    if self.active.width == l.width && self.active.height == l.height {
      raw[50829] = longs(file.le, [0, 0, l.height, l.width])
    }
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
  let half_height = l.blocks / l.across / 2 * l.th
  for row in 0..<rows {
    let y = enc.y
    let sy = if self.bayer { y / 2 + (y & 1) * half_height } else { y }
    // Repeat the last row of each phase right up to its own boundary.
    // For odd heights the shorter phase may need an entire extra tile.
    let end = if self.bayer && y + 2 >= l.height {
      if (y & 1) == 1 || l.height == 1 {
        2 * half_height
      } else {
        half_height
      }
    } else {
      sy + 1
    }
    for dest in sy..<end {
      self.store_row(enc, src, row, dest, chunks)
    }
    enc.y += 1
  }
}

///|
// Project the active rectangle onto this tile of one Bayer phase. A phase
// ending on an active sample repeats it through the padding, with no edge.
fn Lossy::active_tile(
  self : Lossy,
  l : Layout,
  col : Int32,
  row : Int32,
) -> (Int32, Int32, Int32, Int32)? {
  let a = self.active
  guard self.bayer && (a.width < l.width || a.height < l.height) else {
    return None
  }
  fn axis(
    index : Int32,
    tiles : Int32,
    size : Int32,
    start : Int32,
    length : Int32,
    extent : Int32,
  ) -> (Int32, Int32) {
    // Count phase samples strictly before each endpoint.
    let half = tiles / 2
    let bias = 1 - index / half
    let offset = index % half * size
    let lo = (start + bias) / 2
    let hi = (start + length + bias) / 2
    guard lo < hi else { return (0, 0) }
    let end = if hi == (extent + bias) / 2 { size } else { hi - offset }
    ((lo - offset).max(0), end.min(size))
  }
  let (x0, x1) = axis(col, l.across, l.tw, a.x, a.width, l.width)
  let (y0, y1) = axis(row, l.blocks / l.across, l.th, a.y, a.height, l.height)
  if x0 >= x1 || y0 >= y1 || (x1 - x0 == l.tw && y1 - y0 == l.th) {
    None
  } else {
    Some((x0, y0, x1, y1))
  }
}

///|
fn Lossy::store_row(
  self : Lossy,
  enc : Encoder,
  src : @dng.Samples,
  row : Int32,
  sy : Int32,
  chunks : Array[Bytes],
) -> Unit raise @dng.DngError {
  let l = enc.l
  let stride = l.tw * l.planes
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
  let phase_y = ((enc.y - self.active.y) & 1) * 2
  for j, tile in band.tiles {
    let mut out = sy % l.th * stride
    let (start, step, last) = if self.bayer {
      let half = l.across / 2
      let phase = j / half
      let edge = l.width - 1
      (j % half * l.tw * 2 + phase, 2, (edge - ((edge - phase) & 1)).max(0))
    } else {
      (j * l.tw, 1, l.width - 1)
    }
    for col in 0..<l.tw {
      let x = (start + col * step).min(last)
      let i = (row * l.width + x) * l.planes
      let cell = (phase_y + ((x - self.active.x) & 1)) * l.planes
      for c in 0..<l.planes {
        tile[out] = self.tables[cell + c][src[i + c].to_int()]
        out += 1
      }
    }
  }
  band.received += 1
  let height = if self.bayer { l.th } else { l.th.min(l.height - id * l.th) }
  if band.received == height {
    self.bands.remove(id)
    self.deferred[id] = band.tiles.mapi((col, tile) => {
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
        active?=self.active_tile(l, col, id),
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
