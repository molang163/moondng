// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// One IPTC IIM DataSet with its payload size in bytes. Repeated values
/// keep their file order, and `tag_bytes` gives access to the original packet
/// when `text` is absent.
///
/// ```mbt check
/// test {
///   let item = @moondng.parse_iptc(b"\x1c\x02\x19\x00\x03sky")[0]
///   assert_eq((item.record, item.dataset, item.size), (2, 25, 3))
/// }
/// ```
#derive(Debug, ToJson)
pub struct IptcDataset {
  record : Int32
  dataset : Int32
  size : Int32
  text : String?
}

///|
/// Read the IIM stream from TIFF tag 33723 using big-endian lengths.
/// Application records expose ASCII and explicitly declared UTF-8 text.
///
/// Malformed records raise `Invalid`. Packets over 16 MiB or streams with
/// more than 65,536 DataSets raise `Unsupported`.
///
/// ```mbt check
/// test {
///   let items = @moondng.parse_iptc(b"\x1c\x02\x19\x00\x03sky")
///   assert_eq(items[0].text, Some("sky"))
/// }
/// ```
pub fn parse_iptc(packet : BytesView) -> Array[IptcDataset] raise DngError {
  guard packet.length() <= 16_777_216 else {
    raise Unsupported("IPTC exceeds 16 MiB")
  }
  let mut rest = packet
  let mut utf8 = false
  let items = []
  while !rest.is_empty() {
    // A TIFF LONG array can end with up to three alignment bytes.
    if rest.length() <= 3 && rest.iter().all(v => v == 0) && !items.is_empty() {
      break
    }
    guard rest.length() >= 5 && rest[0] == 0x1c else {
      raise Invalid("invalid IPTC DataSet header")
    }
    guard items.length() < 65536 else {
      raise Unsupported("too many IPTC DataSets")
    }
    let record = rest[1].to_int()
    let dataset = rest[2].to_int()
    let length = rest[3].to_int() * 256 + rest[4].to_int()
    rest = rest[5:]
    let size = if length < 32768 {
      length
    } else {
      let n = length - 32768
      guard n >= 1 && n <= 4 && rest.length() >= n else {
        raise Invalid("invalid extended IPTC length")
      }
      let mut value = 0
      for i in 0..<n {
        value = (value << 8) | rest[i].to_int()
      }
      rest = rest[n:]
      value
    }
    guard size >= 0 && size <= rest.length() else {
      raise Invalid("truncated IPTC DataSet")
    }
    let data = rest[:size]
    rest = rest[size:]
    if record == 1 && dataset == 90 {
      utf8 = data == b"\x1b%G"
    }
    let text = if record == 2 &&
      dataset != 0 &&
      data
      .iter()
      .all(b => (b >= 32 || b == 9 || b == 10 || b == 13) && (utf8 || b < 128)) {
      Some(@utf8.decode(data)) catch {
        _ => None
      }
    } else {
      None
    }
    items.push(IptcDataset::{ record, dataset, size, text, })
  }
  items
}

///|
fn Ifd::iptc(self : Ifd) -> Array[IptcDataset] raise DngError {
  guard self.nonempty(33723) else { return [] }
  let (kind, n, pos) = self.field(33723, [1, 4, 7])
  let size = if kind == 4 { n * 4 } else { n }
  let bytes = self.file.data[pos:pos + size]
  // Some TIFF writers byte-swap LONGs along with the directory. Only
  // compensate when the first marker is at the opposite end of the word.
  if kind == 4 && bytes[0] != 0x1c && bytes[3] == 0x1c {
    guard size <= 16_777_216 else { raise Unsupported("IPTC exceeds 16 MiB") }
    return parse_iptc(Bytes::makei(size, i => bytes[i ^ 3]))
  }
  parse_iptc(bytes)
}
