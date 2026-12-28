// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// Each worker owns one burst. Decode the files in turn, so compressed
// inputs need not stay in memory along with their decoded samples.
let frames : Array[@dng.RawImage] = []

///|
let plan : Ref[@stack.Plan?] = Ref(None)

///|
let strip : Ref[FixedArray[Byte]] = Ref([])

///|
let failure : Ref[String] = Ref("")

///|
#export_name("error_message")
pub fn error_message() -> String {
  failure.val
}

///|
#export_name("add_frame")
pub fn add_frame(bytes : Bytes) -> String {
  if frames.length() >= 15 {
    return "expected at most 15 frames"
  }
  let image = @dng.decode(bytes) catch { e => return Show::to_string(e) }
  frames.push(image)
  ""
}

///|
#export_name("prepare")
pub fn prepare(
  index : Int32,
  first : Int32,
  end : Int32,
  parts : Int32,
) -> String {
  guard !frames.is_empty() &&
    parts >= 1 &&
    parts <= 2 &&
    first >= 0 &&
    end <= parts &&
    end > first else {
    return "{\"error\":\"invalid burst range\"}"
  }
  let m = frames[0].meta
  let y = m.height * first / parts
  let height = m.height * end / parts - y
  let reference = if index == -1 { None } else { Some(index) }
  let prepared = @stack.prepare(frames, reference?, y~, height~) catch {
    e => {
      let error : Json = { "error": Show::to_string(e) }
      return error.stringify()
    }
  }
  plan.val = Some(prepared)
  frames.clear()
  let info : Json = {
    "width": m.width,
    "height": m.height,
    "reference": prepared.reference,
    "aligned": prepared.aligned,
  }
  info.stringify()
}

///|
#export_name("merge_rows")
pub fn merge_rows() -> FixedArray[Byte] {
  guard plan.val is Some(p) else {
    failure.val = "prepare a burst first"
    return []
  }
  let data = p.rows(y=p.y, height=p.height) catch {
    e => {
      failure.val = Show::to_string(e)
      return []
    }
  }
  strip.val = data.as_le_bytes()
  strip.val
}

///|
// Only the first worker reopens the reference. A failed DNG export
// still permits a PNG, and vice versa.
let reference_file : Ref[Bytes] = Ref(b"")

///|
let output_file : Ref[Bytes] = Ref(b"")

///|
#export_name("include_dng")
pub fn include_dng(source : Bytes) -> Unit {
  reference_file.val = source
}

///|
#export_name("dng")
pub fn dng() -> Bytes {
  output_file.val
}

///|
// The first worker joins the two little-endian views, then releases all
// source frames and matching grids before allocating the RGB image.
fn assemble(other : FixedArray[Byte]) -> @dng.RawImage raise @dng.DngError {
  guard plan.val is Some(p) && p.y == 0 && strip.val.length() > 0 else {
    raise @dng.InvalidOption("missing top strip")
  }
  plan.val = None
  let top = strip.val
  strip.val = []
  let pixels = if other.length() == 0 {
    top
  } else {
    let full = FixedArray::make(top.length() + other.length(), b'\x00')
    top.blit_to(full, src_offset=0, dst_offset=0, len=top.length())
    other.blit_to(
      full,
      src_offset=0,
      dst_offset=top.length(),
      len=other.length(),
    )
    full
  }
  let samples = @dng.Samples::from_le_bytes(pixels)
  if !reference_file.val.is_empty() {
    output_file.val = p.dng(reference_file.val, samples) catch {
      e => {
        failure.val = Show::to_string(e)
        b""
      }
    }
    reference_file.val = b""
  }
  p.finish(samples)
}

///|
#export_name("finish")
pub fn finish(other : FixedArray[Byte]) -> Bytes {
  assemble(other).develop().png() catch {
    e => {
      failure.val = Show::to_string(e)
      b""
    }
  }
}
