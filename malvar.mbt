// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// Bilinear is the original neighborhood average. Malvar uses cross-channel
/// gradient corrections on a 5x5 stencil. Both keep measured sites intact.
#derive(Eq, Debug)
pub(all) enum Demosaicer {
  Bilinear
  Malvar
}

///|
/// Reconstruct camera RGB in active-area coordinates using the filters of
/// Malvar, He and Cutler (ICASSP 2004, Fig. 2). Negative lobes are intentional.
/// Retain them until output quantization. At the two-pixel border use the
/// available-neighbor bilinear estimator, including for tiny images.
pub fn Mosaic::malvar(
  self : Mosaic,
  x : Int32,
  y : Int32,
) -> (Double, Double, Double)? {
  guard x >= 0 && x < self.width && y >= 0 && y < self.height else {
    return None
  }
  Some(self.mhc(x, y))
}

///|
fn Mosaic::mhc(self : Mosaic, x : Int32, y : Int32) -> (Double, Double, Double) {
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
      (along_x, c, along_y)
    } else {
      (along_y, c, along_x)
    }
  } else {
    let laplacian = 4.0 * c - (hh + vv)
    let green = (h + v) * 0.25 + laplacian * 0.125
    let opposite = d * 0.25 + laplacian * 0.1875
    if channel == 0 {
      (c, green, opposite)
    } else {
      (opposite, green, c)
    }
  }
}
