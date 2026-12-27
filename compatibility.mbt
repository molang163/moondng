// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// A feature that requires a reader newer than DNG 1.0 under Appendix A.
/// `version` gives the minimum reader version for that feature.
///
/// ```mbt check
/// test {
///   let report = @moondng.inspect_dng(example_dng()).compatibility
///   let features = report.requirements.map(r => r.feature)
///   assert_false(features.contains("JPEG XL"))
/// }
/// ```
#derive(Debug, ToJson)
pub struct VersionRequirement {
  feature : String
  version : String
}

///|
/// A field and diagnostic for a problem the reader could tolerate.
/// Structural errors that prevent safe decoding raise `DngError` before
/// a report is available.
///
/// ```mbt check
/// test {
///   let report = @moondng.inspect_dng(example_dng()).compatibility
///   let warnings = report.issues.filter(i => i.field == "Orientation")
///   assert_true(warnings.is_empty())
/// }
/// ```
#derive(Debug, ToJson)
pub struct CompatibilityIssue {
  field : String
  message : String
}

///|
/// The writer's version declarations and the minimum reader version inferred
/// from the main image, profiles and auxiliary directory headers. The report
/// covers metadata alone and cannot certify the file or its pixels.
///
/// ```mbt check
/// test {
///   let report = @moondng.inspect_dng(example_dng()).compatibility
///   assert_eq(report.file_version, "1.7.0.0")
///   assert_eq(report.minimum_reader, "1.0.0.0")
/// }
/// ```
#derive(Debug, ToJson)
pub struct DngCompatibility {
  file_version : String
  backward_version : String
  backward_version_explicit : Bool
  minimum_reader : String
  requirements : Array[VersionRequirement]
  issues : Array[CompatibilityIssue]
}

///|
// Pack in significance order, just like the version in an opcode header.
// Each input component is a BYTE, regardless of the TIFF byte order.
fn Ifd::version_code(
  self : Ifd,
  tag : Int32,
  name : String,
  issues : Array[CompatibilityIssue],
) -> UInt32 raise DngError {
  let (_, n, pos) = self.field(tag, [1])
  guard n >= 4 else { raise Invalid("invalid count for tag \{tag}") }
  if n > 4 {
    issues.push({
      field: name,
      message: "extra version bytes, using the first four",
    })
  }
  let mut code = 0U
  for i in 0..<4 {
    code = (code << 8) | self.file.data[pos + i].to_uint()
  }
  code
}

///|
fn version_text(v : UInt32) -> String {
  "\{v >> 24}.\{(v >> 16) & 255U}.\{(v >> 8) & 255U}.\{v & 255U}"
}

///|
priv struct VersionCheck {
  root_position : Int64
  file : UInt32
  backward : UInt32
  reader : UInt32
  mut minimum : UInt32
  requirements : Array[VersionRequirement]
  issues : Array[CompatibilityIssue]
}

///|
// Appendix A distinguishes when a feature was introduced from whether
// an older reader can ignore it. Never infer a floor from tag presence
// when a default value, preview or optional operation is exempt.
fn VersionCheck::uses(
  self : VersionCheck,
  feature : String,
  since : UInt32,
  required~ : Bool = true,
) -> Unit {
  if self.file < since {
    self.issues.push({
      field: "DNGVersion",
      message: "\{feature} calls for DNG \{version_text(since)} or later",
    })
  }
  if required {
    self.minimum = self.minimum.max(since)
    self.requirements.push({ feature, version: version_text(since), })
  }
}

