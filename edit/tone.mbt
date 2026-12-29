// SPDX-License-Identifier: Apache-2.0

///|
/// Regional brightness and haze maps shared by previews, zoomed views and
/// exports. A guided filter (He, Sun and Tang 2013) uses coefficients from a
/// small copy to estimate local brightness at any resolution while preserving
/// edges.
///
/// ```mbt check
/// test {
///   let overview = @edit.Scene::new(8, 4, FixedArray::make(96, 0.5F), step=160.0)
///   let maps = @edit.Analysis::new(overview, @edit.Photo::new(1280, 640))
///   assert_eq(maps.scale_x, 0.5)
/// }
/// ```
pub struct Analysis {
  width : Int32
  height : Int32
  /// Map pixels per photograph pixel.
  scale_x : Double
  scale_y : Double
  priv regions : @lazy.Lazy[RegionMaps]
  priv mut brightness : @lazy.Lazy[RegionMaps]?
}

///|
priv struct RegionMaps {
  /// Region = slope · log2 luminance + offset, interleaved with the same
  /// pair for the share of light that comes from haze.
  maps : FixedArray[Float]
  /// Linear color of the haze.
  air : FixedArray[Float]
}

///|
/// Longer side of the small copy.
const ANALYSIS_EDGE : Int32 = 640

///|
/// Added before the logarithm, so noise near black does not count as detail.
const LOG_FLOOR : Float = 0.0009765625F

///|
/// Contrast in stops, squared, that separates texture from an edge.
const TEXTURE_VARIANCE : Float = 0.3F

///|
/// Measure brightness and haze from a scene covering the whole photograph. The
/// scene may be a reduced overview with its `step` set to match the
/// photograph.
///
/// ```mbt check
/// test {
///   let scene = @edit.Scene::new(4, 2, FixedArray::make(24, 0.5F), step=2.0)
///   let maps = @edit.Analysis::new(scene, @edit.Photo::new(8, 4))
///   assert_eq((maps.width, maps.height), (8, 4))
/// }
/// ```
pub fn Analysis::new(scene : Scene, photo : Photo) -> Analysis {
  let analysis = Analysis::deferred(scene, photo)
  ignore(analysis.maps(true))
  analysis
}

///|
/// Measure brightness on the first regional edit, adding haze only when
/// needed. Keep the scene and color transform unchanged during use.
/// Plain previews and exposure changes do not need these maps.
pub fn Analysis::deferred(scene : Scene, photo : Photo) -> Analysis {
  scene.analysis(photo, haze=true)
}

///|
// The full analysis includes the same brightness coefficients. Drop the
// smaller calculation before building it, including on the first edit.
fn Analysis::maps(self : Analysis, haze : Bool) -> RegionMaps {
  if !haze && self.brightness is Some(light) {
    return light.force()
  }
  self.brightness = None
  self.regions.force()
}

///|
// The camera preset only probes brightness adjustments. They need the
// same guided luminance map as exports, but never use the haze estimate.
fn Scene::analysis(scene : Scene, photo : Photo, haze~ : Bool) -> Analysis {
  let width = photo.width
  let height = photo.height
  let scale = (ANALYSIS_EDGE.to_double() / width.max(height).to_double()).min(
    1.0,
  )
  let w = (width.to_double() * scale).round().to_int().max(1)
  let h = (height.to_double() * scale).round().to_int().max(1)
  {
    width: w,
    height: h,
    scale_x: w.to_double() / width.to_double(),
    scale_y: h.to_double() / height.to_double(),
    regions: @lazy.Lazy(() => measure_regions(scene, photo, w, h, scale, haze)),
    brightness: if haze {
      Some(@lazy.Lazy(() => measure_regions(scene, photo, w, h, scale, false)))
    } else {
      None
    },
  }
}

