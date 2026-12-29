#!/usr/bin/env bash
# Inputs come from /sdcard/Download, including the recipe saved by the phone.
set -euo pipefail
mkdir -p reference
./cli develop site/samples/1043.dng reference/1043.jpg --recipe downloads/1043.json
./cli convert site/samples/1043.dng reference/1043.dng --recipe downloads/1043.json
for ext in jpg dng; do
  wc -c {downloads,reference}/1043."$ext"
  sha256sum {downloads,reference}/1043."$ext"
  cmp downloads/1043."$ext" reference/1043."$ext"
  echo "PASS CLI and download identical: $ext"
done
./cli recipe downloads/1043.dng > evidence/embedded.json
python3 - <<'PY'
import json
from pathlib import Path
recipe = json.loads(Path("downloads/1043.json").read_bytes())
stored = json.loads(Path("evidence/embedded.json").read_bytes())
assert stored["edits"] == recipe["edits"] and stored["edits"]["exposure"] == 0.8
assert stored["sampling"] == recipe["sampling"]
print("PASS saved edits and sampling", stored["sampling"])
PY
