// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
fn difference(a : @dng.SampleData, b : @dng.SampleData) -> Int32? {
  match (a, b) {
    (U16(x), U16(y)) =>
      for i in 0..<x.length() {
        if x[i] != y[i] {
          return Some(i)
        }
      }
    (U32(x), U32(y)) =>
      for i in 0..<x.length() {
        if x[i] != y[i] {
          return Some(i)
        }
      }
    (F32(x), F32(y)) =>
      for i in 0..<x.length() {
        if x[i].reinterpret_as_int() != y[i].reinterpret_as_int() {
          return Some(i)
        }
      }
    _ => return Some(0)
  }
  None
}

///|
/// Verify a file emitted by Encoder without keeping its entire output in
/// memory. Supply bytes from the written file, including the prefix.
struct Verifier {
  before : @dng.RawRows
  after : @dng.RawRows
  sum : @dng.RawDigest
  lossy : Bool
  mut sef : (Int32, BytesView)?
  mut y : Int32
}

///|
fn open_verifier(
  source : Bytes,
  result : Bytes,
  edits : @edit.Edits?,
  sampling? : @edit.Sampling,
  remove_edits~ : Bool = false,
  file_size? : Int32,
  lossy_jxl? : Double,
  kept_original~ : Bool = false,
) -> Verifier raise @dng.DngError {
  check_edits(edits, remove_edits)
  if edits is Some(_) || remove_edits {
    let recipe = saved_recipe(result, edits, remove_edits~)
    if recipe.map(r => r.0) != edits {
      raise @dng.Invalid("missing or mismatched darkroom recipe")
    }
    if sampling is Some(view) &&
      recipe is Some((_, saved)) &&
      saved != Some(view) {
      raise @dng.Invalid("missing or mismatched overview sampling")
    }
  }
  let before = @dng.read_rows(source)
  let lossy = lossy_jxl is Some(_)
  guard !(lossy && kept_original) else {
    raise @dng.InvalidOption("a copied RAW cannot have a new lossy distance")
  }
  // With matched compressed layouts, comparing both in physical order
  // checks every code without allocating two de-interleaved images.
  let src = before.meta
  let ordered = kept_original &&
    src.compression is (34892 | 52546) &&
    src.planar_configuration == 1 &&
    (src.row_interleave_factor != 1 || src.column_interleave_factor != 1)
  let before = if ordered {
    @dng.read_rows(source, storage_order=true)
  } else {
    before
  }
  // A prefix cannot de-interleave the image. Permit opening it first when
  // the original has a lossy distance. A retained distance below restarts
  // this check with strict layout and payload comparison.
  let copied_distance = file_size is Some(_) &&
    src.compression == 52546 &&
    src.jxl_distance is Some(d) &&
    d > 0.0
  let after = @dng.read_rows(
    result,
    file_size?,
    storage_order=lossy || ordered || (!kept_original && copied_distance),
    original?=if kept_original { Some(before) } else { None },
  )
  let m = after.meta
  let geometry = if lossy && src.bayer.is_bayer() {
    let (tw, w) = bayer_axis(src.width)
    let (th, h) = bayer_axis(src.height)
    m.width == w && m.height == h && m.tile_width == tw && m.tile_height == th
  } else {
    m.width == src.width && m.height == src.height
  }
  guard geometry &&
    m.samples_per_pixel == before.meta.samples_per_pixel &&
    m.sample_format == before.meta.sample_format else {
    raise @dng.Invalid("converted image geometry or sample format changed")
  }
  if !lossy &&
    !kept_original &&
    m.compression == 52546 &&
    m.jxl_distance is Some(d) &&
    d > 0.0 {
    // A retained distance is not a request to waive sample equality.
    if src.compression == 52546 && src.jxl_distance == m.jxl_distance {
      return open_verifier(
        source,
        result,
        edits,
        sampling?,
        remove_edits~,
        file_size?,
        kept_original=true,
      )
    }
    raise @dng.Invalid("lossy JPEG XL requires explicit verification distance")
  }
  if lossy_jxl is Some(distance) {
    let factor = if before.meta.bayer.is_bayer() { 2 } else { 1 }
    guard distance >= 0.1 &&
      distance <= 3.0 &&
      m.compression == 52546 &&
      m.bits == 16 &&
      m.sample_format == 1 &&
      m.jxl_distance == Some(Float::from_double(distance).to_double()) &&
      m.row_interleave_factor == factor &&
      m.column_interleave_factor == factor &&
      m.active == before.meta.active &&
      m.cfa_pattern == before.meta.cfa_pattern &&
      m.white_levels.iter().all(x => x == 65535.0) &&
      m.black_max.iter().all(x => x == 0.0) &&
      m.opcode_lists[1].length() >= m.samples_per_pixel else {
      raise @dng.Invalid("mismatched lossy JPEG XL layout or distance")
    }
    for c in 0..<m.samples_per_pixel {
      let op = m.opcode_lists[1][c]
      guard op.id == 8U && op.flags == 0U else {
        raise @dng.Invalid("missing lossy JPEG XL tone mapping")
      }
    }
  }
  let tail = samsung_tail(source)
  let sef = if tail.is_empty() {
    None
  } else if file_size is Some(size) {
    guard size >= tail.length() else {
      raise @dng.Invalid("missing Samsung SEF trailer")
    }
    Some((size - tail.length(), tail))
  } else {
    guard result[:].has_suffix(tail) else {
      raise @dng.Invalid("Samsung SEF trailer mismatch")
    }
    None
  }
  {
    sef,
    lossy,
    before,
    after,
    sum: @dng.RawDigest::new(compressed=m.compression is (34892 | 52546)),
    y: 0,
  }
}

