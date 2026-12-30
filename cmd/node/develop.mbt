// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// The host passes an output name and the same options as "moondng develop".
/// A zero-length buffer requests option validation only. The host rejects empty files.
fn render(args : ArrayView[String], data : Bytes) -> Bytes raise {
  // Node passes --recipe bytes as base64 and selects profiles by embedded name or index.
  let output = args[0]
  let plan = match @develop.plan(output, args[1:]) {
    Develop(plan) => plan
    Recipe(encoded, hdr) => {
      let text = @recipe.decode(@base64.decode(encoded)) catch {
        _ =>
          raise @develop.Usage(
            "invalid recipe: expected UTF-8 or UTF-16 with a BOM",
          )
      }
      let settings = match @recipe.Settings::parse(text, output~) {
        Err(message) => raise @develop.Usage("invalid recipe: \{message}")
        Ok(value) => value
      }
      if data.is_empty() {
        return b""
      }
      let (header, count, encode) = @output.encoded_strips(
        @dng.decode(data),
        settings,
        hdr?,
        omitted_gain~,
      )
      let result = @buffer.from_bytes(header)
      for index in 0..<count {
        result.write_bytesview(encode(index))
      }
      return result.to_bytes()
    }
  }
  if data.is_empty() {
    return b""
  }
  let raw = if plan.image is Some(index) {
    @develop.camera_image(@dng.decode_auxiliary(data, index~))
  } else {
    @dng.decode(data)
  }
  let raw = if plan.selected is Some(name) {
    @develop.select_profile(raw, name)
  } else {
    raw
  }
  let mask = if plan.mask is Some(index) {
    Some(@dng.decode_auxiliary(data, index~))
  } else {
    None
  }
  let (data, header) = (plan.encode)(raw, mask, omitted_gain)
  if header is Some(h) {
    h + data
  } else {
    data
  }
}

///|
let code : Ref[Int32] = Ref(0)

///|
let omitted_gain : Ref[Bool] = Ref(false)

///|
#export_name("omitted_gain")
pub fn gain_omitted() -> Bool {
  omitted_gain.val
}

///|
#export_name("status")
pub fn status() -> Int32 {
  code.val
}

///|
fn encode(args : ArrayView[String], data : Bytes) -> Bytes {
  code.val = 0
  omitted_gain.val = false
  render(args, data) catch {
    @develop.Usage(message) | @hdr.InvalidOption(message) => {
      code.val = 2
      @utf8.encode(message)
    }
    e => {
      code.val = 1
      @utf8.encode(Show::to_string(e))
    }
  }
}

///|
#cfg(target="js")
#export_name("develop")
pub fn develop(args : FixedArray[String], data : Bytes) -> Bytes {
  encode(args[:], data)
}
