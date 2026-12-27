#!/usr/bin/env python3
"""Audit color transforms, camera profiles and opcodes with NumPy and DNG SDK 1.7.1.
Pass --cache for real-camera controls and --html for the Studio WASM checks.

python3 tools/audit_color.py --cli ./moondng --adobe ./dng_validate
"""
import argparse
from pathlib import Path
import subprocess
import tempfile

import numpy as np
import tifffile

import audit_opcodes
import audit_photos
import audit_profiles
import audit_sliders
from render_reference import (adapt, locus, rgb_to_xyz, srgb_encode, tangent,
                              triple_from_uv, xyz)
from verify_profile_math import D50, RIMM, TO_SRGB
from verify_render import read_ppm16

D65 = xyz(.3127, .329)
SRGB = rgb_to_xyz(D65, (.64, .33), (.30, .60), (.15, .06))


def write(path, pixels, tags):
    extra = [(254, 'I', 1, 0, False), (274, 'H', 1, 1, False),
             (50706, 'B', 4, (1, 7, 1, 0), False), (50708, 's', 0, "Calibration", False),
             (51110, 'I', 1, 1, False), (50940, 'f', 4, (0, 0, 1, 1), False)]
    for code, value in tags.items():
        if isinstance(value, str):
            extra.append((code, 's', 0, value, False))
        elif isinstance(value, int):
            extra.append((code, 'H', 1, value, False))
        else:
            den = 10**9
            pairs = tuple(j for v in np.ravel(value) for j in (round(v * den), den))
            kind = '2I' if code in (50727, 50728, 50729) else '2i'
            extra.append((code, kind, len(pairs) // 2, pairs, False))
    photo = {1: 'minisblack', 3: 'rgb', 4: 'separated'}
    channels = pixels.shape[-1] if pixels.ndim == 3 else 1
    tifffile.imwrite(path, pixels, photometric=photo[channels], metadata=None, extratags=extra)
    with tifffile.TiffFile(path, mode='r+') as tif:
        tif.pages[0].tags[262].overwrite(34892)  # LinearRaw without ExtraSamples


def uv(x, y):
    return np.array([4*x, 6*y]) / (3 - 2*x + 12*y)


def weights(lights, xy):
    if lights == 1:
        return [1.]
    if lights == 3:
        whites = [uv(.44757, .40745), uv(.3127, .329), uv(.34567, .3585)]
        return triple_from_uv(whites, uv(*xy))
    # Project onto the black-body locus, then interpolate in mireds.
    lo, hi = 2856., 6500.
    for _ in range(45):
        k = (lo + hi) / 2
        if (uv(*xy) - locus(k)) @ tangent(k) > 0:
            lo = k
        else:
            hi = k
    w = (1/k - 1/6500) / (1/2856 - 1/6500)
    return [w, 1-w]


def patch(n, lights, method, mode, signature, analog):
    # A known neutral on the D50 anchor avoids ambiguous inverse solutions
    # for a triple profile. With explicit xy, all three weights are nonzero.
    xy = (.34567, .3585) if lights == 3 and mode == 'neutral' else (.365, .36)
    if mode == 'missing':
        xy = (.3324, .3474)  # SDK fallback, both tags absent is legal (p. 36)
    tags = {}
    balance = np.array([.87, 1., 1.15, .91])[:n] if analog else np.ones(n)
    if analog:
        tags[50727] = balance
    if signature != 'absent':
        tags[50931] = 'cam'
        tags[50932] = 'cam' if signature == 'match' else 'other'
    cm = cc = fm = rm = 0
    for i, w in enumerate(weights(lights, xy)):
        c = np.array([[.57, .11, .035], [.10, .84, .08], [.03, .07, .61], [.19, .46, .22]])[:n]
        c[0, 0] += .06 * i
        c[2, 2] -= .04 * i
        cal = np.eye(n) * (.98 - .02*i) + (.02 + .02*i) * np.roll(np.eye(n), 1, axis=1)
        f = np.array([[.55, .34, .0742], [.25, .65, .1], [.03, .08, .7149]])
        f[0, :2] += np.array([-.04, .04]) * i
        r = np.eye(3, n)
        if n == 4:
            f = np.column_stack((f - .02, np.full(3, .06)))
            r[:, 3] = [.22, .04 + .1*i, .11]
        tags[(50778, 50779, 52529)[i]] = (17, 21, 23)[i]
        tags[(50721, 50722, 52531)[i]] = c
        if signature != 'absent':
            tags[(50723, 50724, 52530)[i]] = cal
        if method == 'fm':
            tags[(50964, 50965, 52532)[i]] = f
        if method == 'rm':
            tags[(50725, 50726, 52538)[i]] = r
        cm += w*c
        cc += w*cal
        fm += w*f
        rm += w*r
    abcc = np.diag(balance) @ (cc if signature == 'match' else np.eye(n))
    to_camera = abcc @ cm
    neutral = to_camera @ xyz(*xy)
    neutral /= neutral.max()
    if mode == 'neutral':
        tags[50728] = np.round(neutral, 9)
    if mode == 'xy':
        tags[50729] = xy

    # Off-axis readings distinguish a reduction matrix from a pseudoinverse.
    patches = np.random.default_rng(50721).uniform(.92, 1.08, (7, 11, n)) * neutral * .4
    patches[:, 0] = np.linspace(.05, .95, len(patches))[:, None] * neutral
    raw = np.rint(patches * 65535).astype('u2')
    if method == 'fm':
        ref = np.linalg.solve(abcc, neutral)
        inverse = fm @ np.diag(1/ref) @ np.linalg.inv(abcc)
    elif method == 'rm':
        inverse = np.linalg.solve(rm @ to_camera, rm)
    else:
        inverse = np.linalg.pinv(to_camera)
    white = inverse @ neutral
    matrix = np.linalg.solve(SRGB, adapt(white, D65) @ inverse)
    linear = raw @ matrix.T / 65535
    if not 0 < linear.min() <= linear.max() < 1:
        raise ValueError("a color patch would clip")
    return tags, raw, linear


def cases():
    for n in (3, 4):
        for lights in (1, 2, 3):
            for method in (('cm', 'fm') if n == 3 else ('pinv', 'fm', 'rm')):
                for mode, sig, ab in [('xy', 'absent', False), ('xy', 'match', True),
                                      ('xy', 'different', True), ('neutral', 'match', True),
                                      ('missing', 'absent', False)]:
                    name = f'{n}-{lights}-{method}-{mode}-{sig}'
                    yield name, patch(n, lights, method, mode, sig, ab)


def sdk(adobe, source, raw):
    folder = source.parent
    stages = [folder / f'{source.stem}-{i}' for i in (1, 2, 3)]
    subprocess.run([adobe, '-16', '-1', stages[0], '-2', stages[1], '-3', stages[2],
                    '-tif', source.with_suffix(''), source], capture_output=True,
                   check=True, timeout=15)
    for stage in stages:
        np.testing.assert_array_equal(tifffile.imread(stage.with_suffix('.tif')), raw,
                                      err_msg=stage.name)
    return tifffile.imread(source.with_suffix('.tif'))


def render(cli, path, raw, *flags):
    ppm = path.with_suffix('.ppm')
    subprocess.run([cli, 'develop', path, ppm, '--bits', '16', *flags],
                   capture_output=True, check=True, text=True, timeout=15)
    rgb = read_ppm16(ppm, raw.shape[1], raw.shape[0]).astype(float)
    ppm.unlink()
    return rgb


def edges(cli, adobe, folder):
    # A single-plane ramp needs neither matrices nor a white tag. Adobe
    # substitutes its monochrome tone curve even with an identity curve.
    mono = folder / 'mono.dng'
    ramp = np.arange(0, 65536, 257, dtype='u2').reshape(16, 16)
    write(mono, ramp, {})
    ref = sdk(adobe, mono, ramp)
    if np.any(np.diff(ref[..., 0].ravel().astype(float)) < 0) or np.ptp(ref, axis=-1).max() > 1:
        raise ValueError('unexpected SDK monochrome response')
    plain = render(cli, mono, ramp, '--tone', 'linear')
    np.testing.assert_array_equal(plain, np.repeat(ramp[..., None], 3, axis=2))
    color = render(cli, mono, ramp, '--look', 'on')
    peak = np.abs(color - srgb_encode(plain / 65535) * 65535).max()
    if not peak <= .500001:
        raise ValueError(f'monochrome vs NumPy peak {peak}')
    print(f'Monochrome ramp: linear exact, display peak {peak:.6f}, '
          f'SDK vs CLI tone difference {np.abs(color-ref).max():.0f}')

    # The third cone response is negative despite a positive XYZ white.
    # Bound the three ratios before inverting PCS -> camera, then normalize
    # at first sensor saturation. The SDK clips in ProPhoto before output.
    source = folder / 'warm.dng'
    white = np.array([1., 1., .01])
    raw = (np.array([[200, 400], [500, 100]])[..., None] * [100, 100, 1]).astype('u2')
    write(source, raw, {50778: 21, 50721: np.eye(3), 50728: white})
    ref = sdk(adobe, source, raw)
    b = np.array([[.8951, .2664, -.1614], [-.7502, 1.7135, .0367], [.0389, -.0685, 1.0296]])
    scale = ((b @ white) / (b @ D50)).clip(.1, 10)
    camera = np.linalg.solve(b, np.diag(scale) @ b)
    camera /= (camera @ D50).max()
    pro = raw @ np.linalg.inv(camera @ RIMM).T
    linear = np.clip(pro @ TO_SRGB.T, 0, 65535)
    want = srgb_encode(((pro.clip(0, 65535) @ TO_SRGB.T) / 65535).clip(0, 1)) * 65535
    diff = np.abs(ref - want).max()
    if not diff <= 6:
        raise ValueError(f'warm white: SDK vs NumPy peak {diff}')
    try:
        actual = render(cli, source, raw, '--tone', 'linear')
    except subprocess.CalledProcessError as e:
        print(f'FAIL warm white: {e.stderr.strip()}')
        return 1
    error = np.abs(actual - linear).max()
    print(f'Warm white: SDK display peak {diff:.6f}, CLI linear peak {error:.6f}')
    return int(not error <= .500001)


def verify(cli, adobe, folder):
    failures = files = codes = 0
    peaks = np.zeros(3)
    for name, (tags, raw, linear) in cases():
        files += 1
        path = folder / f'{name}.dng'
        write(path, raw, tags)
        want = srgb_encode(linear) * 65535
        display = sdk(adobe, path, raw)
        # SDK D50 constants, temperature estimation and triple interpolation
        # differ. Bound the difference on these patches to 0.6 of an 8-bit code.
        diff = np.max(np.abs(display - want))
        if not diff <= .6 * 257:
            raise ValueError(f'{name}: SDK vs NumPy peak {diff}')
        peaks[0] = max(peaks[0], diff)
        try:
            color = render(cli, path, raw, '--look', 'on')
            plain = render(cli, path, raw, '--tone', 'linear')
        except subprocess.CalledProcessError as e:
            print(f'FAIL {name}: {e.stderr.strip()}')
            failures += 1
            continue
        codes += color.size + plain.size
        errors = np.max(np.abs(color - want)), np.max(np.abs(plain - linear * 65535))
        peaks[1:] = np.maximum(peaks[1:], errors)
        # Half a code for output rounding plus input rational quantization.
        if not max(errors) <= .5001:
            print(f'FAIL {name}: display and linear peaks {errors}')
            failures += 1
    print(f'{files} color DNGs, SDK stages 1–3 exact, display vs NumPy peak {peaks[0]:.6f}')
    print(f'CLI {codes} RGB16 values, display peak {peaks[1]:.6f}, linear peak {peaks[2]:.6f}, '
          f'{failures} failures')
    return failures + edges(cli, adobe, folder)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--cli', required=True, type=Path)
    parser.add_argument('--adobe', required=True, type=Path)
    parser.add_argument('--cache', type=Path, action='append', help='CC0 sample directory, repeatable')
    parser.add_argument('--ledger', type=Path, help='use an alternate 0.4.0 survey TSV for the ranking')
    parser.add_argument('--html', type=Path, help='offline Studio HTML with embedded engine')
    args = parser.parse_args()
    if args.ledger and not args.cache:
        parser.error('--ledger requires --cache')
    cli, adobe = args.cli.resolve(), args.adobe.resolve()
    with tempfile.TemporaryDirectory() as folder:
        failed = verify(cli, adobe, Path(folder))
        failed += audit_opcodes.verify(cli, adobe, Path(folder))
    common = ['--cli', str(cli), '--adobe', str(adobe)]
    audit_profiles.main(common)
    if args.cache:
        paths = [item for path in args.cache for item in ('--cache', str(path))]
        ledger = ['--ledger', str(args.ledger)] if args.ledger else []
        audit_photos.main(common + paths + ledger)
    if args.html:
        audit_sliders.main(['--html', str(args.html)])
    raise SystemExit(int(failed != 0))
