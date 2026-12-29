// SPDX-License-Identifier: Apache-2.0
const fs = require("node:fs");
const path = require("node:path");
const {randomUUID} = require("node:crypto");

// Publish only after writing and any readback have finished. A hard link
// cannot replace an existing output, even if two processes race.
function withOutput(output, write, publish = () => true) {
  const tmp = path.join(path.dirname(output), ".moondng-" + randomUUID() + ".tmp");
  const fd = fs.openSync(tmp, "wx+");
  try {
    let result;
    try {
      result = write(fd);
    } finally {
      fs.closeSync(fd);
    }
    if (publish(result)) fs.linkSync(tmp, output);
    return result;
  } finally {
    fs.unlinkSync(tmp);
  }
}

function save(output, data) {
  withOutput(output, fd => fs.writeFileSync(fd, data));
}

module.exports = {withOutput, save};
