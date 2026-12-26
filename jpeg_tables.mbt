// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// Adobe Photoshop TIFF Technical Notes, JPEG compression, pp. 7–8.
// Preserve only the table definitions, never the restart interval or APP
// color hints. Each independently encoded block gets its own slot arrays.
priv struct JpegTables {
  dc : FixedArray[JpegHuffman?]
  ac : FixedArray[JpegHuffman?]
  quant : FixedArray[FixedArray[Int32]?]
  has_dri : Bool
}

///|
fn Ifd::jpeg_tables(
  self : Ifd,
  lossless : Bool,
  cfa_dct~ : Bool = false,
) -> JpegTables? raise DngError {
  guard self.entries.contains(347) else { return None }
  let (_, size, start) = self.field(347, [7])
  Some(read_jpeg_tables(self.file.data[start:start + size], lossless, cfa_dct~))
}

///|
fn read_jpeg_tables(
  data : BytesView,
  lossless : Bool,
  cfa_dct~ : Bool = false,
) -> JpegTables raise DngError {
  guard data.has_prefix(b"\xff\xd8") && data.has_suffix(b"\xff\xd9") else {
    raise Invalid("expected SOI and EOI in JPEGTables")
  }
  let jpeg = JpegReader::new(data, 1, 0, if cfa_dct { 12 } else { 8 }, None)
  let ac = FixedArray::make(4, None)
  let quant = FixedArray::make(4, None)
  let mut has_dri = false
  while true {
    match jpeg.marker() {
      0xd9 => {
        guard jpeg.pos == data.length() else {
          raise Invalid("extra bytes after JPEGTables EOI")
        }
        break
      }
      0xc4 =>
        jpeg.huffman(jpeg.segment(), ac?=if lossless { None } else { Some(ac) })
      0xdb => jpeg.quantizers(jpeg.segment(), quant)
      0xdd => {
        jpeg.interval()
        has_dri = true
      }
      0xcc | 0xe0..<=0xef | 0xfe => ignore(jpeg.segment())
      _ => raise Invalid("unexpected marker in JPEGTables")
    }
  }
  { dc: jpeg.tables, ac, quant, has_dri, }
}
