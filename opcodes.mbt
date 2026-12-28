// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// Lists 1, 2 and 3 operate on stored codes, linear sensor values and
// reconstructed camera planes. Select once per file, never per pixel.
priv struct Lens {
  full : OpcodePlan
  required : OpcodePlan
  lists : Array[Array[OpcodeInfo]]
  fallback_error : (Int32, DngError)?
}

///|
priv struct OpcodePlan {
  stored : Array[Correction]
  linear : Array[Correction]
  rgb : Array[Correction]
  mut bounds : Rect
  mut sensor : Rect
  mut raw : Rect
}

///|
fn OpcodePlan::new(frame : Rect) -> OpcodePlan {
  { stored: [], linear: [], rgb: [], bounds: frame, sensor: frame, raw: frame, }
}

///|
fn Lens::select(
  self : Lens,
  optional : Bool,
  sensor~ : Bool = false,
) -> OpcodePlan raise DngError {
  if optional {
    return self.full
  }
  if self.fallback_error is Some((list, e)) && (list < 2 || !sensor) {
    raise e
  }
  self.required
}

///|
priv enum Correction {
  Repair(BadPixels, Rect)
  Trim(Rect)
  Deform(Warp, Rect)
  Radial(Vignette)
  Multiply(GainMap)
  Curve(MapPolynomial)
  Lookup(OpArea, FixedArray[UInt16])
  Axis(OpArea, FixedArray[Double], Bool, Bool)
}

///|
fn Rect::raster(self : Rect) -> Rect {
  { ..self, x: 0, y: 0, }
}

///|
// Each trim resets the local origin. Keep absolute offsets for probes.
fn OpcodePlan::append(self : OpcodePlan, list : Int32, op : Correction) -> Unit {
  if op is Trim(rect) {
    self.bounds = {
      ..rect,
      x: self.bounds.x + rect.x,
      y: self.bounds.y + rect.y,
    }
  }
  match list {
    0 => self.stored.push(op)
    1 => self.linear.push(op)
    _ => self.rgb.push(op)
  }
}

///|
fn Tiff::opcode(
  self : Tiff,
  kind : Int32,
  pos : Int32,
  n : Int32,
  frame : Rect,
  channels : Int32,
  bayer : Bool,
  mono~ : Bool,
  required : Bool,
  site_budget : Ref[Int32],
  linear_u16~ : Bool,
) -> Correction? raise DngError {
  let effect : Correction = match kind {
    1 | 2 | 14 => {
      guard self.warp(pos, n, frame, required, channels, kind~) is Some(w) else {
        return None
      }
      Deform(w, frame)
    }
    3 => Radial(self.vignette(pos, n, frame))
    4 if bayer || mono =>
      Repair(self.bad_pixels_constant(pos, n, required, mono~), frame)
    5 if bayer || mono =>
      Repair(
        self.bad_pixels_list(
          pos,
          n,
          frame.width,
          frame.height,
          required,
          site_budget,
          mono~,
        ),
        frame,
      )
    6 => {
      guard n == 16 else { raise Invalid("invalid TrimBounds size") }
      let top = self.word(pos)
      let left = self.word(pos + 4)
      let bottom = self.word(pos + 8)
      let right = self.word(pos + 12)
      guard top >= 0 &&
        left >= 0 &&
        bottom > top &&
        right > left &&
        bottom <= frame.height &&
        right <= frame.width else {
        raise Invalid("invalid TrimBounds rectangle")
      }
      Trim({ x: left, y: top, width: right - left, height: bottom - top, })
    }
    7 => {
      guard n >= 36 else { raise Invalid("truncated MapTable") }
      let a = self.op_area(pos, channels)
      let count = self.word(pos + 32)
      guard count > 0 && count <= 65536 && n == 36 + 2 * count else {
        raise Invalid("invalid MapTable size")
      }
      let table = FixedArray::makei(count, i => {
        self.short(pos + 36 + 2 * i).to_uint16()
      })
      Lookup(a, table)
    }
    8 => Curve(self.polynomial(pos, n, channels))
    9 => Multiply(self.gain_map(pos, n, channels))
    10 | 11 | 12 | 13 => {
      guard n >= 36 else { raise Invalid("truncated row or column opcode") }
      let a = self.op_area(pos, channels)
      let rows = kind == 10 || kind == 12
      let count = self.word(pos + 32)
      let expected = if rows {
        1 + (a.bottom - a.top - 1) / a.row_pitch
      } else {
        1 + (a.right - a.left - 1) / a.col_pitch
      }
      guard count == expected && count <= (n - 36) / 4 && n == 36 + 4 * count else {
        raise Invalid("invalid row or column opcode count")
      }
      let values = FixedArray::make(count, 0.0)
      for i in 0..<count {
        let v = Float::reinterpret_from_int(self.word(pos + 36 + 4 * i)).to_double()
        guard v.is_finite() else {
          raise Invalid("non-finite row or column value")
        }
        // Delta is in the stage's sample units. dng_validate uses
        // unsigned 16-bit stages after linearizing up to 16-bit codes
        // and floating-point stages for wider and floating-point RAW.
        // A scale factor, by contrast, is always dimensionless.
        values[i] = if kind <= 11 && linear_u16 { v / 65535.0 } else { v }
      }
      Axis(a, values, rows, kind >= 12)
    }
    _ => return None
  }
  Some(effect)
}

