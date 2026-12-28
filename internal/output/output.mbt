// SPDX-License-Identifier: Apache-2.0

///|
/// The original capture information goes into the JPEG, never the recipe.
pub(all) enum Writer {
  JPEG(@edit.JpegWriter, Ref[@edit.JpegStrip?])
  PNG(@png.Writer, Int32)
  PPM(Int32)
}

///|
pub fn Writer::new(
  meta : @dng.Metadata,
  format : String,
  width : Int32,
  height : Int32,
  bits~ : Int32,
  quality~ : Int32,
  strip~ : Int32,
) -> (Writer, Bytes) {
  match format {
    "png" => (PNG(@png.Writer::new(width, height, bits), bits), b"")
    "ppm" => {
      let max = if bits == 16 { 65535 } else { 255 }
      (PPM(bits), @utf8.encode("P6\n\{width} \{height}\n\{max}\n"))
    }
    _ => {
      let jpeg = @edit.JpegWriter::new(
        width,
        height,
        quality~,
        subsampled=quality < 90,
        strip~,
      )
      let exif = jpeg_exif(meta, width, height)
      (JPEG(jpeg, Ref(None)), jpeg.header(exif~))
    }
  }
}

///|
pub fn Writer::push(
  self : Writer,
  raster : @edit.Raster,
  index : Int32,
) -> Bytes {
  match self {
    JPEG(jpeg, current) => {
      // In low-memory mode a single worker sends 16 rows at a time.
      let strip = match current.val {
        Some(part) => part
        None => jpeg.start_strip(index)
      }
      let bytes = strip.push(raster)
      current.val = if bytes.is_empty() { Some(strip) } else { None }
      bytes
    }
    PNG(png, bits) => png.push(raster.bytes(bits~))
    PPM(bits) => raster.bytes(bits~)
  }
}

///|
/// Resolve the white balance of this photograph for overview and detail.
pub fn photo(
  raw : @dng.RawImage,
  edits : @edit.Edits,
  noise? : @edit.NoiseSample,
  linear~ : Bool = false,
) -> @edit.Photo raise @dng.DngError {
  let { temperature, tint, .. } = edits
  let (width, height) = raw.scene_size()
  let color = if linear {
    raw.scene_linear_color(temperature?, tint~)
  } else {
    raw.scene_color(temperature?, tint~)
  }
  @edit.Photo::new(
    width,
    height,
    to_linear=(row, n, x, y, dx, dy) => color.to_linear(row, n, x, y, dx, dy),
    to_display=(row, n, x, y, dx, dy) => color.to_display(row, n, x, y, dx, dy),
    noise?,
  )
}

///|
/// Return the detail and the reusable full-resolution sample buffer.
/// The caller finishes rendering this strip before requesting the next.
pub fn detail(
  raw : @dng.RawImage,
  bounds : (Int32, Int32, Int32, Int32),
  step : Int32,
  reuse : FixedArray[Float],
  linear~ : Bool = false,
) -> (@edit.Scene, FixedArray[Float]) raise @dng.DngError {
  let (x, y, width, height) = bounds
  let algorithm : @dng.Demosaicer = if step == 1 && raw.meta.bayer.is_bayer() {
    AHD
  } else {
    Bilinear
  }
  let tile = raw.scene(
    x~,
    y~,
    width~,
    height~,
    step~,
    algorithm~,
    linear~,
    reuse~,
  )
  let scene = @edit.Scene::new(
    tile.width,
    tile.height,
    tile.data,
    x=x.to_double(),
    y=y.to_double(),
    step=step.to_double(),
    pyramid=false,
  )
  (scene, if step == 1 { tile.data } else { reuse })
}

///|
/// Camera, lens and exposure for the exported file.
fn caption(meta : @dng.Metadata) -> @edit.Caption {
  let c = meta.capture
  fn text(value : String?) -> String {
    value.unwrap_or("").trim().to_owned()
  }

  {
    make: meta.make.trim().to_owned(),
    model: meta.model.trim().to_owned(),
    lens_make: text(c.lens_make),
    lens_model: text(c.lens_model),
    date: text(c.date_time_original),
    offset: text(c.offset_time_original),
    artist: text(c.artist),
    copyright: text(c.copyright),
    exposure_time: c.exposure_time.unwrap_or(0.0),
    f_number: c.f_number.unwrap_or(0.0),
    iso: c.iso.unwrap_or(0).reinterpret_as_int(),
    focal_length: c.focal_length.unwrap_or(0.0),
    focal_length_35mm: c.focal_length_35mm.unwrap_or(0),
  }
}

///|
pub fn jpeg_exif(meta : @dng.Metadata, width : Int32, height : Int32) -> Bytes {
  let sensitivity = match (meta.capture.iso_tag, meta.capture.iso) {
    (Some(tag), Some(value)) => Some((tag, value))
    _ => None
  }
  caption(meta).exif(width, height, sensitivity?)
}
