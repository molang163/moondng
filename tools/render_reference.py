"""Test-only DNG color, opcode and filter reference. No moondng code is imported."""
from struct import unpack_from

import numpy as np


def numbers(tags, name, default=()):
    tag = tags.get(name)
    if tag is None:
        return np.asarray(default, dtype=float)
    values = np.atleast_1d(tag.value).astype(float)
    if tag.dtype in (5, 10):
        if name == "DefaultCropOrigin" and not values.any():
            return np.zeros(2)
        return values[::2] / values[1::2]
    return values


def xyz(x, y):
    return np.array([x, y, 1 - x - y]) / y


def adapt(source, dest):
    bradford = np.array([[.8951, .2664, -.1614], [-.7502, 1.7135, .0367], [.0389, -.0685, 1.0296]])
    scale = (bradford @ dest) / (bradford @ source)
    return np.linalg.solve(bradford, np.diag(scale) @ bradford)


def locus(t):
    # Krystek (1985), CIE 1960 chromaticity of a black body.
    u = np.polyval([1.28641212e-7, 1.54118254e-4, .860117757], t)
    v = np.polyval([4.20481691e-8, 4.22806245e-5, .317398726], t)
    return np.array([u / np.polyval([7.08145163e-7, 8.42420235e-4, 1], t),
                     v / np.polyval([1.61456053e-7, -2.89741816e-5, 1], t)])


def tangent(t):
    # Complex-step derivative, independent of the engine's analytic derivative.
    return locus(t + 1e-12j).imag / 1e-12


def camera(tags, temperature=None, tint=0, single=False):
    """Read original tags and map white-balanced RGB to exposed linear sRGB."""
    kelvins = {1: 5500, 3: 2856, 4: 5500, 9: 5500, 10: 6500, 11: 7500, 12: 6400,
               13: 5050, 14: 4150, 15: 3525, 16: 2925, 17: 2856, 18: 4874,
               19: 6774, 20: 5500, 21: 6500, 22: 7500, 23: 5000, 24: 3200}
    analog = np.diag(numbers(tags, "AnalogBalance", [1, 1, 1]))
    match = tags.valueof("CameraCalibrationSignature") == tags.valueof("ProfileCalibrationSignature")

    def read(i):
        light = tags.valueof(f"CalibrationIlluminant{i}")
        calibration = numbers(tags, f"CameraCalibration{i}", np.eye(3)) if match else np.eye(3)
        cm = numbers(tags, f"ColorMatrix{i}").reshape(3, 3)
        fm = numbers(tags, f"ForwardMatrix{i}").reshape(3, -1)
        return light, (calibration.reshape(3, 3), cm, fm)

    a, first = read(1)
    b, second = read(2) if "ColorMatrix2" in tags else (a, first)
    t1, t2 = kelvins.get(a), kelvins.get(b)

    def rank(light):
        return (light == 21, light in (1, 9, 10, 11, 20, 22, 23), light not in (3, 17))

    def matrices(t):
        if single or not t1 or not t2 or t1 == t2 or first[2].size != second[2].size:
            cc, cm, fm = second if rank(b) > rank(a) else first
        else:
            w = np.clip(t1 * (t2 - t) / (t * (t2 - t1)), 0, 1)
            cc, cm, fm = (w * x + (1 - w) * y for x, y in zip(first, second))
        return analog @ cc, cm, fm

    neutral = numbers(tags, "AsShotNeutral")
    white = numbers(tags, "AsShotWhiteXY")

    def white_uv(k):
        cc, cm, _ = matrices(k)
        x, y, z = xyz(*white) if white.size else np.linalg.solve(cc @ cm, neutral)
        return np.array([4*x, 6*y]) / (x + 15*y + 3*z)

    k = temperature
    if k is None:
        # Solve for the normal through the white on an inverse-temperature axis.
        lo, hi = 1 / 15000, 1 / 1667
        for _ in range(55):
            m = .5 * (lo + hi)
            k = 1 / m
            if (white_uv(k) - locus(k)) @ tangent(k) > 0:
                hi = m
            else:
                lo = m
    cc, cm, fm = matrices(k)
    if temperature is not None or tint:
        dx, dy = tangent(k)
        base = locus(k) if temperature is not None else white_uv(k)
        u, v = base + np.array([dy, -dx]) * tint / (3000 * np.hypot(dx, dy))
        # Convert uv via xy instead of reconstructing XYZ directly.
        ratio = 1 / (2*u - 8*v + 4)
        neutral = cc @ cm @ xyz(3*u * ratio, 2*v * ratio)
    elif white.size:
        neutral = cc @ cm @ xyz(*white)
    neutral /= neutral[1]

    # DNG 1.7.1 pp. 100-103. Transform unbalanced RGB to XYZ D50.
    if fm.size:
        inv = np.linalg.inv(cc)
        to_xyz = fm @ np.diag(1 / (inv @ neutral)) @ inv
    else:
        to_xyz = np.linalg.inv(cc @ cm)
    d50, d65 = xyz(.34567, .35850), xyz(.3127, .3290)
    to_d50 = adapt(to_xyz @ neutral, d50) @ to_xyz
    primaries = np.column_stack([xyz(.64, .33), xyz(.30, .60), xyz(.15, .06)])
    srgb_to_xyz = primaries @ np.diag(np.linalg.solve(primaries, d65))
    transform = np.linalg.solve(srgb_to_xyz, adapt(d50, d65) @ to_d50)
    ev = sum(numbers(tags, tag, [0])[0] for tag in ("BaselineExposure", "BaselineExposureOffset"))
    return 1 / neutral, transform @ np.diag(neutral) * np.exp2(ev)


