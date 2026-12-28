// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
fn look_file(
  stream : Bytes,
  be~ : Bool = false,
  width~ : Int32 = 144,
  height~ : Int32 = 96,
  plain~ : Bool = false,
) -> Bytes {
  container_fixture(
    be~,
    root_omit=[50931, 50932],
    root_extra={
      256: (4, [width]),
      257: (4, [height]),
      258: (3, [8, 8, 8]),
      259: (3, [if plain { 1 } else { 7 }]),
      262: (3, [if plain { 2 } else { 6 }]),
      273: (4, [700]),
      277: (3, [3]),
      279: (4, [stream.length()]),
    },
    extra={ 50718: (5, [48, 1, 32, 1]) },
  ) +
  stream
}

///|
test "camera preview checks the directory and first JPEG scan without decoding" {
  fn stream(fill : Byte) -> Bytes {
    dct_header(144, 96) + dct_scan(Bytes::make(162, fill)) + b"\xff\xd9"
  }
  for be in [true, false] {
    let file = look_file(stream(0), be~)
    let meta = inspect_dng(file)
    assert_eq(meta.display_size(), Some((96, 144)))
    assert_eq(meta.camera_preview(file), Some(0))
    assert_eq(decode_auxiliary(file, index=0).develop().width, 96)
    let bad_scan = look_file(stream(255), be~)
    assert_eq(inspect_dng(bad_scan).camera_preview(bad_scan), Some(0))
    assert_true(
      (Ok(decode_auxiliary(bad_scan)) catch { e => Err(e) }) is Err(_),
    )
    let bad_header = look_file(Bytes::make(500, 0), be~)
    assert_eq(inspect_dng(bad_header).camera_preview(bad_header), None)
    assert_eq(meta.camera_preview(b""), None)
    assert_eq(meta.camera_preview(file[:700].to_owned()), None)
  }
}

///|
test "camera preview rejects small, cropped, raw or monochrome candidates" {
  for
    (w, h, expected) in [
      (144, 96, Some(0)),
      (96, 144, Some(0)),
      (108, 72, None),
      (144, 144, None),
    ] {
    let file = look_file(
      Bytes::make(w * h * 3, 0),
      width=w,
      height=h,
      plain=true,
    )
    let meta = inspect_dng(file)
    assert_eq(meta.camera_preview(file), expected)
    let mono = { ..meta, color_planes: 1, }
    assert_eq(mono.camera_preview(file), None)
    for photo in [1, 32803, 34892] {
      let other = {
        ..meta,
        auxiliary: [{ ..meta.auxiliary[0], photometric: photo, }],
      }
      assert_eq(other.camera_preview(file), None)
    }
  }
}

///|
test "camera preview falls back when the larger frame disagrees with its directory" {
  let stream = dct_header(144, 96) + dct_scan(Bytes::make(162, 0)) + b"\xff\xd9"
  let file = look_file(stream)
  let meta = inspect_dng(file)
  let valid = meta.auxiliary[0]
  let wrong = { ..valid, width: 288, height: 192, }
  let alternative = { ..valid, role: Alternative, index: 1, }
  let meta = { ..meta, auxiliary: [wrong, alternative], }
  assert_eq(meta.camera_preview(file), None)
  meta.auxiliary.push({ ..valid, index: 2, })
  assert_eq(meta.preferred_preview(), Some(0))
  assert_eq(meta.camera_preview(file), Some(2))
}
