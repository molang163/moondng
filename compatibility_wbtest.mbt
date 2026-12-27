// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
test "require a BYTE version in IFD 0 and respect the writer's forward compatibility promise" {
  assert_true(
    container_error(
      container_fixture(root_omit=[50706], extra={ 50706: (1, [1, 4, 0, 0]) }),
    )
    is Invalid(_),
  )
  for bad in [(1, []), (1, [1, 4, 0]), (3, [1, 4, 0, 0])] {
    for tag in [50706, 50707] {
      assert_true(
        container_error(container_fixture(root_extra=Map([(tag, bad)])))
        is Invalid(_),
      )
    }
  }
  let tags = { 50706: (1, [1, 8, 0, 0]) }
  assert_true(
    container_error(container_fixture(root_extra=tags)) is Unsupported(_),
  )
  tags[50707] = (1, [1, 7, 1, 1])
  assert_true(
    container_error(container_fixture(root_extra=tags)) is Unsupported(_),
  )
  tags[50707] = (1, [1, 7, 1, 0])
  let c = inspect_dng(container_fixture(root_extra=tags)).compatibility
  assert_eq(c.file_version, "1.8.0.0")
  assert_eq(c.backward_version, "1.7.1.0")
}

///|
test "DJI Osmo Action #3214 retains the stored bytes and uses the first four version bytes" {
  for be in [true, false] {
    let fields = { 50706: (1, [1, 4, 0, 0, 0]), 50707: (1, [1, 3, 0, 0, 0]) }
    let data = container_fixture(be~, root_extra=fields)
    let c = decode(data).meta.compatibility
    assert_eq(c.file_version, "1.4.0.0")
    assert_eq(c.backward_version, "1.3.0.0")
    assert_true(c.backward_version_explicit)
    for name in ["DNGVersion", "DNGBackwardVersion"] {
      assert_true(
        c.issues.any(i => i.field == name && i.message.contains("first four")),
      )
    }
    assert_eq(tag_bytes(data, "ifd0", 50707), b"\x01\x03\x00\x00\x00")
    fields[50707] = (1, [1, 8, 0, 0, 0])
    assert_true(
      container_error(container_fixture(be~, root_extra=fields))
      is Unsupported(_),
    )
  }
}

///|
test "DJI FC6310 #2155 ignores empty optional fields without hiding them from tag readers" {
  for be in [true, false] {
    let data = container_fixture(be~, extra={
      51008: (7, []),
      51009: (7, []),
      51022: (7, []),
      50717: (4, []),
    })
    let raw = decode(data)
    assert_eq(raw.to_le_bytes(), decode(container_fixture(be~)).to_le_bytes())
    assert_eq(raw.meta.white, 65535.0)
    let tags = list_tags(data)
    for tag in [51008, 51009, 51022, 50717] {
      assert_true(
        raw.meta.compatibility.issues.any(i => i.field == "raw.\{tag}"),
      )
      assert_true(tags.any(t => t.tag == tag && t.count == 0UL))
      assert_eq(tag_bytes(data, "raw", tag), b"")
    }
    for tag in [256, 257, 258, 273, 279, 33421, 33422] {
      assert_true(
        container_error(container_fixture(be~, extra=Map([(tag, (3, []))])))
        is Invalid(_),
      )
    }
  }
}

///|
test "declared DNG versions and the main image reader floor are independent" {
  for be in [true, false] {
    let valid = container_fixture(
      be~,
      root_extra={
        50706: (1, [1, 7, 1, 0]),
        50708: (2, [65, 0]),
        50721: (10, [1, 1, 0, 1, 0, 1, 0, 1, 1, 1, 0, 1, 0, 1, 0, 1, 1, 1]),
      },
      extra={ 50974: (3, [1, 1]), 50975: (4, [1]), 52547: (4, [1]) },
    )
    let c = inspect_dng(valid).compatibility
    assert_eq(c.file_version, "1.7.1.0")
    assert_eq(c.backward_version, "1.7.0.0")
    assert_false(c.backward_version_explicit)
    assert_eq(c.minimum_reader, "1.1.0.0")
    assert_eq(c.requirements.map(r => r.feature), ["masked pixels"])
    assert_true(c.issues.is_empty())
    let interleaved = inspect_dng(
        container_fixture(
          be~,
          root_extra={ 50706: (1, [1, 7, 1, 0]), 50707: (1, [1, 7, 1, 0]) },
          extra={ 50975: (4, [2]), 52547: (4, [2]) },
        ),
      ).compatibility
    assert_true(interleaved.backward_version_explicit)
    assert_eq(interleaved.minimum_reader, "1.7.1.0")
    let early = decode(
        container_fixture(
          be~,
          root_extra={ 50706: (1, [1, 7, 1, 0]), 50707: (1, [1, 7, 0, 0]) },
          extra={ 52547: (4, [2]) },
        ),
      ).meta.compatibility
    assert_eq(early.minimum_reader, "1.7.1.0")
    assert_true(early.issues.any(i => i.field == "DNGBackwardVersion"))
    let legacy = { 50707: (1, [1, 0, 0, 0]) }
    assert_true(
      container_error(container_fixture(be~, root_extra=legacy)) is Invalid(msg) &&
      msg.contains("ActiveArea"),
    )
    let full = inspect_dng(
        container_fixture(be~, root_extra=legacy, extra={
          50829: (4, [0, 0, 5, 6]),
        }),
      ).compatibility
    assert_eq(full.minimum_reader, "1.0.0.0")
    assert_true(full.requirements.is_empty())
  }
}

