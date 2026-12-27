// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// All decoded main-image samples, including optically masked margins.
/// A pixel starts at (y * meta.width + x) * meta.samples_per_pixel.
/// For LinearRaw the consecutive channels are in camera order.
/// Lossy JPEG and JPEG XL codes are reconstructed from the compressed main image.
/// Samples have not been normalized or white balanced.
pub struct RawImage {
  meta : Metadata
  mut data : SampleData
  // Compatibility view of U16 data. Empty for U32 and F32.
  mut samples : Samples
  // Positive over-precision LinearRaw codes, including coded tile padding.
  mut sof3_overrange : Int32
  priv layout : Storage
  priv legacy : Bool
  priv mut pending : BlockAssembly?
  priv lens : Lens
  priv profiles : Array[CameraProfile]
  priv icc : EmbeddedIcc
  priv masks : Array[SemanticMask]
  priv table : Samples
}

///|
/// Read one decoded code in uncropped coordinates, including masked margins.
/// For a multi-sample CFA each plane records the same filter color.
/// Returns None for a coordinate or plane outside this image or for
/// wide/float storage. Use value_at for all input formats.
pub fn RawImage::sample_at(
  self : RawImage,
  x : Int32,
  y : Int32,
  plane~ : Int32 = 0,
) -> UInt16? {
  guard self.data is U16(a) else { return None }
  guard self.sample_index(x, y, plane) is Some(i) else { return None }
  Some(a[i])
}

///|
/// Read an unscaled sample as Double at an uncropped sensor coordinate.
/// Outside the image or its channel range this returns None.
pub fn RawImage::value_at(
  self : RawImage,
  x : Int32,
  y : Int32,
  plane~ : Int32 = 0,
) -> Double? {
  guard self.sample_index(x, y, plane) is Some(i) else { return None }
  Some(self.data[i])
}

///|
fn RawImage::sample_index(
  self : RawImage,
  x : Int32,
  y : Int32,
  plane : Int32,
) -> Int32? {
  let m = self.meta
  guard x >= 0 &&
    x < m.width &&
    y >= 0 &&
    y < m.height &&
    plane >= 0 &&
    plane < m.samples_per_pixel else {
    return None
  }
  let i = (y * m.width + x) * m.samples_per_pixel + plane
  if i < self.data.length() {
    Some(i)
  } else {
    None
  }
}

///|
// TIFF rows start on byte boundaries. For a packed sample DNG requires
// high bits first, even when the TIFF header is little-endian.
fn Tiff::unpack_row(
  self : Tiff,
  start : Int32,
  bits : Int32,
  samples : Samples,
  dest : Int32,
  width : Int32,
) -> Unit {
  match bits {
    16 => {
      let data = self.data
      if self.le {
        for x in 0..<width {
          let i = start + 2 * x
          samples[dest + x] = (data[i].to_int() | (data[i + 1].to_int() << 8)).to_uint16()
        }
      } else {
        for x in 0..<width {
          let i = start + 2 * x
          samples[dest + x] = ((data[i].to_int() << 8) | data[i + 1].to_int()).to_uint16()
        }
      }
    }
    8 =>
      for x in 0..<width {
        samples[dest + x] = self.data[start + x].to_uint16()
      }
    _ => {
      let mask = (1 << bits) - 1
      let mut pos = start
      let mut buffer = 0
      let mut available = 0
      for x in 0..<width {
        while available < bits {
          buffer = (buffer << 8) | self.data[pos].to_int()
          pos += 1
          available += 8
        }
        available -= bits
        samples[dest + x] = ((buffer >> available) & mask).to_uint16()
      }
    }
  }
}

///|
/// One strip or tile in TIFF logical order, with its original file range.
/// A separate plane has its own indices. The last strip can be shorter.
pub struct RawBlock {
  index : Int32
  offset : Int64
  length : Int32
}

///|
/// The decoded block in storage order, including space for tile padding.
/// Keep both fields when transferring a result between workers.
pub(all) struct DecodedBlock {
  data : SampleData
  sof3_overrange : Int32
}

///|
// Allocated only on the receiving side. Do not expose missing blocks as
// black pixels to callers of sample_at, to_le_bytes or develop.
priv struct BlockAssembly {
  pixels : SampleData
  rows : FixedArray[Int32]
  columns : FixedArray[Int32]
  seen : FixedArray[Bool]
  mut remaining : Int32
  mut sof3_overrange : Int32
}

