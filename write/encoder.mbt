// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// Streaming DNG writer. Save each chunk returned by push in order.
/// Prepend the header returned by finish. A seekable classic TIFF sink can
/// reserve header_size bytes and fill that gap at the end. A stream that
/// can exceed 4 GiB should concatenate the header and chunks afterwards,
/// because a BigTIFF header has wider offsets.
pub struct Encoder {
  header_size : Int32
  priv file : Container
  priv l : Layout
  priv digest : @dng.RawDigest
  priv original : (@dng.RawRows, Array[BytesView])?
  priv lossy : Lossy?
  priv sizes : Array[Int32]
  priv mut y : Int32
  priv mut tiles : Array[Tile]
  priv mut closed : Bool
}

///|
fn start(
  file : Container,
  l : Layout,
  meta : @dng.Metadata?,
  edits? : @edit.Edits,
  original? : (@dng.RawRows, Array[BytesView]),
  lossy? : Lossy,
) -> Encoder raise @dng.DngError {
  if edits is Some(settings) {
    file.set_edits(settings)
  }
  file.storage(l, meta, interleave=lossy is Some({ bayer: true, .. }))
  if lossy is Some(plan) {
    plan.configure(file)
  }
  let header_size = file.prefix(false, Array::make(l.blocks, 0), 0L).length
  {
    header_size,
    file,
    l,
    digest: @dng.RawDigest::new(compressed=l.compression is (34892 | 52546)),
    original,
    lossy,
    sizes: [],
    y: 0,
    tiles: [],
    closed: false,
  }
}

///|
/// Create a new little-endian DNG, without needing a template.
pub fn Encoder::new(
  width~ : Int32,
  height~ : Int32,
  format~ : SampleFormat,
  camera~ : Camera,
  compression~ : Compression = Auto,
  edits? : @edit.Edits,
) -> Encoder raise @dng.DngError {
  let (planes, side) = camera.sensor.shape()
  let l = layout(width, height, planes, side, side, format, compression)
  start(camera.container(l), l, None, edits?)
}

///|
fn sensor_layout(
  m : @dng.Metadata,
  format : SampleFormat,
  compression : Compression,
  keep_table : Bool,
) -> Layout raise @dng.DngError {
  let (h, w) = match m.cfa_repeat_dim {
    [h, w] => (h, w)
    _ => (0, 0)
  }
  layout(
    m.width,
    m.height,
    m.samples_per_pixel,
    w,
    h,
    format,
    compression,
    short_table=keep_table &&
      m.linearization_entries > 0 &&
      m.linearization_entries <= 256,
  )
}

///|
/// Replace the full, unrotated raster. Discard derived images and old
/// sensor levels. Preserve the reference camera profile and crop.
pub fn Encoder::replace(
  source : Bytes,
  format~ : SampleFormat,
  black? : Array[Double],
  white? : Array[Double],
  noise_profile? : Array[Double],
  compression~ : Compression = Auto,
  edits? : @edit.Edits,
) -> Encoder raise @dng.DngError {
  let m = @dng.inspect_dng(source)
  let l = sensor_layout(m, format, compression, false)
  let file = from_source(source, m, replace=true)
  let repeat = if black is Some(a) && a.length() == l.cfa_w * l.cfa_h * l.planes {
    [l.cfa_h, l.cfa_w]
  } else {
    m.black_repeat_dim
  }
  file.levels(l, black, white, noise_profile, m.color_planes, repeat)
  start(file, l, Some(m), edits?)
}