///|
test "diagnose missing orientation, model and color matrix without withholding sensor data" {
  let raw = decode(
    container_fixture(root_omit=[274], root_extra={ 272: (2, [88, 0]) }),
  )
  assert_eq(raw.meta.model, "X")
  assert_eq(raw.meta.orientation, 1)
  assert_eq(raw.data.length(), 30)
  let issues = raw.meta.compatibility.issues.map(i => i.field)
  assert_eq(issues.length(), 3)
  for field in ["Orientation", "UniqueCameraModel", "ColorMatrix1"] {
    assert_true(issues.contains(field))
  }
  for
    bad in [
      (2, []),
      (2, [0]),
      (2, [32, 0]),
      (1, [65, 0]),
      (2, [65, 66]),
      (2, [195, 169, 0]),
    ] {
    let c = inspect_dng(container_fixture(root_extra={ 50708: bad })).compatibility
    assert_true(c.issues.any(i => i.field == "UniqueCameraModel"))
  }
  let m = inspect_dng(
    container_fixture(root_omit=[274], extra={ 274: (3, [4]) }),
  )
  assert_eq(m.orientation, 4)
  assert_false(m.compatibility.issues.any(i => i.field == "Orientation"))
}

///|
test "check auxiliary encodings against the file version without changing the reader floor" {
  for (compression, format) in [(1, 3), (8, 1), (34892, 1), (52546, 1)] {
    let c = inspect_dng(
        container_fixture(root_extra={
          50706: (1, [1, 3, 0, 0]),
          259: (3, [compression]),
          339: (3, [format]),
        }),
      ).compatibility
    assert_eq(c.minimum_reader, "1.1.0.0")
    assert_true(c.issues.any(i => i.field == "DNGVersion"))
  }
}

///|
test "diagnose an auxiliary IFD's interpretation and required ASCII at its own location" {
  for
    (role, photo) in [
      (4, 4),
      (5, 4),
      (8, 51177),
      (9, 51177),
      (16, 34892),
      (65540, 52527),
    ] {
    let t = { 254: (4, [role]), 50706: (1, [1, 6, 0, 0]) }
    let bad = inspect_dng(container_fixture(root_extra=t)).compatibility
    assert_true(bad.issues.any(i => i.field == "PhotometricInterpretation"))
    t[262] = (3, [photo])
    let ok = inspect_dng(container_fixture(root_extra=t)).compatibility
    assert_false(ok.issues.any(i => i.field == "PhotometricInterpretation"))
    if role is (16 | 65540) {
      let (tag, name) = if role == 16 {
        (51182, "EnhanceParams")
      } else {
        (52526, "SemanticName")
      }
      for
        value in [
          (2, []),
          (1, [65, 0]),
          (2, [65]),
          (2, [195, 169, 0]),
          (2, [65, 0]),
        ] {
        t[tag] = value
        let c = inspect_dng(container_fixture(root_extra=t)).compatibility
        assert_eq(c.issues.any(i => i.field == name), value != (2, [65, 0]))
      }
    }
  }
}

///|
test "masked areas do not replace a stored black level estimate" {
  for missing in [true, false] {
    let m = inspect_dng(
      container_fixture(omit=if missing { [50714] } else { [] }, extra={
        50830: (3, [0, 0, 1, 6]),
      }),
    )
    assert_eq(m.compatibility.issues.any(i => i.field == "BlackLevel"), missing)
  }
}

