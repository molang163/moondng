# Performance measurements

**This product includes DNG technology under license by Adobe.**

Measured on 2026-12-22 UTC unless noted, Arch Linux x86_64, AMD Ryzen 7 6800H, 30 GiB of RAM.
MoonBit CLI 0.1.20261207, moonc v1.0.0-rc2, Node.js 26.15.1. All builds are
release builds. Inputs are the public files in [the camera manifest](../tools/samples.tsv).
Medians are local wall-clock times with warm file caches. CPU frequency, other
work on the machine, the JS runtime and I/O can all affect the result.

## Lossy JPEG LinearRaw on main (unreleased)

2026-12-23 UTC. Both Adobe DNG Converter files use tiled SOF0 and three
required polynomial curves. Each operation has one warm-up. The first two
columns of times use five measured runs, the last two use three.

| File | Full image | Native raw (ms) | Wasm-GC load (ms) | Native PPM (s) | Native PNG (s) |
| --- | ---: | ---: | ---: | ---: | ---: |
| #1033 | 3960 × 2640 | 332.8 | 259.3 | 1.739 | 2.031 |
| #1023 | 5760 × 3840 | 806.8 | 602.4 | 3.766 | 4.549 |

The Native CLI includes startup and file I/O. Each PPM or PNG run decodes
the DNG again and develops the full image at the default settings. Wasm-GC
measures a warm Node instance loading bytes through the web adapter, excluding
copying RGB back and displaying the image. The timers cover different work.
All timed runs and warm-ups were checked by SHA-256, including a comparison
of both backends’ exported RGB codes.

```sh
moon build --release --target all
for id in 1033 1023; do
  node tools/benchmark_decode.mjs "$HOME/.cache/moondng/$id.dng" --runs 5
  python3 tools/benchmark.py "$HOME/.cache/moondng/$id.dng" --runs 3 --target native
done
```

## SOF3 decoding

The first decoder read one bit at a time and checked each code length. The optimized
reader looks up short codes by an eight-bit prefix. Longer codes, marker
boundaries and category 16 still have the checked bitwise path. Both builds
must emit the same RAW SHA-256 at every run, including warm-up.

These are two adjacent **decoder revisions** [65c8dc4](https://github.com/molang163/moondng/commit/65c8dc492d8fcb8a056a79312b0bab92807a6030)
and [35e3546](https://github.com/molang163/moondng/commit/35e3546a53a017cbd0b273be2ce4383d68d08041).
Each cell is the median of five measurements in milliseconds, after one
warm-up per build. The first build alternates each round. The Native CLI includes
startup, reading the DNG and writing the raw file. Wasm-GC uses a warm instance
in Node, including the byte transfer into `engine.load`. Copying the output back
for verification is outside the Wasm-GC timer. Compare revisions within a
column, since the two environments do different work.

| Photo | Sensor | Native before → after (ms) | Wasm-GC before → after (ms) |
| --- | ---: | ---: | ---: |
| #2649 Canon EOS 5D Mark III | 1920 × 1080 | 51.5 → 27.8 | 82.8 → 46.2 |
| #2599 YI 4K | 3840 × 2160 | 177.3 → 103.8 | 337.3 → 198.1 |
| #2671 Canon EOS 60D | 960 × 540 | 15.7 → 9.4 | 25.6 → 14.4 |
| #873 Pentax K-5 II | 4992 × 3284 | 493.4 → 206.8 | 931.2 → 480.7 |
| #1376 Pentax K-3 II | 6080 × 4032 | 638.2 → 291.3 | 1207.4 → 670.9 |
| #2640 Panasonic DMC-LX1 | 3857 × 2170 | 199.7 → 96.2 | 364.7 → 202.4 |
| #996 Ricoh GR | 4960 × 3280 | 373.6 → 173.6 | 683.5 → 348.3 |
| #5098 PowerShot S3 IS, uncompressed control | 2888 × 2136 | 30.1 → 30.7 | 101.5 → 99.5 |

The uncompressed control never enters the new code. Both directions of
small variation are visible in its timings.

### Repeat the paired experiment

Use a full Git clone with both revisions available and a populated
[sample cache](../tools/README.md#fetch-the-public-samples-once).
Keep the adapter from the same historical revision as the compiled code.
The timing script was added later.

```sh
export MOON_WORK=off
cache=~/.cache/moondng
tmp=$(mktemp -d)
for rev in 65c8dc4 35e3546
do
  mkdir "$tmp/$rev"
  git archive "$rev" | tar -x -C "$tmp/$rev"
  (cd "$tmp/$rev" && moon build --release --target native && moon build web --release --target wasm-gc)
done
cp tools/benchmark_decode.mjs "$tmp/35e3546/tools/"
for id in 2649 2599 2671 873 1376 2640 996 5098
do
  node "$tmp/35e3546/tools/benchmark_decode.mjs" "$cache/$id.dng" --baseline "$tmp/65c8dc4/_build"
done
```

The two build trees are under `$tmp`. A current checkout can also be measured
directly with `node tools/benchmark_decode.mjs "$cache/2649.dng"` following
`moon build --release --target all`.

## Lens correction and full resolution

To compare the radial warp before and after sharing filters across identical
channel curves, build `fce24eb` as the baseline and `33f5662` as the candidate
using the same archive commands. Run from the latter directory with

```sh
node tools/benchmark_decode.mjs ~/.cache/moondng/5961.dng --render --baseline "$tmp/fce24eb/_build"
```

`--render` checks identical RGB8 PPM files across all rounds. In Native the
timer includes decoding and writing. In Wasm-GC `engine.load` runs before the
timer, and `engine.render` includes generating a 900-pixel edit preview and
transferring the full image. Time spent reconstructing the PPM header and
hashing for comparison is excluded.

## CLI and interactive edits

From the current checkout after `moon build --release --target all`, use the same sample cache.

```sh
for method in bilinear malvar ahd
do
  python3 tools/benchmark.py "$cache/2649.dng" --algorithm "$method"
  node tools/benchmark_edits.mjs "$cache/2649.dng" --algorithm "$method"
done
```

`benchmark.py` times the complete Native and plain Wasm CLI commands, including
`moonrun` startup for Wasm. It checks output size and digest across runs and
targets. `benchmark_edits.mjs` uses the Wasm-GC worker adapter in Node. The
full pass includes linear preview preparation. The draft alternates ±0.5 EV on
the cached preview. It must respond to exposure changes without altering the
exported full-resolution PNG. The Node measurements exclude worker scheduling,
file reading, the histogram and the canvas.
