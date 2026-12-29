// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// TIFF 6.0 sections 20 and 21. ReferenceBlackWhite defines the coding
// range of each component. The luma weights act on gamma-encoded RGB.
priv struct Chroma {
  kr : Double
  kg : Double
  kb : Double
  range : Array[Double]
  scale : Array[Double]
  normal : Bool
  cosited : Bool
  sx : Int32
  sy : Int32
  nv16_offset : Int32
}

///|
// Some preview writers omit 530 but store one Y, Cb and Cr per pixel.
// Limit this inference to one complete full-size strip. Otherwise TIFF
// 6.0 p. 92 specifies 2x2 when the tag is absent.
fn Ifd::implied_444(self : Ifd, w : Int32, h : Int32, bits : Int32) -> Bool {
  !self.entries.contains(530) &&
  self.single_preview_strip() &&
  fits_image_size(w, h) &&
  (self.scalar(284, default=1) catch { _ => 0 }) == 1 &&
  (self.addresses(279, 1) catch { _ => [] }) ==
  [(w * h * 3 * (bits / 8)).to_uint64()]
}

///|
// DJI Osmo Action (#3214) tags a padded NV16 strip as TIFF 4:2:0.
// Each plane occupies an integer number of 16-row groups. The second
// starts with Cb,Cr pairs at the full vertical resolution.
fn Ifd::nv16_offset(
  self : Ifd,
  info : AuxiliaryInfo,
  make : String,
) -> Int32 raise DngError {
  let (w, h) = (info.width, info.height)
  guard make == "DJI" &&
    info.compression == 1 &&
    info.bits == 8 &&
    info.sample_format == 1 &&
    info.samples_per_pixel == 3 &&
    fits_image_size(w, h) &&
    w % 2 == 0 &&
    h % 2 == 0 &&
    self.single_preview_strip() &&
    self.scalar(278, default=0) == h &&
    self.scalar(284, default=1) == 1 &&
    self.scalar(531, default=1) == 2 &&
    self.entries.contains(530) &&
    self.ints(530, 2, types=[3]) == [2, 2] else {
    return 0
  }
  let uv = w * ((h + 15) / 16 * 16)
  if self.addresses(279, 1) == [(2 * uv).to_uint64()] {
    uv
  } else {
    0
  }
}

///|
fn Ifd::chroma(
  self : Ifd,
  info : AuxiliaryInfo,
  planar : Bool,
  make : String,
) -> Chroma raise DngError {
  let bits = info.bits
  let standard = [0.299, 0.587, 0.114]
  let k = self.numbers(529, 3, [5], default=standard)
  guard k[0] >= 0.0 &&
    k[1] > 0.0 &&
    k[2] >= 0.0 &&
    (k[0] + k[1] + k[2] - 1.0).abs() < 0.0001 else {
    raise Invalid("invalid YCbCrCoefficients")
  }
  let mid = (1 << (bits - 1)).to_double()
  let max = 2.0 * mid - 1.0
  let full = [0.0, max, mid, max, mid, max]
  let range = if bits == 8 &&
    self.nv21_bytes == 0 &&
    !planar &&
    self.single_preview_strip() &&
    self.preview_range_placeholder() {
    full
  } else {
    self.numbers(532, 6, [5, 4], default=full)
  }
  let scale = Array::makei(3, c => {
    let lo = range[2 * c]
    let hi = range[2 * c + 1]
    guard hi > lo && hi <= max else {
      raise Invalid("invalid ReferenceBlackWhite")
    }
    // TIFF uses a signed range of 127 at eight bits. Extend to the same
    // fraction of full scale for high-precision lossless DNG previews.
    (if c == 0 { 1.0 } else { (mid - 1.0) / max }) / (hi - lo)
  })
  let pos = self.scalar(531, default=1)
  // Some cameras use zero for unspecified (e.g. #7023).
  guard pos is (0 | 1 | 2) else { raise Invalid("invalid YCbCrPositioning") }
  // Packed JPEG gives the actual subsampling in its SOF marker.
  let plain = info.compression == 1 && self.nv21_bytes == 0
  let nv16_offset = if plain { self.nv16_offset(info, make) } else { 0 }
  let factors = if nv16_offset > 0 {
    [2, 1]
  } else if !planar &&
    (!plain || self.implied_444(info.width, info.height, bits)) {
    [1, 1]
  } else if self.entries.contains(530) {
    self.ints(530, 2, types=[3])
  } else {
    [2, 2]
  }
  guard factors.all(s => s is (1 | 2 | 4)) &&
    (!plain || factors[1] <= factors[0]) else {
    raise Invalid("invalid YCbCrSubSampling")
  }
  {
    kr: k[0],
    kg: k[1],
    kb: k[2],
    range,
    scale,
    normal: bits == 8 && k == standard && range == full,
    cosited: pos == 2,
    sx: factors[0],
    sy: factors[1],
    nv16_offset,
  }
}

