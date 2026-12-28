// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// A TIFF value, or the objects referenced by an offset field. Field
/// contains the TIFF type, element count and unmodified file-order bytes.
/// Directories retain their TIFF type and identify members of the same list.
/// Payloads are views into the source, including any stored tile padding.
pub(all) enum TiffValue {
  Field(Int32, Int32, BytesView)
  Directories(Int32, Array[Int32])
  Payloads(Array[BytesView])
}

///|
/// One TIFF directory with its outgoing references resolved. The first
/// entry from tiff_directories is IFD0. Zero denotes a null link.
pub struct TiffDirectory {
  name : String
  offset : Int32
  next : Int32
  fields : Map[Int32, TiffValue]
}

///|
// Samsung stores one NV21 strip. The original reports the size of RGB
// triples, so require the exact half-size payload at EOF. A repacked DNG
// can store the same strip elsewhere with its correct byte count.
fn Ifd::packed_preview(
  self : Ifd,
  available : UInt64,
  reported : UInt64,
) -> Int32 raise DngError {
  guard reported > 0 &&
    self.scalar(254, default=0) == 1 &&
    self.scalar(262) == 6 &&
    self.scalar(259) == 1 &&
    self.scalar(277) == 3 &&
    self.scalar(284, default=1) == 1 &&
    (!self.entries.contains(530) || self.ints(530, 2) == [2, 2]) else {
    return 0
  }
  let width = self.scalar(256)
  let height = self.scalar(257)
  guard width > 0 &&
    height > 0 &&
    width % 2 == 0 &&
    height % 2 == 0 &&
    self.scalar(278) == height else {
    return 0
  }
  let actual = width.to_uint64() * height.to_uint64() / 2 * 3
  guard actual <= 0x7fff_ffffUL &&
    (
      (reported == actual && available >= actual) ||
      (reported == actual * 2 && available == actual)
    ) else {
    return 0
  }
  let types = if self.big { [4, 16] } else { [4] }
  ignore(self.field(273, types, count=1))
  ignore(self.field(279, types, count=1))
  let (_, n, _) = self.field(258, [3])
  guard n is (1 | 3) && self.ints(258, n) is ([4, 2, 0] | [12]) else {
    return 0
  }
  actual.to_int()
}

///|
fn Ifd::referenced_data(
  self : Ifd,
  offsets : Int32,
  sizes : Int32,
  n : Int32,
) -> TiffValue raise DngError {
  guard n <= 1_000_000 else { raise Unsupported("too many TIFF blocks") }
  let types = if self.big { [3, 4, 16] } else { [3, 4] }
  let starts = self.ints(offsets, n, types~)
  let counts = self.ints(sizes, n, types~)
  let data = self.file.data
  let parts = []
  for i, start in starts {
    guard start <= data.length() - counts[i] else {
      if offsets == 273 &&
        n == 1 &&
        start >= 8 &&
        start <= data.length() &&
        self.packed_preview(
          (data.length() - start).to_uint64(),
          counts[i].to_uint64(),
        ) >
        0 {
        return Payloads([data[start:]])
      }
      raise Invalid("TIFF payload outside file for tag \{offsets}")
    }
    parts.push(data[start:start + counts[i]])
  }
  Payloads(parts)
}

///|
fn Ifd::view_fields(self : Ifd) -> Map[Int32, TiffValue] raise DngError {
  let fields = Map([])
  for tag, at in self.stored {
    let kind = self.file.short(at + 2)
    if self.entry_count(at) == 0 {
      fields[tag] = TiffValue::Field(kind, 0, b""[:])
      continue
    }
    guard self.payload(at, kind) is Some((n, pos, len)) else {
      raise Unsupported("cannot preserve TIFF type \{kind} in tag \{tag}")
    }
    let data = self.file.data
    fields[tag] = match tag {
      273 if self.entries.contains(279) => self.referenced_data(tag, 279, n)
      324 if self.entries.contains(325) => self.referenced_data(tag, 325, n)
      513 if self.entries.contains(514) => self.referenced_data(tag, 514, n)
      52541 => self.referenced_data(tag, 52542, n)
      50933 => {
        // A CR profile has its own relative address space. Keep its header,
        // directory, embedded tables, and the gaps between them together.
        let profiles = []
        for base in self.profile_offsets([]) {
          let ranges = []
          ignore(extra_profile(data, base, ranges))
          let mut end = base.to_int()
          for range in ranges {
            end = end.max(range.1)
          }
          profiles.push(data[base.to_int():end])
        }
        guard profiles.length() == n else {
          raise Invalid("unresolved camera profile offset")
        }
        Payloads(profiles)
      }
      _ if tag == 330 || directory_pointer(tag, kind) => {
        guard n <= 64 else { raise Unsupported("too many IFD pointers") }
        Directories(kind, self.ints(tag, n, types=[4, 13, 16, 18]))
      }
      _ => Field(kind, n, data[pos:pos + len])
    }
  }
  fields
}

///|
/// Resolve the TIFF graph for a container rewrite without decoding images.
/// Referenced bytes are borrowed. DNG private data and MakerNotes stay
/// opaque. Unknown field types cannot be relocated safely.
pub fn tiff_directories(data : Bytes) -> Array[TiffDirectory] raise DngError {
  let (index, _) = TagIndex::open(data, keep_other_raw=true)
  let dirs = []
  for name, dir in index.dirs {
    let next = if dir.next_in_value || exif_directory(name) {
      0
    } else {
      dir.next
    }
    dirs.push(TiffDirectory::{
      name,
      offset: dir.offset,
      next,
      fields: dir.view_fields(),
    })
  }
  dirs
}
