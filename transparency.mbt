// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// Coverage at the input of an opcode. Undo only the geometry preceding
// this instruction. Lists 2 and 3 start inside the trimmed ActiveArea.
fn Opacity::before(
  self : Opacity,
  ops : Array[Correction],
  index : Int32,
  stored : Bool,
  linear : Bool,
) -> (Int32, Int32) -> Double {
  let prior = ops[:index]
    .to_owned()
    .filter(op => op is (Trim(_) | Deform(_, _)))
  if stored {
    return (x, y) => {
      let p = WarpPoint::{ u: x.to_double(), v: y.to_double(), }.backwards(
        prior,
        self.channel,
      )
      self.plane.weight(p.u + 0.5, p.v + 0.5)
    }
  }
  let plan = if linear {
    { ..self.plan, linear: prior, }
  } else {
    { ..self.plan, rgb: prior, }
  }
  let layer = { ..self, plan, sensor: linear, }
  (x, y) => layer.at(x, y)
}

///|
// Cubic interpolation is linear in the input. Filter alpha and color
// times alpha on exactly the same stencil, removing the weight again
// before applying the next opcode. Zero or negative lobes have no color.
fn unpremultiply(value : Double, alpha : Double) -> Double {
  if alpha > 0.0 {
    value / alpha
  } else {
    0.0
  }
}

///|
// Fill a run of undefined samples from the nearest endpoint of the
// same CFA phase. A whole missing row is handled by the vertical pass.
fn extend_phase(
  values : FixedArray[Double],
  first : Int32,
  end : Int32,
  step : Int32,
  last_pass : Bool,
) -> Unit {
  let mut gap = first
  let mut previous = -1
  for i = first; i < end; i = i + step {
    if values[i] < 0.0 {
      continue
    }
    for j = gap; j < i; j = j + step {
      values[j] = if previous >= 0 && j - previous <= i - j {
        values[previous]
      } else {
        values[i]
      }
    }
    previous = i
    gap = i + step
  }
  if previous >= 0 || last_pass {
    let fill = if previous >= 0 { values[previous] } else { 0.0 }
    for j = gap; j < end; j = j + step {
      values[j] = fill
    }
  }
}

///|
// DNG p. 16: a zero-coverage value is undefined. Demosaicers read
// neighborhoods across a panorama edge. Extend only those missing
// sites in the scratch mosaic, never premultiply a semi-transparent
// photosite before white balance or change any stored sensor sample.
fn Opacity::extend_cfa(self : Opacity, values : FixedArray[Double]) -> Unit {
  let layer = { ..self, sensor: true, }
  let w = self.plan.sensor.width
  let h = self.plan.sensor.height
  let dy = self.meta.cfa_repeat_dim[0]
  let dx = self.meta.cfa_repeat_dim[1]
  let mut missing = false
  for y in 0..<h {
    let mut gap = false
    for x in 0..<w {
      if layer.at(x, y) == 0.0 {
        values[y * w + x] = -1.0
        gap = true
      }
    }
    if gap {
      missing = true
      for x in 0..<dx.min(w) {
        extend_phase(values, y * w + x, (y + 1) * w, dx, false)
      }
    }
  }
  if missing {
    for x in 0..<w {
      for y in 0..<dy.min(h) {
        extend_phase(values, y * w + x, h * w, w * dy, true)
      }
    }
  }
}
