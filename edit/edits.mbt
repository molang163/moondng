// SPDX-License-Identifier: Apache-2.0

///|
/// Settings shared by previews, exports and saved presets without storing any
/// pixels. Most sliders, including `brightness`, range from -100 to 100,
/// with zero for no change.
///
/// ```mbt check
/// test {
///   let brighter : @edit.Edits = { ..@edit.Edits::new(), brightness: 25.0, }
///   assert_eq(@edit.Edits::parse(brighter.to_json()).brightness, 25.0)
/// }
/// ```
#derive(Eq, Debug)
pub(all) struct Edits {
  /// Kelvin. None keeps the white balance of the camera.
  temperature : Double?
  /// Green to magenta, -150..150, used together with temperature.
  tint : Double
  /// Stops.
  exposure : Double
  /// Midtone brightness, -100..100. Black and white stay fixed.
  brightness : Double
  contrast : Double
  highlights : Double
  shadows : Double
  whites : Double
  blacks : Double
  clarity : Double
  dehaze : Double
  vibrance : Double
  saturation : Double
  /// Control points from (0, 0) to (1, 1) on display code values.
  curve : Array[Point]
  red_curve : Array[Point]
  green_curve : Array[Point]
  blue_curve : Array[Point]
  /// Red, orange, yellow, green, aqua, blue, purple, magenta.
  mixer : Array[Band]
  monochrome : Bool
  shadow_tint : Tint
  midtone_tint : Tint
  highlight_tint : Tint
  /// 0..150
  sharpen : Double
  /// Finished pixels, 0.5..3.
  sharpen_radius : Double
  /// 0..100, restricts sharpening to edges.
  sharpen_masking : Double
  /// 0..100
  noise : Double
  color_noise : Double
  vignette : Double
  grain : Double
  geometry : Geometry
  locals : Array[Local]
}

///|
/// A curve point pairs an input value with its output. For a mask, `x` and `y`
/// are fractions of the uncropped photograph's width and height.
///
/// ```mbt check
/// test {
///   let black : @edit.Point = { x: 0.0, y: 0.1, }
///   let curve = @edit.Spline::new([black, { x: 1.0, y: 1.0, }])
///   assert_eq(curve.at(0.0), 0.1)
/// }
/// ```
#derive(Eq, Debug)
pub(all) struct Point {
  x : Double
  y : Double
}

///|
/// Hue, saturation and luminance adjustments for one of the eight color mixer
/// bands. Each slider ranges from -100 to 100.
///
/// ```mbt check
/// test {
///   let blue : @edit.Band = { hue: 0.0, saturation: 20.0, luminance: -5.0, }
///   let edits = @edit.Edits::new()
///   edits.mixer[5] = blue
///   assert_eq(edits.mixer[5].saturation, 20.0)
/// }
/// ```
#derive(Eq, Debug)
pub(all) struct Band {
  hue : Double
  saturation : Double
  luminance : Double
}

///|
/// A color cast for shadows, midtones or highlights. Hue is in degrees,
/// strength runs from 0 to 100 and luminance from -100 to 100.
///
/// ```mbt check
/// test {
///   let cool : @edit.Tint = { hue: 210.0, strength: 15.0, luminance: 0.0, }
///   let edits = { ..@edit.Edits::new(), shadow_tint: cool, }
///   assert_eq(@edit.Edits::parse(edits.to_json()).shadow_tint, cool)
/// }
/// ```
#derive(Eq, Debug)
pub(all) struct Tint {
  hue : Double
  strength : Double
  luminance : Double
}

///|
/// An adjustment limited to a mask, or to its complement when `invert` is
/// true. Exposure is in stops and the other amounts range from -100 to 100.
///
/// ```mbt check
/// test {
///   let sky = @edit.Local::new(Stored("sky"))
///   let edits = { ..@edit.Edits::new(), locals: [{ ..sky, exposure: -1.0, }], }
///   assert_eq(edits.locals[0].exposure, -1.0)
/// }
/// ```
#derive(Eq, Debug)
pub(all) struct Local {
  shape : Shape
  invert : Bool
  enabled : Bool
  exposure : Double
  highlights : Double
  shadows : Double
  clarity : Double
  /// Blue to yellow, -100..100.
  warmth : Double
  /// Green to magenta, -100..100.
  tint : Double
  saturation : Double
}

