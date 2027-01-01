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
  /// True when AutoLossyJPEGXL chose Auto because the sensor layout is unsupported.
  lossy_unavailable : Bool
  /// True when a camera preview could not be decoded and was rebuilt from RAW.
  preview_rebuilt : Bool
  priv file : Container
  priv l : Layout
  priv digest : @dng.RawDigest
  priv original : Original?
  priv sef : BytesView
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
  original? : Original,
  lossy? : Lossy,
) -> Encoder raise @dng.DngError {
  if edits is Some(settings) {
    file.set_edits(settings)
  }
  file.storage(
    l,
    meta,
    interleave=lossy is Some({ bayer: true, .. }),
    kept_original=original is Some(_),
  )
  if lossy is Some(plan) {
    plan.configure(file, l)
  }
  let header_size = file.prefix(false, Array::make(l.blocks, 0), 0L).length
  {
    header_size,
    lossy_unavailable: false,
    preview_rebuilt: false,
    sef: b""[:],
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
/// Open a transcode. Call encoder.pull(reader) until rows_needed() is zero.
/// Auto copies movable compressed blocks. AutoLossyJPEGXL avoids a second
/// lossy pass on known lossy inputs. Before committing a new stream, call
/// smaller_lossless() after the last pull to check the alternative.
/// Other modes, including explicit distances, always re-encode.
/// Pass kept_original() and lossy_distance() to the verifier.
/// Edits replace rendered previews. Pass the saved overview sampling to
/// reproduce a studio recipe. Plain edits use the desktop default.
/// With remove_edits, clear the recipe and Camera Raw adjustments and
/// render the default preview. Do not also supply edits.
/// Use replace to supply different samples.
pub fn transcode(
  source : Bytes,
  compression~ : Compression = Auto,
  edits? : @edit.Edits,
  remove_edits~ : Bool = false,
  sampling~ : @edit.Sampling = @edit.Sampling::default(),
) -> (Encoder, @dng.RawRows) raise @dng.DngError {
  begin_transcode(source, compression, edits, remove_edits, sampling, _ => ())
}

///|
fn begin_transcode(
  source : Bytes,
  compression : Compression,
  edits : @edit.Edits?,
  remove_edits : Bool,
  sampling : @edit.Sampling,
  report : (Int32) -> Unit,
  repair_preview~ : Bool = false,
) -> (Encoder, @dng.RawRows) raise @dng.DngError {
  check_edits(edits, remove_edits)
  let reader = @dng.read_rows(source)
  report(1)
  let m = reader.meta
  let file = from_source(source, m, replace=false)
  let sef = samsung_tail(source)
  let blocks = if compression is (Auto | AutoLossyJPEGXL) {
    file.movable_blocks(m)
  } else {
    None
  }
  let mut distance = match compression {
    AutoLossyJPEGXL if !reader.is_lossy() =>
      Some(if m.samples_per_pixel == 3 { 0.5 } else { 0.2 })
    LossyJPEGXL(d) => Some(d)
    _ => None
  }
  let mut lossy_unavailable = false
  if distance is Some(d) {
    // Only the eligibility check can select Auto here. Do not turn broken
    // input, encoding errors or an explicit distance into a silent retry.
    validate_lossy(m, d) catch {
      @dng.Unsupported(_) if compression == AutoLossyJPEGXL => {
        distance = None
        lossy_unavailable = true
      }
      e => raise e
    }
  }
  let keep = blocks is Some(_) && distance is None
  let (file, preview_rebuilt) = if edits is Some(_) ||
    remove_edits ||
    repair_preview ||
    (!lossy_unavailable && compression is (AutoLossyJPEGXL | LossyJPEGXL(_))) {
    file.with_previews(
      source,
      reader,
      edits,
      sampling,
      remove_edits~,
      share_single=!keep,
      report~,
    )
  } else {
    (file, false)
  }
  report(15)
  if distance is Some(d) {
    let alternative = if compression == AutoLossyJPEGXL {
      Some(lossless_option(blocks, m, source, edits, remove_edits, sampling))
    } else {
      None
    }
    let enc = start_lossy(file, reader, d, alternative, rows=y => {
      report(15 + (y.to_int64() * 10L / m.height.to_int64()).to_int())
    })
    return ({ ..enc, preview_rebuilt, sef, }, reader)
  }
  if blocks is Some(parts) {
    let enc = start_copy(file, source, reader, parts)
    return ({ ..enc, lossy_unavailable, preview_rebuilt, sef, }, reader)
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
  } else if reader.has_overrange() {
    // A right-aligned JPEG or JPEG XL code can exceed nominal white.
    // Keep its original white level, including an implicit TIFF default.
    Unsigned(16)
  } else {
    Unsigned(m.bits.max(8))
  }
  // A known lossy JPEG that cannot be relocated must not be quantized again.
  let mode = if compression == AutoLossyJPEGXL { Auto } else { compression }
  let l = sensor_layout(m, format, mode, true)
  // The JPEG XL digest covers only the compressed primary image.
  let mask = if l.compression == 52546 { None } else { reader.mask_digest() }
  let enc = start({ ..file, mask, }, l, Some(m))
  ({ ..enc, lossy_unavailable, preview_rebuilt, sef, }, reader)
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
  // SEF follows the last strip or tile, outside its byte count and digest.
  if self.sizes.length() == self.l.blocks && !self.sef.is_empty() {
    chunks.push(self.sef.to_owned())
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
  if self.original is Some(original) {
    return self.copy_blocks(original, rows, supplied=data)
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
fn Encoder::stream_size(self : Encoder) -> Int64 {
  let mut size = self.header_size.to_int64() + self.sef.length().to_int64()
  for n in self.sizes {
    size += n.to_int64() + (n & 1).to_int64()
  }
  size
}

///|
fn Encoder::seal(
  self : Encoder,
  chunks : Array[Bytes],
) -> Bytes raise @dng.DngError {
  let big = self.stream_size() > 0x100000000L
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
  let result = enc.assemble(enc.push(data))
  // A link accepted in a RAW SubIFD can become invalid when moved to
  // IFD0. Reopen the merged directories before returning any bytes.
  ignore(@dng.inspect_dng(result))
  result
}

///|
/// Change the main image storage, optionally embedding a darkroom recipe
/// and Camera Raw settings. Preserve the original XMP by default.
/// Supply remove_edits=true to clear adjustments and refresh the preview.
/// For a studio recipe pass both edits and sampling to render its preview.
/// For large files use transcode to consume each chunk as it is produced.
pub fn convert(
  source : Bytes,
  compression~ : Compression = Auto,
  edits? : @edit.Edits,
  remove_edits~ : Bool = false,
  sampling~ : @edit.Sampling = @edit.Sampling::default(),
) -> Bytes raise @dng.DngError {
  let (enc, reader) = transcode(
    source,
    compression~,
    edits?,
    remove_edits~,
    sampling~,
  )
  enc.collect(reader).1
}

///|
/// Convert an in-memory DNG and check the copy before returning it.
/// Auto checks each sample and each copied block. Lossy mode keeps known
/// lossy originals and only uses new lossy JPEG XL if smaller than Auto.
/// On success, kept reports whether the compressed main image was copied.
/// fallback reports whether Auto won the size comparison or lossy encoding
/// was unavailable. lossy_unavailable reports only the latter case.
/// preview_rebuilt flags a camera preview recovered from the RAW.
/// With edits the embedded JPEG uses the given overview sampling.
/// With remove_edits the JPEG uses default settings and readback checks
/// that no active adjustments remain. These options are mutually exclusive.
/// Progress counts preview work (0–15), writing (15–50) and readback
/// (50–100). Each percentage is reported at most once, in increasing order.
/// Only a successful result reaches 100.
pub fn convert_verified(
  source : Bytes,
  edits? : @edit.Edits,
  remove_edits~ : Bool = false,
  sampling~ : @edit.Sampling = @edit.Sampling::default(),
  lossy~ : Bool = false,
  progress? : (Int32) -> Unit,
  kept? : (Bool) -> Unit,
  fallback? : (Bool) -> Unit,
  lossy_unavailable? : (Bool) -> Unit,
  preview_rebuilt? : (Bool) -> Unit,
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
  let (enc, reader) = begin_transcode(
    source, compression, edits, remove_edits, sampling, report,
  )
  let height = reader.meta.height.to_int64()
  let start = if enc.lossy is Some(_) { 25 } else { 15 }
  let (chosen, result) = enc.collect(reader, rows=y => {
    report(start + (y.to_int64() * (50 - start).to_int64() / height).to_int())
  })
  let check = open_verifier(
    source,
    result,
    edits,
    sampling~,
    remove_edits~,
    lossy_jxl?=chosen.lossy_distance(),
    kept_original=chosen.kept_original(),
  )
  let stored = check.after.meta.height.to_int64()
  check.read_all(rows=y => report(50 + (y.to_int64() * 49L / stored).to_int()))
  if kept is Some(done) {
    done(chosen.kept_original())
  }
  if fallback is Some(done) {
    done(
      enc.lossy_unavailable || (enc.lossy is Some(_) && chosen.lossy is None),
    )
  }
  if lossy_unavailable is Some(done) {
    done(enc.lossy_unavailable)
  }
  if preview_rebuilt is Some(done) {
    done(chosen.preview_rebuilt)
  }
  report(100)
  result
}

///|
fn Encoder::collect(
  self : Encoder,
  reader : @dng.RawRows,
  rows? : (Int32) -> Unit,
) -> (Encoder, Bytes) raise @dng.DngError {
  let chunks = []
  while self.rows_needed() > 0 {
    chunks.append(self.pull(reader))
    if rows is Some(done) {
      done(self.y)
    }
  }
  if self.smaller_lossless() is Some((enc, input)) {
    chunks.clear()
    return enc.collect(input)
  }
  (self, self.assemble(chunks))
}
