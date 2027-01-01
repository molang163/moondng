// SPDX-License-Identifier: Apache-2.0

///|
// How strong the sensor noise of a photograph is. Many files carry no noise
// profile and some carry a wrong one, and neither knows what interpolation,
// lens corrections and scaling do to the noise. So the noise is measured in
// flat parts of the photograph, after the same steps as the picture itself.

///|
/// Side length in full-resolution photograph pixels of each square RGB patch
/// used to measure noise.
///
/// ```mbt check
/// test {
///   let side = @edit.NOISE_TILE
///   let patch = FixedArray::make(side * side * 3, 0.0F)
///   assert_true(@edit.NoiseSample::new(patch) is None)
/// }
/// ```
pub const NOISE_TILE : Int32 = 128

///|
const NOISE_TILES : Int32 = 32

///|
/// Noise measurements from flat regions of a single photograph. Pass the
/// sample to `Photo::new` to enable noise reduction at different zoom levels.
///
/// ```mbt check
/// test {
///   let side = @edit.NOISE_TILE
///   let patch = FixedArray::make(side * side * 3, 0.2F)
///   patch[1] = 0.21F
///   let sample = @edit.NoiseSample::new(patch)
///   let photo = @edit.Photo::new(side, side, noise?=sample)
///   assert_true(photo.noise is Some(_))
/// }
/// ```
struct NoiseSample {
  /// The parts below each other.
  tiles : Scene
  count : Int32
  /// Light that adds one to the variance counted in it, as with photons.
  unit : Float
  /// Variance without light in these units.
  dark : Float
  limits : Map[Int32, NoiseLimits]
}

///|
/// Noise of one zoom level after `NoiseSample::steady`.
priv struct NoiseLimits {
  /// Mean square of every coefficient, for brightness in full size and two
  /// color differences in half the size.
  squares : Array[FixedArray[Float]]
  /// The part of each that reaches the coarser scales.
  coarse : FixedArray[Float]
  /// Mean square of color differences too fine for half the size.
  fine : FixedArray[Float]
  /// Variance of brightness and the color differences.
  total : FixedArray[Float]
}

///|
/// Find up to 32 flat patches at different brightness levels in an overview of
/// the whole photograph. Pass the full pixel dimensions and use the returned
/// upper left corners to read full-resolution `NOISE_TILE` squares for
/// `NoiseSample::new`.
///
/// ```mbt check
/// test {
///   let pixels = FixedArray::make(8 * 8 * 3, 0.25F)
///   let overview = @edit.Scene::new(8, 8, pixels, step=16.0)
///   assert_eq(overview.flat_parts(128, 128), [(0, 0)])
/// }
/// ```
pub fn Scene::flat_parts(
  self : Scene,
  width : Int32,
  height : Int32,
) -> Array[(Int32, Int32)] {
  let level = self.levels[0]
  let side = NOISE_TILE.to_double() / self.step
  let found = []
  for j in 0..<(height / NOISE_TILE) {
    for i in 0..<(width / NOISE_TILE) {
      let x = (i.to_double() * side).to_int()
      let y = (j.to_double() * side).to_int()
      if level.structure(x, y, (side / 8.0).to_int().max(1)) is Some((s, light)) {
        found.push((s, light, (i * NOISE_TILE, j * NOISE_TILE)))
      }
    }
  }
  found.sort_by_key(p => p.0)
  // Take the flattest of every brightness first, then the flattest left.
  let chosen = []
  let rest = []
  let taken : Map[Int32, Int32] = Map([])
  for p in found {
    let n = taken.get(p.1).unwrap_or(0)
    if n < NOISE_TILES / 4 && chosen.length() < NOISE_TILES {
      taken[p.1] = n + 1
      chosen.push(p.2)
    } else {
      rest.push(p.2)
    }
  }
  for p in rest {
    if chosen.length() < NOISE_TILES {
      chosen.push(p)
    }
  }
  chosen
}

