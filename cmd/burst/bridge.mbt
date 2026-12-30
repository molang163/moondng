// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// JS and Wasm-GC do not have core/async/fs. The host only moves bytes.
// As in the web worker, Wasm-GC arrays stay opaque to the host.
#export_name("allocate")
pub fn allocate(size : Int32) -> FixedArray[Byte] {
  FixedArray::make(size, 0)
}

///|
#export_name("put32")
pub fn put32(data : FixedArray[Byte], pos : Int32, word : Int32) -> Unit {
  for i in 0..<(data.length() - pos).min(4) {
    data[pos + i] = (word >> (8 * i)).to_byte()
  }
}

///|
#export_name("length")
pub fn length(bytes : Bytes) -> Int32 {
  bytes.length()
}

///|
#export_name("get32")
pub fn get32(bytes : Bytes, pos : Int32) -> Int32 {
  let mut word = 0
  for i in 0..<(bytes.length() - pos).min(4) {
    word = word | (bytes[pos + i].to_int() << (8 * i))
  }
  word
}

///|
let frames : Array[@dng.RawImage] = []

///|
let paths : Array[String] = []

///|
priv enum Job {
  Burst(@stack.Plan)
  Bracket(@stack.Bracket)
}

///|
let prepared : Ref[Job?] = Ref(None)

///|
let message : Ref[Bytes] = Ref(b"")

///|
#export_name("report")
pub fn report() -> Bytes {
  message.val
}

///|
#export_name("add_frame")
pub fn add_frame(data : FixedArray[Byte], path : FixedArray[Byte]) -> Bool {
  let frame = @dng.decode(Bytes::from_array(data[:])) catch {
    e => {
      message.val = @utf8.encode(Show::to_string(e))
      return false
    }
  }
  frames.push(frame)
  paths.push(@utf8.decode_lossy(Bytes::from_array(path[:])))
  true
}

///|
#export_name("prepare")
pub fn prepare(index : Int32, bracket : Bool) -> Int32 {
  let reference = if index < 0 { None } else { Some(index) }
  try {
    @shots.check_matching(frames, reference, paths~)
    let job = if bracket {
      Bracket(@stack.bracket(frames, reference?))
    } else {
      Burst(@stack.prepare(frames, reference?))
    }
    prepared.val = Some(job)
    frames.clear()
    paths.clear()
    match job {
      Burst(plan) => plan.reference
      Bracket(result) => result.reference
    }
  } catch {
    e => {
      message.val = @utf8.encode(Show::to_string(e))
      -1
    }
  }
}

///|
#export_name("render")
pub fn render(format : Int32, source : FixedArray[Byte], ev : Double) -> Bytes {
  guard prepared.val is Some(job) else { return b"" }
  try {
    let raw = match job {
      Burst(plan) => {
        let rows = plan.rows(y=0, height=plan.height)
        let raw = plan.finish(rows)
        message.val = @utf8.encode(plan.report(raw).stringify())
        if format == 2 {
          return plan.dng(Bytes::from_array(source[:]), rows)
        }
        raw
      }
      Bracket(result) => {
        message.val = @utf8.encode(result.report().stringify())
        if format == 2 {
          return result.dng(Bytes::from_array(source[:]))
        }
        result.raw
      }
    }
    if format == 1 {
      raw.develop(exposure=ev).png()
    } else {
      raw.to_le_bytes()
    }
  } catch {
    e => {
      message.val = @utf8.encode(Show::to_string(e))
      b""
    }
  }
}

///|
#export_name("denoise")
pub fn denoise(data : FixedArray[Byte], strength : Double) -> Bytes {
  @stack.denoise_dng(Bytes::from_array(data[:]), strength~) catch {
    e => {
      message.val = @utf8.encode(Show::to_string(e))
      b""
    }
  }
}
