// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// Describes the embedded ICC transform from device values to the profile
/// connection space (PCS). An empty pre_matrix means identity. Otherwise
/// it has channels rows and one column per camera color plane.
///
/// ```mbt check
/// test {
///   let meta = @moondng.inspect_dng(example_dng())
///   let channels = meta.as_shot_icc.map(profile => profile.channels)
///   assert_eq(channels, None)
/// }
/// ```
#derive(Debug, ToJson)
pub struct IccInfo {
  version : String
  input_space : String
  channels : Int32
  pcs : String
  transform : String
  pre_matrix : Array[Double]
}

///|
priv struct IccProfile {
  info : IccInfo
  input_matrix : Array[Double]
  path : IccPath
  to_srgb : Array[Double]
}

///|
priv enum IccPath {
  MatrixTRC(Array[IccCurve])
  GrayTRC(IccCurve, Bool)
  AToB(IccLut)
}

///|
// ICC.1:2022 §§7, 10. ICC integers are big-endian even in a little-endian
// TIFF. A view is bounded to its enclosing profile, tag, or mAB element.
fn icc_word(data : BytesView, at : Int32) -> Int32 {
  Tiff::{ data: data.data(), le: false, }.word(data.start_offset() + at)
}

///|
fn icc_short(data : BytesView, at : Int32) -> Int32 {
  (data[at].to_int() << 8) | data[at + 1].to_int()
}

///|
fn icc_fixed(data : BytesView, at : Int32) -> Double {
  icc_word(data, at).to_double() / 65536.0
}

///|
fn icc_tags(data : BytesView) -> Map[BytesView, BytesView] raise DngError {
  guard data.length() >= 132 &&
    icc_word(data, 0) == data.length() &&
    data[36:40] == b"acsp" else {
    raise Invalid("invalid ICC profile header or length")
  }
  let n = icc_word(data, 128)
  guard n >= 0 && n <= (data.length() - 132) / 12 else {
    raise Invalid("invalid ICC tag count")
  }
  guard n <= 4096 else { raise Unsupported("too many ICC tags") }
  let tags = Map([])
  for i in 0..<n {
    let at = 132 + 12 * i
    let key = data[at:at + 4]
    let start = icc_word(data, at + 4)
    let len = icc_word(data, at + 8)
    guard start >= 132 + 12 * n &&
      start % 4 == 0 &&
      len >= 8 &&
      start <= data.length() - len else {
      raise Invalid("invalid ICC tag offset or size")
    }
    guard !tags.contains(key) else { raise Invalid("duplicate ICC tag") }
    tags[key] = data[start:start + len]
  }
  // ICC.1 §7.3 permits identical data records to be shared (e.g. RGB
  // curves), but does not allow one tag to run into part of another.
  let records = tags.values().to_array()
  records.sort_by_key(v => v.start_offset())
  for i in 1..<n {
    let a = records[i - 1]
    let b = records[i]
    guard a.start_offset() + a.length() <= b.start_offset() ||
      (a.start_offset() == b.start_offset() && a.length() == b.length()) else {
      raise Invalid("overlapping ICC tags")
    }
  }
  tags
}

///|
fn icc_channels(space : BytesView) -> Int32 raise DngError {
  match space {
    b"GRAY" => 1
    b"RGB " | b"CMY " => 3
    b"CMYK" => 4
    _ => {
      if space[1:] == b"CLR" {
        match space[0] {
          b'2'..<=b'9' => return space[0].to_int() - 48
          b'A'..<=b'F' => return space[0].to_int() - 55
          _ => ()
        }
      }
      raise Unsupported("ICC input color space")
    }
  }
}

