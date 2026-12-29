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
fn mismatch(a : @dng.Metadata, b : @dng.Metadata) -> (String, String, String)? {
  fn camera(field : String, x : String, y : String) {
    Some((field, Json::string(x).stringify(), Json::string(y).stringify()))
  }
  fn area(r : @dng.Rect) {
    "\{r.width}x\{r.height} at (\{r.x},\{r.y})"
  }
  let u = a.capture.unique_camera_model.unwrap_or(a.model)
  let v = b.capture.unique_camera_model.unwrap_or(b.model)
  if a.make != b.make {
    camera("camera make", a.make, b.make)
  } else if a.model != b.model {
    camera("camera model", a.model, b.model)
  } else if u != v {
    camera("UniqueCameraModel", u, v)
  } else if a.orientation != b.orientation {
    Some(("orientation", "\{a.orientation}", "\{b.orientation}"))
  } else if a.width != b.width || a.height != b.height {
    Some(("size", "\{a.width}x\{a.height}", "\{b.width}x\{b.height}"))
  } else if a.active != b.active {
    Some(("active area", area(a.active), area(b.active)))
  } else if a.bayer != b.bayer {
    Some(("Bayer pattern", "\{a.bayer}", "\{b.bayer}"))
  } else {
    None
  }
}

///|
/// The worker makes the same decision as the library before starting a merge.
pub fn matching(a : @dng.Metadata, b : @dng.Metadata) -> Bool {
  mismatch(a, b) is None
}

///|
/// The CLI can name both files. Library callers have only the input order.
/// Automatic reference selection happens after the metadata check.
pub fn check_matching(
  images : Array[@dng.RawImage],
  reference : Int32?,
  paths? : Array[String],
) -> Unit raise @dng.DngError {
  fn label(i : Int32) {
    match paths {
      Some(files) => Json::string(files[i]).stringify()
      None => "frame \{i + 1}"
    }
  }
  let base = reference.unwrap_or(0)
  for i, image in images {
    if i != base &&
      mismatch(image.meta, images[base].meta) is Some((field, a, b)) {
      raise @dng.InvalidOption(
        "burst \{field} mismatch: \{label(i)} has \{a}, \{label(base)} has \{b}",
      )
    }
  }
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
