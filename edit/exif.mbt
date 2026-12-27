// SPDX-License-Identifier: Apache-2.0

///|
/// Camera, exposure and credit information for an exported photograph. Empty
/// strings and zero numeric values are omitted from the Exif block.
///
/// ```mbt check
/// test {
///   let shot : @edit.Caption = {
///     make: "",
///     model: "",
///     lens_make: "",
///     lens_model: "",
///     date: "",
///     offset: "",
///     artist: "A. Lee",
///     copyright: "",
///     exposure_time: 1.0 / 250.0,
///     f_number: 4.0,
///     iso: 100,
///     focal_length: 35.0,
///     focal_length_35mm: 50,
///   }
///   assert_true(shot.exif(800, 600).has_prefix(b"II"))
/// }
/// ```
pub(all) struct Caption {
  make : String
  model : String
  lens_make : String
  lens_model : String
  /// Exif form, "2026:12:25 18:30:00".
  date : String
  /// Distance to UTC, "+08:00".
  offset : String
  artist : String
  copyright : String
  /// Seconds.
  exposure_time : Double
  f_number : Double
  iso : Int32
  /// Millimeters.
  focal_length : Double
  focal_length_35mm : Int32
}

///|
priv enum ExifValue {
  Text(String)
  Raw(Bytes)
  Short(Int32)
  Long(Int32)
  Ratio(Int32, Int32)
}

///|
/// A fraction close to a positive number. Short exposures keep the usual
/// form of one over an integer.
fn ratio(value : Double) -> ExifValue {
  if value < 0.4 && value > 0.0 {
    let inverse = 1.0 / value
    if (inverse - inverse.round()).abs() < inverse * 0.001 && inverse < 1.0e9 {
      return Ratio(1, inverse.round().to_int())
    }
  }
  let mut below = 1
  while below < 1000000 &&
        (value * below.to_double() - (value * below.to_double()).round()).abs() >
        1.0e-6 * value * below.to_double() &&
        value * below.to_double() < 1.0e8 {
    below *= 10
  }
  Ratio((value * below.to_double()).round().to_int(), below)
}

///|
/// Append a directory with its values, little-endian. Returns the bytes for
/// a directory that starts at `offset` of the block.
fn directory(fields : Array[(Int32, ExifValue)], offset : Int32) -> Array[Byte] {
  let out : Array[Byte] = []
  let extra : Array[Byte] = []
  let end = offset + 2 + 12 * fields.length() + 4
  fn short(to : Array[Byte], v : Int32) {
    to.push(v.to_byte())
    to.push((v >> 8).to_byte())
  }

  fn long(to : Array[Byte], v : Int32) {
    short(to, v)
    short(to, v >> 16)
  }

  short(out, fields.length())
  for field in fields {
    let (tag, value) = field
    let data : Array[Byte] = []
    let (kind, count) = match value {
      Text(s) => {
        for b in @utf8.encode(s) {
          data.push(b)
        }
        data.push(0)
        (2, data.length())
      }
      Raw(b) => {
        for b in b {
          data.push(b)
        }
        (7, data.length())
      }
      Short(v) => {
        short(data, v)
        (3, 1)
      }
      Long(v) => {
        long(data, v)
        (4, 1)
      }
      Ratio(a, b) => {
        long(data, a)
        long(data, b)
        (5, 1)
      }
    }
    short(out, tag)
    short(out, kind)
    long(out, count)
    if data.length() <= 4 {
      while data.length() < 4 {
        data.push(0)
      }
      out.append(data)
    } else {
      long(out, end + extra.length())
      extra.append(data)
      if extra.length() % 2 == 1 {
        extra.push(0)
      }
    }
  }
  // No further directory.
  long(out, 0)
  out.append(extra)
  out
}

///|
/// Build the TIFF block for `JpegWriter::header` using the finished sRGB
/// picture's width and height in pixels. The block contains no location data.
///
/// Pass the original Exif tag and positive value as `sensitivity` to preserve
/// standard output sensitivity (34865), recommended exposure index (34866)
/// or ISO speed (34867). Otherwise the writer uses `iso` as the ISO speed.
///
/// ```mbt check
/// test {
///   let shot : @edit.Caption = {
///     make: "",
///     model: "",
///     lens_make: "",
///     lens_model: "",
///     date: "",
///     offset: "",
///     artist: "A. Lee",
///     copyright: "",
///     exposure_time: 1.0 / 250.0,
///     f_number: 4.0,
///     iso: 102400,
///     focal_length: 35.0,
///     focal_length_35mm: 50,
///   }
///   let writer = @edit.JpegWriter::new(800, 600)
///   let exif = shot.exif(800, 600, sensitivity=(34866, 102400U))
///   assert_true(exif != shot.exif(800, 600))
///   let header = writer.header(exif~)
///   assert_eq(header[3], b'\xe1')
/// }
/// ```
pub fn Caption::exif(
  self : Caption,
  width : Int32,
  height : Int32,
  sensitivity? : (Int32, UInt32),
) -> Bytes {
  let main : Array[(Int32, ExifValue)] = []
  let shot : Array[(Int32, ExifValue)] = []
  fn text(to : Array[(Int32, ExifValue)], tag : Int32, value : String) {
    if !value.is_empty() {
      to.push((tag, Text(value)))
    }
  }

  // Entries must be in ascending order of their tags.
  text(main, 0x010f, self.make)
  text(main, 0x0110, self.model)
  main.push((0x0112, Short(1)))
  main.push((0x0131, Text("moondng")))
  text(main, 0x0132, self.date)
  text(main, 0x013b, self.artist)
  text(main, 0x8298, self.copyright)
  main.push((0x8769, Long(0)))
  if self.exposure_time > 0.0 {
    shot.push((0x829a, ratio(self.exposure_time)))
  }
  if self.f_number > 0.0 {
    shot.push((0x829d, ratio(self.f_number)))
  }
  // Exif 2.32, Annex G. A bare 65535 may itself be a saturated reading.
  let (iso, tag) = match sensitivity {
    Some((tag, value)) if tag >= 0x8831 && tag <= 0x8833 && value > 0U =>
      (value, Some(tag))
    _ =>
      (
        self.iso.max(0).reinterpret_as_uint(),
        if self.iso > 65535 {
          Some(0x8833)
        } else {
          None
        },
      )
  }
  if iso > 0U {
    shot.push((0x8827, Short(iso.min(65535U).reinterpret_as_int())))
    if tag is Some(tag) {
      shot.push((0x8830, Short(tag - 0x8830)))
      shot.push((tag, Long(iso.reinterpret_as_int())))
    }
  }
  shot.push((0x9000, Raw(b"0232")))
  text(shot, 0x9003, self.date)
  text(shot, 0x9011, self.offset)
  if self.focal_length > 0.0 {
    shot.push((0x920a, ratio(self.focal_length)))
  }
  shot.push((0xa001, Short(1)))
  shot.push((0xa002, Long(width)))
  shot.push((0xa003, Long(height)))
  if self.focal_length_35mm > 0 {
    shot.push((0xa405, Short(self.focal_length_35mm)))
  }
  text(shot, 0xa433, self.lens_make)
  text(shot, 0xa434, self.lens_model)
  // The size of the first directory does not depend on the pointer in it.
  let start = 8 + directory(main, 8).length()
  main[main.length() - 1] = (0x8769, Long(start))
  let out : Array[Byte] = [
    b'I',
    b'I',
    42,
    0,
    8,
    0,
    0,
    0,
    ..directory(main, 8),
    ..directory(shot, start),
  ]
  Bytes::from_array(out)
}
