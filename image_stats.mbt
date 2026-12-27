// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// A frame's identity and one-based position in a DNG sequence. A zero
/// index or count means unknown, and `is_final` can be absent.
///
/// ```mbt check
/// test {
///   let sequence = @moondng.inspect_dng(example_dng()).sequence
///   let frame = sequence.map(s => s.index).unwrap_or(0U)
///   assert_eq(frame, 0U)
/// }
/// ```
#derive(Debug, ToJson)
pub struct ImageSequenceInfo {
  id : String
  sequence_type : String
  frame_info : String
  index : UInt32
  count : UInt32
  is_final : Bool?
}

///|
fn Ifd::image_sequence(self : Ifd) -> ImageSequenceInfo? raise DngError {
  guard self.entries.contains(52548) else { return None }
  let (_, n, start) = self.field(52548, [7])
  guard n <= 65536 else { raise Unsupported("ImageSequenceInfo too long") }
  let file = Tiff::{ data: self.file.data, le: false, }
  let mut pos = start
  let end = start + n
  fn text(minimum : Int32) -> String raise DngError {
    let rest = file.data[pos:end]
    guard rest.find(b"\x00") is Some(len) &&
      len >= minimum &&
      rest[:len].iter().all(v => v < 128) else {
      raise Invalid("invalid ImageSequenceInfo string")
    }
    pos += len + 1
    @utf8.decode(rest[:len], ignore_bom=false) catch {
      _ => raise Invalid("invalid ImageSequenceInfo text")
    }
  }
  let id = text(8)
  let sequence_type = text(1)
  let frame_info = text(0)
  guard end - pos == 9 else { raise Invalid("invalid ImageSequenceInfo size") }
  let index = file.word(pos).reinterpret_as_uint()
  let count = file.word(pos + 4).reinterpret_as_uint()
  guard count == 0 || index <= count else {
    raise Invalid("ImageSequenceInfo index exceeds count")
  }
  let is_final = match file.data[pos + 8].to_int() {
    0 => Some(false)
    1 => Some(true)
    _ => None
  }
  Some({ id, sequence_type, frame_info, index, count, is_final, })
}

///|
/// A fractional position in the sorted pixel distribution with one weighted
/// value or one value per color plane. The position lies in [0, 1], while
/// normalized values may fall outside that range.
///
/// ```mbt check
/// test {
///   let stats = @moondng.inspect_dng(example_dng()).image_stats
///   let samples = stats.map(s => s.samples).unwrap_or([])
///   let medians = samples.filter(sample => sample.position == 0.5)
///   assert_true(medians.is_empty())
/// }
/// ```
#derive(Debug, ToJson)
pub struct DistributionSample {
  position : Double
  values : Array[Double]
}

///|
/// Approximate statistics recorded by the writer after black and white
/// level normalization. Each statistic is optional, and child records can
/// appear in any order.
///
/// ```mbt check
/// test {
///   let stats = @moondng.inspect_dng(example_dng()).image_stats
///   assert_eq(stats.bind(s => s.weighted_average), None)
/// }
/// ```
#derive(Debug, ToJson)
pub struct ImageStats {
  weighted_average : Double?
  weighted_samples : Array[DistributionSample]
  weights : Array[Double]
  averages : Array[Double]
  samples : Array[DistributionSample]
}

///|
fn Ifd::image_stats(self : Ifd, colors : Int32) -> ImageStats? raise DngError {
  guard self.entries.contains(52550) else { return None }
  let (_, n, start) = self.field(52550, [7])
  let file = Tiff::{ data: self.file.data, le: false, }
  let end = start + n
  guard n >= 4 else { raise Invalid("truncated ImageStats") }
  let count = file.word(start)
  guard count >= 0 && count <= (n - 4) / 8 else {
    raise Invalid("truncated ImageStats child table")
  }
  guard count <= 4096 else { raise Unsupported("too many ImageStats records") }
  let records = Map([])
  let mut pos = start + 4
  for _ in 0..<count {
    guard end - pos >= 8 else { raise Invalid("truncated ImageStats header") }
    let code = file.word(pos)
    let size = file.word(pos + 4)
    pos += 8
    guard size >= 0 && size <= end - pos else {
      raise Invalid("truncated ImageStats record")
    }
    guard !records.contains(code) else {
      raise Invalid("duplicate ImageStats record")
    }
    records[code] = (pos, size)
    pos += size
  }
  guard pos == end else { raise Invalid("trailing ImageStats data") }
  fn value(at : Int32) -> Double raise DngError {
    let v = Float::reinterpret_from_int(file.word(at)).to_double()
    guard v.is_finite() else { raise Invalid("non-finite ImageStats value") }
    v
  }
  fn vector(code : Int32, k : Int32) -> Array[Double] raise DngError {
    guard records.get(code) is Some((at, size)) else { return [] }
    guard size == 4 * k else {
      raise Invalid("invalid ImageStats vector length")
    }
    Array::makei(k, i => value(at + i * 4))
  }
  fn samples(
    code : Int32,
    k : Int32,
  ) -> Array[DistributionSample] raise DngError {
    guard records.get(code) is Some((at, size)) else { return [] }
    guard size >= 4 else { raise Invalid("missing ImageStats sample count") }
    let m = file.word(at)
    let stride = 4 * (k + 1)
    guard m >= 1 && m <= 1024 && size == 4 + m * stride else {
      raise Invalid("invalid ImageStats sample list")
    }
    let mut previous = -1.0
    let out = []
    for i in 0..<m {
      let base = at + 4 + stride * i
      let position = value(base)
      guard position >= 0.0 && position <= 1.0 && position > previous else {
        raise Invalid("invalid ImageStats fractional position")
      }
      previous = position
      let values = Array::makei(k, j => value(base + 4 + j * 4))
      out.push(DistributionSample::{ position, values, })
    }
    out
  }
  Some({
    weighted_average: vector(1, 1).get(0),
    weighted_samples: samples(2, 1),
    weights: vector(3, colors),
    averages: vector(4, colors),
    samples: samples(5, colors),
  })
}
