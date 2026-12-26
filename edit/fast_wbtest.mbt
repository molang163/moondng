// SPDX-License-Identifier: Apache-2.0

///|
fn worst(low : Double, high : Double, f : (Double) -> Double) -> Double {
  let mut most = 0.0
  for i in 0..<=20000 {
    most = most.max(f(low + (high - low) * i.to_double() / 20000.0).abs())
  }
  most
}

///|
test "logarithm and exponential stay within their stated error" {
  let log_error = worst(-14.0, 6.0, v => {
    let x = Float::from_double(@math.pow(2.0, v))
    log2f(x).to_double() - @math.log2(x.to_double())
  })
  assert_true(log_error < 1.1e-5)
  let exp_error = worst(-20.0, 20.0, v => {
    let x = Float::from_double(v)
    exp2f(x).to_double() / @math.pow(2.0, x.to_double()) - 1.0
  })
  assert_true(exp_error < 5.0e-6)
  assert_eq(log2f(1.0F), 0.0F)
  assert_eq(log2f(8.0F), 3.0F)
  assert_eq(exp2f(0.0F), 1.0F)
  assert_eq(exp2f(-3.0F), 0.125F)
  assert_true(exp2f(1000.0F).is_finite() && exp2f(-1000.0F) > 0.0F)
}

///|
test "cube root keeps the sign and is accurate over the working range" {
  let error = worst(-20.0, 8.0, v => {
    let x = Float::from_double(@math.pow(2.0, v))
    cbrtf(x).to_double() / @math.cbrt(x.to_double()) - 1.0
  })
  assert_true(error < 1.0e-4)
  assert_eq(cbrtf(0.0F), 0.0F)
  assert_eq(cbrtf(-0.5F), -cbrtf(0.5F))
}

///|
test "angles cover the full turn" {
  let error = worst(0.0, 0.9999, v => {
    let a = 2.0 * @math.PI * v
    let t = turns(
      Float::from_double(@math.sin(a)),
      Float::from_double(@math.cos(a)),
    ).to_double()
    let d = (t - v).abs()
    d.min(1.0 - d)
  })
  assert_true(error < 3.0e-6)
  assert_eq(turns(0.0F, 0.0F), 0.0F)
}

///|
test "the transfer function matches the definition" {
  let error = worst(-0.1, 1.2, v => {
    let x = Float::from_double(v)
    encode_table.at(x).to_double() -
    srgb_encode(x.to_double().clamp(min=0.0, max=1.0))
  })
  assert_true(error < 2.0e-6)
  for code in 0..<256 {
    let v = Float::from_double(srgb_decode(code.to_double() / 255.0))
    assert_eq((encode_table.at(v) * 255.0F + 0.5F).to_int(), code)
  }
}