///|
fn Chroma::rgb(
  self : Chroma,
  y : Double,
  u : Double,
  v : Double,
) -> (Double, Double, Double) {
  let y = (y - self.range[0]) * self.scale[0]
  let cb = (u - self.range[2]) * self.scale[1]
  let cr = (v - self.range[4]) * self.scale[2]
  let r = y + 2.0 * (1.0 - self.kr) * cr
  let b = y + 2.0 * (1.0 - self.kb) * cb
  let g = (y - self.kr * r - self.kb * b) / self.kg
  (
    r.clamp(min=0.0, max=1.0),
    g.clamp(min=0.0, max=1.0),
    b.clamp(min=0.0, max=1.0),
  )
}

///|
// Full-range JPEG RGB with 16 fractional bits and a single rounding
// step for green, including both chroma terms.
#inline
fn jpeg_rgb8(out : Samples, i : Int32, l : Int32, u : Int32, v : Int32) -> Unit {
  let cb = u - 128
  let cr = v - 128
  let r = l + ((91881 * cr + 32768) >> 16)
  let g = l + ((32768 - 22554 * cb - 46802 * cr) >> 16)
  let b = l + ((116130 * cb + 32768) >> 16)
  out[i] = r.clamp(min=0, max=255).to_uint16()
  out[i + 1] = g.clamp(min=0, max=255).to_uint16()
  out[i + 2] = b.clamp(min=0, max=255).to_uint16()
}

///|
// Each Cr,Cb pair is shared by the corresponding 2x2 luma cell.
fn unpack_nv21(data : BytesView, w : Int32, h : Int32) -> Samples {
  let n = w * h
  let out = make_samples(3 * n)
  for y in 0..<h {
    let row = n + y / 2 * w
    for x in 0..<w {
      let i = y * w + x
      let c = row + x / 2 * 2
      out[3 * i] = data[i].to_uint16()
      out[3 * i + 1] = data[c + 1].to_uint16()
      out[3 * i + 2] = data[c].to_uint16()
    }
  }
  out
}

///|
// For baseline DCT and NV21 we expose reconstructed RGB8 samples, including
// when TIFF stores three separate grayscale JPEG streams.
fn Chroma::convert8(self : Chroma, samples : Samples) -> Unit {
  for i = 0; i < samples.length(); i = i + 3 {
    let y = samples[i].to_int()
    let cb = samples[i + 1].to_int()
    let cr = samples[i + 2].to_int()
    if self.normal {
      jpeg_rgb8(samples, i, y, cb, cr)
    } else {
      let (r, g, b) = self.rgb(y.to_double(), cb.to_double(), cr.to_double())
      samples[i] = quantize(r, true, 255).to_uint16()
      samples[i + 1] = quantize(g, true, 255).to_uint16()
      samples[i + 2] = quantize(b, true, 255).to_uint16()
    }
  }
}

///|
// TIFF Technical Note 2, planar JPEG. SOFn expresses the actual dimensions
// of a separate chroma block, rounded up at a partial image edge.
fn Storage::jpeg_size(
  self : Storage,
  i : Int32,
  rows : Int32,
) -> (Int32, Int32) {
  if i >= self.blocks_per_plane && self.chroma is Some(k) {
    ((self.width + k.sx - 1) / k.sx, (rows + k.sy - 1) / k.sy)
  } else {
    (self.width, rows)
  }
}

