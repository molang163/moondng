// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// Invalid input, unsupported DNG features, or invalid rendering options.
#derive(Debug)
pub(all) suberror DngError {
  Invalid(String)
  Unsupported(String)
  InvalidOption(String)
}

///|
pub impl Show for DngError with fn output(self, logger) {
  match self {
    Invalid(msg) => logger <+ "invalid DNG: \{msg}"
    Unsupported(msg) => logger <+ "unsupported DNG: \{msg}"
    InvalidOption(msg) => logger <+ "invalid option: \{msg}"
  }
}

///|
/// A single calibration set. Matrices use row-major order.
#derive(Debug, ToJson)
pub(all) struct Profile {
  illuminant : Int32
  // Custom xy, integrated from the spectrum when needed. Otherwise empty.
  illuminant_xy : Array[Double]
  color : Array[Double]
  calibration : Array[Double]
  forward : Array[Double]
  reduction : Array[Double]
}

///|
/// Empty arrays indicate absent tags. Calibration defaults to identity and
/// analog balance defaults to unity. A DNG may specify white XY instead of neutral.
/// baseline_ev includes the embedded profile's BaselineExposureOffset.
#derive(Debug, ToJson)
pub(all) struct Camera {
  neutral : Array[Double]
  white_xy : Array[Double]
  analog : Array[Double]
  profile1 : Profile
  profile2 : Profile?
  profile3 : Profile?
  baseline_ev : Double
}

///|
/// Frame and first scan of the first logical strip or tile. JPEG precision
/// is independent of the TIFF container width and the camera white level.
/// Other blocks and later scans can use different coding parameters.
#derive(Debug, ToJson)
pub struct Sof3Info {
  precision : Int32
  components : Int32
  predictor : Int32
  point_transform : Int32
}

///|
/// One opcode header in file order. Version and flags retain all four
/// big-endian bytes as unsigned integers. The selection fields describe the
/// normal and lens=false pipelines, including the DNG 1.6 fallback rule.
#derive(Debug, ToJson)
pub struct OpcodeInfo {
  id : UInt32
  version : UInt32
  flags : UInt32
  applied : Bool
  required_only : Bool
}

///|
/// Sensor geometry and camera metadata. black_repeat_dim is [rows, columns].
/// black is interleaved in row-column-sample order, expanded to 2x2 only
/// for periods fitting that shape. Empty deltas mean zero. black_max
/// contains each sample plane's peak including both active-area deltas.
/// white_levels contains one value per sample plane. The original white
/// field is the first of these. Crop is absolute with rounded edges.
/// default_crop_origin is relative to ActiveArea. The two crop arrays
/// retain fractional edges. default_scale is horizontal, then vertical.
/// Strip fields are zero for tiles, tile fields are zero for strips.
/// Tile dimensions include padding at the right and bottom edges.
/// Row/column interleave factors describe the file. Decoded samples are
/// always in raster order, regardless of these factors.
/// first_sof3 is present only for lossless JPEG. polynomial_count
/// counts MapPolynomial operations in OpcodeList2.
/// jxl_bits is the JPEG XL codestream precision, which can exceed bits.
/// sample_format is TIFF SampleFormat (1 unsigned, 3 floating point).
/// jxl_distance, jxl_effort and jxl_decode_speed are optional encoder hints.
/// Missing distance does not establish whether compression was lossless.
/// recovered_strip_size marks a complete 16-bit sensor ending at EOF
/// whose single strip reports only the active columns.
/// bad_pixel_marker is the full unsigned FixBadPixelsConstant value.
/// The older bad_pixel_constant is absent when it would overflow Int32.
/// hue_sat_maps counts the selected profile’s ProfileHueSatMap tables.
/// profile_gain_dims is [rows, columns, curve samples] for the selected map.
/// profile_gain_version is 0 (absent), 1 (52525) or 2 (52544).
#derive(Debug, ToJson)
pub struct Metadata {
  make : String
  model : String
  version : String
  compatibility : DngCompatibility
  width : Int32
  height : Int32
  little_endian : Bool
  big_tiff : Bool
  ifd_offset : Int32
  // Set only when the file position does not fit in ifd_offset (-1).
  ifd_offset64 : Int64?
  bits : Int32
  sample_format : Int32
  compression : Int32
  predictor : Int32
  planar_configuration : Int32
  sub_tile_rows : Int32
  sub_tile_cols : Int32
  row_interleave_factor : Int32
  column_interleave_factor : Int32
  first_sof3 : Sof3Info?
  jxl_bits : Int32?
  jxl_distance : Double?
  jxl_effort : Int32?
  jxl_decode_speed : Int32?
  recovered_strip_size : Bool
  rows_per_strip : Int32
  strip_count : Int32
  tile_width : Int32
  tile_height : Int32
  tile_count : Int32
  linearization_entries : Int32
  hue_sat_maps : Int32
  profile_gain_dims : Array[Int32]
  profile_gain_version : Int32
  bad_pixel_constant : Int32?
  bad_pixel_marker : UInt32?
  bad_point_count : Int32
  bad_rect_count : Int32
  polynomial_count : Int32
  gain_map_count : Int32
  rgb_gain_map_count : Int32
  vignette_count : Int32
  warp_planes : Int32
  opcode_lists : Array[Array[OpcodeInfo]]
  opcode_bounds : Rect?
  required_bounds : Rect?
  lens_optional : Bool
  lens_required : Bool
  samples_per_pixel : Int32
  color_planes : Int32
  bayer : Bayer
  cfa_repeat_dim : Array[Int32]
  cfa_pattern : Array[Int32]
  cfa_plane_color : Array[Int32]
  cfa_layout : Int32
  black : Array[Double]
  black_repeat_dim : Array[Int32]
  black_delta_h : Array[Double]
  black_delta_v : Array[Double]
  black_max : Array[Double]
  white : Double
  white_levels : Array[Double]
  active : Rect
  crop : Rect
  default_crop_origin : Array[Double]
  default_crop_size : Array[Double]
  // Top, left, bottom, right, relative to the default crop.
  default_user_crop : Array[Double]
  masked_areas : Array[Rect]
  hints : SensorHints
  capture : CaptureInfo
  sequence : ImageSequenceInfo?
  image_stats : ImageStats?
  default_scale : Array[Double]
  best_quality_scale : Double
  orientation : Int32
  camera : Camera
  camera_calibration_signature : String
  colorimetric_reference : Int32
  as_shot_profile_name : String
  camera_profiles : Array[CameraProfileInfo]
  selected_profile : Int32
  as_shot_icc : IccInfo?
  current_icc : IccInfo?
  icc_warnings : Array[String]
  auxiliary : Array[AuxiliaryInfo]
  depth : DepthInfo?
  proxy : ProxyInfo?
}

