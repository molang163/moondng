// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// Malformed, incomplete or unsupported streams, a frame exceeding the
/// sample bound, or invalid encoder arguments.
#derive(Debug, Eq)
pub(all) suberror JpegError {
  Invalid(String)
  Truncated(String)
  Unsupported(String)
  LimitExceeded(String)
  InvalidArgument(String)
}

///|
pub impl Show for JpegError with fn output(self, logger) {
  match self {
    Invalid(msg) => logger <+ "invalid: \{msg}"
    Truncated(msg) => logger <+ "truncated: \{msg}"
    Unsupported(msg) => logger <+ "unsupported: \{msg}"
    LimitExceeded(msg) => logger <+ "JPEG limit exceeded: \{msg}"
    InvalidArgument(msg) => logger <+ "invalid JPEG argument: \{msg}"
  }
}
