// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
test "TIFF views distinguish fields, links and borrowed physical ranges" {
  for be in [true, false] {
    let source = container_fixture(be~, root_extra={
      50740: (7, [8, 2, 7, 6, 9]),
    })
    let list = tiff_directories(source)
    assert_eq(list[0].offset, 8)
    guard list[0].fields[330] is Directories(_, offsets) else {
      fail("SubIFDs")
    }
    assert_eq(offsets, [0, 192])
    guard list[0].fields[50740] is Field(7, 5, bytes) else {
      fail("DNGPrivateData")
    }
    assert_eq(bytes.to_owned(), b"\x08\x02\x07\x06\x09")
    guard list[1].fields[273] is Payloads(blocks) else { fail("strips") }
    assert_eq(blocks.map(b => b.start_offset()), [664, 640])
    assert_eq(blocks.map(b => b.length()), [36, 24])
  }
}