///|
/// The area affected by a local edit, defined by a gradient, brush strokes or
/// a named mask. Positions are fractions of the uncropped photograph.
///
/// ```mbt check
/// test {
///   let top : @edit.Shape = Linear({ x: 0.5, y: 0.0, }, { x: 0.5, y: 0.5, })
///   let mask = @edit.Local::new(top)
///   assert_eq(mask.shape, top)
/// }
/// ```
#derive(Eq, Debug)
pub(all) enum Shape {
  /// Full effect up to the first point, none beyond the second.
  Linear(Point, Point)
  /// Center, radii as fractions of the width and height, clockwise angle in
  /// degrees and the feathered part of the radius 0..1.
  Radial(Point, Double, Double, angle~ : Double, feather~ : Double)
  /// Painted strokes.
  Brush(Array[Stroke])
  /// A mask stored in the file, for example the sky or a person.
  Stored(String)
}

///|
/// A path that adds to or erases a brush mask. Radius is a fraction of the
/// longer side and softness is the fraction of that radius to feather, from 0
/// to 1.
///
/// ```mbt check
/// test {
///   let dot : @edit.Stroke = {
///     points: [{ x: 0.5, y: 0.5, }],
///     radius: 0.05,
///     softness: 0.5,
///     erase: false,
///   }
///   let brush = @edit.Local::new(Brush([dot]))
///   assert_true(brush.enabled)
/// }
/// ```
#derive(Eq, Debug)
pub(all) struct Stroke {
  points : Array[Point]
  radius : Double
  softness : Double
  erase : Bool
}

///|
fn Tint::none() -> Tint {
  { hue: 0.0, strength: 0.0, luminance: 0.0, }
}

///|
/// Start with the camera's white balance, the whole photograph and all
/// adjustments neutral.
///
/// ```mbt check
/// test {
///   let edits = @edit.Edits::new()
///   assert_true(edits.temperature is None)
///   assert_eq(edits.geometry, @edit.Geometry::whole())
/// }
/// ```
pub fn Edits::new() -> Edits {
  {
    temperature: None,
    tint: 0.0,
    exposure: 0.0,
    brightness: 0.0,
    contrast: 0.0,
    highlights: 0.0,
    shadows: 0.0,
    whites: 0.0,
    blacks: 0.0,
    clarity: 0.0,
    dehaze: 0.0,
    vibrance: 0.0,
    saturation: 0.0,
    curve: [],
    red_curve: [],
    green_curve: [],
    blue_curve: [],
    mixer: Array::make(8, { hue: 0.0, saturation: 0.0, luminance: 0.0, }),
    monochrome: false,
    shadow_tint: Tint::none(),
    midtone_tint: Tint::none(),
    highlight_tint: Tint::none(),
    sharpen: 0.0,
    sharpen_radius: 1.0,
    sharpen_masking: 0.0,
    noise: 0.0,
    color_noise: 0.0,
    vignette: 0.0,
    grain: 0.0,
    geometry: Geometry::whole(),
    locals: [],
  }
}

///|
/// Create an enabled adjustment for a mask with all amounts at zero. Set an
/// amount such as `exposure` to make it visible.
///
/// ```mbt check
/// test {
///   let sky = @edit.Local::new(Stored("sky"))
///   assert_true(sky.enabled)
///   assert_eq(sky.exposure, 0.0)
/// }
/// ```
pub fn Local::new(shape : Shape) -> Local {
  {
    shape,
    invert: false,
    enabled: true,
    exposure: 0.0,
    highlights: 0.0,
    shadows: 0.0,
    clarity: 0.0,
    warmth: 0.0,
    tint: 0.0,
    saturation: 0.0,
  }
}

