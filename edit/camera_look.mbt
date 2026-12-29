// SPDX-License-Identifier: Apache-2.0

///|
/// Average areas rather than matching individual pixels. The two pictures can
/// have different resolution, lens correction, denoising and sharpening.
const LOOK_GRID : Int32 = 24

///|
/// Nearly every successful fit ends up closer to the preview than this.
/// A photo that starts out there may stay as it is.
const LOOK_CLOSE : Double = 3.2

///|
priv struct LookPatch {
  l : Double
  a : Double
  b : Double
}

///|
/// D65 Lab with compressed chroma. An equal RGB error matters more near
/// gray than in a saturated patch. This is a fitting space, not Delta E 2000.
fn LookPatch::rgb(red : Double, green : Double, blue : Double) -> LookPatch {
  fn f(t : Double) -> Double {
    if t < 0.00885645 {
      7.787037 * t + 16.0 / 116.0
    } else {
      cbrtf(Float::from_double(t)).to_double()
    }
  }

  let r = srgb_decode(red)
  let g = srgb_decode(green)
  let b = srgb_decode(blue)
  let x = f((0.4124564 * r + 0.3575761 * g + 0.1804375 * b) / 0.95047)
  let y = f(0.2126729 * r + 0.7151522 * g + 0.0721750 * b)
  let z = f((0.0193339 * r + 0.1191920 * g + 0.9503041 * b) / 1.08883)
  let a = 500.0 * (x - y)
  let b = 200.0 * (y - z)
  let c = 1.0 + 0.019 * (a * a + b * b).sqrt()
  { l: 0.85 * (116.0 * y - 16.0), a: 1.25 * a / c, b: b / c, }
}

///|
fn LookPatch::minus(self : LookPatch, other : LookPatch) -> LookPatch {
  { l: self.l - other.l, a: self.a - other.a, b: self.b - other.b, }
}

///|
fn LookPatch::dot(self : LookPatch, other : LookPatch) -> Double {
  self.l * other.l + self.a * other.a + self.b * other.b
}

///|
fn Raster::look_patches(self : Raster) -> FixedArray[LookPatch] {
  let n = LOOK_GRID
  FixedArray::makei(n * n, p => {
    let x = p % n
    let y = p / n
    let x0 = (x * self.width + n / 2) / n
    let x1 = ((x + 1) * self.width + n / 2) / n
    let y0 = (y * self.height + n / 2) / n
    let y1 = ((y + 1) * self.height + n / 2) / n
    let mut r = 0.0
    let mut g = 0.0
    let mut b = 0.0
    for j in y0..<y1 {
      let start = self.index(x0, j)
      for i in 0..<(x1 - x0) {
        let k = start + i * 3
        r += self.data[k].to_double()
        g += self.data[k + 1].to_double()
        b += self.data[k + 2].to_double()
      }
    }
    let area = ((x1 - x0) * (y1 - y0)).to_double()
    LookPatch::rgb(r / area, g / area, b / area)
  })
}

///|
fn look_index(p : Int32, width : Int32, height : Int32, mode : Int32) -> Int32 {
  let x = if (mode & 1) == 0 { p % width } else { width - 1 - p % width }
  let y = if (mode & 2) == 0 { p / width } else { height - 1 - p / width }
  if mode < 4 {
    y * width + x
  } else {
    x * height + y
  }
}

///|
/// Find the orientation by normalized correlation of the lightness fields.
/// A large crop, a different subject or a featureless image gives us no
/// reliable basis for inferring a global adjustment.
fn look_reference(
  source : FixedArray[LookPatch],
  preview : Raster,
  aspect : Double,
) -> (FixedArray[LookPatch], Int32)? {
  let camera = preview.look_patches()
  let n = LOOK_GRID
  let count = camera.length().to_double()
  let mut colored = 0
  let mut from = 0.0
  let mut to = 0.0
  for i, patch in camera {
    if patch.a * patch.a + patch.b * patch.b > 9.0 {
      colored += 1
    }
    from += source[i].l
    to += patch.l
  }
  guard colored * 40 >= camera.length() else { return None }
  from /= count
  to /= count
  let mut v1 = 0.0
  let mut v2 = 0.0
  for i, patch in camera {
    v1 += (source[i].l - from) * (source[i].l - from)
    v2 += (patch.l - to) * (patch.l - to)
  }
  guard v1.min(v2) >= 4.0 * count else { return None }
  let ratio = preview.width.to_double() / preview.height.to_double()
  let mut best = -1
  let mut score = 0.76 * (v1 * v2).sqrt()
  for mode in 0..<8 {
    let target = if mode < 4 { ratio } else { 1.0 / ratio }
    if target.max(aspect) > 1.10 * target.min(aspect) {
      continue
    }
    let mut sum = 0.0
    for p, patch in source {
      sum += (patch.l - from) * (camera[look_index(p, n, n, mode)].l - to)
    }
    if sum > score {
      best = mode
      score = sum
    }
  }
  guard best >= 0 else { return None }
  Some(
    (
      FixedArray::makei(source.length(), p => camera[look_index(p, n, n, best)]),
      best,
    ),
  )
}

