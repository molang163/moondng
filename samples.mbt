// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// Stored uint16 codes in raster order. Index, iterate or call length() on
/// all targets. JS uses compact byte storage for high-resolution RGB frames.
#cfg(not(target="js"))
pub type Samples = FixedArray[UInt16]

///|
#cfg(not(target="js"))
fn make_samples(n : Int32) -> Samples {
  FixedArray::make(n, 0)
}

///|
#cfg(not(target="js"))
fn stored_bytes(samples : Samples) -> Bytes {
  let out = @buffer.Buffer(capacity=samples.length() * 2)
  for sample in samples {
    out.write_uint16_le(sample)
  }
  out.to_bytes()
}

///|
/// Already little-endian. Copy once to keep the returned Bytes immutable.
#cfg(target="js")
fn stored_bytes(samples : Samples) -> Bytes {
  Bytes::from_array(samples.0[:])
}

///|
/// JS uses Uint8Array for bytes. An ordinary JS array of 3 x 50 MP can
/// exceed the engine's dense array limit even on hosts with enough RAM.
#cfg(target="js")
pub struct Samples(FixedArray[Byte])

///|
#cfg(target="js")
fn make_samples(n : Int32) -> Samples {
  Samples(FixedArray::make(n * 2, 0))
}

///|
#cfg(target="js")
pub fn Samples::length(self : Samples) -> Int32 {
  self.0.length() / 2
}

///|
#cfg(target="js")
#alias("_[_]")
pub fn Samples::at(self : Samples, i : Int32) -> UInt16 {
  let j = i * 2
  (self.0[j].to_int() | (self.0[j + 1].to_int() << 8)).to_uint16()
}

///|
#cfg(target="js")
#alias("_[_]=_")
pub fn Samples::set(self : Samples, i : Int32, v : UInt16) -> Unit {
  let j = i * 2
  self.0[j] = v.to_byte()
  self.0[j + 1] = (v.to_int() >> 8).to_byte()
}

///|
#cfg(target="js")
pub fn Samples::iter(self : Samples) -> Iter[UInt16] {
  let mut i = 0
  Iter(
    () => {
      if i >= self.length() {
        return None
      }
      i += 1
      Some(self[i - 1])
    },
    size_hint=self.length(),
  )
}

///|
#cfg(target="js")
pub fn Samples::fill(self : Samples, value : UInt16) -> Unit {
  for i in 0..<self.length() {
    self[i] = value
  }
}

///|
#cfg(target="js")
fn Samples::blit_to(
  self : Samples,
  dst : Samples,
  len~ : Int32,
  src_offset~ : Int32,
  dst_offset~ : Int32,
) -> Unit {
  self.0.blit_to(
    dst.0,
    len=len * 2,
    src_offset=src_offset * 2,
    dst_offset=dst_offset * 2,
  )
}

///|
/// JS only. Expose the backing Uint8Array without copying. Transfer its
/// buffer only when done using these samples in the sending worker.
#cfg(target="js")
pub fn Samples::as_le_bytes(self : Samples) -> FixedArray[Byte] {
  self.0
}

///|
/// JS only. Adopt an even-length little-endian Uint8Array without copying.
/// On other targets U16 accepts a FixedArray[UInt16] directly.
#cfg(target="js")
pub fn Samples::from_le_bytes(
  bytes : FixedArray[Byte],
) -> Samples raise DngError {
  guard bytes.length() % 2 == 0 else {
    raise InvalidOption("odd byte count for uint16 samples")
  }
  Samples(bytes)
}
