// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// All decoded main-image samples, including optically masked margins.
/// A pixel starts at (y * meta.width + x) * meta.samples_per_pixel.
/// For LinearRaw the three channels are consecutive camera RGB codes.
/// Lossy JPEG codes are reconstructed from the compressed main image.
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
    layout.width == meta.width &&
    layout.height == meta.height {
    return decompress(0)
  }
  let stride = layout.row_bytes(meta.bits, planes)
  let samples = make_samples(meta.width * meta.height * planes)
  for i, offset in layout.offsets {
    let x = i % layout.across * layout.width
    let y = i / layout.across * layout.height
    let width = layout.width.min(meta.width - x)
    let height = layout.height.min(meta.height - y)
    if meta.compression == 1 {
      for row in 0..<height {
        file.unpack_row(
          offset + row * stride,
          meta.bits,
          samples,
          ((y + row) * meta.width + x) * planes,
          width * planes,
        )
      }
    } else {
      let block = decompress(i)
      for row in 0..<height {
        block.blit_to(
          samples,
          src_offset=row * layout.width * planes,
          dst_offset=((y + row) * meta.width + x) * planes,
          len=width * planes,
        )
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