///|
/// Open a transcode. Read rows_needed() rows from the returned
/// reader and pass each band to push until rows_needed() returns zero.
/// Auto can reuse existing lossy JPEG blocks and requires unchanged rows.
/// AutoLossyJPEGXL and LossyJPEGXL(distance) are opt-in and change
/// stored samples. Use encoder.lossy_distance() for verification.
/// Edits replace rendered previews. Pass the saved overview sampling to
/// reproduce a studio recipe. Plain edits use the desktop default.
/// Use replace to supply different samples.
pub fn transcode(
  source : Bytes,
  compression~ : Compression = Auto,
  edits? : @edit.Edits,
  sampling~ : @edit.Sampling = @edit.Sampling::default(),
) -> (Encoder, @dng.RawRows) raise @dng.DngError {
  let reader = @dng.read_rows(source)
  let m = reader.meta
  match compression {
    AutoLossyJPEGXL => {
      let distance = if m.samples_per_pixel == 3 { 0.5 } else { 0.2 }
      return (start_lossy(source, reader, distance, edits, sampling), reader)
    }
    LossyJPEGXL(distance) =>
      return (start_lossy(source, reader, distance, edits, sampling), reader)
    _ => ()
  }
  let format = if m.sample_format == 3 {
    // JPEG XL may reconstruct values between half-precision codes.
    Floating(
      if m.compression == 52546 && compression != LosslessJPEGXL {
        32
      } else {
        m.bits
      },
    )
  } else if m.bits > 16 {
    Unsigned(32)
  } else if m.bits < 16 && reader.has_sof3_overrange() {
    // E.g. Galaxy S23 stores 4183 in a nominally 12-bit SOF3 stream.
    // Keep its original white level, including an implicit TIFF default.
    Unsigned(16)
  } else {
    Unsigned(m.bits.max(8))
  }
  let l = sensor_layout(m, format, compression, true)
  let file = from_source(source, m, replace=false)
  let file = if edits is Some(_) {
    file.with_previews(source, m, edits, sampling)
  } else {
    file
  }
  // Keep the exact DCT stream. Re-encoding its decoded codes as SOF3 can
  // change how third-party readers apply the original linearization opcodes.
  if compression == Auto &&
    m.compression == 34892 &&
    m.planar_configuration == 1 &&
    m.row_interleave_factor == 1 &&
    m.column_interleave_factor == 1 &&
    m.sub_tile_rows == 1 &&
    m.sub_tile_cols == 1 {
    let (tag, tw, th) = if m.tile_count > 0 {
      (324, m.tile_width, m.tile_height)
    } else {
      (273, m.width, m.rows_per_strip)
    }
    guard file.raw.fields.get(tag) is Some(Payloads(parts)) else {
      raise @dng.Invalid("missing lossy JPEG blocks")
    }
    let copy = {
      ..l,
      compression: 34892,
      tw,
      th,
      across: ceil_div(m.width, tw),
      blocks: parts.length(),
    }
    let original = (@dng.read_rows(source), parts)
    return (start(file, copy, Some(m), original~), reader)
  }
  // The JPEG XL digest covers only the compressed primary image.
  let mask = if l.compression == 52546 { None } else { reader.mask_digest() }
  (start({ ..file, mask, }, l, Some(m)), reader)
}

///|
/// Size in full rows of the next logical digest band. Zero at end.
pub fn Encoder::rows_needed(self : Encoder) -> Int32 {
  (self.l.height - self.y).min(256)
}

///|
fn Encoder::emit(self : Encoder, chunks : Array[Bytes], block : Bytes) -> Unit {
  self.sizes.push(block.length())
  chunks.push(block)
  if block.length() % 2 != 0 {
    chunks.push(b"\x00")
  }
}

///|
/// Supply one or more complete 256-row bands, or all remaining rows
/// including a short final band. Chunks include inter-block alignment.
/// An encoding error invalidates the stream.
pub fn Encoder::push(
  self : Encoder,
  data : @dng.SampleData,
) -> Array[Bytes] raise @dng.DngError {
  let l = self.l
  let pitch = l.width * l.planes
  let rows = data.length() / pitch
  guard !self.closed &&
    rows > 0 &&
    data.length() % pitch == 0 &&
    rows <= l.height - self.y &&
    (rows % 256 == 0 || rows == l.height - self.y) else {
    raise @dng.InvalidOption(
      "expected full 256-row bands or the remaining image",
    )
  }
  self.closed = true
  let chunks = []
  if self.lossy is Some(plan) {
    guard data is U16(samples) else {
      raise @dng.InvalidOption("lossy JPEG XL needs integer samples")
    }
    plan.push(self, samples, rows, chunks)
    self.closed = false
    return chunks
  }
  if self.original is Some((original, parts)) {
    let expected = original.read(rows, block_digest=self.digest)
    guard difference(data, expected) is None else {
      raise @dng.InvalidOption(
        "cannot reuse lossy JPEG blocks for changed samples",
      )
    }
    self.y += rows
    let limit = ceil_div(self.y, l.th) * l.across
    while self.sizes.length() < limit {
      self.emit(chunks, parts[self.sizes.length()].to_owned())
    }
    self.closed = false
    return chunks
  }
  if l.compression != 52546 {
    self.digest.rows(
      data,
      width=l.width,
      planes=l.planes,
      byte_codes=l.byte_codes,
    )
  }
  for row in 0..<rows {
    if self.tiles.is_empty() {
      self.tiles = Array::makei(l.across, _ => l.tile())
    }
    let dst = self.y % l.th * l.tw * l.planes
    for j, tile in self.tiles {
      let x = j * l.tw
      let n = l.tw.min(l.width - x) * l.planes
      tile.put(data, row * pitch + x * l.planes, dst, n, l.bits)
    }
    self.y += 1
    if self.y % l.th == 0 || self.y == l.height {
      let height = if l.compression == 1 {
        (self.y - 1) % l.th + 1
      } else {
        l.th
      }
      for tile in self.tiles {
        let block = tile.encode(l, self.file.le, height)
        if l.compression == 52546 {
          self.digest.block(block)
        }
        self.emit(chunks, block)
      }
      self.tiles = []
    }
  }
  self.closed = false
  chunks
}

///|
fn Encoder::seal(
  self : Encoder,
  chunks : Array[Bytes],
) -> Bytes raise @dng.DngError {
  let mut size = self.header_size.to_int64()
  for n in self.sizes {
    size += n.to_int64() + (n & 1).to_int64()
  }
  let big = size > 0x100000000L
  let first = if big {
    self.file.prefix(true, self.sizes, 0L).length
  } else {
    self.header_size
  }
  self.file.prefix(big, self.sizes, first.to_int64()).flatten(chunks)
}

