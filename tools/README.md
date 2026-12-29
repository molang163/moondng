# Reproduce the camera tests

**This product includes DNG technology under license by Adobe.**

Run from the repository root with `moonc` 1.0.0-rc3 or newer. The core and the CLI build without LibRaw, Python or a native image codec. The other tools below are independent test dependencies. See [sources and licenses](../docs/sources.md), [measurements](../docs/verification.md) and [CI](https://github.com/molang163/moondng/blob/main/.github/workflows/ci.yml).

## Build and run without a sample cache

```sh
export MOON_WORK=off
moon version --all
moon update  # populate the registry index on a fresh installation
moon check --deny-warn
moon check --target all --deny-warn
moon fmt --check
moon info
git diff --exit-code
moon test --target all
moon test --target all --release
moon build --release --target all
cli=_build/native/release/build/cmd/moondng/moondng.exe
python3 tools/test_cli.py "$cli"
```

The four targets are native, wasm, wasm-gc and js. Native and wasm build the file CLI. Wasm-GC and JS build the in-memory adapter. The tests cover original TIFF and JPEG fixtures, incomplete files, bad geometry, the pipeline, encoding and real CLI file behavior.

## Quick and full regression

Run [regress.py](regress.py) from the repository root. Both modes build the
current CLI and web adapter for all four release targets. Follow the
[Python and LibRaw setup](#compare-stored-samples-and-lossy-jpeg-codes)
below. Use LibRaw 0.22.3 with zlib and JPEG support, Node.js 24+ and
`djxl` 0.13.0.
For the full run also put your build of the Adobe DNG SDK 1.7.1
[`dng_validate`](#optional-adobe-comparison) on `PATH` or set `DNG_VALIDATE`.
For faster full runs, build the SDK tool with optimization (tested with
Clang `-O2 -ffp-contract=off`). Use the same binary for both versions
because floating-point contraction can change rounding.
The SDK and the photos are external test inputs.

For repeated runs, use a clone containing the
[0.5.0 release](https://github.com/molang163/moondng/commit/4699356d4259bf24a9a03dd16009be8a9273de70).

```sh
export MOON_WORK=off
py=~/.cache/moondng-env/bin/python
"$py" tools/regress.py 全量 --fetch-only   # once, 7.77 GB
"$py" tools/regress.py 全量 --rebuild -j 8
"$py" tools/regress.py 快速 -j 8
"$py" tools/regress.py 全量 -j 8
```

`--rebuild` compiles the pinned release in a temporary directory and
replaces `~/.cache/moondng/0.5.0.zip` only after all 257 files finish.
Its `reference.json` records the commit, MoonBit toolchain, executable and
SDK hashes, SDK and NumPy versions, input hashes, full `info` text, RAW and
RGB8 PPM SHA-256 hashes, expected refusals and unrounded Adobe errors.
The archive also holds the SDK's 16×16 block means as float32 arrays.
Each run renders the current photos again and measures the new RGB16
output against those means. All four targets and the independent raw
comparisons still run locally. The full check requires the same SDK binary.

The first complete run seven days after recording or successfully
rechecking the archive also rebuilds 0.5.0, compares files directly and
rerenders the SDK references. Force this with `全量 --paired`. A failed
check or a selection with `--sample` never resets the seven-day interval.
Use `--baseline FILE.zip` for a different archive path.

For a quick check without the SDK or the full cache, use a native CLI
built from 0.5.0. Replace any older CLI saved at the same path.

```sh
"$py" tools/regress.py 快速 --fetch-only   # once, 155 MB
"$py" tools/regress.py 快速 --baseline /path/to/0.5.0/moondng.exe
```

Passing an executable with `--baseline` compares both versions live.
Ordinary checks use `--baseline`, then `MOONDNG_BASELINE`, then the default
archive if present, otherwise `~/.cache/moondng/baseline`.

The development branch uses [81 pairs of RGB8 PPM hashes](regress_display.tsv)
for the [display matrix change](https://github.com/molang163/moondng/commit/22c612991cd1f2ce73ec4bd8dc587010526ab13d).
That commit applies just the display change to 0.5.0. Each saved reference
must match the 0.5.0 column. A standalone reference executable can supply
either version. Each current render must match the 22c6129 column,
including all three Blackmagic photos. For the 78 of these photos
that Adobe can read, the table also gives the median and p95 for both
versions under the same controls. The remaining 174 readable photos
keep the original RGB8 and Adobe references. All RAW checks stay exact.

- **快速** checks 11 files. Ten must match the expected `info`, `raw` and
  default RGB8 PPM, including the new render for #7317. The script compares stored values
  with LibRaw, libjpeg-turbo or djxl. It checks all four targets on
  #2649, #7280, #7317 and the invalid file #3839.
- **全量** checks 257 distinct CC0 files from [samples](samples.tsv),
  [extra](extra_samples.tsv), [compat](compat_samples.tsv) and the
  [remaining files](regression_samples.tsv). For all 255 files readable by 0.5.0,
  the script repeats the baseline and raw comparisons above, including the
  existing SOF3 and preview diagnostics in `info`. For Samsung files #2738,
  #3552 and #3563 it requires an 8-bit NV21 thumbnail and its exact warning.
  All other bytes must match the reference. It checks RAW and RGB8
  on four targets and compares 252 photos with the
  [Adobe render](#optional-adobe-comparison).
  It applies the user crop to the SDK result for #1265 and #7872. Each
  16×16 block contributes the largest absolute difference in channel means
  on a 0–255 scale. The check fails if either the median or the 95th
  percentile increases for a photo relative to the baseline under the same
  controls. An unchanged difference can still be large.
  Blackmagic #4439, #4440 and #7317 also go through the JPEG12 and
  linearization checks below. The Adobe SDK rejects these files, so there is
  no Adobe render for them. Both versions must reject #3839 and #3978.
  The full run also checks [94 layouts](verify_layouts.py) and
  [four-plane data](verify_multicolor.py), then runs seven CLI commands on
  each of 200 deterministic mutations (seed 42). It checks all 200 input
  hashes and 1,400 exit codes. Relative to 0.5.0 (`damage.json`), 45 commands
  must now succeed and four `check` calls must now warn and exit 1.
  [The exact cases and commands](regress_damage.py) come from 0.5.1 and
  0.5.2. Reverting any of them fails the run. The other 1,351 statuses
  must match the reference.

Both modes process two photos at a time by default. Set `--jobs 1` to run
serially or `--jobs 8` for up to eight photos in parallel. This also sets
the MoonBit build job count. To limit memory use, at most three photos
of 40 megapixels or more enter pixel processing at once.

For each four-target comparison, the runner passes the freshly checked
native files to `verify_backends.mjs --native-reference RAW PPM INPUT.dng`.
This form takes one photo. Standalone runs without the option still
generate their own native outputs.

Only `--fetch-only` downloads photos. Every run verifies their SHA-256.
Use `--cache DIR` repeatedly to search multiple directories (downloads go in
the first) or `--sample 3229`
to rerun one file. Repeat `--sample` for a batch. Selecting files skips
the layout and mutation suites. Only failures and the final result are printed.

## Fetch the public samples once

The [manifest](samples.tsv) specifies verified raw.pixls.us URLs, SHA-256, compression and expected results. The download command uses the Python standard library. It checks existing files and rejects a modified cache entry. It moves a new file into place only after the hash matches.

```sh
cache=~/.cache/moondng
python3 tools/verify_raw.py --cache "$cache" --fetch-only
```

For a small Bayer run add `--sample 2649 --sample 2599` to each of `verify_raw.py --fetch-only`, `verify_raw.py --cli …` and `verify_render.py`. Without a selection the suite uses all 70 manifest files, including four full-color references for the quality test. Allow a few GiB of disk for the cache and temporary full-frame files.

## Compare stored samples and lossy JPEG codes

Install a C++ compiler, pkg-config and the LibRaw development package (e.g. `libraw-dev` on Ubuntu). Lossy JPEG checks use NumPy, tifffile and imagecodecs. The commands below set up the test environment once for this section and the remaining checks. CI uses a virtual environment too. The checks work offline once the inputs and dependencies are installed.

```sh
python3 -m venv ~/.cache/moondng-env
py=~/.cache/moondng-env/bin/python
"$py" -m pip install numpy Pillow tifffile imagecodecs playwright==1.66.1
export OPENBLAS_NUM_THREADS=1 OMP_NUM_THREADS=1
"$py" tools/verify_raw.py --cache "$cache" --cli "$cli"
```

The [test executable](libraw_compare.cpp) reads `rawdata.raw_image` for single-channel images or the first three planes of `color3_image` or `color4_image` for RGB after `open_file` and `unpack`, respecting `raw_pitch`. It checks the exact byte count and every uncropped value. The first mismatch is reported as zero-based x and y, followed by the total. No black subtraction, rotation or white balance is involved.

- `mono` and `xtrans` check the declared layout and compare all stored samples to LibRaw.
- `ok` compares `raw` directly with normal LibRaw unpack.
- `lut` compares stored codes with an identity LibRaw curve, then `raw … --linearized` with unchanged LibRaw unpack. Both must pass. The summary counts the original sites only once.
- `rgb` and `rgb-lut` use the same checks on all three stored channels per pixel. Row pitch may include a fourth word per pixel. On #6734, LibRaw reports data corruption but unpacks the same above-precision codes. moondng must warn and preserve them.
- `rgb-dct` compares all reconstructed 8-bit RGB codes against libjpeg-turbo via tifffile and imagecodecs. On these files LibRaw applies three required curves during unpack. The checker independently evaluates the curves on all 256 codes, verifies that they remain distinguishable, maps the CLI output to that 16-bit domain and compares again. Both comparisons require zero maximum absolute error on these fixtures. Neither can recover the values discarded by JPEG.
- `cfa-dct` checks every 12-bit Blackmagic code against libjpeg-turbo via imagecodecs. Each JPEG row contains two consecutive CFA rows. The linearized output must match the DNG lookup table exactly. LibRaw's floating-point inverse transform may differ by one code after clipping to 0–4095. The compatibility report must flag the nonstandard compression.

To check both kinds of lossy JPEG, select the following files. Use the same sample options with `--fetch-only` first. #4439 and #4440 come from [the extended set](regression_samples.tsv).

```sh
"$py" tools/verify_raw.py --cache "$cache" --cli "$cli" --sample 1033 --sample 1023
"$py" tools/verify_raw.py --cache "$cache" --cli "$cli" --sample 7317 --sample 4439 --sample 4440
"$py" tools/verify_linear.py --cache "$cache" --cli "$cli" --sample 1033 --sample 1023
```

For a comparison between two encodings of the same Canon frame, use #1022
(uncompressed) and #1024 (384 SOF3 tiles). Each input independently passes the
LibRaw check above. CI also checks that switching encoding preserves the
stored data and every byte of the full-size developed image.

```sh
out=$(mktemp -d)
for id in 1022 1024
do
  "$cli" raw "$cache/$id.dng" "$out/$id.raw"
  "$cli" develop "$cache/$id.dng" "$out/$id.ppm" --algorithm malvar --bits 16 --tone linear
done
cmp "$out/1022.raw" "$out/1024.raw"
cmp "$out/1022.ppm" "$out/1024.ppm"
```

For the interleaved RGB pair #1031 and #1032, substitute their IDs and use `--algorithm bilinear` (no demosaicing is done).

## Eleven additional camera regressions

These [CC0 files](compat_samples.tsv) cover DNG 1.0 lossless JPEG, duplicate Exif entries, out-of-range GPS coordinates, incorrect field types, two scanners with UNDEFINED digests, padded version numbers, an empty opcode list, profile tables that change neutral brightness, a zero-over-zero baseline exposure and a directory link inside a color matrix. The 70-file default and the 91-file survey keep their original selections. Run this extra set from the repository root after the build and Python setup above.

```bash
samples=(--cache "$cache" --sample 3229 --sample 2915 --sample 3215 --sample 1287 --sample 3045 --sample 4272 --sample 3214 --sample 2155 --sample 6757 --sample 2055 --sample 3974)
"$py" tools/verify_raw.py "${samples[@]}" --fetch-only
"$py" tools/verify_raw.py "${samples[@]}" --cli "$cli"
"$py" tools/verify_metadata.py "${samples[@]}" --cli "$cli"
"$py" tools/verify_monochrome.py --scanners --cache "$cache" --cli "$cli"
node --max-old-space-size=6144 tools/verify_backends.mjs --metadata "$cache"/{3215,4272,3214,2155,6757,2055,3974}.dng
for file in "$cache"/{6757,3229,2915,3215,1287,3045,4272,3214,2155,2055,3974}.dng; do
  node --max-old-space-size=6144 tools/verify_backends.mjs "$file" || exit 1
done
```

The [results](../docs/verification.md#额外相机回归) separate the LibRaw comparison of stored samples from display and cross-platform checks. Each of these files has at least one compatibility warning. `check` intentionally exits with status 1, even when `raw` and `develop` succeed.

To compare all eleven files against Adobe's renderer, keep the `samples` array above and set `validator` to the path of the DNG SDK 1.7.1 `dng_validate` executable. Before block averaging, `--pixels` measures the largest absolute channel difference at each pixel on a 0–255 scale. It prints the peak location (zero-based x, y), the number of pixels above 32 levels (`over32`) and how many of those fall within two pixels of the border (`outer2`). The threshold helps locate outliers and has no effect on the pass condition.

```sh
"$py" tools/verify_display.py --cli "$cli" --dng-validate "$validator" --pixels "${samples[@]}"
```

## Metadata and recovery

Start with the four release builds, Python environment and CC0 cache above. The default set uses eighteen images already in the raw test cache. For the full survey, first run the optional fetch command below. It verifies source hashes before testing. Keep the cache local since extracted fields can contain geographic and equipment identifiers.

```sh
"$py" tools/verify_metadata.py --cache "$cache" --cli "$cli"
out=$(mktemp -d)
"$py" tools/verify_digests.py --cli "$cli" --output "$out/metadata"
"$py" tools/verify_user_crop.py --cache "$cache" --cli "$cli"
node --max-old-space-size=6144 tools/verify_backends.mjs --metadata \
  "$cache/2649.dng" "$cache/1033.dng" "$out/metadata"/classic-*.dng "$out/metadata"/big-*.dng
```

```sh
# Optional full survey, including the JPEG XL and storage fixtures
"$py" tools/verify_auxiliary_photos.py --cache "$cache" --fetch-only --all
"$py" tools/verify_metadata.py --cache "$cache" --cli "$cli" --all
```

To reproduce the image digest check on all 24 tagged photographs in the 257-file regression, use Bash and one cache directory. Only the first Python command downloads files. The second compares `check` with the TIFF fields, recomputes the digests independently and tests `verify` on damaged copies.

```bash
photos=()
for id in 1022 1023 1024 1031 1032 1033 1372 1383 1988 2640 2644 2649 \
          2912 3023 3215 3496 3502 3662 4176 4272 5961 6168 7023 7751; do
  photos+=(--sample "$id")
done
"$py" tools/regress.py 快速 --fetch-only --cache "$cache" "${photos[@]}"
"$py" tools/verify_metadata.py --cache "$cache" --cli "$cli" "${photos[@]}"
```

[verify_metadata.py](verify_metadata.py) compares directory membership, field type, count, selected original bytes and capture values with tifffile. It also reconstructs the expected reader version and warnings from TIFF fields and opcode headers for the [survey](../docs/verification.md#读取兼容性), then checks the `check` and `info` reports and exit status. #7317 must report the nonstandard compression and return its metadata. [verify_digests.py](verify_digests.py) independently recomputes DNG checksums with hashlib, tests altered copies and recovers four zlib-compressed forks. [verify_user_crop.py](verify_user_crop.py) uses rational crop endpoints, NumPy and a temporary copy of #3009. [Results and limits](../docs/verification.md#元数据与原件).

## Auxiliary images

Use the Python environment from the raw comparison above. The default run checks every layer in #4264, #7273 and #7023. Add `--all` to **both** commands for the 91-file survey (about 2.5 GiB of inputs). It combines [samples.tsv](samples.tsv), the [JPEG XL set](verify_jxl.py), the [HDRMerge set](verify_storage.py) and [10 additional CC0 files](extra_samples.tsv). Existing files must match their SHA-256. A single `--sample ID` requires auxiliary images except for #7317, which checks the empty list. #1110 has unknown orientation (9) and displays in stored order.

```sh
"$py" tools/verify_auxiliary_photos.py --cache "$cache" --fetch-only
"$py" tools/verify_auxiliary_photos.py --cache "$cache" --cli "$cli"
for id in 4264 7273 7023
do
  node --max-old-space-size=6144 tools/verify_backends.mjs --auxiliary "$cache/$id.dng"
done
```

The photo checker uses imagecodecs, tifffile, Pillow and NumPy. It verifies directory identity, automatic preview selection, unpacked samples and selected rendered outputs. A missing layer, a wrong orientation or an error outside the [measured bounds](../docs/verification.md#附加图像) fails the corresponding check. See [layer selection and PNG export](../docs/auxiliary-images.md).

The following checks use the same release builds. Install `cjpeg` and `jpegtran` (Ubuntu `libjpeg-turbo-progs`), plus `cjxl` and `djxl` from libjxl 0.13.0 for the JPEG XL cases. Fetch #1033 and #1023 with `verify_raw.py --fetch-only` first. The optional `--sparse` checks need a filesystem that supports sparse files larger than 4 GiB.

```sh
out=$(mktemp -d)
mkdir "$out/aux" "$out/jpeg" "$out/two"
"$py" tools/verify_auxiliary.py --cli "$cli" --sparse --output "$out/aux"
"$py" tools/verify_preview_color.py --cli "$cli" --sparse --output "$out/aux"
"$py" tools/verify_jpeg_tables.py --cli "$cli" --output "$out/aux"
"$py" tools/verify_jxl_previews.py --cli "$cli" --output "$out/aux"
node tools/verify_backends.mjs --auxiliary "$out/aux"/*.dng
"$py" tools/verify_progressive.py --cli "$cli"
"$py" tools/verify_dct_modes.py --cache "$cache" --cli "$cli" --output "$out/jpeg"
"$py" tools/verify_hierarchical.py --cache "$cache" --cli "$cli" --output "$out/jpeg"
node tools/verify_backends.mjs "$out/jpeg"/*.dng
"$py" tools/verify_two_channel.py --cli "$cli" --output "$out/two"
node tools/verify_backends.mjs --advanced "$out/two"/*.dng
```

The synthetic checks cover cropped masks, repeated instance names, RGBA output, black and white backgrounds, depth interpretation, preview color and shared tables. The JPEG tests change scan structure on public coefficients and add original small bitstreams. The two-channel check uses independent NumPy projection. The resulting DNGs can be reused in the offline darkroom.

`verify_preview_color.py` compares uncompressed YCbCr with NumPy interpolation across strip and tile boundaries. It checks RGB SOF3 and DCT, lossy JPEG, integer Deflate, white-zero gray, and shortened payloads. `verify_auxiliary.py` checks extraction without `EnhanceParams` and rejects alignment or compositing of a reduced mask without a matching RAW.

## Camera profiles

Use the same Python environment, the system Little CMS 2 shared library (`liblcms2-2` on Ubuntu), a release build of all targets and Node 24. Only the test harness loads Little CMS. For a smaller real-data run, add `--sample 7280` to `verify_profiles.py` and pass just that file to Node.

```sh
fixtures=$(mktemp -d)
"$py" tools/verify_icc.py --cli "$cli" --output "$fixtures"
"$py" tools/verify_profile_math.py --cli "$cli" --output "$fixtures"
"$py" tools/verify_optional_tables.py --cli "$cli"
"$py" tools/verify_rgb_tables.py --cli "$cli" --cache "$cache" --output "$fixtures"
node tools/verify_backends.mjs --profiles "$fixtures"/*.dng
"$py" -u tools/verify_profiles.py --cache "$cache" --cli "$cli"
for id in 7280 1031 2916 7751; do
  node --max-old-space-size=6144 tools/verify_backends.mjs --profiles "$cache/$id.dng"
done
```

`verify_optional_tables.py` creates 81 table cases, six encoding controls, an oversized curve and paired embedded profiles. It compares diagnostics, raw samples and RGB16 output against valid or omitted tables. Another 123 main and embedded profile cases exercise profile selection, shared white balance, incomplete three-light calibrations and hue maps. A truncated embedded profile must leave the main image usable. Six out-of-file tag offsets in the main profile must fail without writing a file.

`verify_profiles.py` checks full-resolution linear RGB16 against NumPy from the source tags and pixels. The ICC test compares both embedded input transforms with Little CMS. The math test covers float PFM, overexposure, nonuniform curves, four storage types for gain v2, third-light calibration and a four-input matrix. For an independent measurement of the negative baseline exposure response, add `--dng-validate /path/to/dng_validate` to the math test. This optional step uses the Adobe DNG SDK tool on generated ramps. See the [measurement method and limits](../docs/verification.md#显影白点与基准曝光). The mask test adds synthetic tables to a temporary copy of #4264 and checks its original sky mask. Omit `--cache` on that script for synthetic masks only. The four-backend check renders each declared profile with the look enabled and checks both ICC modes where available. [Details and limits](../docs/camera-profiles.md)

### Color and opcode audit

Use the Python environment above, the native CLI and your own Adobe DNG SDK 1.7.1
`dng_validate`. Run from the repository root. The base command generates 77
color, 30 profile and 33 opcode fixtures in temporary directories.

```sh
"$py" tools/audit_color.py --cli "$cli" --adobe /path/to/dng_validate
```

[Color](audit_color.py), [profiles](audit_profiles.py) and [opcodes](audit_opcodes.py)
compare SDK stages and renders with NumPy, then check CLI output against the
corresponding model. The output distinguishes the two renderers' choices for
monochrome tone, black rendering, RGB interpolation, HDR tables and curves.
The report lists SDK resampling differences separately. Two folded warps exercise
the required rejection and optional skip policies.

- Add `--cache "$cache"` for [20 real-camera controls](audit_photos.py).
  Repeat the flag for split caches. Use the [regression](#quick-and-full-regression) inputs
  already on disk. The script checks hashes and never downloads or edits originals.
  The ranking uses the 0.4.0 survey median of the largest absolute RGB8 channel
  difference per 16 × 16 block. The five monochrome and one X-Trans tests
  use 384 × 384 sensor crops without lens opcodes. The other 14 reuse calibration
  tags on identical 32 × 32 color charts. For the four D50-only controls,
  both charts must match the SDK within a median of three RGB16 codes. Rewriting
  the matrices must leave the SDK median change at zero and the CLI within two
  codes. Each of the other controls must reduce the median on its crop or chart.
  The script checks all 257 hashes in the [survey extract](audit_display.tsv)
  against the sample manifests and ranks the 252 paired renders. Five rows lack
  paired renders. To use the original survey file, add `--ledger /path/to/survey.tsv`.
- Add `--html /path/to/studio.html` for the [slider checks](audit_sliders.py)
  with Node.js 22 or later. These run the offline file's embedded WASM on a
  synthetic ramp and color patch, without a browser. They test the engine's
  temperature and tint grid, tone and color extremes, and detail/effects resets.

### Optional Adobe comparison

Use your own build of the Adobe DNG SDK 1.7.1 `dng_validate` program. The
[auxiliary survey](#auxiliary-images) download with `--all` supplies the
85 camera inputs. The SDK cannot read #7317, so this comparison processes
the other 84 by default. Repeat `--sample` for individual files. This option
also accepts IDs in [compat_samples.tsv](compat_samples.tsv) and
[regression_samples.tsv](regression_samples.tsv) when those DNGs are in the
cache. The additional files include cases where the SDK fails or applies a
different crop. Such comparisons exit with an error.

```sh
"$py" tools/verify_display.py --cache "$cache" --cli "$cli" \
  --dng-validate /path/to/dng_validate --sample 4169 --sample 1110
```

The test works on temporary copies, reports per-photo error percentiles and
checks original-file whites both with defaults and with `--look on`. It fails
on a geometry mismatch, pink blocks or dim whites. It reports other color
differences for manual review. See [interpretation](../docs/verification.md#显影白点与基准曝光).

## Opcode lists

Use the same virtual environment, cache and release builds. Keep the generated LinearRaw and Bayer fixtures in a new directory. The fixture scripts compare 16-bit CLI results with independent NumPy calculations. The Node script compares real outputs across four backends.

```sh
"$py" tools/verify_vignette.py --cache "$cache" --cli "$cli"
"$py" tools/verify_render.py --cache "$cache" --cli "$cli" --advanced \
  --sample 1955 --sample 4898 --sample 3009 --sample 5961
fixtures=$(mktemp -d)
"$py" tools/verify_opcodes.py --cli "$cli" --output "$fixtures" \
  --probe _build/native/release/build/examples/probe/probe.exe
"$py" tools/verify_warp.py --cli "$cli" --output "$fixtures"
node tools/verify_backends.mjs --advanced "$fixtures"/*.dng
node tools/verify_backends.mjs --advanced "$cache/1955.dng" "$cache/2644.dng" "$cache/4898.dng" "$cache/5961.dng"
```

For the optional SDK comparison, use a separately licensed Adobe DNG SDK 1.7.1 `dng_validate -2 output-base input.dng`. Compare its stage 2 plane with the 16-bit `sensor` output. Crop the SDK image at (8, 8) to 3936 × 2608 for #1955 and at (20, 16) to 4896 × 3264 for #2644. [Reference domains and results](../docs/verification.md#校正指令与坐标).

## Sensor geometry, monochrome and X-Trans

Use the same Python environment, release builds for all targets, Node.js 24+, LibRaw and its `dcraw_emu` example (Ubuntu package `libraw-bin`). After fetching the manifest, the checks run offline.

```sh
"$py" tools/verify_monochrome.py --cache "$cache" --cli "$cli"
"$py" tools/verify_xtrans.py --cache "$cache" --cli "$cli"
node tools/verify_backends.mjs --advanced "$cache/974.dng" "$cache/1087.dng" "$cache/7081.dng" "$cache/2644.dng"
out=$(mktemp -d)
"$py" tools/verify_sensor.py --cli "$cli" --output "$out"
"$py" tools/verify_multicolor.py --cli "$cli" --output "$out"
node tools/verify_backends.mjs --advanced "$out"/*.dng
```

The monochrome check compares five entire renders. The X-Trans check compares measured sites exactly up to quantization, checks the color matrix on unclipped pixels and measures differences from LibRaw interpolation with the same color transform. It disables optional optics and profile maps for this comparison. The final three commands need no camera downloads. They test computed black levels, crop and scale, nine CFA layouts, additional channels, two distinct readings per site and invalid inputs. Omit `--output` for a temporary-only Python run.

## Synthetic compression and levels

Use the Python environment above, Node.js 24+, MoonBit and libjpeg-turbo's
`cjpeg`. The full run also uses `djxl` 0.13.0. Both runs work offline without a
sample cache. Run from the repository root.

```sh
moon build --release --target all
"$py" tools/verify_compression.py         # CI
"$py" tools/verify_compression.py --full  # extra layouts, precisions and scans
# Optional second reference for the full run
"$py" tools/verify_compression.py --full --dng-validate /path/to/dng_validate
```

The script compares raw samples with original arrays, libjpeg-turbo or
libjxl. Only the lossy 8-bit XYB case allows a one-code difference from
libjxl's 8-bit output. The full run also requires exact agreement with
`djxl` float output clipped to [0, 1] and rounded to 8 bits. Level tests
check the lookup result and compute the maximum black level over actual
active sites in each plane. All four targets must produce identical raw
bytes and, for level tests, identical 16-bit sensor PNGs.

The [optional Adobe comparison](#optional-adobe-comparison) runs
`dng_validate -1` on the same DNGs. It reports SDK rejections, point
transforms, rescaling, partial predictor groups and 8-bit rounding
separately. See the [counts and examples](../docs/verification.md#合成压缩和电平样本).

## Numeric storage

Use the release builds and Python environment above. For a second floating-point reference, use LibRaw 0.22.3 with zlib enabled. [CI](https://github.com/molang163/moondng/blob/main/.github/workflows/ci.yml) builds the unmodified source in a temporary prefix. The Ubuntu binary packages tested locally could not unpack the Deflate inputs. Omitting `--libraw` still runs the independent tifffile/imagecodecs and rendering checks. The JPEG XL step requires `djxl` 0.13.0 on PATH. The sparse BigTIFF test requires a filesystem with holes. It creates an 8.6 GB logical file and deletes it at exit.

```sh
cache=~/.cache/moondng
python3 tools/verify_storage.py --cache "$cache" --fetch-only
python3 tools/verify_raw.py --cache "$cache" --fetch-only --sample 2649 --sample 1031 --sample 3864
"$py" tools/verify_storage.py --cache "$cache" --cli "$cli" --libraw
"$py" tools/verify_bigtiff.py --cache "$cache" --cli "$cli"
"$py" tools/verify_bigtiff.py --cache "$cache" --cli moonrun _build/wasm/release/build/cmd/moondng/moondng.wasm
out=$(mktemp -d)
"$py" tools/verify_layouts.py --cache "$cache" --cli "$cli" --output "$out"
"$py" tools/verify_jxl_half.py --cache "$cache" --cli "$cli" --output "$out"
node tools/verify_backends.mjs --advanced "$out"/*.dng
node tools/verify_backends.mjs "$cache"/fp{16,24,32}-{plain,deflate}.dng
```

[verify_jxl_half.py](verify_jxl_half.py) compares floats with the FP32 output of `djxl` before rounding. It checks every finite binary16 pattern, short strips, filters, YCbCr, reference and low-frequency frames, blending, patches, splines, upsampling and noise. It also checks rejection of NaN and infinity, including NaN in a low-frequency frame.

The first command downloads six [CC0 inputs with pinned hashes](verify_storage.py). Restrict both fetch and verification with e.g. `--sample fp24-deflate`. After fetching the full camera cache, run `"$py" tools/test_browser.py --cache "$cache" --storage-cache "$cache" --cli "$cli"` to include FP24 exports and error recovery in offline Chromium. The output directory above contains only crops and generated test files. [Results](../docs/verification.md#浮点与分块存储) · [Remaining JPEG XL limitations](../docs/jpeg-xl-limits.md).

## JPEG XL

Build all release targets above. Use libjxl 0.13.0 (`cjxl`, `djxl` and `jxlinfo`), Node.js 24 or later and the same virtual environment, with Pillow including ImageCms. [CI](https://github.com/molang163/moondng/blob/main/.github/workflows/ci.yml) pins the Linux tools by archive hash. The first download command below checks five additional CC0 files from [the JPEG XL manifest](verify_jxl.py). The existing camera cache supplies #2649 and #1031. The remaining commands run offline.

```sh
cache=~/.cache/moondng
python3 tools/verify_jxl.py --cache "$cache" --fetch-only
python3 tools/verify_raw.py --cache "$cache" --fetch-only --sample 2649 --sample 1031
"$py" tools/verify_jxl.py --cli "$cli" --cache "$cache"
out=$(mktemp -d)
"$py" tools/verify_jxl_repack.py --cli "$cli" --cache "$cache" --output "$out"
"$py" tools/verify_jxl_depth.py --cli "$cli" --output "$out"
node tools/verify_backends.mjs --advanced "$out"/*.dng
node --max-old-space-size=5120 tools/verify_backends.mjs "$cache"/{sam24-16,apple15,sam24-14,7783}.dng
```

`--output` is optional and never overwrites existing files. The bit-depth check compares lossless codes with the source and uses the default linear output of `djxl` for XYB with embedded RGB and gray profiles. The camera check extracts actual blocks, compares decoded values with `djxl` and checks optional encoder metadata. #7023 uses a temporary file with its enhanced IFD promoted. The unmodified file selects the SOF3 main image. CI uses `--sample sam24-16 --sample apple15` for the two camera checks plus the smaller generated cases. Allow several GiB for the full local run. See the [measured results](../docs/verification.md#jpeg-xl-主图).

### JPEG XL near-black regression

Use libjxl 0.13.0 with AVX2 and fused multiply-add in the inverse transform
(`-ffp-contract=fast` with GCC on x86-64). The following command adds 16
RGB16 gradients and four sequential or progressive sRGB codestreams to the
depth and ICC cases. It fails if any lossy code differs
from `djxl` by more than one. The static CI build of libjxl can itself differ
by up to 26 codes on these PQ scenes, so this comparison is opt-in.
See the [per-curve results](../docs/verification.md#jpeg-xl-近黑复测).

```sh
"$py" tools/verify_jxl_depth.py --cli "$cli" --near-black
```

### JPEG XL truncation regression

The [CLI test](test_cli.py) shortens the entropy group and its TOC entry together. Only consuming the final hybrid integer reveals the missing bits. To check the same file manually, run from the repository root.

```sh
work=$(mktemp -d)
PYTHONPATH=tools python3 - "$work" <<'PY'
from pathlib import Path
import sys
from test_cli import JXL_RAMP, fixture
p = Path(sys.argv[1])
short = JXL_RAMP[:12] + b"\xc8" + JXL_RAMP[13:-1]
(p / "short.jxl").write_bytes(short)
(p / "short.dng").write_bytes(fixture(width=6, height=5, samples=short, compression=52546))
PY
if djxl "$work/short.jxl" "$work/short.pgm"; then exit 1; fi
if "$cli" raw "$work/short.dng" "$work/short.raw"; then exit 1; fi
test ! -e "$work/short.raw"
```

Both decoders must reject the shortened stream. The original `suica/jxl 0.1.1` could silently return 7288 for the final sample instead of 7296. The [local decoder](../internal/jxl/README.md) propagates the end-of-input error. The CLI and MoonBit tests also cover ordinary truncation without adjusting the TOC. A [progressive VarDCT test](../jpeg_xl_wbtest.mbt) shortens a 70-byte group to 69 bytes and requires an error even when the decoder has a complete low-frequency frame.

## Recompute the image independently

Use the environment above. The commands below were also tested with Python 3.12.

```sh
"$py" -u tools/verify_linear.py --cache "$cache" --cli "$cli"
"$py" -u tools/verify_render.py --cache "$cache" --cli "$cli" --advanced
"$py" -u tools/verify_render.py --cache "$cache" --cli "$cli" --ahd --sample 2671 --sample 7280
"$py" tools/verify_chart.py --cache "$cache" --cli "$cli"
"$py" tools/quality.py --cache "$cache" --cli "$cli"
```

- `verify_linear.py` checks the RGB LinearRaw subset against tifffile, imagecodecs and independent NumPy calculations. It verifies the layout, three-channel levels and six full renders, plus a separate render without ProfileGainTableMap when available. Use `--sample 4264` for an individual iPhone file.
- On #1033 and #1023 it also checks required polynomial curves, damages the last tile in three temporary copies while preserving the preview, and repackages two intact JPEG tiles as strips. Six synthetic two-strip cases cover odd dimensions, chroma sampling and direct RGB. The repackaged and synthetic tests check both raw RGB and a linear RGB16 render.
- `verify_render.py` reads the TIFF tags directly. tifffile and imagecodecs recover the mosaic except for legacy DNG 1.0, where the reference uses LibRaw stored codes. [NumPy](render_reference.py) calculates the expected unrounded values. The test reads the real CLI's four linear RGB16 PPM stages and default RGB8 PNG, reverses orientation and checks **every channel**, including crop edges. The tolerance is half a code plus 0.000001 for floating-point roundoff. It also damages a tiled SOF3 header and scan in separate temporary copies of files with uncompressed previews.
- `--advanced` adds a 16-bit linear Malvar render at 4500 K, tint +17, −0.5 EV, brightness +0.25 and saturation 1.2. `--ahd` independently checks the adaptive demosaic in unbalanced linear RGB16. Use `--advanced --ahd` together to check all seven outputs for every Bayer file. A full run can take tens of minutes.
- `verify_chart.py` uses photographed charts #1376 and #4169. It fits white balance from raw gray patch 22 and checks held-out patches 21 and 23. It also checks clipped grays at normal exposure and −1 EV, unchanged color patches, the spatial extent of green highlight estimation after required vignetting correction on #915, and neutral whites in eight real photos with default and explicit looks.
- `quality.py` reads #1031, #4264, #6728 and #6734 directly with tifffile and imagecodecs. It simulates four Bayer patterns, checks preservation of each measured channel and reports PSNR and chroma RMSE. An additional synthetic spoke pattern makes failure cases visible. The optional [Bayer and X-Trans comparison](benchmark_demosaic/README.md) adds RCD, LMMSE, three-pass Markesteijn and single-core timings.
- To compare **different** renderers, install `dcraw_emu` and add `--libraw` to `verify_render.py`. It uses `dcraw_emu -w +M -4 -q 0 -o 1 -t 0` and requires matching active-area dimensions before aligning the default crop. It reports Pearson correlation of linear luminance, mean luminance for each renderer and mean absolute RGB error on a 0–1 scale. Each renderer retains its own exposure, color and lens choices. See the [comparison](../docs/verification.md#与-libraw-成片的差异).

## Exercise real backends and the offline page

Use Node.js 24+ and a Chrome/Chromium build with Wasm-GC. Playwright uses the installed Google Chrome or an installed Playwright Chromium. Supply `--browser /absolute/path/to/chromium` to choose another executable.

```sh
node tools/verify_backends.mjs "$cache/3864.dng" "$cache/2206.dng" "$cache/2919.dng"
node tools/verify_backends.mjs --advanced "$cache/5098.dng" "$cache/2649.dng" "$cache/2599.dng" "$cache/7280.dng" "$cache/4169.dng" "$cache/4264.dng"
node tools/verify_backends.mjs "$cache/7104.dng"
node tools/verify_backends.mjs --advanced "$cache/1033.dng" "$cache/1023.dng" "$cache/1110.dng"
"$py" tools/test_browser.py --jobs 4 --cache "$cache" --cli "$cli"
```

The backend comparison reads release builds from `_build`. Keep them unchanged during the run. It compares the original RAW and default RGB8 byte-for-byte. `--advanced` also compares edited Malvar PNG16, AHD PNG8 with highlight recovery, JS and Wasm-GC draft pixels and subsequent full-size exports. Other sensors use edited PNG16 without Bayer controls, the last reading of a multi-sample CFA and the best-quality size when present. The test transfers the preview buffer before encoding to catch detached data. A failed load must invalidate the previous image.

The Chromium test builds two single-file pages with `studio/build.py`, one with #7280 and one without examples. Each of the four sections opens a fresh offline browser and reads these pages via `file://`. Use `--jobs 4` to run all sections concurrently, or omit it to run one at a time. It rejects page errors and HTTP requests, tests drag/drop, reopening after a rejected file, undo, white picking, comparison geometry, local brightness compensation, pure black/white warnings and two-finger zoom on a narrow layout. It cancels #1023, opens #1033, checks its three curves and RGB probe, compares downloads with the native CLI and checks that the next photo has fresh metadata. It decodes the PNG independently to check the preview, then reopens it in Chromium. For linear RGB16, the viewer may use the high byte before gamma conversion. The test reports that path explicitly and requires the canvas to match the full-depth reference regardless.

All three engines open the 12-bit Blackmagic #7317 via drag and drop and compare both its decoded RAW and PNG against the native CLI.

For a shorter cross-browser check, install a matching Playwright engine in the same environment. It opens #2649 and #4264 offline, pins a comparison, selects the white-balanced stage, compares each download with the native CLI and reads it back through a local file picker. This covers a WebKit failure to read a File passed to a worker from a file URL. It then reloads the page, checks #4264’s 16-bit sky cutout and aligned mask, and tries synthetic layers at a 320 px viewport, including recovery from a damaged layer.

```sh
"$py" -m playwright install firefox webkit
"$py" tools/test_browser.py --cache "$cache" --cli "$cli" --engine firefox
"$py" tools/test_browser.py --cache "$cache" --cli "$cli" --engine webkit
```

To exercise the editor itself and the installable site, including local edits, downloads, the five CC0 examples and offline reopening, run the following from the same environment.

```sh
python3 studio/build.py _build/moondng.html
"$py" tools/test_studio.py --jobs 3 --html _build/moondng.html --cli "$cli"
python3 studio/build.py _build/site --gallery --sample-cache "$cache"
"$py" tools/test_studio_site.py _build/site
```

Both scripts default to Chromium. Use `--engine webkit` or `--engine firefox` with the
matching Playwright browser, or pass its executable with `--browser`. To run a subset
of the offline editor tests, repeat `--section`, for example
`--section brush_recipe --section unmatched_preview`. Run `--help` for the full list.

On desktop and in a touch viewport, the editor test downloads the full-size Sigma #7280 exports.
It compares every 8- and 16-bit PPM and PNG channel with the native AHD result, checks 360 RGB
patches in the decoded JPEG and compares the RAW bytes with `moondng raw`. Omit `--cli` to build the native executable.
It also paints a mask, saves the recipe, drops it on a desktop copy and checks the pixels before and after undo.
The share test stands in for the system share sheet and compares the file passed to it with the download.

Playwright taps work in all three engines. WebKit and Firefox use synthetic touch pointer events
for dragging, holding and pinching. Native swipe scrolling needs Chromium's DevTools protocol.
On Firefox, Playwright uses a narrow touch viewport without mobile viewport emulation.
All three engines test recovery after an interrupted load. Only Chromium can use the V8 flag
that limits each Wasm memory to 2 MiB to trigger a real allocation failure. This section checks
the error in both languages, opens a smaller DNG in the same tab and decodes its exported JPEG.

The site test installs the service worker in a fresh disk-backed profile for each layout.
It checks that the browser downloads the selected example on demand, stops the server,
opens the site in a new offline tab, reopens the cached sample and exports a local DNG to JPEG.

For timing commands, the exact optimization comparison and caveats, see [benchmarks](../docs/benchmarks.md).
