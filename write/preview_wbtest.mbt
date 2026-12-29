// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
fn preview_source(width : Int32) -> Bytes raise @dng.DngError {
  let l = layout(48, 30, 1, 0, 0, Unsigned(16), Uncompressed)
  let file = test_camera(Monochrome).container(l)
  let first = { ..file.raw, next: 200, }
  first.fields[330] = Directories(4, [100])
  fn picture(id : Int32, w : Int32) -> Directory {
    let data = Bytes::makei(w * 3 * 3, i => {
      if i % 3 == 0 {
        b'\xff'
      } else {
        b'\x00'
      }
    })
    {
      id,
      next: 0,
      fields: {
        254: longs(true, [1]),
        256: longs(true, [w]),
        257: longs(true, [3]),
        258: shorts(true, [8, 8, 8]),
        259: shorts(true, [1]),
        262: shorts(true, [2]),
        273: Payloads([data[:]]),
        277: shorts(true, [3]),
        278: longs(true, [3]),
        279: longs(true, [data.length()]),
        284: shorts(true, [1]),
        50969: bytes(Bytes::make(16, 42)),
      },
    }
  }
  let dirs = [first, picture(100, width), picture(200, 9)]
  let enc = start({ ..file, dirs, raw: first, }, l, None)
  enc.assemble(enc.push(small(48 * 30, i => i * 23)))
}

///|
fn preview_bytes(data : Bytes, width : Int32) -> Bytes raise {
  let m = @dng.inspect_dng(data)
  for a in m.auxiliary {
    if a.width == width {
      for d in @dng.tiff_directories(data) {
        if d.offset == a.ifd_offset.to_int() &&
          d.fields.get(273) is Some(Payloads([part])) {
          return part.to_owned()
        }
      }
    }
  }
  fail("missing preview")
}

///|
test "keep camera bytes for plain copies and small previews, isolate later frames" {
  for width in [1600, 1601] {
    let source = preview_source(width)
    let original = preview_bytes(source, width)
    let copy = convert_verified(source)
    assert_eq(preview_bytes(copy, width), original)
    let lossy = convert_verified(source, lossy=true)
    assert_eq(preview_bytes(lossy, 9), preview_bytes(source, 9))
    if width == 1600 {
      assert_eq(preview_bytes(lossy, width), original)
    } else {
      let image = @dng.decode_preview(lossy, edge=1600)
      assert_eq((image.width, image.height), (1600, 3))
      assert_true(
        image.pixels[0] > 250 && image.pixels[1] < 5 && image.pixels[2] < 5,
      )
      let m = @dng.inspect_dng(lossy)
      let info = m.auxiliary[m.preferred_preview().unwrap()].preview.unwrap()
      assert_eq(info.settings, "Camera")
      assert_true(info.digest.is_empty())
    }
  }
}

///|
fn thumbnail_source(
  width : Int32,
  data : Bytes,
  rgb~ : Bool = false,
) -> Bytes raise @dng.DngError {
  let l = layout(9, 11, 1, 0, 0, Unsigned(16), Uncompressed)
  let file = test_camera(Monochrome).container(l)
  let root = Directory::{
    id: 100,
    next: 0,
    fields: { 330: Directories(4, [file.raw.id]), 50708: ascii("Mono") },
  }
  root.set_preview(
    true,
    { width, height: 30, data, },
    "Camera",
    None,
    root=true,
  )
  if rgb {
    root.fields[259] = shorts(true, [1])
    root.fields[262] = shorts(true, [2])
    for tag in [530, 531, 532] {
      root.fields.remove(tag)
    }
  }
  let enc = start({ ..file, dirs: [root, file.raw], }, l, None)
  enc.assemble(enc.push(small(9 * 11, i => i * 431)))
}

///|
test "Smaller compresses an RGB thumbnail once and the next export is identical" {
  let rgb = Bytes::makei(48 * 30 * 3, i => (i / 18).to_byte())
  let source = thumbnail_source(48, rgb, rgb=true)
  let plain = convert_verified(source)
  assert_eq(@dng.inspect_dng(plain).auxiliary[0].compression, 1)
  assert_true(preview_bytes(plain, 48) == rgb)
  let first = convert_verified(source, lossy=true)
  assert_eq(@dng.inspect_dng(first).auxiliary[0].compression, 7)
  assert_true(preview_bytes(first, 48).length() < rgb.length())
  let second = convert_verified(first, lossy=true)
  assert_true(second == first)
}

