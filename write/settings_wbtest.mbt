// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
test "a darkroom recipe survives JPEG, strip and Deflate output without changing any codes" {
  let edits = parse_edits(
    b"{\"exposure\":0.75,\"temperature\":5100,\"tint\":-6,\"contrast\":13,\"highlights\":-33,\"shadows\":18,\"monochrome\":true}",
  )
  let adjustment = @edit.Local::new(Stored("Sky & <trees> \"树\""))
  let edits = { ..edits, locals: [{ ..adjustment, exposure: -0.5, }], }
  let camera = test_camera(Bayer(GBRG))
  let original = encode(
    small(143, i => i * 17),
    width=13,
    height=11,
    bits=12,
    camera~,
  )
  assert_eq(read_edits(original), None)
  let edited = convert(original, edits~)
  verify(original, edited, edits~)
  let wrong = Ok(verify(original, edited, edits=@edit.Edits::new())) catch {
    e => Err(e)
  }
  assert_true(wrong is Err(@dng.Invalid(_)))
  assert_eq(read_edits(edited), Some(edits))
  let packet = @dng.tag_bytes(edited, "ifd0", 700)
  assert_true(
    packet[:].has_prefix(
      b"<?xpacket begin=\"\xef\xbb\xbf\" id=\"W5M0MpCehiHzreSzNTczkc9d\"?>",
    ),
  )
  assert_true(packet[:].has_suffix(b"<?xpacket end=\"w\"?>"))
  for
    field in [
      "crs:Exposure2012=\"0.75\"", "crs:Temperature=\"5100\"", "crs:Tint=\"-6\"",
      "crs:Contrast2012=\"13\"", "crs:Highlights2012=\"-33\"", "crs:Shadows2012=\"18\"",
      "crs:WhiteBalance=\"Custom\"", "crs:ConvertToGrayscale=\"True\"",
    ] {
    assert_true(packet[:].find(@utf8.encode(field)) is Some(_))
  }
  let strips = convert(edited, compression=Uncompressed)
  verify(original, strips)
  assert_eq(@dng.tag_bytes(strips, "ifd0", 700), packet)
  assert_eq(@dng.tag_bytes(convert(strips, edits~), "ifd0", 700), packet)
  let reset = convert(edited, edits=@edit.Edits::new())
  verify(original, reset)
  let cleared = @dng.tag_bytes(reset, "ifd0", 700)
  assert_true(cleared[:].find(b":Temperature=") is None)
  assert_true(cleared[:].find(b":Tint=") is None)
  let wide = replace(original, F32(FixedArray::make(143, -0.125)), edits~)
  assert_eq(read_edits(wide), Some(edits))
  assert_eq(@dng.inspect_dng(wide).compression, 8)
}

///|
test "replacing a RAW SubIFD keeps the latest IFD0 XMP and falls back to the RAW packet" {
  let l = layout(12, 10, 1, 0, 0, Unsigned(16), Uncompressed)
  let file = test_camera(Monochrome).container(l)
  let old = { ..@edit.Edits::new(), exposure: -0.25, }
  file.set_edits(old)
  let root : Directory = {
    id: 100,
    next: 0,
    fields: { 330: Directories(4, [file.raw.id]) },
  }
  let enc = start({ ..file, dirs: [root, file.raw], }, l, None)
  let pixels = small(120, i => i * 17)
  let source = enc.assemble(enc.push(pixels))
  assert_eq(read_edits(replace(source, pixels)), Some(old))
  let edits = { ..old, exposure: 0.75, }
  let edited = convert(source, edits~)
  let result = replace(edited, pixels)
  assert_eq(read_edits(result), Some(edits))
  assert_eq(
    @dng.tag_bytes(result, "ifd0", 700),
    @dng.tag_bytes(edited, "ifd0", 700),
  )
}

