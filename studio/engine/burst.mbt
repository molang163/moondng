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
    guard meta.bayer.is_bayer() && meta.samples_per_pixel == 1 else {
      return -failure("expected a single-sample Bayer image")
    }
    frames.push(@dng.decode(data))
    frames.length()
  } catch {
    e => -failure(Show::to_string(e))
  }
}

///|
#export_name("burst_align")
pub fn burst_align() -> Int32 {
  try {
    let plan = @burst.prepare(frames) catch {
      @dng.InvalidOption("burst requires equal exposures") => {
        let image = @burst.bracket(frames)
        frames.clear()
        merge.val = Some(Bracket(image))
        return write_json({
          "reference": ToJson::to_json(image.reference),
          "rows": 0,
        })
      }
      e => raise e
    }
    let width = frames[plan.reference].meta.width
    frames.clear()
    merge.val = Some(Stack(plan, FixedArray::make(width * plan.height, 0)))
    write_json({
      "reference": ToJson::to_json(plan.reference),
      "rows": ToJson::to_json(plan.height),
    })
  } catch {
    e => -failure(Show::to_string(e))
  }
}

///|
#export_name("burst_rows")
pub fn burst_rows(y : Int32) -> Int32 {
  guard merge.val is Some(Stack(plan, data)) else { return 0 }
  let height = (plan.height - y).min(128)
  let rows = plan.rows(y~, height~) catch {
    e => return -failure(Show::to_string(e))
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
    e => -failure(Show::to_string(e)).to_int64()
  }
}
