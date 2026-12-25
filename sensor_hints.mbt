// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// Noise variance at normalized signal x is scale * x + offset.
#derive(Debug, ToJson)
pub struct NoiseModel {
  scale : Double
  offset : Double
}

///|
/// Advisory values, with DNG defaults. A single noise model covers every
/// color plane. Otherwise the models follow CFAPlaneColor order.
#derive(Debug, ToJson)
pub struct SensorHints {
  baseline_noise : Double
  baseline_sharpness : Double
  bayer_green_split : UInt32
  linear_response_limit : Double
  chroma_blur_radius : Double?
  anti_alias_strength : Double
  shadow_scale : Double
  noise_reduction_applied : Double?
  noise_profile : Array[NoiseModel]
}

///|
// DNG uses 0/0 for unknown noise reduction and unknown lens apertures.
fn Tiff::optional_ratio(
  self : Tiff,
  pos : Int32,
  tag : Int32,
) -> Double? raise DngError {
  let a = self.word(pos).reinterpret_as_uint()
  let b = self.word(pos + 4).reinterpret_as_uint()
  if a == 0 && b == 0 {
    return None
  }
  guard b != 0 else { raise Invalid("zero denominator in tag \{tag}") }
  Some(a.to_double() / b.to_double())
}

///|
fn Ifd::noise_models(
  self : Ifd,
  colors : Int32,
) -> Array[NoiseModel] raise DngError {
  guard self.entries.contains(51041) else { return [] }
  let (_, count, start) = self.field(51041, [12])
  guard count == 2 || count == 2 * colors else {
    raise Invalid("NoiseProfile must have one pair or one pair per color plane")
  }
  Array::makei(count / 2, i => {
    let scale = self.file.real64(start + 16 * i)
    let offset = self.file.real64(start + 16 * i + 8)
    guard scale > 0.0 && offset >= 0.0 else {
      raise Invalid("invalid NoiseProfile scale or offset")
    }
    NoiseModel::{ scale, offset, }
  })
}

///|
fn Ifd::sensor_hints(
  self : Ifd,
  root : Ifd,
  colors : Int32,
  main~ : Bool,
) -> SensorHints raise DngError {
  // Some cameras put raw hints in IFD0 alongside a thumbnail. Never
  // transfer a sensor noise model to an independent auxiliary image.
  fn source(tag : Int32) -> Ifd {
    if main && !self.entries.contains(tag) {
      root
    } else {
      self
    }
  }
  fn hint(dir : Ifd, tag : Int32) -> Double raise DngError {
    dir.numbers(tag, 1, [5], default=[1.0])[0]
  }
  let split = if self.entries.contains(50733) {
    let (_, _, pos) = self.field(50733, [4], count=1)
    self.file.word(pos).reinterpret_as_uint()
  } else {
    0U
  }
  let reduction = source(50935)
  let applied = if reduction.entries.contains(50935) {
    let (_, _, pos) = reduction.field(50935, [5], count=1)
    reduction.file.optional_ratio(pos, 50935)
  } else {
    None
  }
  if applied is Some(r) && r > 1.0 {
    raise Invalid("NoiseReductionApplied exceeds 1")
  }
  let linear = hint(root, 50734)
  let anti_alias = hint(source(50738), 50738)
  guard linear <= 1.0 && anti_alias <= 1.0 else {
    raise Invalid("LinearResponseLimit or AntiAliasStrength exceeds 1")
  }
  let sharpness = if !main && self.entries.contains(50732) {
    self
  } else {
    root
  }
  {
    baseline_noise: hint(root, 50731),
    baseline_sharpness: hint(sharpness, 50732),
    bayer_green_split: split,
    linear_response_limit: linear,
    chroma_blur_radius: self.numbers(50737, 1, [5]).get(0),
    anti_alias_strength: anti_alias,
    shadow_scale: hint(root, 50739),
    noise_reduction_applied: applied,
    noise_profile: source(51041).noise_models(colors),
  }
}

///|
fn Ifd::masked_areas(
  self : Ifd,
  width : Int32,
  height : Int32,
  active : Rect,
) -> Array[Rect] raise DngError {
  guard self.entries.contains(50830) else { return [] }
  guard self.entries.contains(50829) else {
    raise Invalid("MaskedAreas requires ActiveArea")
  }
  let (_, n, _) = self.field(50830, [3, 4])
  guard n % 4 == 0 else { raise Invalid("incomplete MaskedAreas rectangle") }
  guard n <= 4 * 1024 else {
    raise Unsupported("too many MaskedAreas rectangles")
  }
  let v = self.ints(50830, n)
  let areas : Array[Rect] = []
  for start = 0; start < n; start = start + 4 {
    let y = v[start]
    let x = v[start + 1]
    let bottom = v[start + 2]
    let right = v[start + 3]
    guard bottom > y && right > x && bottom <= height && right <= width else {
      raise Invalid("empty or out-of-bounds MaskedAreas rectangle")
    }
    if x < active.x + active.width &&
      active.x < right &&
      y < active.y + active.height &&
      active.y < bottom {
      raise Invalid("MaskedAreas overlaps ActiveArea")
    }
    for a in areas {
      if x < a.x + a.width && a.x < right && y < a.y + a.height && a.y < bottom {
        raise Invalid("overlapping MaskedAreas rectangles")
      }
    }
    areas.push({ x, y, width: right - x, height: bottom - y, })
  }
  areas
}

///|
fn Ifd::user_crop(
  self : Ifd,
  parent : Metadata?,
) -> Array[Double] raise DngError {
  guard self.entries.contains(51125) else {
    return match parent {
      Some(m) => m.default_user_crop
      None => [0.0, 0.0, 1.0, 1.0]
    }
  }
  let v = self.numbers(51125, 4, [5])
  guard v[0] < v[2] && v[1] < v[3] && v[2] <= 1.0 && v[3] <= 1.0 else {
    raise Invalid("invalid DefaultUserCrop")
  }
  v
}
