///|
test "binary PPM and truecolor PNG carry big-endian 16-bit samples" {
  let img = Image::{
    width: 2,
    height: 1,
    bits: 16,
    stage: SRGB,
    tone: Linear,
    alpha: None,
    preview: None,
    pixels: b"\x00\xff\x01\x00\xff\xff\x01\x03\xff\xff\x00\x00",
  }
  assert_eq(img.ppm_header(), b"P6\n2 1\n65535\n")
  assert_eq(
    img.ppm(),
    b"P6\n2 1\n65535\n\x00\xff\x01\x00\xff\xff\x01\x03\xff\xff\x00\x00",
  )
  let png = img.png()
  assert_true(png.has_prefix(b"\x89PNG\r\n\x1a\n\x00\x00\x00\x0dIHDR"))
  assert_eq(png[24].to_int(), 16)
  assert_eq(png[37:45].to_owned(), b"gAMA\x00\x01\x86\xa0")
  let start = 33 + 16 + 8
  assert_eq(png[start - 4:start].to_owned(), b"IDAT")
  let row = @zlib.decompress(png[start:png.length() - 16])
  assert_eq(row, b"\x01\x00\xff\x01\x00\xff\xff\x01\x04\xfe\xff\x01\x01")
  assert_true(png.has_suffix(b"IEND\xae\x42\x60\x82"))
  let rgba = { ..img, alpha: Some(b"\x00\x80\xff\x01"), }.png()
  assert_eq(rgba[25].to_int(), 6)
  let row = @zlib.decompress(rgba[start:rgba.length() - 16])
  assert_eq(
    row, b"\x01\x00\xff\x01\x00\xff\xff\x00\x80\x01\x04\xfe\xff\x01\x01\xff\x81",
  )
}

///|
test "8-bit sRGB PNG names its color space" {
  let img = Image::{
    width: 1,
    height: 1,
    bits: 8,
    stage: SRGB,
    tone: Natural,
    alpha: None,
    preview: None,
    pixels: b"\xf0\xab\x05",
  }
  assert_eq(img.ppm_header(), b"P6\n1 1\n255\n")
  assert_eq(img.ppm(), b"P6\n1 1\n255\n\xf0\xab\x05")
  assert_eq(img.png()[37:46].to_owned(), b"sRGB\x00\xae\xce\x1c\xe9")
}
