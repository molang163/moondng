// SPDX-License-Identifier: Apache-2.0

///|
/// A single growing staging buffer, owned by the module. The address can
/// change when reserving space, so JS reads it after each request.
let staging : Ref[FixedArray[Byte]] = Ref(FixedArray::make(65536, 0))

///|
#borrow(data)
extern "wasm" fn bytes_address(data : FixedArray[Byte]) -> Int32 =
  #|(func (param i32) (result i32) (local.get 0))

///|
#export_name("address")
pub fn address() -> Int32 {
  bytes_address(staging.val)
}

///|
#export_name("reserve")
pub fn reserve(bytes : Int32) -> Bool {
  guard bytes >= 0 else { return false }
  let old = staging.val
  if old.length() < bytes {
    let data = FixedArray::make(bytes.max(old.length() * 2), b'\x00')
    data.blit_from_bytes(0, old.unsafe_reinterpret_as_bytes(), 0, old.length())
    staging.val = data
  }
  true
}

///|
fn read_bytes(size : Int32) -> Bytes {
  // decode_block may overwrite the input as soon as the first tile is done.
  let copy = FixedArray::make(size, b'\x00')
  copy.blit_from_bytes(0, staging.val.unsafe_reinterpret_as_bytes(), 0, size)
  copy.unsafe_reinterpret_as_bytes()
}

///|
fn write_bytes(data : Bytes) -> Int32 {
  guard reserve(data.length()) else { return 0 }
  staging.val.blit_from_bytes(0, data, 0, data.length())
  data.length()
}

///|
/// The worker writes file slices straight into this array before asking
/// the engine to read them. No staging copy of the file is necessary.
#export_name("file")
pub fn file(size : Int32) -> Int32 {
  state.peeked = None
  state.file = FixedArray::make(size, 0)
  bytes_address(state.file)
}

///|
#borrow(data)
extern "wasm" fn floats_address(data : FixedArray[Float]) -> Int32 =
  #|(func (param i32) (result i32) (local.get 0))

///|
/// A complete tile is already contiguous. Keep it in state.tile until
/// the worker has copied the pixels and calls tile_end.
#export_name("tile_address")
pub fn tile_address(width : Int32, height : Int32) -> Int32 {
  guard state.tile is Some(tile) && width == tile.width && height == tile.height else {
    return 0
  }
  floats_address(tile.data)
}

///|
/// Write transferred pixels straight into the scene's own array.
#export_name("scene_address")
pub fn scene_address(
  slot : Int32,
  width : Int32,
  height : Int32,
  x : Double,
  y : Double,
  step : Double,
) -> Int32 {
  floats_address(scene_pixels(slot, width, height, x, y, step))
}