def opcodes(tags, tag):
    data = tags.valueof(tag)
    if data is not None:
        pos = 4
        for _ in range(int.from_bytes(data[:4], "big")):
            op, _, flags, size = unpack_from(">4I", data, pos)
            pos += 16
            yield op, flags, data[pos:pos + size]
            pos += size


def repair(stored, tags, bounds):
    top, left, bottom, right = bounds
    active = stored[top:bottom, left:right]
    for op, flags, payload in opcodes(tags, 51008):
        if op != 4:
            if not flags & 1:
                raise ValueError(f"unhandled mandatory pre-table opcode {op}")
            continue
        marker, _ = unpack_from(">II", payload)
        ys, xs = np.nonzero(active == marker)
        if not ys.size:
            continue
        padded = np.pad(stored, 8, constant_values=marker)
        active = active.copy()
        for step in [2, 4, 6, 8]:
            offsets = np.arange(-step, step + 1, 2)
            y = (ys + top + 8)[:, None, None] + offsets[:, None]
            x = (xs + left + 8)[:, None, None] + offsets
            values = np.ma.masked_equal(padded[y, x], marker).mean(axis=(1, 2))
            good = ~np.ma.getmaskarray(values)
            active[ys[good], xs[good]] = np.floor(values[good] + .5)
            ys, xs = ys[~good], xs[~good]
            if not ys.size:
                break
        if ys.size and not flags & 1:
            raise ValueError("no good sites for required pixel repair")
    return active


def gain_map(values, payload, shape, start, x0, limits):
    # The target may be a strip of the active area. Preserve the pitch's phase
    # relative to the opcode bounds and normalize to the entire active area.
    height, width = shape
    top, left, bottom, right, plane, n, dy, dx, rows, cols, sy, sx, oy, ox, channels = (
        unpack_from(">10I4dI", payload))
    if n < 1 or plane + n > values.shape[-1]:
        raise ValueError("invalid GainMap plane range")
    grid = np.frombuffer(payload, ">f4", offset=76).reshape(rows, cols, channels)
    first_y = max(top, start + (top - start) % dy)
    first_x = max(left, x0 + (left - x0) % dx)
    if first_y >= min(bottom, start + values.shape[0]) or first_x >= min(right, x0 + values.shape[1]):
        return
    target = values[first_y-start:bottom-start:dy, first_x-x0:right-x0:dx]
    y = (first_y + np.arange(target.shape[0])*dy + .5) / height
    x = (first_x + np.arange(target.shape[1])*dx + .5) / width
    gy = oy + np.arange(rows)*sy
    gx = ox + np.arange(cols)*sx
    for i in range(n):
        # Two separable interpolations, including replicated end points.
        gains = grid[..., min(i, channels - 1)]
        horiz = np.array([np.interp(x, gx, row) for row in gains])
        band = target[..., plane+i]
        for j, column in enumerate(horiz.T):
            band[:, j] *= np.interp(y, gy, column)
        np.clip(band, 0, limits[plane+i], out=band)


