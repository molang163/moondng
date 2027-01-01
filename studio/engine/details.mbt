// SPDX-License-Identifier: Apache-2.0

///|
/// Ask the source worker for the full report only when the user opens it.
/// In particular, the SOF3 count is known only after the blocks are joined.
#export_name("details")
pub fn details() -> Int32 {
  guard state.raw is Some(raw) else { return 0 }
  let info = raw.meta.info_json()
  if info is Object(fields) {
    fields["sof3_overrange"] = ToJson::to_json(raw.sof3_overrange)
  }
  write_json(info)
}

///|
/// The worker re-reads the File on demand. Drop its reference even on a
/// malformed attachment so normal editing doesn't hold a second DNG.
fn take_file() -> Bytes {
  let data = state.file.unsafe_reinterpret_as_bytes()
  state.file = []
  state.peeked = None
  data
}

///|
#export_name("verify_digests")
pub fn verify() -> Int32 {
  let checks = @dng.verify_digests(take_file()) catch {
    e => return -write_json(@inspect.diagnostic(e))
  }
  write_json(ToJson::to_json(checks))
}

///|
/// Return the decompressed data fork for the original, stored tag bytes
/// for other packets. The UI names downloads from the user's File.
#export_name("read_attachment")
pub fn attachment(index : Int32) -> Int32 {
  let data = take_file()
  guard state.raw is Some(raw) &&
    raw.meta.capture.packets.get(index) is Some(packet) else {
    return -failure("unknown attachment")
  }
  let bytes = try {
    if packet.kind == "original" {
      @dng.embedded_original(data).raw
    } else {
      @dng.tag_bytes(data, packet.directory, packet.tag)
    }
  } catch {
    e => return -write_json(@inspect.diagnostic(e))
  }
  write_bytes(bytes)
}

///|
/// Develop a single auxiliary plane without replacing the edited photograph.
#export_name("auxiliary")
pub fn auxiliary(index : Int32, align : Bool) -> Int32 {
  let image = try {
    let aux = @dng.decode_auxiliary(take_file(), index~)
    aux.develop(align~)
  } catch {
    e => return -write_json(@inspect.diagnostic(e))
  }
  write_bytes(image.png())
}
