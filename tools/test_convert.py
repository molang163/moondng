#!/usr/bin/env python3
"""Run the four release convert CLIs offline with the included SIGMA sample."""
import json
from pathlib import Path
import subprocess
import tempfile
import unittest

from test_cli import fixture

ROOT = Path(__file__).resolve().parent.parent
SAMPLE = ROOT / "examples/7280.dng"
EDITS = ROOT / "examples/edits.json"
COMMANDS = {
    "native": [ROOT / "_build/native/release/build/cmd/moondng/moondng.exe"],
    "wasm": ["moonrun", ROOT / "_build/wasm/release/build/cmd/moondng/moondng.wasm"],
    **{t: ["node", ROOT / "cmd/convert/main.mjs", "--target", t] for t in ("js", "wasm-gc")},
}


class ConvertTest(unittest.TestCase):
    def test_convert(self):
        with tempfile.TemporaryDirectory() as work:
            d = Path(work)
            broken = d / "corrupt strip.dng"
            broken.write_bytes(fixture(samples=b"invalid zlib data", compression=8))
            invalid = d / "bad.json"
            invalid.write_text('{"exposur": 1}')
            expected = json.loads(EDITS.read_text())
            for name, cmd in COMMANDS.items():
                with self.subTest(target=name):
                    def run(*args, fail=False):
                        p = subprocess.run([*cmd, *args], capture_output=True, text=True)
                        self.assertEqual(p.returncode == 0, not fail, (args, p.stderr))
                        return p.stdout

                    out = d / (name + ".dng")
                    self.assertIsNone(json.loads(run("edits", SAMPLE)))
                    run("convert", SAMPLE, out, "--edits", EDITS, "--compression", "jpeg")
                    data = out.read_bytes()
                    self.assertEqual(data, (d / "native.dng").read_bytes())
                    actual = json.loads(run("edits", out))
                    self.assertEqual({k: actual[k] for k in expected}, expected)
                    run("convert", SAMPLE, out, fail=True)
                    self.assertEqual(out.read_bytes(), data)
                    copy = d / (name + " copy.dng")
                    run("convert", out, copy, "--compression", "none")
                    self.assertEqual(json.loads(run("edits", copy)), actual)
                    for source, options in [(broken, []), (SAMPLE, ["--edits", invalid]),
                                            (SAMPLE, ["--edits", EDITS, "--edits", EDITS])]:
                        bad = d / "unexpected.dng"
                        run("convert", source, bad, *options, fail=True)
                        self.assertFalse(bad.exists())


if __name__ == "__main__":
    unittest.main()
