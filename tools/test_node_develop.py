#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Compare Node's JS and Wasm GC develop commands with a built native CLI."""
import filecmp
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

from test_cli import fixture

ROOT = Path(__file__).resolve().parents[1]
HOST = ROOT / "cmd/node/develop.cjs"
CLI = Path(sys.argv[1]).resolve() if __name__ == "__main__" else None


class NodeDevelop(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.folder = Path(directory.name)
        self.ramp = self.folder / "测试 ramp.dng"
        self.ramp.write_bytes(fixture(profiles=True))

    def node(self, target, *args, status=0):
        result = subprocess.run(["node", HOST, target, *args], cwd=self.folder, capture_output=True)
        self.assertEqual(result.returncode, status, result.stderr)
        if status:
            self.assertIn(b"moondng:", result.stderr)
        return result

    def test_ultra_hdr_reports_only_a_saved_fallback(self):
        recipe = self.folder / "dark.json"
        recipe.write_text('{"exposure":-5}')
        for target in ("js", "wasm-gc"):
            for flags in ([], ["--recipe", recipe, "--rgb-gain-map"]):
                with self.subTest(target=target, flags=flags):
                    out = self.folder / "dark.jpg"
                    result = self.node(target, self.ramp, out, "--ultra-hdr", *flags)
                    self.assertEqual(result.stdout, b"")
                    again = self.node(target, self.ramp, out, "--ultra-hdr", *flags, status=1)
                    self.assertNotIn(b"saved a standard JPEG", again.stderr)
                    out.unlink()
                    self.assertIn(b"no HDR highlights to store, saved a standard JPEG", result.stderr)

    def test_numeric_arguments_before_input(self):
        empty = self.folder / "empty.dng"
        empty.touch()
        out = self.folder / "bad.png"
        for target in ("js", "wasm-gc"):
            with self.subTest(target=target):
                for value in ("17", "nan", "oops"):
                    result = self.node(target, "missing.dng", out, "--exposure", value, status=2)
                    self.assertIn(b"[-16, 16]", result.stderr)
                self.node(target, empty, out, "--exposure", "16", status=1)
                self.assertFalse(out.exists())

    def test_recipe_byte_order_marks(self):
        recipe = self.folder / "settings.json"
        for target in ("js", "wasm-gc"):
            with self.subTest(target=target):
                plain, marked = self.folder / (target + ".png"), self.folder / (target + "-bom.png")
                for path, encoding in ((plain, "utf-8"), (marked, "utf-16")):
                    recipe.write_bytes('{"exposure":1}'.encode(encoding))
                    self.node(target, self.ramp, path, "--recipe", recipe)
                self.assertEqual(plain.read_bytes(), marked.read_bytes())
                recipe.write_bytes(b"\xff")
                self.node(target, self.ramp, "bad.png", "--recipe", recipe, status=2)
                self.assertFalse((self.folder / "bad.png").exists())

    def test_same_photos(self):
        photo = ROOT / "examples/7280.dng"
        for source, name, options in [
            (photo, "ordinary.jpg", ["--exposure", "1"]),
            (photo, "HDR.jpg", ["--ultra-hdr", "--exposure", "1"]),
            (photo, "rgb.jpg", ["--ultra-hdr", "--exposure", "1", "--rgb-gain-map"]),
            (photo, "recipe.jpg", ["--ultra-hdr", "--recipe", ROOT / "examples/light.moondng.json",
                                    "--rgb-gain-map", "--gain-map-scale", "2", "--headroom", "8"]),
            (photo, "detail.JPEG", ["--ultra-hdr", "--exposure", "1", "--quality", "88",
                                    "--headroom", "3.5", "--gain-map-scale", "2"]),
            (photo, "larger-than-input.pfm", []),
            (self.ramp, "相机配置.png", ["--camera-profile", "Studio"]),
        ]:
            reference = self.folder / name
            subprocess.run([CLI, "develop", source, reference, *options], check=True)
            for target in ("js", "wasm-gc"):
                with self.subTest(target=target, name=name):
                    out = self.folder / (target + "-" + name)
                    self.assertEqual(self.node(target, source, out, *options).stderr, b"")
                    self.assertTrue(filecmp.cmp(reference, out, shallow=False), name)

    def test_errors_do_not_publish_or_replace_files(self):
        invalid = self.folder / "truncated.dng"
        invalid.write_bytes(fixture()[:-1])
        for target in ("js", "wasm-gc"):
            with self.subTest(target=target):
                out = self.folder / (target + ".jpg")
                before = set(self.folder.iterdir())
                self.node(target, self.ramp, out, "--ultra-hdr", "--headroom", "1", status=2)
                self.node(target, invalid, out, "--ultra-hdr", status=1)
                self.assertEqual(set(self.folder.iterdir()), before)
                out.write_bytes(b"existing")
                self.node(target, self.ramp, out, "--ultra-hdr", status=1)
                self.assertEqual(out.read_bytes(), b"existing")
                self.assertEqual(set(self.folder.iterdir()), before | {out})


if __name__ == "__main__":
    unittest.main(argv=sys.argv[:1])