///|
/// Return the TIFF header and relocated metadata to put before the chunks.
/// Use BigTIFF only when the actual result crosses the 32-bit address limit.
pub fn Encoder::finish(self : Encoder) -> Bytes raise @dng.DngError {
  self.assemble([])
}

///|
fn Encoder::assemble(
  self : Encoder,
  chunks : Array[Bytes],
) -> Bytes raise @dng.DngError {
  guard !self.closed &&
    self.y == self.l.height &&
    self.sizes.length() == self.l.blocks else {
    raise @dng.InvalidOption("incomplete or already closed DNG")
  }
  self.closed = true
  self.file.dirs[0].fields[51111] = bytes(
    self.digest.finish(mask?=self.file.mask),
  )
  self.seal(chunks)
}

///|
fn sample_format(
  data : @dng.SampleData,
  bits : Int32?,
) -> SampleFormat raise @dng.DngError {
  match data {
    U16(_) if bits.unwrap_or(16) <= 16 => Unsigned(bits.unwrap_or(16))
    U32(_) if bits.unwrap_or(32) == 32 => Unsigned(32)
    F32(_) => Floating(bits.unwrap_or(32))
    _ => raise @dng.InvalidOption("sample type and bit depth disagree")
  }
}

///|
/// Encode full, row-major samples. U16 defaults to 16 bits, U32 and F32
/// to 32. Narrow formats must represent every value without rounding.
pub fn encode(
  data : @dng.SampleData,
  width~ : Int32,
  height~ : Int32,
  camera~ : Camera,
  bits? : Int32,
  compression~ : Compression = Auto,
  edits? : @edit.Edits,
) -> Bytes raise @dng.DngError {
  let enc = Encoder::new(
    width~,
    height~,
    format=sample_format(data, bits),
    camera~,
    compression~,
    edits?,
  )
  enc.assemble(enc.push(data))
}

///|
/// Write merged sensor samples in the geometry of source, with new levels
/// and noise calibration. The original preview and image digest expire.
pub fn replace(
  source : Bytes,
  data : @dng.SampleData,
  bits? : Int32,
  black? : Array[Double],
  white? : Array[Double],
  noise_profile? : Array[Double],
  compression~ : Compression = Auto,
  edits? : @edit.Edits,
) -> Bytes raise @dng.DngError {
  let enc = Encoder::replace(
    source,
    format=sample_format(data, bits),
    black?,
    white?,
    noise_profile?,
    compression~,
    edits?,
  )
  enc.assemble(enc.push(data))
}

///|
/// Change the main image storage, optionally embedding a darkroom recipe
/// and Camera Raw settings. Without edits, preserve the original XMP bytes.
/// For a studio recipe pass both edits and sampling to render its preview.
/// For large files use transcode to consume each chunk as it is produced.
pub fn convert(
  source : Bytes,
  compression~ : Compression = Auto,
  edits? : @edit.Edits,
  sampling~ : @edit.Sampling = @edit.Sampling::default(),
) -> Bytes raise @dng.DngError {
  let (enc, reader) = transcode(source, compression~, edits?, sampling~)
  enc.collect(reader)
}

///|
/// Convert an in-memory DNG and check the copy before returning it.
/// The default compares every sample. Explicit lossy mode uses the
/// sensor-specific JPEG XL distance and checks decoding and the digest.
/// With edits the embedded JPEG uses the given overview sampling.
/// Progress counts encoded and verified rows. Percentages increase
/// from 0 to 100, with 100 reserved for a successful digest check.
pub fn convert_verified(
  source : Bytes,
  edits? : @edit.Edits,
  sampling~ : @edit.Sampling = @edit.Sampling::default(),
  lossy~ : Bool = false,
  progress? : (Int32) -> Unit,
) -> Bytes raise @dng.DngError {
  let mut last = -1
  fn report(percent : Int32) {
    if progress is Some(send) && percent > last {
      last = percent
      send(percent)
    }
  }
  report(0)
  let compression : Compression = if lossy { AutoLossyJPEGXL } else { Auto }
  let (enc, reader) = transcode(source, compression~, edits?, sampling~)
  let distance = enc.lossy_distance()
  let height = reader.meta.height.to_int64()
  let result = enc.collect(reader, rows=y => {
    report((y.to_int64() * 50L / height).to_int())
  })
  let check = open_verifier(source, result, edits, lossy_jxl?=distance)
  check.read_all(rows=y => report(50 + (y.to_int64() * 49L / height).to_int()))
  report(100)
  result
}

///|
fn Encoder::collect(
  self : Encoder,
  reader : @dng.RawRows,
  rows? : (Int32) -> Unit,
) -> Bytes raise @dng.DngError {
  let chunks = []
  while self.rows_needed() > 0 {
    chunks.append(self.push(reader.read(self.rows_needed())))
    if rows is Some(done) {
      done(self.y)
    }
  }
  self.assemble(chunks)
}
