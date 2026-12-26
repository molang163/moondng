// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// Row-major color filter pattern at the top left of ActiveArea.
/// NoCFA indicates LinearRaw, including a single monochrome plane.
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
pub impl ToJson for Bayer with fn to_json(self) {
  ToJson::to_json(Show::to_string(self))
}

///|
/// RGB channel for a rectangular 2x2 Bayer array, or -1 for other layouts.
/// Use Metadata::color_at for an arbitrary CFA, including X-Trans.
/// x and y are relative to the active area, before cropping or rotation.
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
/// Pixel rectangle in unrotated, full sensor coordinates.
#derive(Eq, Debug, ToJson)
pub(all) struct Rect {
  x : Int32
  y : Int32
  width : Int32
  height : Int32
}

///|
/// TIFF orientation expressed as output pixel strides while scanning
/// a cropped source left to right. This avoids a second rotated image.
pub struct Layout {
  width : Int32
  height : Int32
  origin : Int32
  step_x : Int32
  step_y : Int32
}

///|
/// Return the final display layout, or None for invalid geometry.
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