///|
/// Unevenness of 8×8 cells of `cell` × `cell` pixels, whose noise is mostly
/// averaged out, and the brightness in half stops. Nothing if a cell is
/// close to the largest value, where noise is cut off.
fn Level::structure(
  self : Level,
  x : Int32,
  y : Int32,
  cell : Int32,
) -> (Double, Int32)? {
  if x + 8 * cell > self.width || y + 8 * cell > self.height {
    return None
  }
  let sum = [0.0, 0.0, 0.0]
  let squares = [0.0, 0.0, 0.0]
  let share = 1.0 / (cell * cell).to_double()
  for j in 0..<8 {
    for i in 0..<8 {
      for c in 0..<3 {
        let mut v = 0.0
        for q in 0..<cell {
          let at = ((y + j * cell + q) * self.width + x + i * cell) * 3 + c
          for p in 0..<cell {
            v += self.data[at + p * 3].to_double()
          }
        }
        let v = v * share
        if v > 0.8 {
          return None
        }
        // Noise grows with the root of the light.
        let v = (v.max(0.0) + 0.0005).sqrt()
        sum[c] += v
        squares[c] += v * v
      }
    }
  }
  let mut uneven = 0.0
  for c in 0..<3 {
    let mean = sum[c] / 64.0
    uneven += squares[c] / 64.0 - mean * mean
  }
  let light = (4.0 * @math.log2(sum[1] / 64.0)).floor().to_int()
  Some((uneven, light))
}

///|
/// Estimate noise from consecutive full-resolution squares of interleaved
/// linear RGB, each `NOISE_TILE` pixels per side. Returns `None` without a
/// complete tile or measurable noise, and trailing partial tiles can cause an
/// abort.
///
/// ```mbt check
/// test {
///   let side = @edit.NOISE_TILE
///   let tile = FixedArray::makei(side * side * 3, i => {
///     if i % 2 == 0 {
///       0.249F
///     } else {
///       0.251F
///     }
///   })
///   assert_true(@edit.NoiseSample::new(tile) is Some(_))
/// }
/// ```
pub fn NoiseSample::new(data : FixedArray[Float]) -> NoiseSample? {
  let count = data.length() / (NOISE_TILE * NOISE_TILE * 3)
  if count == 0 {
    return None
  }
  let white = white_squares.force()
  // Variance of fine green detail against brightness.
  let found = Array::makei(count, t => {
    let green = Plane::new(NOISE_TILE, NOISE_TILE)
    let at = t * NOISE_TILE * NOISE_TILE
    let mut mean = 0.0
    for i in 0..<green.data.length() {
      let v = data[(at + i) * 3 + 1]
      green.data[i] = v
      mean += v.to_double()
    }
    let squares = green.squares(8)
    let mut sum = 0.0
    let mut bins = 0
    for i in 0..<64 {
      if i / 8 + i % 8 >= 4 {
        sum += squares[i] / white[i]
        bins += 1
      }
    }
    ((mean / green.data.length().to_double()).max(0.0), sum / bins.to_double())
  })
  // The variance is unit · x + dark · unit². Try values for `dark` and keep
  // the one for which all parts agree best about `unit`. A usual value comes
  // first, for photographs with a single brightness.
  let mut best = (0.0, 0.0)
  let mut least = 1.0e300
  for dark in [8.0, 4.0, 16.0, 2.0, 32.0, 1.0, 64.0, 128.0, 256.0, 1024.0] {
    let units = found.map(p => {
      let (light, variance) = p
      ((light * light + 4.0 * dark * variance).sqrt() - light) / (2.0 * dark)
    })
    units.sort()
    let middle = units[count / 2]
    if middle <= 0.0 {
      return None
    }
    let spread = units.map(u => (u / middle - 1.0).abs())
    spread.sort()
    if spread[count / 2] < 0.95 * least {
      least = spread[count / 2]
      best = (middle, dark)
    }
  }
  let tiles = Scene::new(NOISE_TILE, NOISE_TILE * count, data)
  Some({
    tiles,
    count,
    unit: Float::from_double(best.0),
    dark: Float::from_double(best.1),
    limits: Map([]),
  })
}