///|
/// Parse a complete DNG, including block ranges, codec headers, lookup
/// tables and any required masks, without decoding the main image.
/// data and samples remain empty until every block has been supplied.
/// The original file can be released after this call.
pub fn decode_header(data : Bytes) -> RawImage raise DngError {
  parse_dng(data, decode_masks=true).header(data)
}

///|
/// Decode CFA or LinearRaw strips or tiles at their stored precision. Lossy JPEG
/// returns reconstructed 8-bit RGB codes before OpcodeList2 corrections.
pub fn decode(data : Bytes) -> RawImage raise DngError {
  decode_header(data).decode_all(data)
}

///|
fn Parsed::decode_image(
  parsed : Parsed,
  data : Bytes,
) -> RawImage raise DngError {
  parsed.header(data).decode_all(data)
}

///|
fn Parsed::header(parsed : Parsed, data : Bytes) -> RawImage {
  let table = make_samples(parsed.meta.linearization_entries)
  let file = Tiff::{ data, le: parsed.meta.little_endian, }
  for i in 0..<table.length() {
    table[i] = file.short(parsed.table_offset + 2 * i).to_uint16()
  }
  parsed.empty_image(table)
}

///|
fn Parsed::empty_image(parsed : Parsed, table : Samples) -> RawImage {
  {
    meta: parsed.meta,
    data: SampleData::make(parsed.meta, 0),
    samples: make_samples(0),
    sof3_overrange: 0,
    layout: parsed.layout,
    legacy: parsed.legacy,
    pending: None,
    lens: parsed.lens,
    profiles: parsed.profiles,
    icc: parsed.icc,
    masks: parsed.masks,
    table,
  }
}

///|
// Auxiliary planes and digest checks need only the stored pixels. A
// preview may live in a different buffer from the main linearization table.
fn Parsed::unpack(parsed : Parsed, data : Bytes) -> SampleData raise DngError {
  parsed.empty_image(make_samples(0)).decode_all(data).data
}

///|
/// List the byte ranges to fetch. In a sparse BigTIFF these still refer
/// to the source file, not the compact buffer used by decode_at.
pub fn RawImage::blocks(self : RawImage) -> Array[RawBlock] {
  let layout = self.layout
  Array::makei(layout.offsets.length(), i => {
    let offset = if layout.source_offsets.is_empty() {
      layout.offsets[i].to_int64()
    } else {
      layout.source_offsets[i].reinterpret_as_int64()
    }
    { index: i, offset, length: layout.counts[i], }
  })
}

///|
/// Decode exactly one file range from blocks(). Reads no other block and
/// does not change this image. Each worker can use its own decode_header.
pub fn RawImage::decode_block(
  self : RawImage,
  index : Int32,
  bytes : Bytes,
) -> DecodedBlock raise DngError {
  let layout = self.layout
  guard index >= 0 && index < layout.counts.length() else {
    raise InvalidOption("block index out of range")
  }
  guard bytes.length() == layout.counts[index] else {
    raise Invalid("wrong byte count for block \{index}")
  }
  // A caller-supplied slice can differ from the bytes checked by header().
  // In particular, check every JPEG XL frame before allocating its grids.
  let m = self.meta
  if m.compression == 52546 {
    let depth = check_jxl(
      bytes[:],
      layout.width,
      layout.stored_rows(index, m.height),
      m.bits,
      layout.block_planes,
      sample_format=m.sample_format,
    )
    guard m.jxl_bits == Some(depth) else {
      raise Invalid("inconsistent JPEG XL precision between blocks")
    }
  } else if m.compression == 8 {
    check_deflate(bytes[:])
  }
  self.read_block(index, bytes[:])
}