///|
test "non-default preview spaces, staggered layouts and full masks set the reader floor" {
  for
    (photo, space, minor) in [
      (1, 1, 1),
      (2, 2, 1),
      (6, 2, 1),
      (2, 3, 2),
      (1, 0, 2),
    ] {
    let c = inspect_dng(
        container_fixture(root_extra={
          262: (3, [photo]),
          50970: (4, [space]),
          50707: (1, [1, 1, 0, 0]),
        }),
      ).compatibility
    assert_eq(c.minimum_reader, "1.\{minor}.0.0")
    assert_eq(c.issues.any(i => i.field == "DNGBackwardVersion"), minor > 1)
  }
  for (code, minor) in [(4, 4), (5, 1), (8, 1), (9, 1), (16, 1), (65540, 1)] {
    let c = inspect_dng(
        container_fixture(root_extra={
          254: (4, [code]),
          50707: (1, [1, 1, 0, 0]),
        }),
      ).compatibility
    assert_eq(c.minimum_reader, "1.\{minor}.0.0")
    assert_eq(c.issues.any(i => i.field == "DNGVersion"), code >= 8)
    assert_eq(c.issues.any(i => i.field == "EnhanceParams"), code == 16)
    assert_eq(c.issues.any(i => i.field == "SemanticName"), code == 65540)
  }
  for layout in 1..<=9 {
    let c = inspect_dng(container_fixture(extra={ 50711: (3, [layout]) })).compatibility
    assert_eq(c.minimum_reader, if layout < 6 { "1.1.0.0" } else { "1.3.0.0" })
  }
}

///|
test "only required opcodes contribute, including mandatory WarpRectilinear2 and preview-skippable ops" {
  let curve = Array::make(19, 0.0)
  curve[0] = 1.0
  curve[18] = 1.0
  let warp = one_opcode(14, warp_model_bytes([curve], division=0))
  let trim = one_opcode(6, opcode_words([1, 0, 4, 5]))
  let root_extra = { 50706: (1, [1, 7, 1, 0]), 50707: (1, [1, 5, 0, 0]) }
  for (flags, minor) in [(0, 6), (1, 1), (2, 6), (3, 1)] {
    warp[15] = flags
    let c = inspect_dng(
        container_fixture(root_extra~, extra={ 51022: (7, warp) }),
      ).compatibility
    assert_eq(c.minimum_reader, "1.\{minor}.0.0")
    assert_eq(c.issues.any(i => i.field == "DNGBackwardVersion"), minor == 6)
  }
  trim[9] = 7
  trim[10] = 1
  let c = inspect_dng(
      container_fixture(root_extra~, extra={
        51009: (7, trim),
        51022: (7, warp),
      }),
    ).compatibility
  assert_eq(c.minimum_reader, "1.7.1.0")
  trim[15] = 1
  trim[8] = 2
  let c = inspect_dng(
      container_fixture(root_extra~, extra={ 51009: (7, trim) }),
    ).compatibility
  assert_eq(c.minimum_reader, "1.1.0.0")
  assert_false(c.issues.any(i => i.field == "DNGVersion"))
}

///|
test "custom first and second illuminants require DNG 1.6 regardless of selection" {
  for slot in [0, 1] {
    let fields = { 50706: (1, [1, 6, 0, 0]), 50707: (1, [1, 5, 0, 0]) }
    fields[50778 + slot] = (3, [255])
    fields[52533 + slot] = illuminant_payload(0, [32, 100, 32, 100])
    let c = inspect_dng(container_fixture(root_extra=fields)).compatibility
    assert_eq(c.minimum_reader, "1.6.0.0")
    assert_true(c.issues.any(i => i.field == "DNGBackwardVersion"))
  }
}

///|
test "main image codecs set reader floors independently of optional images" {
  let jxl = inspect_dng(jxl_fixture(jxl_mono)).compatibility
  assert_eq(jxl.minimum_reader, "1.7.0.0")
  let float_zip = inspect_dng(
      zip_fixture(16, 3, 1, @zlib.compress(Bytes::make(60, 0))),
    ).compatibility
  assert_eq(float_zip.minimum_reader, "1.4.0.0")
  assert_eq(float_zip.requirements.map(r => r.feature), [
    "floating-point samples", "Deflate", "masked pixels",
  ])
  let preview = inspect_dng(
      container_fixture(root_extra={
        259: (3, [52546]),
        50706: (1, [1, 7, 0, 0]),
        50707: (1, [1, 1, 0, 0]),
      }),
    ).compatibility
  assert_eq(preview.minimum_reader, "1.1.0.0")
  assert_false(preview.issues.any(i => i.field == "DNGBackwardVersion"))
}

///|
test "unknown file orientation keeps stored positions and reports the original value" {
  for (kind, value) in [(3, 9), (3, 0), (1, 0), (4, 0)] {
    let unknown = { 274: (kind, [value]) }
    for
      bytes in [
        container_fixture(root_extra=unknown),
        container_fixture(root_omit=[274], extra=unknown),
      ] {
      let raw = decode(bytes)
      assert_eq(raw.meta.orientation, 1)
      assert_eq(raw.meta.auxiliary[0].orientation, 1)
      let issues = raw.meta.compatibility.issues.filter(i => {
        i.field == "Orientation"
      })
      assert_eq(issues.length(), 1)
      assert_true(issues[0].message.contains(value.to_string()))
      raw.samples[2 * 6 + 2] = 40000
      let pixels = raw.develop(stage=Sensor, tone=Linear).pixels
      assert_eq(
        pixels,
        raw.develop(stage=Sensor, tone=Linear, orientation=1).pixels,
      )
      assert_true(pixels[0] != pixels[3])
    }
  }
  for v in [10, 65535] {
    assert_true(
      container_error(container_fixture(root_extra={ 274: (3, [v]) }))
      is Invalid("invalid Orientation"),
    )
  }
}

