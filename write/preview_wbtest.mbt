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
test "regenerate only the first frame's edited preview and replace its old digest" {
  let source = preview_source(500)
  let edits = {
    ..@edit.Edits::new(),
    geometry: @edit.Geometry::whole().rotate(1),
  }
  let digest = @dng.PreviewInfo::settings_digest(
    @utf8.encode(edits.to_json().stringify())[:],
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
  let result = convert_verified(source, lossy=true)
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
