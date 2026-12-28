"""Exercise the same 200 damaged inputs and compare each command's exit status."""
import hashlib
import random
import struct
import subprocess
import zlib


def current_exits(rows, *, pinned):
    """Apply the 0.5.1 and 0.5.2 compatibility changes to 0.5.0's seed-42 cases."""
    if len(rows) != 200:
        raise ValueError("expected 200 damage cases in baseline")
    result = [row.copy() for row in rows]
    images = ("develop .png", "develop .ppm")
    readable = ("info", "raw .raw")
    for indices, commands in (
        ((8, 98, 110), readable + images),      # 0/0 matrix coefficients
        ((2, 117, 127, 142), readable + images),  # optional gain table
        ((16,), readable + images),             # invalid profile name
        ((51,), images),                        # fallback to Day
        ((38, 101, 128, 140, 158), readable),   # still cannot render
        ((104,), ("info",)),                    # broken Deflate payload
        ((19, 51, 94, 159), ("check",)),        # singular matrix warning
    ):
        for i in indices:
            for command in commands:
                status = 1 if command == "check" else 0
                if pinned and rows[i][command] != 1 - status:
                    raise ValueError(f"damage #{i} {command}: unexpected 0.5.0 baseline")
                result[i][command] = status
    return result


def damage(cli, folder, expected=None):
    from test_cli import fixture, JXL_RAMP

    rng = random.Random(42)
    seeds = [fixture(), fixture(camera=True, profiles=True), fixture(profile_gain=True),
             fixture(width=6, height=5, compression=52546, samples=JXL_RAMP),
             fixture(camera=True, bits=32, compression=8,
                     samples=zlib.compress(struct.pack("<12I", *range(12))))]
    src = folder / "case.dng"
    if expected is not None and len(expected) != 200:
        raise ValueError("expected 200 damage cases in baseline")
    outcomes = []
    for i in range(200):
        seed = seeds[i % len(seeds)]
        data = bytearray(seed)
        pos = rng.randrange(8, len(data) - 3)
        kind = i % 6
        if kind == 0:
            del data[4 if i == 0 else pos:]
        elif kind == 1:
            data[pos] ^= 1 << rng.randrange(8)
        elif kind == 2:
            end = min(len(data), pos + rng.randrange(1, 33))
            data[pos:end] = bytes(end - pos)
        elif kind == 3:
            data[pos] = rng.randrange(256)
        elif kind == 4:
            data[pos:pos+4] = b"\xff" * 4
        else:
            # The little-endian CLI fixtures end in one Classic TIFF directory.
            ifd, = struct.unpack_from("<I", data, 4)
            p, q = rng.sample(range(ifd + 10, len(data) - 4, 12), 2)
            data[p:p+4], data[q:q+4] = data[q:q+4], data[p:p+4]
        if data == seed:  # Zeroing or swapping identical values can be a no-op.
            data[pos] ^= 1
        case = {"sha256": hashlib.sha256(data).hexdigest()}
        if expected and case["sha256"] != expected[i]["sha256"]:
            raise ValueError(f"damage #{i}: input changed, rebuild the baseline")
        src.write_bytes(data)
        for op, suffix in (("info", ""), ("check", ""), ("tags", ""), ("verify", ""),
                           ("raw", ".raw"), ("develop", ".png"), ("develop", ".ppm")):
            dest = src.with_suffix(suffix) if suffix else None
            args = [dest] if dest else []
            if suffix == ".ppm":
                args += ["--look", "on", "--algorithm", "ahd", "--best-quality"]
            command = op + (" " + suffix if suffix else "")
            label = f"damage #{i} {command}"
            try:
                r = subprocess.run([cli, op, src, *args], capture_output=True, timeout=5)
            except subprocess.TimeoutExpired as exc:
                raise ValueError(f"{label}: timed out after 5s") from exc
            if r.returncode not in (0, 1) or (i == 0 and r.returncode != 1):
                raise ValueError(f"{label}: unexpected exit {r.returncode}, {r.stderr[-160:]!r}")
            if r.returncode and dest and dest.exists():
                raise ValueError(f"{label}: left an output file after rejection")
            if not r.returncode and not (dest.exists() and dest.stat().st_size if dest else r.stdout):
                raise ValueError(f"{label}: no output after success")
            if expected and r.returncode != expected[i][command]:
                raise ValueError(f"{label}: exit {expected[i][command]} -> {r.returncode}")
            case[command] = r.returncode
            if dest:
                dest.unlink(missing_ok=True)
        outcomes.append(case)
    return outcomes
