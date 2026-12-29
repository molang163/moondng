// SPDX-License-Identifier: Apache-2.0
import { readFileSync } from "node:fs";
import { save } from "../../cmd/save.cjs";
import { open, DngError } from "../../_build/js-api/moondng.mjs";

const [input, output] = process.argv.slice(2);
if (process.argv.length !== 4) {
  console.error("Usage: node convert.mjs input.dng output.png");
  process.exit(2);
}
try {
  const file = open(readFileSync(input));
  const image = file.develop();
  save(output, image.png());
  console.log(file.info.model, image.width, image.height);
} catch (error) {
  console.error(error instanceof DngError ? error.code : "I/O", `${input} -> ${output}`, error.message);
  process.exitCode = 1;
}
