// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
fn Directory::clear_preview(dir : Directory) -> Unit {
  for
    tag in [
      254, 256, 257, 258, 259, 262, 266, 273, 277, 278, 279, 284, 301, 317, 318,
      319, 320, 322, 323, 324, 325, 338, 339, 347, 513, 514, 529, 530, 531, 532,
      34675, 50966, 50967, 50968, 50969, 50970, 50971, 51112, 52553, 52554, 52555,
    ] {
    dir.fields.remove(tag)
  }
}

///|
// A replacement has no valid rendered preview. Put the main sensor in
// IFD0 and keep only metadata directories reachable from that new root.
fn replacement(
  root : Directory,
  raw : Directory,
  source : Array[Directory],
  le : Bool,
  movable_notes : Bool,
) -> Container {
  let fields = root.fields
  if root.id != raw.id {
    root.clear_preview()
    // CFA, calibration, crop and opcodes belong to the image they describe.
    // Never fill a missing RAW tag from the old preview's directory.
    for
      tag in [
        33421, 33422, 50710, 50711, 50712, 50713, 50714, 50715, 50716, 50717, 50718,
        50719, 50720, 50733, 50737, 50738, 50780, 50829, 50830, 50935, 51008, 51009,
        51022, 51125,
      ] {
      fields.remove(tag)
    }
    for tag, value in raw.fields {
      // Prefer IFD0 for orientation, XMP, Exif/GPS/Interop links and
      // UniqueCameraModel, which identifies the reference on reimport.
      if !(tag is (274 | 700 | 34665 | 34853 | 40965 | 50708)) ||
        !fields.contains(tag) {
        fields[tag] = value
      }
    }
  }
  for
    tag in [
      330, 50713, 50714, 50715, 50716, 50717, 50781, 50972, 51111, 51177, 51178,
      51179, 51180, 51181, 52545, 52550,
    ] {
    fields.remove(tag)
  }
  fields.remove(50712)
  fields.remove(50935)
  fields.remove(51041)
  fields.remove(52548)
  let main = Directory::{ id: root.id, next: 0, fields, }
  let dirs = [main]
  let seen = Map([])
  seen[root.id] = true
  for i = 0; i < dirs.length(); i = i + 1 {
    let ptrs = [dirs[i].next]
    for _, entry in dirs[i].fields {
      if entry is Directories(_, ids) {
        ptrs.append(ids)
      }
    }
    for ptr in ptrs {
      if ptr == 0 || seen.contains(ptr) {
        continue
      }
      for dir in source {
        if dir.id == ptr {
          seen[ptr] = true
          dirs.push(dir)
          break
        }
      }
    }
  }
  { dirs, raw: main, le, mask: None, movable_notes, }
}

///|
fn from_source(
  source : Bytes,
  m : @dng.Metadata,
  replace~ : Bool,
) -> Container raise @dng.DngError {
  let views = @dng.tiff_directories(source)
  let dirs = views.map(d => Directory::{
    id: d.offset,
    next: d.next,
    fields: d.fields,
  })
  for dir in dirs {
    // Count the actual bytes, including Samsung's packed YCbCr previews
    // that tiff_directories recovered from an overstated StripByteCounts.
    if dir.fields.get(273) is Some(Payloads([strip])) &&
      dir.fields.get(279) is Some(Field(4, 1, _)) {
      dir.fields[279] = longs(m.little_endian, [strip.length()])
    }
    // Some cameras leave a null SubIFD placeholder (FIMI X8SE). Readers
    // that follow it interpret the TIFF header as a second directory.
    if dir.fields.get(330) is Some(Directories(kind, links)) &&
      links.contains(0) {
      let present = links.filter(id => id != 0)
      if present.is_empty() {
        dir.fields.remove(330)
      } else {
        dir.fields[330] = Directories(kind, present)
      }
    }
  }
  for dir in dirs {
    if dir.id != m.ifd_offset {
      continue
    }
    // Ifd::lens has checked the primary RAW's big-endian opcode count,
    // each payload length and the exact end of the list. Some phones
    // store those same bytes as BYTE. Write the required UNDEFINED type
    // before a lossy encode prepends its inverse curve.
    if dir.fields.get(51009) is Some(Field(1, n, data)) {
      dir.fields[51009] = Field(7, n, data)
    }
    if replace {
      return replacement(
        dirs[0],
        dir,
        dirs,
        m.little_endian,
        m.capture.maker_note_safe,
      )
    }
    return {
      dirs,
      raw: dir,
      le: m.little_endian,
      mask: None,
      movable_notes: m.capture.maker_note_safe,
    }
  }
  raise @dng.Invalid("missing main TIFF directory")
}

