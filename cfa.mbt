// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
priv struct Cfa {
  kind : Bayer
  dim : Array[Int32]
  pattern : Array[Int32]
  colors : Array[Int32]
  layout : Int32
}

///|
/// Return true for the four rectangular 2×2 Bayer patterns.
///
/// ```mbt check
/// test {
///   assert_true(@moondng.RGGB.is_bayer())
///   assert_false(@moondng.XTrans.is_bayer())
/// }
/// ```
pub fn Bayer::is_bayer(self : Bayer) -> Bool {
  self is (RGGB | GRBG | GBRG | BGGR)
}

///|
/// Filter color at a mosaic site, relative to the origin after list 2.
/// Use RawImage::mosaic_site to translate stored coordinates. The codes
/// 0..6 mean red, green, blue, cyan, magenta, yellow and white respectively.
/// Returns None for LinearRaw or a site outside the active area.
///
/// ```mbt check
/// test {
///   let meta = @moondng.inspect_dng(example_dng())
///   assert_eq(meta.color_at(1, 1), Some(2))
/// }
/// ```
pub fn Metadata::color_at(self : Metadata, x : Int32, y : Int32) -> Int32? {
  guard self.bayer != NoCFA &&
    x >= 0 &&
    y >= 0 &&
    x < self.active.width &&
    y < self.active.height else {
    return None
  }
  let cols = self.cfa_repeat_dim[1]
  Some(self.cfa_pattern[y % self.cfa_repeat_dim[0] * cols + x % cols])
}

///|
/// Recognize a 6×6 row-major X-Trans pattern, including translations and a
/// swap of red and blue. TIFF codes are 0 for red, 1 for green and 2 for blue.
pub fn is_xtrans(pattern : Array[Int32]) -> Bool {
  guard pattern.length() == 36 else { return false }
  let cell = [0, 1, 0, 1, 2, 1, 1, 0, 1]
  for oy in 0..<3 {
    for ox in 0..<3 {
      for swap in 0..<2 {
        let mut matches = true
        for i, code in pattern {
          let x = i % 6 + ox
          let y = i / 6 + oy
          let c = cell[y % 3 * 3 + x % 3]
          if code != (if (x / 3 + y / 3 + swap) % 2 == 0 { c } else { 2 - c }) {
            matches = false
            break
          }
        }
        if matches {
          return true
        }
      }
    }
  }
  false
}

///|
fn rgb_filters(colors : Array[Int32]) -> Bool {
  colors.length() == 3 && colors.all(c => c < 3)
}

///|
fn Ifd::cfa(self : Ifd) -> Cfa raise DngError {
  let dim = self.ints(33421, 2, types=[3])
  guard dim[0] > 0 && dim[1] > 0 else {
    raise Invalid("zero CFARepeatPatternDim")
  }
  guard dim[0] <= 64 && dim[1] <= 64 else {
    raise Unsupported("CFA period exceeds 64x64")
  }
  let pattern = self.ints(33422, dim[0] * dim[1], types=[1])
  let colors = if self.entries.contains(50710) {
    let (_, n, _) = self.field(50710, [1])
    guard n >= 2 && n <= 7 else { raise Invalid("invalid CFAPlaneColor count") }
    self.ints(50710, n, types=[1])
  } else {
    [0, 1, 2]
  }
  for i, color in colors {
    guard color <= 6 && !colors[:i].contains(color) && pattern.contains(color) else {
      raise Invalid("invalid, repeated or unused CFAPlaneColor")
    }
  }
  guard pattern.all(c => colors.contains(c)) else {
    raise Invalid("undeclared CFAPattern color")
  }
  let layout = if self.entries.contains(50711) {
    self.ints(50711, 1, types=[3])[0]
  } else {
    1
  }
  guard layout >= 1 && layout <= 9 else { raise Invalid("invalid CFALayout") }
  let kind : Bayer = if layout == 1 && dim == [2, 2] {
    match pattern {
      [0, 1, 1, 2] => RGGB
      [1, 0, 2, 1] => GRBG
      [1, 2, 0, 1] => GBRG
      [2, 1, 1, 0] => BGGR
      _ => OtherCFA
    }
  } else if layout == 1 && dim == [6, 6] && is_xtrans(pattern) {
    XTrans
  } else {
    OtherCFA
  }
  { kind, dim, pattern, colors, layout, }
}

///|
// For RGB the public camera and filter APIs consistently use RGB order,
// even when the file declares a permutation. Preserve the original tags
// in cfa_plane_color and cfa_pattern. Other color spaces keep native order.
fn Camera::rgb_order(self : Camera, colors : Array[Int32]) -> Camera {
  guard rgb_filters(colors) && colors != [0, 1, 2] else { return self }
  let index = [0, 0, 0]
  for i, code in colors {
    index[code] = i
  }
  fn reorder(a : Array[Double], rows : Bool, cols : Bool) -> Array[Double] {
    let stride = if a.length() == 3 { 1 } else { 3 }
    Array::makei(a.length(), i => {
      let row = if rows { index[i / stride] } else { i / stride }
      let col = if cols { index[i % stride] } else { i % stride }
      a[row * stride + col]
    })
  }
  fn profile(p : Profile) -> Profile {
    {
      ..p,
      color: reorder(p.color, true, false),
      calibration: reorder(p.calibration, true, true),
      forward: reorder(p.forward, false, true),
    }
  }
  {
    ..self,
    neutral: reorder(self.neutral, true, false),
    analog: reorder(self.analog, true, false),
    profile1: profile(self.profile1),
    profile2: self.profile2.map(profile),
    profile3: self.profile3.map(profile),
  }
}

///|
fn Metadata::plane_pattern(self : Metadata) -> Array[Int32] {
  if rgb_filters(self.cfa_plane_color) {
    return self.cfa_pattern
  }
  let index = Array::make(7, 0)
  for i, code in self.cfa_plane_color {
    index[code] = i
  }
  self.cfa_pattern.map(code => index[code])
}

///|
// OpcodeList3 uses the file's plane order. RGB reconstruction and camera
// matrices use canonical RGB order, even for a permuted CFAPlaneColor.
fn Metadata::opcode_plane(self : Metadata, channel : Int32) -> Int32 {
  if rgb_filters(self.cfa_plane_color) {
    for i, c in self.cfa_plane_color {
      if c == channel {
        return i
      }
    }
  }
  channel
}
