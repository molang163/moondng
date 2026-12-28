# SPDX-License-Identifier: Apache-2.0
"""Local raw-only test crops. Google HDR+ Burst Photography Dataset 20171106_subset.
Samuel W. Hasinoff, Dillon Sharlet, Ryan Geiss, Andrew Adams, Jonathan T. Barron,
Florian Kainz, Jiawen Chen and Marc Levoy, https://storage.googleapis.com/hdrplusdata/README.html
Crops and aligned averages under https://creativecommons.org/licenses/by-sa/4.0/
NoiseProfile describes the original input, even on ref.dng. Full-frame lens maps,
original digests, EXIF and crop offsets omitted. Exposure and ISO in manifest.
Split-half noise assumes independent frames, excluding shared blur and rounding.
Requires numpy, tifffile and imagecodecs. Output in sensor orientation.
"""

import argparse
import json
from pathlib import Path

import numpy as np
import tifffile as tif

N = 256
SCENES = [
    ("0127_20161018_111029_303", 2, [("church_carving", 1584, 608), ("church_font", 2136, 960)]),
    ("0047_20160609_133132_746", 2, [("river_clock", 1968, 1512), ("river_windows", 2024, 1824)]),
    ("4742_20150918_130425_235", 0, [("daylight_rock", 2848, 768), ("daylight_wall", 1120, 1984)]),
]


def shift(a, b, width):
    # Windowed gradient cross-correlation on 2x2 averages. Refine by local DFT.
    n = width // 2
    f = np.fft.fftfreq(n)
    r2 = f[:, None] ** 2 + f**2
    win = np.hanning(n)

    def spectrum(im):
        k = (len(im) - width) // 2
        gray = im[k : k + width, k : k + width].reshape(n, 2, n, 2).mean((1, 3))
        gray = np.sqrt(np.maximum(gray + 6, 0))
        gray -= gray.mean()
        return np.fft.fft2(gray * win[:, None] * win)

    cross = spectrum(a).conj() * spectrum(b) * r2 * np.exp(-25 * r2)
    corr = np.fft.ifft2(cross).real
    peak = np.array(np.unravel_index(corr.argmax(), corr.shape))
    peak = (peak + n // 2) % n - n // 2
    loc = peak[:, None] + np.arange(-16, 17) / 20
    ey, ex = np.exp(2j * np.pi * loc[:, :, None] * f)
    fine = (ey @ cross @ ex.T).real
    ij = np.unravel_index(fine.argmax(), fine.shape)
    return 2 * loc[[0, 1], ij]


def sample(im, dyx):
    # Separable Lanczos-3 with stride two, keeping the four Bayer sites distinct.
    pad = (len(im) - N) // 2
    for d in dyx:
        taps = np.floor(d / 2).astype(int) + np.arange(-2, 4)
        u = taps - d / 2
        w = np.sinc(u) * np.sinc(u / 3)
        im = sum(c * im[pad + 2 * j : pad + 2 * j + N] for j, c in zip(taps, w / w.sum())).T
    return im


def read(path, crops):
    with tif.TiffFile(path) as tf:
        p = tf.pages[0]
        tags = p.tags
        exif = tags[34665].value if 34665 in tags else None
        iso, exp = (
            (exif["ISOSpeedRatings"], exif["ExposureTime"])
            if exif
            else (tags[34855].value, tags[33434].value)
        )
        num, den = np.array(tags[50714].value).reshape(4, 2).T
        black = (num / den).reshape(2, 2)
        raw = p.asarray(maxworkers=1)
        images = {}
        for name, x, y in crops:
            if (x | y) & 1:
                raise ValueError("Odd origin changes the Bayer phase")
            a = raw[y - 128 : y + N + 128, x - 128 : x + N + 128].astype(float)
            if a.shape != (N + 256, N + 256):
                raise ValueError(f"{name}: crop exceeds frame")
            a.reshape(-1, 2, len(a) // 2, 2)[:] -= black[None, :, None, :]
            images[name] = a
        keep = {271, 272, 274, 33421, 33422, 51041, *range(50706, 50719), *range(50721, 50781)}
        extra = [
            (t.code, t.dtype, t.count, t.value, False) for t in tags.values() if t.code in keep
        ]
        return images, black, (iso, exp, tags[33422].value, tags[50717].value), extra


def rms(a):
    return float(np.sqrt(np.mean(a * a)))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("data", type=Path)
    parser.add_argument("out", type=Path)
    args = parser.parse_args()
    sums = Path(__file__).with_name("frames.sha256").read_text().splitlines()
    args.out.mkdir(parents=True)
    manifest = []
    for group, idx, crops in SCENES:
        files = sorted(
            args.data / line.split()[1] for line in sums if line.split()[1].startswith(group + "/")
        )
        if len(files) < 3 or any(p.stem != f"payload_N{j:03d}" for j, p in enumerate(files)):
            raise ValueError(f"Incomplete burst {group}")
        target, black, meta, extra = read(files[idx], crops)
        others = {}
        for j, path in enumerate(files):
            if j == idx:
                continue
            images, _, params, _ = read(path, crops)
            if params != meta:
                raise ValueError(f"Exposure/ISO or sensor differs: {path}")
            others[j] = images
        for name, x, y in crops:
            a = target[name]
            pair = []
            check = []
            for j, ims in others.items():
                b = ims[name]
                d = shift(a, b, 448)
                delta = np.linalg.norm(d - shift(a, b, 320))
                check.append([j, *d, delta])
                if delta > 0.5:
                    raise ValueError(f"{name}, frame {j}: inconsistent translations {delta:.2f} px")
                pair.append(sample(b, d))
            ref = np.mean(pair, axis=0)
            z = np.tile(black, (N // 2, N // 2))
            inp = a[128:-128, 128:-128] + z
            split = np.mean(pair[::2], axis=0) - np.mean(pair[1::2], axis=0)
            err = rms(split) * np.sqrt(len(pair[::2]) * len(pair[1::2])) / len(pair)
            print(
                name,
                np.round(check, 2),
                "signal, input-reference, split error",
                np.round([ref.mean(), rms(inp - np.rint(z + ref)), err], 3),
            )
            dest = args.out / name
            dest.mkdir()
            for fn, raw in [("input", inp), ("ref", ref + z)]:
                tif.imwrite(
                    dest / (fn + ".dng"),
                    np.rint(raw).clip(0, 65535).astype("uint16"),
                    photometric=32803,
                    metadata=None,
                    extratags=extra,
                )
            manifest.append(
                {
                    "id": name,
                    "group": group,
                    "input_frame": idx,
                    "reference_frames": list(others),
                    "input": name + "/input.dng",
                    "ref": name + "/ref.dng",
                    "x": x,
                    "y": y,
                    "size": N,
                    "iso": meta[0],
                    "exposure_seconds": meta[1][0] / meta[1][1],
                    "frame_dy_dx_window_delta_px": np.round(check, 3).tolist(),
                    "estimated_ref_noise_dn": err,
                    "input_ref_rmse_dn": rms(inp - np.rint(z + ref)),
                }
            )
    (args.out / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")


if __name__ == "__main__":
    main()
