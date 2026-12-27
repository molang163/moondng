// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// Reconstruct camera RGB in mosaic coordinates using the filters of
/// Malvar, He and Cutler (ICASSP 2004, Fig. 2). Keep negative values until
/// quantization. Within two pixels of an edge, use bilinear interpolation
/// with available neighbors. Returns None outside the mosaic.
///
/// ```mbt check
/// test {
///   let mosaic = @moondng.decode(example_dng()).linearize()
///   assert_eq(mosaic.malvar(0, 0), mosaic.bilinear(0, 0))
/// }
/// ```
pub fn Mosaic::malvar(
  self : Mosaic,
  x : Int32,
  y : Int32,
) -> (Double, Double, Double)? {
  guard x >= 0 && x < self.width && y >= 0 && y < self.height else {
    return None
  }
  Some(self.mhc(x, y).tuple())
}

///|
fn Mosaic::mhc(self : Mosaic, x : Int32, y : Int32) -> RGB {
  let w = self.width
  if x < 2 || y < 2 || x >= w - 2 || y >= self.height - 2 {
    return self.interpolate(x, y)
  }
  let i = y * w + x
  let p = self.values
  let c = p[i]
  let h = p[i - 1] + p[i + 1]
  let v = p[i - w] + p[i + w]
  let hh = p[i - 2] + p[i + 2]
  let vv = p[i - 2 * w] + p[i + 2 * w]
  let d = p[i - w - 1] + p[i - w + 1] + (p[i + w - 1] + p[i + w + 1])
  let channel = self.bayer.channel(x, y)
  if channel == 1 {
    let common = 5.0 * c - d
    let along_x = (common + 4.0 * h - hh + 0.5 * vv) * 0.125
    let along_y = (common + 4.0 * v - vv + 0.5 * hh) * 0.125
    if self.bayer.channel(x - 1, y) == 0 {
      RGB(along_x, c, along_y)
    } else {
      RGB(along_y, c, along_x)
    }
  } else {
    let laplacian = 4.0 * c - (hh + vv)
    let green = (h + v) * 0.25 + laplacian * 0.125
    let opposite = d * 0.25 + laplacian * 0.1875
    if channel == 0 {
      RGB(c, green, opposite)
    } else {
      RGB(opposite, green, c)
    }
  }
}
