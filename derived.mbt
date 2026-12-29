// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// Decoded, single-sample Bayer codes with LinearizationTable expanded.
/// Black has not been subtracted. With no table this borrows the original
/// storage, so treat the result as read-only. Stored-code opcodes cannot be
/// replayed on a new numeric range.
pub fn RawImage::bayer_codes(self : RawImage) -> Samples raise DngError {
  let m = self.meta
  guard m.bayer.is_bayer() &&
    m.samples_per_pixel == 1 &&
    self.data is U16(a) &&
    a.length() == m.width * m.height else {
    raise InvalidOption("expected a decoded 8–16 bit Bayer image")
  }
  guard m.opcode_lists[0].is_empty() else {
    raise Unsupported("cannot rescale Bayer codes with OpcodeList1")
  }
  if self.table.length() == 0 {
    return a
  }
  let codes = make_samples(a.length())
  let last = self.table.length() - 1
  for i in 0..<a.length() {
    codes[i] = self.table[a[i].to_int().min(last)]
  }
  codes
}

///|
/// Adopt a full, unrotated replacement Bayer raster before OpcodeList2.
/// The caller supplies linear codes, one or four active-relative black
/// levels, a white level and optional normalized NoiseProfile pairs in
/// CFAPlaneColor order. The returned in-memory image has no file blocks.
/// Camera profiles, crop and normalized lens corrections follow the source.
pub fn RawImage::with_mosaic(
  self : RawImage,
  data : SampleData,
  black~ : Array[Double] = [0.0],
  white~ : Double,
  noise_profile~ : Array[Double] = [],
) -> RawImage raise DngError {
  let m = self.meta
  guard m.bayer.is_bayer() &&
    m.samples_per_pixel == 1 &&
    data.length() == m.width * m.height else {
    raise InvalidOption("expected one replacement sample per Bayer site")
  }
  guard m.opcode_lists[0].is_empty() else {
    raise Unsupported("cannot rescale Bayer codes with OpcodeList1")
  }
  let (bits, sample_format, samples) = match data {
    U16(a) => (16, 1, a)
    F32(_) => (32, 3, make_samples(0))
    U32(_) => raise InvalidOption("replacement mosaic must be U16 or F32")
  }
  guard white.is_finite() &&
    white > 0.0 &&
    (sample_format == 3 || white <= 65535.0) &&
    (black.length() == 1 || black.length() == 4) &&
    black.all(v => v >= 0.0 && v < white) else {
    raise InvalidOption("invalid replacement black or white levels")
  }
  let levels = Array::makei(4, i => black[i % black.length()])
  let peak = levels.fold(init=0.0, (a, b) => a.max(b))
  let n = noise_profile.length()
  guard n == 0 || n == 2 || n == 2 * m.color_planes else {
    raise InvalidOption("expected one noise pair or one per color plane")
  }
  let noise = Array::makei(n / 2, i => {
    let scale = noise_profile[i * 2]
    let offset = noise_profile[i * 2 + 1]
    guard scale.is_finite() &&
      scale > 0.0 &&
      offset.is_finite() &&
      offset >= 0.0 else {
      raise InvalidOption("invalid replacement noise profile")
    }
    NoiseModel::{ scale, offset, }
  })
  let meta = {
    ..m,
    bits,
    sample_format,
    compression: 1,
    predictor: 1,
    planar_configuration: 1,
    row_interleave_factor: 1,
    column_interleave_factor: 1,
    sub_tile_rows: 1,
    sub_tile_cols: 1,
    first_sof3: None,
    jxl_bits: None,
    jxl_distance: None,
    jxl_effort: None,
    jxl_decode_speed: None,
    recovered_strip_size: false,
    ifd_offset: -1,
    ifd_offset64: None,
    rows_per_strip: 0,
    strip_count: 0,
    tile_width: 0,
    tile_height: 0,
    tile_count: 0,
    linearization_entries: 0,
    black: levels,
    black_repeat_dim: [2, 2],
    black_delta_h: [],
    black_delta_v: [],
    black_max: [peak],
    white,
    white_levels: [white],
    hints: { ..m.hints, noise_profile: noise, noise_reduction_applied: None, },
    image_stats: None,
    sequence: None,
    auxiliary: [],
    depth: None,
    proxy: None,
    capture: {
      ..m.capture,
      raw_data_unique_id: None,
      raw_image_digest: None,
      new_raw_image_digest: None,
      original_raw_file_digest: None,
      original_raw_file_name: None,
      packets: [],
    },
  }
  {
    ..self,
    meta,
    data,
    samples,
    sof3_overrange: 0,
    pending: None,
    table: make_samples(0),
    layout: {
      ..self.layout,
      offsets: [],
      counts: [],
      source_offsets: [],
      jpeg_tables: None,
    },
  }
}