///|
// Reuse the checked slices of the original buffer without copying them.
fn RawImage::decode_all(
  self : RawImage,
  data : Bytes,
) -> RawImage raise DngError {
  let padded = Ref(false)
  let mut scratch : Samples? = None
  for i, offset in self.layout.offsets {
    let block = self.read_block(
      i,
      data[offset:offset + self.layout.counts[i]],
      padded~,
      scratch?,
      issues=self.meta.compatibility.issues,
    )
    self.put_block(i, block)
    // For a multiblock image put_block has copied the tile by this point.
    // Only the private sequential decoder can recycle its storage.
    if self.meta.compression == 52546 && block.data is U16(buf) {
      scratch = Some(buf)
    }
  }
  if padded.val {
    self.layout.note_padding(self.meta.compatibility.issues)
  }
  self
}

///|
fn Storage::note_padding(
  self : Storage,
  issues : Array[CompatibilityIssue],
) -> Unit {
  let field = if self.tiled { "TileByteCounts" } else { "StripByteCounts" }
  if !issues.any(note => note.field == field) {
    issues.push({
      field,
      message: "ignored trailing bytes after complete image data",
    })
  }
}

///|
// DNG 1.7.1, pp. 56, 97. The stored axis is the concatenation of fields:
// for length 5 and factor 2, stored positions map to 0, 2, 4, 1, 3.
// The order spans the full image, even when a field crosses a tile edge.
fn field_order(length : Int32, factor : Int32) -> FixedArray[Int32] {
  if factor == 1 {
    return []
  }
  let order = FixedArray::make(length, 0)
  let mut i = 0
  for field in 0..<factor {
    for p = field; p < length; p = p + factor {
      order[i] = p
      i += 1
    }
  }
  order
}

///|
// A non-finite code is invalid only inside the raster. TIFF 6.0 p. 66
// permits arbitrary padding. Invert the sub-tile order of place_block
// only on this exceptional path, including truncated groups on both axes.
#inline
fn RawImage::block_float(
  self : RawImage,
  index : Int32,
  pos : Int32,
  v : Float,
) -> Float raise DngError {
  if v.is_finite() {
    return v
  }
  let layout = self.layout
  if layout.tiled {
    let used = self.block_rect(index)
    let pixel = pos / layout.block_planes
    let sy = self.meta.sub_tile_rows
    let sx = self.meta.sub_tile_cols
    let top = pixel / layout.width / sy * sy
    let h = sy.min(layout.height - top)
    let band = pixel - top * layout.width
    let left = band / h / sx * sx
    let w = sx.min(layout.width - left)
    let within = band - left * h
    if top + within / w >= used.height || left + within % w >= used.width {
      return 0.0
    }
  }
  raise Invalid("non-finite floating sample")
}

///|
fn RawImage::read_rows(
  self : RawImage,
  index : Int32,
  file : Tiff,
  start : Int32,
  output : SampleData,
  rows : Int32,
) -> Unit raise DngError {
  let bits = self.meta.bits
  let planes = self.layout.block_planes
  let stride = self.layout.row_bytes(bits, planes)
  let pitch = self.layout.width * planes
  // Grouped blocks need their full storage order for the scatter below.
  let (samples, height) = if self.grouped() || self.meta.compression == 8 {
    (pitch, rows)
  } else {
    let used = self.block_rect(index)
    (used.width * planes, used.height)
  }
  for y in 0..<height {
    let pos = start + y * stride
    let dest = y * pitch
    match output {
      U16(a) => file.unpack_row(pos, bits, a, dest, samples)
      U32(a) => file.unpack_unsigned(pos, bits, a, dest, samples)
      F32(a) => {
        let step = bits / 8
        for x in 0..<samples {
          let code = file.float_code(pos + x * step, bits)
          a[dest + x] = self.block_float(
            index,
            dest + x,
            expand_float(code, bits),
          )
        }
      }
    }
  }
}

///|
// Coordinates in the stored fields, before undoing global interleaving.
fn RawImage::block_rect(self : RawImage, i : Int32) -> Rect {
  let layout = self.layout
  let index = i % layout.blocks_per_plane
  let x = index % layout.across * layout.width
  let y = index / layout.across * layout.height
  {
    x,
    y,
    width: layout.width.min(self.meta.width - x),
    height: layout.height.min(self.meta.height - y),
  }
}

///|
fn RawImage::grouped(self : RawImage) -> Bool {
  self.meta.sub_tile_rows > 1 && self.meta.sub_tile_cols < self.layout.width
}

