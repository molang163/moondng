// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
extern "wasm" fn progress(id : Int32, percent : Int32) = "studio" "progress"

///|
/// A brush recipe can exceed the space before the preview image. Transfer
/// it after copying the preview. Damaged XMP must not hide a usable RAW.
#export_name("read_recipe")
pub fn read_recipe() -> Int32 {
  let source = state.file.unsafe_reinterpret_as_bytes()
  let saved = @write.read_recipe(source) catch { _ => None }
  match saved {
    Some((edits, sampling)) =>
      write_json({
        "edits": edits.to_json(),
        "sampling": ToJson::to_json(sampling),
      })
    None => 0
  }
}

///|
/// Send the length alongside one small result (the original compression
/// flag for conversions or the number of aligned frames for bursts).
fn dng_result(data : Bytes, extra : Int32) -> Int64 {
  let size = write_bytes(data)
  guard size > 0 else { return -memory_failure().to_int64() }
  (extra.to_int64() << 32) | size.to_int64()
}

///|
/// The helper runs synchronously. Its only intermediate messages are
/// percentages from the writer, including verification of the new file.
#export_name("convert")
pub fn convert(
  id : Int32,
  size : Int32,
  lossy : Bool,
  remove_edits : Bool,
  width : Double,
  height : Double,
  touch : Bool,
) -> Int64 {
  let source = take_file()
  try {
    let edits = if size == 0 {
      None
    } else {
      Some(@write.parse_edits(read_bytes(size)))
    }
    let mut kept = false
    let mut fallback = false
    let mut unavailable = false
    let mut rebuilt = false
    let result = @write.convert_verified(
      source,
      edits?,
      sampling={ width, height, touch, },
      lossy~,
      remove_edits~,
      kept=value => kept = value,
      fallback=value => fallback = value,
      lossy_unavailable=value => unavailable = value,
      preview_rebuilt=value => rebuilt = value,
      progress=p => progress(id, p),
    )
    let mode = if unavailable {
      3
    } else if fallback {
      2
    } else if kept {
      1
    } else {
      0
    }
    dng_result(result, if rebuilt { mode | 4 } else { mode })
  } catch {
    e => -write_json(@inspect.diagnostic(e)).to_int64()
  }
}
