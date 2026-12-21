# moondng

[简体中文](README.zh-CN.md) · [API](pkg.generated.mbti) · [Test guide](tools/README.md) · [Validation results](docs/verification.md) · [Changes](CHANGELOG.md)

[![CI](https://github.com/molang163/moondng/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/molang163/moondng/actions/workflows/ci.yml)

**Read the sensor values in a Bayer DNG and develop a color photograph in pure MoonBit.**
The library, CLI and offline browser darkroom use the same decoder. It keeps
the full unsigned 16-bit mosaic, processes it in double precision and outputs
8- or 16-bit RGB. The first version supports **uncompressed 16-bit strips**.

![Lake and forest, developed by moondng from Canon PowerShot S3 IS sensor data](docs/canon-5098.png)

Canon PowerShot S3 IS, [raw.pixls.us #5098](tools/samples.tsv), CC0. The image above
is the default PNG reduced from 2816 × 2112 to 864 × 648. Its sensor data
lives in a SubIFD. The embedded 256 × 192 preview is ignored.

## Try a real DNG

Use a recent [MoonBit toolchain](https://www.moonbitlang.com/download/).
The tested version is `moon 0.1.20261207` with `moonc v1.0.0-rc2`.
Run these shell commands at the repository root. Python 3.9+ is only
needed here to download and verify the public sample.

```sh
moon build --release --target native
python3 tools/verify_raw.py --fetch-only --sample 5098 --cache ~/.cache/moondng
cli=_build/native/release/build/cmd/moondng/moondng.exe
photo=~/.cache/moondng/5098.dng
"$cli" info "$photo"
"$cli" raw "$photo" _build/sensor.raw
"$cli" develop "$photo" _build/lake.png
"$cli" develop "$photo" _build/linear.ppm --bits 16 --tone linear
moon run examples/probe --target native --release -- "$photo"
```

`info` prints JSON, including the selected sensor IFD, strip layout, levels,
absolute crop and camera calibration. `raw` writes the full sensor in row
order as little-endian unsigned 16-bit samples without a header, padding or
black subtraction. `develop` chooses PNG or binary PPM by extension. Use a
new path for each output. Existing files are never overwritten.

| Option | Choices and effect |
| --- | --- |
| `--stage` | `sensor` normalized grayscale, `demosaic` camera RGB, `balanced` white-balanced camera RGB, `srgb` final color (default) |
| `--tone` | `natural` shadow lift and highlight desaturation (default), `clip` sRGB transfer only, `linear` no transfer |
| `--bits` | `8` (default) or `16` bits per channel |
| `--exposure` | −16 to +16 stops, default 0. The sRGB stage also applies camera and profile baseline exposure. |
| `--orientation` | Override the TIFF tag with 1–8. Use 1 for unrotated pixels. |

All stages apply the crop, orientation and chosen exposure and tone.
Use `--tone linear --bits 16` for measurements of rendered stages. The
`raw` command preserves the original readings, including masked margins.

## Use the offline darkroom

```sh
python3 tools/build_demo.py
python3 tools/build_demo.py --sample-cache ~/.cache/moondng
```

Double-click `_build/moondng.html` or the optional `_build/moondng-example.html`
with the verified Canon sample. Use a browser with Wasm-GC. The Chinese UI
accepts a dropped file or a file picker. Inspect the original Bayer reading
under the cursor, switch stages, adjust exposure, change orientation, zoom
to 100% and save PNG or RAW. The page embeds the engine and runs locally
without a server. Its content security policy blocks network connections.
In Linear mode, the canvas applies the sRGB transfer for display and the
downloaded PNG keeps its linear codes with `gAMA = 1`.

## Use the library

The module can be used directly from a local checkout. Put it next to
your project and run `moon work init moondng myproject` in their parent
directory for a new [MoonBit workspace](https://docs.moonbitlang.com/en/latest/toolchain/moon/workspace.html).
In an existing workspace use `moon work use moondng`. Add
`"molang163/moondng@0.1.0"` to the `import` block of your project's
`moon.mod` and import the package in `moon.pkg`.

```moonbit
import {
  "molang163/moondng" @dng,
}
```

```moonbit
fn to_png(bytes : Bytes) -> Bytes raise @dng.DngError {
  let photo = @dng.decode(bytes)
  photo.develop(bits=16, exposure=0.5).png()
}
```

`inspect_dng` validates the supported layout without allocating the mosaic.
`decode` exposes `meta` and `samples`. `linearize` returns active-area
values, and `bilinear` reconstructs a single camera RGB pixel.
`Image::preview_rgb8` prepares display bytes without changing the image
used by `png` and `ppm`.
[The probe example](examples/probe/main.mbt) maps a displayed position
back to the actual photosite. On #5098, display (0, 0) comes from sensor
(56, 16), a red site with a raw reading of 341.

## Scope

- Classic TIFF in either byte order, chained IFDs and SubIFDs. The decoder
  selects a full-resolution CFA image before checking its compression.
- One unsigned sample per pixel, 16-bit containers, tightly packed strips,
  rectangular RGGB, GRBG, GBRG or BGGR, RGB plane order. Black patterns
  up to 2 × 2, one white level, ActiveArea, DefaultCrop and all eight
  orientations are supported.
- As-shot neutral or xy white, signed color matrices, analog balance,
  calibration signatures, optional forward matrix and Bradford adaptation.
  One calibration is selected, preferring D65. There is no dual-illuminant
  interpolation. Demosaicing is bilinear.
- BigTIFF, packed 10/12/14-bit samples, compressed or tiled primary images,
  LinearRaw, row or column interleaving, non-unit pixel scale, linearization
  tables, black-level deltas and required opcodes are unsupported. Optional
  opcodes including gain maps are skipped. Lens shading can remain visible.
- Up to 100 million sensor samples, 100,000 pixels per axis, 64 directories
  and 4,096 tags per directory. CLI inputs are limited to 512 MiB and
  browser inputs to 256 MiB. Rendering needs memory for full-size buffers.
  Device and browser limits can be lower.

## Verification

```sh
moon check --deny-warn
moon check --target all --deny-warn
moon fmt --check
moon info
moon test --target all
moon build --release --target all
python3 tools/test_cli.py _build/native/release/build/cmd/moondng/moondng.exe
```

The [camera tests](tools/README.md) compare every raw sample to LibRaw
after unpack, every rendered channel to an independent NumPy implementation,
and real outputs across Native, Wasm, Wasm-GC and JS. Seven uncompressed
files covering all four Bayer layouts matched all **64,942,272** raw
readings. The decoder rejected two compressed main images despite their
readable previews. See [measured differences and
limitations](docs/verification.md) for the corpus and test conditions.

## License

[Apache-2.0](LICENSE) · [Notices and sources](docs/sources.md)

This product includes DNG technology under license by Adobe.