///|
test "RDF merge preserves other namespaces and nested settings and removes repeated aliases" {
  let old =
    #|<?xpacket begin=""?>
    #|<x:xmpmeta xmlns:x="adobe:ns:meta/">
    #|<r:RDF xmlns:r="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
    #|<r:Description xmlns:c='http://ns.adobe.com/camera-raw-settings/1.0/'
    #| xmlns:crs='urn:other' crs:Exposure2012='-4' c:Exposure2012='-2.25' c:CameraProfile='My &amp; Your Camera'>
    #| <!-- <c:Shadows2012>stale</c:Shadows2012> -->
    #| <c:Contrast2012>44</c:Contrast2012>
    #| <c:Look><r:Description c:Exposure2012='1.25'/></c:Look>
    #| <crs:Text><![CDATA[ <雪> ]]></crs:Text>
    #|</r:Description>
    #|<r:Description xmlns:b="http://ns.adobe.com/camera-raw-settings/1.0/" b:Temperature="3000" />
    #|</r:RDF></x:xmpmeta>
    #|<?xpacket end="w"?>
  let e = @edit.Edits::parse({ "exposure": 0.75 })
  let (next, _) = xmp_settings(@utf8.encode(old), Some(e))
  assert_true(next.has_prefix("<?xpacket begin=\"\"?>"))
  assert_true(next.has_suffix("<?xpacket end=\"w\"?>"))
  for
    kept in [
      "crs:Exposure2012='-4'", "c:CameraProfile='My &amp; Your Camera'", "c:Exposure2012='1.25'",
      "c:Exposure2012=\"0.75\"", "<![CDATA[ <雪> ]]>", "<!-- <c:Shadows2012>stale</c:Shadows2012> -->",
    ] {
    assert_true(next.contains(kept))
  }
  for stale in ["-2.25", "b:Temperature", "<c:Contrast2012>"] {
    assert_false(next.contains(stale))
  }
  let (again, _) = xmp_settings(@utf8.encode(next), Some(e))
  assert_eq(again, next)
  ignore(xmp_settings(@utf8.encode(next), None, expected=e))
  let element = next
    .replace(old=" c:Exposure2012=\"0.75\"", new="")
    .replace(
      old="</r:Description>",
      new="<c:Exposure2012>0.<!--ev--><![CDATA[7]]>&#53;</c:Exposure2012></r:Description>",
    )
  ignore(xmp_settings(@utf8.encode(element), None, expected=e))
  let (clean, _) = xmp_settings(@utf8.encode(next), None, remove_edits=true)
  for
    kept in [
      "crs:Exposure2012='-4'", "c:CameraProfile='My &amp; Your Camera'", "<![CDATA[ <雪> ]]>",
      "<!-- <c:Shadows2012>stale</c:Shadows2012> -->",
    ] {
    assert_true(clean.contains(kept))
  }
  for stale in [":Edits=", "c:Exposure2012=", "<c:Look>", "c:HasSettings="] {
    assert_false(clean.contains(stale))
  }
}

///|
test "XMP namespace references do not leave duplicate Camera Raw attributes" {
  let old =
    #|<r:RDF xmlns:r="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
    #|<r:Description xmlns:c="http://ns.adobe.com/camera-raw-settings/1.0&#47;" c:Exposure2012="+1.25"
    #| xmlns:x="http://ns.adobe.com/camera-raw-settings/1.0&amp;#47;" x:Exposure2012="-4"/>
    #|</r:RDF>
  let edits = parse_edits(b"{\"exposure\":0.75}")
  let (next, _) = xmp_settings(@utf8.encode(old), Some(edits))
  assert_false(next.contains("+1.25"))
  assert_true(next.contains("c:Exposure2012=\"0.75\""))
  assert_true(next.contains("1.0&#47;\""))
  assert_true(next.contains("1.0&amp;#47;\" x:Exposure2012=\"-4\""))
  ignore(xmp_settings(@utf8.encode(next), None, expected=edits))
  let (clean, _) = xmp_settings(@utf8.encode(next), None, remove_edits=true)
  assert_false(clean.contains("c:Exposure2012="))
  assert_true(clean.contains("x:Exposure2012=\"-4\""))
}