///|
/// Metadata for CLI and browser clients. Keep one JSON number per field
/// even when the original MoonBit field is too narrow for its value.
pub fn Metadata::info_json(self : Metadata) -> Json {
  let json = ToJson::to_json(self)
  if json is Object(fields) {
    if self.preferred_preview() is Some(index) {
      fields["preferred_preview"] = ToJson::to_json(index)
    }
    if fields.get("auxiliary") is Some(Array(images)) {
      for i, image in images {
        if image is Object(item) {
          let pos = self.auxiliary[i].ifd_offset
          item["ifd_offset"] = Json::number(
            pos.to_double(),
            repr=pos.to_string(),
          )
        }
      }
    }
    // A nested Option normally serializes as [] or [value]. Keep four
    // explicit numeric/null positions in the CLI and browser lens tuple.
    if fields.get("capture") is Some(Object(capture)) {
      capture["lens_info"] = Json::array(
        self.capture.lens_info.map(v => {
          match v {
            Some(n) => Json::number(n)
            None => Json::null()
          }
        }),
      )
    }
    fields.remove("ifd_offset64")
    if self.ifd_offset64 is Some(pos) {
      fields["ifd_offset"] = Json::number(pos.to_double(), repr=pos.to_string())
    }
    fields.remove("bad_pixel_marker")
    if self.bad_pixel_marker is Some(value) {
      fields["bad_pixel_constant"] = Json::number(value.to_double())
    }
  }
  json
}

///|
priv struct Storage {
  jpeg_tables : JpegTables?
  baseline_preview : Bool
  cfa_dct : Bool
  chroma : Chroma?
  tiled : Bool
  width : Int32
  height : Int32
  across : Int32
  blocks_per_plane : Int32
  block_planes : Int32
  offsets : Array[Int32]
  // Only random access relocates blocks. JPEG padding is determined
  // by their original file positions, never by the compact buffer.
  source_offsets : Array[UInt64]
  counts : Array[Int32]
  recovered_strip_size : Bool
}

///|
priv struct Parsed {
  meta : Metadata
  layout : Storage
  legacy : Bool
  lens : Lens
  profiles : Array[CameraProfile]
  icc : EmbeddedIcc
  masks : Array[SemanticMask]
  table_offset : Int32
}