///|
fn Ifd::version(
  self : Ifd,
  row_factor : Int32,
  column_factor : Int32,
  subtiles : Bool,
  compression : Int32,
  sample_format : Int32,
) -> VersionCheck raise DngError {
  guard self.entries.contains(50706) else {
    raise Invalid("missing DNGVersion in IFD 0")
  }
  let issues = []
  let file = self.version_code(50706, "DNGVersion", issues)
  let backward = if self.stored.contains(50707) {
    self.version_code(50707, "DNGBackwardVersion", issues)
  } else {
    file & 0xffff0000U
  }
  guard file >= 0x01000000U else {
    raise Unsupported("DNGVersion \{version_text(file)}")
  }
  // DNG p. 24 gates reading on the minimum reader, including when a
  // newer writer advertises a compatible subset. Check the ceiling before
  // correcting an inconsistent pair of declarations.
  let required = if backward == 0U { file & 0xffff0000U } else { backward }
  guard required <= 0x01070100U else {
    raise Unsupported("DNGBackwardVersion \{version_text(required)}")
  }
  let reader = required.max(0x01000000U).min(file)
  if file >> 24 > 1U {
    issues.push({
      field: "DNGVersion",
      message: "newer major version, checking declared backward compatibility",
    })
  }
  if reader != backward {
    issues.push({
      field: "DNGBackwardVersion",
      message: "inconsistent declaration, using \{version_text(reader)} for layout checks",
    })
  }
  let check : VersionCheck = {
    root_position: self.position,
    file,
    backward,
    reader,
    minimum: 0x01000000U,
    requirements: [],
    issues,
  }
  // Report old version declarations for self-describing encodings. The
  // sample, codec and layout checks still apply to the data itself.
  if sample_format == 3 {
    check.uses("floating-point samples", 0x01040000U)
  }
  match compression {
    8 => check.uses("Deflate", 0x01040000U)
    34892 => check.uses("lossy JPEG", 0x01040000U)
    52546 => check.uses("JPEG XL", 0x01070000U)
    _ => ()
  }
  // Non-default storage layouts also have hard backward version floors.
  if subtiles {
    guard reader >= 0x01020000U else {
      raise Invalid("SubTileBlockSize requires DNGBackwardVersion >= 1.2")
    }
    check.uses("SubTileBlockSize", 0x01020000U)
  }
  if row_factor > 1 {
    guard reader >= 0x01020000U else {
      raise Invalid("RowInterleaveFactor requires DNGBackwardVersion >= 1.2")
    }
    check.uses("RowInterleaveFactor", 0x01020000U)
  }
  if column_factor > 1 {
    // SDK 1.7.1 accepts 1.7.0 with a warning and rejects earlier versions.
    guard reader >= 0x01070000U else {
      raise Invalid("ColumnInterleaveFactor requires DNGBackwardVersion >= 1.7")
    }
    check.uses("ColumnInterleaveFactor", 0x01070100U)
  }
  check
}

///|
fn VersionCheck::opcodes(
  self : VersionCheck,
  lists : Array[Array[OpcodeInfo]],
) -> Unit {
  for i, list in lists {
    guard !list.is_empty() else { continue }
    let name = "OpcodeList\{i + 1}"
    let mut minimum = 0U
    let mut introduced = 0x01030000U
    for op in list {
      let first = if op.id == 14U { 0x01060000U } else { 0x01030000U }
      introduced = introduced.max(first)
      // Flag 0, not the current rendering path or the preview flag, decides
      // whether a reader must understand this opcode (including fallbacks).
      if (op.flags & 1U) == 0U {
        minimum = minimum.max(first).max(op.version)
      }
    }
    if minimum > 0U {
      self.uses(name, minimum)
    }
    if introduced > minimum {
      self.uses("\{name} (optional)", introduced, required=false)
    }
  }
}

///|
fn Ifd::report_entries(
  self : Ifd,
  name : String,
  issues : Array[CompatibilityIssue],
) -> Unit {
  for at in self.shadowed {
    issues.push({
      field: "\{name}.\{self.file.short(at)}",
      message: "duplicate tag, using the last entry",
    })
  }
  if self.stored.length() != self.entries.length() {
    for tag, _ in self.stored {
      if !self.entries.contains(tag) {
        issues.push({
          field: "\{name}.\{tag}",
          message: "empty tag, treating it as absent",
        })
      }
    }
  }
}

///|
fn VersionCheck::profiles(
  self : VersionCheck,
  dirs : Array[Ifd],
  planes : Int32,
) -> Unit raise DngError {
  for i, dir in dirs {
    // IFD0 is already checked with the image directories.
    if i > 0 {
      dir.report_entries("profile-\{i}", self.issues)
    }
    if planes > 1 && !dir.entries.contains(50721) {
      self.issues.push({
        field: "ColorMatrix1",
        message: "missing in non-monochrome profile \{i}",
      })
    }
    // A third illuminant can be custom without affecting old readers.
    for j, tag in [50778, 50779] {
      if dir.entries.contains(tag) && dir.scalar(tag) == 255 {
        self.uses("CalibrationIlluminant\{j + 1} (profile \{i})", 0x01060000U)
      }
    }
    if dir.entries.contains(52529) {
      self.uses(
        "CalibrationIlluminant3 (profile \{i})",
        0x01060000U,
        required=false,
      )
    }
    if dir.entries.contains(52544) {
      self.uses(
        "ProfileGainTableMap2 (profile \{i})",
        0x01070000U,
        required=false,
      )
    }
  }
}

