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


def rgb_to_xyz(white, *primaries):
    basis = np.column_stack([xyz(x, y) for x, y in primaries])
    return basis @ np.diag(np.linalg.solve(basis, white))


def srgb_encode(v):
    return np.where(v <= .0031308, 12.92 * v, 1.055 * v ** (1 / 2.4) - .055)


def hue_sat_map(rgb, table, encoding, *, preserve_ratios=False):
    """DNG 1.7.1 pp. 64-65, 103. Apply an SDR table in linear ProPhoto RGB."""
    levels, hues, sats, _ = table.shape
    rgb = np.maximum(rgb, 0) if preserve_ratios else np.clip(rgb, 0, 1)
    r, g, b = np.moveaxis(rgb, -1, 0)
    v = rgb.max(axis=-1)
    chroma = v - rgb.min(axis=-1)
    s = np.divide(chroma, v, out=np.zeros_like(v), where=v > 0)
    d = np.where(chroma > 0, chroma, 1)
    # Hue in sixths of a turn, with red at both ends of the table.
    h = np.where(v == r, (g-b)/d, np.where(v == g, 2 + (b-r)/d, 4 + (r-g)/d))
    hp, sp = (h % 6) / 6 * hues, s * (sats - 1)
    i, j = hp.astype(int), np.minimum(sp.astype(int), sats - 2)
    h0, h1 = i % hues, (i + 1) % hues

    def blend(a, b, fraction):
        return a + (b - a) * fraction[..., None]

    def plane(k):
        a = blend(table[k, h0, j], table[k, h0, j+1], sp - j)
        b = blend(table[k, h1, j], table[k, h1, j+1], sp - j)
        return blend(a, b, hp - i)

    if levels == 1:
        correction = plane(0)
    else:
        if encoding == 1:
            v = srgb_encode(v)
        elif encoding != 0:
            raise ValueError(f"unknown ProfileHueSatMapEncoding {encoding}")
        vp = np.minimum(v, 1) * (levels - 1)
        k = np.minimum(vp.astype(int), levels - 2)
        correction = blend(plane(k), plane(k+1), vp - k)

    shift, sat_scale, value_scale = np.moveaxis(correction, -1, 0)
    h += shift / 60
    s = np.clip(s * sat_scale, 0, 1)
    v = np.clip(v * value_scale, 0, 1)
    if levels > 1 and encoding == 1:
        v = np.where(v <= .04045, v / 12.92, ((v + .055) / 1.055) ** 2.4)
    # The three HSV-to-RGB ramps are two hue sectors apart.
    phase = (h[..., None] + [0, 4, 2]) % 6
    return v[..., None] * (1 - s[..., None] * np.clip(2 - abs(phase - 3), 0, 1))


def tone_curve(tags, exposure=1):
    """Apply negative EV and the optional SDR profile curve to the two extrema."""
    x, y = numbers(tags, 50940).reshape(-1, 2).T
    if x.size > 2:
        # Solve for interior second derivatives, with zero curvature at both ends.
        h = np.diff(x)
        side = np.diag(h[1:-1], 1)
        system = np.diag(2 * (h[1:] + h[:-1])) + side + side.T
        second = np.pad(np.linalg.solve(system, 6 * np.diff(np.diff(y) / h)), 1)

    def adjust(t):
        if exposure < 1:
            t = exposure * t + (1 - exposure) * np.maximum(0, (t - .25) / .75) ** 2
        if x.size <= 2:  # Absent or identity SDR curve.
            return t
        i = np.searchsorted(x[1:-1], t)
        b = (t - x[i]) / h[i]
        a = 1 - b
        correction = (a ** 3 - a) * second[i] + (b ** 3 - b) * second[i+1]
        return (a * y[i] + b * y[i+1] + correction * h[i] ** 2 / 6).clip(0, 1)

    def apply(rgb):
        rgb = rgb.clip(0, 1)
        lo, hi = rgb.min(-1), rgb.max(-1)
        low, high = adjust(lo), adjust(hi)
        scale = np.divide(high - low, hi - lo, out=np.zeros_like(lo), where=hi > lo)
        return low[..., None] + (rgb - lo[..., None]) * scale[..., None]

    return apply


