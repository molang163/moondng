// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// ISO/IEC 18181-1, I.2.5. Binary32 constants in entropy decoding order
// (Y, X, B). Each triplet describes one family of transforms.
let default_bands : FixedArray[FixedArray[Float]] = [
  // 8x8
  [560.0F, 0.0F, -0.3F, -0.3F, -0.3F, -0.3F],
  [3150.0F, 0.0F, -0.4F, -0.4F, -0.4F, -2.0F],
  [512.0F, -2.0F, -1.0F, 0.0F, -1.0F, -2.0F],
  // Hornuss
  [60.0F, 864.0F, 864.0F],
  [280.0F, 3160.0F, 3160.0F],
  [18.0F, 200.0F, 200.0F],
  // 2x2
  [960.0F, 640.0F, 320.0F, 180.0F, 140.0F, 120.0F],
  [3840.0F, 2560.0F, 1280.0F, 640.0F, 480.0F, 300.0F],
  [640.0F, 320.0F, 128.0F, 64.0F, 32.0F, 16.0F],
  // 4x4
  [392.0F, 0.0F, 0.0F, 0.0F],
  [2200.0F, 0.0F, 0.0F, 0.0F],
  [112.0F, -0.25F, -0.25F, -0.5F],
  // 16x16
  [
    3191.4836F,
    -0.67424583F,
    -0.80745816F,
    -0.4492584F,
    -0.3586544F,
    -0.3132239F,
    -0.37615025F,
  ],
  [
    8996.873F,
    -1.3000778F,
    -0.4942453F,
    -0.43909377F,
    -0.6350102F,
    -0.9017726F,
    -1.6162099F,
  ],
  [
    1157.504F,
    -2.0531423F,
    -1.4F,
    -0.5068713F,
    -0.4270873F,
    -1.4856834F,
    -4.920914F,
  ],
  // 32x32
  [
    7305.7637F,
    -0.8041958F,
    -0.76330364F,
    -0.5566038F,
    -0.49785304F,
    -0.43699592F,
    -0.40180868F,
    -0.27321684F,
  ],
  [
    15718.408F,
    -1.025F,
    -0.98F,
    -0.9012F,
    -0.4F,
    -0.48819396F,
    -0.421064F,
    -0.27F,
  ],
  [
    3803.5317F,
    -3.0607336F,
    -2.041327F,
    -2.023565F,
    -0.54953897F,
    -0.4F,
    -0.4F,
    -0.3F,
  ],
  // 16x8
  [1448.1547F, -0.5F, -0.5F, -0.5F, -0.2F, -0.2F, -0.2F],
  [7240.7734F, -0.7F, -0.7F, -0.2F, -0.2F, -0.2F, -0.5F],
  [506.85413F, -1.4F, -0.2F, -0.5F, -0.5F, -1.5F, -3.6F],
  // 32x8
  [5089.1577F, -0.3200494F, -0.3536285F, -0.3034F, -0.61F, -0.5F, -0.5F, -0.6F],
  [
    16283.249F,
    -1.7812846F,
    -1.6309059F,
    -1.0382179F,
    -0.85F,
    -0.7F,
    -0.9F,
    -1.2360638F,
  ],
  [
    3397.7761F,
    -0.32132736F,
    -0.3450762F,
    -0.7034F,
    -0.9F,
    -1.0F,
    -1.0F,
    -1.1754606F,
  ],
  // 32x16
  [
    4798.964F,
    -0.6112531F,
    -0.8377079F,
    -0.7901486F,
    -0.26927274F,
    -0.38272768F,
    -0.22924222F,
    -0.20719099F,
  ],
  [
    13844.971F,
    -0.971138F,
    -0.658F,
    -0.42026F,
    -0.22712F,
    -0.2206F,
    -0.226F,
    -0.6F,
  ],
  [1807.2369F, -1.2F, -1.2F, -0.7F, -0.7F, -0.7F, -0.4F, -0.5F],
  // 4x8
  [764.36554F, -0.926302F, -0.967523F, -0.2784529F],
  [2198.0505F, -0.96269625F, -0.7619425F, -0.65511405F],
  [527.10754F, -1.4594386F, -1.4500821F, -1.5843723F],
  // AFV
  [1024.0F, 1024.0F, 50.0F, 50.0F, 50.0F, 58.0F, 0.0F, 0.0F, 0.0F],
  [3072.0F, 3072.0F, 256.0F, 256.0F, 256.0F, 414.0F, 0.0F, 0.0F, 0.0F],
  [384.0F, 384.0F, 12.0F, 12.0F, 12.0F, 22.0F, -0.25F, -0.25F, -0.25F],
  // 64x64
  [
    8380.191F,
    -0.30419582F,
    -0.36330363F,
    -0.3566038F,
    -0.34430745F,
    -0.33699593F,
    -0.30180866F,
    -0.27321684F,
  ],
  [
    23966.166F,
    -1.025F,
    -0.78F,
    -0.65012F,
    -0.19041574F,
    -0.20819396F,
    -0.421064F,
    -0.32733846F,
  ],
  [4493.024F, -1.2F, -1.2F, -0.8F, -0.7F, -0.7F, -0.4F, -0.5F],
  // 64x32
  [
    5597.3604F,
    -0.30419582F,
    -0.36330363F,
    -0.3566038F,
    -0.34430745F,
    -0.33699593F,
    -0.30180866F,
    -0.27321684F,
  ],
  [
    15358.898F,
    -1.025F,
    -0.78F,
    -0.65012F,
    -0.19041574F,
    -0.20819396F,
    -0.421064F,
    -0.32733846F,
  ],
  [2919.9617F, -1.2F, -1.2F, -0.8F, -0.7F, -0.7F, -0.4F, -0.5F],
  // 128x128
  [
    16760.383F,
    -0.30419582F,
    -0.36330363F,
    -0.3566038F,
    -0.34430745F,
    -0.33699593F,
    -0.30180866F,
    -0.27321684F,
  ],
  [
    47932.332F,
    -1.025F,
    -0.78F,
    -0.65012F,
    -0.19041574F,
    -0.20819396F,
    -0.421064F,
    -0.32733846F,
  ],
  [8986.048F, -1.2F, -1.2F, -0.8F, -0.7F, -0.7F, -0.4F, -0.5F],
  // 128x64
  [
    11194.721F,
    -0.30419582F,
    -0.36330363F,
    -0.3566038F,
    -0.34430745F,
    -0.33699593F,
    -0.30180866F,
    -0.27321684F,
  ],
  [
    30717.797F,
    -1.025F,
    -0.78F,
    -0.65012F,
    -0.19041574F,
    -0.20819396F,
    -0.421064F,
    -0.32733846F,
  ],
  [5839.9233F, -1.2F, -1.2F, -0.8F, -0.7F, -0.7F, -0.4F, -0.5F],
  // 256x256
  [
    33520.766F,
    -0.30419582F,
    -0.36330363F,
    -0.3566038F,
    -0.34430745F,
    -0.33699593F,
    -0.30180866F,
    -0.27321684F,
  ],
  [
    95864.664F,
    -1.025F,
    -0.78F,
    -0.65012F,
    -0.19041574F,
    -0.20819396F,
    -0.421064F,
    -0.32733846F,
  ],
  [17972.096F, -1.2F, -1.2F, -0.8F, -0.7F, -0.7F, -0.4F, -0.5F],
  // 256x128
  [
    22389.441F,
    -0.30419582F,
    -0.36330363F,
    -0.3566038F,
    -0.34430745F,
    -0.33699593F,
    -0.30180866F,
    -0.27321684F,
  ],
  [
    61435.594F,
    -1.025F,
    -0.78F,
    -0.65012F,
    -0.19041574F,
    -0.20819396F,
    -0.421064F,
    -0.32733846F,
  ],
  [11679.847F, -1.2F, -1.2F, -0.8F, -0.7F, -0.7F, -0.4F, -0.5F],
]