///|
fn RawImage::read_block(
  self : RawImage,
  i : Int32,
  bytes : BytesView,
  padded? : Ref[Bool],
  scratch? : Samples,
  issues? : Array[CompatibilityIssue],
) -> DecodedBlock raise DngError {
  let meta = self.meta
  let layout = self.layout
  let rows = layout.stored_rows(i, meta.height)
  let planes = layout.block_planes
  let rgb_overrange = Ref(0)
  let offset = bytes.start_offset()
  let count = bytes.length()
  let (w, lines) = layout.jpeg_size(i, rows)
  let block : SampleData = match meta.compression {
    1 => {
      let block = SampleData::make(meta, w * rows * planes)
      let file = Tiff::{ data: bytes.data(), le: meta.little_endian, }
      self.read_rows(i, file, offset, block, rows)
      block
    }
    8 => self.decode_deflate(i, bytes, rows, padded?)
    52546 =>
      if meta.sample_format == 3 {
        F32(decode_jxl_float(bytes, w, rows, planes))
      } else {
        U16(decode_jxl(bytes, w, rows, meta.bits, planes, scratch?))
      }
    7 | 34892 if layout.baseline_preview ||
      layout.cfa_dct ||
      meta.compression == 34892 =>
      U16(
        decode_dct(
          bytes.data(),
          offset,
          count,
          w,
          lines,
          planes~,
          cosited=layout.chroma is Some({ cosited: true, .. }),
          sector=layout.sector(i),
          preview=layout.baseline_preview,
          cfa_dct=layout.cfa_dct,
          shared?=layout.jpeg_tables,
        ),
      )
    _ =>
      U16(
        decode_sof3(
          bytes.data(),
          offset,
          count,
          w,
          lines,
          meta.bits,
          self.legacy,
          planes~,
          sector=layout.sector(i),
          shared?=layout.jpeg_tables,
          chroma?=layout.chroma,
          issues?,
          rgb_overrange?=if layout.chroma is None &&
            meta.bayer == NoCFA &&
            meta.samples_per_pixel == 3 {
            Some(rgb_overrange)
          } else {
            None
          },
        ),
      )
  }
  let data = if (w != layout.width || lines != rows) &&
    layout.chroma is Some(k) &&
    block is U16(samples) {
    U16(k.expand(samples, w, lines, layout.width, rows))
  } else {
    block
  }
  { data, sof3_overrange: rgb_overrange.val, }
}

///|
/// Supply each index once on a single receiving image, in any order.
/// The last call publishes the complete raster. An unpadded single block
/// may become the image buffer itself, so do not mutate it after transfer.
pub fn RawImage::put_block(
  self : RawImage,
  index : Int32,
  block : DecodedBlock,
) -> Unit raise DngError {
  let layout = self.layout
  let meta = self.meta
  let count = layout.counts.length()
  guard index >= 0 && index < count else {
    raise InvalidOption("block index out of range")
  }
  guard self.data.length() == 0 else {
    raise InvalidOption("image already complete")
  }
  let stored = layout.stored_rows(index, meta.height)
  let size = layout.width * stored * layout.block_planes
  guard block.data.length() == size else {
    raise InvalidOption("wrong number of samples for block")
  }
  match (self.data, block.data) {
    (U16(_), U16(_)) | (U32(_), U32(_)) | (F32(_), F32(_)) => ()
    _ => raise InvalidOption("wrong sample type for block")
  }
  guard block.sof3_overrange >= 0 &&
    block.sof3_overrange <= size &&
    (
      block.sof3_overrange == 0 ||
      (
        meta.compression == 7 &&
        layout.chroma is None &&
        meta.bayer == NoCFA &&
        meta.samples_per_pixel == 3
      )
    ) else {
    raise InvalidOption("invalid SOF3 overrange count")
  }
  let grouped = self.grouped()
  let pixels = if count == 1 &&
    layout.width == meta.width &&
    stored == meta.height &&
    !grouped &&
    meta.row_interleave_factor == 1 &&
    meta.column_interleave_factor == 1 {
    self.sof3_overrange = block.sof3_overrange
    block.data
  } else {
    let pending = match self.pending {
      Some(a) => a
      None => {
        let a : BlockAssembly = {
          pixels: SampleData::make(
            meta,
            meta.width * meta.height * meta.samples_per_pixel,
          ),
          rows: field_order(meta.height, meta.row_interleave_factor),
          columns: field_order(meta.width, meta.column_interleave_factor),
          seen: FixedArray::make(count, false),
          remaining: count,
          sof3_overrange: 0,
        }
        self.pending = Some(a)
        a
      }
    }
    guard !pending.seen[index] else { raise InvalidOption("duplicate block") }
    self.place_block(index, block.data, pending, stored, grouped)
    pending.seen[index] = true
    pending.remaining -= 1
    pending.sof3_overrange += block.sof3_overrange
    if pending.remaining > 0 {
      return
    }
    self.sof3_overrange = pending.sof3_overrange
    self.pending = None
    pending.pixels
  }
  self.data = pixels
  if pixels is U16(samples) {
    self.samples = samples
  }
}