///|
test "XMP namespace references survive recipe readback and reset" {
  let old =
    #|<RDF xmlns="http://www.w3.org/1999/02/22-rdf-syntax-ns&#x23;">
    #|<Description xmlns:m="https&#x3A;//github.com/molang163/moondng/ns/1.0&#x2f;" m:Edits="e30="/>
    #|</RDF>
  let l = layout(13, 11, 1, 0, 0, Unsigned(16), Uncompressed)
  let file = test_camera(Monochrome).container(l)
  file.dirs[0].fields[700] = bytes(@utf8.encode(old))
  let enc = start(file, l, None)
  let input = enc.assemble(enc.push(small(143, i => i)))
  assert_eq(read_edits(input), Some(@edit.Edits::new()))
  let edits = parse_edits(b"{\"exposure\":0.75}")
  let copy = convert_verified(input, edits~)
  assert_eq(read_edits(copy), Some(edits))
  assert_eq(read_edits(convert_verified(copy, remove_edits=true)), None)
}

///|
test "XMP recipes read XML text and expand character references exactly once" {
  fn photo(description : String) -> Bytes raise @dng.DngError {
    let packet = "<r:RDF xmlns:r=\"\{rdf_ns}\" xmlns:m=\"\{recipe_ns}\">\{description}</r:RDF>"
    let l = layout(13, 11, 1, 0, 0, Unsigned(16), Uncompressed)
    let file = test_camera(Monochrome).container(l)
    file.dirs[0].fields[700] = bytes(@utf8.encode(packet))
    let enc = start(file, l, None)
    enc.assemble(enc.push(small(143, i => i)))
  }
  fn element(body : String) -> Bytes raise @dng.DngError {
    photo("<r:Description><m:Edits>\{body}</m:Edits></r:Description>")
  }
  let attribute = photo("<r:Description m:Edits='&#101;3&#xA;0='/>")
  assert_eq(read_edits(attribute), Some(@edit.Edits::new()))
  for
    body in [
      "&#x65;&#10;30=", "<![CDATA[e30=]]>", "e3<!--split-->0=", "&#101;<![CDATA[3]]><?note split?>0=",
      "<![CDATA[e3]]><![CDATA[0=]]>",
    ] {
    assert_eq(read_edits(element(body)), Some(@edit.Edits::new()))
  }
  for
    bad in [
      photo("<r:Description m:Edits='&amp;#101;30='/>"),
      element("<![CDATA[&#101;]]>30="),
      element("e<r:li>3</r:li>0="),
      element("e3<r:li/>0="),
    ] {
    let result = Ok(read_edits(bad)) catch { e => Err(e) }
    assert_true(result is Err(@dng.Invalid(_)))
    assert_eq(read_edits(convert_verified(bad, remove_edits=true)), None)
  }
}

///|
test "XMP Camera Raw verification compares expanded values" {
  let edits = parse_edits(b"{\"exposure\":0.75}")
  let (packet, _) = xmp_settings(b"", Some(edits))
  let alt = packet.replace(
    old="Exposure2012=\"0.75\"",
    new="Exposure2012=\"0.&#55;5\"",
  )
  assert_true(alt != packet)
  ignore(xmp_settings(@utf8.encode(alt), None, expected=edits))
}

///|
test "XMP namespace references reject invalid or undeclared entities before rewriting" {
  for
    entity in ["&#47", "&#x;", "&#0;", "&#xD800;", "&#99999999999;", "&slash;"] {
    let packet = "<r:RDF xmlns:r=\"\{rdf_ns}\"><r:Description xmlns:c=\"urn:\{entity}\"/></r:RDF>"
    let result = Ok(
      xmp_settings(@utf8.encode(packet), Some(@edit.Edits::new())),
    ) catch {
      e => Err(e)
    }
    assert_true(result is Err(@dng.Invalid(_)))
  }
}