///|
fn bands(p : FixedArray[Float], first~ : Int32 = 0) -> FixedArray[Float] {
  let b = FixedArray::make(p.length() - first, p[first])
  for i in 1..<b.length() {
    let v = p[first + i]
    let change = if v > 0 { 1.0F + v } else { 1.0F / (1.0F - v) }
    b[i] = b[i - 1] * change
  }
  b
}

///|
fn band_value(b : FixedArray[Float], t : Float) -> Float {
  let d = t * Float::from_int(b.length() - 1)
  let i = d.to_int()
  if i >= b.length() - 1 {
    return b[b.length() - 1]
  }
  b[i] * @math.powf(b[i + 1] / b[i], d - Float::from_int(i))
}

///|
fn radial_weights(
  w : Int32,
  h : Int32,
  params : FixedArray[Float],
) -> FixedArray[Float] {
  let b = bands(params)
  let weight = FixedArray::make(w * h, 0.0F)
  let fx = 1.0F / Float::from_int(w - 1)
  let fy = 1.0F / Float::from_int(h - 1)
  for y in 0..<h {
    let v = Float::from_int(y) * fy
    for x in 0..<w {
      let u = Float::from_int(x) * fx
      let t = (u * u + v * v).sqrt() / 1.41421456F
      weight[y * w + x] = band_value(b, t)
    }
  }
  weight
}

