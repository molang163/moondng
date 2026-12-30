# JPEG XL for moondng

This directory contains a modified copy of [suica/jxl 0.1.1](https://mooncakes.io/docs/suica/jxl@0.1.1).
suica and the jxl.mbt contributors ported [jxl-oxide 0.12.6](https://github.com/tirr-c/jxl-oxide/tree/c0cc4c7ea57c1207f38ff2970d94757470613be4)
by Wonwoo Choi and the jxl-oxide contributors to MoonBit.
moondng uses the [MIT license](LICENSE-MIT) for this copy.
See [NOTICE](../../NOTICE) for the original and third-party notices.

- [Upstream source](https://github.com/suica/jxl.mbt/tree/1ffb109e10bb2a6c031399d822033df3011b7241)
- Mooncakes registry archive SHA-256 `408a9ff21dfc51f9f3bffe0612c01ec0cab89c4493071c1e03d41f0f0478f051`

The import keeps the production MoonBit files from `src/` and the bitstream, Modular and
DCT unit tests. It changes the package paths to `molang163/moondng/internal/jxl`
and drops unused test imports. The upstream tools, corpora and workspaces
are omitted. The DNG entry point is [jpeg_xl.mbt](../../jpeg_xl.mbt).

The integration also updates deprecated buffer and set calls, removes
unused imports and unused error declarations, and uses opaque types for
structs whose fields are all private. We format the files with `moon fmt`
and regenerate the internal package interfaces with `moon info`.

## Local changes

- Read a preview width only for an explicit aspect ratio. Use the preview
  canvas to check its group lengths and locate the main image.
- Allow DNG to disable codestream orientation when setting render bounds
  and reading pixels. TIFF orientation applies once to the assembled image.
  Standalone JPEG XL reads still honor the codestream orientation.
- Propagate end-of-input when reading a hybrid integer payload
  ([upstream issue 3](https://github.com/suica/jxl.mbt/issues/3)).
- Decode signed zero, subnormals, infinity and NaN in Modular floating-point
  samples ([issue 2](https://github.com/suica/jxl.mbt/issues/2)). The DNG
  reader rejects non-finite sensor values. Expand each frame after inverse
  Modular transforms, including reference frames and grayscale LF helpers.
  Restore and apply patches and splines before upsampling, then synthesize
  noise at output resolution for both RGB and grayscale.
- Report truncated VarDCT data in a fully loaded frame even when a
  low-frequency preview is available.
- In Modular data, add the prediction to palette indices in the delta
  prefix, including nonnegative indices. Retain the previous channels when
  an MA decision tree becomes a lookup table. The palette tests compare
  both direct lookup and reconstruction with libjxl 0.13 predictors.
- Mirror the last noise row when a two-row filter border reaches across a
  group boundary and the remaining group has only one row.
- Convert XYB layers into the source encoding before blending. Reuse the
  same matrices and transfer curves as the single-frame DNG path, without
  display tone mapping or a second inverse XYB transform after blending.
- Expose spot colors separately for an unconverted XYB stream. The DNG
  reader mixes them into linear RGB before applying the transfer function.
  When converting floating-point samples to 8-bit CFA or LinearRaw it
  uses the [libjxl 0.13 dither pattern](../../jpeg_xl_dither.mbt) in
  canvas coordinates. Rendered previews keep nearest rounding to avoid
  amplifying dither noise during subsequent color conversion. See
  [NOTICE](../../NOTICE) for the source and license.
- Correct the mirrored centre weight of a one-row Gabor filter
  ([issue 1](https://github.com/suica/jxl.mbt/issues/1)). Fill the upsampling
  border from the inside out so a one-row or one-column input repeats
  its actual samples across the entire filter footprint.
- For XYB with an embedded ICC profile, use the default linear sRGB or gray
  output used by libjxl and Adobe DNG SDK stage 1.
- Specialize the fused 8×8 inverse DCT without changing the rounding of
  the recursive butterflies. Expose the linear part of the inverse XYB
  transform so the DNG reader can fuse sRGB transfer and integer packing.
  Grey output evaluates just the first matrix row.
- For XYB with PQ, DCI or explicit gamma, and for integer 16-bit XYB
  with sRGB or HLG, align the VarDCT quantization
  weights, bias, inverse DCT and D50 color matrices with libjxl's AVX2
  rounding. Emulate single-precision fused multiply-add on all four targets
  and apply the piecewise PQ approximation and near-black cutoff.
  See the [comparison across builds](../../docs/verification.md#jpeg-xl-近黑复测).

Run `moon test --target all` for the component tests and the [DNG
regressions](../../jpeg_xl_wbtest.mbt). See [the verification commands](../../tools/README.md#jpeg-xl)
for comparisons against `djxl`.

## Decoder changes for DNG

- Parse the optional preview width only for an explicit aspect ratio
  code of zero. Use the preview dimensions to count groups and validate
  their byte ranges before skipping the preview. The preview pixels
  themselves are not decoded.
- Keep decoded tiles in storage order. DNG uses TIFF orientation for
  the whole image, so the DNG reader disables codestream orientation
  before computing render bounds and writing samples.

- The bit reader refills a word at a time when at least eight bytes remain
  in the group. The short tail uses byte reads. ANS clusters share a single
  contiguous alias table. The decoder reads the next 16 bits only when the
  state needs renormalization. The symbol loop returns short literals
  directly, leaving longer hybrid integers to the payload reader.
- Modular RLE uses a ten-bit lookup for short split-zero literals in larger
  gradient grids. Longer codes, repeats and other configurations use the
  packed integer decoder. Fixed predictors skip unused
  decision properties. Clamping the north-west sample before subtraction
  keeps the gradient within 32 bits.
- Built-in dequantization tables expand only for transforms the frame uses.
  Square radial tables share their transposes when rounding is symmetric.
  The double-precision pairs used to emulate fused multiply-add in the
  table calculation are unboxed. Custom tables are still parsed and
  validated eagerly. In single-pass
  VarDCT without chroma subsampling, nonzero coefficients can be dequantized
  directly into the output planes.
  Each luma value also seeds the two chroma predictors before their residuals
  arrive. A group is transformed as soon as its passes have been read.
  Progressive scans keep integer coefficient buffers for only one group
  at a time.
- The two-dimensional DCT processes strided columns in place. The common
  inverse sizes (8, 16 and 32) use unboxed intermediate values. Native builds
  use four lanes from MoonBit core's experimental `simd` package. The JS,
  Wasm and Wasm GC builds use one scalar lane with the same arithmetic order.
  Groups of rows containing only positive zero skip the horizontal transform.
- Gabor filtering shares input taps between four adjacent outputs. Without
  cropping or EPF, it updates each plane in place using two scratch rows.
- The DNG reader passes a complete codestream as a view of the TIFF block.
  This stream has no auxiliary boxes. Marking its empty list complete
  keeps the Brotli dictionary out of DNG builds. The container reader
  still decodes compressed metadata.
  Single-pass integer Modular frames with independent, full-resolution
  groups use one reusable group of planes. Each group applies any local
  transforms and the global reversible color transform before packing.
  Global palettes, squeeze, extra channels and filtering still use the
  full renderer.
- The DNG reader borrows dense planes, writes integer codes directly, and
  combines inverse XYB, the source color matrix and linear RGB packing.
  Samples in [0, 1) are scaled in double precision and rounded with a bounded
  conversion to an integer. Other values pass through the clipping and
  finite-value checks. For a 16-bit JPEG XL stream in a 9–15-bit TIFF,
  the reader preserves all right-aligned codes up to 65535, including
  highlights above the nominal TIFF range.
  Sequential decoding of integer tiles reuses the 16-bit tile buffer after
  copying it into the raster. VarDCT keyframes can also reuse three private
  float planes. Each plane is charged against the new tile's allocation
  limit and cleared before reading sparse coefficients. A worker assembling
  a raster can reuse these planes between the first and last `put_block`.
  Workers that only send blocks do not retain them. Each `decode_block`
  result owns its sample buffer.
  The general stream reader still handles internally padded output.

## Reproduce the single-thread timings

Run from the repository root with a native MoonBit toolchain. The optional
[C++ reference](../../tools/benchmark_jxl/libjxl.cpp) needs a C++17 compiler,
`pkg-config` and the libjxl development package. It is a separate executable.
Use the original integer DNGs from [verify_jxl.py](../../tools/verify_jxl.py).
On Linux, choose an available logical CPU for both programs. For example,
with the samples already cached and CPU 6 available, run the following.

```sh
cache=/path/to/jpeg-xl-samples
work=$(mktemp -d)
moon build --target native --release tools/benchmark_jxl
c++ -std=c++17 -O3 tools/benchmark_jxl/libjxl.cpp -o "$work/libjxl-bench" \
    $(pkg-config --cflags --libs libjxl)
for id in apple15 sam24-16; do
    file="$cache/$id.dng"
    taskset -c 6 _build/native/release/build/tools/benchmark_jxl/benchmark_jxl.exe \
        "$file" "$work/$id.txt"
    taskset -c 6 "$work/libjxl-bench" "$file" "$work/$id.txt"
done
```

Both programs read the DNG into memory, warm up once, then report three
elapsed times in milliseconds and their median. Each measured output is
compared in full to that program's warm-up output outside the timed interval.
The [MoonBit timer](../../tools/benchmark_jxl/main.mbt) surrounds `decode`,
including metadata and final assembly. It writes the block offsets and
lengths to a new file after warm-up. The reference reads that index before
timing, creates one decoder per block with no parallel runner, and keeps the
resulting uint16 blocks in order. Its timing includes neither TIFF parsing nor
assembly, and its sample count includes any tile padding.

To reproduce the Wasm-GC column in the [timing results](../../docs/benchmarks.md#jpeg-xl-in-memory), use the same CPU and the studio adapter in this revision.
For a baseline through 0.4.0, build `web` in the old checkout and pass
`--baseline /path/to/old/_build` to the current timing script.
Use the same benchmark programs for both builds. The original revision
predates `tools/benchmark_jxl`, so copy that directory into the baseline
checkout before building the native benchmark.

```sh
moon build --target native --release cmd/moondng
moon build --target wasm-gc --release studio/inspect
for id in apple15 sam24-16; do
    taskset -c 6 node --max-old-space-size=4096 tools/benchmark_decode.mjs \
        "$cache/$id.dng" --runs 3
done
```

Read the `wasm-gc engine.load` line. It includes the input copy and metadata
conversion. The output copy and SHA-256 check run after the timer stops.
The script also checks the native CLI output. Its separate native timer
covers process startup and file I/O, so use the in-memory program above
for the native column.

For the independent **cross-decoder** comparison, run the following with
`djxl` installed. The lossless samples must agree exactly. For the lossy
Apple sample the allowed difference is one 16-bit code.

```sh
moon build --target native --release cmd/moondng
python3 tools/verify_jxl.py --cache "$cache" --sample apple15 --sample sam24-16 \
    --cli _build/native/release/build/cmd/moondng/moondng.exe
```
