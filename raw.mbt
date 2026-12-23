// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// All decoded main-image samples, including optically masked margins.
/// A pixel starts at (y * meta.width + x) * meta.samples_per_pixel.
/// For LinearRaw the three channels are consecutive camera RGB codes.
/// Lossy JPEG and JPEG XL codes are reconstructed from the compressed main image.
/// Samples have not been normalized or white balanced.
pub struct RawImage {
  meta : Metadata
  samples : Samples
  // Positive over-precision LinearRaw codes, including coded tile padding.
  sof3_overrange : Int32
  priv lens : Lens
  priv hue_sat : HueSatMaps?
  priv profile_gain : ProfileGainTable?
  priv table : FixedArray[UInt16]
}

///|
/// Read one decoded code in uncropped coordinates, including masked margins.
/// Plane 0 is the only plane of a Bayer mosaic. LinearRaw planes 0..2 are RGB.
/// Returns None for a coordinate or plane outside this image.
pub fn RawImage::sample_at(
  self : RawImage,
  x : Int32,
  y : Int32,
  plane~ : Int32 = 0,
) -> UInt16? {
  let m = self.meta
  guard x >= 0 &&
    x < m.width &&
    y >= 0 &&
    y < m.height &&
    plane >= 0 &&
    plane < m.samples_per_pixel else {
    return None
  }
  Some(self.samples[(y * m.width + x) * m.samples_per_pixel + plane])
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
/// Decode integer Bayer or RGB LinearRaw strips or tiles. Lossy JPEG
/// returns reconstructed 8-bit RGB codes before OpcodeList2 corrections.
/// Check the block layout before allocating the sensor plane.
pub fn decode(data : Bytes) -> RawImage raise DngError {
  let parsed = parse_dng(data)
  let rgb_overrange = Ref(0)
  let samples = parsed.unpack(data, rgb_overrange)
  {
    meta: parsed.meta,
    samples,
    sof3_overrange: rgb_overrange.val,
    lens: parsed.lens,
    hue_sat: parsed.hue_sat,
    profile_gain: parsed.profile_gain,
    table: parsed.table,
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
fn Parsed::unpack(
  parsed : Parsed,
  data : Bytes,
  rgb_overrange : Ref[Int32],
) -> Samples raise DngError {
  let meta = parsed.meta
  let layout = parsed.layout
  let file = Tiff::{ data, le: meta.little_endian, }
  let planes = meta.samples_per_pixel
  fn decompress(i : Int32) -> Samples raise DngError {
    if meta.compression == 52546 {
      let start = layout.offsets[i]
      return decode_jxl(
        data[start:start + layout.counts[i]],
        layout.width,
        layout.stored_rows(i, meta.height),
        meta.bits,
        planes,
      )
    }
    if meta.compression == 34892 {
      return decode_dct(
        data,
        layout.offsets[i],
        layout.counts[i],
        layout.width,
        layout.stored_rows(i, meta.height),
      )
    }
    decode_sof3(
      data,
      layout.offsets[i],
      layout.counts[i],
      layout.width,
      layout.stored_rows(i, meta.height),
      meta.bits,
      parsed.legacy,
      planes~,
      rgb_overrange~,
    )
  }
  // A single full strip or unpadded tile is already in raster order.
  // Reuse it directly, especially for multi-channel phone captures.
  if meta.compression != 1 &&
    meta.row_interleave_factor == 1 &&
    meta.column_interleave_factor == 1 &&
    layout.width == meta.width &&
    layout.height == meta.height {
    return decompress(0)
  }
  let stride = layout.row_bytes(meta.bits, planes)
  let samples = make_samples(meta.width * meta.height * planes)
  let rows = field_order(meta.height, meta.row_interleave_factor)
  let columns = field_order(meta.width, meta.column_interleave_factor)
  let scratch = make_samples(
    if meta.compression == 1 && columns.length() > 0 {
      layout.width.min(meta.width) * planes
    } else {
      0
    },
  )
  for i, offset in layout.offsets {
    let x = i % layout.across * layout.width
    let y = i / layout.across * layout.height
    let width = layout.width.min(meta.width - x)
    let height = layout.height.min(meta.height - y)
    let block = if meta.compression == 1 { scratch } else { decompress(i) }
    for row in 0..<height {
      let dest_y = if rows.length() == 0 { y + row } else { rows[y + row] }
      let dest = dest_y * meta.width * planes
      if columns.length() == 0 {
        if meta.compression == 1 {
          file.unpack_row(
            offset + row * stride,
            meta.bits,
            samples,
            dest + x * planes,
            width * planes,
          )
        } else {
          block.blit_to(
            samples,
            src_offset=row * layout.width * planes,
            dst_offset=dest + x * planes,
            len=width * planes,
          )
        }
        continue
      }
      let start = if meta.compression == 1 {
        file.unpack_row(
          offset + row * stride,
          meta.bits,
          block,
          0,
          width * planes,
        )
        0
      } else {
        row * layout.width * planes
      }
      for col in 0..<width {
        let target = dest + columns[x + col] * planes
        for c in 0..<planes {
          samples[target + c] = block[start + col * planes + c]
        }
      }
    }
  }
  samples
}

///|
/// Headerless little-endian uint16, in raster order, regardless of input endian.
/// Set linearized=true to expand a LinearizationTable without subtracting
/// black, cropping, or applying any gain or polynomial correction.
pub fn RawImage::to_le_bytes(
  self : RawImage,
  linearized~ : Bool = false,
) -> Bytes {
  let last = self.table.length() - 1
  if !linearized || last < 0 {
    return stored_bytes(self.samples)
  }
  let out = @buffer.Buffer(capacity=self.samples.length() * 2)
  for sample in self.samples {
    out.write_uint16_le(self.table[sample.to_int().min(last)])
  }
  out.to_bytes()
}
