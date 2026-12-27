// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// Row-major color filter pattern at the top left of ActiveArea.
/// NoCFA indicates LinearRaw, including a single monochrome plane.
///
/// ```mbt check
/// test {
///   let meta = @moondng.inspect_dng(example_dng())
///   assert_eq(meta.bayer, @moondng.RGGB)
/// }
/// ```
#derive(Eq, Debug)
pub(all) enum Bayer {
  RGGB
  GRBG
  GBRG
  BGGR
  XTrans
  OtherCFA
  NoCFA
}

///|
/// Write the filter pattern name as it appears in the Bayer enum.
///
/// ```mbt check
/// test {
///   assert_eq(Show::to_string(@moondng.GRBG), "GRBG")
/// }
/// ```
pub impl Show for Bayer with fn output(self, logger) {
  logger.write_string(
    match self {
      RGGB => "RGGB"
      GRBG => "GRBG"
      GBRG => "GBRG"
      BGGR => "BGGR"
      XTrans => "XTrans"
      OtherCFA => "OtherCFA"
      NoCFA => "NoCFA"
    },
  )
}

///|
/// Encode the filter pattern name as a JSON string.
///
/// ```mbt check
/// test {
///   assert_true(ToJson::to_json(@moondng.BGGR) is String("BGGR"))
/// }
/// ```
pub impl ToJson for Bayer with fn to_json(self) {
  ToJson::to_json(Show::to_string(self))
}

///|
/// Return 0 for red, 1 for green or 2 for blue on a rectangular 2×2
/// Bayer array, and −1 for other layouts. Coordinates start at the active
/// area origin before cropping or rotation. Use Metadata::color_at for
/// other patterns such as X-Trans.
///
/// ```mbt check
/// test {
///   assert_eq(@moondng.GRBG.channel(1, 0), 0)
///   assert_eq(@moondng.XTrans.channel(1, 0), -1)
/// }
/// ```
pub fn Bayer::channel(self : Bayer, x : Int32, y : Int32) -> Int32 {
  let site = self.phase(x, y)
  if site < 0 {
    return -1
  }
  (site & 1) + (site >> 1)
}

///|
fn Bayer::phase(self : Bayer, x : Int32, y : Int32) -> Int32 {
  // The red site has parity (0,0), (1,0), (0,1) or (1,1) respectively.
  // The number of axes on which a site differs gives its channel.
  let red = match self {
    RGGB => 0
    GRBG => 1
    GBRG => 2
    BGGR => 3
    NoCFA | XTrans | OtherCFA => return -1
  }
  (((y & 1) << 1) | (x & 1)) ^ red
}

///|
/// A rectangle in unrotated sensor pixels, with (x, y) at its top left.
///
/// ```mbt check
/// test {
///   let crop : @moondng.Rect = { x: 8, y: 6, width: 4, height: 3, }
///   assert_eq(crop.sensor_position(0, 0, 1), Some((8, 6)))
/// }
/// ```
#derive(Eq, Debug, ToJson)
pub(all) struct Rect {
  x : Int32
  y : Int32
  width : Int32
  height : Int32
}

///|
/// Output dimensions and pixel strides for a TIFF orientation. For each
/// crop-local (x, y), write to `origin + x * step_x + y * step_y` to avoid
/// a second rotation pass.
///
/// ```mbt check
/// test {
///   let crop : @moondng.Rect = { x: 8, y: 6, width: 4, height: 3, }
///   let layout = crop.layout(6).unwrap()
///   assert_eq(layout.origin + layout.step_x, 5)
/// }
/// ```
pub struct Layout {
  width : Int32
  height : Int32
  origin : Int32
  step_x : Int32
  step_y : Int32
}

///|
/// Return the display layout for TIFF orientation 1–8. Returns None for
/// invalid dimensions, a pixel count above Int32 range or an invalid orientation.
///
/// ```mbt check
/// test {
///   let crop : @moondng.Rect = { x: 8, y: 6, width: 4, height: 3, }
///   let rotated = crop.layout(6).unwrap()
///   assert_eq((rotated.width, rotated.height), (3, 4))
/// }
/// ```
pub fn Rect::layout(self : Rect, orientation : Int32) -> Layout? {
  let w = self.width
  let h = self.height
  guard w > 0 && h > 0 && w <= 0x7fff_ffff / h else { return None }
  let last = w * h - 1
  let (origin, step_x, step_y) = match orientation {
    1 => (0, 1, w)
    2 => (w - 1, -1, w)
    3 => (last, -1, -w)
    4 => (last - w + 1, 1, -w)
    5 => (0, h, 1)
    6 => (h - 1, h, -1)
    7 => (last, -h, -1)
    8 => (last - h + 1, -h, 1)
    _ => return None
  }
  let (width, height) = if orientation >= 5 { (h, w) } else { (w, h) }
  Some({ width, height, origin, step_x, step_y, })
}

///|
/// Map a zero-based pixel of the oriented image back to full sensor coordinates.
/// This handles integer crops only. For a rendered image including scale,
/// fractional crops or lens corrections use RawImage::source_position.
/// Returns None for an invalid layout or a pixel outside the oriented crop.
///
/// ```mbt check
/// test {
///   let crop : @moondng.Rect = { x: 8, y: 6, width: 4, height: 3, }
///   assert_eq(crop.sensor_position(0, 0, 6), Some((8, 8)))
/// }
/// ```
pub fn Rect::sensor_position(
  self : Rect,
  x : Int32,
  y : Int32,
  orientation : Int32,
) -> (Int32, Int32)? {
  guard self.layout(orientation) is Some(layout) &&
    x >= 0 &&
    x < layout.width &&
    y >= 0 &&
    y < layout.height else {
    return None
  }
  let (u, v) = if orientation >= 5 { (y, x) } else { (x, y) }
  let sx = if layout.step_x < 0 { self.width - 1 - u } else { u }
  let sy = if layout.step_y < 0 { self.height - 1 - v } else { v }
  Some((self.x + sx, self.y + sy))
}
