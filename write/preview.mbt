// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
priv struct PreviewJpeg {
  width : Int32
  height : Int32
  data : Bytes
}

///|
fn preview_jpeg(
  width : Int32,
  height : Int32,
  strip : Int32,
  render : (Int32) -> @edit.Raster raise @dng.DngError,
  report? : (Int32) -> Unit,
) -> PreviewJpeg raise @dng.DngError {
  let jpeg = @edit.JpegWriter::new(
    width,
    height,
    quality=80,
    subsampled=true,
    strip~,
  )
  let out = @buffer.Buffer()
  out.write_bytesview(jpeg.header()[:])
  for index in 0..<jpeg.strips() {
    out.write_bytesview(jpeg.encode(render(index), index)[:])
    if report is Some(send) {
      send(12 + (index + 1) * 3 / jpeg.strips())
    }
  }
  { width, height, data: out.to_bytes(), }
}

///|
fn camera_image(
  source : Bytes,
  info : @dng.AuxiliaryInfo,
  root : Int32,
  edge : Int32,
) -> @dng.Image? raise @dng.DngError {
  let orientation = storage_orientation(info.orientation, root)
  // Only a failure to read the optional picture can trigger a redraw.
  // JPEG encoding and RAW decoding errors still reach the caller.
  Some(@dng.decode_preview(source, index=info.index, edge~, orientation~)) catch {
    @dng.Invalid(_) | @dng.Unsupported(_) => None
    e => raise e
  }
}

///|
fn camera_preview(image : @dng.Image) -> PreviewJpeg raise @dng.DngError {
  let strip = 256
  let stride = image.width * 3
  preview_jpeg(image.width, image.height, strip, index => {
    let y = index * strip
    let height = (image.height - y).min(strip)
    @edit.Raster::from_rgb8(
      image.width,
      height,
      image.pixels[y * stride:(y + height) * stride],
    )
  })
}

///|
// The edit engine renders upright pictures, but TIFF readers apply IFD0's
// Orientation to every preview. Undo that transform on the finished crop
// in the render plan, avoiding a second rotation of the compressed image.
fn storage_crop(g : @edit.Geometry, orientation : Int32) -> @edit.Geometry {
  match orientation {
    2 => g.flip()
    3 => g.rotate(2)
    4 => g.rotate(2).flip()
    5 => g.rotate(1).flip()
    6 => g.rotate(-1)
    7 => g.rotate(-1).flip()
    8 => g.rotate(1)
    _ => g
  }
}

///|
// A camera may have rotated a SubIFD independently. Bake in only the
// difference so the new preview can inherit IFD0's Orientation.
fn storage_orientation(camera : Int32, root : Int32) -> Int32 {
  if camera == root {
    return 1
  }
  let inverse = match camera {
    6 => 8
    8 => 6
    _ => camera
  }
  let upright = storage_crop(@edit.Geometry::whole(), inverse)
  let g = storage_crop(upright, root)
  let directions = if g.mirror { [2, 7, 4, 5] } else { [1, 6, 3, 8] }
  directions[g.quarter_turns]
}

///|
fn render_preview(
  raw : @dng.RawImage,
  edits : @edit.Edits,
  sampling : @edit.Sampling,
  edge : Int32,
  report? : (Int32) -> Unit,
) -> PreviewJpeg raise @dng.DngError {
  let geometry = storage_crop(edits.geometry, raw.meta.orientation)
  let settings = @recipe.Settings::{
    version: 1,
    edits: { ..edits, geometry, }.to_json(),
    format: "jpg",
    edge,
    quality: 80,
    bits: 8,
    sampling,
  }
  let (plan, render) = @output.prepare(raw, settings) catch {
    e => raise @dng.Invalid("cannot prepare DNG preview: \{e}")
  }
  if report is Some(send) {
    send(12)
  }
  preview_jpeg(plan.width, plan.height, plan.strip, render, report?)
}

///|
// DNG 1.7.1 pp. 21–23, 53–55. The JPEG is one self-contained 4:2:0
// strip. Never carry over the previous ICC profile or rendering settings.
fn Directory::set_preview(
  dir : Directory,
  le : Bool,
  image : PreviewJpeg,
  name : String,
  digest : Bytes?,
  root~ : Bool,
) -> Unit raise @dng.DngError {
  let f = dir.fields
  dir.clear_preview()
  if !root {
    f.remove(274)
  }
  f[254] = longs(le, [1])
  f[256] = longs(le, [image.width])
  f[257] = longs(le, [image.height])
  f[258] = shorts(le, [8, 8, 8])
  f[259] = shorts(le, [7])
  f[262] = shorts(le, [6])
  f[273] = Payloads([image.data[:]])
  f[277] = shorts(le, [3])
  f[278] = longs(le, [image.height])
  f[279] = longs(le, [image.data.length()])
  f[284] = shorts(le, [1])
  f[530] = shorts(le, [2, 2])
  f[531] = shorts(le, [1])
  f[532] = rationals(le, [0, 255, 128, 255, 128, 255])
  f[50966] = ascii("moondng")
  f[50968] = ascii(name)
  if digest is Some(value) {
    f[50969] = bytes(value)
  }
  f[50970] = longs(le, [2])
}