///|
test "reset clears standalone Camera Raw edits while retaining profile, snapshots and other XMP" {
  let packet =
    #|<r:RDF xmlns:r="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
    #|<r:Description xmlns:a="http://ns.adobe.com/camera-raw-settings/1.0/" xmlns:b="urn:other"
    #| a:CameraProfile="Embedded" a:RawFileName="a.dng" a:Exposure="-1" b:Exposure="-2">
    #| <a:Snapshots><r:Description a:Exposure="1.5"/></a:Snapshots>
    #| <a:ToneCurvePV2012><r:Seq><r:li>0, 0</r:li></r:Seq></a:ToneCurvePV2012>
    #| <a:HasCrop>True</a:HasCrop><a:CropLeft>0.2</a:CropLeft>
    #|</r:Description></r:RDF>
  let l = layout(13, 11, 1, 0, 0, Unsigned(16), Uncompressed)
  let file = test_camera(Monochrome).container(l)
  file.dirs[0].fields[700] = bytes(@utf8.encode(packet))
  let enc = start(file, l, None)
  let input = enc.assemble(enc.push(small(143, i => i * 91)))
  assert_eq(read_edits(input), None)
  let plain = convert_verified(input)
  assert_eq(@dng.tag_bytes(plain, "ifd0", 700), @utf8.encode(packet))
  let stale = Ok(verify(input, plain, remove_edits=true)) catch { e => Err(e) }
  assert_true(
    stale is Err(@dng.Invalid("stale darkroom or Camera Raw settings")),
  )
  let reset = convert_verified(input, remove_edits=true)
  let clean = @utf8.decode(@dng.tag_bytes(reset, "ifd0", 700))
  for
    kept in [
      "a:CameraProfile=\"Embedded\"", "a:RawFileName=\"a.dng\"", "b:Exposure=\"-2\"",
      "a:Exposure=\"1.5\"",
    ] {
    assert_true(clean.contains(kept))
  }
  for
    removed in [
      "a:Exposure=\"-1\"", "a:ToneCurvePV2012", "a:HasCrop", "a:CropLeft",
    ] {
    assert_false(clean.contains(removed))
  }
  verify_prefix(input, reset, remove_edits=true)
}

///|
test "write the first description into an empty RDF packet and update it in place" {
  let edits = parse_edits(b"{\"exposure\":0.75}")
  for
    body in [
      "<r:RDF xmlns:r=\"\{rdf_ns}\"/>",
      "<RDF xmlns=\"\{rdf_ns}\"> \n</RDF>",
    ] {
    let old = "<x:xmpmeta xmlns:x=\"adobe:ns:meta/\">\{body}</x:xmpmeta>"
    let (next, _) = xmp_settings(@utf8.encode(old), Some(edits))
    assert_true(next.contains("crs:Exposure2012=\"0.75\""))
    let (again, _) = xmp_settings(@utf8.encode(next), Some(edits))
    assert_eq(again, next)
    ignore(xmp_settings(@utf8.encode(next), None, expected=edits))
  }
}

///|
test "reject ambiguous recipes, repeated sliders and stale automatic settings on readback" {
  let edits = @edit.Edits::new()
  let (packet, _) = xmp_settings(b"", Some(edits))
  for
    field in [
      "crs:AutoTone=\"True\"", "crs:Temperature=\"4100\"", "crs:Tint=\"9\"", "crs:Exposure2012=\"-2\"",
      "moondng:Edits=\"e30=\"",
    ] {
    let extra = "<rdf:Description xmlns:crs=\"\{camera_ns}\" xmlns:moondng=\"\{recipe_ns}\" \{field}/>"
    let bad = packet.replace(old="</rdf:RDF>", new="\{extra}</rdf:RDF>")
    let input = @utf8.encode(bad)
    let result = Ok(xmp_settings(input, None, expected=edits)) catch {
      e => Err(e)
    }
    assert_true(result is Err(@dng.Invalid(_)))
    let (fixed, _) = xmp_settings(input, Some(edits))
    ignore(xmp_settings(@utf8.encode(fixed), None, expected=edits))
  }
}

///|
test "readback rejects a missing or changed Camera Raw value with an intact recipe" {
  let edits = parse_edits(b"{\"exposure\":0.75}")
  let source = encode(
    small(143, i => i),
    width=13,
    height=11,
    bits=12,
    camera=test_camera(Bayer(GBRG)),
  )
  let output = convert(source, edits~)
  guard output[:].find(b"crs:Exposure2012=\"0.75\"") is Some(start) else {
    fail("missing exposure")
  }
  // Rename the property, then change only its value. The private JSON
  // recipe still says +0.75 in both files.
  for i in [start + 4, start + 20] {
    let damaged = output.to_array()
    damaged[i] = damaged[i] ^ 1
    let changed = Bytes::from_array(damaged)
    assert_eq(read_edits(changed), Some(edits))
    let full = Ok(verify(source, changed, edits~)) catch { e => Err(e) }
    guard full is Err(@dng.Invalid(message)) else {
      fail("verified damaged Camera Raw settings")
    }
    assert_true(message.contains("Camera Raw"))
    let bands = Ok(verify_prefix(source, changed, edits~)) catch { e => Err(e) }
    assert_true(bands is Err(@dng.Invalid(_)))
  }
}

