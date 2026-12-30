// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// Raw references are in the filter's channel order and can be smaller
// than the canvas. A composited reference holds output colour instead.
priv struct Reference {
  pixels : Planes
  alpha : FixedArray[Float]
  raw : Bool
}

///|
priv struct Patch {
  src : Planes
  start : Int32
  x : Int32
  y : Int32
  w : Int32
  h : Int32
  mode : Int32
  clamp : Bool
}

///|
// K.3. Several destinations may refer to the same source rectangle.
// Use signed differences within each such list, in codestream order.
fn VFrame::read_patches(
  f : VFrame,
  refs : FixedArray[Reference?],
) -> Array[Patch] raise DecodeError {
  guard f.profile.extra.is_empty() else {
    raise Unsupported("patch extra channels")
  }
  let reader = f.parts[0]
  let area = f.width * f.height
  let limit = (1024 + area / 4).min(65536)
  let stream = reader.entropy(10, 0).start(reader, size=limit * 10)
  let patches = []
  let n = stream.read(0)
  guard n <= limit else { raise Unsupported("patch dictionary size") }
  let mut remaining = 16L * area.to_int64()
  for _ in 0..<n {
    let index = stream.read(1)
    guard index < 4 && refs[index] is Some(reference) && reference.raw else {
      raise Unsupported("patch reference")
    }
    let src = reference.pixels
    let u = stream.read(3)
    let v = stream.read(3)
    let w = stream.read(2) + 1
    let h = stream.read(2) + 1
    guard w > 0 &&
      h > 0 &&
      u <= src.w - w &&
      v <= src.h - h &&
      w <= f.width &&
      h <= f.height else {
      raise Unsupported("patch rectangle")
    }
    let count = stream.read(7) + 1
    guard count > 0 && count <= limit - patches.length() else {
      raise Unsupported("patch instances")
    }
    remaining -= (w * h).to_int64() * count.to_int64()
    guard remaining >= 0L else { raise Unsupported("patch work") }
    let mut x = 0
    let mut y = 0
    for i in 0..<count {
      if i == 0 {
        x = stream.read(4)
        y = stream.read(4)
      } else {
        x += unpack_signed(stream.read(6))
        y += unpack_signed(stream.read(6))
      }
      guard x >= 0 && y >= 0 && x <= f.width - w && y <= f.height - h else {
        raise Unsupported("patch destination")
      }
      let mode = stream.read(5)
      guard mode <= 3 else { raise Unsupported("patch blending") }
      let clamp = mode == 3 && stream.read(9) != 0
      if mode != 0 {
        patches.push({ src, start: v * src.w + u, x, y, w, h, mode, clamp, })
      }
    }
  }
  stream.finish()
  patches
}

///|
fn Patch::apply(p : Patch, image : Planes) -> Unit {
  if image.gray() {
    image.add_chroma()
  }
  if p.src.gray() {
    p.src.add_chroma()
  }
  for c in 0..<3 {
    let dst = image.data[c]
    let src = p.src.data[c]
    for y in 0..<p.h {
      let a = p.start + y * p.src.w
      let b = (p.y + y) * image.w + p.x
      if p.mode == 2 {
        for x in 0..<p.w {
          dst[b + x] += src[a + x]
        }
      } else if p.mode == 3 {
        for x in 0..<p.w {
          let v = src[a + x]
          let gain = if p.clamp { v.clamp(min=0.0F, max=1.0F) } else { v }
          dst[b + x] *= gain
        }
      } else {
        src.blit_to(dst, src_offset=a, dst_offset=b, len=p.w)
      }
    }
  }
}
