// SPDX-License-Identifier: Apache-2.0

///|
priv enum Output {
  Standard(@output.Writer)
  Ultra(@hdr.GainMap, Bytes, @edit.Photo, @output.Writer)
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
    -memory_failure()
  }
}

///|
/// The low word is the usual length + 1. The high word counts the gain
/// bytes that immediately follow, so each strip can leave its worker once.
fn output_pair(primary : Bytes, gain : Bytes) -> Int64 {
  let n = primary.length()
  guard reserve(n + gain.length()) else { return -memory_failure().to_int64() }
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
  let source = photo(edits) catch {
    e => return -write_json(@inspect.diagnostic(e, white_balance=true))
  }
  guard source is Some(_) else { return 0 }
  let width = number(request, "width").to_int()
  let height = number(request, "height").to_int()
  let bits = number(request, "bits").to_int()
  guard state.raw is Some(raw) && field(request, "format") is String(format) else {
    return 0
  }
  let quality = number(request, "quality").to_int()
  let strip = number(request, "strip").to_int()
  if format == "jpg" || format == "ultra-hdr" {
    guard width > 0 &&
      width <= 65535 &&
      height > 0 &&
      height <= 65535 &&
      strip > 0 &&
      strip % 16 == 0 else {
      return -failure("invalid JPEG dimensions or strip height")
    }
  }
  let (writer, header) : (Output, Bytes) = if format == "ultra-hdr" {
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
    let exif = @output.jpeg_exif(raw.meta, width, height)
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
    let linear = @output.photo(
      @hdr.hdr_profile(raw),
      edits,
      noise?=state.noise,
      linear=true,
    ) catch {
      e => return -write_json(@inspect.diagnostic(e, white_balance=true))
    }
    (Ultra(map, exif, linear, @output.JPEG(jpeg, Ref(None))), b"")
  } else {
    let (writer, header) = @output.Writer::new(
      raw.meta,
      format,
      width,
      height,
      bits~,
      quality~,
      strip~,
    )
    if writer is JPEG(jpeg, _) && jpeg.strip != strip && height > jpeg.strip {
      return -failure("JPEG strip exceeds the restart interval")
    }
    (Standard(writer), header)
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
    let count = if writer is Ultra(_, _, _, _) { 2 } else { 1 }
    for slot in 1..<=count {
      let reuse = if slot == 1 { state.scratch } else { state.detail }
      let linear = slot == 2
      let (scene, scratch) = @output.detail(
        if linear {
          @hdr.hdr_profile(raw)
        } else {
          raw
        },
        (x, y, width, height),
        step,
        reuse,
        linear~,
      ) catch {
        e => return -write_json(@inspect.diagnostic(e)).to_int64()
      }
      if linear {
        state.detail = scratch
      } else {
        state.scratch = scratch
      }
      state.scenes[slot] = Some(scene)
    }
    state.renderers[1] = None
  }
  let result = renderer_for(request, edits) catch {
    e =>
      return -write_json(@inspect.diagnostic(e, white_balance=true)).to_int64()
  }
  guard result is Some(renderer) else { return 0 }
  // A finished export strip is never rendered again.
  state.renderers[1] = None
  state.scenes[1] = None
  let part = match writer {
    Ultra(map, _, photo, jpeg) => {
      guard state.scenes[2] is Some(scene) else {
        return -failure("missing linear tile for Ultra HDR").to_int64()
      }
      state.scenes[2] = None
      let (raster, gain) = map.render_band(
        index,
        renderer,
        edits,
        linear=(photo, scene),
      ) catch {
        @hdr.InvalidOption(reason) => return -failure(reason).to_int64()
      }
      // The base JPEG keeps its restart interval even when recovery sends
      // only 16 rows at a time. Gain samples are ready on every band.
      return output_pair(jpeg.push(raster, index), gain)
    }
    Standard(writer) => writer.push(renderer.render_once(edits), index)
  }
  output_part(part).to_int64()
}

///|
/// Only the uncompressed gain codes need to be collected on one worker.
/// The JPEG scans stay with the page, ready to go between these two parts.
#export_name("output_finish")
pub fn output_finish(size : Int32, scan_size : Int32) -> Int64 {
  guard state.export_plan is Some((Ultra(map, exif, _, JPEG(jpeg, _)), _)) else {
    return -failure("no Ultra HDR export in progress").to_int64()
  }
  let codes = read_bytes(size)
  // ImageIO can change the base even with an all-zero gain map. Only a
  // complete map may take this shortcut. Invalid inputs still go to finish.
  if scan_size > 0 &&
    size == map.width * map.height &&
    exif.length() <= 65000 &&
    codes.iter().all(code => code == 0) {
    return output_pair(jpeg.header(exif~), b"")
  }
  let (header, secondary) = map.finish(scan_size, codes, exif~) catch {
    @hdr.InvalidOption(reason) => return -failure(reason).to_int64()
  }
  output_pair(header, secondary)
}

///|
/// Original decoded codes, in storage order, with no display adjustments.
#export_name("sample_range")
pub fn samples(first : Int32, count : Int32) -> Int32 {
  guard state.raw is Some(raw) else { return 0 }
  write_samples(raw.data, first, count, 0)
}