///|
fn RawImage::place_block(
  self : RawImage,
  i : Int32,
  block : SampleData,
  pending : BlockAssembly,
  stored : Int32,
  grouped : Bool,
) -> Unit raise DngError {
  let meta = self.meta
  let layout = self.layout
  let { rows, columns, pixels, .. } = pending
  let planes = meta.samples_per_pixel
  let n = layout.block_planes
  let packed = n == planes
  let pitch = meta.width * planes
  // PlanarConfiguration 2 stores all blocks of one channel together.
  let channel = i / layout.blocks_per_plane
  let { x, y, width, height, } = self.block_rect(i)
  // Undo grouping inside each decompressed block before applying field
  // order across the whole sensor. Tile padding consumes storage only.
  let sy = if grouped { meta.sub_tile_rows } else { stored }
  let sx = if grouped { meta.sub_tile_cols } else { layout.width }
  for top = 0; top < height; top = top + sy {
    let h = sy.min(stored - top)
    for left = 0; left < width; left = left + sx {
      let w = sx.min(layout.width - left)
      let used = w.min(width - left)
      let base = top * layout.width + left * h
      for row in 0..<h.min(height - top) {
        let field_y = y + top + row
        let dest_y = if rows.length() == 0 { field_y } else { rows[field_y] }
        let dest = dest_y * pitch + channel
        let src = (base + row * w) * n
        if packed && columns.length() == 0 {
          block.copy_to(pixels, src, dest + (x + left) * planes, used * n)
        } else {
          for col in 0..<used {
            let field_x = x + left + col
            let dest_x = if columns.length() == 0 {
              field_x
            } else {
              columns[field_x]
            }
            block.copy_to(pixels, src + col * n, dest + dest_x * planes, n)
          }
        }
      }
    }
  }
}

///|
// DNG 1.7.1 p. 99: out-of-table stored codes use the last entry.
// Bound the index in Double before narrowing an unsigned 32-bit sample.
fn RawImage::linear_code(self : RawImage, v : Double) -> Double {
  if self.table.length() == 0 {
    v
  } else {
    self.table[v.min((self.table.length() - 1).to_double()).to_int()].to_double()
  }
}

///|
/// Headerless little-endian uint16 (8–16-bit integer input), uint32
/// (17–32-bit integer input), or binary32 (all floating input), in raster
/// order. linearized=true expands a nonempty lookup table to uint16
/// without subtracting black, cropping, or applying any corrections.
pub fn RawImage::to_le_bytes(
  self : RawImage,
  linearized~ : Bool = false,
) -> Bytes {
  let n = self.data.length()
  if linearized && self.table.length() > 0 {
    let out = @buffer.Buffer(capacity=n * 2)
    for i in 0..<n {
      out.write_uint16_le(self.linear_code(self.data[i]).to_int().to_uint16())
    }
    return out.to_bytes()
  }
  self.data.to_le_bytes()
}

///|
/// Export native sample codes in raster order (uint16, uint32 or binary32).
pub fn SampleData::to_le_bytes(self : SampleData) -> Bytes {
  let n = self.length()
  match self {
    U16(samples) => stored_bytes(samples)
    U32(a) => {
      let out = @buffer.Buffer(capacity=n * 4)
      for v in a {
        out.write_uint_le(v)
      }
      out.to_bytes()
    }
    F32(a) => {
      let out = @buffer.Buffer(capacity=n * 4)
      for v in a {
        out.write_float_le(v)
      }
      out.to_bytes()
    }
  }
}
