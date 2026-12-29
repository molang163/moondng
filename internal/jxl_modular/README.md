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