///|
/// Suggest ordinary, editable settings from a small sRGB camera preview.
/// Use an as-shot renderer with a scene covering the whole photograph.
/// The current viewport and its last rendered raster are left alone.
/// Pass both the as-shot (kelvin, tint) and a function that rebuilds the
/// photo at a requested white balance to include those two sliders.
/// Apply the returned balance to the photo before rendering as usual.
///
/// Returns None for a missing, monochrome or poorly matched preview, or
/// if a global edit does not reliably improve it. When the photo is about
/// as close as a fit gets to begin with, the answer is the default edits.
/// The check also compares mean CIEDE2000 in each of the eight mixer
/// bands covering at least 0.3% of the sampled preview. It cannot match
/// local retouching or guarantee an improvement at every pixel.
///
/// ```mbt check
/// test {
///   let scene = @edit.Scene::new(48, 32, FixedArray::make(48 * 32 * 3, 0.3F))
///   let photo = @edit.Photo::new(48, 32)
///   let maps = @edit.Analysis::deferred(scene, photo)
///   let renderer = @edit.Renderer::new(photo, maps, scene, 48, 32)
///   let neutral = renderer.render(@edit.Edits::new())
///   assert_true(renderer.camera_look(Some(neutral)) is None)
/// }
/// ```
pub fn Renderer::camera_look(
  self : Renderer,
  preview : Raster?,
  as_shot? : (Double, Double),
  balance? : (Double, Double) -> Photo?,
) -> Edits? {
  guard preview is Some(camera) && camera.width.min(camera.height) >= LOOK_GRID else {
    return None
  }
  let photo = self.photo
  let scene = self.scene
  let w = photo.width.to_double()
  let h = photo.height.to_double()
  guard w.min(h) >= LOOK_GRID.to_double() &&
    scene.x <= 0.0 &&
    scene.y <= 0.0 &&
    scene.x + scene.width.to_double() * scene.step >= w &&
    scene.y + scene.height.to_double() * scene.step >= h else {
    return None
  }
  let scale = (144.0 / w.max(h)).min(1.0)
  let width = (w * scale).round().to_int()
  let height = (h * scale).round().to_int()
  guard width.min(height) >= LOOK_GRID else { return None }
  let maps = scene.analysis(photo, haze=false)
  let small = Renderer::new(photo, maps, scene, width, height, scale~)
  let trial = small.look_trial()
  let source = trial(Edits::new()).look_patches()
  guard look_reference(source, camera, w / h) is Some((target, mode)) else {
    return None
  }
  let before = look_error(source, target, holdout=true, weighted=false)
  guard before > 2.0 else { return Some(Edits::new()) }
  let shot = match as_shot {
    Some((k, t)) if k >= 2000.0 &&
      k <= 15000.0 &&
      t.abs() <= 150.0 &&
      balance is Some(_) => as_shot
    _ => None
  }
  // Adjacent tone and saturation probes share the same linear pixels.
  // Rebuilding the photo would invalidate them on every render.
  let mut current = (None, 0.0)
  let mut regional = false
  fn select_balance(edits : Edits) -> Bool {
    let key = (edits.temperature, edits.tint)
    if key != current {
      let adjusted = match (edits.temperature, balance) {
        (Some(k), Some(make)) => {
          guard make(k, edits.tint) is Some(next) else { return false }
          next
        }
        _ => photo
      }
      small.update(adjusted, maps)
      current = key
    }
    true
  }

  fn render(v : FixedArray[Double]) -> FixedArray[LookPatch]? {
    let edits = look_edits(v, shot, regional~)
    guard select_balance(edits) else { return None }
    Some(trial(edits).look_patches())
  }

  let knobs = if shot is Some(_) { 7 } else { 5 }
  // The first regional trial starts at the same zero settings. Reuse
  // the derivatives of the ordinary sliders at that point.
  let common = FixedArray::make(knobs, None)
  let (simple, image) = look_fit(
    FixedArray::make(knobs, 0.0),
    source,
    target,
    render,
    3,
    common~,
  )
  let mut best = simple
  let mut best_image = image
  let mut after = look_error(image, target, holdout=true)
  // Opening shadows and rolling off highlights can take the place of an
  // exposure change. Start that trial at the original exposure and only
  // pay for the regional maps if the simple fit leaves a tonal mismatch.
  if look_zone_error(source, image, target, holdout=false) > 2.2 {
    regional = true
    let (zones, result) = look_fit(
      FixedArray::make(knobs + 2, 0.0),
      source,
      target,
      render,
      3,
      negative=knobs,
      common~,
    )
    let error = look_error(result, target, holdout=true)
    let gain = look_zone_error(source, image, target, holdout=true) -
      look_zone_error(source, result, target, holdout=true)
    if error < after - 0.12 || (gain > 0.25 && error < after + 0.05) {
      best = zones
      best_image = result
      after = error
    } else {
      regional = false
    }
  }
  // Only add a curve when the ordinary sliders leave a visible error.
  if after > 1.5 {
    let initial = FixedArray::make(best.length() + 4, 0.0)
    best.blit_to(initial, len=best.length())
    let (curved, result) = look_fit(
      initial,
      best_image,
      target,
      render,
      2,
      curve=true,
    )
    let error = look_error(result, target, holdout=true)
    if error < after - 0.18 {
      best = curved
      after = error
    }
  }
  let base = look_edits(best, shot, regional~)
  guard select_balance(base) else { return None }
  // Recompute the maps only for the final balance, as in an export.
  if regional && base.temperature is Some(_) {
    small.update(small.photo, scene.analysis(small.photo, haze=false))
  }
  let fitted = trial(base).look_patches()
  let mut chosen = base
  after = look_error(fitted, target, holdout=true)
  if after > 1.8 {
    let (v, pixels) = look_fit(
      FixedArray::make(6, 0.0),
      fitted,
      target,
      v => Some(trial(look_channels(base, v)).look_patches()),
      2,
    )
    if look_error(pixels, target, holdout=true) <
      after - (0.04 * after).max(0.14) {
      chosen = look_channels(base, v)
    }
  }
  // Check the whole range equally before recommending a preset.
  let scale = (192.0 / w.max(h)).min(1.0)
  let check = Renderer::new(
    photo,
    maps,
    scene,
    (w * scale).round().to_int(),
    (h * scale).round().to_int(),
    scale~,
  )
  let proof = check.look_trial()
  let original = proof(Edits::new())
  let hues = LookHues::new(camera, mode, original)
  let reference = hues.errors(original)
  check.update(small.photo, small.analysis)
  fn passes_holdout(edits : Edits) -> Bool {
    let result = trial(edits).look_patches()
    let mean = look_error(result, target, holdout=true, weighted=false)
    mean < before * 0.9 && before - mean > 0.8
  }
  fn try_colors(edits : Edits, mixer_only : Bool) -> Edits? {
    let image = proof(edits)
    let plain = hues.score(reference, image)
    let mixed = hues.mix(image, edits)
    let improved = hues.score(reference, proof(mixed))
    let pick = match (plain, improved) {
      (Improved(a), Improved(b)) if b < a - 0.16 => mixed
      (Improved(_), _) => edits
      (_, Improved(_)) => mixed
      (_, SmallBand(i)) if mixer_only =>
        return hues.retry_mixer(reference, mixed, i, proof, passes_holdout)
      _ => return None
    }
    if passes_holdout(pick) {
      Some(pick)
    } else {
      None
    }
  }
  if try_colors(chosen, false) is Some(result) {
    return Some(result)
  }
  if base.saturation != 0.0 || chosen != base {
    if try_colors({ ..base, saturation: 0.0, }, false) is Some(result) {
      return Some(result)
    }
  }
  // A selective camera adjustment can leave whole bands identical.
  // In that case even a slight global change to the tone would hurt.
  small.update(photo, maps)
  check.update(photo, maps)
  match try_colors(Edits::new(), true) {
    None if before < LOOK_CLOSE => Some(Edits::new())
    result => result
  }
}

///|
/// During fitting the same camera RGB is often sent through several sets
/// of curves and mixer settings. Reuse the display transform until the
/// white balance, regional maps or a scene-linear adjustment changes.
fn Renderer::look_trial(self : Renderer) -> (Edits) -> Raster {
  let display = FixedArray::make(self.width * self.height * 3, 0.0F)
  let mut last_photo = self.photo
  let mut last_maps = self.analysis
  let mut saved = None
  edits => {
    let key = (
      edits.exposure,
      edits.brightness,
      edits.highlights,
      edits.shadows,
    )
    let reuse_display = saved == Some(key) &&
      physical_equal(self.photo, last_photo) &&
      physical_equal(self.analysis, last_maps)
    saved = Some(key)
    last_photo = self.photo
    last_maps = self.analysis
    self.draw(edits, cache=true, display=(display, reuse_display))
  }
}
