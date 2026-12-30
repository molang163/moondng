// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// A sequential reader of uncropped, interleaved sensor rows. Retains the
/// source bytes and at most one row of compressed tiles in decoded form.
/// Globally interleaved fields require a complete raster for reordering.
pub struct RawRows {
  meta : Metadata
  priv image : RawImage
  priv file : DngFile
  priv external : Bool
  priv storage_order : Bool
  priv source : Bytes
  priv original : (Bytes, Storage)?
  priv mut band : SampleData
  priv mut top : Int32
  priv mut y : Int32
}

///|
/// Open the main image without allocating a full destination raster.
/// With file_size, supply only the prefix emitted by the DNG writer.
/// Main image blocks must follow in order. Fetch the bytes requested by
/// next_range and supply them to read, which validates the compressed data.
/// With storage_order, keep the row and column fields in their on-disk
/// order. This lets a streaming verifier process interleaved JPEG XL tiles.
/// With original, require an identical compressed layout, JPEG tables and
/// payload bytes. Read to the end to check every strip or tile.
pub fn read_rows(
  data : Bytes,
  file_size? : Int32,
  storage_order~ : Bool = false,
  original? : RawRows,
) -> RawRows raise DngError {
  if file_size is Some(n) && n <= data.length() {
    raise Invalid("missing main image after DNG prefix")
  }
  let (index, reserved) = TagIndex::open(data)
  let copied = original.map(r => r.file.main)
  let file = index.parse_image(reserved, file_size?, copied?)
  let image = file.main.header(data)
  let meta = image.meta
  if original is Some(src) {
    guard !src.external && src.meta.compression != 1 else {
      raise InvalidOption("expected a complete compressed original")
    }
    check_copy_layout(src.file, file)
  }
  if file_size is Some(_) &&
    original is None &&
    !storage_order &&
    (meta.row_interleave_factor != 1 || meta.column_interleave_factor != 1) {
    raise Unsupported("interleaved fields require the full image")
  }
  {
    meta,
    image,
    file,
    external: file_size is Some(_),
    storage_order,
    source: data,
    original: original.map(r => (r.source, r.image.layout)),
    band: image.data,
    top: 0,
    y: 0,
  }
}

///|
fn check_copy_layout(
  original : DngFile,
  result : DngFile,
) -> Unit raise DngError {
  let a = original.main.meta
  let b = result.main.meta
  let x = original.main.layout
  let y = result.main.layout
  guard a.compression == b.compression &&
    a.bits == b.bits &&
    a.sample_format == b.sample_format &&
    a.samples_per_pixel == b.samples_per_pixel &&
    a.width == b.width &&
    a.height == b.height &&
    a.little_endian == b.little_endian &&
    a.predictor == b.predictor &&
    a.planar_configuration == b.planar_configuration &&
    a.row_interleave_factor == b.row_interleave_factor &&
    a.column_interleave_factor == b.column_interleave_factor &&
    a.sub_tile_rows == b.sub_tile_rows &&
    a.sub_tile_cols == b.sub_tile_cols &&
    a.jxl_distance == b.jxl_distance &&
    x.tiled == y.tiled &&
    x.width == y.width &&
    x.height == y.height &&
    x.counts == y.counts else {
    raise Invalid("copied RAW layout changed")
  }
  if a.compression is (7 | 34892) {
    fn tables(dir : Ifd) -> BytesView? raise DngError {
      guard dir.entries.contains(347) else { return None }
      let (_, size, start) = dir.field(347, [7])
      Some(dir.file.data[start:start + size])
    }
    guard tables(original.raw) == tables(result.raw) else {
      raise Invalid("copied JPEGTables changed")
    }
  }
}

///|
/// Does the main image use a known lossy representation? With a complete
/// source this also inspects JPEG XL frames when JXLDistance is absent.
/// A false result cannot rule out quantization before Modular encoding.
pub fn RawRows::is_lossy(self : RawRows) -> Bool {
  let m = self.meta
  let layout = self.image.layout
  m.compression == 34892 ||
  layout.cfa_dct ||
  (
    m.compression == 52546 &&
    (layout.lossy_jxl || (m.jxl_distance is Some(d) && d > 0.0))
  )
}

