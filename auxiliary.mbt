// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// One auxiliary image decoded independently of the main sensor. `data`
/// contains unrotated, unscaled samples (grayscale or RGB for DCT JPEG,
/// RGB for NV21 previews).
/// For reduced RAW and enhanced layers, `camera_image` shares these samples
/// and supports the usual RAW development controls.
///
/// ```mbt check
/// test {
///   let layer = @moondng.decode_auxiliary(example_dng(), index=0)
///   assert_eq(layer.data.length(), 3)
///   assert_true(layer.camera_image is None)
/// }
/// ```
pub struct AuxiliaryImage {
  info : AuxiliaryInfo
  data : SampleData
  camera_image : RawImage?
  priv reference : (Metadata, Lens)?
  priv color : Result[(PreviewColor, Chroma?), DngError]?
}

///|
fn DngFile::select_image(
  self : DngFile,
  index : Int32?,
) -> (Ifd, AuxiliaryInfo) raise DngError {
  let m = self.main.meta
  let i = match index {
    Some(i) => i
    None =>
      match m.preferred_preview() {
        Some(i) => i
        None => raise InvalidOption("no primary preview in this DNG")
      }
  }
  guard i >= 0 && i < m.auxiliary.length() else {
    raise InvalidOption("auxiliary image index out of range")
  }
  let info = m.auxiliary[i]
  if info.role is (Preview | Alternative) && info.preview is None {
    raise Invalid("invalid preview color or gain")
  }
  guard info.width > 0 && info.height > 0 else {
    raise Invalid("empty auxiliary image")
  }
  guard fits_image_size(info.width, info.height) &&
    info.samples_per_pixel <= MAX_IMAGE_SAMPLES / info.height / info.width else {
    raise Unsupported("auxiliary image too large")
  }
  guard info.orientation >= 1 && info.orientation <= 8 else {
    raise Invalid("invalid auxiliary image Orientation")
  }
  for dir in self.other {
    if dir.position == info.ifd_offset {
      return (dir, info)
    }
  }
  raise Invalid("missing auxiliary directory")
}

///|
// Pixel ranges for an in-memory TIFF were registered by raw_ifds. For
// random access the original ranges were checked before compaction.
fn Ifd::auxiliary_ranges(
  self : Ifd,
  reserved : Array[(Int32, Int32)],
) -> Array[(Int32, Int32)] raise DngError {
  if !reserved.is_empty() {
    return reserved
  }
  let ranges = [(0, if self.big { 16 } else { 8 })]
  self.reserve_metadata(ranges, compact=true)
  ranges
}

///|
fn DngFile::camera_layer(
  self : DngFile,
  dir : Ifd,
  info : AuxiliaryInfo,
  source_offsets : Array[UInt64],
) -> Parsed raise DngError {
  let m = self.main.meta
  let enhanced = info.role == Enhanced
  if enhanced {
    guard info.photometric == 34892 &&
      info.samples_per_pixel == m.color_planes &&
      (
        (info.sample_format == 1 && info.bits == 16) ||
        (info.sample_format == 3 && info.bits is (16 | 24 | 32))
      ) else {
      raise Invalid(
        "enhanced image requires LinearRaw in the main camera color space",
      )
    }
    // DNG 1.7.1 recommends this tag. When present the string must be non-null.
    if dir.entries.contains(51182) && info.enhance_params.is_empty() {
      raise Invalid("empty or invalid EnhanceParams")
    }
  } else if !(info.role is (Preview | Alternative)) {
    raise Invalid("unexpected camera data in a mask or depth IFD")
  }
  let layer = parse_ifds(
    self.root,
    dir,
    dir.auxiliary_ranges(self.reserved),
    capture=m.capture,
    registered_preview=!self.reserved.is_empty(),
    parent?=if enhanced { Some(m) } else { None },
    profile_source=if dir.entries.contains(52525) { dir } else { self.raw },
    preview_gain=match info.preview {
      Some(p) => p.raw_to_preview_gain
      None => 1.0
    },
    extra=self.extra,
    source_offsets~,
  )
  let a = layer.meta
  if enhanced {
    guard a.linearization_entries == 0 &&
      a.black_delta_h.is_empty() &&
      a.black_delta_v.is_empty() &&
      a.black.all(x => x == a.black[0]) &&
      (a.sample_format == 1 || a.black[0] == 0.0) else {
      raise Invalid(
        "enhanced samples must be linear with a common integer black level",
      )
    }
  }
  {
    ..layer,
    meta: {
      ..a,
      orientation: info.orientation,
      auxiliary: m.auxiliary,
      compatibility: m.compatibility,
    },
  }
}