///|
// DNG 1.7.1 pp. 45–46. The two IFD 0 pairs are independent. The matrix
// acts on linear camera coordinates before any ICC input curves.
fn Ifd::icc_profile(
  self : Ifd,
  tag : Int32,
  planes : Int32,
  issues~ : Array[CompatibilityIssue] = [],
) -> IccProfile? raise DngError {
  if !self.entries.contains(tag) {
    guard !self.entries.contains(tag + 1) else {
      raise Invalid("PreProfileMatrix without ICC profile")
    }
    return None
  }
  let (_, len, at) = self.field(tag, [7])
  // LUT and tone-curve views can outlive the RAW buffer in an EditPreview.
  let data = self.file.data[at:at + len].to_owned()[:]
  Some(decode_icc(data, planes, camera=(self, tag + 1, issues)))
}

///|
// Only AsShotICCProfile and CurrentICCProfile may project camera planes
// through a PreProfileMatrix. A rendered preview already supplies the
// exact encoded channels of a GRAY or RGB device.
fn decode_icc(
  data : BytesView,
  planes : Int32,
  camera? : (Ifd, Int32, Array[CompatibilityIssue]),
) -> IccProfile raise DngError {
  let tags = icc_tags(data)
  let major = data[8].to_int()
  let minor = data[9].to_int()
  guard major == 2 || major == 4 else {
    raise Unsupported("ICC version \{major}")
  }
  guard data[12:16] is (b"scnr" | b"mntr" | b"prtr" | b"spac") else {
    raise Unsupported("ICC profile class")
  }
  let space = data[16:20]
  let channels = icc_channels(space)
  let pcs = match data[20:24] {
    b"Lab " => "Lab"
    b"XYZ " => "XYZ"
    _ => raise Unsupported("ICC profile connection space")
  }
  let pre_matrix = if camera is Some((dir, tag, issues)) {
    let field = if tag == 50832 {
      "AsShotPreProfileMatrix"
    } else {
      "CurrentPreProfileMatrix"
    }
    let matrix = dir.numbers(
      tag,
      channels * planes,
      [10],
      recover=(field, issues),
    )
    if !matrix.is_empty() && matrix.all(x => x == 0.0) {
      raise Invalid("empty \{field} matrix")
    }
    guard channels == planes || (channels == 3 && !matrix.is_empty()) else {
      raise Invalid("ICC channels do not match ColorPlanes or PreProfileMatrix")
    }
    matrix
  } else {
    guard channels == planes && space is (b"GRAY" | b"RGB ") else {
      raise Invalid("ICC input space does not match rendered preview")
    }
    []
  }
  fn required(key : BytesView) -> BytesView raise DngError {
    guard tags.get(key) is Some(v) else {
      raise Invalid("missing ICC tag \{@utf8.decode_lossy(key)}")
    }
    v
  }
  let to_srgb = xyz_to_srgb([1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0], source_white=[
    0.9642, 1.0, 0.8249,
  ])
  let (transform, path, to_srgb) = if tags.get(b"A2B0") is Some(table) {
    let (name, lut) = icc_lut(table, channels, pcs == "Lab")
    (name, IccPath::AToB(lut), to_srgb)
  } else if tags.contains(b"D2B0") {
    raise Unsupported("ICC floating-point transform")
  } else if space == b"GRAY" {
    let (trc, _) = icc_curve(required(b"kTRC"))
    ("grayTRC", IccPath::GrayTRC(trc, pcs == "Lab"), to_srgb)
  } else if space == b"RGB " && pcs == "XYZ" {
    let curves : Array[BytesView] = [b"rTRC", b"gTRC", b"bTRC"]
    let trcs = curves.map(key => icc_curve(required(key)).0)
    let columns : Array[BytesView] = [b"rXYZ", b"gXYZ", b"bXYZ"]
    let xyz = Array::make(9, 0.0)
    for i, key in columns {
      let col = required(key)
      guard col.length() >= 20 && col[:4] == b"XYZ " else {
        raise Invalid("invalid ICC matrix column")
      }
      for j in 0..<3 {
        xyz[3 * j + i] = icc_fixed(col, 8 + 4 * j)
      }
    }
    ("matrix/TRC", IccPath::MatrixTRC(trcs), mul3(to_srgb, xyz))
  } else {
    raise Unsupported("ICC profile without a supported device-to-PCS transform")
  }
  let info = IccInfo::{
    version: "\{major}.\{minor >> 4}.\{minor & 15}",
    input_space: @utf8.decode_lossy(
      if space[3] == b' ' {
        space[:3]
      } else {
        space
      },
    ),
    channels,
    pcs,
    transform,
    pre_matrix,
  }
  { info, input_matrix: pre_matrix, path, to_srgb, }
}

