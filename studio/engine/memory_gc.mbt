// SPDX-License-Identifier: Apache-2.0

///|
// A block of linear memory carries bulk data between JavaScript, which can
// copy into it at full speed, and the garbage-collected arrays of the
// engine. It starts at address zero and only grows.

///|
extern "wasm" fn memory_size() -> Int32 =
  #|(func (result i32) (memory.size))

///|
extern "wasm" fn memory_grow(pages : Int32) -> Int32 =
  #|(func (param i32) (result i32) (memory.grow (local.get 0)))

///|
/// Make room for `bytes` bytes. Returns false if the host refuses.
#export_name("reserve")
pub fn reserve(bytes : Int32) -> Bool {
  // The size may exceed 2^31, so count pages as unsigned.
  let pages = (bytes.reinterpret_as_uint() + 65535) / 65536
  let missing = pages.reinterpret_as_int() - memory_size()
  missing <= 0 || memory_grow(missing) >= 0
}

///|
#export_name("address")
pub fn address() -> Int32 {
  0
}

///|
fn read_bytes(size : Int32) -> Bytes {
  Bytes::makei(size, i => load_byte(i).to_byte())
}

///|
/// Put bytes at the start of memory and return their number.
fn write_bytes(data : Bytes) -> Int32 {
  guard reserve(data.length()) else { return 0 }
  for i, b in data {
    store_byte(i, b.to_int())
  }
  data.length()
}

///|
/// Make room for a file of `size` bytes.
#export_name("file")
pub fn file(size : Int32) -> Int32 {
  state.peeked = None
  state.file = FixedArray::make(size, 0)
  0
}

///|
/// Take the next `length` bytes of the file from the start of memory.
#export_name("file_part")
pub fn file_part(at : Int32, length : Int32) -> Unit {
  let data = state.file
  for i in 0..<length {
    data[at + i] = load_byte(i).to_byte()
  }
}

///|
/// A Wasm-GC array is not addressable from JavaScript.
#export_name("scene")
pub fn scene(
  slot : Int32,
  width : Int32,
  height : Int32,
  x : Double,
  y : Double,
  step : Double,
) -> Unit {
  let data = scene_pixels(slot, width, height, x, y, step)
  for i in 0..<data.length() {
    data[i] = load_float(i * 4)
  }
}