///|
fn version_bytes(v : Int32) -> @dng.TiffValue {
  let out = @buffer.Buffer()
  out.write_int_be(v)
  bytes(out.to_bytes())
}

///|
fn version_number(text : String) -> Int32 {
  let mut result = 0
  for part in text.split(".") {
    let value = @string.parse_int(part) catch { _ => 0 }
    result = (result << 8) | value
  }
  result
}

///|
fn Container::storage(
  self : Container,
  l : Layout,
  meta : @dng.Metadata?,
  interleave~ : Bool,
  kept_original~ : Bool,
) -> Unit {
  let le = self.le
  let root = self.dirs[0].fields
  let raw = self.raw.fields
  // NewRawImageDigest is optional to older readers. Category 16 in SOF3
  // follows DNG 1.1. Preserve non-storage feature requirements, including
  // required opcodes, but remove floors imposed by the old compression.
  let mut backward = if interleave {
    0x01070100
  } else if l.compression == 52546 {
    0x01070000
  } else if l.float || l.compression is (8 | 34892) || self.mask is Some(_) {
    0x01040000
  } else {
    0x01010000
  }
  let mut version = 0x01040000
  if meta is Some(m) {
    if !root.contains(274) && !raw.contains(274) {
      root[274] = shorts(le, [m.orientation])
    }
    if !raw.contains(254) {
      raw[254] = longs(le, [0])
    }
    version = version.max(version_number(m.version))
    if kept_original {
      backward = backward.max(version_number(m.compatibility.backward_version))
    }
    for r in m.compatibility.requirements {
      if kept_original {
        backward = backward.max(version_number(r.version))
        continue
      }
      if r.feature.has_prefix("transparency (") && self.mask is None {
        continue
      }
      match r.feature {
        "JPEG XL"
        | "lossy JPEG"
        | "Deflate"
        | "floating-point samples"
        | "RowInterleaveFactor"
        | "ColumnInterleaveFactor"
        | "SubTileBlockSize" => ()
        _ => backward = backward.max(version_number(r.version))
      }
    }
    for profile in m.camera_profiles {
      if profile.profile_gain_version == 2 {
        version = version.max(0x01070000)
      } else if profile.profile_gain_version == 1 ||
        profile.illuminants.length() == 3 {
        version = version.max(0x01060000)
      }
    }
    for aux in m.auxiliary {
      if !root.contains(330) && self.dirs[0].next == 0 {
        break
      }
      if aux.compression == 52546 {
        version = version.max(0x01070000)
        if aux.role is Transparency {
          backward = backward.max(0x01070000)
        }
      }
      match aux.role {
        Semantic => version = version.max(0x01060000)
        Enhanced | Depth | ReducedDepth => version = version.max(0x01050000)
        _ => ()
      }
    }
    if !kept_original && l.storage_bits() != m.bits && !raw.contains(50717) {
      raw[50717] = longs(
        le,
        m.white_levels.map(x => x.to_uint().reinterpret_as_int()),
      )
    }
  }
  root[50706] = version_bytes(version.max(backward))
  root[50707] = version_bytes(backward)
  root.remove(50972)
  root[51111] = bytes(Bytes::make(16, 0))
  if kept_original {
    // Reuse the original geometry, precision and shared tables. prefix() will
    // replace the offsets and counts in either strip or tile form.
    return
  }
  for
    tag in [
      266, 273, 278, 279, 317, 322, 323, 324, 325, 339, 347, 50974, 50975, 52547,
      52553, 52554, 52555,
    ] {
    raw.remove(tag)
  }
  raw[258] = shorts(le, Array::make(l.planes, l.storage_bits()))
  raw[259] = shorts(le, [l.compression])
  raw[277] = shorts(le, [l.planes])
  raw[284] = shorts(le, [1])
  if l.compression == 52546 {
    raw[52553] = Field(11, 1, b"\x00\x00\x00\x00"[:]) // JXLDistance = 0.0
  }
  if l.float {
    raw[339] = shorts(le, Array::make(l.planes, 3))
  }
  if l.predictor != 1 {
    raw[317] = shorts(le, [l.predictor])
  }
  // Offset and byte count values are generated when the prefix is sealed.
  if l.compression == 1 {
    raw[273] = longs(le, [])
    raw[278] = longs(le, [l.th])
    raw[279] = longs(le, [])
  } else {
    raw[322] = longs(le, [l.tw])
    raw[323] = longs(le, [l.th])
    raw[324] = longs(le, [])
    raw[325] = longs(le, [])
  }
}
