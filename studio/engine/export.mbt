// SPDX-License-Identifier: Apache-2.0

///|
priv enum Output {
  JPEG(@edit.JpegWriter, Ref[@edit.JpegStrip?])
  PNG(@png.Writer, Int32)
  PPM(Int32)
}

///|
/// A valid PNG part may be empty while zlib buffers its input. Report
/// length + 1 to keep zero reserved for failure at the worker boundary.
fn output_part(part : Bytes) -> Int32 {
  if part.is_empty() {
    return 1
  }
  let n = write_bytes(part)
  if n > 0 {
    n + 1
  } else {
    0
  }
}

///|
/// Each JPEG or PPM worker starts at the same header. PNG uses a single
/// worker to continue the same compressed stream from strip to strip.
#export_name("output_start")
pub fn output_start(size : Int32) -> Int32 {
  let request = read_json(size)
  let edits = @edit.Edits::parse(field(request, "edits"))
  // Resolve the same color transform as the preview before dispatching any
  // full-resolution strips. A bad white point must fail the whole export.
  state.export_plan = None
  let source = photo(edits) catch { e => return -failure(Show::to_string(e)) }
  guard source is Some(_) else { return 0 }
  let width = number(request, "width").to_int()
  let height = number(request, "height").to_int()
  let bits = number(request, "bits").to_int()
  let (writer, header) : (Output, Bytes) = match field(request, "format") {
    String("png") => (PNG(@png.Writer::new(width, height, bits), bits), b"")
    String("ppm") => {
      let max = if bits == 16 { 65535 } else { 255 }
      (PPM(bits), @utf8.encode("P6\n\{width} \{height}\n\{max}\n"))
    }
    _ => {
      let quality = number(request, "quality").to_int()
      let jpeg = @edit.JpegWriter::new(
        width,
        height,
        quality~,
        subsampled=quality < 90,
        strip=number(request, "strip").to_int(),
      )
      let exif = match state.raw {
        Some(raw) => {
          let c = raw.meta.capture
          let sensitivity = match (c.iso_tag, c.iso) {
            (Some(tag), Some(value)) => Some((tag, value))
            _ => None
          }
          caption(raw.meta).exif(width, height, sensitivity?)
        }
        None => b""
      }
      (JPEG(jpeg, Ref(None)), jpeg.header(exif~))
    }
  }
  state.export_plan = Some((writer, edits))
  output_part(header)
}

///|
#export_name("output_strip")
pub fn output_strip(size : Int32, index : Int32) -> Int32 {
  guard state.export_plan is Some((writer, edits)) else { return 0 }
  let request = read_json(size)
  let width = number(request, "raw_width").to_int()
  if width > 0 {
    guard state.raw is Some(raw) else { return 0 }
    let x = number(request, "raw_x").to_int()
    let y = number(request, "raw_y").to_int()
    let height = number(request, "raw_height").to_int()
    let step = number(request, "raw_step").to_int()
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
      reuse=state.scratch,
    ) catch {
      e => return -failure(Show::to_string(e))
    }
    if step == 1 {
      state.scratch = tile.data
    }
    state.scenes[1] = Some(
      @edit.Scene::new(
        tile.width,
        tile.height,
        tile.data,
        x=x.to_double(),
        y=y.to_double(),
        step=step.to_double(),
        pyramid=false,
      ),
    )
    state.renderers[1] = None
  }
  let result = render(request, edits, once=true) catch {
    e => return -failure(Show::to_string(e))
  }
  guard result is Some((_, raster)) else { return 0 }
  // A finished export strip is never rendered again.
  state.renderers[1] = None
  state.scenes[1] = None
  output_part(
    match writer {
      JPEG(jpeg, current) => {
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
    },
  )
}

///|
/// Original decoded codes, in storage order, with no display adjustments.
#export_name("samples")
pub fn samples(first : Int32, count : Int32) -> Int32 {
  guard state.raw is Some(raw) else { return 0 }
  write_samples(raw.data, first, count, 0)
}
