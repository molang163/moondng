// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0

///|
/// Invalid sample data or shape, or an image above the module limits.
#derive(Eq, Debug)
pub(all) suberror EncodeError {
  InvalidArgument(String)
  LimitExceeded(String)
}

///|
pub impl Show for EncodeError with fn output(self, logger) {
  match self {
    InvalidArgument(msg) => logger <+ "invalid JPEG XL argument: \{msg}"
    LimitExceeded(msg) => logger <+ "JPEG XL limit exceeded: \{msg}"
  }
}

///|
/// Encode a whole image as a lossless Modular JPEG XL codestream.
/// Pass 8–16 bit unsigned samples, right-aligned and interleaved in
/// row-major order. Use 1 channel for gray or 3 for RGB. The default
/// is sRGB. Use linear=true to label linear data without changing it.
/// Each dimension may be 1–262144, with at most 160 million samples.
pub fn encode(
  samples : FixedArray[UInt16],
  width~ : Int32,
  height~ : Int32,
  channels~ : Int32,
  bits~ : Int32,
  linear~ : Bool = false,
) -> Bytes raise EncodeError {
  guard width >= 1 && height >= 1 else {
    raise InvalidArgument("width and height must be positive")
  }
  guard channels is (1 | 3) else {
    raise InvalidArgument("expected 1 gray or 3 RGB channels")
  }
  guard 8 <= bits && bits <= 16 else {
    raise InvalidArgument("expected 8–16 bits per sample")
  }
  guard width <= 262144 && height <= 262144 else {
    raise LimitExceeded("width or height exceeds 262144")
  }
  guard width <= 160000000 / height / channels else {
    raise LimitExceeded("more than 160000000 samples")
  }
  guard samples.length() == width * height * channels else {
    raise InvalidArgument("sample count does not match dimensions")
  }
  if bits < 16 {
    let limit = 1 << bits
    for sample in samples {
      guard sample.to_int() < limit else {
        raise InvalidArgument("sample exceeds declared precision")
      }
    }
  }
  let image : Pixels = { data: samples, width, height, channels, }
  let plain = image.plan(false)
  let frame = if channels == 3 {
    let colour = image.plan(true)
    if colour.size < plain.size {
      colour
    } else {
      plain
    }
  } else {
    plain
  }
  image.emit(frame, directory(image, bits, linear, frame))
}
