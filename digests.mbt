// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// A DNG checksum comparison. Both strings contain 16 bytes in hex.
/// These checks detect file damage. They do not authenticate the file.
#derive(Debug, ToJson)
pub struct DigestCheck {
  tag : Int32
  expected : String
  actual : String
  matches : Bool
}

///|
fn digest_check(
  tag : Int32,
  expected : String,
  computed : Bytes,
) -> DigestCheck {
  let actual = @hex.encode(computed)
  { tag, expected, actual, matches: actual == expected, }
}

///|
// Write unscaled, little-endian code values directly into the checksum.
// Legacy rows are interleaved. The newer logical tiles are plane-major.
fn DngMd5::samples(
  self : DngMd5,
  data : SampleData,
  start : Int32,
  end : Int32,
  step : Int32,
  byte_codes : Bool,
) -> Unit {
  match data {
    U16(a) =>
      if byte_codes {
        for i = start; i < end; i = i + step {
          self.push(a[i].to_uint() & 255U, 1)
        }
      } else {
        for i = start; i < end; i = i + step {
          self.push(a[i].to_uint(), 2)
        }
      }
    U32(a) =>
      for i = start; i < end; i = i + step {
        self.push(a[i], 4)
      }
    F32(a) =>
      for i = start; i < end; i = i + step {
        self.push(a[i].reinterpret_as_int().reinterpret_as_uint(), 4)
      }
  }
}

///|
// Logical tiles are always 256 by 256, independent of physical storage.
// The edge tiles end at ImageWidth and ImageLength, without tile padding.
fn SampleData::tile_digest(
  pixels : SampleData,
  width : Int32,
  height : Int32,
  planes : Int32,
  byte_codes : Bool,
) -> Bytes {
  let total = DngMd5::new()
  for y = 0; y < height; y = y + 256 {
    for x = 0; x < width; x = x + 256 {
      let tile = DngMd5::new()
      let right = (x + 256).min(width)
      for channel in 0..<planes {
        for row in y..<(y + 256).min(height) {
          let base = row * width
          tile.samples(
            pixels,
            (base + x) * planes + channel,
            (base + right) * planes,
            planes,
            byte_codes,
          )
        }
      }
      total.update(tile.finish())
    }
  }
  total.finish()
}

///|
// Lossy JPEG and JPEG XL digest the stored strips/tiles, in directory
// order, including the declared padding. JPEG XL uses this even if lossless.
fn DngFile::block_digest(file : DngFile) -> Bytes raise DngError {
  let total = DngMd5::new()
  let data = file.raw.file.data
  let layout = file.main.layout
  for i, start in layout.offsets {
    total.update(dng_md5(data[start:start + layout.counts[i]]))
  }
  if file.main.meta.compression == 34892 &&
    file.raw.entries.get(347) is Some(at) &&
    file.raw.entry_count(at) > 0 {
    let (_, n, pos) = file.raw.field(347, [7])
    total.update(dng_md5(data[pos:pos + n]))
  }
  total.finish()
}

///|
fn DngFile::digest_mask(file : DngFile) -> (Ifd, AuxiliaryInfo)? raise DngError {
  let m = file.main.meta
  guard !(m.compression is (34892 | 52546)) else { return None }
  for info in m.auxiliary {
    if info.role == Transparency {
      return Some(file.select_image(Some(info.index)))
    }
  }
  None
}

///|
fn AuxiliaryImage::mask_digest(layer : AuxiliaryImage) -> Bytes {
  let info = layer.info
  layer.data.tile_digest(
    info.width,
    info.height,
    info.samples_per_pixel,
    info.bits == 8,
  )
}

///|
fn DngFile::image_checks(
  file : DngFile,
  mask : Bytes?,
) -> Array[DigestCheck] raise DngError {
  let m = file.main.meta
  // Inspection can omit malformed metadata. Verification must distinguish
  // an invalid stored digest from a missing one.
  let legacy = file.root.identifier(50972)
  let modern = file.root.identifier(51111)
  let checks = []
  let shared = if m.compression is (34892 | 52546) {
    file.block_digest()
  } else {
    let pixels = file.main.unpack(file.raw.file.data, Ref(0))
    if legacy is Some(expected) && m.sample_format != 3 && mask is None {
      let rows = DngMd5::new()
      rows.samples(pixels, 0, pixels.length(), 1, false)
      checks.push(digest_check(50972, expected, rows.finish()))
      if modern is None {
        return checks
      }
    }
    let n = m.linearization_entries
    let image = pixels.tile_digest(
      m.width,
      m.height,
      m.samples_per_pixel,
      m.bits == 8 || (n > 0 && n <= 256),
    )
    match mask {
      Some(alpha) => {
        let pair = DngMd5::new()
        pair.update(image)
        pair.update(alpha)
        pair.finish()
      }
      None => image
    }
  }
  if legacy is Some(expected) && checks.is_empty() {
    // Float and transparency require the new algorithm even in tag 50972.
    checks.push(digest_check(50972, expected, shared))
  }
  if modern is Some(expected) {
    checks.push(digest_check(51111, expected, shared))
  }
  checks
}

///|
fn Ifd::has_image_digest(root : Ifd) -> Bool {
  root.entries.contains(50972) || root.entries.contains(51111)
}

///|
/// Check each stored RawImageDigest, NewRawImageDigest and
/// OriginalRawFileDigest. An empty array means the file carries none.
/// Mismatches are returned as data, malformed inputs raise DngError.
pub fn verify_digests(data : Bytes) -> Array[DigestCheck] raise DngError {
  let (index, reserved) = TagIndex::open(data)
  let checks = if index.root.has_image_digest() {
    let file = index.parse_image(reserved)
    let mask = match file.digest_mask() {
      None => None
      Some((dir, info)) =>
        Some(file.decode_layer(dir, info, [], []).mask_digest())
    }
    file.image_checks(mask)
  } else {
    []
  }
  if index.root.identifier(50973) is Some(expected) {
    checks.push(
      digest_check(50973, expected, dng_md5(index.root.original_payload())),
    )
  }
  checks
}

///|
/// Check a BigTIFF using range reads. An archive-only check skips the
/// primary image and does not inflate or export the original file.
pub async fn verify_digests_at(
  size : Int64,
  read_at : async (Int64, Int32) -> Bytes,
) -> Array[DigestCheck] {
  let source = BigSource::new(size, read_at)
  let index = source.tag_index()
  let checks = if index.root.has_image_digest() {
    let file = source.parse_image(index)
    let mask = match file.digest_mask() {
      None => None
      Some((dir, info)) => {
        let (layer, offsets) = source.load(dir, auxiliary=true)
        Some(file.decode_layer(layer, info, offsets, []).mask_digest())
      }
    }
    file.image_checks(mask)
  } else {
    []
  }
  if index.root.identifier(50973) is Some(expected) {
    checks.push(
      digest_check(
        50973,
        expected,
        dng_md5(source.original_payload(index.root)),
      ),
    )
  }
  checks
}