///|
fn measure_regions(
  scene : Scene,
  photo : Photo,
  w : Int32,
  h : Int32,
  scale : Double,
  with_haze : Bool,
) -> RegionMaps {
  let view = scene.view(
    Geometry::whole().mapping(photo.width, photo.height),
    w,
    h,
    scale~,
  )
  let rgb = view.data
  if photo.to_linear is Some(f) {
    let row = FixedArray::make(w * 3, 0.0F)
    for y in 0..<h {
      rgb.blit_to(row, len=w * 3, src_offset=y * w * 3)
      f(row, w, 0.5 / scale, (y.to_double() + 0.5) / scale, 1.0 / scale, 0.0)
      row.blit_to(rgb, len=w * 3, dst_offset=y * w * 3)
    }
  }
  let count = w * h
  let light = FixedArray::makei(count, p => {
    log2f(luminance(rgb, p * 3).max(0.0F) + LOG_FLOOR)
  })
  let radius = (w.max(h) / 32).max(1)
  let mean = light.copy()
  box_mean(mean, w, h, radius)
  let variance = light.map(v => v * v)
  box_mean(variance, w, h, radius)
  for p in 0..<count {
    variance[p] = (variance[p] - mean[p] * mean[p]).max(0.0F)
  }
  let slope = FixedArray::makei(count, p => {
    variance[p] / (variance[p] + TEXTURE_VARIANCE)
  })
  let offset = FixedArray::makei(count, p => mean[p] * (1.0F - slope[p]))
  let planes = [slope, offset]
  let air = if with_haze {
    let (air, haze) = measure_haze(rgb, w, h)
    let mixed = FixedArray::makei(count, p => light[p] * haze[p])
    box_mean(mixed, w, h, radius)
    box_mean(haze, w, h, radius)
    let haze_slope = FixedArray::makei(count, p => {
      (mixed[p] - mean[p] * haze[p]) / (variance[p] + 0.02F)
    })
    let haze_offset = FixedArray::makei(count, p => {
      haze[p] - haze_slope[p] * mean[p]
    })
    planes.push(haze_slope)
    planes.push(haze_offset)
    air
  } else {
    [0.0F, 0.0F, 0.0F]
  }
  let maps = FixedArray::make(count * 4, 0.0F)
  for c, plane in planes {
    box_mean(plane, w, h, radius)
    for p in 0..<count {
      maps[p * 4 + c] = plane[p]
    }
  }
  { maps, air, }
}

///|
fn luminance(rgb : FixedArray[Float], i : Int32) -> Float {
  0.2126F * rgb[i] + 0.7152F * rgb[i + 1] + 0.0722F * rgb[i + 2]
}

///|
/// Replace every value by the mean of the square window around it. Windows
/// shrink at the border.
fn box_mean(
  plane : FixedArray[Float],
  width : Int32,
  height : Int32,
  radius : Int32,
) -> Unit {
  let line = FixedArray::make(width.max(height), 0.0F)
  for y in 0..<height {
    let at = y * width
    plane.blit_to(line, len=width, src_offset=at)
    let mut sum = 0.0F
    for x in 0..<radius.min(width) {
      sum += line[x]
    }
    for x in 0..<width {
      if x + radius < width {
        sum += line[x + radius]
      }
      if x - radius > 0 {
        sum -= line[x - radius - 1]
      }
      let count = (x + radius).min(width - 1) - (x - radius).max(0) + 1
      plane[at + x] = sum / Float::from_int(count)
    }
  }
  // Whole rows at a time stay in the cache.
  let sums = FixedArray::make(width, 0.0F)
  let source = plane.copy()
  for y in 0..<radius.min(height) {
    for x in 0..<width {
      sums[x] += source[y * width + x]
    }
  }
  for y in 0..<height {
    let count = (y + radius).min(height - 1) - (y - radius).max(0) + 1
    let share = 1.0F / Float::from_int(count)
    let enter = if y + radius < height { (y + radius) * width } else { -1 }
    let leave = if y - radius > 0 { (y - radius - 1) * width } else { -1 }
    for x in 0..<width {
      let mut sum = sums[x]
      if enter >= 0 {
        sum += source[enter + x]
      }
      if leave >= 0 {
        sum -= source[leave + x]
      }
      sums[x] = sum
      plane[y * width + x] = sum * share
    }
  }
}

