// SPDX-License-Identifier: Apache-2.0

///|
// Both backends exchange bytes at offsets from address(). On Wasm GC the
// base is zero. On Wasm it points at the current MoonBit staging array.

///|
extern "wasm" fn raw_load_byte(at : Int32) -> Int32 =
  #|(func (param i32) (result i32) (i32.load8_u (local.get 0)))

///|
fn load_byte(at : Int32) -> Int32 {
  raw_load_byte(address() + at)
}

///|
extern "wasm" fn raw_store_byte(at : Int32, value : Int32) =
  #|(func (param i32 i32) (i32.store8 (local.get 0) (local.get 1)))

///|
fn store_byte(at : Int32, value : Int32) -> Unit {
  raw_store_byte(address() + at, value)
}

///|
extern "wasm" fn raw_store_word(at : Int32, value : Int32) =
  #|(func (param i32 i32) (i32.store (local.get 0) (local.get 1)))

///|
fn store_word(at : Int32, value : Int32) -> Unit {
  raw_store_word(address() + at, value)
}

///|
extern "wasm" fn raw_load_word(at : Int32) -> Int32 =
  #|(func (param i32) (result i32) (i32.load (local.get 0)))

///|
fn load_word(at : Int32) -> Int32 {
  raw_load_word(address() + at)
}

///|
extern "wasm" fn raw_store_short(at : Int32, value : Int32) =
  #|(func (param i32 i32) (i32.store16 (local.get 0) (local.get 1)))

///|
fn store_short(at : Int32, value : Int32) -> Unit {
  raw_store_short(address() + at, value)
}

///|
extern "wasm" fn raw_load_short(at : Int32) -> Int32 =
  #|(func (param i32) (result i32) (i32.load16_u (local.get 0)))

///|
fn load_short(at : Int32) -> Int32 {
  raw_load_short(address() + at)
}

///|
extern "wasm" fn raw_load_float(at : Int32) -> Float =
  #|(func (param i32) (result f32) (f32.load (local.get 0)))

///|
fn load_float(at : Int32) -> Float {
  raw_load_float(address() + at)
}

///|
extern "wasm" fn raw_store_float(at : Int32, value : Float) =
  #|(func (param i32 f32) (f32.store (local.get 0) (local.get 1)))

///|
fn store_float(at : Int32, value : Float) -> Unit {
  raw_store_float(address() + at, value)
}