def locus(t):
    # Krystek (1985), CIE 1960 chromaticity of a black body.
    u = np.polyval([1.28641212e-7, 1.54118254e-4, .860117757], t)
    v = np.polyval([4.20481691e-8, 4.22806245e-5, .317398726], t)
    return np.array([u / np.polyval([7.08145163e-7, 8.42420235e-4, 1], t),
                     v / np.polyval([1.61456053e-7, -2.89741816e-5, 1], t)])


def tangent(t):
    # Complex-step derivative, independent of the engine's analytic derivative.
    return locus(t + 1e-12j).imag / 1e-12


def profile_gain_table_map(root_tags, tags, byteorder, width, height):
    """Decode a 52525 payload using the TIFF byte order ('<' or '>')."""
    curves = tags.get(52525, root_tags.get(52525))
    if curves is None or 52544 in root_tags:
        return [], None
    data = curves.value
    if len(data) < 64:
        raise ValueError("truncated ProfileGainTableMap header")
    rows, cols, sy, sx, oy, ox, n, *weights = unpack_from(byteorder + "2I4dI5f", data)
    if not rows or not cols or not n or len(data) != 64 + 4 * rows * cols * n:
        raise ValueError("invalid ProfileGainTableMap size")
    if not np.isfinite([sy, sx, oy, ox, *weights]).all() or sy <= 0 or sx <= 0:
        raise ValueError("invalid ProfileGainTableMap geometry or weights")
    grid = np.frombuffer(data, byteorder + "f4", offset=64).reshape(rows, cols, n).astype(float)
    if not np.isfinite(grid).all() or (grid < 0).any():
        raise ValueError("invalid ProfileGainTableMap gain")

    def axis(coord, size):
        pos = np.clip(coord, 0, size - 1)
        lo = pos.astype(np.intp)
        return lo, np.minimum(lo + 1, size - 1), pos - lo

    def apply(rimm, x, y):
        """Linear RIMM after baseline EV. Use post-warp, ActiveArea-relative pixel positions."""
        rgb = np.asarray(rimm, dtype=float)
        u = ((np.asarray(x) + .5) / width - ox) / sx
        v = ((np.asarray(y) + .5) / height - oy) / sy
        value = rgb @ weights[:3] + rgb.min(-1) * weights[3] + rgb.max(-1) * weights[4]
        i, ii, dx = axis(u, cols)
        j, jj, dy = axis(v, rows)
        # DNG p. 73: scale by N, holding the last sample at the upper edge.
        k, kk, dk = axis(value * n, n)

        def spatial(index):
            top = (1 - dx) * grid[j, i, index] + dx * grid[j, ii, index]
            bottom = (1 - dx) * grid[jj, i, index] + dx * grid[jj, ii, index]
            return (1 - dy) * top + dy * bottom

        gain = (1 - dk) * spatial(k) + dk * spatial(kk)
        return rgb * gain[..., None]

    return [rows, cols, n], apply


def triple_weights(tags, uv):
    """Independent reciprocal-temperature projection of the three calibration whites."""
    points = []
    for i in (1, 2, 3):
        light = tags.valueof(f"CalibrationIlluminant{i}")
        if light == 255:
            blob = tags.valueof(f"IlluminantData{i}")
            if len(blob) != 18 or blob[:2] != bytes(2):
                raise ValueError("this reference expects a custom xy calibration")
            x, a, y, b = unpack_from(tags[50706].parent.byteorder + "4I", blob, 2)
            x, y = x/a, y/b
        else:
            x, y = {17: (.44757, .40745), 20: (.33242, .34743), 21: (.3127, .329),
                    22: (.29902, .31485), 23: (.34567, .3585)}[light]
        points.append(np.array([4*x, 6*y]) / (3 - 2*x + 12*y))
    return triple_from_uv(points, uv)


def triple_from_uv(whites, uv):
    def coordinates(white):
        lo, hi = 1/15000, 1/1667
        for _ in range(52):
            m = (lo + hi) / 2
            t = 1/m
            if (white - locus(t)) @ tangent(t) > 0:
                hi = m
            else:
                lo = m
        dx, dy = tangent(t)
        return np.array([1e6*m, 1e4 * (white-locus(t)) @ [dy, -dx] / np.hypot(dx, dy)])

    points = [coordinates(white) for white in whites]
    distance = np.linalg.norm(np.array(points) - coordinates(uv), axis=1)
    if distance.min() <= 1e-9:
        return np.eye(3)[distance.argmin()]
    w = distance**-1.5
    w = np.maximum(w/w.sum() - 1/9, 0)**1.63
    return w/w.sum()