///|
fn number(
  json : Json,
  key : String,
  low : Double,
  high : Double,
  fallback~ : Double = 0.0,
) -> Double {
  match json {
    Object(fields) =>
      match fields.get(key) {
        Some(Number(v, ..)) if v >= low && v <= high => v
        Some(Number(v, ..)) if v < low => low
        Some(Number(v, ..)) if v > high => high
        _ => fallback
      }
    _ => fallback
  }
}

///|
fn flag(json : Json, key : String, fallback : Bool) -> Bool {
  match json {
    Object(fields) =>
      match fields.get(key) {
        Some(True) => true
        Some(False) => false
        _ => fallback
      }
    _ => fallback
  }
}

///|
fn field(json : Json, key : String) -> Json {
  match json {
    Object(fields) => fields.get(key).unwrap_or(Json::null())
    _ => Json::null()
  }
}

///|
fn items(json : Json) -> Array[Json] {
  match json {
    Array(values) => values
    _ => []
  }
}

///|
fn Point::parse(json : Json, low : Double, high : Double) -> Point? {
  match json {
    [Number(x, ..), Number(y, ..)] if !x.is_nan() && !y.is_nan() =>
      Some({ x: x.clamp(min=low, max=high), y: y.clamp(min=low, max=high), })
    _ => None
  }
}

///|
fn Point::to_json(self : Point) -> Json {
  [Json::number(self.x), Json::number(self.y)]
}

///|
/// Points sorted by input with at least one table step between them.
fn parse_curve(json : Json) -> Array[Point] {
  let points = items(json).filter_map(p => Point::parse(p, 0.0, 1.0))
  points.sort_by((a, b) => a.x.compare(b.x))
  let kept : Array[Point] = []
  for p in points {
    if kept.last() is Some(last) && p.x - last.x < 1.0 / 256.0 {
      continue
    }
    kept.push(p)
  }
  if kept.length() < 2 {
    []
  } else {
    kept
  }
}

///|
fn Tint::parse(json : Json) -> Tint {
  {
    hue: number(json, "hue", 0.0, 360.0),
    strength: number(json, "strength", 0.0, 100.0),
    luminance: number(json, "luminance", -100.0, 100.0),
  }
}

///|
fn Tint::to_json(self : Tint) -> Json {
  {
    "hue": Json::number(self.hue),
    "strength": Json::number(self.strength),
    "luminance": Json::number(self.luminance),
  }
}

///|
fn Shape::parse(json : Json) -> Shape? {
  // A handle may be dragged outside the picture.
  fn point(key : String) -> Point? {
    Point::parse(field(json, key), -4.0, 5.0)
  }

  match field(json, "kind") {
    String("linear") =>
      match (point("from"), point("to")) {
        (Some(a), Some(b)) => Some(Linear(a, b))
        _ => None
      }
    String("radial") =>
      match point("center") {
        Some(center) =>
          Some(
            Radial(
              center,
              number(json, "width", 0.001, 4.0, fallback=0.25),
              number(json, "height", 0.001, 4.0, fallback=0.25),
              angle=number(json, "angle", -360.0, 360.0),
              feather=number(json, "feather", 0.0, 1.0, fallback=0.5),
            ),
          )
        None => None
      }
    String("brush") =>
      Some(
        Brush(
          items(field(json, "strokes")).map(s => {
            points: items(field(s, "points")).filter_map(p => {
              Point::parse(p, -1.0, 2.0)
            }),
            radius: number(s, "radius", 0.0005, 1.0, fallback=0.05),
            softness: number(s, "softness", 0.0, 1.0, fallback=0.5),
            erase: flag(s, "erase", false),
          }),
        ),
      )
    String("stored") =>
      match field(json, "name") {
        String(name) => Some(Stored(name))
        _ => None
      }
    _ => None
  }
}

///|
fn Shape::to_json(self : Shape) -> Json {
  match self {
    Linear(a, b) => { "kind": "linear", "from": a.to_json(), "to": b.to_json() }
    Radial(center, width, height, angle~, feather~) =>
      {
        "kind": "radial",
        "center": center.to_json(),
        "width": Json::number(width),
        "height": Json::number(height),
        "angle": Json::number(angle),
        "feather": Json::number(feather),
      }
    Brush(strokes) =>
      {
        "kind": "brush",
        "strokes": Json::array(
          strokes.map(s => {
            let stroke : Json = {
              "points": Json::array(s.points.map(p => p.to_json())),
              "radius": Json::number(s.radius),
              "softness": Json::number(s.softness),
              "erase": Json::boolean(s.erase),
            }
            stroke
          }),
        ),
      }
    Stored(name) => { "kind": "stored", "name": Json::string(name) }
  }
}