///|
// Metadata::auxiliary also describes following frames. Only the rendered
// images in IFD0 and its own SubIFDs belong to this picture. In particular
// keep reduced RAWs, depth, alpha, semantic masks and the next IFD chain.
fn Container::with_previews(
  file : Container,
  source : Bytes,
  reader : @dng.RawRows,
  edits : @edit.Edits?,
  sampling : @edit.Sampling,
  remove_edits~ : Bool,
  share_single~ : Bool,
  report~ : (Int32) -> Unit,
) -> (Container, Bool) raise @dng.DngError {
  let m = reader.meta
  if edits is Some(_) || remove_edits {
    check_sampling(sampling)
  }
  if edits is Some(settings) {
    file.set_edits(settings, sampling~)
  } else if remove_edits {
    file.clear_edits()
  }
  let root = file.dirs[0]
  let (kind, children) = match root.fields.get(330) {
    Some(Directories(kind, ids)) => (kind, ids)
    _ => (4, [])
  }
  let mut thumbnail = None
  let mut camera : @dng.AuxiliaryInfo? = None
  let mut target = -1
  let rendered = []
  for a in m.auxiliary {
    let id = a.ifd_offset.to_int()
    if a.role != Preview ||
      a.is_raw() ||
      (id != root.id && !children.contains(id)) {
      continue
    }
    if id == root.id &&
      a.width > 0 &&
      a.height > 0 &&
      a.width.max(a.height) <= 256 {
      thumbnail = Some(a)
      continue
    }
    rendered.push(id)
    if id == root.id {
      target = id
    }
    if a.width > 0 && a.height > 0 {
      if camera is Some(p) &&
        p.width.to_int64() * p.height.to_int64() >=
        a.width.to_int64() * a.height.to_int64() {
        continue
      }
      camera = Some(a)
    }
  }
  let changed = remove_edits || edits is Some(_)
  // Compress the camera thumbnail once. On later exports keep the JPEG
  // bytes, even if the larger preview needs to be rebuilt from RAW.
  let mut broken_thumb = false
  if !changed && thumbnail is Some(a) {
    match camera_image(source, a, m.orientation, 256) {
      None => broken_thumb = true
      Some(_) if a.compression is (7 | 34892) => ()
      Some(image) =>
        root.set_preview(
          file.le,
          camera_preview(image),
          "Camera",
          None,
          root=true,
        )
    }
  }
  let mut rebuilt = broken_thumb
  let mut scaled = None
  if !changed && !rebuilt && camera is Some(a) && a.width.max(a.height) > 1600 {
    scaled = camera_image(source, a, m.orientation, 1600)
    rebuilt = scaled is None
  }
  let render = changed || rebuilt || (camera is None && thumbnail is None)
  let settings = edits.unwrap_or(@edit.Edits::new())
  let raw = if render {
    Some(
      reader.decode_image(share_single~, progress=(done, total) => {
        report(1 + (done.to_int64() * 8L / total.to_int64()).to_int())
      }),
    )
  } else {
    None
  }
  let name = if edits is Some(_) {
    "Recipe"
  } else if render {
    "Default"
  } else {
    "Camera"
  }
  let digest = if render {
    Some(@dng.PreviewInfo::settings_digest(recipe_bytes(settings, sampling)[:]))
  } else {
    None
  }
  if (changed || broken_thumb) && thumbnail is Some(_) && raw is Some(raw) {
    let image = render_preview(raw, settings, sampling, 256)
    root.set_preview(file.le, image, name, digest, root=true)
  }
  let image = if raw is Some(raw) {
    report(10)
    render_preview(raw, settings, sampling, 1600, report~)
  } else if scaled is Some(image) {
    report(5)
    camera_preview(image)
  } else {
    // Small camera previews keep their original samples, profile and codec.
    return (file, false)
  }
  if target == -1 && camera is Some(a) {
    target = a.ifd_offset.to_int()
  }
  let stale = rendered.filter(id => id != target)
  let dirs = file.dirs.filter(d => !stale.contains(d.id))
  let links = children.filter(id => !stale.contains(id))
  if target == -1 {
    dirs.push({ id: target, next: 0, fields: Map([]), })
    links.push(target)
  }
  if links.is_empty() {
    root.fields.remove(330)
  } else {
    root.fields[330] = Directories(kind, links)
  }
  for dir in dirs {
    if dir.id == target {
      dir.set_preview(file.le, image, name, digest, root=target == root.id)
      return ({ ..file, dirs, }, rebuilt)
    }
  }
  raise @dng.Invalid("missing preview directory")
}
