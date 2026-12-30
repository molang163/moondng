#!/usr/bin/env python3
"""Run the four release convert CLIs offline with the included SIGMA sample."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

from test_cli import check_report_failure, check_short_write, fixture

ROOT = Path(__file__).resolve().parent.parent
SAMPLE = ROOT / "examples/7280.dng"
EDITS = ROOT / "examples/edits.json"
COMMANDS = {
    "native": [ROOT / "_build/native/release/build/cmd/moondng/moondng.exe"],
    "wasm": ["moonrun", ROOT / "_build/wasm/release/build/cmd/moondng/moondng.wasm"],
    **{t: ["node", ROOT / "cmd/convert/main.mjs", "--target", t] for t in ("js", "wasm-gc")},
}


class ConvertTest(unittest.TestCase):
    def test_unsupported_smaller_falls_back_unless_forced(self):
        with tempfile.TemporaryDirectory() as work:
            root = Path(work)
            source, exact = root / "wide.dng", root / "auto.dng"
            source.write_bytes(fixture(bits=32, samples=bytes(range(48)), camera=True))
            subprocess.run([*COMMANDS["native"], "convert", source, exact], check=True, capture_output=True)
            for name, cmd in COMMANDS.items():
                with self.subTest(target=name):
                    out = root / (name + ".dng")
                    forced = subprocess.run([*cmd, "convert", source, out, "--distance", "0.2"],
                                            capture_output=True)
                    self.assertEqual(forced.returncode, 1)
                    self.assertFalse(out.exists())
                    result = subprocess.run([*cmd, "convert", source, out, "--lossy"], capture_output=True)
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertIn(b"saved losslessly", result.stderr)
                    self.assertNotIn(b"lossless is smaller", result.stdout)
                    self.assertEqual(out.read_bytes(), exact.read_bytes())

    @unittest.skipUnless(sys.platform.startswith("linux"), "requires Linux RLIMIT_FSIZE")
    def test_short_write(self):
        for name in ("wasm", "js", "wasm-gc"):
            with self.subTest(target=name), tempfile.TemporaryDirectory() as work:
                source = Path(work) / "input.dng"
                source.write_bytes(fixture())
                check_short_write(self, [*COMMANDS[name], "convert"], source, "copy.dng", 16)

    @unittest.skipUnless(sys.platform.startswith("linux") and Path("/dev/full").exists(),
                         "needs the Linux always-full device")
    def test_standard_output_failure(self):
        # The native cases run in test_cli.py.
        for name in ("wasm", "js", "wasm-gc"):
            with tempfile.TemporaryDirectory() as work, open("/dev/full", "wb", buffering=0) as full:
                source = Path(work) / "input.dng"
                source.write_bytes(fixture(camera=True))
                actions = [("recipe", source), ("convert", source, "copy.dng")]
                if name == "wasm":
                    actions.append(("burst", source, source, "frame.raw"))
                for args in actions:
                    with self.subTest(target=name, action=args[0]):
                        check_report_failure(self, COMMANDS[name], Path(work), full, *args)

    def test_distance_before_input(self):
        for name, cmd in COMMANDS.items():
            for value in ("NaN", "0.1_5", "1e0_0"):
                with self.subTest(target=name, value=value), tempfile.TemporaryDirectory() as work:
                    result = subprocess.run([*cmd, "convert", "missing.dng", "out.dng", "--distance", value],
                                            cwd=work, capture_output=True)
                    self.assertEqual(result.returncode, 2, result.stderr)
                    self.assertIn(b"[0.1, 3]", result.stderr.splitlines()[0])
                    self.assertFalse((Path(work) / "out.dng").exists())

    def test_convert_requires_output_before_options(self):
        for name, cmd in COMMANDS.items():
            with self.subTest(target=name), tempfile.TemporaryDirectory() as work:
                source = Path(work) / "input.dng"
                source.write_bytes(fixture())
                output = Path(work) / "--lossy"
                result = subprocess.run([*cmd, "convert", source, "--lossy"],
                                        cwd=work, capture_output=True)
                self.assertEqual(result.returncode, 2, result.stderr)
                self.assertFalse(output.exists())
                subprocess.run([*cmd, "convert", source, "./--lossy"],
                               cwd=work, capture_output=True, check=True)
                self.assertTrue(output.stat().st_size)

    def test_invalid_recipe_is_a_usage_error(self):
        with tempfile.TemporaryDirectory() as work:
            root = Path(work)
            recipe, out = root / "settings.json", root / "out.dng"
            for name, command in COMMANDS.items():
                for data, expected in [(None, 1), (b"", 2), (b"\xff", 2),
                                       (b'{"version": 1}', 2)]:
                    with self.subTest(target=name, data=data):
                        if data is None:
                            recipe.unlink(missing_ok=True)
                        else:
                            recipe.write_bytes(data)
                        result = subprocess.run(
                            [*command, "convert", SAMPLE, out, "--recipe", recipe],
                            capture_output=True,
                        )
                        self.assertEqual(result.returncode, expected, result.stderr)
                        self.assertIn(b"recipe" if data is not None else b"settings.json", result.stderr)
                        self.assertFalse(out.exists())

    def test_first_edit_and_conflicting_recipes(self):
        rdf = b'<r:RDF xmlns:r="http://www.w3.org/1999/02/22-rdf-syntax-ns#"'
        desc = b'<r:Description xmlns:m="https://github.com/molang163/moondng/ns/1.0/" m:Edits="e30="/>'
        with tempfile.TemporaryDirectory() as work:
            d = Path(work)
            empty, repeated = d / "empty.dng", d / "repeated.dng"
            empty.write_bytes(fixture(digests=[(700, rdf + b"/>")]))
            repeated.write_bytes(fixture(digests=[(700, rdf + b">" + desc * 2 + b"</r:RDF>")]))
            for name, cmd in COMMANDS.items():
                with self.subTest(target=name):
                    out = d / (name + ".dng")
                    subprocess.run([*cmd, "convert", empty, out, "--recipe", EDITS],
                                   check=True, capture_output=True)
                    self.assertIn(b'crs:Exposure2012="0.75"', out.read_bytes())
                    self.assertEqual(out.read_bytes(), (d / "native.dng").read_bytes())
                    bad = subprocess.run([*cmd, "recipe", repeated], capture_output=True)
                    self.assertNotEqual(bad.returncode, 0)
                    self.assertIn(b"duplicate moondng XMP recipe", bad.stderr)

    def test_large_private_data(self):
        # Span two complete readback blocks and a short final block.
        private = b"Camera\0" + bytes(range(251)) * 8500 + b"end"
        with tempfile.TemporaryDirectory() as work:
            source = Path(work) / "private.dng"
            source.write_bytes(fixture(digests=[(50740, private)]))
            for name, cmd in COMMANDS.items():
                with self.subTest(target=name):
                    out = Path(work) / (name + ".dng")
                    subprocess.run([*cmd, "convert", source, out], check=True, capture_output=True)
                    data = out.read_bytes()
                    self.assertEqual(data.count(private), 1)
                    self.assertEqual(data, (Path(work) / "native.dng").read_bytes())

    def test_smaller_uses_lossless_for_sigma(self):
        with tempfile.TemporaryDirectory() as work:
            for name, cmd in COMMANDS.items():
                with self.subTest(target=name):
                    folder = Path(work) / name
                    folder.mkdir()
                    def convert(label, *options):
                        dest = folder / (label + ".dng")
                        run = subprocess.run([*cmd, "convert", SAMPLE, dest, *options],
                                             capture_output=True, check=True)
                        return dest.read_bytes(), run.stdout

                    original, _ = convert("auto")
                    compact, message = convert("compact", "--lossy")
                    self.assertIn(b"lossless is smaller here, verified decoding and digest", message)
                    self.assertNotIn(b"lossy JPEG XL", message)
                    self.assertEqual(compact, original)
                    forced, message = convert("forced", "--lossy", "--distance", "0.2")
                    self.assertIn(b"lossy JPEG XL distance 0.2", message)
                    self.assertGreater(len(forced), len(compact))
                    self.assertEqual(list(folder.glob(".moondng-*.tmp")), [])

    def test_lossy_is_explicit_and_requires_a_new_file(self):
        with tempfile.TemporaryDirectory() as work:
            d = Path(work)
            source = d / "my original.dng"
            original = fixture()
            source.write_bytes(original)
            for name, cmd in COMMANDS.items():
                with self.subTest(target=name):
                    out = d / (name + " lossy.dng")
                    for opts in [["--distance"], ["--distance", "0"], ["--distance", "-1"],
                                 ["--distance", "NaN"], ["--distance", "3.01"],
                                 ["--distance", "bad"], ["--lossy", "0.2"],
                                 ["--distance", "0.2", "--compression", "jxl"],
                                 ["--compression", "jpeg", "--lossy"], ["--lossy", "--lossy"],
                                 ["--distance", "0.2", "--distance", "1"]]:
                        result = subprocess.run([*cmd, "convert", source, out, *opts],
                                                capture_output=True)
                        self.assertEqual(result.returncode, 2, opts)
                        self.assertFalse(out.exists())
                    for path in [source, out]:
                        result = subprocess.run([*cmd, "convert", source, path, "--lossy", "--distance", "0.2",
                                                 "--recipe", EDITS], capture_output=True)
                        if path == source:
                            self.assertNotEqual(result.returncode, 0)
                            self.assertEqual(source.read_bytes(), original)
                        else:
                            self.assertEqual(result.returncode, 0, result.stderr)
                            self.assertIn(b"lossy JPEG XL distance 0.2", result.stdout)
                    self.assertEqual(out.read_bytes(), (d / "native lossy.dng").read_bytes())
                    self.assertIn(b'crs:Exposure2012="0.75"', out.read_bytes())
                    for mode, options in [("auto", []), ("lossy", ["--lossy"]),
                                          ("explicit", ["--distance", "0.3"])]:
                        another = d / f"{name} {mode} copy.dng"
                        result = subprocess.run([*cmd, "convert", out, another, *options],
                                                capture_output=True, check=True)
                        self.assertEqual(b"kept original" in result.stdout, mode != "explicit")
                        self.assertEqual(b"lossy JPEG XL distance" in result.stdout, mode == "explicit")
                        self.assertEqual(b"5% larger" in result.stderr,
                                         another.stat().st_size * 20 > out.stat().st_size * 21)
                    for n, opts in enumerate([["--distance", "0.3"],
                                              ["--lossy", "--distance", "0.3"],
                                              ["--distance", "0.3", "--lossy"]]):
                        other = d / f"{name}-{n}.dng"
                        result = subprocess.run([*cmd, "convert", source, other, *opts],
                                                capture_output=True, check=True)
                        self.assertIn(b"lossy JPEG XL distance 0.3", result.stdout)
                        self.assertEqual(other.read_bytes(), (d / "native-0.dng").read_bytes())

    def test_convert(self):
        with tempfile.TemporaryDirectory() as work:
            d = Path(work)
            broken = d / "corrupt strip.dng"
            broken.write_bytes(fixture(samples=b"invalid zlib data", compression=8))
            invalid = d / "bad.json"
            invalid.write_text('{"exposur": 1}')
            bad_mask = d / "bad mask.json"
            bad_mask.write_text('{"locals":[{"shape":{"kind":"stored","name":"Sky"},"exposur":2}]}')
            recipe = d / "local.json"
            changes = {
                "geometry": {"width": 0.75}, "curve": [[0, 0], [0.5, 0.6], [1, 1]],
                "mixer": [{"hue": 23}],
                "locals": [
                    {"shape": {"kind": "stored", "name": "天空"}, "exposure": -1.5},
                    {"shape": {"kind": "brush", "strokes": [{"points": [[0.2, 0.3]]}]}},
                ],
            }
            recipe.write_text(json.dumps(changes))
            wide = d / "uint32.dng"
            wide.write_bytes(fixture(samples=bytes(4 * 3 * 4), bits=32))
            expected = json.loads(EDITS.read_text())
            for name, cmd in COMMANDS.items():
                with self.subTest(target=name):
                    def run(*args, fail=False):
                        p = subprocess.run([*cmd, *args], capture_output=True, text=True)
                        self.assertEqual(p.returncode == 0, not fail, (args, p.stderr))
                        return p.stdout

                    out = d / (name + ".dng")
                    self.assertIsNone(json.loads(run("recipe", SAMPLE)))
                    run("convert", SAMPLE, out, "--recipe", EDITS, "--compression", "jpeg")
                    data = out.read_bytes()
                    self.assertEqual(data, (d / "native.dng").read_bytes())
                    actual = json.loads(run("recipe", out))
                    self.assertEqual(actual["version"], 1)
                    self.assertEqual(actual["sampling"], {"width": 2048, "height": 2048, "touch": False})
                    self.assertEqual({k: actual["edits"][k] for k in expected}, expected)
                    run("convert", SAMPLE, out, fail=True)
                    self.assertEqual(out.read_bytes(), data)
                    copy = d / (name + " copy.dng")
                    run("convert", out, copy, "--compression", "none")
                    self.assertEqual(json.loads(run("recipe", copy)), actual)
                    xl = d / (name + " xl.dng")
                    run("convert", SAMPLE, xl, "--compression", "jxl", "--recipe", EDITS)
                    self.assertEqual(xl.read_bytes(), (d / "native xl.dng").read_bytes())
                    self.assertEqual(json.loads(run("recipe", xl)), actual)
                    jpeg = d / (name + " from xl.dng")
                    run("convert", xl, jpeg, "--compression", "jpeg")
                    self.assertEqual(jpeg.read_bytes(), (d / "native from xl.dng").read_bytes())
                    local = d / (name + " local.dng")
                    kept = run("convert", out, local, "--recipe", recipe)
                    self.assertIn("kept original", kept)
                    saved = d / "saved.json"
                    saved.write_text(run("recipe", local))
                    updated = json.loads(saved.read_text())["edits"]
                    self.assertEqual(updated["geometry"]["width"], 0.75)
                    self.assertEqual(updated["curve"], changes["curve"])
                    self.assertEqual(updated["mixer"][0]["hue"], 23)
                    self.assertEqual(updated["locals"][0]["shape"], changes["locals"][0]["shape"])
                    self.assertEqual(updated["locals"][0]["exposure"], -1.5)
                    stroke = updated["locals"][1]["shape"]["strokes"][0]
                    self.assertEqual(stroke["points"], [[0.2, 0.3]])
                    again = d / (name + " again.dng")
                    run("convert", out, again, "--recipe", saved)
                    self.assertEqual(local.read_bytes(), again.read_bytes())
                    studio = d / "studio.moondng.json"
                    studio.write_text(json.dumps({
                        "version": 1, "edits": updated, "format": "jpg", "bits": 8,
                        "edge": 1600, "quality": 92,
                        "sampling": {"width": 1006, "height": 746, "touch": False},
                    }))
                    imported = d / (name + " from studio.dng")
                    run("convert", out, imported, "--recipe", studio)
                    embedded = json.loads(run("recipe", imported))
                    self.assertEqual(embedded["edits"], updated)
                    self.assertEqual(embedded["sampling"], json.loads(studio.read_text())["sampling"])
                    saved.write_text(json.dumps(embedded))
                    restored = d / (name + " restored.dng")
                    run("convert", out, restored, "--recipe", saved)
                    self.assertEqual(restored.read_bytes(), imported.read_bytes())
                    studio.write_text('{"version": 1, "edits": {"exposure": 0.5}}')
                    for source, options in [(broken, []), (wide, ["--compression", "jxl"]),
                                            (SAMPLE, ["--recipe", invalid]),
                                            (SAMPLE, ["--recipe", bad_mask]),
                                            (SAMPLE, ["--recipe", studio]),
                                            (SAMPLE, ["--recipe", EDITS, "--recipe", EDITS])]:
                        bad = d / "unexpected.dng"
                        run("convert", source, bad, *options, fail=True)
                        self.assertFalse(bad.exists())


if __name__ == "__main__":
    unittest.main()
