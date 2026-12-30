// SPDX-License-Identifier: Apache-2.0

///|
// Test driver only. The codec itself has no file I/O.
async fn main {
  if @env.args()[1:] is ["decode", src, dest] {
    let data = @fs.read_binary(src)
    let image = @jxl.decode(data) catch {
      Unsupported(_) => {
        println("unsupported")
        return
      }
      e => raise e
    }
    let h = @jxl.read_header(data)
    guard h == image.header && !h.floating && h.orientation == 1 else {
      abort("unexpected JPEG XL header")
    }
    let pixels = @buffer.Buffer(capacity=image.samples.length() * 2)
    for v in image.samples {
      pixels.write_uint16_le(v)
    }
    @fs.write_binary(dest, pixels.to_bytes(), create_mode=CreateNew)
    println("\{h.width} \{h.height} \{h.channels} \{h.bit_depth}")
    return
  }
  guard @env.args()[1:] is [src, dest, w, h, c, bits, linear] else {
    abort(
      "usage: probe INPUT.u16le NEW.jxl WIDTH HEIGHT CHANNELS BITS LINEAR | decode INPUT.jxl NEW.u16le",
    )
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
