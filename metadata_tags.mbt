// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// A TIFF field identified by directory and tag number. `count` gives the
/// number of elements of `field_type`, and `tag_bytes` preserves file byte order.
///
/// ```mbt check
/// test {
///   let tags = @moondng.list_tags(example_dng())
///   let version = tags.filter(t => t.directory == "ifd0" && t.tag == 50706)
///   assert_eq(version[0].count, 4UL)
/// }
/// ```
#derive(Debug, ToJson)
pub struct TagInfo {
  directory : String
  tag : Int32
  field_type : Int32
  count : UInt64
}

///|
// Keep camera metadata links separate from the TIFF image graph. An
// Exif or manufacturer IFD must never compete with a sensor or preview.
priv struct TagIndex {
  root : Ifd
  raw : Ifd
  other : Array[Ifd]
  dirs : Map[String, Ifd]
}

///|
fn TagIndex::new(
  root : Ifd,
  raw : Ifd,
  other : Array[Ifd],
) -> TagIndex raise DngError {
  let dirs = { "ifd0": root }
  if raw.position != root.position {
    dirs["raw"] = raw
  }
  let mut index = 0
  for dir in other {
    if image_role(dir.subfile_type()) is Some(_) {
      if dir.position != root.position {
        dirs["aux-\{index}"] = dir
      }
      index += 1
    }
  }
  { root, raw, other, dirs, }
}

///|
fn directory_pointer(tag : Int32, kind : Int32) -> Bool {
  match tag {
    330 | 50933 => false // SubIFDs and extended camera profiles have separate parsers.
    34665 | 34853 | 40965 | 33424 => true
    _ => kind == 13 || kind == 18
  }
}

///|
// Exif subdirectories use named pointers. Do not interpret a nonzero
// trailer as a directory chain (ASUS #2915 stores Make there).
fn exif_directory(name : String) -> Bool {
  name is ("exif" | "gps" | "interop")
}

///|
fn TagIndex::links(
  self : TagIndex,
  parent : String,
  queue : Array[(String, UInt64)],
  nested~ : Bool = false,
) -> Unit raise DngError {
  let dir = self.dirs[parent]
  fn schedule(name : String, pos : UInt64) -> Unit raise DngError {
    guard pos != 0 else { raise Invalid("null \{name} directory pointer") }
    guard queue.length() < 64 else {
      raise Unsupported("too many metadata IFDs")
    }
    guard !self.dirs
      .values()
      .any(d => d.position.reinterpret_as_uint64() == pos) &&
      !queue.any(entry => entry.1 == pos || entry.0 == name) else {
      raise Invalid("repeated or cyclic metadata IFD")
    }
    queue.push((name, pos))
  }
  if nested && !exif_directory(parent) && dir.next != 0 {
    let next = if dir.big {
      dir.file.uint64(dir.end - 8)
    } else {
      dir.next.reinterpret_as_uint().to_uint64()
    }
    schedule("\{parent}.next", next)
  }
  for tag, at in dir.entries {
    let kind = dir.file.short(at + 2)
    if !directory_pointer(tag, kind) {
      continue
    }
    let name = match (parent, tag) {
      ("ifd0", 34665) => Some("exif")
      ("ifd0", 34853) => Some("gps")
      ("exif", 40965) | ("ifd0", 40965) => Some("interop")
      _ => None
    }
    let pointers = dir.addresses(tag, 64)
    if name is Some(key) {
      guard pointers.length() == 1 else {
        raise Invalid("invalid \{key} IFD count")
      }
      schedule(key, pointers[0])
    } else {
      for i, pos in pointers {
        if pos != 0 {
          schedule("\{parent}.\{tag}.\{i}", pos)
        }
      }
    }
  }
}

