// SPDX-License-Identifier: Apache-2.0
// This product includes Gain Map technology under license by Adobe.

///|
/// Parameters shared by independently rendered strips. The gain map has
/// one sample per scale × scale block, including partial edge blocks.
pub struct GainMap {
  width : Int32
  height : Int32
  scale : Int32
  headroom : Double
  priv stops : Double
  priv rgb_gain_map : Bool
  priv writer : @edit.JpegWriter
}

///|
/// Headroom is a linear multiple of SDR white. Four means two extra stops.
/// The JPEG restart interval is always aligned to a whole number of blocks.
/// `rgb_gain_map=true` repeats each gain in all three channels for viewers
/// that cannot keep a single-channel texture in a hardware bitmap.
pub fn GainMap::new(
  writer : @edit.JpegWriter,
  headroom~ : Double = 4.0,
  scale~ : Int32 = 4,
  rgb_gain_map~ : Bool = false,
) -> GainMap raise JpegError {
  guard headroom >= 1.01 && headroom <= 32.0 else {
    raise InvalidOption("headroom must be between 1.01 and 32")
  }
  guard scale == 1 || scale == 2 || scale == 4 || scale == 8 else {
    raise InvalidOption("gain map scale must be 1, 2, 4 or 8")
  }
  let width = (writer.width + scale - 1) / scale
  let height = (writer.height + scale - 1) / scale
  guard width <= 0x7fffffff / height else {
    raise InvalidOption("gain map too large")
  }
  {
    writer,
    width,
    height,
    scale,
    headroom,
    rgb_gain_map,
    stops: @math.log2(headroom),
  }
}

///|
/// The target linear RGB is the linearized SDR pixel multiplied by this
/// value. Preserve the scene's ratio above white up to the midpoint.
/// A rational shoulder matches both value and slope there.
pub fn GainMap::boost(self : GainMap, luminance : Double) -> Double {
  if !(luminance > 1.0) {
    return 1.0
  }
  let half = (self.headroom - 1.0) * 0.5
  if luminance <= 1.0 + half {
    luminance
  } else {
    self.headroom - half * half / (luminance - 1.0)
  }
}

///|
let sdr_linear : FixedArray[Double] = FixedArray::makei(256, i => {
  let v = i.to_double() / 255.0
  if v <= 0.04045 {
    v / 12.92
  } else {
    @math.pow((v + 0.055) / 1.055, 2.4)
  }
})

///|
fn luma(r : Double, g : Double, b : Double) -> Double {
  0.2126 * r + 0.7152 * g + 0.0722 * b
}

///|
// Average the two linear renditions over the same footprint before dividing.
// Thus a point light surrounded by black contributes its own boost, while
// a block of pure black always has gain one, even with a bright scene input.
fn GainMap::reduce(
  self : GainMap,
  sdr : BytesView,
  rows : Int32,
  scene_y : (Int32) -> Double,
) -> Bytes {
  let stride = self.writer.width
  let scale = self.scale
  let codes = 255.0 / self.stops
  Bytes::makei(self.width * ((rows + scale - 1) / scale), i => {
    let x = i % self.width * scale
    let y = i / self.width * scale
    let mut base = 0.0
    let mut extra = 0.0
    for v in y..<(y + scale).min(rows) {
      for u in x..<(x + scale).min(stride) {
        let at = 3 * (v * stride + u)
        let light = luma(
          sdr_linear[sdr[at].to_int()],
          sdr_linear[sdr[at + 1].to_int()],
          sdr_linear[sdr[at + 2].to_int()],
        )
        base += light
        extra += light * (self.boost(scene_y(at)) - 1.0)
      }
    }
    if extra > 0.0 {
      (@math.log2(1.0 + extra / base) * codes + 0.5).to_int().min(255).to_byte()
    } else {
      b'\x00'
    }
  })
}

