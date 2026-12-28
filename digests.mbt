// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// Compare a stored checksum with the computed value, each a hexadecimal
/// string representing 16 bytes. A match checks integrity, not authorship.
///
/// ```mbt check
/// test {
///   let checks = @moondng.verify_digests(example_dng())
///   assert_eq(checks[0].tag, 50973)
///   assert_true(checks[0].matches)
/// }
/// ```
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
  total.tiles(pixels, width, height, planes, byte_codes)
  total.finish()
}

///|
fn DngMd5::tiles(
  total : DngMd5,
  pixels : SampleData,
  width : Int32,
  height : Int32,
  planes : Int32,
  byte_codes : Bool,
) -> Unit {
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
}

///|
/// Incremental NewRawImageDigest (51111). Feed either compressed blocks
/// or complete 256-row bands in order, with a shorter final band allowed.
struct RawDigest {
  total : DngMd5
  compressed : Bool
  mut last : Bool
  mut done : Bool
}

///|
/// Start an image digest. Set compressed for JPEG XL or lossy JPEG. All
/// other encodings use rows and a separate digest for a transparency mask.
pub fn RawDigest::new(compressed~ : Bool = false) -> RawDigest {
  { total: DngMd5::new(), compressed, last: false, done: false, }
}

///|
/// Append exactly one declared compressed payload, excluding TIFF alignment
/// bytes. Visit strips or tiles in directory order and JPEG tables last.
pub fn RawDigest::block(
  self : RawDigest,
  data : BytesView,
) -> Unit raise DngError {
  guard self.compressed && !self.done && data.length() > 0 else {
    raise InvalidOption("invalid compressed image digest block")
  }
  self.total.update(dng_md5(data))
}

///|
/// Hash uncropped rows with interleaved samples, without physical tile
/// padding. Select byte_codes for 8-bit data or a short linearization table.
pub fn RawDigest::rows(
  self : RawDigest,
  data : SampleData,
  width~ : Int32,
  planes~ : Int32,
  byte_codes~ : Bool = false,
) -> Unit raise DngError {
  guard !self.compressed &&
    !self.last &&
    !self.done &&
    width > 0 &&
    planes > 0 &&
    width <= data.length() / planes &&
    data.length() % (width * planes) == 0 else {
    raise InvalidOption("invalid image digest band")
  }
  let height = data.length() / (width * planes)
  self.total.tiles(data, width, height, planes, byte_codes)
  self.last = height % 256 != 0
}

///|
/// Return the 16-byte tag payload, optionally incorporating the full
/// transparency mask digest (not a semantic mask or thumbnail).
pub fn RawDigest::finish(
  self : RawDigest,
  mask? : Bytes,
) -> Bytes raise DngError {
  guard !self.done else { raise InvalidOption("image digest already finished") }
  self.done = true
  let digest = self.total.finish()
  if mask is Some(alpha) {
    guard !self.compressed && alpha.length() == 16 else {
      raise InvalidOption("invalid mask digest")
    }
    dng_md5(digest + alpha)
  } else {
    digest
  }
}

///|
// Lossy JPEG and JPEG XL digest the stored strips/tiles, in directory
// order, including the declared padding. JPEG XL uses this even if lossless.
fn DngFile::block_digest(file : DngFile) -> Bytes raise DngError {
  let total = RawDigest::new(compressed=true)
  let data = file.raw.file.data
  let layout = file.main.layout
  for i, start in layout.offsets {
    total.block(data[start:start + layout.counts[i]])
  }
  file.digest_jpeg_tables(total)
  total.finish()
}