///|
test "unknown orientation on a preview SubIFD is reported at the preview" {
  // IFD 0 has Orientation 6. Append a second preview with its own 9.
  let data = container_fixture(root_extra={ 330: (13, [192, 700]) }) +
    b"\x02\x00" +
    b"\xfe\x00\x04\x00\x01\x00\x00\x00\x01\x00\x00\x00" +
    b"\x12\x01\x03\x00\x01\x00\x00\x00\x09\x00\x00\x00" +
    b"\x00\x00\x00\x00"
  let m = inspect_dng(data)
  assert_eq(m.orientation, 6)
  assert_eq(m.auxiliary[1].orientation, 1)
  assert_true(
    m.compatibility.issues.any(i => {
      i.field == "Orientation" &&
      i.message.contains("9") &&
      i.message.contains("image 1")
    }),
  )
}

///|
test "an explicit readable minimum controls forward compatibility, including a newer major version" {
  for be in [true, false] {
    let tags = { 50706: (1, [2, 0, 0, 0]), 50707: (1, [1, 7, 1, 0]) }
    let raw = decode(container_fixture(be~, root_extra=tags))
    assert_eq(raw.to_le_bytes(), decode(container_fixture(be~)).to_le_bytes())
    let c = raw.meta.compatibility
    assert_eq(c.file_version, "2.0.0.0")
    assert_eq(c.backward_version, "1.7.1.0")
    assert_true(c.issues.any(i => i.field == "DNGVersion"))
    tags[50707] = (1, [1, 7, 1, 1])
    assert_true(
      container_error(container_fixture(be~, root_extra=tags)) is Unsupported(_),
    )
    tags.remove(50707)
    assert_true(
      container_error(container_fixture(be~, root_extra=tags)) is Unsupported(_),
    )
  }
}

///|
test "warn on inconsistent declarations without weakening the storage version floor" {
  for be in [true, false] {
    let tags = { 50706: (1, [1, 1, 0, 0]), 50707: (1, [1, 7, 1, 0]) }
    let original = decode(container_fixture(be~)).to_le_bytes()
    let raw = decode(container_fixture(be~, root_extra=tags))
    assert_eq(raw.to_le_bytes(), original)
    assert_eq(raw.meta.compatibility.backward_version, "1.7.1.0")
    assert_true(
      raw.meta.compatibility.issues.any(i => i.field == "DNGBackwardVersion"),
    )
    assert_true(
      container_error(
        container_fixture(be~, root_extra=tags, extra={ 50975: (4, [2]) }),
      )
      is Invalid(_),
    )
    tags[50706] = (1, [1, 0, 0, 0])
    assert_true(
      container_error(container_fixture(be~, root_extra=tags)) is Invalid(_),
    )
    tags[50706] = (1, [1, 4, 0, 0])
    tags[50707] = (1, [0, 0, 0, 0])
    let zero = decode(container_fixture(be~, root_extra=tags))
    assert_eq(zero.to_le_bytes(), original)
    assert_eq(zero.meta.compatibility.backward_version, "0.0.0.0")
    assert_true(
      zero.meta.compatibility.issues.any(i => i.field == "DNGBackwardVersion"),
    )
    tags[50707] = (1, [1, 8, 0, 0])
    assert_true(
      container_error(container_fixture(be~, root_extra=tags)) is Unsupported(_),
    )
  }
}

///|
test "BlackLevel without its repeat dimensions must describe a single cell" {
  for be in [true, false] {
    let missing = container_fixture(be~, omit=[50713])
    let raw = decode(missing)
    let zero = decode(container_fixture(be~, omit=[50713, 50714]))
    assert_eq(raw.to_le_bytes(), zero.to_le_bytes())
    assert_eq(raw.meta.black, zero.meta.black)
    assert_eq(raw.linearize().values, zero.linearize().values)
    assert_true(
      raw.meta.compatibility.issues.any(i => {
        i.field == "BlackLevel" && i.message.contains("BlackLevelRepeatDim")
      }),
    )
    let single = inspect_dng(
      container_fixture(be~, omit=[50713], extra={ 50714: (3, [31]) }),
    )
    assert_eq(single.black, [31.0, 31.0, 31.0, 31.0])
    assert_false(single.compatibility.issues.any(i => i.field == "BlackLevel"))
    assert_true(
      container_error(container_fixture(be~, extra={ 50713: (3, [2, 2]) }))
      is Invalid(_),
    )
  }
}