///|
// In the interleaved AFV layout the even rows hold two 4x4 basis
// transforms. The odd rows belong to the 8-wide cosine transform.
fn afv_weights(
  p : FixedArray[Float],
  small : FixedArray[Float],
  wide : FixedArray[Float],
) -> FixedArray[Float] {
  let freq : FixedArray[Float] = [
    0, 0, 0.85177789, 5.37778436, 0, 0, 4.7347479, 5.44924538, 1.65982703, 4, 7.2757491,
    10.42322763, 2.6629323, 7.6306578, 8.962386, 12.971662,
  ]
  let b = bands(p, first=5)
  let result = FixedArray::make(64, 1.0F)
  for i in 0..<32 {
    result[i / 8 * 16 + 8 + (i & 7)] = wide[i]
  }
  for i in 0..<16 {
    let x = i & 3
    let y = i >> 2
    result[16 * y + 2 * x + 1] = small[i]
    if x >= 2 || y >= 2 {
      result[16 * y + 2 * x] = band_value(
        b,
        (freq[i] - freq[2]) / (freq[15] - freq[2] + 0.000001F),
      )
    }
  }
  result[8] = p[0]
  result[1] = p[1]
  result[16] = p[2]
  result[2] = p[3]
  result[18] = p[4]
  result
}

///|
fn matrix_weights(
  mode : Int32,
  w : Int32,
  h : Int32,
  p : FixedArray[Float],
  curve : FixedArray[Float],
  small_curve : FixedArray[Float],
) -> FixedArray[Float] {
  match mode {
    1 =>
      FixedArray::makei(64, i => {
        if i == 9 {
          p[2]
        } else if i == 1 || i == 8 {
          p[1]
        } else {
          p[0]
        }
      })
    2 =>
      FixedArray::makei(64, i => {
        let x = i & 7
        let y = i >> 3
        let size = if x >= 4 || y >= 4 {
          4
        } else if x >= 2 || y >= 2 {
          2
        } else {
          1
        }
        p[(size.ctz() << 1) + (if x >= size && y >= size { 1 } else { 0 })]
      })
    3 => {
      let small = radial_weights(4, 4, curve)
      let a = FixedArray::makei(64, i => small[(i >> 4 << 2) + ((i & 7) >> 1)])
      a[1] /= p[0]
      a[8] /= p[0]
      a[9] /= p[1]
      a
    }
    4 => {
      let wide = radial_weights(8, 4, curve)
      let a = FixedArray::makei(64, i => wide[(i >> 4 << 3) + (i & 7)])
      a[8] /= p[0]
      a
    }
    5 =>
      afv_weights(
        p,
        radial_weights(4, 4, small_curve),
        radial_weights(8, 4, curve),
      )
    _ => radial_weights(w, h, curve)
  }
}