///|
// TIFF p. 92: cosited samples lie on the first luma site of a group.
// Centered samples are shifted by half the group size minus half a pixel.
fn chroma_sample(
  x : Double,
  y : Double,
  w : Int32,
  h : Int32,
  read : (Int32) -> Int32,
) -> Int32 {
  let x = x.clamp(min=0.0, max=(w - 1).to_double())
  let y = y.clamp(min=0.0, max=(h - 1).to_double())
  let u = x.to_int()
  let v = y.to_int()
  let fx = x - u.to_double()
  let fy = y - v.to_double()
  let i = v * w + u
  let j = (v + 1).min(h - 1) * w + u
  let step = if u + 1 < w { 1 } else { 0 }
  let top = read(i).to_double() * (1.0 - fx) + read(i + step).to_double() * fx
  let bot = read(j).to_double() * (1.0 - fx) + read(j + step).to_double() * fx
  (top * (1.0 - fy) + bot * fy + 0.5).to_int()
}

///|
fn Chroma::expand_into(
  self : Chroma,
  samples : Samples,
  w : Int32,
  h : Int32,
  width : Int32,
  height : Int32,
  dst : Samples,
  step~ : Int32 = 1,
  channel~ : Int32 = 0,
) -> Unit {
  let d = if self.cosited { 0.0 } else { 0.5 }
  let read = i => samples[i].to_int()
  for y in 0..<height {
    let v = (y.to_double() + d) / self.sy.to_double() - d
    for x in 0..<width {
      let u = (x.to_double() + d) / self.sx.to_double() - d
      dst[(y * width + x) * step + channel] = chroma_sample(u, v, w, h, read).to_uint16()
    }
  }
}

///|
// TIFF 6.0 pp. 91–93. Chunky cells contain sx*sy luma samples followed
// by Cb and Cr. In planar files only the two chroma planes are smaller.
// Collect chroma across the entire image before interpolating at seams.
fn Chroma::unpack_cells(
  self : Chroma,
  file : Tiff,
  layout : Storage,
  info : AuxiliaryInfo,
) -> Samples {
  let (w, h) = (info.width, info.height)
  let (sx, sy) = (self.sx, self.sy)
  let (cw, ch) = (w / sx, h / sy)
  let step = info.bits / 8
  let dst = make_samples(3 * w * h)
  let cb = make_samples(cw * ch)
  let cr = make_samples(cw * ch)
  fn read(pos : Int32) -> UInt16 {
    if step == 1 {
      file.data[pos].to_uint16()
    } else {
      file.short(pos).to_uint16()
    }
  }
  for i, start in layout.offsets {
    let index = i % layout.blocks_per_plane
    let x = index % layout.across * layout.width
    let y = index / layout.across * layout.height
    let width = layout.width.min(w - x)
    let rows = layout.height.min(h - y)
    if self.nv16_offset > 0 {
      let uv = start + self.nv16_offset
      for j in 0..<(w * h) {
        dst[j * 3] = read(start + j)
      }
      for j in 0..<(cw * ch) {
        cb[j] = read(uv + 2 * j)
        cr[j] = read(uv + 2 * j + 1)
      }
    } else if layout.block_planes == 1 {
      let plane = i / layout.blocks_per_plane
      if plane == 0 {
        for r in 0..<rows {
          let pos = start + r * layout.width * step
          for c in 0..<width {
            dst[((y + r) * w + x + c) * 3] = read(pos + c * step)
          }
        }
      } else {
        let samples = if plane == 1 { cb } else { cr }
        for r in 0..<(rows / sy) {
          file.unpack_row(
            start + r * (layout.width / sx) * step,
            info.bits,
            samples,
            (y / sy + r) * cw + x / sx,
            width / sx,
          )
        }
      }
    } else {
      let cell = (sx * sy + 2) * step
      for r in 0..<(rows / sy) {
        let row = start + r * (layout.width / sx) * cell
        for c in 0..<(width / sx) {
          let mut pos = row + c * cell
          for dy in 0..<sy {
            let base = (y + r * sy + dy) * w + x + c * sx
            for dx in 0..<sx {
              dst[(base + dx) * 3] = read(pos)
              pos += step
            }
          }
          let j = (y / sy + r) * cw + x / sx + c
          cb[j] = read(pos)
          cr[j] = read(pos + step)
        }
      }
    }
  }
  self.expand_into(cb, cw, ch, w, h, dst, step=3, channel=1)
  self.expand_into(cr, cw, ch, w, h, dst, step=3, channel=2)
  dst
}
