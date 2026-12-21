// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// Invalid input, unsupported DNG features, or invalid rendering options.
#derive(Debug)
pub suberror DngError {
  Invalid(String)
  Unsupported(String)
}

///|
pub impl Show for DngError with fn output(self, logger) {
  match self {
    Invalid(msg) => logger <+ "invalid DNG: \{msg}"
    Unsupported(msg) => logger <+ "unsupported DNG: \{msg}"
  }
}

///|
/// A single calibration set. Matrices use row-major order.
#derive(Debug, ToJson)
pub(all) struct Profile {
  illuminant : Int32
  color : Array[Double]
  calibration : Array[Double]
  forward : Array[Double]
}

///|
/// Empty arrays indicate absent tags. Calibration defaults to identity and
/// analog balance defaults to unity. A DNG may specify white XY instead of neutral.
#derive(Debug, ToJson)
pub(all) struct Camera {
  neutral : Array[Double]
  white_xy : Array[Double]
  analog : Array[Double]
  profile1 : Profile
  profile2 : Profile?
  baseline_ev : Double
}