///|
let first_weights : FixedArray[FixedArray[Float]] = [
  [
    0.0F, 0.0017857157F, 0.0017904768F, 0.0020441783F, 0.0023338278F, 0.0026645192F,
    0.0030420676F, 0.0034731133F, 0.0017857157F, 0.001785716F, 0.0018473724F, 0.0020886122F,
    0.0023722122F, 0.002699712F, 0.0030756146F, 0.0035059757F, 0.0017904768F, 0.0018473724F,
    0.0019982266F, 0.0022149722F, 0.0024845072F, 0.0028040458F, 0.0031757555F, 0.003604452F,
    0.0020441783F, 0.0020886122F, 0.0022149722F, 0.0024100873F, 0.0026645192F, 0.0029746795F,
    0.0033413812F, 0.0037683977F, 0.0023338278F, 0.0023722122F, 0.0024845072F, 0.0026645192F,
    0.0029068382F, 0.0032089923F, 0.0035716419F, 0.003998084F, 0.0026645192F, 0.002699712F,
    0.0028040458F, 0.0029746795F, 0.0032089923F, 0.0035059757F, 0.0038667743F, 0.0042947F,
    0.0030420676F, 0.0030756146F, 0.0031757555F, 0.0033413812F, 0.0035716419F, 0.0038667743F,
    0.0042286036F, 0.004660729F, 0.0034731133F, 0.0035059757F, 0.003604452F, 0.0037683977F,
    0.003998084F, 0.0042947F, 0.004660729F, 0.005100174F,
  ],
  [
    0.0F, 0.00031746057F, 0.00031854658F, 0.000377554F, 0.00044749113F, 0.0005303842F,
    0.0006286312F, 0.0007450786F, 0.00031746057F, 0.00031746062F, 0.000331586F, 0.00038811122F,
    0.00045695182F, 0.000539385F, 0.0006375355F, 0.00075413194F, 0.00031854658F,
    0.000331586F, 0.00036670428F, 0.0004184779F, 0.00048487642F, 0.0005662629F, 0.00066427846F,
    0.0007814045F, 0.000377554F, 0.00038811122F, 0.0004184779F, 0.0004663294F, 0.0005303842F,
    0.00061082945F, 0.00070903177F, 0.00082727504F, 0.00044749113F, 0.00045695182F,
    0.00048487642F, 0.0005303842F, 0.0005930215F, 0.00067320757F, 0.0007722942F,
    0.0009428688F, 0.0005303842F, 0.000539385F, 0.0005662629F, 0.00061082945F, 0.00067320757F,
    0.00075413194F, 0.00085507357F, 0.0012723245F, 0.0006286312F, 0.0006375355F,
    0.00066427846F, 0.00070903177F, 0.0007722942F, 0.00085507357F, 0.0011923184F,
    0.001791994F, 0.0007450786F, 0.00075413194F, 0.0007814045F, 0.00082727504F, 0.0009428688F,
    0.0012723245F, 0.001791994F, 0.002613319F,
  ],
  [
    0.0F, 0.0034018266F, 0.0059007513F, 0.008374341F, 0.011718751F, 0.011718759F,
    0.011968765F, 0.01698606F, 0.0034018266F, 0.004280852F, 0.0064091417F, 0.00886388F,
    0.011718752F, 0.011718759F, 0.012320629F, 0.017413978F, 0.0059007513F, 0.0064091417F,
    0.007886134F, 0.010351914F, 0.011718754F, 0.011718762F, 0.013408982F, 0.018736197F,
    0.008374341F, 0.00886388F, 0.010351914F, 0.011718752F, 0.011718759F, 0.011718766F,
    0.015336527F, 0.021072537F, 0.011718751F, 0.011718752F, 0.011718754F, 0.011718759F,
    0.011718764F, 0.013782934F, 0.018288977F, 0.025368163F, 0.011718759F, 0.011718759F,
    0.011718762F, 0.011718766F, 0.013782934F, 0.017413978F, 0.022557227F, 0.034232263F,
    0.011968765F, 0.012320629F, 0.013408982F, 0.015336527F, 0.018288977F, 0.022557227F,
    0.032079678F, 0.048214123F, 0.01698606F, 0.017413978F, 0.018736197F, 0.021072537F,
    0.025368163F, 0.034232263F, 0.048214123F, 0.07031212F,
  ],
]

///|
// Parameter order in the bitstream is X, Y, B. Keep it distinct from
// the Y, X, B order used to decode and synthesize the planes.
fn Reader::triples(
  self : Reader,
  n : Int32,
  scaled : Int32,
) -> FixedArray[FixedArray[Float]] raise DecodeError {
  let params = FixedArray::makei(3, _ => FixedArray::make(n, 0.0F))
  for k in 0..<3 {
    let row = params[if k < 2 { 1 - k } else { k }]
    for i in 0..<n {
      let v = self.half()
      row[i] = if i < scaled { v * 64.0F } else { v }
    }
  }
  params
}

