// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
fn main {
  // A TIFF header followed by two LONG fields, width 640 and height 480.
  let data = b"II\x2a\x00\x08\x00\x00\x00\x02\x00" +
    b"\x00\x01\x04\x00\x01\x00\x00\x00\x80\x02\x00\x00" +
    b"\x01\x01\x04\x00\x01\x00\x00\x00\xe0\x01\x00\x00" +
    b"\x00\x00\x00\x00"
  for f in @dng.tiff_fields(data) {
    println("\{f.directory} tag=\{f.tag} type=\{f.field_type} count=\{f.count}")
  }
}
