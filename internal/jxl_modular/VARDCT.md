# JPEG XL VarDCT in DNG blocks

The MoonBit reader here shares the bit reader, prefix and ANS codes, LZ77
history and Modular predictors with [the lossless reader](README.md).
It has no dependency on another JPEG XL implementation. The DNG front end
still uses the older reader for header checks and as a fallback.

## Sources

- [ISO/IEC 18181-1:2024](https://www.iso.org/standard/85066.html),
  [text consulted](https://previewnorm.com/iso/ISO%20IEC%2018181-1-2024%20PDF.pdf).
  Annexes C–H specify entropy coding, headers, ICC reconstruction, section
  addressing, and the Modular substreams. Annex I gives the transform
  identifiers, quantizers, context counts and coefficient scan. Annex J
  covers restoration. The preview ends during J.4. For the later noise
  stage we also consulted K.5 in the earlier
  [committee draft](https://www.academia.edu/129085667/Committee_Draft_of_JPEG_XL_Image_Coding_System).
  That draft predates the final noise strength table.
- [JPEG XL overview](https://ds.jpeg.org/whitepapers/jpeg-xl-whitepaper.pdf#page=7)
  and [glossary](https://jpegxl.info/resources/glossary.html) for XYB,
  the LMS model and the roles of the two colour differences.
  [BT.2100-3](https://www.itu.int/dms_pubrec/itu-r/rec/bt/R-REC-BT.2100-3-202502-I%21%21PDF-E.pdf#page=8)
  and [BT.709](https://www.itu.int/rec/R-REC-BT.709/en) for transfer functions.
- The local DNG writer was consulted for test input, including the
  VarDCT encoder in `internal/jxl_encode` derived from libjxl-tiny.
  The reader was designed separately. Decoder comparisons use output
  samples and errors from libjxl 0.13.0 (including `djxl`) and the previous
  moondng reader. Neither their source code nor generated decoder code
  is incorporated here.

## From a byte view to pixels

1. [var_frame.mbt](var_frame.mbt) parses stored dimensions, image metadata,
   the pass schedule and section permutation. Each section gets a bounded
   view of the original bytes. A Fenwick tree converts factoradic ranks
   to positions for both section order and custom frequency order.
2. The same Modular substream reader supplies low frequencies, block
   choices, chroma correlation, sharpness and custom quantization weights.
   It decodes luma first. The context map and LF quantizer units are in
   X, Y, B order. Each group advances its passes together, retaining only
   one block of accumulated signed coefficients.
3. [var_dct.mbt](var_dct.mbt) evaluates a cosine series by separating
   even and odd terms. Adjacent odd terms share a factor 2 cos(t).
   Recombination yields two mirror positions per iteration. The largest
   frequency axis is contiguous. Separate kernels handle the small square
   transforms, splits, Hornuss and the four AFV orientations. Sparse
   chroma can reuse the transformed luma plus a short list of corrections.
4. Restoration reflects the visible image at its edges, excluding padding
   cells. The colour path converts back from XYB, blends spot coverage,
   and applies the transfer. An unblended RGB16 linear frame can write
   directly into TIFF output storage. The enclosing DNG reader handles
   widening, 8-bit dither and the final integer rounding. TIFF determines
   orientation after assembly.

## Reconstructing and checking numerical constants

The standard's formulas leave implementation precision choices. A one-bit
change in a binary32 intermediate can move several output codes close to
black. We used the following independent tests to choose constants and
rounding order.

- For every transform, a hand-written bit writer emits an isolated
  coefficient in a direct-colour frame with no filtering. Compare the
  linear float result against the basis evaluated at all pixel centres.
  Repeat for each colour, transpose and LF position. Two different
  amplitudes (4096 and 5003) constrain binary32 rounding of the 8×8 and
  split matrices. For coefficients of magnitude one, measure each bias
  directly. For other magnitudes compare the formula with single-precision
  reciprocal rounding. The low-frequency smoother obtains its centre
  weight by subtracting the eight surrounding taps from one at binary32
  precision.
- To determine the upsampling coefficients, encode a 96×96 random
  grayscale image with `cjxl -d 0.7 -e 3 --noise=0 --epf=0 --gaborish=0
  --already_downsampled --resampling=2`, then repeat at 4 and 8.
  Convert linear samples back to the luma domain, exclude clipped values,
  and solve a least-squares problem on 5×5 neighbourhoods. Reflection
  and transpose symmetries reduce the result to 15, 55 and 210 values.
- For the inverse colour matrix, use charts with known white point,
  primaries and intensity target. Compare linear sRGB and linear output
  in the original primaries, requested via the public libjxl API. Fit
  the three rows on cubed cone responses, including ICC coordinate
  rounding for Rec. 2100 and P3. Check separate integer and float charts.
  PQ uses ST 2084 with a small fitted residual measured on luminance
  ramps. Test the fit on other ramps and near-black samples.
- For grain, use independent constant and varying eight-entry strength
  tables. Isolate the two colour responses with zero chroma correlation.
  Fit the 5×5 high-pass response to the two seeded random sequences.
  Compare corners, group boundaries and a second set of gradients with
  grain both enabled and disabled. The noise tests check binary32 values
  before integer rounding.

## Dispatch and limits

The ordinary DNG entry points are unchanged. Parsing and externally
supplied blocks first pass through `check_jxl`. On the pixel path the
reader unwraps the container, tries lossless Modular, then VarDCT.
`decode_vardct` returns either three or one planes in storage order
or a completed linear RGB16 destination. The caller checks the raster
against the TIFF dimensions and channel count and validates any original
ICC on the XYB path. On a retry, discard all partial samples. Reuse
the buffer only for a complete rewrite.

- The implementation handles all 27 transform IDs (including transpose
  pairs and four AFV orientations), custom orders and quantization,
  progressive passes, low-frequency smoothing, chroma from luma, YCbCr,
  Gabor and edge-preserving filters, resampling and noise. Full-canvas
  replace and add can retain references across layers.
- Full-resolution extra channels can carry alpha, depth, spot colour or
  a selection mask. Grouped extra channels currently use one pass.
  Samples in hidden planes still advance the entropy stream. Spot planes
  survive until compositing, in codestream order, after inversion of XYB.
  The DNG output has no extra planes.
- `Unsupported` leaves a stream to the general reader. Examples include
  animation or an embedded preview, cropped or reference-only frames,
  LF frame references, patches, splines, custom XYB transforms, additional
  blend operations, subsampled extra channels and auxiliary transforms
  outside the supported Modular subset. A separate limit applies to
  each ICC stream and decoded profile (4 MiB). The VarDCT model budget
  is shared across sections. Exhausting it requests the bounded general
  reader. Invalid data and truncated sections return an error.
- The common header check and the remaining fallback still require
  [the general implementation](../jxl/README.md). Passing the comparison
  set alone does not imply that every syntax combination is covered.

## Reproducing the checks

Run from the project root with the same MoonBit version as the project.
The white-box fixtures include a cropped final group of width one,
two synthetic spot inks, and a varying ramp with a mixed prediction tree.
The extra-channel fixtures were generated with the public libjxl 0.13
encoder API on constant RGB (31, 71, 127), effort 7. The test computes
the expected ink samples from the original formula.

```sh
for backend in native wasm wasm-gc js; do
  moon test --release --target "$backend" . internal/jxl_modular
done
moon build --release --target native cmd/moondng
cli="$PWD/_build/native/release/build/cmd/moondng/moondng.exe"
python3 tools/verify_jxl_depth.py --cli "$cli" --near-black
python3 tools/verify_jxl_previews.py --cli "$cli"
```

For real sensor crops and half-float tests see the
[verification tools](../../tools/README.md). The block comparison
uses the same codestream and TIFF interpretation for each reader.
Decode each distinct combination of payload, dimensions, type, channel
count, depth and dither mode. Select the original sample depth in
libjxl unless TIFF requests widening. Compare unrounded binary32 for
half-float blocks and integer codes for other blocks. Check both the
new and the old reader against the same reference. A zero error count
for a block on one build may become a few one-code rounding differences
on another.

## Measured DNG results

The baseline here is `6108985` with the earlier VarDCT path. Nine
real primary images used VarDCT. The other real images in this test
have a Modular primary or use JPEG XL only in another IFD. This table
measures decoding from the first to the last block, with the compressed
bytes in memory. It excludes TIFF parsing, extraction, stitching, file
I/O and rendering. Each process decodes once to warm up and three
times for the median. We ran baseline, candidate, libjxl, candidate,
baseline, using the median of all six observations per MoonBit build
and three per libjxl build. All ran single-threaded, pinned to CPU 14
on a Ryzen 7 6800H. We checked dimensions, sample counts and hashes of
the concatenated block outputs, including padding, and compared the
samples separately. Times are milliseconds. Peak RSS includes the file,
block buffers and repeated decoding in one process.

| Primary | Baseline | New | libjxl 0.13 | Peak RSS, old → new (MiB) |
| --- | ---: | ---: | ---: | ---: |
| iPhone 15 Pro | 1374.5 | 1368 | 675.7 | 629.0 → 628.4 |
| g1650-0-0 | 2647.5 | 963 | 416.6 | 274.7 → 280.7 |
| g7041-0-0 | 3113.5 | 1882 | 1020.0 | 877.5 → 906.9 |
| g7131-0-0 | 805 | 694 | 362.1 | 414.9 → 413.8 |
| lc275-1 | 4117 | 1214.5 | 1009.3 | 424.5 → 428.4 |
| lc275-5 | 9471.5 | 2630 | 2437.4 | 542.7 → 534.0 |
| lrsmart-0 | 590.5 | 252.5 | 123.4 | 75.0 → 76.7 |
| lrsmart-1 | 635.5 | 250 | 106.1 | 72.7 → 74.8 |
| s25expert | 1577.5 | 757.5 | 268.0 | 620.6 → 632.9 |
| Sum of medians | 24332.5 | 10011.5 | 6418.6 | |

The sum is 1.56× the libjxl time. On the iPhone the time difference
is within run-to-run variation. On all nine images fewer channels
differed from libjxl. The integer peak remained one code. For the two
floating-point primaries the peaks fell from 0.09375 to 0.064453125
and from 0.00732421875 to 0.006591796875 respectively.

The larger comparison includes the 980 real primary and auxiliary
blocks, then 14,492 additional tests, including synthetic images and
alternate TIFF interpretations. Each cell gives the number of unequal
channel samples and the maximum absolute difference.

| Type | Cases | Samples | Old vs libjxl | New vs libjxl | New vs old |
| --- | ---: | ---: | ---: | ---: | ---: |
| Integer | 15,101 | 1,545,443,434 | 5,065,463 / 1 | 4,786,008 / 1 | 2,074,583 / 1 |
| Half in DNG | 371 | 162,392,392 | 150,793,485 / 0.10546875 | 79,644,476 / 0.064453125 | 154,318,824 / 0.10546875 |

These are aggregate bounds. In isolation, 64 integer blocks went
from exact to one code apart, and 119 floating-point blocks had a
larger peak. Mean absolute float error fell from 0.00007515 to
0.000037518, and did not increase on any individual float block.
The two compact engines with fallback measure 1,985,130 bytes (Wasm)
and 1,820,651 bytes (Wasm GC), or 679,555 and 643,469 bytes with
gzip -9. This adds 35,322 and 33,544 compressed bytes over the
Modular-only change.

On the normal Native CLI, `info` was unchanged on all 30 files.
The nine primaries above are exactly those whose `raw` and default
`develop` outputs changed. Six half-truncated real payloads still
failed without output. The remaining 921 block cases outside the
VarDCT comparison retained their baseline results, including all 64
rejections. The 43,783 existing controls and mutations matched.
Of 21,594 additional tests of 16 synthetic spot-colour streams, both
readers accepted the 16 complete controls and rejected all 11,025
truncated prefixes and 10,553 prefixes with shortened section lengths.
