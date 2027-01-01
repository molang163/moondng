// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// Mosaic patterns start at the active area's top left. XTrans contains
/// the actual 6×6 row-major filter codes (red 0, green 1, blue 2).
#derive(Debug)
pub(all) enum Sensor {
  Bayer(@dng.Bayer)
  XTrans(Array[Int32])
  Monochrome
  LinearRGB
}

///|
/// Minimum information for creating an image without a template.
/// ColorMatrix1 maps XYZ to camera coordinates, in row-major order.
pub struct Camera {
  sensor : Sensor
  model : String
  make : String
  color_matrix : Array[Double]
  neutral : Array[Double]
  illuminant : Int32
  orientation : Int32
  black : Array[Double]?
  white : Array[Double]?
  noise_profile : Array[Double]?
  active : @dng.Rect?
  crop : @dng.Rect?
}

///|
/// For color images supply a 3×3 matrix, a positive three-component
/// AsShotNeutral, and the calibration light source (default 21, D65).
/// active and crop are both in full, unrotated sensor coordinates.
/// Without an explicit crop, leave two pixels for CFA interpolation on
/// each edge when the sensor is large enough. The stored samples are intact.
pub fn Camera::new(
  model : String,
  sensor : Sensor,
  make~ : String = "",
  color_matrix~ : Array[Double] = [],
  neutral~ : Array[Double] = [],
  illuminant~ : Int32 = 21,
  orientation~ : Int32 = 1,
  black? : Array[Double],
  white? : Array[Double],
  noise_profile? : Array[Double],
  active? : @dng.Rect,
  crop? : @dng.Rect,
) -> Camera {
  {
    model,
    sensor,
    make,
    color_matrix,
    neutral,
    illuminant,
    orientation,
    black,
    white,
    noise_profile,
    active,
    crop,
  }
}

///|
fn Sensor::shape(self : Sensor) -> (Int32, Int32) {
  match self {
    Bayer(_) => (1, 2)
    XTrans(_) => (1, 6)
    Monochrome => (1, 0)
    LinearRGB => (3, 0)
  }
}

///|
fn Sensor::pattern(self : Sensor) -> Bytes raise @dng.DngError {
  match self {
    Bayer(order) if order.is_bayer() =>
      Bytes::from_array(
        Array::makei(4, i => order.channel(i % 2, i / 2).to_byte()),
      )
    XTrans(codes) if @dng.is_xtrans(codes) =>
      Bytes::from_array(codes.map(c => c.to_byte()))
    _ => raise @dng.InvalidOption("invalid Bayer or X-Trans layout")
  }
}

///|
fn Container::levels(
  self : Container,
  l : Layout,
  black : Array[Double]?,
  white : Array[Double]?,
  noise_profile : Array[Double]?,
  colors : Int32,
  repeat : Array[Int32],
) -> Unit raise @dng.DngError {
  let raw = self.raw.fields
  let le = self.le
  let max_white = if l.float {
    4294967295.0
  } else {
    (0xffffffffU >> (32 - l.bits)).to_double()
  }
  let levels = white.unwrap_or(
    Array::make(l.planes, if l.float { 1.0 } else { max_white }),
  )
  guard levels.length() == l.planes &&
    levels.all(w => w >= 1.0 && w <= max_white && w.to_uint().to_double() == w) else {
    raise @dng.InvalidOption(
      "expected one integer white level per stored plane",
    )
  }
  raw[50717] = longs(le, levels.map(v => v.to_uint().reinterpret_as_int()))
  let base = black.unwrap_or(Array::make(l.planes, 0.0))
  let dim = if base.length() == l.planes { [1, 1] } else { repeat }
  guard dim.length() == 2 &&
    dim[0] > 0 &&
    dim[1] > 0 &&
    base.length() == dim[0] * dim[1] * l.planes else {
    raise @dng.InvalidOption(
      "black level count does not match the repeat pattern",
    )
  }
  for i, v in base {
    guard v >= 0.0 && v < levels[i % l.planes] else {
      raise @dng.InvalidOption("black level outside sensor range")
    }
  }
  raw[50713] = shorts(le, dim)
  raw[50714] = rationals(le, base)
  if noise_profile is Some(a) {
    guard a.length() == 2 || a.length() == 2 * colors else {
      raise @dng.InvalidOption("expected one noise pair or one per color plane")
    }
    let buf = @buffer.Buffer()
    for i, x in a {
      guard x.is_finite() && (if i % 2 == 0 { x > 0.0 } else { x >= 0.0 }) else {
        raise @dng.InvalidOption("invalid noise scale or offset")
      }
      if le {
        buf.write_double_le(x)
      } else {
        buf.write_double_be(x)
      }
    }
    raw[51041] = Field(12, a.length(), buf.to_bytes()[:])
  }
}