///|
/// Decode a full image for rendering, including any selected semantic
/// masks. Reuse the open directories without advancing the row reader.
/// Reports completed and total main-image blocks. Requires the full source.
/// With share_single, a fresh reader can reuse a single compressed block
/// for subsequent scans and reads. Treat the returned samples as read-only.
pub fn RawRows::decode_image(
  self : RawRows,
  progress? : (Int32, Int32) -> Unit,
  share_single~ : Bool = false,
) -> RawImage raise DngError {
  guard !self.external else {
    raise InvalidOption("image decoding requires the full source")
  }
  let raw = self.file
    .with_masks()
    .header(self.source)
    .decode_all(self.source, progress?)
  // A verification reader must still compare the original compressed
  // bytes. A storage-order reader can require a different pixel order.
  if share_single &&
    self.y == 0 &&
    self.original is None &&
    !self.storage_order &&
    self.meta.compression != 1 &&
    self.image.layout.offsets.length() == 1 {
    self.band = raw.data
    self.image.data = raw.data
    self.image.samples = raw.samples
    self.image.sof3_overrange = raw.sof3_overrange
  }
  raw
}

///|
/// Visit the original rows once before reading them, for example to
/// measure the range of each plane. Treat each band as read-only.
/// A single compressed strip has to be decoded in full, so reuse it.
pub fn RawRows::scan(
  self : RawRows,
  visit : (Int32, SampleData) -> Unit raise DngError,
) -> Unit raise DngError {
  guard !self.external && self.y == 0 else {
    raise InvalidOption("scan requires a complete, unread DNG")
  }
  let m = self.meta
  if m.compression != 1 && self.image.layout.offsets.length() == 1 {
    let band = self.read(m.height)
    visit(0, band)
    self.band = band
  } else {
    while self.y < m.height {
      let row = self.y
      visit(row, self.read((m.height - row).min(256)))
    }
  }
  self.top = 0
  self.y = 0
}

///|
/// Digest the full-resolution transparency mask, if present, for tag 51111.
pub fn RawRows::mask_digest(self : RawRows) -> Bytes? raise DngError {
  for info in self.meta.auxiliary {
    if info.role is Transparency {
      let (dir, info) = self.file.select_image(Some(info.index))
      let mask = self.file.decode_layer(dir, info, [], [])
      let sum = RawDigest::new()
      sum.rows(
        mask.data,
        width=info.width,
        planes=info.samples_per_pixel,
        byte_codes=info.bits == 8,
      )
      return Some(sum.finish())
    }
  }
  None
}

///|
fn RawRows::block(
  self : RawRows,
  i : Int32,
  data : Bytes,
  base : Int32,
) -> DecodedBlock raise DngError {
  let layout = self.image.layout
  let off = layout.offsets[i] - base
  let bytes = data[off:off + layout.counts[i]]
  if self.original is Some((source, before)) {
    let start = before.offsets[i]
    guard bytes == source[start:start + before.counts[i]] else {
      raise Invalid("copied RAW block \{i} changed")
    }
  }
  if self.external {
    self.image.read_external_block(i, bytes)
  } else {
    self.image.read_block(i, bytes)
  }
}

