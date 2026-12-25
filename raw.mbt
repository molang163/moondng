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
  data : SampleData
  // Compatibility view of U16 data. Empty for U32 and F32.
  samples : Samples
  // Positive over-precision LinearRaw codes, including coded tile padding.
  sof3_overrange : Int32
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
  Some((y * m.width + x) * m.samples_per_pixel + plane)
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
/// Decode CFA or LinearRaw strips or tiles at their stored precision. Lossy JPEG
/// returns reconstructed 8-bit RGB codes before OpcodeList2 corrections.
/// Check the block layout before allocating the sensor plane.
pub fn decode(data : Bytes) -> RawImage raise DngError {
  parse_dng(data, decode_masks=true).decode_image(data)
}

///|
fn Parsed::decode_image(
  parsed : Parsed,
  data : Bytes,
) -> RawImage raise DngError {
  let rgb_overrange = Ref(0)
  let pixels = parsed.unpack(data, rgb_overrange)
  let table = make_samples(parsed.meta.linearization_entries)
  let file = Tiff::{ data, le: parsed.meta.little_endian, }
  for i in 0..<table.length() {
    table[i] = file.short(parsed.table_offset + 2 * i).to_uint16()
  }
  {
    meta: parsed.meta,
    data: pixels,
    samples: match pixels {
      U16(a) => a
      _ => make_samples(0)
    },
    sof3_overrange: rgb_overrange.val,
    lens: parsed.lens,
    profiles: parsed.profiles,
    icc: parsed.icc,
    masks: parsed.masks,
    table,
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
fn Tiff::read_rows(
  self : Tiff,
  start : Int32,
  bits : Int32,
  stride : Int32,
  output : SampleData,
  first : Int32,
  pitch : Int32,
  samples : Int32,
  rows : Int32,
) -> Unit raise DngError {
  for y in 0..<rows {
    let pos = start + y * stride
    let dest = first + y * pitch
    match output {
      U16(a) => self.unpack_row(pos, bits, a, dest, samples)
      U32(a) => self.unpack_unsigned(pos, bits, a, dest, samples)
      F32(a) => {
        let step = bits / 8
        for x in 0..<samples {
          a[dest + x] = expand_float(
            self.float_code(pos + x * step, bits),
            bits,
          )
        }
      }
    }
  }
}

///|
fn Parsed::read_block(
  self : Parsed,
  file : Tiff,
  i : Int32,
  rows : Int32,
  planes : Int32,
  rgb_overrange : Ref[Int32],
) -> SampleData raise DngError {
  let meta = self.meta
  let layout = self.layout
  let offset = layout.offsets[i]
  let count = layout.counts[i]
  let (w, lines) = layout.jpeg_size(i, rows)
  let block : SampleData = match meta.compression {
    1 => {
      let block = SampleData::make(meta, w * rows * planes)
      file.read_rows(
        offset,
        meta.bits,
        layout.row_bytes(meta.bits, planes),
        block,
        0,
        w * planes,
        w * planes,
        rows,
      )
      block
    }
    8 =>
      decode_deflate(
        file.data[offset:offset + count],
        meta,
        w * planes,
        rows,
        planes,
      )
    52546 => {
      let stream = file.data[offset:offset + count]
      if meta.sample_format == 3 {
        F32(decode_jxl_float(stream, w, rows, planes))
      } else {
        U16(decode_jxl(stream, w, rows, meta.bits, planes))
      }
    }
    7 | 34892 if layout.baseline_preview || meta.compression == 34892 =>
      U16(
        decode_dct(
          file.data,
          offset,
          count,
          w,
          lines,
          planes~,
          cosited=layout.chroma is Some({ cosited: true, .. }),
          sector=layout.sector(i),
          preview=layout.baseline_preview,
          shared?=layout.jpeg_tables,
        ),
      )
    _ =>
      U16(
        decode_sof3(
          file.data,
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
  if (w != layout.width || lines != rows) &&
    layout.chroma is Some(k) &&
    block is U16(samples) {
    U16(k.expand(samples, w, lines, layout.width, rows))
  } else {
    block
  }
}

///|
fn Parsed::unpack(
  parsed : Parsed,
  data : Bytes,
  rgb_overrange : Ref[Int32],
) -> SampleData raise DngError {
  let meta = parsed.meta
  let layout = parsed.layout
  let file = Tiff::{ data, le: meta.little_endian, }
  let planes = meta.samples_per_pixel
  let rows = field_order(meta.height, meta.row_interleave_factor)
  let columns = field_order(meta.width, meta.column_interleave_factor)
  let grouped = meta.sub_tile_rows > 1 && meta.sub_tile_cols < layout.width
  let packed = layout.block_planes == planes
  let contiguous = packed &&
    !grouped &&
    rows.length() == 0 &&
    columns.length() == 0
  if contiguous && layout.width == meta.width && layout.height == meta.height {
    return parsed.read_block(file, 0, meta.height, planes, rgb_overrange)
  }
  let stride = layout.row_bytes(meta.bits, layout.block_planes)
  let pitch = meta.width * planes
  let pixels = SampleData::make(meta, pitch * meta.height)
  for i, offset in layout.offsets {
    // PlanarConfiguration 2 stores all blocks of one channel together.
    let index = i % layout.blocks_per_plane
    let channel = i / layout.blocks_per_plane
    let x = index % layout.across * layout.width
    let y = index / layout.across * layout.height
    let width = layout.width.min(meta.width - x)
    let height = layout.height.min(meta.height - y)
    if contiguous && meta.compression == 1 {
      file.read_rows(
        offset,
        meta.bits,
        stride,
        pixels,
        y * pitch + x * planes,
        pitch,
        width * planes,
        height,
      )
      continue
    }
    let stored = layout.stored_rows(i, meta.height)
    let n = layout.block_planes
    let block = parsed.read_block(file, i, stored, n, rgb_overrange)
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
  pixels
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
