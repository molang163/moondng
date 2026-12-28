// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
fn main {
  // A synthetic three-channel camera, calibrated for D65 daylight.
  let camera : @dng.Camera = {
    profile1: {
      illuminant: 21,
      illuminant_xy: [],
      color: [0.4, 0.1, 0.0, 0.1, 0.75, 0.15, 0.05, 0.05, 0.65],
      calibration: [1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0],
      forward: [],
      reduction: [],
    },
    profile2: None,
    profile3: None,
    analog: [1.0, 1.0, 1.0],
    neutral: [0.5, 1.0, 0.75],
    white_xy: [],
    baseline_ev: 0.0,
  }
  let transform = @dng.color_transform(camera)
  let pixel = [0.25, 0.5, 0.375]
  let rgb = Array::makei(3, i => pixel[i] * transform.gains[i])
  for i in 0..<3 {
    let m = transform.matrix[i * 3:i * 3 + 3]
    println(m[0] * rgb[0] + m[1] * rgb[1] + m[2] * rgb[2])
  }
}
