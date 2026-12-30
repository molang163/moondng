// SPDX-License-Identifier: Apache-2.0

///|
/// Phone DNGs often store one small strip per row. Keep adjacent strips in
/// a single file slice and transfer. Bound both the encoded range and the
/// decoded samples. Large tiles already make good independent jobs.
fn block_batches(raw : @dng.RawImage) -> Array[ArrayView[@dng.RawBlock]] {
  let blocks = raw.blocks()
  let m = raw.meta
  let (width, rows) = if m.strip_count > 1 {
    (m.width, m.rows_per_strip)
  } else {
    (m.tile_width, m.tile_height)
  }
  let limit = (1048576 / width.max(1) / m.samples_per_pixel / rows.max(1)).max(
    1,
  )
  let result = []
  let mut i = 0
  while i < blocks.length() {
    let first = i
    let mut bytes = blocks[i].length
    i += 1
    while i < blocks.length() && i - first < limit {
      // TIFF writers can pad an odd-length block to a word boundary.
      // Count the pad in the file slice, never in the decoder's input.
      let gap = blocks[i].offset - blocks[first].offset - bytes.to_int64()
      if gap < 0L ||
        gap > 1L ||
        blocks[i].length > 2097152 - bytes - gap.to_int() {
        break
      }
      bytes += gap.to_int() + blocks[i].length
      i += 1
    }
    result.push(blocks[first:i])
  }
  result
}

///|
/// The header was read from the complete file, so all offsets are within
/// the size of one MoonBit Bytes value.
#export_name("block_count")
pub fn block_count() -> Int32 {
  state.blocks.length()
}

///|
#export_name("block_offset")
pub fn block_offset(index : Int32) -> Int32 {
  state.blocks[index][0].offset.to_int()
}

///|
#export_name("block_length")
pub fn block_length(index : Int32) -> Int32 {
  let batch = state.blocks[index]
  let last = batch[batch.length() - 1]
  (last.offset - batch[0].offset).to_int() + last.length
}

///|
/// Native, little-endian samples, also used for downloading sensor values.
fn write_samples(
  data : @dng.SampleData,
  first : Int32,
  count : Int32,
  at : Int32,
) -> Int32 {
  let bytes = count * (if data is U16(_) { 2 } else { 4 })
  guard reserve(at + bytes) else { return -memory_failure() }
  match data {
    U16(a) =>
      for i in 0..<count {
        store_short(at + i * 2, a[first + i].to_int())
      }
    U32(a) =>
      for i in 0..<count {
        store_word(at + i * 4, a[first + i].reinterpret_as_int())
      }
    F32(a) =>
      for i in 0..<count {
        store_float(at + i * 4, a[first + i])
      }
  }
  bytes
}

///|
/// Each block travels as a byte count, a SOF3 excess count and the samples.
/// Both ends have the sample type from the same header. The file slice must
/// stay readable while the decoded data is written back to linear memory.
#export_name("decode_block")
pub fn decode_block(
  index : Int32,
  size : Int32,
  keep : Bool,
  send : Bool,
) -> Int32 {
  guard state.raw is Some(raw) && size == block_length(index) else { return 0 }
  let batch = state.blocks[index]
  let bytes = read_bytes(size)
  let mut at = 0
  for part in batch {
    let start = (part.offset - batch[0].offset).to_int()
    let input = if batch.length() == 1 {
      bytes
    } else {
      bytes[start:start + part.length].to_owned()
    }
    let block = raw.decode_block(part.index, input) catch {
      e => return -write_json(@inspect.diagnostic(e))
    }
    if keep {
      raw.put_block(part.index, block) catch {
        e => return -write_json(@inspect.diagnostic(e))
      }
      if raw.data.length() > 0 {
        state.incoming = []
      }
    }
    if !send {
      continue
    }
    let n = write_samples(block.data, 0, block.data.length(), at + 8)
    guard n > 0 else { return n }
    store_word(at, n)
    store_word(at + 4, block.sof3_overrange)
    at += 8 + n
  }
  if send {
    at
  } else {
    1
  }
}

///|
#export_name("put_block")
pub fn put_block(index : Int32, size : Int32) -> Int32 {
  guard state.raw is Some(raw) else { return 0 }
  let mut at = 0
  for part in state.blocks[index] {
    guard at <= size - 8 else { return 0 }
    let n = load_word(at)
    let sof3_overrange = load_word(at + 4)
    at += 8
    guard n > 0 && n <= size - at else { return 0 }
    let data : @dng.SampleData = match raw.data {
      U16(_) => {
        // Only multi-block images come here. put_block copies each tile
        // into the raster, so all equal-sized tiles can share one buffer.
        if state.incoming.length() != n / 2 {
          state.incoming = FixedArray::make(n / 2, 0)
        }
        let samples = state.incoming
        for i in 0..<samples.length() {
          samples[i] = load_short(at + i * 2).to_uint16()
        }
        U16(samples)
      }
      U32(_) =>
        U32(
          FixedArray::makei(n / 4, i => {
            load_word(at + i * 4).reinterpret_as_uint()
          }),
        )
      F32(_) => F32(FixedArray::makei(n / 4, i => load_float(at + i * 4)))
    }
    raw.put_block(part.index, { data, sof3_overrange, }) catch {
      e => return -write_json(@inspect.diagnostic(e))
    }
    if raw.data.length() > 0 {
      state.incoming = []
    }
    at += n
  }
  if at == size {
    1
  } else {
    0
  }
}
