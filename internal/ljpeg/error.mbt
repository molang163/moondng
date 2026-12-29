// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// Errors from the standalone SOF3 codec. The DNG reader translates
/// these into the existing DngError categories at the container boundary.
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
    Invalid(msg) => logger <+ "invalid JPEG: \{msg}"
    Truncated(msg) => logger <+ "truncated JPEG: \{msg}"
    Unsupported(msg) => logger <+ "unsupported JPEG: \{msg}"
    LimitExceeded(msg) => logger <+ "JPEG limit exceeded: \{msg}"
    InvalidArgument(msg) => logger <+ "invalid JPEG argument: \{msg}"
  }
}