def correct_bayer(signal, tags):
    for op, flags, payload in opcodes(tags, 51009):
        if op == 9:
            gain_map(signal[..., None], payload, signal.shape, 0, 0, [1])
        elif not flags & 1:
            raise ValueError(f"unhandled mandatory Bayer opcode {op}")


def rgb_opcodes(tags):
    warp = None
    effects = []
    accepted = []
    for op, flags, payload in opcodes(tags, 51022):
        if op == 1 and warp is None and not effects:
            n, = unpack_from(">I", payload)
            coeff = np.frombuffer(payload, ">f8", count=n*6, offset=4).reshape(n, 6)
            if n in (1, 3) and not coeff[:, 4:].any():
                warp = (coeff[:, :4], *unpack_from(">2d", payload, 4 + 48*n))
                accepted.append(flags)
                continue
        if op in (3, 9):
            effects.append((op, payload))
            accepted.append(flags)
        elif not flags & 1:
            raise ValueError(f"unhandled mandatory RGB opcode {op}")
    return warp, effects, accepted


def radial_coordinates(cx, cy, y, x, height, width):
    cx, cy = cx * (width - 1), cy * (height - 1)
    norm = max(cx, width-1-cx)**2 + max(cy, height-1-cy)**2
    return cx, cy, ((y-cy)**2 + (x-cx)**2) / norm


def warp_coordinates(warp, y, x, height, width):
    # DNG 1.7.1 pp. 106-108. Each polynomial maps destination to source.
    coeff, cx, cy = warp
    cx, cy, q = radial_coordinates(cx, cy, y, x, height, width)
    coords = []
    for poly in coeff:
        scale = np.polynomial.polynomial.polyval(q, poly)
        src_y = np.clip(cy + (y-cy)*scale, 0, height - 1)
        src_x = np.clip(cx + (x-cx)*scale, 0, width - 1)
        coords.append((src_y, src_x))
    return coords * 3 if len(coords) == 1 else coords


def resample(plane, y, x):
    # Catmull-Rom as cubic Hermite interpolation with centered differences.
    def cubic(t, a, b, c, d):
        u, v = (c-a) / 2, (d-b) / 2
        delta = c - b
        return b + t * (u + t * (3*delta - 2*u - v + t * (u + v - 2*delta)))

    iy, ix = y.astype(np.intp), x.astype(np.intp)
    fy, fx = y - iy, x - ix
    columns = [np.clip(ix + i, 0, plane.shape[1] - 1) for i in (-1, 0, 1, 2)]
    rows = []
    for i in (-1, 0, 1, 2):
        row = np.clip(iy + i, 0, plane.shape[0] - 1)
        rows.append(cubic(fx, *(plane[row, col] for col in columns)))
    return cubic(fy, *rows)


def shading(payload, y, x, height, width):
    *coeff, cx, cy = unpack_from(">7d", payload)
    _, _, q = radial_coordinates(cx, cy, y, x, height, width)
    return np.polynomial.polynomial.polyval(q, [1, *coeff])[..., None]


def bilinear(signal, color):
    # Normalized convolution; out-of-bounds colors have zero weight.
    def convolve(a, green):
        rows = a[:, :-2] + a[:, 1:-1] + a[:, 2:]
        outer = a[:, 1:-1] if green else rows
        return rows[1:-1] + outer[:-2] + outer[2:]

    rgb = []
    for c in range(3):
        mask = (color == c).astype(np.uint8)
        rgb.append(convolve(signal * mask, c == 1) / convolve(mask, c == 1))
    return np.stack(rgb, axis=-1)