def camera(tags, temperature=None, tint=0, single=False, profile_gain=None, *,
           full_profile=False, display=False):
    """Map white-balanced RGB to linear sRGB, optionally with the default SDR profile."""
    kelvins = {1: 5500, 2: 4200, 3: 2856, 4: 5500, 9: 5500, 10: 6500, 11: 7500, 12: 6400,
               13: 5050, 14: 4150, 15: 3525, 16: 2925, 17: 2856, 18: 4874,
               19: 6774, 20: 5500, 21: 6500, 22: 7500, 23: 5000, 24: 3200}
    analog = np.diag(numbers(tags, "AnalogBalance", [1, 1, 1]))
    match = tags.valueof("CameraCalibrationSignature") == tags.valueof("ProfileCalibrationSignature")
    a = tags.valueof("CalibrationIlluminant1")
    b = tags.valueof("CalibrationIlluminant2") if "ColorMatrix2" in tags else a
    t1, t2 = kelvins.get(a), kelvins.get(b)
    interpolate = not single and (52529 in tags or (t1 and t2 and t1 != t2))

    def read(i):
        calibration = numbers(tags, f"CameraCalibration{i}", np.eye(3)) if match else np.eye(3)
        cm = numbers(tags, f"ColorMatrix{i}").reshape(3, 3)
        if display and interpolate:
            response = np.max(cm @ xyz(.3457, .3585))
            if response > 0 and not .99 <= response <= 1.01:
                cm = cm / response
        fm = numbers(tags, f"ForwardMatrix{i}").reshape(3, -1)
        return calibration.reshape(3, 3), cm, fm

    first = read(1)
    second = read(2) if "ColorMatrix2" in tags else first

    def rank(light):
        return (light == 21, light in (1, 9, 10, 11, 20, 22, 23), light not in (3, 17))

    def matrices(t):
        if single or not t1 or not t2 or t1 == t2:
            w = 0 if rank(b) > rank(a) else 1
            cc, cm, fm = first if w else second
        else:
            w = np.clip(t1 * (t2 - t) / (t * (t2 - t1)), 0, 1)
            cc, cm, fm = (w*x + (1-w)*y if x.size == y.size else x if x.size else y
                          for x, y in zip(first, second))
        return analog @ cc, cm, fm, w

    neutral = numbers(tags, "AsShotNeutral")
    white = numbers(tags, "AsShotWhiteXY")

    def white_uv(k):
        cc, cm, _, _ = matrices(k)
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
    cc, cm, fm, w = matrices(k)
    weights = np.array([w, 1-w])
    if 52529 in tags and not single:
        if not white.size:
            raise ValueError("three-light reference requires AsShotWhiteXY")
        base = locus(k) if temperature is not None else white_uv(k)
        dx, dy = tangent(k)
        weights = triple_weights(tags, base + np.array([dy, -dx]) * tint / (3000 * np.hypot(dx, dy)))
        third = read(3)
        cc, cm, fm = [np.tensordot(weights, parts, axes=1) for parts in zip(first, second, third)]
        cc = analog @ cc
    if temperature is not None or tint:
        dx, dy = tangent(k)
        base = locus(k) if temperature is not None else white_uv(k)
        u, v = base + np.array([dy, -dx]) * tint / (3000 * np.hypot(dx, dy))
        # Convert uv via xy instead of reconstructing XYZ directly.
        ratio = 1 / (2*u - 8*v + 4)
        neutral = cc @ cm @ xyz(3*u * ratio, 2*v * ratio)
    elif white.size:
        neutral = cc @ cm @ xyz(*white)
    neutral /= neutral.max()

    # DNG 1.7.1 pp. 100-103. Transform unbalanced RGB to XYZ D50.
    if fm.size:
        inv = np.linalg.inv(cc)
        to_xyz = fm @ np.diag(1 / (inv @ neutral)) @ inv
    else:
        to_xyz = np.linalg.inv(cc @ cm)
    d50, d65 = xyz(.34567, .35850), xyz(.3127, .3290)
    to_d50 = adapt(to_xyz @ neutral, d50) @ to_xyz @ np.diag(neutral)
    srgb = adapt(d65, d50) @ rgb_to_xyz(d65, (.64, .33), (.30, .60), (.15, .06))
    ev = sum(numbers(tags, tag, [0])[0] for tag in ("BaselineExposure", "BaselineExposureOffset"))
    exposure = np.exp2(ev)
    look = curve = None
    if display and 50982 in tags:
        hues, sats, levels = tags.valueof(50981)
        look = numbers(tags, 50982).reshape(levels, hues, sats, 3)
        look_encoding = tags.valueof(51108, 0)
    if display and (ev < 0 or 50940 in tags):
        curve = tone_curve(tags, exposure)
    tables = [numbers(tags, name) for name in ("ProfileHueSatMapData1", "ProfileHueSatMapData2", "ProfileHueSatMapData3")
              if name in tags]
    if not tables and profile_gain is None and look is None and curve is None:
        matrix = np.linalg.solve(srgb, to_d50) * exposure
        return 1 / neutral, lambda rgb, x=None, y=None: rgb @ matrix.T

    if tables:
        # DNG pp. 49-51. Saturation varies fastest. Share the calibration weights.
        hues, sats, levels = tags.valueof("ProfileHueSatMapDims")
        data = tables[0] if len(tables) == 1 else np.tensordot(weights[:len(tables)], tables, axes=1)
        table = data.reshape(levels, hues, sats, 3)
        encoding = tags.valueof("ProfileHueSatMapEncoding", 0)
    prophoto = rgb_to_xyz(d50, (.7347, .2653), (.1596, .8404), (.0366, .0001))
    to_prophoto = np.linalg.solve(prophoto, to_d50)
    to_srgb = np.linalg.solve(srgb, prophoto)

    def render(rgb, x=None, y=None):
        mapped = rgb @ to_prophoto.T
        if tables:
            mapped = hue_sat_map(mapped, table, encoding, preserve_ratios=full_profile)
        if profile_gain is not None:
            # The gain map always indexes the fully exposed RIMM values.
            mapped = profile_gain(mapped * exposure, x, y)
            if display and ev < 0:
                mapped /= exposure
        elif not display or ev >= 0:
            mapped *= exposure
        if look is not None:
            mapped = hue_sat_map(mapped, look, look_encoding)
        if curve is not None:
            mapped = curve(mapped)
        return mapped @ to_srgb.T

    return 1 / neutral, render


