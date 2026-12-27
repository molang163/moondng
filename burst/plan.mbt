// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// Read-only alignment and source samples. Indices follow input order.
/// aligned counts usable frames including the reference. Each worker may
/// restrict its local search to a band of full, uncropped sensor rows.
pub struct Plan {
  reference : Int32
  aligned : Int32
  alignments : Array[Alignment]
  y : Int32
  height : Int32
  priv frames : Array[Frame]
  priv gains : Array[Double]
}

///|
/// Select a sharp reference, then align one alternate at a time. All images
/// must be decoded single-sample Bayer frames, with matching geometry and
/// exposure. Reference and row numbers are zero-based. Retain the input
/// pixels unchanged until the last call to rows.
pub fn prepare(
  images : Array[@dng.RawImage],
  reference? : Int32,
  y~ : Int32 = 0,
  height? : Int32,
) -> Plan raise @dng.DngError {
  check_inputs(images, reference)
  let m = images[0].meta
  let height = height.unwrap_or(m.height - y)
  guard y >= 0 && height > 0 && y <= m.height - height else {
    raise @dng.InvalidOption("invalid burst row range")
  }
  let frames = images.map(raw => Frame::new(raw))
  let reference = match reference {
    Some(i) => i
    None => choose(frames)
  }
  register(frames, reference, Array::make(frames.length(), 1.0), y, height)
}

///|
fn register(
  frames : Array[Frame],
  reference : Int32,
  gains : Array[Double],
  y : Int32,
  height : Int32,
) -> Plan {
  let base = frames[reference]
  let top = y - base.raw.meta.active.y
  let mut level = 0.0
  let mut pyramid = []
  let alignments = []
  let mut aligned = 0
  for i, f in frames {
    let field = if i == reference {
      constant(zero, true)
    } else {
      let gain = gains[i]
      if level != gain {
        pyramid = base.pyramid(gain~)
        level = gain
      }
      let n = base.noise[0]
      let noise = Noise::{ shot: n.shot * gain, read: n.read * gain * gain, }
      align(pyramid, f.pyramid(), noise, top, top + height)
    }
    alignments.push(field)
    if field.usable {
      aligned += 1
    }
  }
  { frames, gains, reference, alignments, aligned, y, height, }
}

///|
// Keep a pedestal for negative fluctuations. Clipping each input to black
// before averaging would brighten deep shadows, especially in high-ISO bursts.
fn Frame::pedestal(self : Frame) -> Double {
  let m = self.raw.meta
  (65535.0 * m.black_max[0] / m.white).round().clamp(min=0.0, max=65534.0)
}

///|
/// Adopt the complete set of rows in raster order. The NoiseProfile
/// describes the static, well-registered case. Rejected regions retain
/// more noise, up to that of the reference. One usable frame is unchanged.
pub fn Plan::finish(
  self : Plan,
  data : @dng.Samples,
) -> @dng.RawImage raise @dng.DngError {
  let base = self.frames[self.reference]
  let m = base.raw.meta
  guard data.length() == m.width * m.height else {
    raise @dng.InvalidOption("expected a full burst raster")
  }
  if self.aligned == 1 {
    return base.raw
  }
  let noise = []
  let divisor = (self.aligned * self.aligned).to_double()
  for color in m.cfa_plane_color {
    let phase = m.cfa_pattern.search(color).unwrap()
    let mut shot = 0.0
    let mut read = 0.0
    for i, frame in self.frames {
      if self.alignments[i].usable {
        shot += frame.noise[phase].shot
        read += frame.noise[phase].read
      }
    }
    noise.push(shot / divisor)
    noise.push(read / divisor)
  }
  base.raw.with_mosaic(
    U16(data),
    black=[base.pedestal()],
    white=65535.0,
    noise_profile=noise,
  )
}

///|
/// Write a complete raster in the metadata of the chosen reference.
/// Pass the original bytes of images[plan.reference]. As for finish, a
/// burst with no usable alternate is an identity, including original tags.
pub fn Plan::dng(
  self : Plan,
  reference : Bytes,
  data : @dng.Samples,
) -> Bytes raise @dng.DngError {
  let raw = self.finish(data)
  if self.aligned == 1 {
    return reference
  }
  let m = raw.meta
  let noise = []
  for model in m.hints.noise_profile {
    noise.push(model.scale)
    noise.push(model.offset)
  }
  @write.replace(
    reference,
    raw.data,
    black=m.black,
    white=m.white_levels,
    noise_profile=noise,
  )
}

///|
/// Diagnostics for the rendered raster. Motions and usage flags follow
/// the original input order, including the reference and rejected frames.
pub fn Plan::report(self : Plan, raw : @dng.RawImage) -> Json {
  let m = raw.meta
  let report : Json = {
    "reference": self.reference,
    "aligned": self.aligned,
    "used": ToJson::to_json(self.alignments.map(a => a.usable)),
    "motion": ToJson::to_json(self.alignments.map(a => a.global)),
    "width": m.width,
    "height": m.height,
    "white": m.white,
    "black": ToJson::to_json(m.black),
    "noise_profile": ToJson::to_json(m.hints.noise_profile),
  }
  report
}