///|
// Table I.5. Only the dequantization tables used by this image are
// retained, even when the encoder transmits a full set of matrices.
fn Reader::matrices(
  self : Reader,
  used : Int32,
  groups : Int32,
  model : Model?,
) -> FixedArray[FixedArray[Float]] raise DecodeError {
  let tables : FixedArray[FixedArray[Float]] = FixedArray::make(51, [])
  let standard = self.flag()
  let mut index = 0
  for shape in shapes {
    if shape.matrix != index {
      continue
    }
    let id = index
    index += 1
    let needed = (used & (1 << id)) != 0
    let w = 8 * shape.w.max(shape.h)
    let h = 8 * shape.w.min(shape.h)
    let kind = if standard { 0 } else { self.take(3) }
    guard kind == 0 || kind >= 6 || w == 8 else {
      raise Invalid("quantizer shape")
    }
    if kind == 0 && !needed {
      continue
    }
    if kind == 0 && id == 0 {
      for c in 0..<3 {
        tables[c] = first_weights[c]
      }
      continue
    }
    if kind == 0 && id == 9 {
      for c in 0..<3 {
        tables[27 + c] = FixedArray::makei(64, i => {
          wide_weights[c][(i >> 4 << 3) + (i & 7)]
        })
      }
      continue
    }
    if kind == 7 {
      let scale = self.half()
      let a = self.aux(model, 1 + 3 * groups + id, FixedArray::make(3, (w, h)))
      for k in 0..<3 {
        let row = FixedArray::makei(w * h, i => Float::from_int(a[k][i]) * scale)
        for v in row {
          guard v > 0 && v.is_finite() else { raise Invalid("raw quantizer") }
        }
        if needed {
          tables[3 * id + (if k < 2 { 1 - k } else { k })] = row
        }
      }
      continue
    }
    let mode = if kind == 0 {
      match id {
        1 | 2 | 3 => id
        9 => 4
        10 => 5
        _ => 6
      }
    } else {
      kind
    }
    let params = match kind {
      1 => self.triples(3, 3)
      2 => self.triples(6, 6)
      3 => self.triples(2, 2)
      4 => self.triples(1, 0)
      5 => self.triples(9, 6)
      _ => []
    }
    let curve = if kind >= 3 { self.triples(self.take(4) + 1, 1) } else { [] }
    let small = if kind == 5 { self.triples(self.take(4) + 1, 1) } else { [] }
    for c in 0..<3 {
      let defaults = default_bands[3 * id + c]
      let p = if kind != 0 && !params.is_empty() {
        params[c]
      } else if mode is (3 | 4) {
        [1.0F, 1.0F]
      } else {
        defaults
      }
      let radial = if !curve.is_empty() {
        curve[c]
      } else if mode == 5 {
        default_bands[27 + c]
      } else {
        defaults
      }
      let sub = if small.is_empty() { default_bands[9 + c] } else { small[c] }
      let a = matrix_weights(mode, w, h, p, radial, sub)
      for j in 0..<a.length() {
        let v = 1.0F / a[j]
        guard v > 0 && v.is_finite() else {
          raise Invalid("quantization weight")
        }
        a[j] = v
      }
      if needed {
        tables[3 * id + c] = a
      }
    }
  }
  tables
}

///|
let wide_weights : FixedArray[FixedArray[Float]] = [
  [
    0.0013082747F, 0.0015958189F, 0.0019465622F, 0.002374395F, 0.0029092964F, 0.0035715706F,
    0.004384606F, 0.005108413F, 0.0020798396F, 0.0021664093F, 0.00240917F, 0.00279271F,
    0.0033111242F, 0.003971613F, 0.004796454F, 0.005254456F, 0.003335561F, 0.0034088283F,
    0.0036285578F, 0.003996227F, 0.0045182193F, 0.0050477125F, 0.0053422223F, 0.0056750164F,
    0.005108413F, 0.005135511F, 0.0052160528F, 0.005348033F, 0.005528777F, 0.0057555865F,
    0.0060262126F, 0.006339097F,
  ],
  [
    0.00045494863F, 0.00055809785F, 0.00068463397F, 0.00083985913F, 0.0010069562F,
    0.0011955213F, 0.0014193978F, 0.0016724576F, 0.0007328938F, 0.0007642885F, 0.0008525133F,
    0.0009730716F, 0.0011221109F, 0.0013066111F, 0.0015301566F, 0.0017720053F, 0.0011290377F,
    0.0011497567F, 0.0012114655F, 0.0013133849F, 0.0014555095F, 0.0016319499F, 0.0018332489F,
    0.0020751746F, 0.0016724576F, 0.0016907053F, 0.0017455429F, 0.0018373415F, 0.001966973F,
    0.0021360568F, 0.002347164F, 0.0026039593F,
  ],
  [
    0.0018971462F, 0.0024919638F, 0.003273276F, 0.004299556F, 0.0056430493F, 0.0074037733F,
    0.009713872F, 0.012827554F, 0.0035847835F, 0.0037911758F, 0.0043862285F, 0.0053455816F,
    0.0066974834F, 0.008521267F, 0.010940033F, 0.014304103F, 0.0067630108F, 0.0069604064F,
    0.007560595F, 0.008591263F, 0.010107746F, 0.012248373F, 0.015249914F, 0.019262377F,
    0.012827554F, 0.0130925635F, 0.013904233F, 0.015314132F, 0.017413503F, 0.02034109F,
    0.024294244F, 0.029544163F,
  ],
]