def opcodes(tags, tag):
    data = tags.valueof(tag)
    if data is not None:
        pos = 4
        for _ in range(int.from_bytes(data[:4], "big")):
            op, _, flags, size = unpack_from(">4I", data, pos)
            pos += 16
            yield op, flags, data[pos:pos + size]
            pos += size


def polynomial(payload):
    """Return the affected area and constant-first coefficients (DNG p. 114)."""
    *area, degree = unpack_from(">9I", payload)
    coefficients = np.frombuffer(payload, ">f8", offset=36)
    if degree > 8 or len(coefficients) != degree + 1:
        raise ValueError("invalid MapPolynomial fixture")
    return tuple(area), coefficients


def repair(stored, tags, bounds):
    top, left, bottom, right = bounds
    active = stored[top:bottom, left:right]
    for op, flags, payload in opcodes(tags, 51008):
        if op == 3:
            # A stored-code correction uses the full raster, including margins.
            updated = stored.copy()
            for y0 in range(0, len(stored), 96):
                y, x = np.ogrid[y0:min(len(stored), y0+96), :stored.shape[1]]
                gain = shading(payload, y, x, *stored.shape)[..., 0]
                updated[y0:y0+96] = np.floor(np.clip(stored[y0:y0+96] * gain, 0, 65535) + .5)
            stored = updated
            active = stored[top:bottom, left:right]
            continue
        if op == 4:
            marker, _ = unpack_from(">II", payload)
            defects = stored == marker
        elif op == 5:
            _, points, rects = unpack_from(">3I", payload)
            coords = np.frombuffer(payload, ">u4", offset=12)
            defects = np.zeros(stored.shape, bool)
            defects[tuple(coords[:2*points].reshape(points, 2).T)] = True
            for y0, x0, y1, x1 in coords[2*points:].reshape(rects, 4):
                defects[y0:y1, x0:x1] = True
        elif flags & 1:
            continue
        else:
            raise ValueError(f"unhandled mandatory pre-table opcode {op}")
        ys, xs = np.nonzero(defects[top:bottom, left:right])
        if not ys.size:
            continue
        padded = np.ma.array(np.pad(stored, 8), mask=np.pad(defects, 8, constant_values=True))
        active = active.copy()
        for step in [2, 4, 6, 8]:
            offsets = np.arange(-step, step + 1, 2)
            y = (ys + top + 8)[:, None, None] + offsets[:, None]
            x = (xs + left + 8)[:, None, None] + offsets
            values = padded[y, x].mean(axis=(1, 2))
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
        if op == 1 and warp is None:
            n, = unpack_from(">I", payload)
            coeff = np.frombuffer(payload, ">f8", count=n*6, offset=4).reshape(n, 6)
            if n in (1, 3) and not coeff[:, 4:].any():
                warp = (coeff[:, :4], *unpack_from(">2d", payload, 4 + 48*n))
                accepted.append(flags)
                effects.append((op, payload))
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