def malvar(signal, color, interior):
    # 5x5 FIR kernels scaled by 16. See Malvar, He & Cutler (ICASSP 2004).
    def fir(kernel):
        out = np.zeros_like(signal[2:-2, 2:-2])
        h, w = out.shape
        for i, j in zip(*np.nonzero(kernel)):
            out += kernel[i, j] * signal[i:i+h, j:j+w]
        return out / 16

    rgb = bilinear(signal[1:-1, 1:-1], color[1:-1, 1:-1])
    green = fir(np.array([[0, 0, -2, 0, 0], [0, 0, 4, 0, 0], [-2, 4, 8, 4, -2],
                          [0, 0, 4, 0, 0], [0, 0, -2, 0, 0]]))
    opposite = fir(np.array([[0, 0, -3, 0, 0], [0, 4, 0, 4, 0], [-3, 0, 12, 0, -3],
                             [0, 4, 0, 4, 0], [0, 0, -3, 0, 0]]))
    horizontal = np.array([[0, 0, 1, 0, 0], [0, -2, 0, -2, 0], [-2, 8, 10, 8, -2],
                           [0, -2, 0, -2, 0], [0, 0, 1, 0, 0]])
    along_x, along_y = fir(horizontal), fir(horizontal.T)
    own, left = color[2:-2, 2:-2], color[2:-2, 1:-3]
    np.copyto(rgb[..., 1], green, where=interior & (own != 1))
    for channel in [0, 2]:
        estimate = np.where(own != 1, opposite, np.where(left == channel, along_x, along_y))
        np.copyto(rgb[..., channel], estimate, where=interior & (own != channel))
    return rgb


def camera_strip(signal, cfa, manual_gains, warp, effects, start, end, x0, x1):
    """Develop just the active-area rows needed for this output strip."""
    height, width = signal.shape
    yi, xi = np.ogrid[start:end, x0:x1]
    top, bottom, left, right = start, end, x0, x1
    if warp is not None:
        coords = warp_coordinates(warp, yi, xi, height, width)
        # Include the full 4x4 cubic footprint, even beyond the default crop.
        top = max(0, int(min(y.min() for y, _ in coords)) - 1)
        bottom = min(height, int(max(y.max() for y, _ in coords)) + 3)
        left = max(0, int(min(x.min() for _, x in coords)) - 1)
        right = min(width, int(max(x.max() for _, x in coords)) + 3)

    y, x = np.ogrid[top - 2:bottom + 2, left - 2:right + 2]
    valid = (y >= 0) & (y < height) & (x >= 0) & (x < width)
    color = np.where(valid, cfa[y % 2, x % 2], 3)
    plane = signal[y.clip(0, height - 1), x.clip(0, width - 1)]
    rgb = bilinear(plane[1:-1, 1:-1], color[1:-1, 1:-1])
    images = [(rgb, np.ones(3))]
    if manual_gains is not None:
        balanced = plane * np.append(manual_gains, 0)[color]
        # Opposite corners of the 5x5 stencil must lie inside ActiveArea.
        inside = valid[:-4, :-4] & valid[4:, 4:]
        images.append((malvar(balanced, color, inside), manual_gains))

    result = []
    for image, limits in images:
        if warp is not None:
            # Preserve signed Malvar estimates up to the first opcode.
            image = np.stack([resample(image[..., i], sy-top, sx-left)
                              for i, (sy, sx) in enumerate(coords)], axis=-1)
            np.clip(image, 0, limits, out=image)
        for op, payload in effects:
            if op == 3:
                image *= shading(payload, yi, xi, height, width)
                np.clip(image, 0, limits, out=image)
            else:
                gain_map(image, payload, signal.shape, start, x0, limits)
        result.append(image)
    return result
