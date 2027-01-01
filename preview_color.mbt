// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
priv enum PreviewColor {
  GrayGamma22
  SRGB
  AdobeRGB(Array[Double])
  ProPhoto(Array[Double])
  Embedded(IccProfile)
}

///|
// ICC.1 Annex B. Each APP2 carries a 1-based part number and the
// total part count. Other APP2 markers (e.g. MPF) are unrelated.
// Stop at the first SOS, before entropy data and any appended images.
fn JpegReader::preview_icc(self : JpegReader) -> BytesView? raise DngError {
  let parts : Map[Int32, BytesView] = Map([])
  let mut total = 0
  while true {
    let marker = self.marker()
    if marker == 0xda {
      break
    }
    let p = self.segment()
    if marker != 0xe2 || !p.has_prefix(b"ICC_PROFILE") {
      continue
    }
    guard p.length() > 14 && p[11] == 0 else {
      raise Invalid("invalid JPEG ICC APP2 header")
    }
    let index = p[12].to_int()
    let count = p[13].to_int()
    guard index >= 1 &&
      index <= count &&
      (total == 0 || total == count) &&
      !parts.contains(index) else {
      raise Invalid("invalid JPEG ICC APP2 sequence")
    }
    total = count
    parts[index] = p[14:]
  }
  if total == 0 {
    return None
  }
  guard parts.length() == total else {
    raise Invalid("incomplete JPEG ICC APP2 sequence")
  }
  if total == 1 {
    let profile = parts[1]
    // A Galaxy S24+ APP2 includes two zero bytes past the ICC payload.
    let end = profile.length() - 2
    if end >= 132 && icc_word(profile, 0) == end && profile[end:] == b"\x00\x00" {
      return Some(profile[:end])
    }
    return Some(profile)
  }
  // At most 255 segments of 65519 profile bytes each.
  let out = @buffer.Buffer()
  for i in 1..<=total {
    out.write_bytesview(parts[i])
  }
  Some(out.to_bytes()[:])
}

///|
// DNG 1.7.1 pp. 54–55. The IFD profile takes precedence over embedded
// JPEG markers. Only use PreviewColorSpace (including its defaults)
// when neither profile is present.
fn Ifd::preview_color(
  self : Ifd,
  layout : Storage,
  info : AuxiliaryInfo,
) -> PreviewColor raise DngError {
  guard info.preview is Some(preview) && info.photometric is (0 | 1 | 2 | 6) else {
    raise Unsupported("expected a rendered preview")
  }
  let gray = info.photometric is (0 | 1)
  let planes = if gray { 1 } else { 3 }
  guard info.samples_per_pixel == planes else {
    raise Invalid(
      "rendered preview channel count does not match photometric interpretation",
    )
  }
  if self.entries.contains(34675) {
    let (_, n, at) = self.field(34675, [7])
    guard n <= 134217728 else {
      raise Unsupported("preview ICC profile exceeds 128 MiB")
    }
    return Embedded(decode_icc(self.file.data[at:at + n].to_owned()[:], planes))
  }
  // A planar RGB strip is a single-channel codestream, not a profile
  // for all three channels of its enclosing preview.
  if info.compression == 52546 && layout.block_planes == planes {
    let declared = self.entries.contains(50970) && preview.color_space != 0
    if self.jxl_preview_space(layout, declared) is Some(space) {
      return space.color(planes)
    }
  }
  if info.compression is (7 | 34892) {
    let mut profile = None
    for i, offset in layout.offsets {
      let jpeg = JpegReader::open(
        self.file.data,
        offset,
        layout.counts[i],
        layout.width,
        layout.stored_rows(i, info.height),
        info.bits,
        planes=layout.block_planes,
        preview=true,
      )
      if jpeg.preview_icc() is Some(data) {
        guard profile is None || profile == Some(data) else {
          raise Invalid("conflicting JPEG ICC profiles in preview blocks")
        }
        profile = Some(data)
      }
    }
    if profile is Some(data) {
      return Embedded(decode_icc(data.to_owned()[:], planes))
    }
  }
  match preview.color_space {
    1 if gray => GrayGamma22
    2 if !gray => SRGB
    3 if !gray => AdobeRGB(rgb_table_to_srgb(1))
    4 if !gray => ProPhoto(rimm_to_srgb())
    1..<=4 => raise Invalid("PreviewColorSpace does not match preview channels")
    n => raise Unsupported("PreviewColorSpace \{n}")
  }
}

