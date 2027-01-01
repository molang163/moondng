// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// Each merge owns a short-lived worker. Retain decoded frames for
/// alignment, then only the plan or the fused bracket. The page supplies
/// the selected reference file again when writing its metadata.
priv enum Merge {
  Stack(@burst.Plan, FixedArray[UInt16])
  Bracket(@burst.Bracket)
}

///|
let frames : Array[@dng.RawImage] = []

///|
let merge : Ref[Merge?] = Ref(None)

///|
#export_name("burst_add")
pub fn burst_add() -> Int32 {
  let data = take_file()
  try {
    // A 48 MP ProRAW would otherwise allocate 290 MB per frame before
    // prepare could explain that this merge needs a Bayer mosaic.
    let meta = @dng.inspect_dng(data)
    guard meta.bayer.is_bayer() &&
      meta.samples_per_pixel == 1 &&
      meta.sample_format != 3 &&
      meta.bits <= 16 &&
      meta.opcode_lists[0].is_empty() &&
      meta.active.width >= 2 &&
      meta.active.height >= 2 else {
      return -failure(
        "expected a single-sample Bayer image",
        code="burst-format",
      )
    }
    if frames.length() > 0 && !@shots.matching(frames[0].meta, meta) {
      return -failure("incompatible frames", code="burst-camera")
    }
    frames.push(@dng.decode(data))
    frames.length()
  } catch {
    e => -write_json(@inspect.diagnostic(e))
  }
}

///|
#export_name("burst_align")
pub fn burst_align() -> Int32 {
  try {
    if @shots.varied(frames) {
      guard @shots.levels(frames) is Some(_) else {
        return -failure("incomplete exposure data", code="burst-exposure")
      }
      let image = @burst.bracket(frames) catch {
        // The worker checks geometry and exposure up front and always
        // selects the shortest reference. A bracket can still lack detail.
        @dng.InvalidOption(reason) =>
          return -failure(reason, code="burst-signal")
        e => raise e
      }
      frames.clear()
      merge.val = Some(Bracket(image))
      return write_json({
        "reference": ToJson::to_json(image.reference),
        "rows": 0,
      })
    }
    let plan = @burst.prepare(frames)
    let width = frames[plan.reference].meta.width
    frames.clear()
    merge.val = Some(Stack(plan, FixedArray::make(width * plan.height, 0)))
    write_json({
      "reference": ToJson::to_json(plan.reference),
      "rows": ToJson::to_json(plan.height),
    })
  } catch {
    e => -write_json(@inspect.diagnostic(e))
  }
}

///|
#export_name("burst_rows")
pub fn burst_rows(y : Int32) -> Int32 {
  guard merge.val is Some(Stack(plan, data)) else { return 0 }
  let height = (plan.height - y).min(128)
  let rows = plan.rows(y~, height~) catch {
    e => return -write_json(@inspect.diagnostic(e))
  }
  let width = data.length() / plan.height
  rows.blit_to(data, len=rows.length(), dst_offset=y * width)
  y + height
}

///|
#export_name("burst_finish")
pub fn burst_finish() -> Int64 {
  let file = take_file()
  guard merge.val is Some(job) else { return 0 }
  merge.val = None
  try {
    let (used, bytes) = match job {
      Stack(plan, data) => (plan.aligned, plan.dng(file, data))
      Bracket(image) => (image.aligned, image.dng(file))
    }
    dng_result(bytes, used)
  } catch {
    e => -write_json(@inspect.diagnostic(e)).to_int64()
  }
}
