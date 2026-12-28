// SPDX-License-Identifier: Apache-2.0

///|
priv enum Output {
  JPEG(@edit.JpegWriter)
  Ultra(@hdr.GainMap, Bytes, @edit.Photo)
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
/// The low word is the usual length + 1. The high word counts the gain
/// bytes that immediately follow, so each strip can leave its worker once.
fn output_pair(primary : Bytes, gain : Bytes) -> Int64 {
  let n = primary.length()
  guard reserve(n + gain.length()) else { return 0 }
  for i, b in primary {
    store_byte(i, b.to_int())
  }
  for i, b in gain {
    store_byte(n + i, b.to_int())
  }
  (gain.length().to_int64() << 32) | (n + 1).to_int64()
}

///|
/// Each JPEG or PPM worker starts at the same header. PNG uses a single
/// worker to continue the same compressed stream from strip to strip.
/// Ultra HDR needs the final scan size before it can write the header.
#export_name("output_start")
pub fn output_start(size : Int32) -> Int32 {
  let request = read_json(size)
  let edits = @edit.Edits::parse(field(request, "edits"))
  // Resolve the same color transform as the preview before dispatching any
  // full-resolution strips. A bad white point must fail the whole export.
  state.export_plan = None
  state.scenes[2] = None
  let source = photo(edits) catch { e => return -failure(Show::to_string(e)) }
  guard source is Some(_) else { return 0 }
  let width = number(request, "width").to_int()
  let height = number(request, "height").to_int()
  let bits = number(request, "bits").to_int()
  let format = field(request, "format")
  let (writer, header) : (Output, Bytes) = match format {
    String("png") => (PNG(@png.Writer::new(width, height, bits), bits), b"")
    String("ppm") => {
      let max = if bits == 16 { 65535 } else { 255 }
      (PPM(bits), @utf8.encode("P6\n\{width} \{height}\n\{max}\n"))
    }
    _ => {
      let quality = number(request, "quality").to_int()
      let strip = number(request, "strip").to_int()
      guard width > 0 &&
        width <= 65535 &&
        height > 0 &&
        height <= 65535 &&
        strip > 0 &&
        strip % 16 == 0 else {
        return -failure("invalid JPEG dimensions or strip height")
      }
      let jpeg = @edit.JpegWriter::new(
        width,
        height,
        quality~,
        subsampled=quality < 90,
        strip~,
      )
      guard jpeg.strip == strip || height <= jpeg.strip else {
        return -failure("JPEG strip exceeds the restart interval")
      }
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
      if format is String("ultra-hdr") {
        let headroom = match field(request, "headroom") {
          Null => 4.0
          Number(v, ..) => v
          _ => return -failure("expected numeric headroom")
        }
        let scale = match field(request, "gain_map_scale") {
          Null => 4
          Number(v, ..) if v.to_int().to_double() == v => v.to_int()
          _ => return -failure("expected integer gain map scale")
        }
        let rgb_gain_map = match field(request, "rgb_gain_map") {
          Null => false
          True => true
          False => false
          _ => return -failure("expected boolean rgb_gain_map")
        }
        let map = @hdr.GainMap::new(jpeg, headroom~, scale~, rgb_gain_map~) catch {
          @hdr.InvalidOption(reason) => return -failure(reason)
        }
        guard state.raw is Some(raw) else { return 0 }
        let linear = try {
          let source = @hdr.hdr_profile(raw)
          let color = source.scene_linear_color(
            temperature?=edits.temperature,
            tint=edits.tint,
          )
          editor_photo(source, color)
        } catch {
          e => return -failure(Show::to_string(e))
        }
        (Ultra(map, exif, linear), b"")
      } else {
        (JPEG(jpeg), jpeg.header(exif~))
      }
    }
  }
  state.export_plan = Some((writer, edits))
  output_part(header)
}

///|
#export_name("output_strip")
pub fn output_strip(size : Int32, index : Int32) -> Int64 {
  guard state.export_plan is Some((writer, edits)) else { return 0 }
  let request = read_json(size)
  let width = number(request, "raw_width").to_int()
  if width > 0 {
    guard state.raw is Some(raw) else { return 0 }
    let x = number(request, "raw_x").to_int()
    let y = number(request, "raw_y").to_int()
    let height = number(request, "raw_height").to_int()
    let step = number(request, "raw_step").to_int()
    let count = if writer is Ultra(_, _, _) { 2 } else { 1 }
    for slot in 1..<=count {
      let reuse = if slot == 1 { state.scratch } else { state.detail }
      let tile = camera_tile(
        raw,
        x,
        y,
        width,
        height,
        step,
        step == 1,
        slot == 2,
        reuse,
      ) catch {
        e => return -failure(Show::to_string(e)).to_int64()
      }
      if step == 1 {
        if slot == 1 {
          state.scratch = tile.data
        } else {
          state.detail = tile.data
        }
      }
      state.scenes[slot] = Some(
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
    }
    state.renderers[1] = None
  }
  let result = renderer_for(request, edits) catch {
    e => return -failure(Show::to_string(e)).to_int64()
  }
  guard result is Some(renderer) else { return 0 }
  // A finished export strip is never rendered again.
  state.renderers[1] = None
  state.scenes[1] = None
  let part = match writer {
    Ultra(map, _, photo) => {
      guard state.scenes[2] is Some(scene) else {
        return -failure("missing linear tile for Ultra HDR").to_int64()
      }
      state.scenes[2] = None
      let (scan, gain) = map.render(
        index,
        renderer,
        edits,
        linear=(photo, scene),
      ) catch {
        @hdr.InvalidOption(reason) => return -failure(reason).to_int64()
      }
      return output_pair(scan, gain)
    }
    JPEG(jpeg) => jpeg.encode(renderer.render_once(edits), index)
    PNG(png, bits) => png.push(renderer.render_once(edits).bytes(bits~))
    PPM(bits) => renderer.render_once(edits).bytes(bits~)
  }
  output_part(part).to_int64()
}

///|
/// Only the uncompressed gain codes need to be collected on one worker.
/// The JPEG scans stay with the page, ready to go between these two parts.
#export_name("output_finish")
pub fn output_finish(size : Int32, scan_size : Int32) -> Int64 {
  guard state.export_plan is Some((Ultra(map, exif, _), _)) else {
    return -failure("no Ultra HDR export in progress").to_int64()
  }
  let (header, secondary) = map.finish(scan_size, read_bytes(size), exif~) catch {
    @hdr.InvalidOption(reason) => return -failure(reason).to_int64()
  }
  output_pair(header, secondary)
}

///|
/// Original decoded codes, in storage order, with no display adjustments.
#export_name("samples")
pub fn samples(first : Int32, count : Int32) -> Int32 {
  guard state.raw is Some(raw) else { return 0 }
  write_samples(raw.data, first, count, 0)
}
