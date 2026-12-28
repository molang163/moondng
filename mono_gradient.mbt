// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// The SDK scores each direction by differences between nearby pairs.
// Combine the two endpoints of every direction within 50% of the best.
// A split correction on a high-contrast line can make a pair sum negative.
// Preserve the SDK's unsigned averaging before clamping to the local range.
fn mono_estimate(directions : Array[(Int32, Int32)]) -> Int32 {
  let mut best = directions[0].0
  for (gradient, _) in directions {
    best = best.min(gradient)
  }
  let mut sum = 0
  let mut n = 0
  for (gradient, pair) in directions {
    if gradient * 2 <= best * 3 {
      sum += pair
      n += 2
    }
  }
  ((sum + n / 2).reinterpret_as_uint() / n.reinterpret_as_uint()).reinterpret_as_int()
}

///|
// For an isolated point compare the two axes and two diagonals on a 5x5
// stencil. A position rc denotes row r and column c, with the defect at 22.
fn mono_point_estimate(
  diagonal : Bool,
  pixel : (Int32, Int32) -> Int32,
) -> Int32 {
  let directions = []
  for mirror in [false, true] {
    fn axis(k : Int32) -> Int32 {
      let x = k % 10 - 2
      let y = k / 10 - 2
      if mirror {
        pixel(y, x)
      } else {
        pixel(x, y)
      }
    }
    fn diag(k : Int32) -> Int32 {
      let x = k % 10 - 2
      pixel(if mirror { -x } else { x }, k / 10 - 2)
    }
    fn a(i : Int32, j : Int32) -> Int32 {
      (axis(i) - axis(j)).abs()
    }
    fn d(i : Int32, j : Int32) -> Int32 {
      (diag(i) - diag(j)).abs()
    }
    let straight = a(2, 42) +
      a(11, 31) +
      a(13, 33) +
      a(1, 21) +
      a(21, 41) +
      a(3, 23) +
      a(23, 43)
    let oblique = d(11, 33) +
      d(2, 24) +
      d(20, 42) +
      d(1, 23) +
      d(21, 43) +
      d(10, 32) +
      d(12, 34)
    directions.push(
      (straight + (if diagonal { 0 } else { a(12, 32) }), axis(2) + axis(42)),
    )
    if diagonal {
      directions.push((oblique, diag(11) + diag(33)))
    } else {
      directions.push((oblique + d(0, 44), diag(0) + diag(44)))
    }
  }
  mono_estimate(directions)
}

///|
// A thin, isolated column uses seven directions in a 9x9 stencil centered
// at 44. Reflect across the column for the three opposite slopes. Rows
// use the same stencil with transposed input and the original output site.
fn mono_line_estimate(
  diagonal : Bool,
  pixel : (Int32, Int32) -> Int32,
) -> Int32 {
  let directions = []
  let mut low = 0
  let mut high = 65535
  for mirror in [false, true] {
    fn p(k : Int32) -> Int32 {
      let x = k % 10 - 4
      pixel(if mirror { -x } else { x }, k / 10 - 4)
    }
    fn d(i : Int32, j : Int32) -> Int32 {
      (p(i) - p(j)).abs()
    }
    fn add(i : Int32, j : Int32, score : Int32, split : Int32) -> Unit {
      directions.push((score + d(i, j), p(i) + p(j) + 2 * split))
    }
    if diagonal {
      // Estimate the offset between the two alternating diagonal grids.
      fn row(r : Int32) -> Int32 {
        p(r + 1) + p(r + 3) + p(r + 5) + p(r + 7)
      }
      let even = (p(22) + p(26) + p(62) + p(66)) * 4 + (p(42) + p(46)) * 8
      let odd = row(10) + row(70) + 3 * (row(30) + row(50))
      let split = (even - odd + 16) >> 5
      add(
        13,
        75,
        d(15, 46) + d(22, 53) + d(35, 66) + d(42, 73) + d(3, 65) + d(23, 85),
        split,
      )
      add(
        33,
        55,
        d(22, 55) + d(33, 66) + d(13, 35) + d(53, 75) + d(23, 45) + d(43, 65),
        split,
      )
      add(
        31,
        57,
        d(33, 46) + d(35, 48) + d(40, 53) + d(42, 55) + d(30, 56) + d(32, 58),
        split,
      )
      if !mirror {
        add(
          42,
          46,
          d(42, 46) + d(33, 35) + d(53, 55) + d(23, 25) + d(43, 45) + d(63, 65),
          0,
        )
        low = (p(33).min(p(35)).min(p(53)).min(p(55)) + split).clamp(
          min=0,
          max=65535,
        )
        high = (p(33).max(p(35)).max(p(53)).max(p(55)) + split).clamp(
          min=0,
          max=65535,
        )
      }
    } else {
      add(2, 86, d(13, 55) + d(33, 75) + d(3, 45) + d(23, 65) + d(43, 85), 0)
      add(22, 66, d(13, 35) + d(33, 55) + d(53, 75) + d(23, 45) + d(43, 65), 0)
      add(20, 68, d(31, 55) + d(33, 57) + d(23, 47) + d(32, 56) + d(41, 65), 0)
      if !mirror {
        add(42, 46, d(33, 35) + d(53, 55) + d(32, 36) + d(52, 56), 0)
        low = p(42).min(p(46))
        high = p(42).max(p(46))
      }
    }
  }
  mono_estimate(directions).clamp(min=low, max=high)
}
