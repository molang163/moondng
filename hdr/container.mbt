// SPDX-License-Identifier: Apache-2.0
// This product includes Gain Map technology under license by Adobe.

///|
fn app(marker : Byte, payload : Bytes) -> Bytes {
  let out = @buffer.Buffer(capacity=payload.length() + 4)
  out.write_byte(0xff)
  out.write_byte(marker)
  out.write_uint16_be((payload.length() + 2).to_uint16())
  out.write_bytesview(payload)
  out.to_bytes()
}

///|
let srgb_icc : Bytes = app(
  0xe2,
  b"ICC_PROFILE\x00\x01\x01" +
  @color.colour_encoding_to_icc(@image.EnumColourEncoding::srgb(Perceptual)),
)

///|
fn xmp(description : String) -> Bytes {
  let packet =
    #|<x:xmpmeta xmlns:x="adobe:ns:meta/">
    #|<rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
    #|<rdf:Description rdf:about="" xmlns:hdrgm="http://ns.adobe.com/hdr-gain-map/1.0/" hdrgm:Version="1.0"
    $|\{description}
    #|</rdf:RDF>
    #|</x:xmpmeta>
  app(0xe1, b"http://ns.adobe.com/xap/1.0/\x00" + @utf8.encode(packet))
}

///|
fn container_xmp(size : Int32) -> Bytes {
  let description =
    #|xmlns:Container="http://ns.google.com/photos/1.0/container/"
    #|xmlns:Item="http://ns.google.com/photos/1.0/container/item/">
    #|<Container:Directory><rdf:Seq>
    #|<rdf:li rdf:parseType="Resource">
    #|<Container:Item Item:Semantic="Primary" Item:Mime="image/jpeg"/>
    #|</rdf:li>
    #|<rdf:li rdf:parseType="Resource">
    $|<Container:Item Item:Semantic="GainMap" Item:Mime="image/jpeg" Item:Length="\{size}"/>
    #|</rdf:li>
    #|</rdf:Seq></Container:Directory>
    #|</rdf:Description>
  xmp(description)
}

///|
fn gain_xmp(stops : Double) -> Bytes {
  let description =
    #|hdrgm:BaseRenditionIsHDR="False"
    $|hdrgm:GainMapMin="0" hdrgm:GainMapMax="\{stops}" hdrgm:Gamma="1"
    #|hdrgm:OffsetSDR="0" hdrgm:OffsetHDR="0"
    $|hdrgm:HDRCapacityMin="0" hdrgm:HDRCapacityMax="\{stops}"/>
  xmp(description)
}

///|
// The primary APP2 carries only minimum_version and writer_version.
// Use separate denominators, including for signed gain and offset fields.
let iso_version = b"urn:iso:std:iso:ts:21496:-1\x00\x00\x00\x00\x00"

///|
fn gain_iso(microstops : Int32) -> Bytes {
  let out = @buffer.Buffer()
  out.write_bytesview(iso_version)
  out.write_byte(0x40) // one set of parameters for all channels, base colour space
  fn fraction(n : Int32, d : Int32) -> Unit {
    out.write_int_be(n)
    out.write_int_be(d)
  }
  fraction(0, 1) // base headroom
  fraction(microstops, 1000000) // alternate headroom
  fraction(0, 1) // minimum gain
  fraction(microstops, 1000000) // maximum gain
  fraction(1, 1) // gamma
  fraction(0, 1) // base offset
  fraction(0, 1) // alternate offset
  app(0xe2, out.to_bytes())
}

///|
// CIPA DC-007. The TIFF header follows marker, length and "MPF\0".
// MPEntry starts at 8 + 2 + 3 * 12 + 4 bytes from that header.
fn mpf(pos : Int32, primary : Int32, secondary : Int32) -> Bytes {
  let out = @buffer.Buffer()
  out.write_bytesview(b"MPF\x00MM\x00\x2a\x00\x00\x00\x08\x00\x03")
  out.write_bytesview(b"\xb0\x00\x00\x07\x00\x00\x00\x040100")
  out.write_bytesview(b"\xb0\x01\x00\x04\x00\x00\x00\x01")
  out.write_int_be(2)
  out.write_bytesview(b"\xb0\x02\x00\x07\x00\x00\x00\x20")
  out.write_int_be(50)
  out.write_int_be(0)
  out.write_int_be(0x20030000) // representative baseline primary
  out.write_int_be(primary)
  out.write_int_be(0)
  out.write_int_be(0)
  out.write_int_be(0)
  out.write_int_be(secondary)
  out.write_int_be(primary - (pos + 8))
  out.write_int_be(0)
  app(0xe2, out.to_bytes())
}

///|
// Keep the encoder's JFIF or Exif segment first in each JPEG.
fn insert_metadata(jpeg : Bytes, data : Bytes) -> Bytes {
  let pos = 4 + ((jpeg[4].to_int() << 8) | jpeg[5].to_int())
  let out = @buffer.Buffer(capacity=jpeg.length() + data.length())
  out.write_bytesview(jpeg[:pos])
  out.write_bytesview(data)
  out.write_bytesview(jpeg[pos:])
  out.to_bytes()
}

///|
fn wrap(
  header : Bytes,
  scan_size : Int32,
  gray : Bytes,
  stops : Double,
) -> (Bytes, Bytes) {
  let microstops = (stops * 1000000.0 + 0.5).to_int()
  let secondary = insert_metadata(
    gray,
    gain_xmp(microstops.to_double() / 1000000.0) + gain_iso(microstops),
  )
  let metadata = container_xmp(secondary.length()) +
    srgb_icc +
    app(0xe2, iso_version)
  // ImageIO only finds MPF before the first DQT. JpegWriter puts it
  // directly after the initial JFIF or Exif segment.
  let first_end = 4 + ((header[4].to_int() << 8) | header[5].to_int())
  let pos = first_end + metadata.length()
  let size = header.length() + metadata.length() + 90 + scan_size
  (
    insert_metadata(header, metadata + mpf(pos, size, secondary.length())),
    secondary,
  )
}
