// SPDX-License-Identifier: Apache-2.0

///|
test "categories follow the decoder variant and input, independent of the text" {
  let reason = "tint: truncated TIFF header, out of memory"
  let source = b"II\x2a\x00\x08\x00\x00\x00"
  for
    (err, balance, code) in [
      (@dng.Invalid(reason), false, "invalid"),
      (@dng.Unsupported(reason), false, "unsupported"),
      (@dng.InvalidOption(reason), false, "option"),
      (@dng.InvalidOption("unavailable"), true, "white-balance"),
    ] {
    let note = diagnostic(err, input=source, white_balance=balance)
    assert_true(
      note == { "error": Show::to_string(err), "errorCode": Json::string(code) },
    )
  }
}
