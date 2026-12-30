// SPDX-License-Identifier: Apache-2.0

///|
/// The first worker holds the decoded file. Every worker keeps a reduced
/// copy of the photograph and renders one band of the picture.
priv struct Pool {
  mut engine : Js
  // All workers, initialized workers, and those serving this photo.
  mut workers : Array[Js]
  ready : Array[Js]
  mut hands : Array[Js]
  mut starting : Int32
  mut join : ((Js) -> Unit)?
  mut last : Int32
  mut failure : String
  pending : Array[(String) -> Unit]
}

///|
let pool : Pool = {
  engine: nothing(),
  workers: [],
  ready: [],
  hands: [],
  starting: 0,
  join: None,
  last: 0,
  failure: "",
  pending: [],
}

///|
fn Pool::when_ready(
  self : Pool,
  act : () -> Unit,
  on_error? : (String) -> Unit,
) -> Unit {
  // Only a new selection should retry a failed worker group. Callers
  // already waiting for that group get its error, including a batch.
  if !self.failure.is_empty() && !self.workers.is_empty() {
    self.start()
  }
  if !self.ready.is_empty() {
    act()
  } else if !self.failure.is_empty() {
    page().mark("held", false)
    notice(self.failure)
  } else {
    self.pending.push(reason => {
      if reason.is_empty() {
        self.when_ready(act, on_error?)
      } else if on_error is Some(report) {
        report(reason)
      }
    })
  }
}

///|
/// A queued file selection can itself start another group of workers.
fn Pool::wake(self : Pool, reason : String) -> Unit {
  let pending = self.pending.copy()
  self.pending.clear()
  for act in pending {
    act(reason)
  }
}

///|
/// Bytes available for copies of the sensor data across workers.
fn replica_budget() -> Int32 {
  (if touch_screen() { 96 } else { 384 }) * 1024 * 1024
}

///|
/// A session check can ignore a late reply but cannot interrupt a worker
/// decoding a whole image in one block. On touch, abandon the unfinished
/// open so the next selection doesn't queue behind it.
fn Pool::prepare_switch(self : Pool, next : Frame) -> Unit {
  guard !self.hands.is_empty() &&
    !self.hands[0].measuring() &&
    !merge.running &&
    app.current is Some(previous) else {
    return
  }
  if touch_screen() && !view.ready && previous.error is None {
    self.start()
    return
  }
  // Each worker reads the whole file. Desktop heaps can retain both inputs
  // until a collection, and the phone's linear memories can never shrink.
  let workers = self.ready.length() + self.starting
  let inputs = (previous.file.num("size") + next.file.num("size")) *
    workers.to_double()
  let pixels = if previous.info is Some(info) {
    let bytes = if info.sample_type == "u16" { 2.0 } else { 4.0 }
    info.raw_width.to_double() *
    info.raw_height.to_double() *
    info.channels.to_double() *
    bytes *
    workers.min(info.replica_limit).to_double()
  } else {
    0.0
  }
  if inputs + pixels > replica_budget().to_double() {
    self.start()
  }
}

///|
fn Pool::start(self : Pool) -> Unit {
  self.failure = ""
  let fail = reason => {
    let words = by_id("notice").get("dataset")
    self.failure = if app.chinese {
      words.str("engineZh") + reason
    } else {
      words.str("engineEn") + " " + reason
    }
    page().mark("held", false)
    notice(self.failure)
    self.wake(self.failure)
  }
  fn launch(engine : Js) {
    self.engine = engine
    let count = if low_memory { 1 } else { processors() }
    let workers = []
    self.workers = workers
    self.starting = count
    fn start_one() {
      let hand = spawn()
      workers.push(hand)
      fn started(reply : Js) {
        if !physical_equal(workers, self.workers) {
          return
        }
        self.starting -= 1
        if reply.str("error").is_empty() {
          self.ready.push(hand)
          if self.ready.length() == 1 {
            page().mark("started", true)
            page().mark("held", false)
            keep_offline(touch_screen())
            self.wake("")
            guard physical_equal(workers, self.workers) else { return }
          } else if self.join is Some(add) {
            add(hand)
          }
        } else if self.starting == 0 && self.ready.is_empty() {
          fail(reply.str("error"))
        }
        if workers.length() < count {
          start_one()
        } else if self.starting == 0 {
          self.join = None
        }
      }
      self.ask(hand, "start", {}, started, key="module", value=engine)
    }
    // Keep at most two engines starting at a time.
    for _ in 0..<count.min(2) {
      start_one()
    }
  }

  if !self.workers.is_empty() {
    // A fresh instance releases the previous photograph and the high-water
    // mark of the worker's linear memory. Reuse the downloaded engine.
    page().mark("started", false)
    for hand in self.workers {
      hand.end()
    }
    self.join = None
    self.ready.clear()
    self.hands = []
    launch(self.engine)
  } else {
    load_engine(
      touch_screen(),
      share => {
        by_id("choose-wait").say(
          say("正在准备 ", "Getting ready ") +
          "\{(share * 100.0).to_int()}%",
        )
      },
      launch,
      fail,
    )
  }
}

///|
/// Send a message and run `act` with the reply. The reply holds `error` if
/// the worker failed.
fn Pool::ask(
  self : Pool,
  worker : Js,
  kind : String,
  fields : Map[String, Json],
  act : (Js) -> Unit,
  key~ : String = "",
  value~ : Js = nothing(),
  linear~ : Js = nothing(),
  give~ : Bool = false,
) -> Unit {
  self.last += 1
  post(
    worker,
    kind,
    self.last,
    Json::object(fields).stringify(),
    key,
    value,
    linear,
    give,
    act,
  )
}

///|
/// A worker of its own for a job beside the open photograph. It takes the
/// place of the thumbnails, because phones have no memory for both.
fn start_helper(act : (Js, String) -> Unit) -> Unit {
  pause_strip()
  let worker = spawn()
  thumbnail_worker.val = Some(worker)
  pool.ask(
    worker,
    "start",
    {},
    reply => {
      if thumbnail_worker.val is Some(now) && physical_equal(now, worker) {
        act(worker, reply.str("error"))
      }
    },
    key="module",
    value=pool.engine,
  )
}

///|
/// Run `act` with every reply in the order of the hands once all arrived.
/// `ask` sends one message and must pass on its reply.
fn gather(
  count : Int32,
  ask : (Int32, (Js) -> Unit) -> Unit,
  act : (Array[Js]) -> Unit,
) -> Unit {
  let replies = Array::make(count, nothing())
  if count == 0 {
    act(replies)
    return
  }
  let mut waiting = count
  for i in 0..<count {
    ask(i, reply => {
      replies[i] = reply
      waiting -= 1
      if waiting == 0 {
        act(replies)
      }
    })
  }
}

///|
fn failed(replies : Array[Js]) -> EngineError? {
  for reply in replies {
    if reply.problem() is Some(problem) {
      return Some(problem)
    }
  }
  None
}

///|
fn int(value : Int32) -> Json {
  Json::number(value.to_double())
}