///|
test "do not erase malformed XMP or silently accept misspelled sliders" {
  for
    input in [
      b"{", b"[]", b"{\"exposur\":1}", b"{\"exposure\":6}", b"{\"vibrance\":true}",
    ] {
    let result = Ok(parse_edits(input)) catch { e => Err(e) }
    assert_true(result is Err(@dng.InvalidOption(_)))
  }
  for source in [b"<x", b"<!--", b"<x/ >", b"<r>bad</z>", b"broken", b"\xff"] {
    let result = Ok(xmp_settings(source, Some(@edit.Edits::new()))) catch {
      e => Err(e)
    }
    assert_true(result is Err(_))
  }
}

///|
test "partial recipes keep nested settings and colour band defaults" {
  let text =
    #|{"geometry":{"width":0.25},"mixer":[{"hue":23.0}],
    #| "locals":[{"shape":{"kind":"stored","name":"天空"},"exposure":-1.5}],
    #| "curve":[[0,0],[0.5,0.6],[1,1]]}
  let e = parse_edits(@utf8.encode(text))
  assert_eq(e.geometry.width, 0.25)
  assert_eq(e.geometry.height, 1.0)
  assert_eq(e.mixer.length(), 8)
  assert_eq(e.mixer[0].hue, 23.0)
  assert_eq(e.mixer[1].hue, 0.0)
  assert_eq(e.locals[0].shape, Stored("天空"))
  assert_eq(e.locals[0].exposure, -1.5)
  assert_eq(parse_edits(@utf8.encode(e.to_json().stringify())), e)
}

///|
test "recipe byte order marks preserve Unicode edits and sampling" {
  let partial =
    #|{"locals":[{"shape":{"kind":"stored","name":"天空🌙"},"exposure":-1.5}]}
  let edits = parse_edits(@utf8.encode(partial))
  let view = @edit.Sampling::{ width: 320.0, height: 480.0, touch: true, }
  let text = @recipe.stored(edits, Some(view)).stringify()
  let plain = parse_recipe(@utf8.encode(text))
  assert_true(plain == (edits, view))
  for
    data in [
      @utf8.encode(text, bom=true),
      @utf16.encode(text, bom=true, endianness=Little),
      @utf16.encode(text, bom=true, endianness=Big),
    ] {
    assert_true(parse_recipe(data) == plain)
    assert_eq(parse_edits(data), edits)
  }
}

///|
test "recipe bytes require strict UTF-8 or explicitly marked UTF-16" {
  for
    data in [
      b"{\"locals\":[{\"shape\":{\"kind\":\"stored\",\"name\":\"a\xff\"}}]}",
      b"\xef\xbb\xbf\xff",
      @utf16.encode("{}"),
      @utf16.encode("{}", endianness=Big),
      @utf16.encode("{}", bom=true) + b"\x00",
      b"\xfe\xff\xd8\x00",
    ] {
    let result = Ok(parse_recipe(data)) catch { e => Err(e) }
    assert_true(result is Err(@dng.InvalidOption(_)))
  }
}

