#!/usr/bin/env python3
"""Exercise the built CLI on a small, original Bayer ramp, without downloads."""
from concurrent.futures import ThreadPoolExecutor
from hashlib import md5
import json
from pathlib import Path
from struct import pack, unpack
import subprocess
import sys
import tempfile
from threading import Barrier
import unittest
import zlib

CLI = Path(sys.argv[1]).resolve() if __name__ == "__main__" else None
RECIPE = Path(__file__).resolve().parents[1] / "examples/light.moondng.json"
RAMP = pack("<12H", *(i * 257 for i in range(12)))
# The 6x5 uint16 ramp in jpeg_xl_wbtest.mbt (17 + 251*i).
JXL_RAMP = bytes.fromhex("ff0a2020fc00458b08000100cc004b188b1501125e1851b75f40e832650c7305"
                         "fbbf05575006385276f8eb9c73b130ec39d439ec43853d7b3075ce13c4c3b0c701")


def fixture(strip_offset=8, *, width=4, height=3, samples=RAMP, profile_gain=False,
            compression=1, bits=16, sample_format=1, predictor=1, profiles=False,
            camera=False, backward=None, digests=(), extra_tags=(),
            orientation=6, pattern=0x00010102, active=None):
    # One BGGR strip, orientation 6. Store samples and calibration before the IFD.
    matrix = b"".join(pack("<ii", int(i % 4 == 0), 1) for i in range(9))
    neutral = pack("<6I", 1, 1, 1, 1, 1, 1)
    strip = samples + bytes(len(samples) % 2)
    payload = strip + matrix + neutral
    version = 0x00000701 if compression == 52546 else 0x00000601 if profile_gain else 0x00000401
    entries = [
        (256, 4, 1, width), (257, 4, 1, height), (258, 3, 1, bits),
        (259, 3, 1, compression), (262, 3, 1, 32803), (273, 4, 1, strip_offset),
        (274, 3, 1, orientation), (277, 3, 1, 1), (278, 4, 1, height),
        (279, 4, 1, len(samples)), (33421, 3, 2, 0x00020002),
        (33422, 1, 4, pattern), (50706, 1, 4, version),
        (50721, 10, 9, 8 + len(strip)), (50728, 5, 3, 8 + len(strip) + len(matrix)),
    ]
    entries.extend(extra_tags)
    if active is not None:
        entries.append((50829, 4, 4, 8 + len(payload)))
        payload += pack("<4I", *active)
    if camera:
        entries.append((50708, 2, 4, int.from_bytes(b"Cam\0", "little")))
    if backward is not None:
        entries.append((50707, 1, 4, int.from_bytes(bytes(backward), "little")))
    if predictor != 1:
        entries.append((317, 3, 1, predictor))
    if sample_format != 1:
        entries.append((339, 3, 1, sample_format))
    for tag, value in digests:
        entries.append((tag, 1, len(value), 8 + len(payload)))
        payload += value
    if profile_gain:
        # Two knots per corner. Different horizontal, vertical and intensity gradients.
        curves = pack("<2I4dI5f8f", 2, 2, 1, 1, 0, 0, 2, 0, 1, 0, 0, 0,
                      2, 1, 1, .5, 1.5, .5, 3, 1)
        entries.append((52525, 7, len(curves), 8 + len(payload)))
        payload += curves
    if profiles:
        # Different byte order, a gap before the IFD, and all CR fields
        # relative to the start of this embedded profile (not the TIFF).
        base = 8 + len(payload)
        entries.extend([(50933, 4, 1, base), (50934, 2, 7, base+160),
                        (50936, 2, 4, int.from_bytes(b"Day\0", "little"))])
        directory = [(50721, 10, 9, 88), (50778, 3, 1, 21 << 16),
                     (50936, 2, 7, 160), (50940, 11, 6, 168), (51109, 10, 1, 192)]
        cr = pack(">2sHI8xH", b"MM", 0x4352, 16, len(directory))
        cr += b"".join(pack(">HHII", *entry) for entry in directory) + bytes(10)
        cr += b"".join(pack(">ii", int(i % 4 == 0), 1) for i in range(9))
        payload += cr + b"Studio\0\0" + pack(">6fii", 0, 0, .5, .75, 1, 1, 1, 1)
    return (pack("<2sHI", b"II", 42, 8 + len(payload)) + payload + pack("<H", len(entries))
            + b"".join(pack("<HHII", *entry) for entry in sorted(entries)) + pack("<I", 0))


def check_burst_mismatch(test, command, folder):
    # Equal basenames need paths. A later explicit reference reverses the comparison.
    first, other = "甲/frame.dng", "乙/frame.dng"
    for path in (first, other):
        (folder / path).parent.mkdir()

    def camera(tag, name):
        tags = [(tag, 2, 4, int.from_bytes(name, "little"))]
        if tag == 50708:
            # Without an explicit Model the decoder uses UniqueCameraModel as Model.
            tags.append((272, 2, 4, int.from_bytes(b"Cam", "little")))
        return fixture(extra_tags=tags)

    for field, a, b, left, right in [
        ("camera make", camera(271, b"AAA"), camera(271, b"BBB"), '"AAA"', '"BBB"'),
        ("camera model", camera(272, b"M01"), camera(272, b"M02"), '"M01"', '"M02"'),
        ("UniqueCameraModel", camera(50708, b"U01"), camera(50708, b"U02"), '"U01"', '"U02"'),
        ("orientation", fixture(), fixture(orientation=8), "6", "8"),
        ("size", fixture(), fixture(width=3, height=4), "4x3", "3x4"),
        ("active area", fixture(), fixture(active=(0, 1, 3, 4)), "4x3 at (0,0)", "3x3 at (1,0)"),
        ("Bayer pattern", fixture(), fixture(pattern=0x02010100), "BGGR", "RGGB"),
    ]:
        with test.subTest(field=field):
            (folder / first).write_bytes(a)
            (folder / other).write_bytes(b)
            args = [*command, "burst", first, other, "out.dng"]
            if field == "orientation":
                args += ["--reference", other, "--bracket"]
                expected = f'"{first}" has {left}, "{other}" has {right}'
            else:
                expected = f'"{other}" has {right}, "{first}" has {left}'
            result = subprocess.run(args, cwd=folder, capture_output=True)
            test.assertEqual(result.returncode, 1, result.stderr)
            test.assertIn(f"burst {field} mismatch: {expected}", result.stderr.decode())
            test.assertFalse((folder / "out.dng").exists())