///|
test "Smaller preserves a readable IFD0 thumbnail across repeated exports" {
  let ramp = Bytes::makei(48 * 30, i => (i * 37).to_byte())
  let jpeg = @edit.jpeg_gray(48, 30, ramp[:], quality=96, rgb=true)
  let source = thumbnail_source(48, jpeg)
  let first = convert(source, compression=LossyJPEGXL(0.2))
  let second = convert_verified(first, lossy=true)
  for file in [first, second] {
    assert_true(preview_bytes(file, 48) == jpeg)
  }
  let changed = convert_verified(first, edits=@edit.Edits::new())
  assert_eq(@dng.inspect_dng(changed).auxiliary[0].width, 9)
}

///|
test "Smaller rebuilds an empty camera strip and a broken thumbnail from RAW" {
  for (width, bytes) in [(2000, b""), (48, b"not a JPEG")] {
    let source = thumbnail_source(width, bytes)
    let unchanged = convert_verified(source)
    assert_eq(preview_bytes(unchanged, width), bytes)
    let notice = []
    let saved = convert_verified(
      source,
      lossy=true,
      fallback=b => notice.push(b),
      preview_rebuilt=b => notice.push(b),
    )
    // The tiny sensor selects the size fallback. It must keep the repair.
    assert_eq(notice, [true, true])
    let edited = convert_verified(source, edits=@edit.Edits::new(), preview_rebuilt=b => {
      notice.push(b)
    })
    assert_eq(notice, [true, true, false])
    let expected = @dng.decode_preview(edited, edge=1600)
    for result in [saved, convert(source, compression=LossyJPEGXL(0.2))] {
      let preview = @dng.decode_preview(result, edge=1600)
      assert_eq((preview.width, preview.height), (9, 11))
      assert_eq(preview.pixels, expected.pixels)
      for a in @dng.inspect_dng(result).auxiliary {
        assert_eq(a.preview.unwrap().settings, "Default")
      }
    }
  }
}

///|
test "regenerate only the first frame's edited preview and replace its old digest" {
  let source = preview_source(500)
  let edits = {
    ..@edit.Edits::new(),
    geometry: @edit.Geometry::whole().rotate(1),
  }
  let digest = @dng.PreviewInfo::settings_digest(
    recipe_bytes(edits, @edit.Sampling::default())[:],
  )
  for lossy in [false, true] {
    let result = convert_verified(source, edits~, lossy~)
    let m = @dng.inspect_dng(result)
    assert_eq(m.auxiliary.length(), 2)
    let a = m.auxiliary[m.preferred_preview().unwrap()]
    let info = a.preview.unwrap()
    assert_eq((a.width, a.height, a.compression), (30, 48, 7))
    assert_eq(
      (info.application, info.settings, info.color_space),
      ("moondng", "Recipe", 2),
    )
    assert_eq(info.digest, Array::makei(16, i => digest[i].to_int()))
    assert_eq(preview_bytes(result, 9), preview_bytes(source, 9))
    assert_eq(@dng.jpeg_preview(result), Some(preview_bytes(result, 30)))
  }
}

///|
test "reset removes edits and re-renders only the first frame, ordinary copies preserve them" {
  let source = preview_source(500)
  let neutral = @edit.Edits::new()
  let edits = {
    ..neutral,
    geometry: @edit.Geometry::whole().rotate(1),
    exposure: 0.8,
  }
  let edited = convert_verified(source, edits~)
  let plain = convert_verified(edited)
  assert_eq(read_edits(plain), Some(edits))
  assert_eq(
    @dng.tag_bytes(plain, "ifd0", 700),
    @dng.tag_bytes(edited, "ifd0", 700),
  )
  assert_eq(preview_bytes(plain, 30), preview_bytes(edited, 30))
  let stale = Ok(verify_prefix(edited, plain, remove_edits=true)) catch {
    e => Err(e)
  }
  assert_true(stale is Err(@dng.Invalid(_)))
  let default_image = convert(source, edits=neutral)
  let reset = convert_verified(plain, remove_edits=true)
  verify_prefix(plain, reset, remove_edits=true, kept_original=true)
  for
    result in [
      reset,
      convert_verified(reset),
      convert(edited, remove_edits=true),
    ] {
    assert_eq(read_edits(result), None)
    assert_eq(preview_bytes(result, 48), preview_bytes(default_image, 48))
    assert_eq(preview_bytes(result, 9), preview_bytes(source, 9))
    let m = @dng.inspect_dng(result)
    assert_eq(
      m.auxiliary[m.preferred_preview().unwrap()].preview.unwrap().settings,
      "Default",
    )
  }
  let clean = convert_verified(source, remove_edits=true)
  assert_false(@dng.list_tags(clean).any(t => t.tag == 700))
  let compact = convert_verified(edited, lossy=true, remove_edits=true)
  assert_eq(read_edits(compact), None)
  assert_eq(preview_bytes(compact, 48), preview_bytes(default_image, 48))
  let progress = []
  let kept = []
  let bad = Ok(
    convert_verified(
      source,
      edits~,
      remove_edits=true,
      progress=p => progress.push(p),
      kept=k => kept.push(k),
    ),
  ) catch {
    e => Err(e)
  }
  assert_true(
    bad is Err(@dng.InvalidOption("cannot both set and remove DNG edits")),
  )
  assert_eq(progress, [0])
  assert_true(kept.is_empty())
  let invalid = Ok(verify(source, edited, edits~, remove_edits=true)) catch {
    e => Err(e)
  }
  assert_true(invalid is Err(@dng.InvalidOption(_)))
}