///|
fn Local::parse(json : Json) -> Local? {
  guard Shape::parse(field(json, "shape")) is Some(shape) else { return None }
  fn amount(key : String) -> Double {
    number(json, key, -100.0, 100.0)
  }

  Some({
    shape,
    invert: flag(json, "invert", false),
    enabled: flag(json, "enabled", true),
    exposure: number(json, "exposure", -5.0, 5.0),
    highlights: amount("highlights"),
    shadows: amount("shadows"),
    clarity: amount("clarity"),
    warmth: amount("warmth"),
    tint: amount("tint"),
    saturation: amount("saturation"),
  })
}

///|
fn Local::to_json(self : Local) -> Json {
  {
    "shape": self.shape.to_json(),
    "invert": Json::boolean(self.invert),
    "enabled": Json::boolean(self.enabled),
    "exposure": Json::number(self.exposure),
    "highlights": Json::number(self.highlights),
    "shadows": Json::number(self.shadows),
    "clarity": Json::number(self.clarity),
    "warmth": Json::number(self.warmth),
    "tint": Json::number(self.tint),
    "saturation": Json::number(self.saturation),
  }
}

///|
fn Geometry::parse(json : Json) -> Geometry {
  let angle = number(json, "angle", -45.0, 45.0)
  let limit = crop_extent_limit(angle)
  // A valid crop can be narrower than 1% of a large photo. Only use the
  // old minimum for invalid extents. output_size handles pixel rounding.
  fn extent(key : String) -> Double {
    let size = number(json, key, 0.0, limit, fallback=1.0)
    if size > 0.0 {
      size
    } else {
      0.01
    }
  }

  {
    mirror: flag(json, "mirror", false),
    quarter_turns: number(json, "quarter_turns", 0.0, 3.0).to_int(),
    angle,
    center_x: number(json, "center_x", 0.0, 1.0, fallback=0.5),
    center_y: number(json, "center_y", 0.0, 1.0, fallback=0.5),
    width: extent("width"),
    height: extent("height"),
  }
}

///|
/// Serialize orientation and crop as the `geometry` field accepted by
/// `Edits::parse`.
///
/// ```mbt check
/// test {
///   let crop = @edit.Geometry::whole().rotate(1)
///   let edits = @edit.Edits::parse({ "geometry": crop.to_json() })
///   assert_eq(edits.geometry, crop)
/// }
/// ```
pub fn Geometry::to_json(self : Geometry) -> Json {
  {
    "mirror": Json::boolean(self.mirror),
    "quarter_turns": Json::number(self.quarter_turns.to_double()),
    "angle": Json::number(self.angle),
    "center_x": Json::number(self.center_x),
    "center_y": Json::number(self.center_y),
    "width": Json::number(self.width),
    "height": Json::number(self.height),
  }
}

