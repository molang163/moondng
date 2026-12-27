// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// A floating-point Bayer negative in units of the shortest exposure.
/// A value of one is sensor saturation in the reference frame. The
/// exposure ratios, alignments and reference index follow input order.
pub struct Bracket {
  raw : @dng.RawImage
  reference : Int32
  aligned : Int32
  alignments : Array[Alignment]
  ratios : Array[Double]
}

///|
/// Fuse two to fifteen bracketed exposures. The shortest effective
/// exposure anchors highlights and motion. Supply a reference index to
/// choose between equally short frames. ExposureTime and ISO must be
/// known, with FNumber either present on all inputs or absent on all.
///
/// Raises InvalidOption for equal exposures, missing exposure metadata,
/// a brighter reference or no aligned longer exposure.
pub fn bracket(
  images : Array[@dng.RawImage],
  reference? : Int32,
) -> Bracket raise @dng.DngError {
  check_inputs(images, reference, bracket=true)
  guard images.length() >= 2 else {
    raise @dng.InvalidOption("a bracket needs at least two exposures")
  }
  let aperture = images[0].meta.capture.f_number is Some(_)
  let levels = images.map(image => {
    guard exposure(image.meta) is Some(v) &&
      v.is_finite() &&
      v > 0.0 &&
      (image.meta.capture.f_number is Some(_)) == aperture else {
      raise @dng.InvalidOption("bracket needs consistent exposure metadata")
    }
    v
  })
  let shortest = levels.fold(init=levels[0], (a, b) => a.min(b))
  let ratios = levels.map(v => v / shortest)
  guard ratios.any(r => r > 1.08) else {
    raise @dng.InvalidOption("use a regular burst for equal exposures")
  }
  let frames = images.map(raw => Frame::new(raw))
  let reference = match reference {
    Some(i) if ratios[i] == 1.0 => i
    Some(_) =>
      raise @dng.InvalidOption("reference must have the shortest exposure")
    None => {
      let candidates = []
      for i, ratio in ratios {
        if ratio == 1.0 {
          candidates.push(i)
        }
      }
      if candidates.length() == 1 {
        candidates[0]
      } else {
        candidates[choose(candidates.map(i => frames[i]))]
      }
    }
  }
  let base = frames[reference]
  let m = base.raw.meta
  let plan = register(frames, reference, ratios, 0, m.height)
  let mut longer = false
  for i, a in plan.alignments {
    if a.usable && ratios[i] > 1.08 {
      longer = true
    }
  }
  guard longer else {
    raise @dng.InvalidOption("no longer exposure aligned to the reference")
  }
  let pixels = FixedArray::make(m.width * m.height, 0.0F)
  // Optical margins have no active-area black pattern. Scale them with
  // the same reference maximum pedestal used to normalize the active sites.
  if base.w != m.width || base.h != m.height {
    for y in 0..<m.height {
      for x in 0..<m.width {
        if y < m.active.y ||
          y >= m.active.y + base.h ||
          x < m.active.x ||
          x >= m.active.x + base.w {
          let i = y * m.width + x
          pixels[i] = Float::from_double(
            (base.codes[i].to_double() - m.black_max[0]) * base.scale,
          )
        }
      }
    }
  }
  let tile = Tile::new()
  for y = 0; y < base.h; y = y + 8 {
    let h = (base.h - y).min(8)
    for x = 0; x < base.w; x = x + 8 {
      let w = (base.w - x).min(8)
      tile.merge(plan, x, y, w, h)
      for j in 0..<h {
        let row = base.origin + (y + j) * base.pitch + x
        for i in 0..<w {
          let k = j * w + i
          pixels[row + i] = Float::from_double(tile.sum[k] / tile.weights[k])
        }
      }
    }
  }
  // Saturation changes the variance model with brightness. A single
  // global linear NoiseProfile would misstate the merged noise.
  let raw = base.raw.with_mosaic(F32(pixels), white=1.0)
  {
    raw,
    reference,
    aligned: plan.aligned,
    alignments: plan.alignments,
    ratios,
  }
}

///|
/// Replace the raster of the original shortest exposure with the complete
/// unrotated Float32 mosaic. Supply the bytes of images[result.reference].
pub fn Bracket::dng(
  self : Bracket,
  reference : Bytes,
) -> Bytes raise @dng.DngError {
  @write.replace(reference, self.raw.data, black=[0.0], white=[1.0])
}

///|
/// Diagnostics for a bracket, including the exposure relative to the
/// reference. Raw output stores four little-endian bytes at every site.
pub fn Bracket::report(self : Bracket) -> Json {
  let m = self.raw.meta
  {
    "reference": self.reference,
    "aligned": self.aligned,
    "used": ToJson::to_json(self.alignments.map(a => a.usable)),
    "motion": ToJson::to_json(self.alignments.map(a => a.global)),
    "exposure_ratios": ToJson::to_json(self.ratios),
    "format": "float32",
    "width": m.width,
    "height": m.height,
    "white": m.white,
    "black": ToJson::to_json(m.black),
  }
}