///|
fn inside(a : @dng.Rect, b : @dng.Rect) -> Bool {
  a.width > 0 &&
  a.height > 0 &&
  a.x >= b.x &&
  a.y >= b.y &&
  a.x <= b.x + b.width - a.width &&
  a.y <= b.y + b.height - a.height
}

///|
fn Camera::container(
  self : Camera,
  l : Layout,
) -> Container raise @dng.DngError {
  guard self.orientation >= 1 && self.orientation <= 8 else {
    raise @dng.InvalidOption("expected Orientation 1–8")
  }
  let fields = {
    254: longs(true, [0]),
    256: longs(true, [l.width]),
    257: longs(true, [l.height]),
    262: shorts(true, [if l.cfa_w == 0 { 34892 } else { 32803 }]),
    272: ascii(self.model),
    274: shorts(true, [self.orientation]),
    50708: ascii(
      if self.make.is_empty() || self.model.has_prefix(self.make) {
        self.model
      } else {
        self.make + " " + self.model
      },
    ),
  }
  if !self.make.is_empty() {
    fields[271] = ascii(self.make)
  }
  if l.cfa_w > 0 {
    fields[33421] = shorts(true, [l.cfa_h, l.cfa_w])
    fields[33422] = bytes(self.sensor.pattern())
  }
  let colors = if self.sensor is Monochrome { 1 } else { 3 }
  if colors == 3 {
    guard self.color_matrix.length() == 9 &&
      self.neutral.length() == 3 &&
      self.neutral.all(x => x >= 0.000001) &&
      (
        (self.illuminant >= 0 && self.illuminant <= 4) ||
        (self.illuminant >= 9 && self.illuminant <= 24)
      ) else {
      raise @dng.InvalidOption(
        "color cameras need a 3×3 ColorMatrix1, three AsShotNeutral values and a standard illuminant",
      )
    }
    fields[50721] = rationals(true, self.color_matrix, signed=true)
    fields[50728] = rationals(true, self.neutral)
    fields[50778] = shorts(true, [self.illuminant])
  } else if !self.color_matrix.is_empty() || !self.neutral.is_empty() {
    raise @dng.InvalidOption(
      "monochrome DNG cannot carry a color matrix or white balance",
    )
  }
  let full = @dng.Rect::{ x: 0, y: 0, width: l.width, height: l.height, }
  let active = self.active.unwrap_or(full)
  guard inside(active, full) else {
    raise @dng.InvalidOption("ActiveArea outside image")
  }
  if active != full {
    fields[50829] = longs(true, [
      active.y,
      active.x,
      active.y + active.height,
      active.x + active.width,
    ])
  }
  let margin = if l.cfa_w > 0 && active.width > 4 && active.height > 4 {
    2
  } else {
    0
  }
  let crop = self.crop.unwrap_or({
    x: active.x + margin,
    y: active.y + margin,
    width: active.width - margin * 2,
    height: active.height - margin * 2,
  })
  guard inside(crop, active) else {
    raise @dng.InvalidOption("crop outside ActiveArea")
  }
  fields[50719] = longs(true, [crop.x - active.x, crop.y - active.y])
  fields[50720] = longs(true, [crop.width, crop.height])
  let raw = Directory::{ id: 8, next: 0, fields, }
  let file = Container::{
    dirs: [raw],
    raw,
    le: true,
    mask: None,
    movable_notes: true,
  }
  file.levels(l, self.black, self.white, self.noise_profile, colors, [
    l.cfa_h.max(1),
    l.cfa_w.max(1),
  ])
  file
}