///|
/// Haze adds light to all three channels, so in a small window its share is
/// at most the smallest channel relative to the haze color (dark channel
/// prior, He, Sun and Tang 2009). Returns the color and the share.
fn measure_haze(
  rgb : FixedArray[Float],
  width : Int32,
  height : Int32,
) -> (FixedArray[Float], FixedArray[Float]) {
  let count = width * height
  let dark = FixedArray::makei(count, p => {
    rgb[p * 3].min(rgb[p * 3 + 1]).min(rgb[p * 3 + 2]).clamp(min=0.0F, max=1.0F)
  })
  let radius = (width.max(height) / 90).max(1)
  window_min(dark, width, height, radius)
  // The haze color is the average of the most opaque thousandth.
  let bins = FixedArray::make(1025, 0)
  for v in dark {
    bins[(v * 1024.0F).to_int()] += 1
  }
  let mut limit = 1024
  let mut found = bins[1024]
  while limit > 0 && found * 1000 < count {
    limit -= 1
    found += bins[limit]
  }
  let sum = FixedArray::make(3, 0.0)
  for p in 0..<count {
    if (dark[p] * 1024.0F).to_int() >= limit {
      for c in 0..<3 {
        sum[c] += rgb[p * 3 + c].to_double()
      }
    }
  }
  let air = FixedArray::makei(3, c => {
    Float::from_double((sum[c] / found.to_double()).clamp(min=0.05, max=1.0))
  })
  let share = FixedArray::makei(count, p => {
    (rgb[p * 3] / air[0])
    .min(rgb[p * 3 + 1] / air[1])
    .min(rgb[p * 3 + 2] / air[2])
    .clamp(min=0.0F, max=1.0F)
  })
  window_min(share, width, height, radius)
  (air, share)
}

///|
/// Smallest value in a square window, one axis at a time.
fn window_min(
  plane : FixedArray[Float],
  width : Int32,
  height : Int32,
  radius : Int32,
) -> Unit {
  let source = plane.copy()
  for y in 0..<height {
    for x in 0..<width {
      let mut least = source[y * width + x]
      for i in (x - radius).max(0)..<=(x + radius).min(width - 1) {
        least = least.min(source[y * width + i])
      }
      plane[y * width + x] = least
    }
  }
  plane.blit_to(source, len=plane.length())
  for y in 0..<height {
    for i in (y - radius).max(0)..<=(y + radius).min(height - 1) {
      for x in 0..<width {
        let v = source[i * width + x]
        if v < plane[y * width + x] {
          plane[y * width + x] = v
        }
      }
    }
  }
}

///|
/// A callback that transforms `count` interleaved RGB pixels in place. The
/// final four arguments give the first pixel center `(x, y)` and the step
/// `(dx, dy)` to the next center in photograph pixels.
///
/// ```mbt check
/// test {
///   let display : @edit.Rows = @edit.natural
///   let row : FixedArray[Float] = [0.25, 0.25, 0.25]
///   display(row, 1, 0.5, 0.5, 1.0, 0.0)
///   assert_true(row[0] > 0.25F)
/// }
/// ```
pub type Rows = (FixedArray[Float], Int32, Double, Double, Double, Double) -> Unit

///|
/// Gain in stops as a function of region brightness, one entry per 1/32 stop
/// from 2^-14 to 2^6.
priv struct Zones {
  values : FixedArray[Float]
}

///|
fn Zones::new(f : (Double) -> Double) -> Zones {
  {
    values: FixedArray::makei(642, i => {
      Float::from_double(f((i.min(640).to_double() - 448.0) / 32.0))
    }),
  }
}

///|
fn Zones::at(self : Zones, stops : Float) -> Float {
  let v = (stops + 14.0F) * 32.0F
  let v = if v > 0.0F { if v < 640.0F { v } else { 640.0F } } else { 0.0F }
  let i = v.to_int()
  let a = self.values[i]
  a + (v - Float::from_int(i)) * (self.values[i + 1] - a)
}

///|
fn ramp(x : Double, low : Double, high : Double) -> Double {
  let t = ((x - low) / (high - low)).clamp(min=0.0, max=1.0)
  t * t * (3.0 - 2.0 * t)
}

///|
/// Full negative highlights: a soft knee at 2.2 stops below white, beyond
/// which regions keep about a third of their contrast.
let highlights_down : Zones = Zones::new(b => {
  let x = (b + 2.2) / 0.6
  -0.65 * 0.6 * (if x > 30.0 { x } else { @math.ln(1.0 + @math.exp(x)) })
})