///|
fn Ifd::required_ascii(
  self : Ifd,
  issues : Array[CompatibilityIssue],
  tag : Int32,
  field : String,
  location : String,
) -> String raise DngError {
  let text = self.text(tag) catch {
    _ => {
      issues.push({ field, message: "unreadable text in \{location}", })
      return ""
    }
  }
  if text.trim().is_empty() {
    issues.push({ field, message: "missing or empty in \{location}", })
    return ""
  }
  let (kind, n, pos) = self.field(tag, [1, 2])
  let value = self.file.data[pos:pos + n]
  if kind != 2 || value[n - 1] != 0 || value.iter().any(b => b >= 128) {
    issues.push({
      field,
      message: "expected NUL-terminated ASCII in \{location}",
    })
  }
  text
}

///|
fn VersionCheck::image(self : VersionCheck, image : AuxiliaryInfo) -> Unit {
  let label = "image \{image.index}"
  if image.preview is Some(p) &&
    p.color_space != preview_default_space(image.photometric) {
    self.uses("PreviewColorSpace (\{label})", 0x01020000U)
  }
  fn check_photo(expected : Int32) -> Unit {
    if image.photometric != expected {
      self.issues.push({
        field: "PhotometricInterpretation",
        message: "expected \{expected} in \{label}",
      })
    }
  }
  match image.role {
    Transparency | ReducedTransparency => {
      self.uses(
        "transparency (\{label})",
        0x01040000U,
        required=image.role == Transparency,
      )
      check_photo(4)
    }
    Depth | ReducedDepth => {
      self.uses("depth (\{label})", 0x01050000U, required=false)
      check_photo(51177)
    }
    Enhanced => {
      self.uses("enhanced RAW (\{label})", 0x01050000U, required=false)
      check_photo(34892)
    }
    Semantic => {
      self.uses("semantic mask (\{label})", 0x01060000U, required=false)
      check_photo(52527)
    }
    Alternative =>
      self.uses("alternate preview (\{label})", 0x01020000U, required=false)
    Preview => ()
  }
  // Older readers may skip these IFDs. Their encodings must still be
  // legal for the version of the file, just as on the extraction path.
  if image.compression == 52546 {
    self.uses("JPEG XL (\{label})", 0x01070000U, required=false)
  } else if image.sample_format == 3 || image.compression is (8 | 34892) {
    self.uses(
      "floating point, Deflate or lossy JPEG (\{label})",
      0x01040000U,
      required=false,
    )
  }
}

///|
// Only a file tag can signal unknown orientation. Explicit render options
// still require 1–8. Secondary images inherit the main orientation by default.
fn Ifd::display_orientation(
  self : Ifd,
  issues : Array[CompatibilityIssue],
  fallback~ : Int32 = 1,
  location~ : String = "",
) -> Int32 raise DngError {
  guard self.entries.get(274) is Some(at) else {
    if location == "" {
      issues.push({ field: "Orientation", message: "missing, assuming 1", })
    }
    return fallback
  }
  let value = self.ints(274, 1, types=[1, 3, 4])[0]
  guard value >= 1 && value <= 9 else {
    raise Invalid("invalid Orientation\{location}")
  }
  if value == 9 {
    issues.push({
      field: "Orientation",
      message: "unknown value \{value}\{location}, assuming 1",
    })
    1
  } else {
    if self.file.short(at + 2) != 3 {
      issues.push({
        field: "Orientation",
        message: "expected SHORT\{location}",
      })
    }
    value
  }
}

///|
fn VersionCheck::report(
  self : VersionCheck,
  root : Ifd,
  raw : Ifd,
) -> DngCompatibility raise DngError {
  ignore(root.required_ascii(self.issues, 50708, "UniqueCameraModel", "IFD 0"))
  // MaskedAreas can help refine an estimate, but cannot replace it (p. 44).
  if raw.entries.contains(50830) &&
    ![50714, 50715, 50716].any(tag => raw.entries.contains(tag)) {
    self.issues.push({
      field: "BlackLevel",
      message: "MaskedAreas without a stored black level estimate, assuming zero",
    })
  }
  if self.reader < self.minimum && self.reader == self.backward {
    self.issues.push({
      field: "DNGBackwardVersion",
      message: "declared minimum \{version_text(self.backward)} is below \{version_text(self.minimum)}",
    })
  }
  {
    file_version: version_text(self.file),
    backward_version: version_text(self.backward),
    backward_version_explicit: root.entries.contains(50707),
    minimum_reader: version_text(self.minimum),
    requirements: self.requirements,
    issues: self.issues,
  }
}
