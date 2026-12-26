// SPDX-License-Identifier: Apache-2.0

///|
/// Background threads. The source worker holds the decoded file and cuts
/// pixels out of it. The hands hold a reduced copy each and render one band
/// of the picture together.
priv struct Pool {
  mut engine : Js
  mut source : Js
  hands : Array[Js]
  replies : Map[Int32, (Js) -> Unit]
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
  replies: {},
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
fn Pool::start(self : Pool, ready : () -> Unit) -> Unit {
  let fail = reason => {
    self.failure = say(
      "这个浏览器无法运行引擎，请换用新版 Chrome、Edge、Firefox 或 Safari。\{reason}",
      "This browser cannot run the engine. Please use a current Chrome, Edge, Firefox or Safari. \{reason}",
    )
    self.pending.clear()
    page().mark("waiting", false)
    notice(self.failure)
  }
  load_engine(
    engine => {
      self.engine = engine
      let answer = message => self.answer(message)
      let count = processors()
      let mut waiting = count + 1
      let started = (reply : Js) => {
        waiting -= 1
        if !reply.str("error").is_empty() {
          fail(reply.str("error"))
        } else if waiting == 0 && self.failure.is_empty() {
          self.available = true
          ready()
          for act in self.pending {
            act()
          }
          self.pending.clear()
        }
      }
      self.source = spawn(answer)
      self.ask(self.source, "start", {}, started, key="module", value=engine)
      for _ in 0..<count {
        let hand = spawn(answer)
        self.hands.push(hand)
        self.ask(hand, "start", {}, started, key="module", value=engine)
      }
    },
    fail,
  )
}

///|
fn Pool::answer(self : Pool, message : Js) -> Unit {
  let id = message.num("id").to_int()
  if self.replies.get(id) is Some(act) {
    self.replies.remove(id)
    act(message)
  }
}

///|
/// Start one more worker for a side job. The caller ends it.
fn Pool::helper(self : Pool, act : (Js) -> Unit) -> Unit {
  let worker = spawn(message => self.answer(message))
  self.ask(
    worker,
    "start",
    {},
    reply => {
      if reply.str("error").is_empty() {
        act(worker)
      } else {
        worker.end()
      }
    },
    key="module",
    value=self.engine,
  )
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
  self.replies[self.last] = act
  post(
    worker,
    kind,
    self.last,
    Json::object(fields).stringify(),
    key,
    value,
    give,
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