///|
test "studio recipes must contain one complete unambiguous edit" {
  let edits = { ..@edit.Edits::new(), exposure: 0.8, }
  let payload = edits.to_json().stringify()
  let recipe =
    $|{"version":1,"edits":\{payload},"format":"jpg","quality":92,
    $| "bits":8,"edge":1600,"sampling":{"width":1006,"height":746,"touch":false}}
  assert_eq(parse_edits(@utf8.encode(recipe)), edits)
  let (controls, sampling) = parse_recipe(@utf8.encode(recipe))
  assert_eq(controls, edits)
  assert_eq(sampling.width, 1006.0)
  assert_eq(sampling.height, 746.0)
  assert_false(sampling.touch)
  let fallback = parse_recipe(@utf8.encode(payload)).1
  let expected = @edit.Sampling::default()
  assert_eq(fallback.width, expected.width)
  assert_eq(fallback.height, expected.height)
  assert_eq(fallback.touch, expected.touch)
  let view = @edit.Sampling::{ width: 1006.0, height: 746.0, touch: false, }
  assert_true(decode_recipe(@utf8.encode(recipe)) == (edits, Some(view)))
  for
    bad in [
      "{\"version\":2,\"edits\":\{payload}}",
      "{\"edits\":\{payload}}",
      "{\"version\":1,\"edits\":\{payload},\"exposure\":3}",
      "{\"version\":1,\"edits\":{\"exposure\":0.8}}",
      recipe.replace(old="1006", new="0"),
      recipe.replace(old="746", new="-1"),
      recipe.replace(old="\"touch\":false", new="\"other\":false"),
      recipe.replace(old="\"touch\":false", new="\"touch\":0"),
      "{\"exposure\":0.2,\"exposure\":1.5}",
      "{\"geometry\":{\"width\":0.2,\"width\":0.5}}",
    ] {
    let parsed = Ok(parse_edits(@utf8.encode(bad))) catch { e => Err(e) }
    assert_true(parsed is Err(@dng.InvalidOption(_)))
  }
}

///|
test "legacy DNG recipes remain readable and distinguish missing sampling from desktop defaults" {
  let edits = parse_edits(b"{\"exposure\":0.8}")
  let legacy = @base64.encode(@utf8.encode(edits.to_json().stringify()))
  let old = "<rdf:RDF xmlns:rdf=\"\{rdf_ns}\"><rdf:Description xmlns:m=\"\{recipe_ns}\" m:Edits=\"\{legacy}\"/></rdf:RDF>"
  let l = layout(16, 16, 1, 0, 0, Unsigned(16), Uncompressed)
  let file = test_camera(Monochrome).container(l)
  file.dirs[0].fields[700] = bytes(@utf8.encode(old))
  let enc = start(file, l, None)
  let source = enc.assemble(enc.push(small(256, i => i * 80)))
  assert_true(read_recipe(source) == Some((edits, None)))
  let copy = convert_verified(source)
  assert_true(read_recipe(copy) == Some((edits, None)))
  assert_eq(@dng.tag_bytes(copy, "ifd0", 700), @utf8.encode(old))
  let next = convert_verified(copy, edits~)
  assert_true(
    read_recipe(next) == Some((edits, Some(@edit.Sampling::default()))),
  )
  assert_eq(read_edits(next), Some(edits))
  assert_true(read_recipe(convert_verified(next, remove_edits=true)) is None)
}

///|
test "reject settings that the interactive parser would silently change" {
  for
    (text, path) in [
      ("{\"geometry\":{\"widht\":0.25}}", "geometry.widht"),
      ("{\"geometry\":{\"quarter_turns\":1.5}}", "geometry.quarter_turns"),
      ("{\"mixer\":[{\"hue\":250}]}", "mixer[0].hue"),
      ("{\"mixer\":[{},{},{},{},{},{},{},{},{}]}", "mixer"),
      ("{\"red_curve\":[[0,0],[0.001,0.2],[1,1]]}", "red_curve"),
      ("{\"locals\":[{\"shape\":{\"kind\":\"linear\"}}]}", "locals"),
      (
        "{\"locals\":[{\"shape\":{\"kind\":\"stored\",\"name\":\"Sky\"},\"exposur\":2}]}",
        "locals[0].exposur",
      ),
      (
        "{\"locals\":[{\"shape\":{\"kind\":\"brush\",\"strokes\":[{\"points\":[[1]]}]}}]}",
        "locals[0].shape.strokes[0].points",
      ),
    ] {
    let result = Ok(parse_edits(@utf8.encode(text))) catch { e => Err(e) }
    guard result is Err(@dng.InvalidOption(reason)) else {
      fail("accepted \{text}")
    }
    assert_true(reason.contains(path))
  }
}