///|
fn Ifd::plain_header(
  dir : Ifd,
  main : Parsed,
  info : AuxiliaryInfo,
  reserved : Array[(Int32, Int32)],
  source_offsets : Array[UInt64],
) -> Parsed raise DngError {
  let (layout, predictor) = dir.plain_layout(
    main.meta,
    info,
    reserved,
    source_offsets,
  )
  let meta = {
    ..main.meta,
    width: info.width,
    height: info.height,
    bits: info.bits,
    sample_format: info.sample_format,
    compression: info.compression,
    predictor,
    little_endian: dir.file.le,
    samples_per_pixel: info.samples_per_pixel,
    bayer: NoCFA,
    row_interleave_factor: 1,
    column_interleave_factor: 1,
    sub_tile_rows: 1,
    sub_tile_cols: 1,
  }
  { ..main, meta, layout, }
}

///|
fn Ifd::plain_layout(
  dir : Ifd,
  main : Metadata,
  info : AuxiliaryInfo,
  reserved : Array[(Int32, Int32)],
  source_offsets : Array[UInt64],
  header_only~ : Bool = false,
) -> (Storage, Int32) raise DngError {
  let w = info.width
  let h = info.height
  let bits = info.bits
  let photo = info.photometric
  let n = info.samples_per_pixel
  let format = info.sample_format
  let compression = info.compression
  let alpha = info.role is (Transparency | ReducedTransparency)
  let depth = info.role is (Depth | ReducedDepth)
  let preview = info.role is (Preview | Alternative)
  if alpha {
    guard photo == 4 && n == 1 else {
      raise Invalid("expected a single-channel transparency mask")
    }
    if info.role == Transparency && (main.width != w || main.height != h) {
      raise Invalid("transparency dimensions do not match a RAW image")
    }
  } else if depth {
    guard photo == 51177 && n == 1 && format == 1 && bits is (8 | 16) else {
      raise Invalid("expected an 8- or 16-bit unsigned depth map")
    }
  } else {
    guard preview &&
      ((photo is (0 | 1) && n == 1) || (photo is (2 | 6) && n == 3)) else {
      raise Invalid("invalid preview photometric interpretation or plane count")
    }
    guard photo != 6 ||
      compression == 7 ||
      (compression == 1 && format == 1 && bits is (8 | 16)) else {
      raise Unsupported("expected JPEG or uncompressed 8/16-bit YCbCr")
    }
    guard photo != 0 ||
      compression == 52546 ||
      (compression == 1 && format == 1 && bits is (8 | 16)) else {
      raise Invalid("expected JPEG XL or uncompressed 8/16-bit WhiteIsZero")
    }
  }
  let planar = dir.scalar(284, default=1)
  guard planar is (1 | 2) && dir.scalar(266, default=1) == 1 else {
    raise Unsupported("invalid auxiliary layout or FillOrder")
  }
  let depths = if dir.nv21_bytes > 0 { [8, 8, 8] } else { dir.ints(258, n) }
  // A nonconforming 8/0/8 tag occurs on otherwise complete RGB thumbnails.
  // Accept it only when the contiguous uncompressed byte count proves RGB8.
  if !depths.all(x => x == bits) {
    guard photo == 2 &&
      compression == 1 &&
      planar == 1 &&
      depths == [8, 0, 8] &&
      dir.entries.contains(279) &&
      dir.scalar(279) == w * h * 3 else {
      raise Unsupported("unequal preview sample depths")
    }
  }
  if dir.entries.contains(339) && !dir.ints(339, n).all(x => x == format) {
    raise Unsupported("mixed auxiliary sample formats")
  }
  let integer = format == 1 && bits >= 8 && bits <= 32
  let float = format == 3 && bits is (16 | 24 | 32)
  let valid = match compression {
    1 => integer || float
    7 => integer && bits <= 16
    8 => float || (integer && (bits is (8 | 16 | 32) || alpha || depth))
    34892 => preview && integer && bits == 8 && photo is (1 | 2)
    52546 => (integer && bits <= 16) || (float && bits == 16)
    _ => false
  }
  guard valid else {
    raise Unsupported(
      "auxiliary compression \{compression}, format \{format}, \{bits} bits",
    )
  }
  let baseline_preview = compression == 7 && bits == 8 && photo is (1 | 2 | 6)
  let chroma = if photo == 6 {
    Some(dir.chroma(info, planar == 2, main.make))
  } else {
    None
  }
  let predictor = dir.scalar(317, default=1)
  if predictor != 1 {
    guard compression == 8 else { raise Invalid("Predictor requires Deflate") }
    guard (integer && predictor is (2 | 34892 | 34893)) ||
      (float && predictor is (3 | 34894 | 34895)) else {
      raise Unsupported("invalid auxiliary Predictor")
    }
  }
  let active = Rect::{ x: 0, y: 0, width: w, height: h, }
  // For a preview hint inspect JPEG headers but do not enter other codecs.
  let (layout, _, _) = dir.layout(
    w,
    h,
    bits,
    compression,
    active,
    dir.auxiliary_ranges(reserved),
    n,
    planar == 2,
    format,
    source_offsets,
    registered_preview=!reserved.is_empty(),
    baseline_preview~,
    skip_payload=header_only && compression != 7,
    chroma?,
  )
  (layout, predictor)
}