///|
fn IccProfile::input(
  self : IccProfile,
  values : FixedArray[Double],
  i : Int32,
) -> Double {
  let pre = self.input_matrix
  if pre.is_empty() {
    return values[i]
  }
  let n = pre.length() / self.info.channels
  let mut x = 0.0
  for k in 0..<n {
    x += values[k] * pre[i * n + k]
  }
  x
}

///|
fn icc_inverse_lab(t : Double) -> Double {
  if t > 6.0 / 29.0 {
    t * t * t
  } else {
    (t - 4.0 / 29.0) * (108.0 / 841.0)
  }
}

///|
fn IccProfile::apply(self : IccProfile, values : FixedArray[Double]) -> RGB {
  match self.path {
    MatrixTRC(trcs) =>
      matrix_rgb(
        self.to_srgb,
        trcs[0].apply(self.input(values, 0)),
        trcs[1].apply(self.input(values, 1)),
        trcs[2].apply(self.input(values, 2)),
      )
    GrayTRC(trc, lab) => {
      // The TRC returns Y or L*/100. A neutral at PCS white stays
      // neutral through the D50 to D65 adaptation (ICC.1 Annex F.2).
      let v = trc.apply(self.input(values, 0))
      let y = if lab { icc_inverse_lab((100.0 * v + 16.0) / 116.0) } else { v }
      RGB(y, y, y)
    }
    AToB(lut) => {
      let (x, y, z) = lut.xyz(self, values)
      matrix_rgb(self.to_srgb, x, y, z)
    }
  }
}

///|
// The CLUT and sampled curves share the unsigned 8/16-bit representation.
// Keep views of the original bytes instead of expanding large tables.
priv struct IccSamples {
  data : BytesView
  width : Int32
}

///|
fn IccSamples::at(self : IccSamples, i : Int32) -> Double {
  if self.width == 1 {
    self.data[i].to_double() / 255.0
  } else {
    icc_short(self.data, 2 * i).to_double() / 65535.0
  }
}

///|
priv enum IccCurve {
  Identity
  Samples(IccSamples)
  Gamma(Double)
  Parametric(Array[Double])
}

///|
// ICC.1:2022 §§10.5, 10.18. Return the unpadded length for sequential
// curves embedded in mAB. A one-entry curv stores a u8Fixed8 gamma.
fn icc_curve(data : BytesView) -> (IccCurve, Int32) raise DngError {
  guard data.length() >= 12 else { raise Invalid("truncated ICC curve") }
  match data[:4] {
    b"curv" => {
      let n = icc_word(data, 8)
      guard n >= 0 && n <= (data.length() - 12) / 2 else {
        raise Invalid("invalid ICC curve length")
      }
      let len = 12 + 2 * n
      let curve = match n {
        0 => IccCurve::Identity
        1 => Gamma(icc_short(data, 12).to_double() / 256.0)
        _ => Samples({ data: data[12:len], width: 2, })
      }
      (curve, len)
    }
    b"para" => {
      let kind = icc_short(data, 8)
      guard kind <= 4 else { raise Unsupported("ICC parametric curve \{kind}") }
      let n = [1, 3, 4, 5, 7][kind]
      guard data.length() >= 12 + 4 * n else {
        raise Invalid("truncated ICC parametric curve")
      }
      let p = Array::makei(n, i => icc_fixed(data, 12 + 4 * i))
      guard p[0] > 0.0 && (n == 1 || n >= 5 || p[1] > 0.0) else {
        raise Invalid("invalid ICC curve exponent or scale")
      }
      (if n == 1 { Gamma(p[0]) } else { Parametric(p) }, 12 + 4 * n)
    }
    _ => raise Unsupported("ICC curve type")
  }
}

