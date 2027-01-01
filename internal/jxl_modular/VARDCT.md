# JPEG XL VarDCT in DNG blocks

The MoonBit reader here shares the bit reader, prefix and ANS codes, LZ77
history and Modular predictors with [the lossless reader](README.md).
It also renders Modular frames that need colour conversion, filtering
or blending. The DNG front end uses this header reader first and keeps
the older reader as a fallback.

## Sources

- [ISO/IEC 18181-1:2024](https://www.iso.org/standard/85066.html),
  [text consulted](https://previewnorm.com/iso/ISO%20IEC%2018181-1-2024%20PDF.pdf).
  Annexes C–H specify entropy coding, headers, ICC reconstruction, section
  addressing, and the Modular substreams. Annex I gives the transform
  identifiers, quantizers, context counts and coefficient scan. Annex J
  covers restoration. The preview ends during J.4. For patches, splines
  and noise we also consulted the earlier
  [committee draft](https://www.academia.edu/129085667/Committee_Draft_of_JPEG_XL_Image_Coding_System).
  That draft predates the final noise strength table. We checked
  subsequent processing with synthetic streams and decoded samples.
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
- A custom inverse XYB transform supplies sixteen binary16 values. Keep
  the nine matrix coefficients, three absorbance biases and four
  quantization parameters together across frames. To check their order,
  vary one field at a time while keeping the compressed frame unchanged.
  The stream signals the three unit biases in X, Y, B order. The AC
  decoder uses Y, X, B. For magnitudes 2 through 181 we measured the
  single-precision reciprocal instruction on x86 and stored the odd
  entries in units of 2^-20. Scaling by powers of two recovers the even
  entries. This also works with a custom numerator. For example, using
  division with numerator 0.5 gives red 209 at (2, 15) in the sRGB16
  test ramp. The reciprocal estimate and djxl 0.13.0 both give 211.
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
- Linear RGB16 tiles can write directly into a DNG block. Use the same
  arithmetic as the planar path for the inverse cube, its bias and the
  matrix. Rounding the cube before subtracting the bias could change red
  from 26 to 27 at (25, 129) in the linear Rec. 2100 dark ramp generated
  by [verify_jxl_depth.py](../../tools/verify_jxl_depth.py). With
  `djxl` 0.13.0 in the original primaries at 16 bits, the reference code
  is 26. To assess exposure amplification, store that reference raster
  as uncompressed LinearRaw with the same metadata and develop both at
  +5 EV. Comparing just the final pixels without matching the colour
  profile or tone settings can hide the source of the difference.
- For terminal 16-bit conversion, request both binary32 and integer
  pixels in the same colour space. On a 24,337,152-sample CFA image,
  multiplying the reference floats by 65,535 in binary32 and rounding
  ties to even reproduced every libjxl 0.13.0 integer. Scaling in double
  precision with half-up rounding differed at 1,140 samples. The packed
  linear RGB and planar 16-bit paths now use the former rule. The
  dedicated sRGB lookup and 8-bit preview dither have separate rounding
  rules. The two 8×8 fixtures in `jpeg_xl_wbtest.mbt` exercise opposite
  directions at 5955.5 and 21834.5.
- For grain, use independent constant and varying eight-entry strength
  tables. Isolate the two colour responses with zero chroma correlation.
  Fit the 5×5 high-pass response to the two seeded random sequences.
  Compare corners, group boundaries and a second set of gradients with
  grain both enabled and disabled. The noise tests check binary32 values
  before integer rounding.
- For custom resizing, set one coefficient at a time in the upper
  triangle and compare each output phase. For splines, vary the path,
  the quantizer and each colour series independently. Compare the
  linear result with and without the spline on the same image.

## Dispatch and limits

Parsing and externally supplied blocks first pass through `check_jxl`.
The shared container reader checks box lengths, fragment sequence
numbers and completion. For TIFF, it also reports trailing zero padding.
`inspect_stream` checks frame extents and TOCs without decoding pixels.
If it cannot establish the layout, the older header checker runs before
the TIFF checks on size, depth and sample type. On the pixel path the
reader tries direct Modular reconstruction, then frame rendering.
`decode_vardct` returns either three or one planes in storage order
or a completed linear RGB16 destination. The caller checks the raster
against the TIFF dimensions and channel count and validates any original
ICC on the XYB path. On a retry, discard all partial samples. Reuse
the buffer only for a complete rewrite.

- The implementation handles all 27 transform IDs (including transpose
  pairs and four AFV orientations), custom orders and quantization,
  progressive passes, low-frequency smoothing, chroma from luma, YCbCr,
  Gabor and edge-preserving filters, resampling and noise. The reader
  skips embedded preview data by TOC and decodes low-frequency frames,
  references and cropped animation layers. DNG uses the last canvas.
  A single alpha channel can control the five frame blending modes.
- Extra channels can carry alpha, depth, spot colour or a selection mask.
  VarDCT extra planes can be sampled at a common resolution down to
  one eighth. The pass schedule assigns their squeeze bands to LF or
  regular groups. An odd final group can contain no high-band samples.
  Samples in hidden planes still advance the entropy stream. Spot planes
  survive until compositing, in codestream order, after inversion of XYB.
  The DNG output has no extra planes.
- Patches can skip, replace, add or multiply rectangular regions of a
  reference. The spline reader reconstructs a Catmull–Rom path, samples
  it by distance and evaluates four 32-term series for colour and
  thickness. We fitted the radial pixel weights to libjxl output from
  synthetic streams. The pixel kernel differs from the earlier draft.
- `Unsupported` requests [the general reader](../jxl/README.md). Examples
  include different resolutions among extra planes,
  alpha-dependent patches, subsampled Modular planes and nonempty
  additional passes in a grouped Modular frame. The direct reader also
  limits transform chains to eight, with squeeze last. Noncanonical
  section tails can still depend on the general reader's tolerance.
- The frame renderer allows 128 MiB of input, 4 MiB each for the ICC
  stream and decoded profile, and 2,097,152 model slots across sections.
  It allows up to 4,096 layers and 160 million samples counting three
  full canvas planes per layer. These bounds trigger fallback. For
  example, sequences of 4,096 and 4,097 tiny binary16 frames both needed
  the fallback to reproduce the old output. A stream can exhaust the
  shared model budget before it reaches the layer limit. Truncated
  sections fail during pixel decoding.
- The custom XYB test in [jpeg_xl_wbtest.mbt](../../jpeg_xl_wbtest.mbt)
  checks a 6×5 image. On this input,
  substituting the default inverse matrix would lower the last red
  code from 191 to 147. The direct reader now reproduces 191.

For the custom coefficients we also tested 408 generated headers over
odd-sized RGB and grayscale frames. The set covers 8, 10, 12 and 16 bits,
linear and sRGB transfer curves, P3 and Rec. 2100 primaries, progressive
and single-pass frames and Modular XYB. The comparison used the original
colour encoding and bit depth (`djxl --bits_per_sample=0`, version 0.13.0).
Across 19,325,196 samples in the DNG block reader the largest difference
fell from 22 to one code. The custom transform change alone left all
48 default-header controls unchanged. The 30 real DNGs in the block
corpus showed no sample changes from the custom transform support.

One control requests grayscale output for a non-neutral RGB ramp.
It exposed a separate error of two codes in 51 samples. For both
default and custom XYB matrices we now project the inverse absorbance
onto linear luminance with binary32 weights 0.2126, 0.7152 and 0.0722.
We round the 16-bit coefficients and accumulate the three terms as in
the RGB path, including when a neutral frame stores only one plane.
All 456 cases now agree with `djxl` within one code. The 322 RGB
outputs stayed byte-identical across this grayscale change.

On 17 grayscale ramps at 16 bits, 38,951 of 581,166 samples used to
differ by more than one code, with a maximum of four. The largest
difference is now one. Even that can matter near a CFA black level
of 512. Rounding 514.49996 to 515 instead of 514 changes the signal
after black subtraction from two to three, before exposure adjustment.

With the subsequent prediction tree change, all 456 inputs above decode
without fallback. Of the 21 inputs that previously needed the general
reader, three are default-header controls. These now follow the same
rounding as other Modular XYB images. A separate set of 44 right or
bottom edge cases from `cjxl -m 1 -d 1` and `-d 2` needed the local
channel numbering fix for squeeze. Each previously failed to decode on
the independent path. All 44 and the 34 deep trees described in the
[Modular tests](README.md#resource-bounds-and-invalid-inputs) agree with
`djxl` within one code at the original 8- or 16-bit precision, before any
8-bit TIFF dithering.

Packed as LinearRaw DNGs, the same 78 images have 39,335,037 samples.
Adobe DNG SDK stage 1 and `djxl` agreed exactly. Native and Wasm gave
identical raw and rendered outputs, with a maximum raw difference of one
from the reference. At (153, 116) in a 384×256 test, the old decoder
gave a green sample of 19 and both references and the new decoder gave
20. After rendering, green changed from 38 to 51. Rendering the same
samples stored uncompressed reproduced that change. A separate 180
corner and edge tests matched `djxl` exactly on all 45 lossless images
and within one code on all 135 lossy images.

## Reproducing the checks

Run from the project root with the same MoonBit version as the project.
Set `cache` to the directory containing the
[verified HDRMerge input](../../tools/README.md) (`fp16-plain`).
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
python3 tools/verify_jxl_half.py --cache "$cache" --cli "$cli"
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

## Measured DNG results at 35d7b0f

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

## Extended Modular and frame coverage before the January changes

The repeat run covers 16,393 block and TIFF parameter combinations,
including the 30 DNG files. The set of 16,329 successes and 64 failures
stayed the same. A separate build with the old pixel decoder disabled
produced identical bytes for all 2,776,866,213 successful samples.
One rejected CMYK input still reached that decoder for diagnosis.
The same experiment on the 43,783 controls and mutations (43,391
distinct cases) found 1,826 accepted only with fallback. These include
nonzero group padding, unused bytes and partial runs. Without the old
reader some streams readable by earlier versions would fail. See the
[Modular results](README.md) for the subsequent analysis of these inputs.

Compared to `35d7b0f`, 44 combinations produced different pixels.
The following counts cover those combinations alone. Each cell
shows unequal samples and peak absolute error. The integer outputs
changed by at most one code. For binary16, more samples differed
from the reference, with a smaller peak.

| Type | Cases | Samples | Previous vs libjxl | Current vs libjxl | Current vs previous |
| --- | ---: | ---: | ---: | ---: | ---: |
| Integer | 8 | 337,043 | 1,432 / 1 | 670 / 1 | 1,054 / 1 |
| Half in DNG | 36 | 54,552 | 17,990 / 6.2585e-7 | 22,812 / 1.1176e-7 | 24,265 / 6.2585e-7 |

An additional 72 synthetic VarDCT cases exercise extra-channel
resampling, progressive passes, odd edges and multiple groups.
On 71 cases the peak difference was one code. On one 2,049×4 RGB
case with 8× spot resampling and a single pass, libjxl 0.13.0 and
`djxl` returned black. Both moondng versions returned codes 55–126,
identical to libjxl's progressive result for the same source.
All 24,588 samples differed from the single-pass reference. This
outlier is separate from the DNG measurements above.

This is still a dual-reader build. Counting physical MoonBit lines
excluding test files, `45be882af` had 99,533 lines and this build has
109,492. The 37,994 lines in `internal/jxl` are still needed. The
independent reader has 9,836 lines. The compact Wasm and Wasm GC
engines now occupy 2,019,823 and 1,848,309 bytes (694,920 and
653,353 with gzip -9). The compressed engine payloads increased by
15,365 and 9,884 bytes over `35d7b0f`, or 64,233 and 52,742 bytes
over `45be882af`. These numbers measure one engine at a time. They
exclude the rest of the site and any browser caching.

A fresh run of the nine Native comparisons on the same core gave
28,721.5 ms for the baseline, 11,308 ms for this build and 7,586.3 ms
for libjxl (1.49×). Peak RSS was 874.8, 905.5 and 804.0 MiB,
respectively. Eight images were faster than the baseline. On the iPhone
15 Pro the medians were 1,370.5 versus 1,381.5 ms. Reversing the order
gave 1,818 versus 1,813.5 ms. The gap was under 1% in both directions,
so there is no demonstrated speedup on that image. Each engine's
sample hashes matched its earlier run. All 30 real-file `info`,
`raw` and default `develop` results were byte-identical to `35d7b0f`.
