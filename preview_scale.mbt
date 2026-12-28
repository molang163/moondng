// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// Use the same pixel footprints as RAW rendering. The extent can end
// inside the last chroma sample when the JPEG width or height is odd.
fn preview_plane(
  width : Int32,
  height : Int32,
  target : Rect,
  samples : Bytes,
  stride~ : Int32 = 1,
  offset~ : Int32 = 0,
  sx~ : Double = 1.0,
  sy~ : Double = 1.0,
  cosited~ : Bool = false,
  source~ : AuxiliaryInfo,
) -> FixedArray[Float] {
  let left = if cosited { (1.0 - sx) * 0.5 } else { 0.0 }
  let top = if cosited { (1.0 - sy) * 0.5 } else { 0.0 }
  let across = footprints(
    left,
    source.width.to_double() * sx,
    target.width,
    width,
  )
  let down = footprints(
    top,
    source.height.to_double() * sy,
    target.height,
    height,
  )
  // Every scanline has the same horizontal footprint. Preserve the
  // original order of the double-precision sum, including fractional edges.
  let weights = across.map(f => {
    FixedArray::makei(f.end - f.first, i => f.weight(f.first + i))
  })
  let result = FixedArray::make(target.width * target.height, 0.0F)
  let rows = [
    FixedArray::make(target.width, 0.0),
    FixedArray::make(target.width, 0.0),
  ]
  let mut next = 0
  for y, fy in down {
    for iy in fy.first..<fy.end {
      let row = rows[iy % 2]
      if iy >= next {
        let start = iy * width * stride + offset
        for x, fx in across {
          let mut sum = 0.0
          let first = start + fx.first * stride
          for i, weight in weights[x] {
            sum += samples[first + i * stride].to_int().to_double() * weight
          }
          row[x] = sum
        }
        next = iy + 1
      }
      let weight = fy.weight(iy)
      for x, value in row {
        result[y * target.width + x] += Float::from_double(value * weight)
      }
    }
  }
  result
}

///|
// A phone preview can have as many pixels as the sensor itself.
// Keep the three JPEG planes at their native sampling rates until they
// fit the requested size. Never expand them to a full-size UInt16 RGB.
fn DngFile::preview_planes(
  file : DngFile,
  dir : Ifd,
  a : AuxiliaryInfo,
  target : Rect,
) -> (Array[FixedArray[Float]], PreviewColor, Chroma?) raise DngError {
  if a.compression == 7 && a.bits == 8 && a.photometric == 6 {
    ignore(file.root.version(1, 1, false, a.compression, a.sample_format))
    let l = dir.plain_header(file.main, a, file.reserved, []).layout
    if l.baseline_preview &&
      l.chroma is Some(k) &&
      l.offsets is [start] &&
      l.width == a.width &&
      l.stored_rows(0, a.height) == a.height {
      let color = dir.preview_color(l, a)
      let (frame, first) = DctFrame::open(
        dir.file.data,
        start,
        l.counts[0],
        a.width,
        a.height,
        planes=3,
        sector=l.sector(0),
        preview=true,
        cfa_dct=false,
        shared?=l.jpeg_tables,
      )
      frame.read_planes(first, l.counts[0])
      let planes = frame.planes.map(p => {
        preview_plane(
          p.width,
          p.height,
          target,
          p.pixels.unsafe_reinterpret_as_bytes(),
          source=a,
          sx=p.h.to_double() / frame.max_h.to_double(),
          sy=p.v.to_double() / frame.max_v.to_double(),
          cosited=k.cosited,
        )
      })
      return (planes, color, Some(k))
    }
  }
  let image = file.decode_layer(dir, a, [], []).develop(orientation=1)
  let rgb = Array::makei(3, c => {
    preview_plane(
      a.width,
      a.height,
      target,
      image.pixels,
      stride=3,
      offset=c,
      source=a,
    )
  })
  (rgb, SRGB, None)
}

///|
/// Read a rendered camera preview as 8-bit sRGB, fitting its longer edge
/// within `edge` without enlarging. The default index is the preferred
/// preview. Request orientation 1 for the stored, unrotated image.
///
/// ```mbt check
/// test {
///   let image = @moondng.decode_preview(example_dng(), edge=256)
///   assert_eq((image.width, image.height), (1, 1))
/// }
/// ```
pub fn decode_preview(
  data : Bytes,
  edge~ : Int32,
  index? : Int32,
  orientation? : Int32,
) -> Image raise DngError {
  guard edge > 0 else { raise InvalidOption("preview edge must be positive") }
  let file = DngFile::open(data)
  let (dir, a) = file.select_image(index)
  guard a.role is (Preview | Alternative) && !a.is_raw() else {
    raise InvalidOption("expected a rendered preview")
  }
  let long = a.width.max(a.height)
  if edge >= long {
    return file.decode_layer(dir, a, [], []).develop(orientation?)
  }
  let scale = edge.to_double() / long.to_double()
  let target = Rect::{
    x: 0,
    y: 0,
    width: (a.width.to_double() * scale + 0.5).to_int().max(1),
    height: (a.height.to_double() * scale + 0.5).to_int().max(1),
  }
  guard target.layout(orientation.unwrap_or(a.orientation)) is Some(layout) else {
    raise InvalidOption("orientation must be between 1 and 8")
  }
  let (planes, color, chroma) = file.preview_planes(dir, a, target)
  let values = FixedArray::make(3, 0.0)
  let pixels = FixedArray::make(target.width * target.height * 3, b'\x00')
  for y in 0..<target.height {
    let row = layout.origin + y * layout.step_y
    for x in 0..<target.width {
      let i = y * target.width + x
      let dest = (row + x * layout.step_x) * 3
      let first = planes[0][i].to_double()
      let second = planes[1][i].to_double()
      let third = planes[2][i].to_double()
      let (r, g, b) = if chroma is Some(k) {
        k.rgb(first, second, third)
      } else {
        (first / 255.0, second / 255.0, third / 255.0)
      }
      if color is SRGB {
        store_rgb(pixels, dest, 8, true, 255, r, g, b)
      } else {
        values[0] = r
        values[1] = g
        values[2] = b
        let RGB(r, g, b) = color.apply(values)
        store_rgb(pixels, dest, 8, false, 255, r, g, b)
      }
    }
  }
  {
    width: layout.width,
    height: layout.height,
    bits: 8,
    pixels: Bytes::from_array(pixels[:]),
    alpha: None,
    stage: SRGB,
    tone: Clip,
    preview: None,
  }
}