///|
/// Mean squares of the coefficients of blocks `step` pixels apart.
fn Plane::squares(self : Plane, step : Int32) -> FixedArray[Double] {
  let block = FixedArray::make(64, 0.0F)
  let sums = FixedArray::make(64, 0.0)
  let mut count = 0
  for y in block_starts(self.height, 0, step) {
    for x in block_starts(self.width, 0, step) {
      self.load(x, y, block)
      for i in 0..<64 {
        let v = block[i].to_double()
        sums[i] += v * v
      }
      count += 1
    }
  }
  let share = 1.0 / count.to_double()
  sums.map(v => v * share)
}

///|
/// `Plane::squares` of independent noise with variance one.
let white_squares : @lazy.Lazy[FixedArray[Double]] = @lazy.Lazy(() => {
  fn gain(k : Int32) -> Double {
    if k == 0 {
      1.0
    } else {
      let c = @math.cos(k.to_double() * @math.PI / 16.0)
      2.0 * c * c
    }
  }

  FixedArray::makei(64, i => 64.0 * gain(i / 8) * gain(i % 8))
})

///|
/// The same for noise with variance one that `Plane::clean_scales` has already
/// worked on, for each coarser scale.
let coarse_squares : @lazy.Lazy[Array[FixedArray[Double]]] = @lazy.Lazy(() => {
  let side = GRAIN_SIDE
  let all = FixedArray::make(64, 3.0e38F)
  let mut plane : Plane = {
    width: side,
    height: side,
    data: grain_pattern.force(),
  }
  let list = []
  for _ in 0..<3 {
    let { width, height, .. } = plane
    plane = plane.clean(all, 0, 0, block_shares(width, height, 0, 0)).halve()
    list.push(plane.squares(3))
  }
  list
})

///|
/// Give noise the same strength everywhere, about one: twice the root of the
/// light counted in photons.
fn NoiseSample::steady(self : NoiseSample, x : Float) -> Float {
  let v = x / self.unit + self.dark + 0.375F
  if v > 0.0F {
    2.0F * v.sqrt()
  } else {
    0.0F
  }
}

///|
/// Undo `steady`.
fn NoiseSample::light(self : NoiseSample, v : Float) -> Float {
  (0.25F * v * v - self.dark - 0.375F) * self.unit
}

///|
/// Brightness, or a color difference: red or blue minus green. Green has the
/// least noise and most of the sharpness.
fn NoiseSample::plane(
  self : NoiseSample,
  data : FixedArray[Float],
  width : Int32,
  height : Int32,
  kind : Int32,
) -> Plane {
  let plane = Plane::new(width, height)
  let out = plane.data
  for i in 0..<out.length() {
    let g = self.steady(data[i * 3 + 1])
    out[i] = match kind {
      0 =>
        g +
        0.15F *
        (self.steady(data[i * 3]) + self.steady(data[i * 3 + 2]) - g - g)
      1 => self.steady(data[i * 3]) - g
      _ => self.steady(data[i * 3 + 2]) - g
    }
  }
  plane
}

