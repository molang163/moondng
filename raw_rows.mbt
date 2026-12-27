// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// A sequential reader of uncropped, interleaved sensor rows. Retains the
/// source bytes and at most one row of compressed tiles in decoded form.
/// Globally interleaved fields require a complete raster for reordering.
pub struct RawRows {
  meta : Metadata
  priv image : RawImage
  priv source : Bytes
  priv mut band : SampleData
  priv mut top : Int32
  priv mut y : Int32
}

///|
/// Open the main image without allocating a full destination raster.
pub fn read_rows(data : Bytes) -> RawRows raise DngError {
  let image = parse_dng(data).header(data)
  { meta: image.meta, image, source: data, band: image.data, top: 0, y: 0, }
}

///|
fn RawRows::load_band(self : RawRows) -> Unit raise DngError {
  let image = self.image
  let m = self.meta
  let layout = image.layout
  if m.row_interleave_factor != 1 || m.column_interleave_factor != 1 {
    self.band = image.decode_all(self.source).data
    return
  }
  let y = self.y
  let rows = layout.height.min(m.height - y)
  let first = y / layout.height * layout.across
  let planar = layout.block_planes != m.samples_per_pixel
  self.top = y
  fn get(i : Int32) -> SampleData raise DngError {
    let off = layout.offsets[i]
    image.read_block(i, self.source[off:off + layout.counts[i]]).data
  }
  if !planar &&
    !image.grouped() &&
    layout.width == m.width &&
    layout.stored_rows(first, m.height) == rows {
    self.band = get(first)
    return
  }
  let pixels = SampleData::make(m, rows * m.width * m.samples_per_pixel)
  let target : BlockAssembly = {
    pixels,
    rows: [],
    columns: [],
    seen: [],
    remaining: 0,
    sof3_overrange: 0,
  }
  let groups = if planar { m.samples_per_pixel } else { 1 }
  for c in 0..<groups {
    for x in 0..<layout.across {
      let i = first + c * layout.blocks_per_plane + x
      image.place_block(
        i,
        get(i),
        target,
        layout.stored_rows(i, m.height),
        image.grouped(),
        origin=y,
      )
    }
  }
  self.band = pixels
}

///|
/// Return exactly the next n rows. The last call ends at ImageLength.
/// A tall uncompressed strip is read directly into the requested band.
pub fn RawRows::read(self : RawRows, n : Int32) -> SampleData raise DngError {
  let m = self.meta
  guard n > 0 && n <= m.height - self.y else {
    raise InvalidOption("row count outside remaining image")
  }
  let pitch = m.width * m.samples_per_pixel
  let out = SampleData::make(m, n * pitch)
  let layout = self.image.layout
  let direct = m.compression == 1 &&
    !self.image.grouped() &&
    m.row_interleave_factor == 1 &&
    m.column_interleave_factor == 1 &&
    layout.block_planes == m.samples_per_pixel
  let end = self.y + n
  while self.y < end {
    let dst = (n - (end - self.y)) * pitch
    if direct {
      let tiff = Tiff::{ data: self.source, le: m.little_endian, }
      let row = self.y % layout.height
      let take = (layout.height - row).min(end - self.y)
      let stride = layout.row_bytes(m.bits, layout.block_planes)
      for col in 0..<layout.across {
        let i = self.y / layout.height * layout.across + col
        let x = col * layout.width
        tiff.read_rows(
          layout.offsets[i] + row * stride,
          m.bits,
          stride,
          out,
          dst + x * m.samples_per_pixel,
          pitch,
          (m.width - x).min(layout.width) * m.samples_per_pixel,
          take,
        )
      }
      self.y += take
    } else {
      if self.y == self.top + self.band.length() / pitch {
        self.load_band()
      }
      let pos = (self.y - self.top) * pitch
      let take = (end - self.y).min((self.band.length() - pos) / pitch)
      self.band.copy_to(out, pos, dst, take * pitch)
      self.y += take
    }
  }
  out
}
