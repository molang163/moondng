// SPDX-License-Identifier: Apache-2.0

///|
// Test driver only. The codec itself has no file I/O.
async fn main {
  guard @env.args()[1:] is [src, dest, w, h, c, bits, linear] else {
    abort("usage: probe INPUT.u16le NEW.jxl WIDTH HEIGHT CHANNELS BITS LINEAR")
  }
  let input = @fs.read_binary(src)
  guard input.length() % 2 == 0 else { abort("incomplete sample") }
  let words = FixedArray::makei(input.length() / 2, i => {
    input[i * 2].to_uint16() | (input[i * 2 + 1].to_uint16() << 8)
  })
  let data = @jxl.encode(
    words,
    width=@string.parse_int(w),
    height=@string.parse_int(h),
    channels=@string.parse_int(c),
    bits=@string.parse_int(bits),
    linear=linear == "1",
  )
  @fs.write_binary(dest, data, create_mode=CreateNew)
}
