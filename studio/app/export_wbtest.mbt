// SPDX-License-Identifier: Apache-2.0

///|
test "Smaller counts unsupported inputs separately from a smaller lossless file" {
  let options = { ..exporter, lossy: true, }
  options.record_dng(unavailable=true, fallback=false, kept=false)
  assert_eq(options.saved_detail(), "\n" + lossless_detail())
  options.record_dng(unavailable=false, fallback=false, kept=true)
  options.record_dng(unavailable=false, fallback=true, kept=false)
  options.record_dng(unavailable=true, fallback=false, kept=false)
  assert_eq(options.unavailable, 2)
  assert_eq(options.smaller_lossless, 1)
  options.reset_report()
  assert_eq(options.unavailable, 0)
  assert_eq(options.smaller_lossless, 0)
  assert_eq(options.saved_detail(), "")
  options.lossy = false
  options.record_dng(unavailable=false, fallback=false, kept=true)
  assert_eq(options.saved_detail(), "")
}
