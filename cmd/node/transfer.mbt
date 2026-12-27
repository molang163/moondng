// SPDX-License-Identifier: Apache-2.0

///|
// Only the Wasm GC target needs a copy between linear memory and GC arrays.
extern "wasm" fn load_byte(at : Int32) -> Int32 =
  #|(func (param i32) (result i32) (i32.load8_u (local.get 0)))

///|
extern "wasm" fn store_byte(at : Int32, value : Int32) =
  #|(func (param i32 i32) (i32.store8 (local.get 0) (local.get 1)))

///|
extern "wasm" fn memory_size() -> Int32 =
  #|(func (result i32) (memory.size))

///|
extern "wasm" fn memory_grow(pages : Int32) -> Int32 =
  #|(func (param i32) (result i32) (memory.grow (local.get 0)))

///|
/// UTF-8 argv with NUL separators, followed immediately by the DNG.
/// The file or UTF-8 error message replaces the input at address zero.
#export_name("develop")
pub fn develop(count : Int32, size : Int32) -> Int32 {
  let command = Bytes::makei(count, i => load_byte(i).to_byte())
  let args = @utf8.decode_lossy(command)
    .split("\u0000")
    .map(s => s.to_owned())
    .to_array()
  let input = Bytes::makei(size, i => load_byte(count + i).to_byte())
  let bytes = encode(args[:], input)
  let pages = (bytes.length().reinterpret_as_uint() + 65535) / 65536
  let missing = pages.reinterpret_as_int() - memory_size()
  guard missing <= 0 || memory_grow(missing) >= 0 else { return -1 }
  for i, v in bytes {
    store_byte(i, v.to_int())
  }
  bytes.length()
}
