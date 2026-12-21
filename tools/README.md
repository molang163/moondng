# Real camera checks

These development tools are separate from the MoonBit decoder. The published
[sample index](https://raw.pixls.us/json/getrepository.php) supplies the
download URLs, license and SHA-256 values in [samples.tsv](samples.tsv).
All nine entries were marked [CC0 1.0](https://creativecommons.org/publicdomain/zero/1.0/)
on 2026-12-21. The photos are downloaded into a local cache.

Use Python 3.9+, a C++11 compiler, pkg-config and the LibRaw development
headers. From the repository root, run

```sh
moon build --release --target native
python3 tools/verify_raw.py --cache ~/.cache/moondng --fetch-only
python3 tools/verify_raw.py --cache ~/.cache/moondng --cli _build/native/release/build/cmd/moondng/moondng.exe
```

To download just the Canon photo for the examples, add `--sample 5098`
to the `--fetch-only` command. The verification commands require the full cache.

The last command works offline. It rechecks each hash, runs the actual CLI and
compares every little-endian sample to LibRaw's `rawdata.raw_image` after
`open_file` and `unpack`, respecting `raw_pitch`. No subtraction, orientation,
cropping or RGB processing is applied. A mismatch reports the first coordinate
and the total count. For the two compression-7 inputs, `info`,
`raw` and `develop` must each fail with an explicit compression 7 diagnostic,
empty stdout and no output file.

[LibRaw](https://github.com/LibRaw/LibRaw) is used only by the test executable,
under its [LGPL 2.1 or CDDL 1.0 terms](https://github.com/LibRaw/LibRaw/blob/master/COPYRIGHT).
The library and its source are not distributed with moondng.

## Check each development stage

After populating the cache, install **test-only** Python packages in a virtual
environment outside the checkout. From the repository root, run

```sh
python3 -m venv ~/.cache/moondng-env
~/.cache/moondng-env/bin/python -m pip install numpy Pillow tifffile
~/.cache/moondng-env/bin/python tools/verify_render.py --cache ~/.cache/moondng --cli _build/native/release/build/cmd/moondng/moondng.exe
```

[tifffile](https://github.com/cgohlke/tifffile) reads tags and samples from
the original DNGs. It checks the sensor directory offset, geometry, Bayer
pattern, levels, byte order and strip counts in the CLI's JSON.
[NumPy](https://numpy.org/) reconstructs the seven uncompressed photographs
in strips of 64 rows. It averages sparse color planes by normalized
convolution, solves for the color transform using sRGB primaries, and adapts
via D50. This is an independent implementation of the same single-calibration
policy, not a comparison with a camera maker's look.

The test reads four linear RGB16 PPMs (sensor, demosaic, balanced, sRGB) and
the default RGB8 PNG decoded by [Pillow](https://python-pillow.org/). It checks
the crop, orientation, dimensions and **every** output channel. The limit is
half a code step for rounding plus 0.000001 of a step for floating-point
evaluation order. The first failing block reports the largest error and its
coordinates relative to ActiveArea. A wrong channel, a flipped image and a
one-code change to a corner were each detected during development.

## Compare backends and measure CLI runtime

Build all release targets and use Node.js 24+ and the toolchain's `moonrun`.

```sh
moon build --release --target all
node tools/verify_backends.mjs ~/.cache/moondng/5098.dng ~/.cache/moondng/3864.dng ~/.cache/moondng/2206.dng ~/.cache/moondng/2919.dng
python3 tools/benchmark.py ~/.cache/moondng/2989.dng --runs 3
```

The command above opens a SubIFD image and exercises all four Bayer layouts.
It compares full raw bytes and final RGB8 pixels on Native, Wasm, Wasm-GC
and JS. Wasm runs the CLI, while Wasm-GC and JS exercise the browser adapter.
It also rejects stale images after a truncated input. The benchmark includes
process launch and file I/O, excludes a warm-up per format and backend, and
checks output digests after timing. Run on an otherwise idle machine. Use
`--target native` or `--target wasm` to measure one CLI.

## Run the offline darkroom in a browser

Use a recent browser with Wasm-GC. Python only assembles the page. There is
no web server or front-end package manager. From the project root, run

```sh
python3 tools/build_demo.py
python3 tools/build_demo.py --sample-cache ~/.cache/moondng
```

Open `_build/moondng.html` directly. The optional second command embeds
the checksum-verified CC0 Canon #5098 in `_build/moondng-example.html`.
Both pages include the MoonBit binary, scripts, styles and notices. The
page policy blocks network connections. A dedicated worker decodes one
file at a time, keeps the mosaic for edits and exports the current PNG
or the original sensor samples. The page accepts files up to 256 MiB.

Install [Playwright for Python](https://playwright.dev/python/) into the
test environment above. The test uses installed Chrome or a Playwright
Chromium browser. Supply `--browser /absolute/path/to/chromium` if needed.

```sh
~/.cache/moondng-env/bin/python -m pip install playwright==1.66.1
~/.cache/moondng-env/bin/python tools/test_browser.py --cache ~/.cache/moondng --cli _build/native/release/build/cmd/moondng/moondng.exe
```

The browser runs offline. The test exercises both local pages, opening
and dropping files, fast edits, pixel inspection, zoom, reset, a 390 px
viewport and recovery from a compressed RAW. It compares the actual
downloads byte-for-byte with the native CLI and fails on HTTP requests.
For each PNG, it also reopens the file in Chromium and compares a grid of
RGB samples with the displayed canvas. The tolerance is one 8-bit code
per channel, including when the exported samples are linear.

## Compare with a different development pipeline

Add `--libraw` to the `verify_render.py` command with LibRaw's `dcraw_emu`
on PATH. It runs `dcraw_emu -w +M -4 -q 0 -o 1 -t 0`, checks for the
expected ActiveArea dimensions, then aligns both linear RGB16 outputs on
DefaultCrop before rotation. It reports the Pearson correlation of linear
luminance, mean luminance (moondng / LibRaw) and mean absolute channel error
on a 0–1 scale. The outputs keep their respective exposures and colors.
These are descriptive measurements across algorithms. The pass/fail
checks for raw samples and rounding error above remain unchanged.
