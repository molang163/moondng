// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// DNG 1.7.1 pp. 83–85. IlluminantData is UNDEFINED but its embedded
// SHORT, LONG and RATIONAL fields follow the TIFF file's byte order.
fn Ifd::illuminant_xy(
  self : Ifd,
  slot : Int32,
  light : Int32,
) -> Array[Double] raise DngError {
  if light != 255 {
    return []
  }
  let (_, size, start) = self.field(52532 + slot, [7])
  let file = self.file
  fn rational(offset : Int32) -> Double raise DngError {
    let d = file.word(start + offset + 4).reinterpret_as_uint()
    guard d != 0 else {
      raise Invalid("zero denominator in IlluminantData\{slot}")
    }
    file.word(start + offset).reinterpret_as_uint().to_double() / d.to_double()
  }

  guard size >= 2 else { raise Invalid("truncated IlluminantData\{slot}") }
  match file.short(start) {
    0 => {
      guard size == 18 else {
        raise Invalid("invalid IlluminantData\{slot} size")
      }
      let x = rational(2)
      let y = rational(10)
      guard x > 0.0 && y > 0.0 && x + y < 1.0 else {
        raise Invalid("invalid IlluminantData\{slot} chromaticity")
      }
      [x, y]
    }
    1 => {
      guard size >= 22 else {
        raise Invalid("truncated IlluminantData\{slot} spectrum")
      }
      let count = file.word(start + 2)
      guard count >= 2 && (size - 22) % 8 == 0 && count == (size - 22) / 8 else {
        raise Invalid("invalid IlluminantData\{slot} sample count")
      }
      let first = rational(6)
      let step = rational(14)
      guard first > 0.0 && step > 0.0 else {
        raise Invalid("invalid IlluminantData\{slot} wavelengths")
      }
      // Walk the samples once, checking even those outside the visible
      // range. Extend the first and last values over any missing wavelengths.
      let xyz = [0.0, 0.0, 0.0]
      let sums = [0.0, 0.0, 0.0]
      let mut nm = 360
      let mut prev = 0.0
      for i in 0..<count {
        let power = rational(22 + 8 * i)
        let wavelength = first + step * i.to_double()
        while nm <= 830 && (nm.to_double() <= wavelength || i == count - 1) {
          let value = if i == 0 || nm.to_double() >= wavelength {
            power
          } else {
            let t = (wavelength - nm.to_double()) / step
            t * prev + (1.0 - t) * power
          }
          for c in 0..<3 {
            let weight = cie_1931_2deg[3 * (nm - 360) + c]
            sums[c] += weight
            xyz[c] += value * weight
          }
          nm += 1
        }
        prev = power
      }
      // Normalize each tabulated function to equal area so a flat spectrum
      // gives exactly the equal-energy white point, as in dng_validate.
      for c in 0..<3 {
        xyz[c] /= sums[c]
      }
      guard xyz.all(v => v > 0.0) else {
        raise Invalid("invalid IlluminantData\{slot} spectrum white point")
      }
      let total = xyz[0] + xyz[1] + xyz[2]
      [xyz[0] / total, xyz[1] / total]
    }
    _ => raise Invalid("invalid IlluminantData\{slot} type")
  }
}
