// SPDX-License-Identifier: Apache-2.0

///|
/// The picture on the start page shows what this program is for. On its left
/// it is what a sensor sees, one color in every photosite. Towards the right
/// the photosites dissolve into the photograph.
priv struct Hero {
  mut columns : Int32
  mut rows : Int32
  /// RGBA of all photosites.
  mut cells : FixedArray[Int32]
  /// Where each photosite gives way, from 0 on the left to 1 on the right.
  mut turns : FixedArray[Double]
  /// The place of the change now, and where it is heading.
  mut edge : Double
  mut goal : Double
  mut running : Bool
}

///|
let hero : Hero = {
  columns: 0,
  rows: 0,
  cells: [],
  turns: [],
  edge: 1.3,
  goal: 0.46,
  running: false,
}

///|
/// Look at the photograph through a red, green, green and blue pattern.
fn Hero::measure(self : Hero, box : Js, photo : Js) -> Unit {
  let width = box.box_width()
  let height = box.box_height()
  if width < 1.0 || height < 1.0 {
    return
  }
  let size = (width / 110.0).clamp(min=5.0, max=7.0)
  let columns = (width / size).round().to_int()
  let rows = (height / size).round().to_int()
  let seen = shrink(photo, columns, rows)
  self.columns = columns
  self.rows = rows
  self.cells = FixedArray::make(columns * rows * 4, 0)
  self.turns = FixedArray::make(columns * rows, 0.0)
  let mut seed : UInt32 = 7
  for y in 0..<rows {
    for x in 0..<columns {
      let i = y * columns + x
      let filter = y % 2 + x % 2
      let value = seen[i * 4 + filter].to_double() / 255.0
      // Pure red, green and blue would hide the clouds behind a flag.
      let light = @math.pow(value, 0.9) * 225.0 + 14.0
      let glow = if filter == 1 { 0.44 } else { 0.36 }
      for c in 0..<3 {
        let part = if c != filter { glow } else if c == 1 { 0.82 } else { 1.0 }
        self.cells[i * 4 + c] = (light * part).to_int()
      }
      seed = seed * 1664525 + 1013904223
      let chance = (seed >> 16).reinterpret_as_int().to_double() / 65535.0
      self.turns[i] = (x.to_double() + 0.5) / columns.to_double() +
        (chance - 0.5) * 0.5
    }
  }
}

///|
fn Hero::draw(self : Hero, screen : Js) -> Unit {
  if self.columns == 0 {
    return
  }
  screen.resize(self.columns, self.rows)
  for i, turn in self.turns {
    // Every photosite fades for a moment instead of vanishing.
    let left = ((self.edge - turn) * 9.0).clamp(min=0.0, max=1.0)
    self.cells[i * 4 + 3] = (left * 255.0).to_int()
  }
  screen.put(bytes_of(self.cells), 0, 0, self.columns)
}

///|
fn Hero::step(self : Hero, screen : Js) -> Unit {
  let gap = self.goal - self.edge
  if gap.abs() < 0.002 || !page().matches(":not(.open)") {
    self.edge = self.goal
    self.running = false
  } else {
    self.edge += gap * 0.055
    next_frame(() => self.step(screen))
  }
  self.draw(screen)
}

///|
fn Hero::head_for(self : Hero, screen : Js, goal : Double) -> Unit {
  self.goal = goal
  if calm() {
    self.edge = goal
    self.draw(screen)
  } else if !self.running {
    self.running = true
    next_frame(() => self.step(screen))
  }
}

///|
fn start_hero() -> Unit {
  let box = by_id("hero")
  let photo = by_id("hero-photo")
  let screen = by_id("hero-sensor")
  let rest = hero.goal
  when_loaded(photo, () => {
    on_resize(box, () => {
      hero.measure(box, photo)
      hero.draw(screen)
    })
    hero.head_for(screen, rest)
  })
  // The change follows the pointer.
  box.on("pointermove", e => {
    let x = (e.num("clientX") - box.box_left()) / box.box_width()
    hero.head_for(screen, x * 1.5 - 0.25)
  })
  box.on("pointerleave", _ => hero.head_for(screen, rest))
}

///|
fn Hero::recover(self : Hero) -> Unit {
  if self.running || self.columns == 0 {
    return
  }
  let screen = by_id("hero-sensor")
  if screen.empty_bitmap() {
    // At the left edge the entire mosaic can be transparent by design.
    for i in 0..<self.turns.length() {
      if self.cells[i * 4 + 3] > 0 {
        self.draw(screen)
        break
      }
    }
  }
}
