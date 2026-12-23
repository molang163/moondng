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
    return Some(parts[1])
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
  if info.compression == 7 {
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
fn PreviewColor::apply(
  self : PreviewColor,
  values : FixedArray[Double],
) -> (Double, Double, Double) {
  match self {
    Embedded(profile) => profile.apply(values)
    GrayGamma22 => {
      let y = @math.pow(values[0], 2.2)
      (y, y, y)
    }
    SRGB =>
      (srgb_decode(values[0]), srgb_decode(values[1]), srgb_decode(values[2]))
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
