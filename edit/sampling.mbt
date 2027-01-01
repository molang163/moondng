// SPDX-License-Identifier: Apache-2.0

///|
/// The studio measures local tone and noise on the overview it made at
/// open time. Keep its fitting bounds so another image can pick its own
/// sampling step, even when the original window has since been resized.
#derive(ToJson, @json.FromJson, Eq)
pub(all) struct Sampling {
  width : Double
  height : Double
  touch : Bool
}

///|
/// An edit object without a view uses the desktop overview at its full
/// resolution limit. A saved studio recipe records the actual viewport.
pub fn Sampling::default() -> Sampling {
  { width: 2048.0, height: 2048.0, touch: false, }
}

///|
/// Number of sensor pixels per overview pixel, rounded to a whole step.
pub fn Sampling::step(self : Sampling, width : Int32, height : Int32) -> Int32 {
  let edge = width.max(height).to_double()
  if self.touch {
    return (edge / 1280.0).ceil().to_int().max(1)
  }
  let fit = (self.width / width.to_double()).min(
    self.height / height.to_double(),
  )
  let screen = (1.0 / fit).min(edge / 1280.0).to_int()
  (edge / 2048.0).ceil().to_int().max(screen).max(1)
}
