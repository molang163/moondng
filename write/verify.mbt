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
/// Decode both rasters in bands and compare every stored value, including
/// masked margins and the sign of zero. Also recompute NewRawImageDigest.
/// If a recipe was supplied, check that it can be recovered unchanged.
pub fn verify(
  source : Bytes,
  result : Bytes,
  edits? : @edit.Edits,
) -> Unit raise @dng.DngError {
  if edits is Some(expected) && read_edits(result) != Some(expected) {
    raise @dng.Invalid("missing or mismatched darkroom recipe")
  }
  let before = @dng.read_rows(source)
  let after = @dng.read_rows(result)
  let m = after.meta
  let planes = m.samples_per_pixel
  guard m.width == before.meta.width &&
    m.height == before.meta.height &&
    planes == before.meta.samples_per_pixel &&
    m.sample_format == before.meta.sample_format else {
    raise @dng.Invalid("converted image geometry or sample format changed")
  }
  let sum = @dng.RawDigest::new()
  let byte_codes = m.bits == 8 ||
    (m.linearization_entries > 0 && m.linearization_entries <= 256)
  for y = 0; y < m.height; y = y + 256 {
    let rows = (m.height - y).min(256)
    let a = before.read(rows)
    let b = after.read(rows)
    if difference(a, b) is Some(i) {
      let row = y + i / planes / m.width
      let x = i / planes % m.width
      raise @dng.Invalid(
        "sample mismatch at x=\{x}, y=\{row}, plane=\{i % planes}",
      )
    }
    sum.rows(b, width=m.width, planes~, byte_codes~)
  }
  let digest = sum.finish(mask?=mask_digest(result, m))
  guard m.capture.new_raw_image_digest == Some(@hex.encode(digest)) else {
    raise @dng.Invalid("missing or mismatched NewRawImageDigest")
  }
}
