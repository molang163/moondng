// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// All stored sensor samples, including optically masked margins.
/// samples[y * meta.width + x] has not been normalized or white balanced.
pub struct RawImage {
  meta : Metadata
  samples : FixedArray[UInt16]
  priv lens : Lens
  priv hue_sat : HueSatMaps?
  priv table : FixedArray[UInt16]
}

///|
// TIFF rows start on byte boundaries. For a packed sample DNG requires
// high bits first, even when the TIFF header is little-endian.
fn Tiff::unpack_row(
  self : Tiff,
  start : Int32,
  bits : Int32,
  samples : FixedArray[UInt16],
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
/// Decode 8–16 bit Bayer strips or tiles, uncompressed or lossless JPEG.
/// Check the block layout before allocating the sensor plane.
pub fn decode(data : Bytes) -> RawImage raise DngError {
  let parsed = parse_dng(data)
  let meta = parsed.meta
  let layout = parsed.layout
  let file = Tiff::{ data, le: meta.little_endian, }
  let stride = layout.row_bytes(meta.bits)
  let samples : FixedArray[UInt16] = FixedArray::make(
    meta.width * meta.height,
    0,
  )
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
          (y + row) * meta.width + x,
          width,
        )
      }
    } else {
      let block = decode_sof3(
        data,
        offset,
        layout.counts[i],
        layout.width,
        layout.stored_rows(i, meta.height),
        meta.bits,
        parsed.legacy,
      )
      for row in 0..<height {
        block.blit_to(
          samples,
          src_offset=row * layout.width,
          dst_offset=(y + row) * meta.width + x,
          len=width,
        )
      }
    }
  }
  {
    meta,
    samples,
    lens: parsed.lens,
    hue_sat: parsed.hue_sat,
    table: parsed.table,
  }
}

///|
/// Headerless little-endian uint16, in raster order, regardless of input endian.
/// Set linearized=true to expand a LinearizationTable without subtracting
/// black, cropping, or applying any gain.
pub fn RawImage::to_le_bytes(
  self : RawImage,
  linearized~ : Bool = false,
) -> Bytes {
  let out = @buffer.Buffer(capacity=self.samples.length() * 2)
  let last = self.table.length() - 1
  if linearized && last >= 0 {
    for sample in self.samples {
      out.write_uint16_le(self.table[sample.to_int().min(last)])
    }
  } else {
    for sample in self.samples {
      out.write_uint16_le(sample)
    }
  }
  out.to_bytes()
}