///|
/// Check whether lossless output needs more bits than the TIFF declares.
/// This can decode every tile, including padding. A single decoded strip
/// can be reused for ordinary image-order reads. Requires the full source.
pub fn RawRows::has_overrange(self : RawRows) -> Bool raise DngError {
  guard !self.external else {
    raise InvalidOption("overrange check requires the full source")
  }
  let m = self.meta
  guard m.sample_format == 1 && m.bits < 16 else { return false }
  let wider = self.image.layout.wider_sof3 ||
    (m.jxl_bits is Some(depth) && depth > m.bits)
  // Same-depth LinearRaw SOF3 can retain highlights beyond the frame's
  // own precision. Its decoder already counted those codes.
  if !wider &&
    (m.first_sof3 is None || m.bayer != NoCFA || m.samples_per_pixel != 3) {
    return false
  }
  let limit = 1 << m.bits
  fn exceeds(data : SampleData, count : Int32) -> Bool {
    if count > 0 {
      return true
    }
    if wider && data is U16(codes) {
      for i in 0..<codes.length() {
        if codes[i].to_int() >= limit {
          return true
        }
      }
    }
    false
  }
  let blocks = self.image.layout.offsets.length()
  // decode_all restores image order and does not compare copied bytes.
  if blocks == 1 && self.original is None && !self.storage_order {
    if self.image.data.length() == 0 {
      self.band = self.image.decode_all(self.source).data
    }
    return exceeds(self.image.data, self.image.sof3_overrange)
  }
  for i in 0..<blocks {
    let block = self.block(i, self.source, 0)
    if exceeds(block.data, block.sof3_overrange) {
      return true
    }
  }
  false
}

///|
// A single sequential range cannot get at later planes without spanning
// the earlier ones. Global fields also need the entire raster to reorder.
fn RawRows::whole_image(self : RawRows) -> Bool {
  let m = self.meta
  (self.external && self.image.layout.block_planes != m.samples_per_pixel) ||
  (
    !self.storage_order &&
    (m.row_interleave_factor != 1 || m.column_interleave_factor != 1)
  )
}

///|
fn RawRows::load_band(
  self : RawRows,
  data : Bytes,
  base : Int32,
) -> Unit raise DngError {
  let image = self.image
  let m = self.meta
  let layout = image.layout
  if self.whole_image() {
    if self.original is Some(_) {
      for i in 0..<layout.counts.length() {
        image.put_block(i, self.block(i, data, base))
      }
      self.band = image.data
    } else {
      self.band = image.decode_all(self.source).data
    }
    return
  }
  let y = self.y
  let rows = layout.height.min(m.height - y)
  let first = y / layout.height * layout.across
  let planar = layout.block_planes != m.samples_per_pixel
  if !planar &&
    !image.grouped() &&
    layout.width == m.width &&
    layout.stored_rows(first, m.height) == rows {
    self.band = self.block(first, data, base).data
    self.top = y
    return
  }
  let pixels = SampleData::make(m, rows * m.width * m.samples_per_pixel)
  let target : BlockAssembly = {
    pixels,
    rows: [],
    columns: [],
    seen: [],
    jxl: None,
    remaining: 0,
    sof3_overrange: 0,
  }
  let groups = if planar { m.samples_per_pixel } else { 1 }
  for c in 0..<groups {
    for x in 0..<layout.across {
      let i = first + c * layout.blocks_per_plane + x
      image.place_block(
        i,
        self.block(i, data, base).data,
        target,
        layout.stored_rows(i, m.height),
        image.grouped(),
        origin=y,
      )
    }
  }
  self.band = pixels
  self.top = y
}

///|
fn RawRows::release_band(self : RawRows) -> Unit {
  // A full decode for interleaved fields or the precision check
  // also left the completed raster on the private image header.
  if self.image.data.length() > 0 {
    self.image.data = SampleData::make(self.meta, 0)
    self.image.samples = make_samples(0)
  }
  self.band = self.image.data
  self.top = self.y
}

///|
/// Return (file offset, byte count) for the next n rows of a prefix-only
/// reader. Already decoded rows can require an empty byte range.
pub fn RawRows::next_range(
  self : RawRows,
  n : Int32,
) -> (Int32, Int32) raise DngError {
  let m = self.meta
  guard self.external && n > 0 && n <= m.height - self.y else {
    raise InvalidOption("expected remaining rows of a prefix reader")
  }
  let layout = self.image.layout
  let top = self.y.max(
    self.top + self.band.length() / (m.width * m.samples_per_pixel),
  )
  if top >= self.y + n {
    return (0, 0)
  }
  if self.whole_image() {
    let last = layout.counts.length() - 1
    return (
      layout.offsets[0],
      layout.offsets[last] + layout.counts[last] - layout.offsets[0],
    )
  }
  let start = layout.offsets[top / layout.height * layout.across]
  let last = ((self.y + n - 1) / layout.height + 1) * layout.across - 1
  (start, layout.offsets[last] + layout.counts[last] - start)
}

