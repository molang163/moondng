// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// DNG 1.7.1 pp. 94–95. Use odd extension for negative out-of-gamut
// components. A linear value of 16 maps to 1, not display white.
fn hdr_encode(x : Double) -> Double {
  let a = x.abs()
  x * (256.0 + a) / (256.0 * (1.0 + a))
}

///|
// Rationalize the inverse below 1 to avoid subtracting nearly equal
// values in deep shadows.
fn hdr_decode(x : Double) -> Double {
  let a = x.abs()
  let b = 8.0 * (a - 1.0)
  let root = (b * b + a).sqrt()
  if a < 1.0 {
    16.0 * x / (root - b)
  } else if x < 0.0 {
    -16.0 * (root + b)
  } else {
    16.0 * (root + b)
  }
}

///|
fn Ifd::dynamic_range(
  self : Ifd,
  index : Int32,
  issues : Array[CompatibilityIssue],
) -> (Bool, Double?) raise DngError {
  if self.entries.contains(52551) {
    let (_, _, pos) = self.field(52551, [7], count=8)
    let range = self.file.short(pos + 2)
    guard self.file.short(pos) == 1 && range <= 1 else {
      raise Unsupported("unknown ProfileDynamicRange")
    }
    let hint = Float::reinterpret_from_int(self.file.word(pos + 4)).to_double()
    guard hint.is_finite() && (range == 1 || hint <= 1.0) else {
      issues.push({
        field: profile_field(index, "ProfileDynamicRange"),
        message: "invalid maximum output hint",
      })
      return (range == 1, None)
    }
    (range == 1, if hint > 0.0 { Some(hint) } else { None })
  } else {
    (false, None)
  }
}
