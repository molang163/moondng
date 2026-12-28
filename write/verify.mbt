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
  mut y : Int32
}

///|
fn open_verifier(
  source : Bytes,
  result : Bytes,
  edits : @edit.Edits?,
  file_size? : Int32,
) -> Verifier raise @dng.DngError {
  if edits is Some(_) && saved_edits(result, edits) != edits {
    raise @dng.Invalid("missing or mismatched darkroom recipe")
  }
  let before = @dng.read_rows(source)
  let after = @dng.read_rows(result, file_size?)
  let m = after.meta
  guard m.width == before.meta.width &&
    m.height == before.meta.height &&
    m.samples_per_pixel == before.meta.samples_per_pixel &&
    m.sample_format == before.meta.sample_format else {
    raise @dng.Invalid("converted image geometry or sample format changed")
  }
  {
    before,
    after,
    sum: @dng.RawDigest::new(compressed=m.compression is (34892 | 52546)),
    y: 0,
  }
}

///|
/// Open a readback check with the original file, the stored header from
/// Encoder::finish, and the total length of the written file.
pub fn Verifier::new(
  source : Bytes,
  header : Bytes,
  file_size : Int32,
  edits? : @edit.Edits,
) -> Verifier raise @dng.DngError {
  open_verifier(source, header, edits, file_size~)
}

///|
/// Return the file offset and byte count for push. Call finish on None.
/// A band already in the tile cache needs an empty byte string.
pub fn Verifier::next_range(
  self : Verifier,
) -> (Int32, Int32)? raise @dng.DngError {
  let n = self.after.meta.height - self.y
  if n == 0 {
    None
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
  let a = self.before.read(rows)
  if difference(a, b) is Some(i) {
    let row = self.y + i / planes / m.width
    let x = i / planes % m.width
    raise @dng.Invalid(
      "sample mismatch at x=\{x}, y=\{row}, plane=\{i % planes}",
    )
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
  self.compare(Some(data))
}

///|
/// Require every sample to have been compared, then check NewRawImageDigest.
pub fn Verifier::finish(self : Verifier) -> Unit raise @dng.DngError {
  let m = self.after.meta
  guard self.y == m.height else {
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
pub fn verify(
  source : Bytes,
  result : Bytes,
  edits? : @edit.Edits,
) -> Unit raise @dng.DngError {
  let check = open_verifier(source, result, edits)
  while check.y < check.after.meta.height {
    check.compare(None)
  }
  check.finish()
}