///|
/// Compute the map for one JpegWriter strip. Supply packed sRGB8 from the
/// rendered raster and its matching unclipped linear sRGB triples after
/// exposure and local adjustments, before display rendering. Strips can
/// run in parallel. Concatenate their results in ascending index order.
pub fn GainMap::strip(
  self : GainMap,
  index : Int32,
  sdr : BytesView,
  scene : ArrayView[Float],
) -> Bytes raise JpegError {
  let rows = self.rows(index)
  guard sdr.length() == rows * self.writer.width * 3 &&
    scene.length() == sdr.length() else {
    raise InvalidOption("expected matching RGB strips")
  }
  self.reduce(sdr, rows, at => {
    luma(
      scene[at].to_double(),
      scene[at + 1].to_double(),
      scene[at + 2].to_double(),
    )
  })
}

///|
fn GainMap::rows(self : GainMap, index : Int32) -> Int32 raise JpegError {
  let writer = self.writer
  guard index >= 0 && index < writer.strips() else {
    raise InvalidOption("invalid JPEG strip index")
  }
  writer.strip.min(writer.height - index * writer.strip)
}

///|
/// Render one editor strip. Returns the ordinary JPEG scan bytes and
/// uncompressed gain codes for this strip, ready to transfer to the caller.
/// The renderer must be positioned at the start of the requested strip.
/// For DNG, pass the corresponding unclipped photo and scene in `linear`.
pub fn GainMap::render(
  self : GainMap,
  index : Int32,
  renderer : @edit.Renderer,
  edits : @edit.Edits,
  linear? : (@edit.Photo, @edit.Scene),
) -> (Bytes, Bytes) raise JpegError {
  let rows = self.rows(index)
  guard renderer.width == self.writer.width && renderer.height == rows else {
    raise InvalidOption("renderer size does not match the JPEG strip")
  }
  let (raster, gain) = self.render_band(index, renderer, edits, linear?)
  (self.writer.encode(raster, index), gain)
}

///|
/// Render full-width rows within JPEG strip `index`. Pass the raster to
/// `JpegStrip::push` in order, in 16-row groups except at the bottom edge.
/// All gain map scales divide 16, so the returned codes concatenate directly.
pub fn GainMap::render_band(
  self : GainMap,
  index : Int32,
  renderer : @edit.Renderer,
  edits : @edit.Edits,
  linear? : (@edit.Photo, @edit.Scene),
) -> (@edit.Raster, Bytes) raise JpegError {
  let length = self.rows(index)
  let rows = renderer.height
  guard renderer.width == self.writer.width && rows > 0 && rows <= length else {
    raise InvalidOption("renderer size does not match the JPEG band")
  }
  if rows != length {
    let top = (renderer.y * renderer.scale + 0.5).to_int() -
      index * self.writer.strip
    guard top >= 0 &&
      top % 16 == 0 &&
      top <= length - rows &&
      (rows % 16 == 0 || top + rows == length) else {
      raise InvalidOption("misaligned JPEG band")
    }
  }
  let (raster, light) = renderer.render_with_luma(edits, linear?)
  (raster, self.reduce(raster.bytes(), rows, i => light[i / 3].to_double()))
}

///|
/// Return a replacement header and a complete secondary JPEG to append
/// after the last strip. scan_size counts all JpegWriter.encode bytes,
/// including restart markers and EOI, excluding the original header.
pub fn GainMap::finish(
  self : GainMap,
  scan_size : Int32,
  map : BytesView,
  exif~ : Bytes = b"",
) -> (Bytes, Bytes) raise JpegError {
  guard scan_size > 0 &&
    map.length() == self.width * self.height &&
    exif.length() <= 65000 else {
    raise InvalidOption("invalid scan size, gain map size or Exif length")
  }
  let gray = @edit.jpeg_gray(
    self.width,
    self.height,
    map,
    rgb=self.rgb_gain_map,
  )
  wrap(self.writer.header(exif~), scan_size, gray, self.stops)
}