///|
fn Ifd::lens(
  self : Ifd,
  active : Rect,
  width : Int32,
  height : Int32,
  planes~ : Int32,
  bayer~ : Bayer,
  bits~ : Int32,
  linear_u16~ : Bool,
  color_planes~ : Int32,
) -> Lens raise DngError {
  let be = Tiff::{ data: self.file.data, le: false, }
  let stored = Rect::{ x: 0, y: 0, width, height, }
  let full = OpcodePlan::new(stored)
  let required = OpcodePlan::new(stored)
  let lists : Array[Array[OpcodeInfo]] = [[], [], []]
  let site_budget = Ref(1_000_000)
  let mut fallback_error : (Int32, DngError)? = None
  for list, tag in [51008, 51009, 51022] {
    let channels = if list == 2 { color_planes } else { planes }
    if list == 1 {
      for plan in [full, required] {
        plan.raw = plan.bounds
        guard active.x + active.width <= plan.raw.width &&
          active.y + active.height <= plan.raw.height else {
          raise Invalid("ActiveArea outside TrimBounds")
        }
        plan.bounds = active.raster()
      }
    } else if list == 2 {
      for plan in [full, required] {
        plan.sensor = plan.bounds
      }
    }
    if !self.entries.contains(tag) {
      continue
    }
    // Some Android writers declare the opaque payload BYTE instead of UNDEFINED.
    let (_, n, start) = self.field(tag, [7, 1])
    guard n >= 4 else { raise Invalid("truncated opcode list") }
    let count = be.word(start)
    guard count >= 0 && count <= (n - 4) / 16 else {
      raise Invalid("invalid opcode count")
    }
    guard count <= 1024 && n <= 16 * 1024 * 1024 else {
      raise Unsupported("opcode list too large")
    }
    let end = start + n
    let mut pos = start + 4
    let mut previous_optional_14 = false
    for _ in 0..<count {
      guard pos <= end - 16 else { raise Invalid("truncated opcode") }
      let kind = be.word(pos)
      let version = be.word(pos + 4).reinterpret_as_uint()
      let flags = be.word(pos + 8).reinterpret_as_uint()
      let length = be.word(pos + 12)
      pos += 16
      guard length >= 0 && length <= end - pos else {
        raise Invalid("invalid opcode length")
      }
      // Even the editable preview is derived from a full quality render,
      // so bit 1 never exempts a required operation here (p. 105).
      let mandatory = (flags & 1U) == 0U
      let fallback = previous_optional_14 && (kind == 1 || kind == 2)
      fn parse(frame : Rect) -> Correction? raise DngError {
        let op = if version <= 0x01070100U {
          // For LinearRaw the SDK checks the actual stage buffer, even for
          // an optional repair. An 8-bit input becomes 16-bit at list 2.
          if kind is (4 | 5) &&
            bayer == NoCFA &&
            (channels != 1 || !linear_u16 || (list == 0 && bits <= 8)) {
            raise Unsupported(
              "LinearRaw bad-pixel repair requires one 16-bit plane",
            )
          }
          be.opcode(
            kind,
            pos,
            length,
            frame,
            channels,
            bayer.is_bayer() && list != 2,
            mono=bayer == NoCFA,
            mandatory,
            site_budget,
            linear_u16=list != 0 && linear_u16,
          )
        } else {
          None
        }
        if mandatory && op is None {
          raise Unsupported(
            "required DNG opcode \{kind.reinterpret_as_uint()} in tag \{tag}",
          )
        }
        op
      }
      let frame = full.bounds.raster()
      let op = if fallback { None } else { parse(frame) }
      let applied = op is Some(_)
      if op is Some(effect) {
        full.append(list, effect)
      }
      // When an optional trim changes the dimensions, optical centers,
      // warp validity and bad-pixel strides all depend on the selected path.
      // Never let a suppressed fallback fail normal processing.
      let alternate = if mandatory {
        let other = required.bounds.raster()
        if fallback || (other != frame && (kind <= 6 || kind == 14)) {
          parse(other) catch {
            e => {
              if fallback_error is None {
                fallback_error = Some((list, e))
              }
              None
            }
          }
        } else {
          op
        }
      } else {
        None
      }
      if alternate is Some(effect) {
        required.append(list, effect)
      }
      lists[list].push({
        id: kind.reinterpret_as_uint(),
        version,
        flags,
        applied,
        required_only: alternate is Some(_),
      })
      previous_optional_14 = applied && !mandatory && kind == 14
      pos += length
    }
    guard pos == end else { raise Invalid("invalid opcode list length") }
  }
  { full, required, lists, fallback_error, }
}
