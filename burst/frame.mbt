// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
#cfg(not(target="js"))
fn samples(n : Int32) -> @dng.Samples {
  FixedArray::make(n, 0)
}

///|
#cfg(target="js")
fn samples(n : Int32) -> @dng.Samples {
  @dng.Samples::from_le_bytes(FixedArray::make(n * 2, 0)) catch {
    _ => abort("even buffer")
  }
}

///|
#valtype
priv struct Noise {
  shot : Double
  read : Double
}

///|
#inline
fn Noise::variance(self : Noise, signal : Double) -> Double {
  self.shot * signal.max(0.0) + self.read
}

///|
// Keep the compact linearized raster, including optical margins. A regular
// Bayer black pattern only needs four phase offsets.
priv struct Frame {
  raw : @dng.RawImage
  codes : @dng.Samples
  w : Int32
  h : Int32
  pitch : Int32
  origin : Int32
  cell_black : Array[Double]?
  scale : Double
  gain : Double
  noise : Array[Noise]
}

///|
// Subtract the black level at each active site before interpolating. Row
// and column deltas may be fractional even when the stored codes are not.
#inline
fn Frame::above_black(self : Frame, index : Int32, phase : Int32) -> Double {
  let black = if self.cell_black is Some(levels) {
    levels[phase]
  } else {
    let p = index - self.origin
    self.raw.meta.black_at(p % self.pitch, p / self.pitch).unwrap()
  }
  self.codes[index].to_double() - black
}

///|
#inline
fn Frame::signal(self : Frame, index : Int32, phase : Int32) -> Double {
  self.above_black(index, phase) * self.scale
}

///|
fn Frame::new(
  raw : @dng.RawImage,
  gain~ : Double = 1.0,
) -> Frame raise @dng.DngError {
  let m = raw.meta
  let a = m.active
  let codes = raw.bayer_codes()
  guard a.width >= 2 && a.height >= 2 else {
    raise @dng.InvalidOption("burst needs at least one complete Bayer cell")
  }
  let origin = a.y * m.width + a.x
  let peak = m.black_max[0]
  let scale = 1.0 / (m.white - peak)
  let cell_black = if m.black_repeat_dim[0] <= 2 &&
    m.black_repeat_dim[1] <= 2 &&
    m.black_delta_h.is_empty() &&
    m.black_delta_v.is_empty() {
    Some(m.black)
  } else {
    None
  }
  let noise = []
  let frame = Frame::{
    raw,
    codes,
    cell_black,
    scale,
    gain,
    origin,
    w: a.width,
    h: a.height,
    pitch: m.width,
    noise,
  }
  let profile = m.hints.noise_profile
  let estimate = if profile.is_empty() {
    frame.estimate()
  } else {
    Noise::{ shot: 0.0, read: 0.0, }
  }
  for phase in 0..<4 {
    let model = if profile.is_empty() {
      estimate
    } else {
      let color = m.cfa_pattern[phase]
      let plane = if profile.length() == 1 {
        0
      } else {
        m.cfa_plane_color.search(color).unwrap()
      }
      let model = profile[plane]
      Noise::{ shot: model.scale, read: model.offset, }
    }
    // In reference units var(s) = var_sensor(gain * s) / gain².
    noise.push({ shot: model.shot / gain, read: model.read / (gain * gain), })
  }
  frame
}

///|
// The same-color Haar diagonal cancels constant and sloping backgrounds.
// Its coefficients have squared sum one. Robust medians in logarithmic
// brightness bins separate the read floor from shot noise.
fn Frame::estimate(self : Frame) -> Noise {
  let bins : Array[Array[Double]] = Array::makei(10, _ => [])
  let means = FixedArray::make(10, 0.0)
  let stride = (self.w.min(self.h) / 140).max(2) & -2
  for y = 0; y + 3 < self.h; y = y + stride {
    for x = 0; x + 3 < self.w; x = x + stride {
      for phase in 0..<4 {
        let i = self.origin + (y + (phase >> 1)) * self.pitch + x + (phase & 1)
        let j = i + self.pitch * 2
        let a = self.above_black(i, phase)
        let b = self.above_black(i + 2, phase)
        let c = self.above_black(j, phase)
        let d = self.above_black(j + 2, phase)
        let signal = (a + b + c + d) * 0.25 * self.scale
        if signal >= 0.95 {
          continue
        }
        let mut k = 0
        while k < 9 && signal * 512.0 > (1 << k).to_double() {
          k += 1
        }
        bins[k].push((a - b - c + d).abs() * 0.5 * self.scale)
        means[k] += signal.max(0.0)
      }
    }
  }
  let floor = self.scale * self.scale / 12.0
  let points : Array[(Double, Double)] = []
  let mut upper = 0.02
  for k, values in bins {
    if values.length() >= 48 {
      values.sort()
      let n = values.length().to_double()
      let level = means[k] / n
      let sigma = values[values.length() / 2] / 0.67448975
      points.push((level, (sigma * sigma).max(floor)))
      // Texture can steepen the fit, but shot noise alone cannot exceed
      // total noise in a flat patch. Allow for median uncertainty and half
      // a quantisation step of the diagonal (0.5 DN between samples).
      if level > 0.0 {
        let bound = sigma * (1.0 + 2.5 / n.sqrt()) +
          0.25 * self.scale / 0.67448975
        upper = upper.min(bound * bound / level)
      }
    }
  }
  if points.is_empty() {
    return { shot: self.scale, read: floor, }
  }
  let slopes = []
  for i, (x, v) in points {
    for j in 0..<i {
      let (y, u) = points[j]
      if x > y + 0.002 {
        slopes.push((v - u) / (x - y))
      }
    }
  }
  slopes.sort()
  let shot = if slopes.is_empty() {
    1.0e-12
  } else {
    slopes[slopes.length() / 2].clamp(min=1.0e-12, max=0.02)
  }
  let intercepts = points.map(p => p.1 - p.0 * shot)
  intercepts.sort()
  {
    shot: shot.min(upper).max(1.0e-12),
    read: intercepts[intercepts.length() / 2].clamp(
      min=floor,
      max=floor.max(0.001),
    ),
  }
}

///|
// with_mosaic and DNG replacement both retain OpcodeList2. A mapping
// curve such as the one in convert --lossy would run twice if applied here.
fn require_linear_codes(m : @dng.Metadata) -> Unit raise @dng.DngError {
  if m.opcode_lists[1].any(op => op.applied && (op.id == 7U || op.id == 8U)) {
    raise @dng.Unsupported(
      "burst and denoise need linear Bayer samples before OpcodeList2. Use the original DNG without MapTable or MapPolynomial",
    )
  }
}

///|
fn check_inputs(
  images : Array[@dng.RawImage],
  reference : Int32?,
  bracket~ : Bool = false,
) -> Unit raise @dng.DngError {
  guard images.length() >= 1 && images.length() <= 15 else {
    raise @dng.InvalidOption("expected 1 to 15 frames")
  }
  if reference is Some(i) && (i < 0 || i >= images.length()) {
    raise @dng.InvalidOption("burst reference index out of range")
  }
  let m = images[0].meta
  for image in images {
    if images.length() > 1 {
      require_linear_codes(image.meta)
    }
    guard @shots.matching(m, image.meta) else {
      raise @dng.InvalidOption(
        "burst requires matching camera, orientation and Bayer geometry",
      )
    }
  }
  if !bracket && @shots.varied(images) {
    raise @dng.InvalidOption("burst requires equal exposures")
  }
}
