// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
priv struct LosslessOption {
  source : Bytes
  edits : @edit.Edits?
  remove_edits : Bool
  sampling : @edit.Sampling
  jpeg : Layout?
  mut minimum : Int64
}

///|
// Auto copies compressed blocks, including TIFF word alignment, or encodes
// uncompressed integer samples with predictor 1. Don't count the source
// header: the two modes may keep different previews.
fn lossless_option(
  file : Container,
  m : @dng.Metadata,
  source : Bytes,
  edits : @edit.Edits?,
  remove_edits : Bool,
  sampling : @edit.Sampling,
) -> LosslessOption raise @dng.DngError {
  let mut minimum = 0L
  let jpeg = if m.compression == 1 {
    Some(sensor_layout(m, Unsigned(m.bits), Auto, true))
  } else {
    let tag = if m.tile_count > 0 { 324 } else { 273 }
    guard file.raw.fields.get(tag) is Some(Payloads(parts)) else {
      raise @dng.Invalid("missing compressed RAW blocks")
    }
    for part in parts {
      minimum += part.length().to_int64() + (part.length() & 1).to_int64()
    }
    None
  }
  { source, edits, remove_edits, sampling, jpeg, minimum, }
}

///|
// Each SOF3 sample needs at least one Huffman bit. Count the mandatory
// magnitude bits of horizontal differences, skipping the first column of
// each tile, padding and headers. Category 16 has no magnitude bits.
fn Layout::min_bytes(l : Layout, src : @dng.Samples, rows : Int32) -> Int64 {
  let (_, _, step) = @ljpeg.layout(l.tw, l.th, l.planes, l.cfa_w, l.cfa_h)
  let pitch = l.width * l.planes
  let mut bits = 0L
  for row in 0..<rows {
    let start = row * pitch
    let mut count = pitch
    for tile in 0..<l.across {
      let left = start + tile * l.tw * l.planes
      let end = (left + l.tw * l.planes).min(start + pitch)
      for i in (left + step)..<end {
        let diff = (src[i].to_int() - src[i - step].to_int()) << 16 >> 16
        count += (32 - diff.abs().clz()) & 15
      }
    }
    bits += count.to_int64()
  }
  bits / 8L
}

///|
/// After the last pull of an AutoLossyJPEGXL transcode, check whether
/// Auto would be no larger. If so, discard the staged chunks and stream
/// the returned pair instead. Other modes always return None.
pub fn Encoder::smaller_lossless(
  self : Encoder,
) -> (Encoder, @dng.RawRows)? raise @dng.DngError {
  guard self.lossy is Some({ alternative: Some(option), .. }) else {
    return None
  }
  guard self.rows_needed() == 0 else {
    raise @dng.InvalidOption("incomplete DNG size comparison")
  }
  let limit = self.stream_size()
  if option.minimum >= limit {
    return None
  }
  let (alt, reader) = transcode(
    option.source,
    edits?=option.edits,
    remove_edits=option.remove_edits,
    sampling=option.sampling,
  )
  let mut size = alt.header_size.to_int64()
  if size + option.minimum > limit {
    return None
  }
  if option.jpeg is Some(_) {
    // Keep the streaming memory bound even when both files are large.
    // Count only until JPEG exceeds the budget. The original encoder and
    // reader are still at row zero if the lossless result wins.
    let probe = { ..alt, digest: @dng.RawDigest::new(), sizes: [], tiles: [], }
    let input = @dng.read_rows(option.source)
    while probe.rows_needed() > 0 {
      for chunk in probe.pull(input) {
        size += chunk.length().to_int64()
      }
      if size > limit {
        return None
      }
    }
  }
  Some((alt, reader))
}
