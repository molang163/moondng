// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// Compare photons per code including ISO. Missing fields stay unknown.
fn exposure(m : @dng.Metadata) -> Double? {
  let c = m.capture
  guard c.exposure_time is Some(t) &&
    t > 0.0 &&
    c.iso is Some(gain) &&
    gain > 0U else {
    return None
  }
  let value = t * gain.to_double()
  if c.f_number is Some(aperture) {
    let f = aperture.max(0.1)
    Some(value / (f * f))
  } else {
    Some(value)
  }
}

///|
/// The worker makes the same decision as the library before starting a merge.
pub fn matching(m : @dng.Metadata, o : @dng.Metadata) -> Bool {
  m.width == o.width &&
  m.height == o.height &&
  m.active == o.active &&
  m.orientation == o.orientation &&
  m.bayer == o.bayer &&
  m.make == o.make &&
  m.model == o.model &&
  m.capture.unique_camera_model.unwrap_or(m.model) ==
  o.capture.unique_camera_model.unwrap_or(o.model)
}

///|
/// Unknown exposures alone do not rule out a regular stack.
pub fn varied(images : Array[@dng.RawImage]) -> Bool {
  // Compare t * ISO only with other frames missing the aperture. Its
  // ratio to t * ISO / f² is unknown, even for the same shutter and ISO.
  let lo = [0.0, 0.0]
  let hi = [0.0, 0.0]
  for image in images {
    if exposure(image.meta) is Some(ev) {
      let k = if image.meta.capture.f_number is Some(_) { 1 } else { 0 }
      lo[k] = if lo[k] == 0.0 { ev } else { lo[k].min(ev) }
      hi[k] = hi[k].max(ev)
      if hi[k] > lo[k] * 1.08 {
        return true
      }
    }
  }
  false
}

///|
/// A bracket needs a comparable exposure for every frame.
pub fn levels(images : Array[@dng.RawImage]) -> Array[Double]? {
  guard images.length() > 0 else { return None }
  let aperture = images[0].meta.capture.f_number is Some(_)
  let levels = []
  for image in images {
    guard exposure(image.meta) is Some(v) &&
      v.is_finite() &&
      v > 0.0 &&
      (image.meta.capture.f_number is Some(_)) == aperture else {
      return None
    }
    levels.push(v)
  }
  Some(levels)
}
