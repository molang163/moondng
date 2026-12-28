// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// Exclusive bound for right-aligned samples in a wider JPEG or JPEG XL
// stream. The 1/32 allowance for 9–15 bits covers observed highlights
// (16785 at 14 bits). In an 8-bit Adobe stage 1 image, 256 wraps to black.
fn wide_sample_limit(bits : Int32) -> Int32 {
  let levels = 1 << bits
  if bits > 8 && bits < 16 {
    levels + (levels >> 5)
  } else {
    levels
  }
}

///|
/// Stored uint16 codes in raster order. Use indexing, iteration and
/// `length()` on every target. JavaScript uses compact byte storage.
///
/// ```mbt check
/// #cfg(not(target="js"))
/// test {
///   let samples : @moondng.Samples = [12, 34]
///   assert_eq(samples[1], 34)
/// }
/// ```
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
/// Compact uint16 samples in raster order on JavaScript. Each sample
/// occupies two little-endian bytes in a shared Uint8Array.
///
/// ```mbt check
/// #cfg(target="js")
/// test {
///   let samples = @moondng.Samples::from_le_bytes([1, 2])
///   assert_eq(samples[0], 513)
/// }
/// ```
#cfg(target="js")
pub struct Samples(FixedArray[Byte])

///|
#cfg(target="js")
fn make_samples(n : Int32) -> Samples {
  Samples(FixedArray::make(n * 2, 0))
}

///|
/// Count uint16 samples across all channels, in units of two bytes.
///
/// ```mbt check
/// #cfg(target="js")
/// test {
///   let samples = @moondng.Samples::from_le_bytes([1, 0, 2, 0])
///   assert_eq(samples.length(), 2)
/// }
/// ```
#cfg(target="js")
pub fn Samples::length(self : Samples) -> Int32 {
  self.0.length() / 2
}

///|
/// Read the uint16 sample at a zero-based index in `0..<length()`.
///
/// ```mbt check
/// #cfg(target="js")
/// test {
///   let samples = @moondng.Samples::from_le_bytes([0, 1])
///   assert_eq(samples[0], 256)
/// }
/// ```
#cfg(target="js")
#alias("_[_]")
pub fn Samples::at(self : Samples, i : Int32) -> UInt16 {
  let j = i * 2
  (self.0[j].to_int() | (self.0[j + 1].to_int() << 8)).to_uint16()
}

///|
/// Store one uint16 sample at a zero-based index in `0..<length()`.
///
/// ```mbt check
/// #cfg(target="js")
/// test {
///   let samples = @moondng.Samples::from_le_bytes([0, 0])
///   samples[0] = 300
///   assert_eq(samples.as_le_bytes()[0], b'\x2c')
/// }
/// ```
#cfg(target="js")
#alias("_[_]=_")
pub fn Samples::set(self : Samples, i : Int32, v : UInt16) -> Unit {
  let j = i * 2
  self.0[j] = v.to_byte()
  self.0[j + 1] = (v.to_int() >> 8).to_byte()
}

///|
/// Iterate over uint16 codes in raster order without copying the buffer.
///
/// ```mbt check
/// #cfg(target="js")
/// test {
///   let samples = @moondng.Samples::from_le_bytes([1, 0, 0, 1])
///   assert_eq(samples.iter().to_array(), [1, 256])
/// }
/// ```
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
/// Replace every sample in the shared buffer with a single uint16 code.
///
/// ```mbt check
/// #cfg(target="js")
/// test {
///   let samples = @moondng.Samples::from_le_bytes([0, 0, 0, 0])
///   samples.fill(1023)
///   assert_eq(samples[1], 1023)
/// }
/// ```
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
/// Expose the JavaScript Uint8Array in little-endian order without
/// copying. Transfer its buffer only after the sending worker has
/// finished using the samples.
///
/// ```mbt check
/// #cfg(target="js")
/// test {
///   let samples = @moondng.Samples::from_le_bytes([0, 0])
///   let bytes = samples.as_le_bytes()
///   samples[0] = 256
///   assert_eq(bytes[1].to_int(), 1)
/// }
/// ```
#cfg(target="js")
pub fn Samples::as_le_bytes(self : Samples) -> FixedArray[Byte] {
  self.0
}

///|
/// Adopt a little-endian Uint8Array without copying on JavaScript.
/// An odd byte count raises InvalidOption. Other targets accept a
/// FixedArray[UInt16] directly in U16.
///
/// ```mbt check
/// #cfg(target="js")
/// test {
///   let samples = @moondng.Samples::from_le_bytes([255, 255])
///   assert_eq(samples[0], 65535)
/// }
/// ```
#cfg(target="js")
pub fn Samples::from_le_bytes(
  bytes : FixedArray[Byte],
) -> Samples raise DngError {
  guard bytes.length() % 2 == 0 else {
    raise InvalidOption("odd byte count for uint16 samples")
  }
  Samples(bytes)
}
