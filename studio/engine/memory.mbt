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
extern "wasm" fn load_byte(at : Int32) -> Int32 =
  #|(func (param i32) (result i32) (i32.load8_u (local.get 0)))

///|
extern "wasm" fn store_byte(at : Int32, value : Int32) =
  #|(func (param i32 i32) (i32.store8 (local.get 0) (local.get 1)))

///|
extern "wasm" fn store_word(at : Int32, value : Int32) =
  #|(func (param i32 i32) (i32.store (local.get 0) (local.get 1)))

///|
extern "wasm" fn load_word(at : Int32) -> Int32 =
  #|(func (param i32) (result i32) (i32.load (local.get 0)))

///|
extern "wasm" fn store_short(at : Int32, value : Int32) =
  #|(func (param i32 i32) (i32.store16 (local.get 0) (local.get 1)))

///|
extern "wasm" fn load_short(at : Int32) -> Int32 =
  #|(func (param i32) (result i32) (i32.load16_u (local.get 0)))

///|
extern "wasm" fn load_float(at : Int32) -> Float =
  #|(func (param i32) (result f32) (f32.load (local.get 0)))

///|
extern "wasm" fn store_float(at : Int32, value : Float) =
  #|(func (param i32 f32) (f32.store (local.get 0) (local.get 1)))

///|
/// Make room for `bytes` bytes. Returns false if the host refuses.
#export_name("reserve")
pub fn reserve(bytes : Int32) -> Bool {
  // The size may exceed 2^31, so count pages as unsigned.
  let pages = (bytes.reinterpret_as_uint() + 65535) / 65536
  let missing = pages.reinterpret_as_int() - memory_size()
  missing <= 0 || memory_grow(missing) >= 0
}
