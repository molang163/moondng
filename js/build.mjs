// SPDX-License-Identifier: Apache-2.0
// Build one portable ESM file. The compiler's CommonJS exports stay private.
import { execFileSync } from "node:child_process";
import { copyFileSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

const root = fileURLToPath(new URL("../", import.meta.url));
const out = join(root, "_build/js-api");
const home = process.env.MOON_HOME || join(homedir(), ".moon");
const read = file => readFileSync(join(root, file), "utf8");
execFileSync("moon", ["build", "--release", "--target", "js", "-j", "1", "js"], {
  cwd: root, stdio: "inherit", env: { ...process.env, MOON_WORK: "off" },
});
const notices = [read("NOTICE"), read("LICENSE"), readFileSync(join(home, "lib/core/NOTICE"), "utf8")];
const shared = [
  "/*", notices.join("\n").replaceAll("*/", "* /"), "*/",
  '"use strict";',
  "const engine = (() => {",
  "const exports = {};",
  read("_build/js/release/build/js/js.js"),
  "return exports;",
  "})();",
  read("js/api.mjs"),
].join("\n");
const source = shared + "\nexport { open, DngError };\n";
mkdirSync(out, { recursive: true });
writeFileSync(join(out, "moondng.mjs"), source);
copyFileSync(join(root, "js/moondng.d.mts"), join(out, "moondng.d.mts"));
// Chromium rejects module Workers at opaque file:// origins. Inline the same
// implementation in a classic Worker so double-clicking the file works offline.
const html = read("js/examples/drop.html").replace("// Inline moondng here.",
  () => shared.replaceAll(/<\/script/gi, "<\\/script"));
writeFileSync(join(out, "drop.html"), html);
console.log(join(out, "moondng.mjs"), Buffer.byteLength(source), "bytes");