///|
fn DngFile::decode_layer(
  self : DngFile,
  dir : Ifd,
  info : AuxiliaryInfo,
  source_offsets : Array[UInt64],
  masks : Array[SemanticMask],
) -> AuxiliaryImage raise DngError {
  if info.is_raw() || info.role == Enhanced {
    let parsed = self.camera_layer(dir, info, source_offsets)
    let masks = masks.map(m => { ..m, active: parsed.meta.active, })
    let raw = { ..parsed, masks, }.decode_image(dir.file.data)
    return {
      info,
      data: raw.data,
      camera_image: Some(raw),
      reference: None,
      color: None,
    }
  }
  let mut color = None
  let data = if info.role == Semantic {
    guard !info.semantic_name.is_empty() else {
      raise Invalid("missing SemanticName")
    }
    dir.semantic_mask(
      info.semantic_name,
      self.main,
      MAX_IMAGE_PIXELS,
      source_offsets,
      self.reserved,
    ).data
  } else {
    ignore(self.root.version(1, 1, false, info.compression, info.sample_format))
    let layer = dir.plain_header(self.main, info, self.reserved, source_offsets)
    let layout = layer.layout
    let data = if dir.nv21_bytes > 0 {
      let start = layout.offsets[0]
      U16(
        unpack_nv21(
          dir.file.data[start:start + dir.nv21_bytes],
          info.width,
          info.height,
        ),
      )
    } else if info.compression == 1 && layout.chroma is Some(k) && k.sx > 1 {
      U16(k.unpack_cells(dir.file, layout, info))
    } else {
      layer.unpack(dir.file.data)
    }
    let rgb8 = layout.baseline_preview || dir.nv21_bytes > 0
    if rgb8 && layout.chroma is Some(k) && data is U16(samples) {
      k.convert8(samples)
    }
    if info.role is (Transparency | ReducedTransparency) && data is F32(a) {
      for v in a {
        guard v >= 0.0 && v <= 1.0 else {
          raise Invalid("transparency sample outside [0, 1]")
        }
      }
    }
    if info.preview is Some(_) {
      // A raw-code export is still useful if the embedded profile is unsupported.
      let chroma = if rgb8 { None } else { layout.chroma }
      color = Some(
        Ok((dir.preview_color(layout, info), chroma)) catch {
          e => Err(e)
        },
      )
    }
    data
  }
  // Reduced masks can be extracted without a matching RAW, but cannot
  // borrow the geometry of the full image for alignment or compositing.
  let reference = if info.role == ReducedTransparency {
    None
  } else {
    Some((self.main.meta, self.main.lens))
  }
  { info, data, camera_image: None, reference, color, }
}

