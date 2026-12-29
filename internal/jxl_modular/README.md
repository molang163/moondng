# Lossless JPEG XL Modular for DNG

An independent MoonBit reader for the non-XYB, single-frame Modular streams
found in DNG blocks. It is an experiment. The DNG reader does not call it.
The format references are ISO/IEC 18181-1 (codestream) and 18181-2
(container). The local writer in [jxl_encode](../jxl_encode/) supplies
field layouts and independently generated input. No decoder dependency is
required. Comparisons with the current reader use its outputs only.

`read_header` checks the bare or boxed stream, dimensions, image metadata,
regular frame header and unpermuted table of contents. Each section gets a
separate bounded byte view. Dimensions and orientation describe *stored*
pixels. The caller can choose a different decoder on `Unsupported`, including
for VarDCT, animation, extra channels, multiple passes, XYB or a filter.
`Invalid`, `Truncated` and `LimitExceeded` are separate errors. A successful
header read does not validate the entropy data.

The DNG header check used 1,271 block occurrences across 66 IFDs.
All 62 Modular main blocks and 229 mask blocks matched their stored tile or
strip size, channel count, depth and group count. All 980 VarDCT blocks
reported `Unsupported`.

## Reference and probe log

- [JPEG XL work plan](https://jpeg.org/jpegxl/workplan.html) and [ISO catalogue](https://www.iso.org/standard/85066.html) — identify the codestream and container parts. The catalogue is an index, not a copy of the full standard.
- [libjxl format overview](https://github.com/libjxl/libjxl/blob/main/doc/format_overview.md) — check box ordering, fragment concatenation, group sizes, TOC layout and restoration filters.
- `cjxl` 0.13.0, `-d 0 -e 1`, 6×4 RGB with and without `--container=1` — compare the wrapping of one small frame.
- `cjxl -d 0 -e 1`, 513×2 grayscale, rows filled with 5 and 6 — establish section boundaries for a one-column final group. The header test substitutes dummy bytes for the payload.
- `cjxl -d 0 -e 7`, 6×4 RGB with and without `--modular_predictor=6` — prepare predictor and small-palette probes. The source pixels are `(x+1, 40y, 255((x+y) mod 2))`.
- `cjxl --help -v -v -v -v` — identify the switches for gradient, RCT, palette and channel compaction experiments.
- `cjxl -d 0 -e 1 -P 5 -X 0 -Y 0 --modular_palette_colors=0` on flat and ramp grayscale inputs, and tiny RGB inputs with `-C 6` — distinguish palette transforms from the shared prefix/run model. The 256×3 RGB ramp confirmed that distance token 1 repeats the preceding value.
- `djxl --num_threads=1` on the hand-built 40-byte test stream — verify that a literal and a run in each of two groups, followed by a one-pixel group, reconstruct 513 zeros.

## Reconstruction

`decode` returns interleaved unscaled UInt16 words. The group scratch space
stores signed values for the gradient and west-west predictors and inverse
YCoCg-R. Entropy tables belong to the model, while each section has a new
reader and independent run history. Distance codes other than a repeat
of the last integer are outside this subset.

The Native comparison at 9d7b9f78e used the current DNG block API for
14 gradient main images (806,113,920 samples) and the current JPEG XL
reader's gray stream at the original 8-bit precision for 229 mask blocks
(194,469,376 samples including tile padding). All samples matched.
The main block bytes also matched the previously recorded libjxl
reference at codestream precision. The corpus stays outside the repository.

### Adaptive coding

A 4096-slot ANS table holds the symbol, its frequency and the inverse
rank within its bucket. This reverses the mapping used by our
[ANS writer](../jxl_encode/vardct_ans.mbt). The default weighted predictor
retains two rows of errors per plane. This subset handles a single leaf,
static channel choices or a tree of property 15 splits with weighted leaves.
Palettes can supply explicit RGB triples or compact individual channels
before YCoCg-R. Custom weights, delta or implicit palette entries,
squeeze and mixed per-pixel predictors return `Unsupported`.

Additional probes used `djxl` 0.13.0 with one thread and PGM/PPM output.

- Encoded controlled residuals and compared explicit weights with the default to check the fixed-point scale, rounding and signed-error clamp.
- Varied the row width from 1 to 64 to distinguish which errors are repeated in the first and last columns. Six further seeded patterns covered 65,299 pixels at residual amplitudes from 2 to 1,000.
- Decoded the hand-packed 48×1 gray test to verify inverse bucket ranks and three ANS refills, and the 7×8 gray test to check error-dependent histogram selection.
- Decoded the hand-packed 6×4 two-colour test to confirm the ordering of the RGB palette rows and the index plane.

### Pixel comparisons

The test set comes from the 507-file DNG inventory. Native, Wasm and
Wasm-GC each reproduced the same 952,427,136 words in 18 main images
(62 blocks) and 194,469,376 words in 12 mask IFDs (229 blocks). Four
iPhone images account for 48 adaptive blocks. The rest use gradient
prediction. No normalization to TIFF depth is applied. In particular,
a stored 1024 in a 16-bit stream with 10-bit TIFF metadata stays 1024.

Each comparison uses the compressed block as input and checks every
output word in stored order against the current reader at 9d7b9f78e.
The harness compares identical compressed inputs once per backend
(177 distinct byte strings), then checks all occurrences against the
size and hash records. Counts include repeated tiles and edge padding.
Run the synthetic tests from the repository root with
`moon test internal/jxl_modular --target all --release`.

## Resource bounds and invalid inputs

The decoder accepts at most 128 MiB of input and scans at most 65,536
boxes after the signature and file type. Fragment assembly is bounded by
the input size. Each dimension is at most 1,048,576. The output limit
is 160,000,000 samples across all channels (320,000,000 bytes).
One group uses up to 12 MiB for three 1024×1024 signed planes. Weighted
prediction needs 40 bytes per column of the current plane, including
palette planes. The shared model budget charges up to 1,048,576 slots
for entropy tables, alphabet widths, tree fields and palette entries
across all sections. Trees have at most 4,095 nodes and depth 32.
Reconstructed values must stay within ±131,071 before inverse transforms.

The directory must cover the frame exactly. Empty required sections
fail before allocating the sample array. On Linux x86-64 the release
Native probe peaked at 359,312 KiB including input for a 149,475,072-word
image. An over-limit 8000×6667 RGB header and a missing final group
with a matching byte count each stayed below 19 MiB.

Twelve small streams, every byte truncation, single-bit mutations and
8,500 seeded mixed mutations gave 30,517 inputs. Native, Wasm and Wasm-GC
each returned 3,774 images and 26,743 errors with no process traps.
This exercises bounded failure. A mutation can also encode a valid image.