///|
#derive(Eq)
priv enum JxlPreviewSpace {
  Profile(Bytes)
  Encoding(@image.EnumColourEncoding)
}

///|
// ISO/IEC 18181-1 Annex E. Match the color encoding of the decoded samples.
// Prefer an explicit DNG preview tag over a generic enum, which may
// have been supplied by the compressor. All strips must agree.
fn Ifd::jxl_preview_space(
  self : Ifd,
  layout : Storage,
  declared : Bool,
) -> JxlPreviewSpace? raise DngError {
  let mut space = None
  for i, offset in layout.offsets {
    let stream = jxl_codestream(
      self.file.data[offset:offset + layout.counts[i]],
    )
    let bs = @bitstream.Bitstream::new_range(
      stream.data(),
      stream.start_offset(),
      stream.length(),
    )
    let metadata = @image.ImageHeader::parse(bs).metadata catch {
        _ => raise Invalid("invalid JPEG XL preview header")
      }
    let current : JxlPreviewSpace? = match metadata.colour_encoding {
      // For XYB with an ICC profile, decode_jxl returns linear gray or
      // linear sRGB. The ICC describes the input before XYB conversion.
      IccProfile(space) if metadata.xyb_encoded =>
        Some(
          Encoding({
            ..@image.EnumColourEncoding::srgb_linear(Relative),
            colour_space: space,
          }),
        )
      IccProfile(_) => {
        let profile = @color.decode_icc(@color.read_icc(bs)) catch {
          _ => raise Invalid("invalid JPEG XL preview ICC profile")
        }
        guard profile.length() <= 134217728 else {
          raise Unsupported("preview ICC profile exceeds 128 MiB")
        }
        Some(Profile(profile))
      }
      Enum(enc) if declared || enc.tf == Unknown => None
      Enum(enc) => Some(Encoding(enc))
    }
    guard i == 0 || current == space else {
      raise Invalid("conflicting JPEG XL color encodings in preview blocks")
    }
    space = current
  }
  space
}

///|
fn JxlPreviewSpace::color(
  self : JxlPreviewSpace,
  planes : Int32,
) -> PreviewColor raise DngError {
  let profile = match self {
    Profile(data) => data
    Encoding(enc) => {
      if planes == 3 && enc.is_srgb() {
        return SRGB
      }
      // The encoder for matrix/TRC profiles expects a defined RGB or
      // gray color space and a non-zero transfer exponent.
      guard enc.colour_space is (Rgb | Grey) && enc.tf != Unknown else {
        raise Unsupported("unknown JPEG XL preview color encoding")
      }
      if enc.tf is Gamma(g~, inverted~) &&
        (g <= 0 || (inverted && g > 10000000)) {
        raise Invalid("invalid JPEG XL preview gamma")
      }
      @color.colour_encoding_to_icc(enc)
    }
  }
  Embedded(decode_icc(profile[:], planes))
}

///|
// ISO 22028-2 ROMM RGB uses a linear toe below encoded 1/32.
fn prophoto_decode(x : Double) -> Double {
  if x < 1.0 / 32.0 {
    x / 16.0
  } else {
    @math.pow(x, 1.8)
  }
}

///|
// Inputs are normalized gray or RGB after any YCbCr conversion.
// Leave out-of-gamut linear RGB intact until output quantization.
fn PreviewColor::apply(self : PreviewColor, values : FixedArray[Double]) -> RGB {
  match self {
    Embedded(profile) => profile.apply(values)
    GrayGamma22 => {
      let y = @math.pow(values[0], 2.2)
      RGB(y, y, y)
    }
    SRGB =>
      RGB(
        srgb_decode(values[0]),
        srgb_decode(values[1]),
        srgb_decode(values[2]),
      )
    AdobeRGB(m) =>
      matrix_rgb(
        m,
        @math.pow(values[0], 563.0 / 256.0),
        @math.pow(values[1], 563.0 / 256.0),
        @math.pow(values[2], 563.0 / 256.0),
      )
    ProPhoto(m) =>
      matrix_rgb(
        m,
        prophoto_decode(values[0]),
        prophoto_decode(values[1]),
        prophoto_decode(values[2]),
      )
  }
}