///|
/// Load a preset from a JSON value. Unknown keys are ignored, missing settings
/// take their defaults and out-of-range numbers are clamped.
///
/// ```mbt check
/// test {
///   let edits = @edit.Edits::parse({ "exposure": 9, "contrast": 25 })
///   assert_eq(edits.exposure, 5.0)
///   assert_eq(edits.contrast, 25.0)
/// }
/// ```
pub fn Edits::parse(json : Json) -> Edits {
  fn amount(key : String) -> Double {
    number(json, key, -100.0, 100.0)
  }

  let bands = items(field(json, "mixer"))
  {
    temperature: match field(json, "temperature") {
      Number(_) => Some(number(json, "temperature", 2000.0, 15000.0))
      _ => None
    },
    tint: number(json, "tint", -150.0, 150.0),
    exposure: number(json, "exposure", -5.0, 5.0),
    brightness: amount("brightness"),
    contrast: amount("contrast"),
    highlights: amount("highlights"),
    shadows: amount("shadows"),
    whites: amount("whites"),
    blacks: amount("blacks"),
    clarity: amount("clarity"),
    dehaze: amount("dehaze"),
    vibrance: amount("vibrance"),
    saturation: amount("saturation"),
    curve: parse_curve(field(json, "curve")),
    red_curve: parse_curve(field(json, "red_curve")),
    green_curve: parse_curve(field(json, "green_curve")),
    blue_curve: parse_curve(field(json, "blue_curve")),
    mixer: Array::makei(8, i => {
      let band = bands.get(i).unwrap_or(Json::null())
      {
        hue: number(band, "hue", -100.0, 100.0),
        saturation: number(band, "saturation", -100.0, 100.0),
        luminance: number(band, "luminance", -100.0, 100.0),
      }
    }),
    monochrome: flag(json, "monochrome", false),
    shadow_tint: Tint::parse(field(json, "shadow_tint")),
    midtone_tint: Tint::parse(field(json, "midtone_tint")),
    highlight_tint: Tint::parse(field(json, "highlight_tint")),
    sharpen: number(json, "sharpen", 0.0, 150.0),
    sharpen_radius: number(json, "sharpen_radius", 0.5, 3.0, fallback=1.0),
    sharpen_masking: number(json, "sharpen_masking", 0.0, 100.0),
    noise: number(json, "noise", 0.0, 100.0),
    color_noise: number(json, "color_noise", 0.0, 100.0),
    vignette: amount("vignette"),
    grain: number(json, "grain", 0.0, 100.0),
    geometry: Geometry::parse(field(json, "geometry")),
    locals: items(field(json, "locals")).filter_map(Local::parse),
  }
}

///|
/// Serialize all settings, including the crop and local adjustments, as a JSON
/// value for `Edits::parse`.
///
/// ```mbt check
/// test {
///   let preset = { ..@edit.Edits::new(), monochrome: true, }
///   assert_eq(@edit.Edits::parse(preset.to_json()), preset)
/// }
/// ```
pub fn Edits::to_json(self : Edits) -> Json {
  fn curve(points : Array[Point]) -> Json {
    Json::array(points.map(p => p.to_json()))
  }

  {
    "temperature": match self.temperature {
      Some(v) => Json::number(v)
      None => Json::null()
    },
    "tint": Json::number(self.tint),
    "exposure": Json::number(self.exposure),
    "brightness": Json::number(self.brightness),
    "contrast": Json::number(self.contrast),
    "highlights": Json::number(self.highlights),
    "shadows": Json::number(self.shadows),
    "whites": Json::number(self.whites),
    "blacks": Json::number(self.blacks),
    "clarity": Json::number(self.clarity),
    "dehaze": Json::number(self.dehaze),
    "vibrance": Json::number(self.vibrance),
    "saturation": Json::number(self.saturation),
    "curve": curve(self.curve),
    "red_curve": curve(self.red_curve),
    "green_curve": curve(self.green_curve),
    "blue_curve": curve(self.blue_curve),
    "mixer": Json::array(
      self.mixer.map(b => {
        let band : Json = {
          "hue": Json::number(b.hue),
          "saturation": Json::number(b.saturation),
          "luminance": Json::number(b.luminance),
        }
        band
      }),
    ),
    "monochrome": Json::boolean(self.monochrome),
    "shadow_tint": self.shadow_tint.to_json(),
    "midtone_tint": self.midtone_tint.to_json(),
    "highlight_tint": self.highlight_tint.to_json(),
    "sharpen": Json::number(self.sharpen),
    "sharpen_radius": Json::number(self.sharpen_radius),
    "sharpen_masking": Json::number(self.sharpen_masking),
    "noise": Json::number(self.noise),
    "color_noise": Json::number(self.color_noise),
    "vignette": Json::number(self.vignette),
    "grain": Json::number(self.grain),
    "geometry": self.geometry.to_json(),
    "locals": Json::array(self.locals.map(l => l.to_json())),
  }
}