///|
fn IccCurve::apply(self : IccCurve, value : Double) -> Double {
  let x = value.clamp(min=0.0, max=1.0)
  match self {
    Identity => x
    Samples(samples) => {
      let last = samples.data.length() / samples.width - 1
      let pos = x * last.to_double()
      let i = pos.to_int().min(last - 1)
      let lo = samples.at(i)
      lo + (pos - i.to_double()) * (samples.at(i + 1) - lo)
    }
    Gamma(g) => @math.pow(x, g)
    Parametric(p) => {
      let n = p.length()
      let base = (p[1] * x + p[2]).max(0.0)
      let y = if n < 5 {
        @math.pow(base, p[0]) + (if n == 4 { p[3] } else { 0.0 })
      } else if x < p[4] {
        p[3] * x + (if n == 7 { p[6] } else { 0.0 })
      } else {
        @math.pow(base, p[0]) + (if n == 7 { p[5] } else { 0.0 })
      }
      y.clamp(min=0.0, max=1.0)
    }
  }
}

///|
/// Use Off for the default DNG matrices or select the AsShot or Current
/// ICC profile in IFD 0. ICC rendering requires the SRGB stage without
/// a white balance override, DNG look or highlight recovery.
///
/// ```mbt check
/// test {
///   let raw = @moondng.decode(example_dng())
///   let mode : @moondng.IccMode = if raw.meta.current_icc is Some(_) {
///     Current
///   } else {
///     Off
///   }
///   assert_eq(raw.develop(icc=mode).stage, @moondng.SRGB)
/// }
/// ```
#derive(Eq, Debug)
pub(all) enum IccMode {
  Off
  AsShot
  Current
}

///|
priv struct EmbeddedIcc {
  shot : IccProfile?
  current : IccProfile?
  warnings : Array[String]
}

///|
fn Ifd::embedded_icc(
  root : Ifd,
  planes : Int32,
  colors : Array[Int32],
  issues : Array[CompatibilityIssue],
) -> EmbeddedIcc raise DngError {
  let warnings = []
  fn read(tag : Int32) -> IccProfile? raise DngError {
    // ICC is opt-in. Keep the reason for an explicit request, and do
    // not lose the other profile or the normal camera color path.
    let decoded = root.icc_profile(tag, planes, issues~) catch {
      Invalid(message) => {
        let field = if tag == 50831 {
          "AsShotICCProfile"
        } else {
          "CurrentICCProfile"
        }
        issues.push({ field, message, })
        warnings.push("tag \{tag}: \{message}")
        None
      }
      Unsupported(reason) => {
        warnings.push("tag \{tag}: \{reason}")
        None
      }
      e => raise e
    }
    // The demosaicer exposes RGB in physical order. Restore the original
    // device order before the ICC transform (including PreProfileMatrix).
    if decoded is Some(p) && rgb_filters(colors) && colors != [0, 1, 2] {
      let pre = p.info.pre_matrix
      let order = [0, 0, 0]
      for i, c in colors {
        order[c] = i
      }
      let matrix = Array::makei(3 * p.info.channels, i => {
        let col = order[i % 3]
        if pre.is_empty() {
          if i / 3 == col {
            1.0
          } else {
            0.0
          }
        } else {
          pre[i / 3 * 3 + col]
        }
      })
      return Some({ ..p, input_matrix: matrix, })
    }
    decoded
  }
  let shot = read(50831)
  let current = read(50833)
  { shot, current, warnings, }
}

///|
fn EmbeddedIcc::select(
  self : EmbeddedIcc,
  mode : IccMode,
) -> IccProfile? raise DngError {
  if mode == Off {
    return None
  }
  let (profile, tag) = if mode == AsShot {
    (self.shot, 50831)
  } else {
    (self.current, 50833)
  }
  if profile is None {
    for warning in self.warnings {
      if warning.has_prefix("tag \{tag}:") {
        raise Unsupported(warning)
      }
    }
    raise InvalidOption("no embedded ICC profile in tag \{tag}")
  }
  profile
}