def check_burst_readback(test, command, folder):
    # A null GPS link is skipped in a RAW SubIFD, but invalid in IFD0.
    # With no IFD0 GPS to keep, the merged directory cannot be reopened.
    for time in (1, 2):
        samples = pack("<1024H", *((i * 23 + 1000) * time for i in range(1024)))
        raw = fixture(width=32, height=32, samples=samples, extra_tags=[(34853, 4, 1, 0)])
        offset, = unpack("<I", raw[4:8])
        root = (pack("<H", 4) + pack("<HHII", 330, 4, 1, offset)
                + pack("<HHII", 33434, 5, 1, len(raw)) + pack("<HHII", 34855, 3, 1, 100)
                + pack("<HHII", 50706, 1, 4, 0x00000401) + bytes(4))
        data = raw[:4] + pack("<I", len(raw) + 8) + raw[8:] + pack("<II", time, 100) + root
        (folder / f"{time}.dng").write_bytes(data)

    subprocess.run([*command, "burst", "1.dng", "copy.dng"], cwd=folder, capture_output=True, check=True)
    test.assertEqual((folder / "copy.dng").read_bytes(), (folder / "1.dng").read_bytes())
    for args in [("denoise", "1.dng", "denoise.dng"), ("burst", "1.dng", "1.dng", "burst.dng"),
                 ("burst", "--bracket", "1.dng", "2.dng", "bracket.dng")]:
        with test.subTest(args=args):
            before = set(folder.iterdir())
            result = subprocess.run([*command, *args], cwd=folder, capture_output=True)
            test.assertEqual(result.returncode, 1, result.stderr)
            test.assertIn(b"null gps directory pointer", result.stderr)
            test.assertFalse(result.stdout)
            test.assertEqual(set(folder.iterdir()), before)


def check_report_failure(test, command, folder, full, *args):
    """Fail on an unwritable report, keeping any fully verified output."""
    run = [*command, *args]
    good = subprocess.run(run, cwd=folder, capture_output=True, check=True)
    test.assertTrue(good.stdout)
    output = folder / args[-1] if args[0] != "recipe" else None
    if output:
        expected = output.read_bytes()
        output.unlink()
    result = subprocess.run(run, cwd=folder, stdout=full, stderr=subprocess.PIPE)
    test.assertEqual(result.returncode, 1, result.stderr)
    test.assertIn(b"standard output", result.stderr)
    if output:
        test.assertEqual(output.read_bytes(), expected)


def check_short_write(test, command, source, name, limit):
    """Limit the file, then retry the exact same path and reject overwriting it."""
    import resource
    import signal

    def limit_output():
        signal.signal(signal.SIGXFSZ, signal.SIG_IGN)
        resource.setrlimit(resource.RLIMIT_FSIZE, (limit, limit))

    folder = source.parent
    before = set(folder.iterdir())
    output = folder / name
    args = [*command, source, output]
    result = subprocess.run(args, cwd=folder, capture_output=True, preexec_fn=limit_output)
    test.assertEqual(result.returncode, 1, result.stderr)
    test.assertEqual(set(folder.iterdir()), before)
    test.assertIn(name.encode(), result.stderr)
    test.assertNotIn(b"WriterError.TransportError", result.stderr)
    test.assertNotIn(b"verified", result.stdout)
    subprocess.run(args, cwd=folder, capture_output=True, check=True)
    complete = output.read_bytes()
    test.assertGreater(len(complete), limit)
    result = subprocess.run(args, cwd=folder, capture_output=True)
    test.assertEqual(result.returncode, 1, result.stderr)
    test.assertEqual(output.read_bytes(), complete)
    test.assertEqual(set(folder.iterdir()), before | {output})