///|
fn DngFile::digest_jpeg_tables(
  file : DngFile,
  total : RawDigest,
) -> Unit raise DngError {
  if file.main.meta.compression == 34892 &&
    file.raw.entries.get(347) is Some(at) &&
    file.raw.entry_count(at) > 0 {
    let (_, n, pos) = file.raw.field(347, [7])
    total.block(file.raw.file.data[pos:pos + n])
  }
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
    let pixels = file.main.unpack(file.raw.file.data)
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
fn DngFile::verify_image(file : DngFile) -> Array[DigestCheck] raise DngError {
  let mask = match file.digest_mask() {
    None => None
    Some((dir, info)) =>
      Some(file.decode_layer(dir, info, [], []).mask_digest())
  }
  file.image_checks(mask)
}

///|
async fn BigSource::verify_image(
  source : BigSource,
  file : DngFile,
) -> Array[DigestCheck] {
  let mask = match file.digest_mask() {
    None => None
    Some((dir, info)) => {
      let (layer, offsets) = source.load(dir, auxiliary=true)
      Some(file.decode_layer(layer, info, offsets, []).mask_digest())
    }
  }
  file.image_checks(mask)
}

///|
fn DngFile::check_report(
  file : DngFile,
  checks : Array[DigestCheck],
) -> (DngCompatibility, Array[DigestCheck]) raise DngError {
  // Only a complete inflate locates the verified zlib trailer. An image
  // digest already did that work and collected any decoding diagnostics.
  if checks.is_empty() && file.main.meta.compression == 8 {
    ignore(file.main.unpack(file.raw.file.data))
  }
  let meta = file.main.meta
  for image in meta.auxiliary {
    guard image.role is (Preview | Alternative) &&
      image.compression == 1 &&
      image.photometric == 6 &&
      image.sample_format == 1 &&
      image.samples_per_pixel == 3 &&
      image.bits is (8 | 16) else {
      continue
    }
    let (dir, _) = file.select_image(Some(image.index)) catch { _ => continue }
    if dir.nv21_bytes > 0 {
      continue
    }
    let uv = dir.nv16_offset(image, meta.make) catch { _ => 0 }
    meta.compatibility.issues.push({
      field: "image \{image.index}",
      message: if uv > 0 {
        "DJI preview reports 4:2:0, using padded NV16"
      } else if dir.implied_444(image.width, image.height, image.bits) {
        "uncompressed YCbCr without subsampling tag, using full-size 4:4:4 strip"
      } else {
        "uncompressed YCbCr preview, expecting TIFF sample arrangement"
      },
    })
  }
  (meta.compatibility, checks)
}

///|
/// Report reader compatibility and any stored main-image digests,
/// returning mismatches as data and raising DngError for malformed or
/// unsupported input. Use `verify_digests` to include embedded originals.
///
/// ```mbt check
/// test {
///   let (report, checks) = @moondng.check_dng(example_dng())
///   assert_eq(report.file_version, "1.7.0.0")
///   assert_true(checks.is_empty())
/// }
/// ```
pub fn check_dng(
  data : Bytes,
) -> (DngCompatibility, Array[DigestCheck]) raise DngError {
  let file = DngFile::open(data)
  let result = file.check_report(
    if file.root.has_image_digest() {
      file.verify_image()
    } else {
      []
    },
  )
  for (index, pos, n) in file.rgb_preview_headers(data.length().to_uint64()) {
    file.check_rgb_preview(index, data[pos.to_int():(pos + n).to_int()])
  }
  result
}

///|
/// Check compatibility and main-image digests using the BigTIFF size
/// and exact ranges in bytes. Mismatches are reported in the result.
/// Reader errors propagate and invalid or unsupported input raises DngError.
///
/// ```mbt check
/// async test {
///   let file = example_dng()
///   let (report, checks) = @moondng.check_dng_at(file.length().to_int64(), (
///     pos,
///     n,
///   ) => file[pos.to_int():pos.to_int() + n].to_owned())
///   assert_true(report.issues.is_empty())
///   assert_true(checks.is_empty())
/// }
/// ```
pub async fn check_dng_at(
  size : Int64,
  read_at : async (Int64, Int32) -> Bytes,
) -> (DngCompatibility, Array[DigestCheck]) {
  let (source, file) = open_big(size, read_at)
  let result = file.check_report(
    if file.root.has_image_digest() {
      source.verify_image(file)
    } else {
      []
    },
  )
  for (index, pos, n) in file.rgb_preview_headers(source.size) {
    if n <= source.remaining.to_uint64() {
      file.check_rgb_preview(index, source.read(pos, n)[:])
    }
  }
  result
}

///|
/// Check each stored RawImageDigest, NewRawImageDigest and
/// OriginalRawFileDigest, returning an empty array if none are present.
/// Mismatches are returned as data. Malformed or unsupported input raises
/// DngError.
///
/// ```mbt check
/// test {
///   let checks = @moondng.verify_digests(example_dng())
///   assert_eq(checks.map(c => c.matches), [true])
/// }
/// ```
pub fn verify_digests(data : Bytes) -> Array[DigestCheck] raise DngError {
  let (index, reserved) = TagIndex::open(data)
  let checks = if index.root.has_image_digest() {
    index.parse_image(reserved).verify_image()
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
/// Check all stored digests using the BigTIFF size and exact byte ranges.
/// An archive-only check skips sensor data and avoids inflating the
/// original. Mismatches are results, reader errors propagate and invalid
/// or unsupported input raises DngError.
///
/// ```mbt check
/// async test {
///   let file = example_dng()
///   let checks = @moondng.verify_digests_at(file.length().to_int64(), (pos, n) => {
///     file[pos.to_int():pos.to_int() + n].to_owned()
///   })
///   assert_eq(checks.map(c => c.tag), [50973])
/// }
/// ```
pub async fn verify_digests_at(
  size : Int64,
  read_at : async (Int64, Int32) -> Bytes,
) -> Array[DigestCheck] {
  let source = BigSource::new(size, read_at)
  let index = source.tag_index()
  let checks = if index.root.has_image_digest() {
    source.verify_image(source.parse_image(index))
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
