#!/usr/bin/env python3
"""Exercise the built CLI on a small, original Bayer ramp, without downloads."""
import json
from pathlib import Path
from struct import pack
import subprocess
import sys
import tempfile
import unittest

CLI = Path(sys.argv[1]).resolve() if __name__ == "__main__" else None
RAMP = pack("<12H", *(i * 257 for i in range(12)))


def fixture(strip_offset=8, *, width=4, height=3, samples=RAMP, profile_gain=False):
    # One BGGR strip, orientation 6. Store samples and calibration before the IFD.
    matrix = b"".join(pack("<ii", int(i % 4 == 0), 1) for i in range(9))
    neutral = pack("<6I", 1, 1, 1, 1, 1, 1)
    payload = samples + matrix + neutral
    entries = [
        (256, 4, 1, width), (257, 4, 1, height), (258, 3, 1, 16),
        (259, 3, 1, 1), (262, 3, 1, 32803), (273, 4, 1, strip_offset),
        (274, 3, 1, 6), (277, 3, 1, 1), (278, 4, 1, height),
        (279, 4, 1, len(samples)), (33421, 3, 2, 0x00020002),
        (33422, 1, 4, 0x00010102), (50706, 1, 4, 0x00000601 if profile_gain else 0x00000401),
        (50721, 10, 9, 8 + len(samples)), (50728, 5, 3, 8 + len(samples) + len(matrix)),
    ]
    if profile_gain:
        # Two knots per corner. Different horizontal, vertical and intensity gradients.
        curves = pack("<2I4dI5f8f", 2, 2, 1, 1, 0, 0, 2, 0, 1, 0, 0, 0,
                      2, 1, 1, .5, 1.5, .5, 3, 1)
        entries.append((52525, 7, len(curves), 8 + len(payload)))
        payload += curves
    return (pack("<2sHI", b"II", 42, 8 + len(payload)) + payload + pack("<H", len(entries))
            + b"".join(pack("<HHII", *entry) for entry in entries) + pack("<I", 0))


class CliTest(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.folder = Path(work.name)
        self.source = self.folder / "Bayer ramp.dng"
        self.source.write_bytes(fixture())

    def cli(self, *args, status=0):
        result = subprocess.run([CLI, *args], cwd=self.folder, capture_output=True)
        self.assertEqual(result.returncode, status, result.stderr)
        if status:
            self.assertIn(b"moondng:", result.stderr)
        return result.stdout

    def test_info_raw_and_no_overwrite(self):
        meta = json.loads(self.cli("info", self.source))
        self.assertEqual((meta["width"], meta["height"], meta["bayer"]), (4, 3, "BGGR"))
        self.cli("raw", self.source, "original.raw")
        self.assertEqual((self.folder / "original.raw").read_bytes(), RAMP)
        self.cli("raw", self.source, self.source, status=1)
        self.assertEqual(self.source.read_bytes(), fixture())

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

    def test_color_controls(self):
        self.cli("develop", self.source, "as-shot.ppm")
        self.cli("develop", self.source, "daylight.ppm", "--temperature", "5500",
                 "--profile", "single", "--tint", "-10", "--algorithm", "malvar")
        self.assertNotEqual((self.folder / "as-shot.ppm").read_bytes(),
                            (self.folder / "daylight.ppm").read_bytes())
        for option, value in [("--temperature", "1200"), ("--tint", "151"),
                              ("--saturation", "-0.1"), ("--brightness", "1.1")]:
            self.cli("develop", self.source, "bad.ppm", option, value, status=1)
            self.assertFalse((self.folder / "bad.ppm").exists())

    def test_controls_checked_even_before_white_balance(self):
        for stage in ("sensor", "demosaic"):
            for flag, value in [("--temperature", "100"), ("--tint", "151")]:
                self.cli("develop", self.source, "bad.png", "--stage", stage, flag, value, status=1)
                self.assertFalse((self.folder / "bad.png").exists())

    def test_errors_leave_no_output(self):
        for options in [("--stage", "no"), ("--bits", "12"), ("--exposure", "?"),
                        ("--algorithm", "bicubic"), ("--profile", "dual"),
                        ("--profile-gain", "invalid"), ("--hue-sat", "wrong"), ("--lens", "no"), ("--highlights", "maybe"),
                        ("--tint", "green"), ("--temperature", "sun"), ("--orientation", "9"), ("--tone",), ("--unknown", "x")]:
            with self.subTest(options=options):
                self.cli("develop", self.source, "bad.png", *options, status=2)
        self.source.write_bytes(fixture()[:-1])
        self.cli("develop", self.source, "bad.png", status=1)
        self.assertFalse((self.folder / "bad.png").exists())


if __name__ == "__main__":
    unittest.main(argv=sys.argv[:1])