///|
/// Measure the noise of views at `scale` finished pixels per photograph
/// pixel. `turned` views are interpolated in both directions.
fn NoiseSample::measure(
  self : NoiseSample,
  scale : Double,
  turned : Bool,
) -> NoiseLimits {
  // Similar scales share one measurement.
  let step = (8.0 * @math.log2(scale)).round().to_int().min(0)
  let key = 2 * step + (if turned { 1 } else { 0 })
  if self.limits.get(key) is Some(limits) {
    return limits
  }
  let scale = @math.pow(2.0, step.to_double() / 8.0)
  // Too little of a flat part is left in small views. Averaging more pixels
  // lowers the noise in a known way.
  let used = scale.max(0.3)
  let share = scale / used * (scale / used)
  let side = ((NOISE_TILE.to_double() * used * 0.85).to_int() & -2).min(96)
  let angle = if turned { 10.0 * @math.PI / 180.0 } else { 0.0 }
  let cos = @math.cos(angle)
  let sin = @math.sin(angle)
  let half = side.to_double() / used / 2.0
  let found = Array::makei(self.count, t => {
    let middle = NOISE_TILE.to_double() / 2.0
    let mapping : Mapping = {
      a: cos,
      b: -sin,
      c: sin,
      d: cos,
      tx: middle - (cos - sin) * half,
      ty: middle + (t * NOISE_TILE).to_double() - (sin + cos) * half,
    }
    let data = self.tiles.view(mapping, side, side, scale=used).data
    let row = []
    row.append(self.plane(data, side, side, 0).squares(8)[:])
    for kind in 1..<3 {
      let plane = self.plane(data, side, side, kind)
      let half = plane.halve()
      row.append(half.squares(6)[:])
      plane.add_double(half, -1.0F)
      let mut sum = 0.0
      for v in plane.data {
        sum += v.to_double() * v.to_double()
      }
      row.push(sum / plane.data.length().to_double())
    }
    row
  })
  // Structure in some of the parts only makes them stronger, so take a value
  // below the middle.
  fn typical(k : Int32) -> Double {
    let values = found.map(row => row[k])
    values.sort()
    values[values.length() * 2 / 5] * share
  }

  let squares = Array::makei(3, kind => {
    let at = if kind == 0 { 0 } else { 64 + (kind - 1) * 65 }
    let values = FixedArray::makei(64, i => typical(at + i))
    FixedArray::makei(64, i => {
      Float::from_double((values[i] + values[i / 8 + i % 8 * 8]) / 2.0)
    })
  })
  let white = white_squares.force()
  let coarse = Array::makei(3, kind => {
    let values = squares[kind]
    // Interpolation already smooths color. Its first horizontal and vertical
    // frequencies predict the blotches that survive on larger scales.
    let low = if kind == 0 { [1, 2, 8, 9, 10, 16, 17, 18] } else { [1, 8] }
    let mut sum = 0.0
    for i in low {
      sum += values[i].to_double() / white[i]
    }
    Float::from_double(sum / low.length().to_double())
  })
  let fine = FixedArray::makei(2, i => Float::from_double(typical(128 + 65 * i)))
  let total = FixedArray::makei(3, kind => {
    let mut sum = 0.0
    for i in 1..<64 {
      sum += squares[kind][i].to_double() / white[i]
    }
    Float::from_double(sum / 63.0) +
    (if kind > 0 { fine[kind - 1] } else { 0.0F })
  })
  let limits : NoiseLimits = {
    squares,
    coarse: FixedArray::from_array(coarse),
    fine,
    total,
  }
  self.limits[key] = limits
  limits
}

///|
/// Color blotches can extend beyond the coarsest luminance blocks.
fn noise_scales(scale : Double, color~ : Bool = false) -> Int32 {
  let levels = if scale > 0.7 { 3 } else if scale > 0.35 { 2 } else { 1 }
  if color {
    levels + 1
  } else {
    levels
  }
}

///|
/// Largest squares to drop on every scale. `strength` counts in units of the
/// noise.
fn NoiseLimits::for_scales(
  self : NoiseLimits,
  kind : Int32,
  scales : Int32,
  strength : Float,
) -> Array[FixedArray[Float]] {
  let k = strength * strength
  Array::makei(scales, n => {
    if n == 0 {
      self.squares[kind].map(v => v * k)
    } else {
      coarse_squares.force()[n - 1].map(v => {
        Float::from_double(v) * self.coarse[kind] * k
      })
    }
  })
}