///|
/// Decode one auxiliary image by its zero-based index in `Metadata.auxiliary`,
/// or omit `index` for the preferred primary preview. Alternatives require
/// an explicit index.
///
/// An invalid index or missing default preview raises `InvalidOption`.
/// Malformed input raises `Invalid`, and unsupported encodings or sizes
/// raise `Unsupported`.
///
/// ```mbt check
/// test {
///   let preview = @moondng.decode_auxiliary(example_dng())
///   assert_eq(preview.info.index, 0)
/// }
/// ```
pub fn decode_auxiliary(
  data : Bytes,
  index? : Int32,
) -> AuxiliaryImage raise DngError {
  let file = DngFile::open(data)
  let (dir, info) = file.select_image(index)
  let masks = if info.is_raw() {
    semantic_masks(
      file.other,
      file.main.mask_names(),
      file.main,
      reserved=file.reserved,
    )
  } else {
    []
  }
  let layer = file.decode_layer(dir, info, [], masks)
  if info.reduced_partner(file.main.meta.auxiliary) is Some(index) {
    let (partner, selected) = file.select_image(Some(index))
    let reference = file.camera_layer(partner, selected, [])
    return { ..layer, reference: Some((reference.meta, reference.lens)), }
  }
  layer
}

///|
/// Decode an auxiliary image by index or the preferred preview from a BigTIFF
/// of `size` bytes. The reader must return exactly the requested byte count
/// at each absolute byte offset.
///
/// Reader errors propagate. Bad selections raise `InvalidOption`, short reads
/// or malformed input raise `Invalid`, and unsupported formats or sizes
/// raise `Unsupported`.
///
/// ```mbt check
/// async test {
///   let file = example_dng()
///   let preview = @moondng.decode_auxiliary_at(
///     file.length().to_int64(),
///     (pos, n) => file[pos.to_int():pos.to_int() + n].to_owned(),
///     index=0,
///   )
///   assert_eq((preview.info.width, preview.info.height), (1, 1))
/// }
/// ```
pub async fn decode_auxiliary_at(
  size : Int64,
  read_at : async (Int64, Int32) -> Bytes,
  index? : Int32,
) -> AuxiliaryImage {
  let (source, file) = open_big(size, read_at)
  let (dir, info) = file.select_image(index)
  let (image, offsets) = source.load(dir, auxiliary=true)
  let masks = if info.is_raw() {
    source.masks(file.other, file.main)
  } else {
    []
  }
  let layer = file.decode_layer(image, info, offsets, masks)
  if info.reduced_partner(file.main.meta.auxiliary) is Some(index) {
    let (partner, selected) = file.select_image(Some(index))
    let (raw, original) = source.load(partner, auxiliary=true)
    let reference = file.camera_layer(raw, selected, original)
    return { ..layer, reference: Some((reference.meta, reference.lens)), }
  }
  layer
}