class CliTest(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.folder = Path(work.name)
        self.source = self.folder / "Bayer ramp.dng"
        self.source.write_bytes(fixture())

    def cli(self, *args, status=0):
        return self.cli_result(*args, status=status).stdout

    def cli_result(self, *args, status=0):
        result = subprocess.run([CLI, *args], cwd=self.folder, capture_output=True)
        self.assertEqual(result.returncode, status, result.stderr)
        if status:
            self.assertIn(b"moondng:", result.stderr)
        return result

    def test_camera_look_distinguishes_missing_preview_from_bad_input(self):
        self.assertEqual(self.cli("camera-look", self.source), b"null\n")
        self.source.write_bytes(fixture()[:-1])
        self.cli("camera-look", self.source, status=1)

    def test_batch_validates_the_recipe_before_writing(self):
        recipe = self.folder / "edits.json"
        for text in ["{", "{}", '{"version":1,"edits":{}}',
                     json.dumps({**json.loads(RECIPE.read_text()), "format": "../../foo"})]:
            recipe.write_text(text)
            self.cli("batch", ".", "out", "--recipe", recipe, status=2)
            self.assertFalse((self.folder / "out").exists())
        self.cli("batch", ".", "out", "--recipe", "absent", status=1)
        self.cli("batch", ".", self.source, "--recipe", RECIPE, status=1)
        self.assertEqual(self.source.read_bytes(), fixture())

    def test_recipe_byte_order_marks(self):
        self.source.write_bytes(fixture(camera=True))
        text = RECIPE.read_text(encoding="utf-8")
        for encoding in ("utf-8", "utf-8-sig", "utf-16-le", "utf-16-be"):
            with self.subTest(encoding=encoding):
                out = self.folder / encoding
                out.mkdir()
                recipe = out / "edit.json"
                marked = "\ufeff" + text if encoding.startswith("utf-16") else text
                recipe.write_bytes(marked.encode(encoding))
                self.cli("develop", self.source, out / "one.jpg", "--recipe", recipe)
                self.cli("batch", ".", out, "--recipe", recipe)
                self.cli("convert", self.source, out / "copy.dng", "--recipe", recipe)
                for name in ("one.jpg", "Bayer ramp.jpg", "copy.dng"):
                    self.assertEqual((out / name).read_bytes(), (self.folder / "utf-8" / name).read_bytes())

    def test_explicit_recipe_errors(self):
        recipe = self.folder / "bad.json"
        recipe.write_bytes(b"\xff")
        for command, source, target in [("batch", ".", "out"), ("develop", self.source, "one.png"),
                                         ("convert", self.source, "copy.dng")]:
            for path, status in [(recipe, 2), ("", 2), ("--recipe", 2), ("missing", 1)]:
                with self.subTest(command=command, path=path):
                    self.cli(command, source, target, "--recipe", path, status=status)
                    self.assertFalse((self.folder / target).exists())

    def test_batch_reports_each_failure_and_preserves_completed_files(self):
        output = self.folder / "out"
        output.mkdir()
        self.cli("batch", output, "empty", "--recipe", RECIPE, status=1)
        (self.folder / "nested.dng").mkdir()
        (self.folder / "nested.dng/inner.dng").write_bytes(fixture())
        (self.folder / "untouched.txt").write_bytes(b"not a photo")
        (self.folder / "broken.dng").write_bytes(b"truncated")
        (self.folder / "月光.DnG").write_bytes(fixture(camera=True))
        existing = output / "Bayer ramp.jpg"
        existing.write_bytes(b"keep")
        result = subprocess.run([CLI, "batch", ".", output, "--recipe", RECIPE],
                                cwd=self.folder, capture_output=True, encoding="utf-8")
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn("broken.dng", result.stderr)
        self.assertIn("Bayer ramp.jpg", result.stderr)
        self.assertIn("2 of 3", result.stderr)
        self.assertEqual(result.stdout.splitlines(), [str(output / "月光.jpg")])
        self.assertEqual(existing.read_bytes(), b"keep")
        self.assertEqual(sorted(p.name for p in output.iterdir()), ["Bayer ramp.jpg", "月光.jpg"])
        self.assertTrue((output / "月光.jpg").read_bytes().endswith(b"\xff\xd9"))
        self.assertEqual(self.source.read_bytes(), fixture())

    def test_batch_applies_saved_edits_in_name_order(self):
        (self.folder / "1 long name.DNG").write_bytes(fixture())
        (self.folder / "2.DNG").write_bytes(fixture())
        out = self.folder / "new" / "photos"
        paths = self.cli("batch", ".", out, "--recipe", RECIPE)
        first, second = out / "2.jpg", out / "Bayer ramp.jpg"
        self.assertEqual(paths.decode().splitlines(), [str(out / "1 long name.jpg"), str(first), str(second)])
        self.assertEqual(first.read_bytes(), second.read_bytes())
        values = json.loads(RECIPE.read_text())
        values["edits"]["exposure"] = -2
        (self.folder / "dim.json").write_text(json.dumps(values))
        self.cli("batch", ".", "dim", "--recipe", "dim.json")
        self.assertNotEqual((self.folder / "dim/2.jpg").read_bytes(), first.read_bytes())

    def test_batch_continues_after_a_missing_link_target(self):
        try:
            (self.folder / "0.DNG").symlink_to("missing")
        except (OSError, NotImplementedError):
            self.skipTest("symlinks unavailable")
        result = subprocess.run([CLI, "batch", ".", "out", "--recipe", RECIPE],
                                cwd=self.folder, capture_output=True, encoding="utf-8")
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn("cannot open input", result.stderr)
        self.assertIn("0.DNG", result.stderr)
        self.assertIn("1 of 2", result.stderr)
        self.assertTrue((self.folder / "out/Bayer ramp.jpg").is_file())

    def test_check_distinguishes_diagnostics_from_decode_errors(self):
        # The ramp has no UniqueCameraModel. info can still describe it.
        report = json.loads(self.cli("check", self.source, status=1))
        self.assertEqual([i["field"] for i in report["issues"]], ["UniqueCameraModel"])
        self.assertEqual(report.pop("image_digest"), {"status": "absent", "checks": []})
        self.assertEqual(report, json.loads(self.cli("info", self.source))["compatibility"])
        samples = pack("<12I", *range(12))
        compressed = fixture(camera=True, bits=32, compression=8, samples=zlib.compress(samples),
                             backward=(1, 1, 0, 0))
        self.source.write_bytes(compressed)
        report = json.loads(self.cli("check", self.source, status=1))
        self.assertEqual([i["field"] for i in report["issues"]], ["DNGBackwardVersion"])
        self.assertEqual(report["minimum_reader"], "1.4.0.0")
        self.cli("raw", self.source, "out.raw")
        self.assertEqual((self.folder / "out.raw").read_bytes(), samples)
        self.assertEqual(self.source.read_bytes(), compressed)
        self.source.write_bytes(fixture(camera=True, backward=(1, 5, 0, 0)))
        report = json.loads(self.cli("check", self.source, status=1))
        self.assertEqual([i["field"] for i in report["issues"]], ["DNGBackwardVersion"])
        self.assertEqual(report["file_version"], "1.4.0.0")
        self.assertEqual(report["backward_version"], "1.5.0.0")
        self.assertTrue(report["backward_version_explicit"])
        report.pop("image_digest")
        self.assertEqual(report, json.loads(self.cli("info", self.source))["compatibility"])
        self.source.write_bytes(fixture(camera=True, backward=(1, 7, 1, 1)))
        self.assertEqual(self.cli("check", self.source, status=1), b"")
        self.source.write_bytes(fixture(camera=True))
        report = json.loads(self.cli("check", self.source))
        self.assertEqual(report["issues"], [])
        self.assertEqual(report["minimum_reader"], "1.0.0.0")
        self.assertFalse(report["backward_version_explicit"])

    def test_check_detects_cleared_pixels_without_blocking_exports(self):
        # One logical tile. The legacy tag hashes rows, the new one hashes
        # the list of tile digests. The stored bytes stay fixed in both files.
        def digests(data):
            rows = md5(data, usedforsecurity=False).digest()
            return [(50972, rows), (51111, md5(rows, usedforsecurity=False).digest())]

        original = fixture(camera=True, digests=digests(RAMP))
        cleared = RAMP[:8] + bytes(8) + RAMP[16:]
        for pixels, status in [(RAMP, "match"), (cleared, "mismatch")]:
            data = original[:8] + pixels + original[8+len(pixels):]
            self.source.write_bytes(data)
            result = json.loads(self.cli("check", self.source, status=int(status == "mismatch")))
            self.assertEqual(result["issues"], [])
            checks = [dict(tag=tag, expected=expected.hex(), actual=actual.hex(), matches=actual == expected)
                      for (tag, expected), (_, actual) in zip(digests(RAMP), digests(pixels))]
            self.assertEqual(result["image_digest"], dict(status=status, checks=checks))
        self.cli("raw", self.source, "cleared.raw")
        self.assertEqual((self.folder / "cleared.raw").read_bytes(), cleared)
        self.cli("develop", self.source, "cleared.ppm")
        self.assertTrue((self.folder / "cleared.ppm").read_bytes().startswith(b"P6"))
        self.assertEqual(self.source.read_bytes(), data)

    def test_check_collects_later_sof3_diagnostics_during_digest_verification(self):
        # Two components, one scan each. Each zero difference consumes one bit.
        header = bytes.fromhex("ffd8 ffc3 000e 0c 0002 0002 02 001100 011100 ffc4 0014 0001") + bytes(16)
        rows = md5(pack("<8H", *([2048] * 8)), usedforsecurity=False).digest()
        for se, ah in [(0, 0), (63, 0), (0, 1)]:
            jpeg = (header + bytes.fromhex("ffda 0008 010000010000 0f ffda 0008 01010001")
                    + bytes([se, ah << 4, 15, 255, 217]))
            self.source.write_bytes(fixture(camera=True, height=2, bits=12, compression=7,
                                            samples=jpeg, digests=[(50972, rows)]))
            self.assertEqual(json.loads(self.cli("info", self.source))["compatibility"]["issues"], [])
            result = json.loads(self.cli("check", self.source, status=int(bool(se or ah))))
            self.assertEqual([i["field"] for i in result["issues"]], ["SOF3"] if se or ah else [])
            self.assertEqual(result["image_digest"]["status"], "match")

    @unittest.skipUnless(sys.platform.startswith("linux") and Path("/dev/full").exists(),
                         "needs the Linux always-full device")
    def test_standard_output_failure(self):
        self.source.write_bytes(fixture(camera=True))
        with open("/dev/full", "wb", buffering=0) as full:
            for action in ("info", "tags", "check", "verify", "recipe"):
                with self.subTest(action=action):
                    self.assertTrue(self.cli(action, self.source, status=1 if action == "verify" else 0))
                    result = subprocess.run([CLI, action, self.source], cwd=self.folder,
                                            stdout=full, stderr=subprocess.PIPE)
                    self.assertEqual(result.returncode, 1, result.stderr)
                    self.assertIn(b"standard output", result.stderr)
            for args in [("convert", self.source, "copy.dng"),
                         ("burst", self.source, self.source, "frame.raw")]:
                with self.subTest(action=args[0]):
                    check_report_failure(self, [CLI], self.folder, full, *args)

    def test_directory_read_error_names_input(self):
        result = subprocess.run([CLI, "info", self.folder], capture_output=True)
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn(str(self.folder).encode(), result.stderr)
        self.assertNotIn(b"invalid DNG", result.stderr)
        self.assertNotIn(b"File::size()", result.stderr)

    def test_raw_requires_output_before_linearized_flag(self):
        self.cli("raw", self.source, "--linearized", status=2)
        path = self.folder / "--linearized"
        self.assertFalse(path.exists())
        self.cli("raw", self.source, "./--linearized")
        self.assertEqual(path.read_bytes(), RAMP)

    def test_info_raw_and_no_overwrite(self):
        meta = json.loads(self.cli("info", self.source))
        self.assertEqual((meta["width"], meta["height"], meta["bayer"]), (4, 3, "BGGR"))
        self.cli("raw", self.source, "original.raw")
        self.assertEqual((self.folder / "original.raw").read_bytes(), RAMP)
        self.cli("raw", self.source, self.source, status=1)
        self.assertEqual(self.source.read_bytes(), fixture())

    def test_eight_writers_create_one_intact_output(self):
        sources = [self.folder / f"{i}.dng" for i in range(8)]
        pixels = [pack("<H", i + 1) * (256 * 256) for i in range(8)]
        for source, data in zip(sources, pixels):
            source.write_bytes(fixture(width=256, height=256, samples=data))
        output = self.folder / "shared.raw"
        before = set(self.folder.iterdir())
        start = Barrier(len(sources))

        def write(source):
            start.wait(timeout=10)
            return subprocess.run([CLI, "raw", source, output], cwd=self.folder,
                                  capture_output=True, timeout=30)

        with ThreadPoolExecutor(len(sources)) as pool:
            results = list(pool.map(write, sources))
        codes = [r.returncode for r in results]
        self.assertEqual(sorted(codes), [0] + [1] * 7)
        self.assertEqual(output.read_bytes(), pixels[codes.index(0)])
        self.assertEqual(set(self.folder.iterdir()), before | {output})

    def test_overlapping_numeric_field_cannot_hide_larger_sensor(self):
        dng = fixture(camera=True)
        first, = unpack("<I", dng[4:8])
        count, = unpack("<H", dng[first:first+2])
        payload = len(dng) + 12  # add one LONG entry to the first directory
        second = payload + 8
        strip = second + len(dng) - first
        entries = []
        for at in range(first + 2, len(dng) - 4, 12):
            code, kind, n, value = unpack("<HHII", dng[at:at+12])
            value = {256: 8, 257: 6, 273: strip, 278: 6, 279: 96}.get(code, value)
            entries.append(pack("<HHII", code, kind, n, value))
        first_ifd = dng[:first] + pack("<H", count + 1) + dng[first+2:-4]
        pixels = pack("<48H", *range(48))
        large = pack("<H", count) + b"".join(entries) + bytes(4) + pixels
        for n in (2, 3):
            extra = pack("<HHIII", 65000, 4, n, payload, second)
            self.source.write_bytes(first_ifd + extra + bytes(8) + large)
            if n == 2:
                self.cli("raw", self.source, "large.raw")
                self.assertEqual((self.folder / "large.raw").read_bytes(), pixels)
            else:
                # A third LONG would cover four bytes of the second directory.
                self.cli("raw", self.source, "bad.raw", status=1)
                self.assertFalse((self.folder / "bad.raw").exists())

    def test_wide_exports_preserve_codes_and_signed_zero(self):
        for bits, row, expected in (
            (16, pack("<4e", -0., -.25, 2**-24, 1.25), (-0., -.25, 2**-24, 1.25)),
            (24, bytes.fromhex("000080 0000bd 010000 00403f"), (-0., -.25, 2**-78, 1.25)),
            (32, pack("<4f", -0., -.25, 2**-149, 1.25), (-0., -.25, 2**-149, 1.25)),
        ):
            with self.subTest(bits=bits):
                self.source.write_bytes(fixture(bits=bits, sample_format=3, compression=8,
                                                samples=zlib.compress(row * 3)))
                meta = json.loads(self.cli("info", self.source))
                self.assertEqual((meta["bits"], meta["sample_format"], meta["predictor"]), (bits, 3, 1))
                path = self.folder / f"fp{bits}.raw"
                self.cli("raw", self.source, path)
                self.assertEqual(path.read_bytes(), pack("<4f", *expected) * 3)
                self.cli("develop", self.source, f"fp{bits}.png")
        codes = pack("<4I", 0, 65536, 2**31, 2**32-1) * 3
        self.source.write_bytes(fixture(bits=32, samples=codes))
        self.cli("raw", self.source, "wide.raw")
        self.assertEqual((self.folder / "wide.raw").read_bytes(), codes)

    def test_block_trailers_are_reported_after_complete_data_only(self):
        for compression, bits, raw in [(1, 16, RAMP), (8, 32, pack("<12I", *range(12)))]:
            block = raw if compression == 1 else zlib.compress(raw)
            for length in (1, 2, 3, 16):
                with self.subTest(compression=compression, length=length):
                    digests = [(50972, md5(raw, usedforsecurity=False).digest())] if length == 16 else []
                    data = fixture(camera=True, compression=compression, bits=bits,
                                   samples=block + bytes(length), digests=digests)
                    self.source.write_bytes(data)
                    report = json.loads(self.cli("check", self.source, status=1))
                    self.assertEqual([i["field"] for i in report["issues"]], ["StripByteCounts"])
                    self.assertEqual(report["image_digest"]["status"], "match" if digests else "absent")
                    name = f"padded-{compression}-{length}.raw"
                    self.cli("raw", self.source, name)
                    self.assertEqual((self.folder / name).read_bytes(), raw)
            self.source.write_bytes(fixture(camera=True, compression=compression, bits=bits, samples=block[:-1]))
            self.assertEqual(self.cli("check", self.source, status=1), b"")
            self.cli("raw", self.source, "short.raw", status=1)
            self.assertFalse((self.folder / "short.raw").exists())

    def test_bad_float_and_deflate_leave_no_output(self):
        block = zlib.compress(bytes(48))
        for name, data, predictor in [
            ("NaN", zlib.compress(pack("<f", float("nan")) * 12), 1),
            ("infinity", zlib.compress(pack("<f", -float("inf")) * 12), 1),
            ("checksum", block[:-1] + bytes([block[-1] ^ 1]), 1),
            ("short", zlib.compress(bytes(47)), 1),
            ("long", zlib.compress(bytes(49)), 1),
            ("wrong predictor", block, 2),
        ]:
            with self.subTest(name=name):
                original = fixture(bits=32, sample_format=3, compression=8, predictor=predictor, samples=data)
                self.source.write_bytes(original)
                for command, file in (("raw", "bad.raw"), ("develop", "bad.png")):
                    self.cli(command, self.source, file, status=1)
                    self.assertFalse((self.folder / file).exists())
                self.assertEqual(self.source.read_bytes(), original)

    @unittest.skipIf(sys.platform == "win32", "symlinks may require elevated privileges")
    def test_output_does_not_replace_dangling_symlink(self):
        link = self.folder / "original.raw"
        target = self.folder / "missing.raw"
        link.symlink_to(target)
        before = set(self.folder.iterdir())
        self.cli("raw", self.source, link, status=1)
        self.assertEqual(set(self.folder.iterdir()), before)
        self.assertEqual(link.readlink(), target)

    @unittest.skipUnless(sys.platform.startswith("linux"), "requires Linux RLIMIT_FSIZE")
    def test_short_write_leaves_no_partial_output_and_can_retry(self):
        # The PPM header fits in 16 bytes, so the second write must fail.
        for action, name, limit in [("raw", "sensor.raw", 8), ("develop", "color.png", 8),
                                    ("develop", "color.ppm", 16), ("convert", "copy.dng", 16)]:
            with self.subTest(action=action, name=name):
                check_short_write(self, [CLI, action], self.source, name, limit)

    def test_jpeg_xl_blocks_and_clean_failures(self):
        stream = JXL_RAMP
        # 6x5 lossless 12-bit ramp from jpeg_xl_wbtest.mbt.
        narrow = bytes.fromhex(
            "ff0a202018142d0208000100b8004b12a54285249642e61d0000003090de1c89"
            "442291c646229148a4b191482412696c24128944fab3c8222b4b8950")
        out = self.folder / "sensor.raw"
        signature = bytes.fromhex("0000000c4a584c200d0a870a00000014667479706a786c20000000006a786c20")
        boxed = signature + pack(">I4s", len(stream) + 8, b"jxlc") + stream
        for block, bits, width in [
                (stream[:-1], 13, 6), (stream + b"\0", 13, 6), (stream, 13, 5),
                (boxed[:-1], 13, 6), (boxed + b"\0\0\1", 13, 6),
                (stream, 8, 6), (narrow, 10, 6),
                # TOC adjusted to hide a missing hybrid integer payload or a longer truncation.
                (stream[:12] + b"\xc8" + stream[13:-1], 13, 6),
                (stream[:12] + b"\x9c" + stream[13:-12], 13, 6)]:
            self.source.write_bytes(fixture(width=width, height=5, compression=52546,
                                            bits=bits, samples=block))
            self.cli("raw", self.source, out, status=1)
            self.assertFalse(out.exists())
        # A 16-bit codestream can store highlights beyond the TIFF white level.
        expected = pack("<30H", *(17 + 251*i for i in range(30)))
        for bits in (12, 13):
            self.source.write_bytes(fixture(width=6, height=5, compression=52546,
                                            bits=bits, samples=stream))
            self.cli("raw", self.source, out)
            self.assertEqual(out.read_bytes(), expected)
            out.unlink()
        padded = boxed + bytes(3)
        block_digest = md5(padded, usedforsecurity=False).digest()
        stored = md5(block_digest, usedforsecurity=False).digest()
        self.source.write_bytes(fixture(camera=True, width=6, height=5, compression=52546,
                                        bits=13, samples=padded, digests=[(51111, stored)]))
        report = json.loads(self.cli("check", self.source, status=1))
        self.assertEqual([i["field"] for i in report["issues"]], ["StripByteCounts"])
        self.assertEqual(report["image_digest"]["status"], "match")
        self.cli("raw", self.source, "padded.raw")
        self.assertEqual((self.folder / "padded.raw").read_bytes(), expected)

    def test_strip_cannot_alias_external_metadata(self):
        # The 24-byte sensor strip is immediately followed by ColorMatrix1.
        for offset in (9, 32):
            self.source.write_bytes(fixture(strip_offset=offset))
            self.cli("info", self.source, status=1)
            self.cli("raw", self.source, "invalid.raw", status=1)
            self.assertFalse((self.folder / "invalid.raw").exists())

    def test_develop(self):
        args = ("--stage", "sensor", "--tone", "linear")
        self.cli("develop", self.source, "ramp.ppm", *args, "--bits", "16")
        rotated = (8, 4, 0, 9, 5, 1, 10, 6, 2, 11, 7, 3)
        expected = b"P6\n3 4\n65535\n" + b"".join(bytes([v]) * 6 for v in rotated)
        self.assertEqual((self.folder / "ramp.ppm").read_bytes(), expected)
        self.cli("develop", self.source, "ev.ppm", *args, "--orientation", "1", "--exposure", "1")
        self.assertEqual((self.folder / "ev.ppm").read_bytes(),
                         b"P6\n4 3\n255\n" + b"".join(bytes([2 * v]) * 3 for v in range(12)))
        self.cli("develop", self.source, "color.PNG")
        self.assertTrue((self.folder / "color.PNG").read_bytes().startswith(
            b"\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR" + pack(">IIBB", 3, 4, 8, 2)))

    def test_burst_mismatch(self):
        check_burst_mismatch(self, [CLI], self.folder)

    def test_burst_readback(self):
        check_burst_readback(self, [CLI], self.folder)

    def test_burst_never_uses_the_last_input_as_output(self):
        last = self.folder / "last frame.dng"
        last.write_bytes(fixture())
        before = last.read_bytes()
        answer = subprocess.run([CLI, "burst", self.source, last], capture_output=True)
        self.assertEqual(answer.returncode, 1, answer.stderr)
        self.assertIn(b"output", answer.stderr)
        self.assertIn(b"after", answer.stderr)
        self.assertEqual(last.read_bytes(), before)
        self.assertEqual(self.source.read_bytes(), before)

    def test_burst_argument_errors(self):
        for flags in [("--reference",), ("--reference", "0"), ("--reference", "missing"),
                      ("--reference", self.source.name, "--reference", self.source.name),
                      ("--bracket", "--bracket"), ("--exposure",),
                      ("--exposure", "nan"), ("--exposure", "17"),
                      ("--exposure", "0", "--exposure", "1")]:
            self.cli("burst", self.source, "output.png", *flags, status=2)
        self.cli("burst", self.source, "output.raw", "--exposure", "0", status=2)
        self.cli("burst", self.source, "other/" + self.source.name, "output.png",
                 "--reference", self.source.name, status=2)
        self.assertFalse((self.folder / "output.png").exists())

    def test_numeric_arguments_are_checked_before_opening_a_photo(self):
        # A missing file must not mask an option error. Check the range in
        # the diagnostic, not just the generic usage text.
        for command, args, option, values, limits in [
            ("develop", ["bad.png"], "--exposure", ["17", "nan", "oops", "1_7"], b"[-16, 16]"),
            ("develop", ["bad.png"], "--temperature", ["1666", "15001"], b"[1667, 15000]"),
            ("develop", ["bad.png"], "--tint", ["-151"], b"[-150, 150]"),
            ("develop", ["bad.png"], "--sample", ["-1", "16"], b"[0, 15]"),
            ("develop", ["bad.png"], "--brightness", ["1.01"], b"[-1, 1]"),
            ("develop", ["bad.png"], "--saturation", ["-0.1"], b"[0, 2]"),
            ("develop", ["bad.jpg"], "--quality", ["0", "x"], b"[1, 100]"),
            ("develop", ["bad.jpg", "--ultra-hdr"], "--headroom", ["inf"], b"[1.01, 32]"),
            ("burst", ["bad.png"], "--exposure", ["17", "nan", "oops", "1.0_0"], b"[-16, 16]"),
            ("denoise", ["bad.dng"], "--strength", ["-1", "1.1", "NaN", "foo", "0.5_0"], b"[0, 1]"),
            ("extract", ["preview", "bad.png"], "--orientation", ["9"], b"1 to 8"),
        ]:
            for value in values:
                with self.subTest(command=command, option=option, value=value):
                    result = subprocess.run([CLI, command, "missing.dng", *args, option, value],
                                            cwd=self.folder, capture_output=True)
                    self.assertEqual(result.returncode, 2, result.stderr)
                    self.assertIn(limits, result.stderr.splitlines()[0])
        for tag in ["bad", "65536"]:
            result = subprocess.run([CLI, "tag", "missing.dng", "0", tag, "bad.bin"],
                                    cwd=self.folder, capture_output=True)
            self.assertEqual(result.returncode, 2, result.stderr)
            self.assertIn(b"0 to 65535", result.stderr)
        self.cli("develop", "missing.dng", "bad.png", "--exposure", "-16", status=1)
        self.assertEqual(list(self.folder.iterdir()), [self.source])

    def test_export_and_select_dcp(self):
        # A file may have the same name as a profile in the DNG.
        self.source.write_bytes(fixture(profiles=True).replace(b"Studio", b"My.dcp"))
        self.cli("export-profile", self.source, "My.dcp", "--camera-profile", "0")
        self.cli("export-profile", self.source, "as shot.DCP")
        self.cli("export-profile", self.source, "by-name.dcp", "--camera-profile", "My.dcp")
        self.assertEqual((self.folder / "as shot.DCP").read_bytes(),
                         (self.folder / "by-name.dcp").read_bytes())
        for flags in [("--index", "1"), ("--camera-profile",), ("--camera-profile", "unknown"),
                      ("--camera-profile", "Day", "--camera-profile", "1")]:
            self.cli("export-profile", self.source, "invalid.dcp", *flags, status=2)
            self.assertFalse((self.folder / "invalid.dcp").exists())

        def pixels(name, profile):
            self.cli("develop", self.source, name, "--camera-profile", profile)
            return (self.folder / name).read_bytes()

        day = pixels("day.ppm", "0")
        studio = pixels("studio.ppm", "1")
        self.assertNotEqual(day, studio)
        self.assertEqual(studio, pixels("selected.ppm", "as shot.DCP"))
        self.assertEqual(studio, pixels("named.ppm", "My.dcp"))
        self.assertEqual(day, pixels("file.ppm", "./My.dcp"))
        self.cli("export-profile", self.source, "bad.dcp", "--camera-profile", "2", status=2)
        self.assertFalse((self.folder / "bad.dcp").exists())

    def test_ultra_hdr_omits_an_empty_gain_map(self):
        self.cli("develop", self.source, "plain.jpg", "--quality", "88")
        plain = (self.folder / "plain.jpg").read_bytes()
        for name, flags in [("gray.jpg", []), ("rgb.jpg", ["--rgb-gain-map"])]:
            self.cli("develop", self.source, name, "--quality", "88", "--ultra-hdr", *flags)
            self.assertEqual((self.folder / name).read_bytes(), plain)

    def test_ultra_hdr_reports_only_a_saved_fallback(self):
        recipe = self.folder / "dark.json"
        recipe.write_text('{"exposure":-5}')
        note = b"no HDR highlights to store, saved a standard JPEG"
        for i, flags in enumerate(([], ["--recipe", recipe])):
            with self.subTest(flags=flags):
                plain, hdr = self.folder / f"plain-{i}.jpg", self.folder / f"hdr-{i}.jpg"
                args = ["develop", self.source]
                options = ["--ultra-hdr", *(["--rgb-gain-map"] if i else []), *flags]
                self.assertEqual(self.cli_result(*args, plain, *flags).stderr, b"")
                result = self.cli_result(*args, hdr, *options)
                self.assertEqual(result.stdout, b"")
                self.assertEqual(hdr.read_bytes(), plain.read_bytes())
                failed = self.cli_result(*args, hdr, *options, status=1)
                self.assertNotIn(note, failed.stderr)
                self.assertIn(note, result.stderr)

    def test_ultra_hdr_readme_sample_keeps_its_highlights(self):
        hdr = self.cli_result("develop", RECIPE.with_name("7280.dng"), "hdr.jpg", "--ultra-hdr")
        self.assertEqual(hdr.stderr, b"")
        data = (self.folder / "hdr.jpg").read_bytes()
        self.assertIn(b"MPF\0", data)
        self.assertIn(b"\xff\xd9\xff\xd8", data)

    def test_ultra_hdr_recipe(self):
        photo = RECIPE.with_name("7280.dng")
        self.cli("develop", photo, "plain.jpg", "--recipe", RECIPE)
        self.cli("develop", photo, "pair.JPEG", "--headroom", "8", "--recipe", RECIPE,
                 "--ultra-hdr", "--gain-map-scale", "2", "--rgb-gain-map")
        base = (self.folder / "plain.jpg").read_bytes()
        primary, gain = (self.folder / "pair.JPEG").read_bytes().split(b"\xff\xd9\xff\xd8")
        self.assertEqual(primary[primary.index(b"\xff\xda"):], base[base.index(b"\xff\xda"):-2])
        self.assertIn(b'hdrgm:GainMapMax="3', gain)
        self.assertIn(b"Exif\0\0", primary)
        frame = gain.index(b"\xff\xc0")
        self.assertEqual(unpack(">HHB", gain[frame+5:frame+10]), (450, 800, 3))
        self.cli("develop", photo, "edits.jpg", "--recipe", RECIPE.with_name("edits.json"),
                 "--ultra-hdr")
        gain = (self.folder / "edits.jpg").read_bytes().split(b"\xff\xd9\xff\xd8")[1]
        frame = gain.index(b"\xff\xc0")
        self.assertEqual(unpack(">HHB", gain[frame+5:frame+10]), (270, 480, 1))

    def test_ultra_hdr_recipe_conflicts(self):
        png = self.folder / "png.json"
        png.write_text(json.dumps({**json.loads(RECIPE.read_bytes()), "format": "png"}))
        for target, recipe, flags in [
            ("bad.png", png, ["--ultra-hdr"]), ("bad.jpg", png, ["--ultra-hdr"]),
            ("bad.jpg", RECIPE, ["--headroom", "2"]), ("bad.jpg", RECIPE, ["--rgb-gain-map"]),
            ("bad.jpg", RECIPE, ["--ultra-hdr", "--gain-map-scale", "3"]),
            ("bad.jpg", RECIPE, ["--exposure", "1", "--ultra-hdr"]),
            ("bad.jpg", RECIPE, ["--quality", "92"]), ("bad.jpg", RECIPE, ["--recipe", RECIPE]),
        ]:
            with self.subTest(target=target, flags=flags):
                self.cli("develop", self.source, target, *flags, "--recipe", recipe, status=2)
                self.assertFalse((self.folder / target).exists())

    def test_ultra_hdr_keeps_the_standard_jpeg_scan(self):
        self.source.write_bytes(fixture(samples=pack("<12H", *(i * 5000 for i in range(12)))))
        common = ["--quality", "88", "--exposure", "1.25"]
        self.cli("develop", self.source, "base.jpg", *common)
        self.cli("develop", self.source, "pair.JPEG", *common, "--ultra-hdr",
                 "--headroom", "8", "--gain-map-scale", "2")
        base = (self.folder / "base.jpg").read_bytes()
        pair = (self.folder / "pair.JPEG").read_bytes()
        self.assertIn(b'Item:Semantic="GainMap"', pair)
        self.assertIn(b'hdrgm:GainMapMax="3', pair)
        self.assertEqual(pair.count(b"urn:iso:std:iso:ts:21496:-1\0"), 2)
        self.assertEqual(pair.count(b"ICC_PROFILE\0"), 1)
        self.assertEqual(pair.count(b"MPF\0"), 1)
        self.assertTrue(pair.endswith(b"\xff\xd9"))
        self.cli("develop", self.source, "rgb.jpg", *common, "--ultra-hdr",
                 "--headroom", "8", "--gain-map-scale", "2", "--rgb-gain-map")
        rgb = (self.folder / "rgb.jpg").read_bytes()
        for data, channels in [(pair, 1), (rgb, 3)]:
            primary, gain = data.split(b"\xff\xd9\xff\xd8")
            self.assertEqual(primary[primary.index(b"\xff\xda"):],
                             base[base.index(b"\xff\xda"):-2])
            self.assertEqual(gain[gain.index(b"\xff\xc0") + 9], channels)
        self.cli("develop", self.source, "pair.JPEG", "--ultra-hdr", status=1)
        self.assertEqual((self.folder / "pair.JPEG").read_bytes(), pair)

    def test_jpeg_limit_applies_after_resizing(self):
        full = self.folder / "full.json"
        full.write_text(json.dumps({**json.loads(RECIPE.read_text()), "edge": 0}))
        self.source.write_bytes(fixture(width=65501, height=2, samples=bytes(4 * 65501), camera=True))
        for name, options, status in [("plain.jpg", [], 2), ("hdr.jpg", ["--ultra-hdr"], 2),
                                      ("full.jpg", ["--recipe", full], 1)]:
            with self.subTest(options=options):
                target = self.folder / name
                self.cli("develop", self.source, target, *options, status=status)
                self.assertFalse(target.exists())
        self.cli("batch", ".", "out", "--recipe", full, status=1)
        self.assertEqual(list((self.folder / "out").iterdir()), [])
        self.cli("develop", self.source, "scaled.jpg", "--recipe", RECIPE)
        data = (self.folder / "scaled.jpg").read_bytes()
        start = data.index(b"\xff\xc0") + 5
        self.assertEqual(unpack(">HH", data[start:start+4]), (1600, 1))

    def test_jpeg_option_errors_leave_no_output(self):
        for output, options in [
                ("bad.png", ["--ultra-hdr"]), ("bad.pfm", ["--quality", "92"]),
                ("bad.jpg", ["--bits", "16"]), ("bad.jpg", ["--tone", "linear"]),
                ("bad.jpg", ["--quality", "101"]), ("bad.jpg", ["--headroom", "4"]),
                ("bad.jpg", ["--rgb-gain-map"]),
                ("bad.jpg", ["--ultra-hdr", "--headroom", "1"]),
                ("bad.jpg", ["--ultra-hdr", "--gain-map-scale", "3"])]:
            with self.subTest(options=options):
                self.cli("develop", self.source, output, *options, status=2)
                self.assertFalse((self.folder / output).exists())

    def test_unreadable_only_color_matrix_falls_back_to_main_profile(self):
        photo = bytearray(fixture(camera=True, profiles=True))
        self.source.write_bytes(photo)
        self.cli("develop", self.source, "day.ppm", "--camera-profile", "Day")
        # The first CR directory entry is ColorMatrix1, in big-endian order.
        entry = photo.index(b"MMCR") + 18
        self.assertEqual(photo[entry:entry+4], pack(">HH", 50721, 10))
        photo[entry+3] = 138
        self.source.write_bytes(photo)
        info = json.loads(self.cli("info", self.source))
        self.assertEqual(info["selected_profile"], 0)
        self.assertEqual(info["compatibility"]["issues"][0]["field"], "ExtraCameraProfiles")
        self.cli("develop", self.source, "auto.ppm")
        self.assertEqual((self.folder / "auto.ppm").read_bytes(), (self.folder / "day.ppm").read_bytes())

    def test_tone_curve_recovery_keeps_the_selected_profile(self):
        photo = fixture(camera=True, profiles=True)
        knot = photo.index(b"MMCR") + 168
        self.source.write_bytes(photo)
        self.cli("raw", self.source, "base.raw")
        for x, end, count, action in [(0., 1., 0, "ignored"), (.5, .99, 3, "using")]:
            edit = bytearray(photo)
            edit[knot:knot+24] = pack(">6f", 0., 0., x, .75, 1., end)
            self.source.write_bytes(edit)
            info = json.loads(self.cli("info", self.source))
            self.assertEqual(info["selected_profile"], 1)
            self.assertEqual(info["camera_profiles"][1]["tone_points"], count)
            issues = info["compatibility"]["issues"]
            self.assertEqual([i["field"] for i in issues], ["profile-1.ProfileToneCurve"])
            self.assertIn(action, issues[0]["message"])
            self.assertEqual(json.loads(self.cli("check", self.source, status=1))["issues"], issues)
            self.cli("raw", self.source, f"{count}.raw")
            self.assertEqual((self.folder / f"{count}.raw").read_bytes(),
                             (self.folder / "base.raw").read_bytes())
            self.cli("develop", self.source, f"{count}.ppm", "--camera-profile", "Studio")
        # An odd count still has to fit inside the file.
        self.source.write_bytes(fixture(camera=True, extra_tags=[(50940, 11, 5, 0xfffffff0)]))
        self.cli("info", self.source, status=1)

    def test_profiles_and_look(self):
        photo = fixture(profiles=True)
        self.source.write_bytes(photo)
        info = json.loads(self.cli("info", self.source))
        self.assertEqual([p["name"] for p in info["camera_profiles"]], ["Day", "Studio"])
        self.assertEqual(info["selected_profile"], 1)
        self.assertEqual(info["camera"]["baseline_ev"], 1)
        self.assertEqual(info["camera_profiles"][1]["tone_points"], 3)

        def pixels(name, *opts):
            self.cli("develop", self.source, name, *opts)
            return (self.folder / name).read_bytes()

        default = pixels("default.ppm")
        self.assertEqual(default, pixels("named.ppm", "--camera-profile", "Studio"))
        self.assertEqual(default, pixels("index.ppm", "--camera-profile", "1"))
        self.assertNotEqual(default, pixels("base.ppm", "--camera-profile", "0"))
        self.assertEqual(default, pixels("look.ppm", "--look", "on"))
        self.assertNotEqual(default, pixels("no-look.ppm", "--look", "off"))
        for name, flags in [("linear.ppm", ["--tone", "linear"]), ("scene.pfm", [])]:
            linear = pixels(name, *flags)
            self.assertEqual(linear, pixels("off-" + name, *flags, "--look", "off"))
            self.assertNotEqual(linear, pixels("on-" + name, *flags, "--look", "on"))
        self.assertEqual(pixels("original.raw.ppm", "--stage", "sensor"),
                         pixels("sensor.ppm", "--camera-profile", "Day", "--stage", "sensor"))
        for status, options in [(2, ["--camera-profile", "studio"]), (2, ["--camera-profile", "2"]),
                                (2, ["--camera-profile", "-1"]), (2, ["--icc", "bad"]),
                                (2, ["--camera-profile", "0", "--icc", "current"]),
                                (1, ["--icc", "as-shot"]), (1, ["--look", "on", "--stage", "balanced"]),
                                (2, ["--look", "bad"])]:
            self.cli("develop", self.source, "bad.png", *options, status=status)
            self.assertFalse((self.folder / "bad.png").exists())
        base = photo.index(b"MMCR")
        unnamed = bytearray(photo)
        unnamed[base+42:base+44] = pack(">H", 50942)  # remove ProfileName
        self.source.write_bytes(unnamed)
        self.assertEqual(default, pixels("embedded.ppm", "--camera-profile", "Embedded"))
        for i, (pos, replacement) in enumerate([
                (0, b"IM"), (2, b"xx"), (4, pack(">I", 4)),
                (4, pack(">I", 0xffffffff)), (26, pack(">I", 3)),
                (50, pack(">I", len(photo))), (78, pack(">I", 16)),
                (92, bytes(4))]):  # zero denominator in the extra ColorMatrix1
            damaged = bytearray(photo)
            damaged[base+pos:base+pos+len(replacement)] = replacement
            self.source.write_bytes(damaged)
            info = json.loads(self.cli("info", self.source))
            self.assertEqual([p["name"] for p in info["camera_profiles"]], ["Day"])
            self.assertIn("ExtraCameraProfiles", [e["field"] for e in info["compatibility"]["issues"]])
            self.assertEqual(pixels(f"fallback-{i}.ppm"), (self.folder / "base.ppm").read_bytes())
            self.cli("develop", self.source, "bad.png", "--camera-profile", "Studio", status=2)
            self.assertFalse((self.folder / "bad.png").exists())
        damaged = bytearray(photo)
        damaged[12+len(RAMP):16+len(RAMP)] = bytes(4)  # primary ColorMatrix1
        self.source.write_bytes(damaged)
        info = json.loads(self.cli("info", self.source))
        self.assertEqual(info["selected_profile"], 1)
        self.assertIn("CameraProfile", [e["field"] for e in info["compatibility"]["issues"]])
        self.cli("raw", self.source, "damaged.raw")
        self.assertEqual((self.folder / "damaged.raw").read_bytes(), RAMP)
        self.assertEqual(default, pixels("good-extra.ppm"))
        self.cli("develop", self.source, "bad.png", "--camera-profile", "Day", status=1)
        self.assertFalse((self.folder / "bad.png").exists())

    def test_float_export(self):
        self.cli("develop", self.source, "sensor.pfm", "--stage", "sensor")
        data = (self.folder / "sensor.pfm").read_bytes()
        header = b"PF\n3 4\n-1.0\n"
        self.assertTrue(data.startswith(header), data[:16])
        # Orientation 6 followed by the PFM bottom-to-top scan order.
        values = unpack("<36f", data[len(header):])
        for i, code in enumerate((11, 7, 3, 10, 6, 2, 9, 5, 1, 8, 4, 0)):
            for value in values[3*i:3*i+3]:
                self.assertAlmostEqual(value, code / 255, places=8)
        for options in [("--bits", "16"), ("--tone", "clip"), ("--tone", "natural")]:
            self.cli("develop", self.source, "bad.pfm", *options, status=2)
            self.assertFalse((self.folder / "bad.pfm").exists())

    def test_demosaicer_selection(self):
        # At (6,6) this BGGR step has one interior AHD pixel, a measured blue.
        # Bilinear averages across the step, MHC adds a Laplacian correction,
        # and AHD interpolates along the edge.
        samples = pack("<13H", *([16384] * 6 + [49152] * 7)) * 13
        self.source.write_bytes(fixture(width=13, height=13, samples=samples))
        for method, rgb in [("bilinear", (32768, 40960, 49152)),
                            ("malvar", (38912, 45056, 49152)),
                            ("ahd", (49152, 49152, 49152))]:
            name = method + ".ppm"
            self.cli("develop", self.source, name, "--stage", "demosaic",
                     "--tone", "linear", "--bits", "16", "--algorithm", method)
            data = (self.folder / name).read_bytes()
            i = len(b"P6\n13 13\n65535\n") + (6 * 13 + 6) * 6
            self.assertEqual(data[i:i+6], pack(">3H", *rgb), method)

    def test_develop_accepts_digit_separators_as_in_052(self):
        controls = ["--temperature", "5_500", "--tint", "+1_0", "--exposure", "1.0_0",
                    "--brightness", "0.0_5", "--saturation", "0.9_5"]
        self.cli("develop", self.source, "plain.ppm", *(s.replace("_", "") for s in controls))
        self.cli("develop", self.source, "grouped.ppm", *controls)
        self.assertEqual((self.folder / "grouped.ppm").read_bytes(),
                         (self.folder / "plain.ppm").read_bytes())

    def test_color_controls(self):
        self.cli("develop", self.source, "as-shot.ppm")
        self.cli("develop", self.source, "daylight.ppm", "--temperature", "5500",
                 "--profile", "single", "--tint", "-10", "--algorithm", "malvar")
        self.assertNotEqual((self.folder / "as-shot.ppm").read_bytes(),
                            (self.folder / "daylight.ppm").read_bytes())
        for option, value in [("--temperature", "1200"), ("--tint", "151"),
                              ("--saturation", "-0.1"), ("--brightness", "1.1"),
                              ("--sample", "-1"), ("--sample", "1")]:
            self.cli("develop", self.source, "bad.ppm", option, value, status=2)
            self.assertFalse((self.folder / "bad.ppm").exists())

    def test_controls_checked_even_before_white_balance(self):
        for stage in ("sensor", "demosaic"):
            for flag, value in [("--temperature", "100"), ("--tint", "151")]:
                self.cli("develop", self.source, "bad.png", "--stage", stage, flag, value, status=2)
                self.assertFalse((self.folder / "bad.png").exists())

    def test_errors_leave_no_output(self):
        for options in [("--stage", "no"), ("--bits", "12"), ("--exposure", "?"),
                        ("--algorithm", "bicubic"), ("--profile", "dual"), ("--sample", "x"), ("--sample",),
                        ("--profile-gain", "invalid"), ("--hue-sat", "wrong"), ("--lens", "no"), ("--highlights", "maybe"),
                        ("--tint", "green"), ("--temperature", "sun"), ("--orientation", "9"), ("--tone",), ("--unknown", "x")]:
            with self.subTest(options=options):
                self.cli("develop", self.source, "bad.png", *options, status=2)
        self.source.write_bytes(fixture()[:-1])
        self.cli("develop", self.source, "bad.png", status=1)
        self.assertFalse((self.folder / "bad.png").exists())


if __name__ == "__main__":
    unittest.main(argv=sys.argv[:1])
