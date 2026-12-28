#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Convert a DNG with the local Node example. No Python packages required."""
from pathlib import Path
import subprocess
import sys

if len(sys.argv) != 3:
    sys.exit("Usage: python3 convert.py input.dng output.png")

script = Path(__file__).with_name("convert.mjs")
try:
    result = subprocess.run(["node", script, *sys.argv[1:]])
except FileNotFoundError:
    sys.exit("Node.js is required. Put node on your PATH.")
sys.exit(result.returncode)
