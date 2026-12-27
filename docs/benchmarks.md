# Performance measurements

**This product includes DNG technology under license by Adobe.**

Measured on 2026-12-22 UTC unless noted, Arch Linux x86_64, AMD Ryzen 7 6800H, 30 GiB of RAM.
MoonBit CLI 0.1.20261207, moonc v1.0.0-rc2, Node.js 26.15.1. All builds are
release builds. The [camera manifest](../tools/samples.tsv) and
[JPEG XL sample list](../tools/verify_jxl.py) identify the public inputs.
Medians are local wall-clock times with warm file caches. CPU frequency, other
work on the machine, the JS runtime and I/O can all affect the result.

For the [five-file comparison](libraw-speed.md) on 2026-12-27 UTC, we rebuilt
moondng 0.4.0 and `1be6305` in Native release mode with MoonBit CLI 0.1.20261218
and moonc v1.0.0-rc3+59b6157b9. We timed both builds and LibRaw 0.22.3 on
one CPU core. The comparison includes the commands and output dimensions.

## JPEG XL

### JPEG XL in memory

On 2026-12-26 and 2026-12-27 UTC we measured the [original decoder at ee2699e](https://github.com/molang163/moondng/commit/ee2699e65d1cdbd944a20dca78ed46a351eab9de)
and [the updated decoder](https://github.com/molang163/moondng/commit/1f71e5438ef4ba04f7838ba7ecfecd53629d2f30)
merged with [scene support](https://github.com/molang163/moondng/commit/1ac5758b9518c14435bc5fd52f6457f802e7cca9)
on logical CPU 6. Each cell gives a median in milliseconds after one warm-up
and three measured runs. The last column uses libjxl 0.13.0 on the same
CPU during the second session.

| DNG | Blocks | Native before → after (ms) | Wasm-GC before → after (ms) | libjxl (ms) |
| --- | ---: | ---: | ---: | ---: |
| iPhone 15 Pro, 48.8 MP, lossy | 48 | 11,896 → 1,454 | 9,297 → 2,734 | 630 |
| Galaxy S24, 12 MP, lossless | 1 | 1,258 → 290 | 1,997 → 869 | 281 |

Native times include TIFF parsing and assembly. Wasm-GC times cover
`engine.load` in Node, including the input copy. The single-thread libjxl
reference decodes the indexed JPEG XL blocks and leaves them separate.
All three exclude file I/O, rendering and output checks. The iPhone native
time was 2.31× the libjxl time. A browser's time to first render also
depends on worker scheduling, development and display.

Every timed decode matched its warm-up. The two moondng builds produced
identical raw bytes for both DNGs. See the [benchmark commands and sample checks](../internal/jxl/README.md#reproduce-the-single-thread-timings).

### Full CLI and browser operations

2026-12-23 UTC, one observed run per operation on the machine above. The [JPEG XL inputs](../tools/verify_jxl.py) were already cached. Native `raw` writes a full uint16 raster. Native `develop` reopens the file and writes the default PPM. Both include I/O. Peak RSS comes from `wait4` for each new CLI process. Browser timing runs from file selection to the enabled PNG export button in a new, offline, software-rendered Chrome 159.0.8154.112 session at 1366 × 836. Browser memory is the peak sum of proportional set sizes of the new Chrome processes, sampled about every 130 ms, including the browser itself. RSS and PSS have different definitions.

| Input | Native raw, s / MiB | Native develop, s / MiB | Browser first render, s / MiB PSS |
| --- | ---: | ---: | ---: |
| Samsung #7783 | 1.276 / 390 | 1.917 / 390 | 3.004 / 1,170 |
| Galaxy S24, 12 MP | 1.328 / 352 | 2.342 / 352 | 4.397 / 906 |
| Galaxy S24, 50 MP, 14 in 16 bits | 7.348 / 1,344 | 11.841 / 1,344 | 13.524 / 3,568 |
| iPhone 15 Pro, 48.8 MP | 13.673 / 863 | 22.924 / 723 | 13.168 / 1,854 |
| Canon #7023, 20.2 MP enhanced IFD | 7.037 / 401 | 9.448 / 343 | 9.656 / 1,234 |

The 50 MP single strip needs substantial working memory. A low virtual address-space limit can also prevent the native allocator from reserving memory, even when observed RSS is lower. A browser can terminate a worker or a whole tab before reporting allocation failure. Use the native CLI when memory is limited. #7023 was measured using a temporary copy with the two full-size IFD roles exchanged. See [validation](verification.md#jpeg-xl-主图).

The old darkroom built by `python3 tools/build_demo.py` without embedded DNGs grew from 931,524 to 1,967,576 bytes (gzip level 9 from 580,408 to 923,580 bytes). The included Wasm-GC binary grew from 182,610 to 950,770 bytes. Baseline [358dde6](https://github.com/molang163/moondng/commit/358dde68e8f48782c3431ab2c4cdf2243abfa2b6) and the JPEG XL build used the same rc2 compiler.

## Lossy JPEG LinearRaw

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
git show v0.4.0:tools/benchmark_decode.mjs > "$tmp/35e3546/tools/benchmark_decode.mjs"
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
