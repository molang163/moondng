// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// TIFF Deflate is one complete RFC 1950 stream per strip/tile, without
// a preset dictionary. Header inspection doesn't inflate the image.
fn check_deflate(block : BytesView, size : Int32) -> Unit raise DngError {
  // A DEFLATE match copies at most 258 bytes with at least one bit each
  // for length and distance. Exclude the two-byte header and Adler-32.
  // Check *every* block before the first one can allocate the whole raster.
  guard block.length() - 6 >= (size + 1031) / 1032 else {
    raise Invalid("truncated Deflate stream")
  }
  let cmf = block[0].to_int()
  let flg = block[1].to_int()
  guard (cmf & 15) == 8 &&
    cmf < 128 &&
    (flg & 32) == 0 &&
    (cmf * 256 + flg) % 31 == 0 else {
    raise Invalid("invalid Deflate header")
  }
}

///|
// A padded block can end beyond the RFC 1950 trailer. The streaming
// reader locates and verifies that trailer without guessing how many
// bytes to trim. Grow only with verified progress, never with a claimed
// strip size. The decoder can keep producing from previously accepted input.
fn padded_deflate(block : BytesView, size : Int32) -> Bytes raise DngError {
  let decoder = @zlib.Decoder()
  let chunk = FixedArray::make(size.min(65536), b'\x00')
  let output = @buffer.Buffer(capacity=chunk.length())
  let mut offset = 0
  while !decoder.is_finished() {
    let step = decoder.step(block[offset:], chunk.mut_view()) catch {
      e => raise Invalid("invalid Deflate stream: \{e}")
    }
    guard step.produced <= size - output.length() &&
      (step.consumed > 0 || step.produced > 0 || decoder.is_finished()) else {
      raise Invalid("invalid Deflate output length")
    }
    offset += step.consumed
    output.write_bytesview(Bytes::from_array(chunk[:step.produced]))
  }
  guard output.length() == size else {
    raise Invalid("incomplete Deflate stream")
  }
  output.to_bytes()
}

///|
// DNG 1.7.1 p. 22. Horizontal differences wrap at the precision of one
// sample. Floating predictors instead difference the shuffled bytes of
// an entire row, continuing across the boundaries between byte planes.
fn RawImage::decode_deflate(
  self : RawImage,
  index : Int32,
  block : BytesView,
  rows : Int32,
  padded? : Ref[Bool],
) -> SampleData raise DngError {
  let meta = self.meta
  let planes = self.layout.block_planes
  let samples = self.layout.width * planes
  let bytes = meta.bits / 8
  let stride = self.layout.row_bytes(meta.bits, planes)
  let size = rows * stride
  let data = @zlib.decompress(block, max_output_bytes=size) catch {
    @zlib.ZlibError(TrailingData, _) => {
      let data = padded_deflate(block, size)
      if padded is Some(flag) {
        flag.val = true
      }
      data
    }
    e => raise Invalid("invalid Deflate stream: \{e}")
  }
  guard data.length() == size else { raise Invalid("short Deflate output") }
  let tiff = Tiff::{ data, le: meta.little_endian, }
  let out = SampleData::make(meta, samples * rows)
  if meta.predictor == 1 {
    self.read_rows(index, tiff, 0, out, rows)
    return out
  }
  let step = planes *
    (match meta.predictor {
      34892 | 34894 => 2
      34893 | 34895 => 4
      _ => 1
    })
  match out {
    U32(a) => {
      let mask = 0xffff_ffffU >> (32 - meta.bits)
      for y in 0..<rows {
        let start = y * samples
        tiff.unpack_unsigned(y * stride, meta.bits, a, start, samples)
        for i in step..<samples {
          let pos = start + i
          a[pos] = (a[pos] + a[pos - step]) & mask
        }
      }
    }
    F32(a) => {
      let row = FixedArray::make(stride, b'\x00')
      for y in 0..<rows {
        let start = y * stride
        if step == 2 && stride % 2 == 0 {
          // The two byte histories are independent, even when an odd
          // sample count shifts their order at the next plane.
          let mut even = 0
          let mut odd = 0
          for j = 0; j < stride; j = j + 2 {
            even += data[start + j].to_int()
            odd += data[start + j + 1].to_int()
            row[j] = even.to_byte()
            row[j + 1] = odd.to_byte()
          }
        } else {
          for j in 0..<step.min(stride) {
            row[j] = data[start + j]
          }
          for j in step..<stride {
            row[j] = (data[start + j].to_int() + row[j - step].to_int()).to_byte()
          }
        }
        // The first plane always contains the most significant bytes,
        // independent of the byte order used for other TIFF fields.
        for i in 0..<samples {
          let hi = (row[i].to_int() << 8) | row[i + samples].to_int()
          let v = match bytes {
            2 => expand_float(hi, 16)
            3 => expand_float((hi << 8) | row[i + 2 * samples].to_int(), 24)
            _ =>
              Float::reinterpret_from_int(
                (hi << 16) |
                (row[i + 2 * samples].to_int() << 8) |
                row[i + 3 * samples].to_int(),
              )
          }
          let pos = y * samples + i
          a[pos] = self.block_float(index, pos, v)
        }
      }
    }
    // Masks permit packed and narrow Deflate samples, unlike main
    // integer RAW images. Unpack in file order before undoing differences.
    U16(a) => {
      let mask = (1 << meta.bits) - 1
      for y in 0..<rows {
        let start = y * samples
        tiff.unpack_row(y * stride, meta.bits, a, start, samples)
        for i in step..<samples {
          let pos = start + i
          a[pos] = ((a[pos].to_int() + a[pos - step].to_int()) & mask).to_uint16()
        }
      }
    }
  }
  out
}