///|
/// Open a readback check with the original file, the stored header from
/// Encoder::finish, and the total length of the written file.
/// Pass kept_original=encoder.kept_original() to check copied bytes too.
/// With edits, provide sampling to check the overview bounds as well.
/// Pass remove_edits=true to check that the adjustments were removed.
/// Pass lossy_jxl only for an intentional LossyJPEGXL conversion. It
/// checks distance, geometry, levels, decoding and digest instead of equality.
pub fn Verifier::new(
  source : Bytes,
  header : Bytes,
  file_size : Int32,
  edits? : @edit.Edits,
  sampling? : @edit.Sampling,
  remove_edits~ : Bool = false,
  lossy_jxl? : Double,
  kept_original~ : Bool = false,
) -> Verifier raise @dng.DngError {
  open_verifier(
    source,
    header,
    edits,
    sampling?,
    remove_edits~,
    file_size~,
    lossy_jxl?,
    kept_original~,
  )
}

///|
/// Return the file offset and byte count for push. Call finish on None.
/// A band already in the tile cache needs an empty byte string.
/// A preserved Samsung SEF trailer adds one final range after the pixels.
pub fn Verifier::next_range(
  self : Verifier,
) -> (Int32, Int32)? raise @dng.DngError {
  let n = self.after.meta.height - self.y
  if n == 0 {
    self.sef.map(t => (t.0, t.1.length()))
  } else {
    Some(self.after.next_range(n.min(256)))
  }
}

///|
fn Verifier::compare(
  self : Verifier,
  data : Bytes?,
) -> Unit raise @dng.DngError {
  let m = self.after.meta
  let planes = m.samples_per_pixel
  let rows = (m.height - self.y).min(256)
  let compressed = m.compression is (34892 | 52546)
  let b = self.after.read(
    rows,
    chunk?=data,
    block_digest?=if compressed { Some(self.sum) } else { None },
  )
  if !self.lossy {
    let a = self.before.read(rows)
    if difference(a, b) is Some(i) {
      let row = self.y + i / planes / m.width
      let x = i / planes % m.width
      raise @dng.Invalid(
        "sample mismatch at x=\{x}, y=\{row}, plane=\{i % planes}",
      )
    }
  }
  if !compressed {
    let byte_codes = m.bits == 8 ||
      (m.linearization_entries > 0 && m.linearization_entries <= 256)
    self.sum.rows(b, width=m.width, planes~, byte_codes~)
  }
  self.y += rows
}

///|
/// Decode and compare the range returned by next_range. Discard this
/// verifier after a failed comparison or a malformed block.
pub fn Verifier::push(
  self : Verifier,
  data : Bytes,
) -> Unit raise @dng.DngError {
  if self.y == self.after.meta.height && self.sef is Some((_, tail)) {
    guard tail.equal_to_bytes(data) else {
      raise @dng.Invalid("Samsung SEF trailer mismatch")
    }
    self.sef = None
    return
  }
  self.compare(Some(data))
}

///|
/// Require a complete readback, then check NewRawImageDigest.
pub fn Verifier::finish(self : Verifier) -> Unit raise @dng.DngError {
  let m = self.after.meta
  guard self.y == m.height && self.sef is None else {
    raise @dng.InvalidOption("incomplete DNG verification")
  }
  let digest = self.sum.finish(
    mask?=if m.compression is (34892 | 52546) {
      None
    } else {
      self.after.mask_digest()
    },
  )
  guard m.capture.new_raw_image_digest == Some(@hex.encode(digest)) else {
    raise @dng.Invalid("missing or mismatched NewRawImageDigest")
  }
}

///|
/// Decode both rasters in bands and compare every stored value, including
/// masked margins and the sign of zero. Also recompute NewRawImageDigest.
/// If edits were supplied, check the recipe and the Camera Raw settings.
/// Also pass sampling to check the saved overview bounds.
/// With remove_edits, require both to have been cleared.
/// With kept_original also compare the compressed layout and each block.
/// Explicit lossy_jxl checks the requested distance and storage parameters
/// in place of exact sample comparison. All blocks must still decode.
pub fn verify(
  source : Bytes,
  result : Bytes,
  edits? : @edit.Edits,
  sampling? : @edit.Sampling,
  remove_edits~ : Bool = false,
  lossy_jxl? : Double,
  kept_original~ : Bool = false,
) -> Unit raise @dng.DngError {
  open_verifier(
    source,
    result,
    edits,
    sampling?,
    remove_edits~,
    lossy_jxl?,
    kept_original~,
  ).read_all()
}

///|
fn Verifier::read_all(
  self : Verifier,
  rows? : (Int32) -> Unit,
) -> Unit raise @dng.DngError {
  while self.y < self.after.meta.height {
    self.compare(None)
    if rows is Some(done) {
      done(self.y)
    }
  }
  self.finish()
}