///|
/// Return exactly the next n rows. The last call ends at ImageLength.
/// A tall uncompressed strip is read directly into the requested band.
/// A prefix-only reader requires the exact range from next_range(n).
/// For JPEG XL or lossy JPEG, pass a compressed digest from the first read
/// to hash physical blocks in order and any shared JPEG tables last.
pub fn RawRows::read(
  self : RawRows,
  n : Int32,
  chunk? : Bytes,
  block_digest? : RawDigest,
) -> SampleData raise DngError {
  let m = self.meta
  guard n > 0 && n <= m.height - self.y else {
    raise InvalidOption("row count outside remaining image")
  }
  let (data, base) = match chunk {
    Some(bytes) => {
      let (start, count) = self.next_range(n)
      guard bytes.length() == count else {
        raise Invalid("wrong DNG band length")
      }
      (bytes, start)
    }
    None => {
      guard !self.external else { raise InvalidOption("missing DNG band") }
      (self.source, 0)
    }
  }
  let pitch = m.width * m.samples_per_pixel
  let layout = self.image.layout
  if block_digest is Some(digest) {
    guard m.compression is (34892 | 52546) else {
      raise InvalidOption("expected lossy JPEG or JPEG XL blocks")
    }
    // A handoff inside a decoded tile row must not hash its blocks twice.
    let (first, limit) = if self.whole_image() ||
      layout.block_planes != m.samples_per_pixel {
      (0, if self.y == 0 { layout.counts.length() } else { 0 })
    } else {
      (
        (self.y + layout.height - 1) / layout.height * layout.across,
        (self.y + n + layout.height - 1) / layout.height * layout.across,
      )
    }
    for i in first..<limit {
      let offset = layout.offsets[i] - base
      digest.block(data[offset:offset + layout.counts[i]])
    }
    if self.y + n == m.height {
      self.file.digest_jpeg_tables(digest)
    }
  }
  let direct = m.compression == 1 &&
    !self.image.grouped() &&
    m.row_interleave_factor == 1 &&
    m.column_interleave_factor == 1 &&
    layout.block_planes == m.samples_per_pixel
  let end = self.y + n
  if !direct {
    if self.band.length() == 0 {
      self.load_band(data, base)
    }
    if self.y == self.top && self.band.length() == n * pitch {
      let band = self.band
      self.y = end
      self.release_band()
      return band
    }
  }
  let out = SampleData::make(m, n * pitch)
  while self.y < end {
    let dst = (n - (end - self.y)) * pitch
    if direct {
      let tiff = Tiff::{ data, le: m.little_endian, }
      let row = self.y % layout.height
      let take = (layout.height - row).min(end - self.y)
      let stride = layout.row_bytes(m.bits, layout.block_planes)
      for col in 0..<layout.across {
        let i = self.y / layout.height * layout.across + col
        let x = col * layout.width
        self.image.read_rows(
          i,
          tiff,
          layout.offsets[i] - base + row * stride,
          out,
          take,
          dest_offset=dst + x * m.samples_per_pixel,
          dest_pitch=pitch,
        )
      }
      self.y += take
    } else {
      if self.band.length() == 0 {
        self.load_band(data, base)
      }
      let pos = (self.y - self.top) * pitch
      let take = (end - self.y).min((self.band.length() - pos) / pitch)
      self.band.copy_to(out, pos, dst, take * pitch)
      self.y += take
      if pos + take * pitch == self.band.length() {
        self.release_band()
      }
    }
  }
  out
}
