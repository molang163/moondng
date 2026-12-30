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
priv struct Job {
  source : Bytes
  encoder : @write.Encoder
  input : @dng.RawRows
  edits : @edit.Edits?
  sampling : @edit.Sampling
  mut chunks : Array[Bytes]
}

///|
let current : Ref[Job?] = Ref(None)

///|
let failure : Ref[Bytes] = Ref(b"")

///|
#export_name("error")
pub fn error() -> Bytes {
  failure.val
}

///|
#export_name("begin")
pub fn begin(
  data : FixedArray[Byte],
  code : Int32,
  recipe : FixedArray[Byte],
  distance : Double,
) -> Int32 {
  let compression : @write.Compression = match code {
    -2 => AutoLossyJPEGXL
    -1 => LossyJPEGXL(distance)
    0 => Auto
    1 => Uncompressed
    7 => LosslessJPEG
    52546 => LosslessJPEGXL
    8 => Deflate
    _ => {
      failure.val = b"unknown compression"
      return -1
    }
  }
  // The host hands over a fresh buffer and never writes to it again.
  let source = data.unsafe_reinterpret_as_bytes()
  let (edits, sampling) = if recipe.length() == 0 {
    (None, @edit.Sampling::default())
  } else {
    let (controls, view) = @write.parse_recipe(Bytes::from_array(recipe[:])) catch {
      e => {
        failure.val = @utf8.encode(Show::to_string(e))
        return -2
      }
    }
    (Some(controls), view)
  }
  let (encoder, input) = @write.transcode(
    source,
    compression~,
    edits?,
    sampling~,
  ) catch {
    e => {
      failure.val = @utf8.encode(Show::to_string(e))
      return -1
    }
  }
  current.val = Some({ source, encoder, input, edits, sampling, chunks: [], })
  encoder.header_size
}

///|
#export_name("keptOriginal")
pub fn kept_original() -> Bool {
  guard current.val is Some(job) else { return false }
  job.encoder.kept_original()
}

///|
#export_name("lossyUnavailable")
pub fn lossy_unavailable() -> Bool {
  guard current.val is Some(job) else { return false }
  job.encoder.lossy_unavailable
}

///|
#export_name("previewRebuilt")
pub fn preview_rebuilt() -> Bool {
  guard current.val is Some(job) else { return false }
  job.encoder.preview_rebuilt
}

///|
#export_name("lossyDistance")
pub fn lossy_distance() -> Double {
  guard current.val is Some(job) else { return 0.0 }
  job.encoder.lossy_distance().unwrap_or(0.0)
}

///|
// Return the number of available chunks, -1 for failure, -2 for EOF.
#export_name("step")
pub fn step() -> Int32 {
  guard current.val is Some(job) else { return -1 }
  let count = job.encoder.rows_needed()
  if count == 0 {
    return -2
  }
  job.chunks = job.encoder.pull(job.input) catch {
    e => {
      failure.val = @utf8.encode(Show::to_string(e))
      return -1
    }
  }
  job.chunks.length()
}

///|
#export_name("chunk")
pub fn chunk(index : Int32) -> Bytes {
  guard current.val is Some(job) else { return b"" }
  job.chunks[index]
}

///|
// A positive result starts a replacement stream at a new header offset.
#export_name("smallerLossless")
pub fn smaller_lossless() -> Int32 {
  guard current.val is Some(job) else { return -1 }
  let alternative = job.encoder.smaller_lossless() catch {
    e => {
      failure.val = @utf8.encode(Show::to_string(e))
      return -1
    }
  }
  guard alternative is Some((encoder, input)) else { return 0 }
  current.val = Some({ ..job, encoder, input, chunks: [], })
  encoder.header_size
}

///|
#export_name("finish")
pub fn finish() -> Bytes {
  guard current.val is Some(job) else { return b"" }
  job.encoder.finish() catch {
    e => {
      failure.val = @utf8.encode(Show::to_string(e))
      b""
    }
  }
}

///|
let checking : Ref[@write.Verifier?] = Ref(None)

///|
let offset : Ref[Int32] = Ref(0)

///|
#export_name("readOffset")
pub fn read_offset() -> Int32 {
  offset.val
}

///|
// Reuse the result of finish() after the host has compared it with the file.
#export_name("startVerify")
pub fn start_verify(header : Bytes, size : Int32) -> Int32 {
  verify_range(header, size)
}

///|
#export_name("verify")
pub fn verify(data : FixedArray[Byte]) -> Int32 {
  verify_range(data.unsafe_reinterpret_as_bytes(), 0)
}

///|
// As with step(), -1 is an error and -2 means EOF.
fn verify_range(bytes : Bytes, size : Int32) -> Int32 {
  try {
    let check = if size > 0 {
      guard current.val is Some(job) else { return -1 }
      current.val = None
      @write.Verifier::new(
        job.source,
        bytes,
        size,
        edits?=job.edits,
        sampling=job.sampling,
        kept_original=job.encoder.kept_original(),
        lossy_jxl?=job.encoder.lossy_distance(),
      )
    } else {
      guard checking.val is Some(check) else { return -1 }
      check.push(bytes)
      check
    }
    match check.next_range() {
      Some((pos, n)) => {
        checking.val = Some(check)
        offset.val = pos
        n
      }
      None => {
        checking.val = None
        check.finish()
        -2
      }
    }
  } catch {
    e => {
      checking.val = None
      failure.val = @utf8.encode(Show::to_string(e))
      -1
    }
  }
}

///|
#export_name("readRecipe")
pub fn read_recipe(data : FixedArray[Byte]) -> Bytes {
  let edits = @write.read_recipe(Bytes::from_array(data[:])) catch {
    e => {
      failure.val = @utf8.encode(Show::to_string(e))
      return b""
    }
  }
  @utf8.encode(
    match edits {
      Some((e, sampling)) => @recipe.stored(e, sampling).stringify()
      None => "null"
    },
  )
}
