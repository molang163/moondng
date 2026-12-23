// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// DNG 1.7.1 pp. 17–18, 73–75. Keep just the stored rectangle. The
// uncropped canvas is a coordinate system, never an allocation size.
priv struct SemanticMask {
  name : String
  active : Rect
  width : Int32
  height : Int32
  left : Double
  top : Double
  full_width : Double
  full_height : Double
  data : SampleData
  scale : Double
}

///|
fn SemanticMask::sample(self : SemanticMask, x : Int32, y : Int32) -> Double {
  if x < 0 || y < 0 || x >= self.width || y >= self.height {
    0.0
  } else {
    self.data[y * self.width + x]
  }
}

///|
// Map absolute sensor centers to pixel centers in the *full* mask first.
// Extend the outside canvas edges, but use zero for omitted crop samples.
fn SemanticMask::weight(self : SemanticMask, x : Double, y : Double) -> Double {
  let area = self.active
  let u = (x - area.x.to_double()) * self.full_width / area.width.to_double()
  let v = (y - area.y.to_double()) * self.full_height / area.height.to_double()
  let u = (u - 0.5).clamp(min=0.0, max=self.full_width - 1.0) - self.left
  let v = (v - 0.5).clamp(min=0.0, max=self.full_height - 1.0) - self.top
  guard u > -1.0 &&
    v > -1.0 &&
    u < self.width.to_double() &&
    v < self.height.to_double() else {
    return 0.0
  }
  let i = u.floor().to_int()
  let j = v.floor().to_int()
  let dx = u - i.to_double()
  let dy = v - j.to_double()
  let a = self.sample(i, j)
  if dx == 0.0 && dy == 0.0 {
    return a * self.scale
  }
  let b = self.sample(i, j + 1)
  let top = a + (self.sample(i + 1, j) - a) * dx
  let bottom = b + (self.sample(i + 1, j + 1) - b) * dx
  (top + (bottom - top) * dy) * self.scale
}

///|
fn Ifd::semantic_mask(
  self : Ifd,
  name : String,
  parsed : Parsed,
  remaining : Int32,
  source_offsets : Array[UInt64],
  reserved : Array[(Int32, Int32)],
) -> SemanticMask raise DngError {
  guard self.scalar(262) == 52527 && self.scalar(277, default=1) == 1 else {
    raise Invalid("expected a single-channel semantic mask")
  }
  let width = self.scalar(256)
  let height = self.scalar(257)
  guard width > 0 && height > 0 else { raise Invalid("empty semantic mask") }
  guard width <= 100_000 && height <= 100_000 && width <= remaining / height else {
    raise Unsupported("semantic masks exceed image size limits")
  }
  let bits = self.scalar(258)
  let format = self.scalar(339, default=1)
  let compression = self.scalar(259, default=1)
  let supported = match compression {
    1 | 8 => (format == 1 && bits is (8 | 16)) || (format == 3 && bits == 32)
    7 => format == 1 && bits is (8 | 16)
    34892 => format == 1 && bits == 8
    52546 => (format == 1 && bits is (8 | 16)) || (format == 3 && bits == 16)
    _ => false
  }
  guard supported else {
    raise Unsupported(
      "semantic mask compression \{compression}, format \{format}, \{bits} bits",
    )
  }
  if compression == 52546 &&
    parsed.meta.version.split(".").nth(1) is Some(minor) &&
    minor.length() == 1 &&
    minor < "7" {
    raise Invalid("JPEG XL semantic masks require DNGVersion >= 1.7")
  }
  guard self.scalar(266, default=1) == 1 &&
    self.scalar(284, default=1) is (1 | 2) else {
    raise Unsupported("unsupported semantic mask layout")
  }
  let predictor = self.scalar(317, default=1)
  if predictor != 1 {
    guard compression == 8 else { raise Invalid("Predictor requires Deflate") }
    guard (format == 1 && predictor is (2 | 34892 | 34893)) ||
      (format == 3 && predictor is (3 | 34894 | 34895)) else {
      raise Unsupported("invalid semantic mask Predictor")
    }
  }
  let w = width.to_double()
  let h = height.to_double()
  let (top, left, full_width, full_height) = if self.entries.contains(52536) {
    let area = self.numbers(52536, 4, [4])
    // Ignore a rectangle that does not fit its declared canvas (p. 74).
    if area[0] + h <= area[3] && area[1] + w <= area[2] {
      (area[0], area[1], area[2], area[3])
    } else {
      (0.0, 0.0, w, h)
    }
  } else {
    (0.0, 0.0, w, h)
  }
  // Random-access reads have already validated the original file's
  // ranges before compacting each directory into a separate allocation.
  let registered_preview = !reserved.is_empty()
  let reserved = if registered_preview {
    reserved
  } else {
    let compact = [(0, if self.big { 16 } else { 8 })]
    self.reserve_metadata(compact)
    compact
  }
  let (layout, _, _) = self.layout(
    width,
    height,
    bits,
    compression,
    { x: 0, y: 0, width, height, },
    reserved,
    1,
    false,
    format,
    source_offsets,
    registered_preview~,
  )
  // Reuse the strip/tile decoders. Do not inherit raw-only grouping,
  // interleaving, camera plane counts, or the pre-1.1 JPEG convention.
  let meta = {
    ..parsed.meta,
    width,
    height,
    bits,
    sample_format: format,
    compression,
    predictor,
    little_endian: self.file.le,
    samples_per_pixel: 1,
    bayer: NoCFA,
    row_interleave_factor: 1,
    column_interleave_factor: 1,
    sub_tile_rows: 1,
    sub_tile_cols: 1,
  }
  let data = { ..parsed, meta, layout, legacy: false, }.unpack(
    self.file.data,
    Ref(0),
  )
  if data is F32(samples) {
    for v in samples {
      guard v >= 0.0 && v <= 1.0 else {
        raise Invalid("semantic mask sample outside [0, 1]")
      }
    }
  }
  {
    name,
    active: parsed.meta.active,
    width,
    height,
    top,
    left,
    full_width,
    full_height,
    data,
    scale: if format == 3 {
      1.0
    } else {
      1.0 / ((1 << bits) - 1).to_double()
    },
  }
}

///|
fn semantic_masks(
  dirs : Array[Ifd],
  names : Array[String],
  parsed : Parsed,
  source_offsets~ : Map[Int32, Array[UInt64]] = Map([]),
  reserved~ : Array[(Int32, Int32)] = [],
) -> Array[SemanticMask] raise DngError {
  let masks = []
  if names.all(name => name.is_empty()) {
    return masks
  }
  // Bound total retained mask samples, including multiple named instances.
  let mut remaining = 100_000_000
  for i, dir in dirs {
    if dir.scalar(254, default=0) != 65540 {
      continue
    }
    let name = dir.text(52526)
    if name.is_empty() || !names.contains(name) {
      continue
    }
    let mask = dir.semantic_mask(
      name,
      parsed,
      remaining,
      source_offsets.get(i).unwrap_or([]),
      reserved,
    )
    remaining -= mask.data.length()
    masks.push(mask)
  }
  masks
}
