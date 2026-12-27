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