///|
test "view sampling travels with the edits and identifies the rendered preview" {
  let source = preview_source(500)
  let edits = parse_edits(b"{\"exposure\":0.8,\"shadows\":30}")
  let desktop = @edit.Sampling::{ width: 1006.0, height: 746.0, touch: false, }
  let touch = { ..desktop, touch: true, }
  let mut previous = []
  for sampling in [desktop, touch] {
    let result = convert_verified(source, edits~, sampling~)
    let copy = convert_verified(result)
    assert_true(read_recipe(copy) == Some((edits, Some(sampling))))
    assert_eq(read_edits(copy), Some(edits))
    verify_prefix(result, copy, edits~, sampling~, kept_original=true)
    let m = @dng.inspect_dng(copy)
    let digest = m.auxiliary[m.preferred_preview().unwrap()].preview.unwrap().digest
    assert_true(digest.length() == 16 && digest != previous)
    previous = digest
    let wrong = Ok(
      verify(source, copy, edits~, sampling=@edit.Sampling::default()),
    ) catch {
      e => Err(e)
    }
    assert_true(
      wrong is Err(@dng.Invalid("missing or mismatched overview sampling")),
    )
    let wrong = Ok(
      verify_prefix(source, copy, edits~, sampling=@edit.Sampling::default()),
    ) catch {
      e => Err(e)
    }
    assert_true(
      wrong is Err(@dng.Invalid("missing or mismatched overview sampling")),
    )
  }
}

///|
test "convert and convert_verified pass the recipe's sampling to the preview" {
  let source = preview_source(500)
  let edits = @edit.Edits::new()
  let sampling = @edit.Sampling::{ width: 0.0, height: 750.0, touch: true, }
  let result = Ok(convert(source, edits~, sampling~)) catch { e => Err(e) }
  assert_true(result is Err(@dng.InvalidOption(_)))
  let verified = Ok(convert_verified(source, edits~, sampling~, lossy=true)) catch {
    e => Err(e)
  }
  assert_true(verified is Err(@dng.InvalidOption(_)))
}

///|
test "generate a default JPEG preview when a lossy source has none" {
  let source = encode(
    small(32 * 24, i => i * 5),
    width=32,
    height=24,
    bits=12,
    camera=test_camera(Bayer(RGGB)),
  )
  let result = convert(source, compression=LossyJPEGXL(0.2))
  verify(source, result, lossy_jxl=0.2)
  let m = @dng.inspect_dng(result)
  assert_eq(m.auxiliary.length(), 1)
  assert_eq(m.auxiliary[0].preview.unwrap().settings, "Default")
  let image = @dng.decode_preview(result, edge=1600)
  assert_eq((image.width, image.height), (28, 20))
}

///|
test "the new preview inherits IFD0 even if the old SubIFD had its own orientation" {
  let size = @dng.Rect::{ x: 0, y: 0, width: 3, height: 2, }
  for camera in 1..<9 {
    let visible = size.layout(camera).unwrap()
    for root in 1..<9 {
      let stored = size.layout(storage_orientation(camera, root)).unwrap()
      let display = { ..size, width: stored.width, height: stored.height, }
        .layout(root)
        .unwrap()
      assert_eq(
        (visible.width, visible.height),
        (display.width, display.height),
      )
      for y in 0..<size.height {
        for x in 0..<size.width {
          let pos = stored.origin + x * stored.step_x + y * stored.step_y
          let col = pos % stored.width
          let row = pos / stored.width
          assert_eq(
            display.origin + col * display.step_x + row * display.step_y,
            visible.origin + x * visible.step_x + y * visible.step_y,
          )
        }
      }
    }
  }
}
