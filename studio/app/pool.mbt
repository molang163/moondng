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
  pending : Array[() -> Unit]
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
fn Pool::when_ready(self : Pool, act : () -> Unit) -> Unit {
  if !self.ready.is_empty() {
    act()
  } else if !self.failure.is_empty() {
    page().mark("waiting", false)
    page().mark("held", false)
    notice(self.failure)
  } else {
    self.pending.push(act)
  }
}

///|
fn Pool::start(self : Pool) -> Unit {
  let fail = reason => {
    self.failure = say(
      "这个浏览器无法运行引擎，请换用新版 Chrome、Edge、Firefox 或 Safari。\{reason}",
      "This browser cannot run the engine. Please use a current Chrome, Edge, Firefox or Safari. \{reason}",
    )
    self.pending.clear()
    page().mark("waiting", false)
    page().mark("held", false)
    notice(self.failure)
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
            for act in self.pending {
              act()
            }
            self.pending.clear()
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

  if !self.ready.is_empty() {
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
