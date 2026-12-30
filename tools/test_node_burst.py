#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Check output publication in the JS and Wasm-GC burst hosts."""
from pathlib import Path
import signal
from struct import pack
import subprocess
import tempfile
import unittest

from test_cli import check_burst_mismatch, check_burst_readback, fixture

HOST = Path(__file__).resolve().parents[1] / "cmd/burst/main.mjs"


def limit_output():
    import resource
    signal.signal(signal.SIGXFSZ, signal.SIG_IGN)
    resource.setrlimit(resource.RLIMIT_FSIZE, (256, 256))


class NodeBurst(unittest.TestCase):
    def test_burst_mismatch(self):
        for target in ("js", "wasm-gc"):
            with self.subTest(target=target), tempfile.TemporaryDirectory() as folder:
                check_burst_mismatch(self, ["node", HOST, "--target", target], Path(folder))

    def test_burst_readback(self):
        for target in ("js", "wasm-gc"):
            with self.subTest(target=target), tempfile.TemporaryDirectory() as folder:
                check_burst_readback(self, ["node", HOST, "--target", target], Path(folder))

    def test_strength_is_checked_before_opening_the_input(self):
        with tempfile.TemporaryDirectory() as folder:
            for target in ("js", "wasm-gc"):
                for value in ("-1", "1.1", "NaN", "foo"):
                    result = subprocess.run(["node", HOST, "--target", target, "denoise",
                                             "missing.dng", "out.dng", "--strength", value],
                                            cwd=folder, capture_output=True)
                    self.assertEqual(result.returncode, 2, result.stderr)
                    self.assertIn(b"--strength needs a value in [0, 1]", result.stderr)

    def test_exposure_is_checked_before_opening_the_input(self):
        with tempfile.TemporaryDirectory() as folder:
            for target in ("js", "wasm-gc"):
                for value in ("17", "nan", "oops"):
                    result = subprocess.run(["node", HOST, "--target", target, "burst",
                                             "missing.dng", "out.png", "--exposure", value],
                                            cwd=folder, capture_output=True)
                    self.assertEqual(result.returncode, 2, result.stderr)
                    self.assertIn(b"[-16, 16]", result.stderr.splitlines()[0])

    def test_publish_only_complete_files(self):
        with tempfile.TemporaryDirectory() as folder:
            source = Path(folder) / "input.dng"
            samples = pack("<1024H", *(i * 31 for i in range(1024)))
            source.write_bytes(fixture(width=32, height=32, samples=samples))
            for target in ("js", "wasm-gc"):
                for command, suffix in [("burst", ".raw"), ("denoise", ".dng")]:
                    with self.subTest(target=target, command=command):
                        output = source.with_name(command + suffix)
                        args = ["node", HOST, "--target", target, command, source, output]
                        if hasattr(signal, "SIGXFSZ"):
                            limited = subprocess.run(args, capture_output=True, preexec_fn=limit_output)
                            self.assertEqual(limited.returncode, 1, limited.stderr)
                            self.assertEqual(list(source.parent.iterdir()), [source])
                        subprocess.run(args, capture_output=True, check=True)
                        data = output.read_bytes()
                        self.assertGreater(len(data), 256)
                        if command == "burst":
                            self.assertEqual(data, samples)
                        output.write_bytes(b"keep")
                        existing = subprocess.run(args, capture_output=True)
                        self.assertEqual(existing.returncode, 1, existing.stderr)
                        self.assertEqual(output.read_bytes(), b"keep")
                        output.unlink()
                        self.assertEqual(list(source.parent.iterdir()), [source])


if __name__ == "__main__":
    unittest.main()