///|
fn TagIndex::start(self : TagIndex) -> Array[(String, UInt64)] raise DngError {
  let queue = []
  for name, _ in self.dirs {
    self.links(name, queue)
  }
  // Some files (Blackmagic #4354) also link the Exif IFD through the
  // main TIFF chain. Give explicit metadata links precedence. Only the
  // remaining private directories need names outside the image indices.
  let mut unclassified = 0
  for dir in self.other {
    if self.dirs.values().any(d => d.position == dir.position) ||
      queue.any(entry => entry.1 == dir.position.reinterpret_as_uint64()) {
      continue
    }
    let name = "ifd-\{unclassified}"
    self.dirs[name] = dir
    self.links(name, queue)
    unclassified += 1
  }
  queue
}

///|
fn TagIndex::add(
  self : TagIndex,
  name : String,
  dir : Ifd,
  queue : Array[(String, UInt64)],
) -> Unit raise DngError {
  self.dirs[name] = dir
  self.links(name, queue, nested=true)
}

///|
fn TagIndex::open(
  data : Bytes,
  keep_other_raw~ : Bool = false,
) -> (TagIndex, Array[(Int32, Int32)]) raise DngError {
  let other = []
  let (root, raw, reserved) = raw_ifds(data, other~, keep_other_raw~)
  let index = TagIndex::new(root, raw, other)
  let queue = index.start()
  for i = 0; i < queue.length(); i = i + 1 {
    let (name, pos) = queue[i]
    guard pos < data.length().to_uint64() else {
      raise Invalid("metadata IFD outside file")
    }
    let dir = root.file.directory(pos.to_int(), root.big)
    dir.reserve_metadata(reserved)
    index.add(name, dir, queue)
  }
  (index, reserved)
}

///|
fn TagIndex::list(self : TagIndex) -> Array[TagInfo] {
  let fields = []
  for name, dir in self.dirs {
    for tag, at in dir.stored {
      fields.push(TagInfo::{
        directory: name,
        tag,
        field_type: dir.file.short(at + 2),
        count: dir.entry_count(at),
      })
    }
  }
  fields
}

///|
fn TagIndex::lookup(
  self : TagIndex,
  name : String,
  tag : Int32,
) -> (Ifd, Int32) raise DngError {
  let dir = if name == "raw" { Some(self.raw) } else { self.dirs.get(name) }
  guard dir is Some(d) && d.stored.get(tag) is Some(at) else {
    raise InvalidOption("no tag \{tag} in \{name}")
  }
  (d, at)
}

///|
/// List TIFF fields once per directory, including nested Exif, GPS,
/// interoperability and private directories. Malformed directory links raise
/// `Invalid`, and unsupported layouts or excessive nesting raise `Unsupported`.
///
/// ```mbt check
/// test {
///   let tags = @moondng.list_tags(example_dng())
///   let widths = tags.filter(t => t.tag == 256) // ImageWidth
///   assert_eq(widths.length(), 2) // Main image and preview
/// }
/// ```
pub fn list_tags(data : Bytes) -> Array[TagInfo] raise DngError {
  let (index, _) = TagIndex::open(data)
  index.list()
}

///|
/// Read a TIFF value in file byte order without the entry or alignment padding.
/// Use a directory from `list_tags` or `"raw"` for the main image, even in IFD0.
///
/// A missing tag or directory raises `InvalidOption`, malformed data raises
/// `Invalid`, and unsupported layouts or field types raise `Unsupported`.
///
/// ```mbt check
/// test {
///   let version = @moondng.tag_bytes(example_dng(), "ifd0", 50706)
///   assert_eq(version[0], b'\x01')
/// }
/// ```
pub fn tag_bytes(
  data : Bytes,
  directory : String,
  tag : Int32,
) -> Bytes raise DngError {
  let (index, _) = TagIndex::open(data)
  let (dir, at) = index.lookup(directory, tag)
  let kind = dir.file.short(at + 2)
  guard tiff_type_size(kind, dir.big) > 0 else {
    raise Unsupported("unknown TIFF field type")
  }
  if dir.entry_count(at) == 0 {
    return b""
  }
  guard dir.payload(at, kind) is Some((_, pos, length)) else {
    raise Invalid("tag \{tag} outside file")
  }
  data[pos:pos + length].to_owned()
}
