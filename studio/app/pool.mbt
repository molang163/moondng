// SPDX-License-Identifier: Apache-2.0

///|
/// Background threads. The source worker holds the decoded file and cuts
/// pixels out of it. The hands hold a reduced copy each and render one band
/// of the picture together.
priv struct Pool {
  mut engine : Js
  mut source : Js
  hands : Array[Js]
  mut last : Int32
  mut available : Bool
  mut failure : String
  pending : Array[() -> Unit]
}

///|
let pool : Pool = {
  engine: nothing(),
  source: nothing(),
  hands: [],
  last: 0,
  available: false,
  failure: "",
  pending: [],
}

///|
fn Pool::when_ready(self : Pool, act : () -> Unit) -> Unit {
  if self.available {
    act()
  } else if !self.failure.is_empty() {
    page().mark("waiting", false)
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
    notice(self.failure)
  }
  fn launch(engine : Js) {
    self.engine = engine
    let count = processors()
    let mut waiting = count + 1
    let started = (reply : Js) => {
      waiting -= 1
      if !reply.str("error").is_empty() {
        fail(reply.str("error"))
      } else if waiting == 0 && self.failure.is_empty() {
        self.available = true
        page().mark("started", true)
        for act in self.pending {
          act()
        }
        self.pending.clear()
      }
    }
    self.source = spawn()
    self.ask(self.source, "start", {}, started, key="module", value=engine)
    for _ in 0..<count {
      let hand = spawn()
      self.hands.push(hand)
      self.ask(hand, "start", {}, started, key="module", value=engine)
    }
  }

  if self.available {
    // A fresh instance releases the previous photograph and the high-water
    // mark of the worker's linear memory. Keep the compiled module.
    self.available = false
    page().mark("started", false)
    self.source.end()
    for hand in self.hands {
      hand.end()
    }
    self.hands.clear()
    launch(self.engine)
  } else {
    load_engine(launch, fail)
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
    give,
    act,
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
fn failed(replies : Array[Js]) -> String {
  for reply in replies {
    if !reply.str("error").is_empty() {
      return reply.str("error")
    }
  }
  ""
}

///|
fn int(value : Int32) -> Json {
  Json::number(value.to_double())
}
