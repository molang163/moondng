// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// SOF3 dimensions and precision. Predictor (1–7), point transform and
/// restart interval (MCUs, zero if absent) describe the first scan.
#derive(Debug, Eq)
pub struct Header {
  width : Int32
  height : Int32
  channels : Int32
  bits : Int32
  predictor : Int32
  point_transform : Int32
  restart_interval : Int32
}

///|
/// Unscaled sample values in row-major order, interleaved in frame order.
/// A point transform leaves the omitted low bits at zero.
pub struct Image {
  header : Header
  samples : FixedArray[UInt16]
}

///|
fn open(
  data : Bytes,
  header_only~ : Bool = false,
) -> (@codec.JpegReader[JpegError], @codec.JpegScan) raise JpegError {
  guard data.length() >= 2 else { raise Truncated("missing SOI") }
  guard data[:].has_prefix(b"\xff\xd8") else { raise Invalid("missing SOI") }
  let reader = @codec.JpegReader::start(data[:], 1, -1, 0, None, e => {
    match e {
      Invalid(msg) => JpegError::Invalid(msg)
      Truncated(msg) => Truncated(msg)
      Unsupported(msg) => Unsupported(msg)
      LimitExceeded(msg) => LimitExceeded(msg)
    }
  })
  let scan = reader.lossless_scan(0, header_only~)
  (reader, scan)
}

///|
fn header(
  reader : @codec.JpegReader[JpegError],
  scan : @codec.JpegScan,
) -> Header {
  let plane = reader.sampling[0]
  {
    width: plane.width,
    height: plane.height,
    channels: reader.ids.length(),
    bits: reader.precision,
    predictor: scan.predictor,
    point_transform: scan.point,
    restart_interval: reader.restart,
  }
}

///|
/// Read through the first Start of Scan header. A prefix up to and
/// including that header is enough. Entropy and EOI are checked by decode.
pub fn read_header(data : Bytes) -> Header raise JpegError {
  let (reader, scan) = open(data, header_only=true)
  header(reader, scan)
}

///|
// One MCU row and the preceding prediction row suffice to validate
// large streams, including interleaved scans with vertical grouping.
priv struct Rows(FixedArray[UInt16])

///|
impl @codec.Output for Rows with fn op_get(self, i) {
  self.0[i % self.0.length()]
}

///|
impl @codec.Output for Rows with fn op_set(self, i, value) {
  self.0[i % self.0.length()] = value
}

///|
/// Decode one self-contained Huffman lossless JPEG (SOF3) with 2–16
/// bits and 1–4 equally sampled components. At most 100 million samples.
/// Restart intervals must be whole MCU rows.
pub fn decode(data : Bytes) -> Image raise JpegError {
  let (reader, scan) = open(data)
  let info = header(reader, scan)
  // Validate every scan before reserving a frame larger than 2 MiB.
  // A length check alone cannot detect a late bad code or missing restart.
  let (decoder, first) = if reader.samples > 1_048_576 {
    let length = (reader.sampling[0].v + 1) * info.width * info.channels
    reader.decode_scans(scan, Rows(FixedArray::make(length, 0)), data.length())
    open(data)
  } else {
    (reader, scan)
  }
  let samples : FixedArray[UInt16] = FixedArray::make(decoder.samples, 0)
  decoder.decode_scans(first, samples, data.length())
  { header: info, samples, }
}

///|
/// Encode interleaved samples without rescaling or color conversion.
/// Dimensions must be 1–65535, with 1–4 channels of 2–16 bits each.
/// Omit predictor to estimate the best of 1–7 on a sample of the image.
pub fn encode(
  samples : FixedArray[UInt16],
  width~ : Int32,
  height~ : Int32,
  channels~ : Int32,
  bits~ : Int32,
  predictor? : Int32,
) -> Bytes raise JpegError {
  guard width >= 1 && width <= 65535 && height >= 1 && height <= 65535 else {
    raise InvalidArgument("width and height must be in 1–65535")
  }
  guard channels >= 1 && channels <= 4 && bits >= 2 && bits <= 16 else {
    raise InvalidArgument("expected 1–4 channels and 2–16 bits")
  }
  guard height <= @codec.MAX_SAMPLES / width / channels else {
    raise LimitExceeded("more than 100000000 samples")
  }
  guard samples.length() == width * height * channels else {
    raise InvalidArgument("sample count does not match dimensions")
  }
  if predictor is Some(p) && (p < 1 || p > 7) {
    raise InvalidArgument("predictor must be in 1–7")
  }
  if bits < 16 {
    let limit = 1 << bits
    for sample in samples {
      guard sample.to_int() < limit else {
        raise InvalidArgument("sample exceeds declared precision")
      }
    }
  }
  let mode = match predictor {
    Some(p) => p
    None => @codec.choose_predictor(samples, width, height, channels)
  }
  @codec.encode(samples, width, height, channels, bits, predictor=mode)
}