def ahd(signal, cfa, top, bottom, left, right, fallback):
    """Evaluate both directions as arrays, including six rows of context.

    The interior never uses wrapped values from roll. Keep the MHC reference
    for the six-pixel border and its bilinear reconstruction for the outer two.
    """
    height, width = signal.shape
    y, x = np.ogrid[top-6:bottom+6, left-6:right+6]
    s = signal[y.clip(0, height-1), x.clip(0, width-1)]
    color = cfa[y % 2, x % 2]
    cross = [(v, axis) for axis in (1, 0) for v in (-1, 1)]
    chroma, distances = [], []
    for axis in (1, 0):
        near = np.stack([np.roll(s, v, axis) for v in (-1, 1)])
        green = sum(a*np.roll(s, i, axis) for i, a in enumerate([-1, 2, 2, 2, -1], -2)) / 4
        green = np.where(color == 1, s, green.clip(near.min(0), near.max(0)))
        diff = bilinear(np.pad(s-green, 1), np.pad(color, 1, constant_values=3))[..., ::2]
        chroma.append(diff)
        light = np.stack([np.abs(green-np.roll(green, v, a)) for v, a in cross])
        squared = np.stack([np.sum((diff-np.roll(diff, v, a))**2, axis=-1) for v, a in cross])
        distances.append(np.stack([light, squared], -1))

    limit = np.minimum(distances[0][:2].max(0), distances[1][2:].max(0))
    limit += 1e-14 * (1 + limit)
    scores = [(d <= limit).all(-1).sum(0) for d in distances]
    box = np.lib.stride_tricks.sliding_window_view(np.pad(scores[0]-scores[1], 1), (3, 3))
    mix = np.clip((box.mean((-1, -2)) + 1) / 2, 0, 1)[..., None]
    merged = chroma[0] * mix + chroma[1] * (1-mix)
    median = np.median(np.stack([merged] + [np.roll(merged, v, a) for v, a in cross]), 0)
    dr, db = median[..., 0], median[..., 1]
    g = s - np.where(color == 0, dr, np.where(color == 2, db, 0))
    inside = (y >= 6) & (y < height-6) & (x >= 6) & (x < width-6)
    np.copyto(fallback, np.stack([g+dr, g, g+db], -1)[6:-6, 6:-6], where=inside[6:-6, 6:-6, None])
    return fallback


def camera_strip(signal, cfa, manual_gains, warp, effects, start, end, x0, x1, check_ahd=False):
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
    if manual_gains is not None or check_ahd:
        # Opposite corners of the 5x5 stencil must lie inside ActiveArea.
        inside = valid[:-4, :-4] & valid[4:, 4:]
    if manual_gains is not None:
        balanced = plane * np.append(manual_gains, 0)[color]
        images.append((malvar(balanced, color, inside), manual_gains))
    if check_ahd:
        border = malvar(plane, color, inside)
        images.append((ahd(signal, cfa, top, bottom, left, right, border), np.ones(3)))

    result = []
    for image, limits in images:
        row, col = top, left
        y, x = np.ogrid[top:bottom, left:right]
        for op, payload in effects:
            if op == 1:
                image = np.stack([resample(image[..., i], sy-top, sx-left)
                                  for i, (sy, sx) in enumerate(coords)], axis=-1)
                np.clip(image, 0, limits, out=image)
                row, col = start, x0
                y, x = yi, xi
            elif op == 3:
                image *= shading(payload, y, x, height, width)
                np.clip(image, 0, limits, out=image)
            else:
                gain_map(image, payload, signal.shape, row, col, limits)
        result.append(image)
    return result