///|
let highlights_up : Zones = Zones::new(b => 1.2 * ramp(b, -3.5, 0.0))

///|
let shadows_up : Zones = Zones::new(b => {
  2.0 * (1.0 - ramp(b, -6.0, -1.5)) * (0.5 + 0.5 * ramp(b, -12.0, -8.0))
})

///|
let shadows_down : Zones = Zones::new(b => -1.5 * (1.0 - ramp(b, -6.0, -1.5)))

///|
let whites_down : Zones = Zones::new(b => -1.2 * ramp(b, -2.5, 0.5))

///|
let whites_up : Zones = Zones::new(b => 0.8 * ramp(b, -2.5, 0.0))

///|
/// Local contrast matters most in the midtones. Boosting it near black or
/// white would only clip.
let clarity_zone : Zones = Zones::new(b => {
  ramp(b, -10.0, -5.0) * (1.0 - 0.6 * ramp(b, -1.5, 1.0))
})

///|
/// The part of a signed amount in -1..1 that selects one of two tables.
fn Zones::pair(down : Zones, up : Zones, amount : Float, b : Float) -> Float {
  if amount > 0.0F {
    amount * up.at(b)
  } else if amount < 0.0F {
    -amount * down.at(b)
  } else {
    0.0F
  }
}

///|
/// Coefficients of one row of output pixels, interpolated from the maps.
priv struct Region {
  analysis : Analysis
  slope : FixedArray[Float]
  offset : FixedArray[Float]
  haze_slope : FixedArray[Float]
  haze_offset : FixedArray[Float]
}

///|
fn Region::new(analysis : Analysis, width : Int32) -> Region {
  {
    analysis,
    slope: FixedArray::make(width, 0.0F),
    offset: FixedArray::make(width, 0.0F),
    haze_slope: FixedArray::make(width, 0.0F),
    haze_offset: FixedArray::make(width, 0.0F),
  }
}

///|
fn Region::prepare(
  self : Region,
  count : Int32,
  x : Double,
  y : Double,
  dx : Double,
  dy : Double,
  haze : Bool,
) -> Unit {
  let map = self.analysis
  let maps = map.maps(haze).maps
  let right = Float::from_int(map.width - 1)
  let bottom = Float::from_int(map.height - 1)
  let x0 = Float::from_double(x * map.scale_x - 0.5)
  let y0 = Float::from_double(y * map.scale_y - 0.5)
  let dx = Float::from_double(dx * map.scale_x)
  let dy = Float::from_double(dy * map.scale_y)
  for p in 0..<count {
    let t = Float::from_int(p)
    let u = x0 + dx * t
    let v = y0 + dy * t
    let u = if u > 0.0F { if u < right { u } else { right } } else { 0.0F }
    let v = if v > 0.0F { if v < bottom { v } else { bottom } } else { 0.0F }
    let left = u.to_int()
    let top = v.to_int()
    let fx = u - Float::from_int(left)
    let fy = v - Float::from_int(top)
    let i = (top * map.width + left) * 4
    let j = if left + 1 < map.width { i + 4 } else { i }
    let down = if top + 1 < map.height { map.width * 4 } else { 0 }
    let w11 = fx * fy
    let w10 = fx - w11
    let w01 = fy - w11
    let w00 = 1.0F - fx - w01
    self.slope[p] = w00 * maps[i] +
      w10 * maps[j] +
      w01 * maps[i + down] +
      w11 * maps[j + down]
    self.offset[p] = w00 * maps[i + 1] +
      w10 * maps[j + 1] +
      w01 * maps[i + down + 1] +
      w11 * maps[j + down + 1]
    if haze {
      self.haze_slope[p] = w00 * maps[i + 2] +
        w10 * maps[j + 2] +
        w01 * maps[i + down + 2] +
        w11 * maps[j + down + 2]
      self.haze_offset[p] = w00 * maps[i + 3] +
        w10 * maps[j + 3] +
        w01 * maps[i + down + 3] +
        w11 * maps[j + down + 3]
    }
  }
}
