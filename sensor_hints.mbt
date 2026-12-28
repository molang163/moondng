// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// A linear model of noise variance at normalized signal `x`.
/// Compute the variance as `scale * x + offset`.
///
/// ```mbt check
/// test {
///   let models = @moondng.inspect_dng(example_dng()).hints.noise_profile
///   let variance = models.map(m => m.scale * 0.5 + m.offset)
///   assert_true(variance.all(v => v >= 0.0))
/// }
/// ```
#derive(Debug, ToJson)
pub struct NoiseModel {
  scale : Double
  offset : Double
}

///|
/// Advisory noise and processing values with DNG defaults. A single noise
/// model covers every plane, multiple models follow CFAPlaneColor order,
/// and an empty array means no usable profile.
///
/// ```mbt check
/// test {
///   let hints = @moondng.inspect_dng(example_dng()).hints
///   assert_eq(hints.linear_response_limit, 1.0)
/// }
/// ```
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
  signed~ : Bool = false,
) -> Double? raise DngError {
  let a = self.word(pos)
  let b = self.word(pos + 4)
  if a == 0 && b == 0 {
    return None
  }
  guard b != 0 else { raise Invalid("zero denominator in tag \{tag}") }
  if signed {
    Some(a.to_double() / b.to_double())
  } else {
    Some(
      a.reinterpret_as_uint().to_double() / b.reinterpret_as_uint().to_double(),
    )
  }
}

///|
fn Ifd::noise_models(
  self : Ifd,
  colors : Int32,
  issues : Array[CompatibilityIssue],
) -> Array[NoiseModel] raise DngError {
  guard self.entries.contains(51041) else { return [] }
  let (kind, count, _) = self.field(51041, [12, 5, 10])
  guard count == 2 || count == 2 * colors else {
    raise Invalid("NoiseProfile must have one pair or one pair per color plane")
  }
  let values = self.numbers(51041, count, [kind])
  let models = Array::makei(count / 2, i => {
    let scale = values[2 * i]
    let offset = values[2 * i + 1]
    guard scale > 0.0 && offset >= 0.0 else {
      raise Invalid("invalid NoiseProfile scale or offset")
    }
    NoiseModel::{ scale, offset, }
  })
  if kind != 12 {
    issues.push({
      field: "NoiseProfile",
      message: "expected DOUBLE, read rational noise coefficients",
    })
  }
  models
}

///|
fn Ifd::sensor_hints(
  self : Ifd,
  root : Ifd,
  colors : Int32,
  issues : Array[CompatibilityIssue],
  main~ : Bool,
) -> SensorHints {
  // Some cameras put raw hints in IFD0 alongside a thumbnail. Never
  // transfer a sensor noise model to an independent auxiliary image.
  fn source(tag : Int32) -> Ifd {
    if main && !self.entries.contains(tag) {
      root
    } else {
      self
    }
  }
  fn hint(dir : Ifd, tag : Int32, name : String) -> Double {
    annotation(issues, name, 1.0, () => {
      let n = dir.numbers(tag, 1, [5], default=[1.0])[0]
      if tag is (50734 | 50738) && n > 1.0 {
        raise Invalid("\{name} exceeds 1")
      }
      n
    })
  }
  let split = annotation(issues, "BayerGreenSplit", 0U, () => {
    guard self.entries.contains(50733) else { return 0U }
    let (_, _, pos) = self.field(50733, [4], count=1)
    self.file.word(pos).reinterpret_as_uint()
  })
  let applied = annotation(issues, "NoiseReductionApplied", None, () => {
    let dir = source(50935)
    guard dir.entries.contains(50935) else { return None }
    let (_, _, pos) = dir.field(50935, [5], count=1)
    let value = dir.file.optional_ratio(pos, 50935)
    if value is Some(r) && r > 1.0 {
      raise Invalid("NoiseReductionApplied exceeds 1")
    }
    value
  })
  let sharpness = if !main && self.entries.contains(50732) {
    self
  } else {
    root
  }
  {
    baseline_noise: hint(root, 50731, "BaselineNoise"),
    baseline_sharpness: hint(sharpness, 50732, "BaselineSharpness"),
    bayer_green_split: split,
    linear_response_limit: hint(root, 50734, "LinearResponseLimit"),
    chroma_blur_radius: annotation(issues, "ChromaBlurRadius", None, () => {
      self.numbers(50737, 1, [5]).get(0)
    }),
    anti_alias_strength: hint(source(50738), 50738, "AntiAliasStrength"),
    shadow_scale: hint(root, 50739, "ShadowScale"),
    noise_reduction_applied: applied,
    noise_profile: annotation(issues, "NoiseProfile", [], () => {
      source(51041).noise_models(colors, issues)
    }),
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
  let (_, n, _) = self.field(50830, [3, 4])
  guard n <= 4 * 1024 else {
    raise Unsupported("too many MaskedAreas rectangles")
  }
  guard self.entries.contains(50829) else {
    raise Invalid("MaskedAreas requires ActiveArea")
  }
  guard n % 4 == 0 else { raise Invalid("incomplete MaskedAreas rectangle") }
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
  issues : Array[CompatibilityIssue],
) -> Array[Double] raise DngError {
  guard self.entries.contains(51125) else {
    return match parent {
      Some(m) => m.default_user_crop
      None => [0.0, 0.0, 1.0, 1.0]
    }
  }
  let v = self.numbers(51125, 4, [5], recover=("DefaultUserCrop", issues))
  guard v[0] < v[2] && v[1] < v[3] && v[2] <= 1.0 && v[3] <= 1.0 else {
    raise Invalid("invalid DefaultUserCrop")
  }
  v
}
