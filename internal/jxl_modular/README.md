# JPEG XL Modular and VarDCT for DNG

This document describes the lossless path. See [frame rendering](VARDCT.md)
for VarDCT, filtered Modular images, animation, numerical checks and
cases that still go to the general decoder.

An independent MoonBit reader for the non-XYB, single-frame Modular streams
found in DNG blocks. The DNG reader tries this implementation first.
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

## Standalone lossless module

The reader and the lossless encoder can share a single MoonBit package.
From the moondng root, set `dst` to the encoder package directory
(containing `encode.mbt`, `group.mbt`, `prefix.mbt` and `stream.mbt`).
Copy only the following sources and tests. They need the same
`moonbitlang/core/buffer` import as the encoder.

```bash
cp internal/jxl_modular/{adaptive_wbtest,ans,container,decode,distance,entropy,header,huffman,limits_wbtest,prediction,reader,squeeze,transform,tree,weighted}.mbt "${dst:?}/"
(cd "$dst" && moon info --frozen && moon test --release --target all --frozen -j 1)
```

In a separate application importing the combined package as `@jxl`:

```mbt
fn main {
  let rgb : FixedArray[UInt16] = [0, 128, 4095, 7, 3600, 1024]
  let data = @jxl.encode(rgb, width=2, height=1, channels=3, bits=12)
  let header = @jxl.read_header(data)
  let image = @jxl.decode(data)
  assert_eq(image.header, header)
  for i, value in rgb {
    assert_eq(image.samples[i], value)
  }
  println("decoded \{image.samples.length()} samples")
}
```

The encoder accepts interleaved, right-aligned integer samples, gray or
RGB, at 8–16 bits. The reader returns those codes in stored row order.
For binary16 input it returns the original bit patterns. It performs no
orientation or color conversion. To reuse storage, pass a
`FixedArray[UInt16]` of exactly `width * height * channels` elements to
`decode_into`. The return value is the header. A custom `Output` must
support indexed writes in group order. Discard partial output on error.
The standalone module has no fallback for unsupported features. In
particular it excludes the `var*.mbt` renderer and the TIFF adapter.

The standalone package read eight bare and boxed `cjxl` gray and RGB
examples on Native, Wasm, Wasm GC and JS. All 9,448 input samples
matched on each target. The four builds encoded identical bytes at
each depth from 8 through 16. Reading the 18 outputs with `djxl` at
the original precision recovered all 37,008 samples. A Native test
also round-tripped a 16,000×10,000 gray raster of random 16-bit
samples in a 335,781,546-byte stream.

## DNG integration

The TIFF reader checks the header and frame bounds in `check_jxl`
when parsing a file and again for externally supplied blocks.
Whole-image decoding, public block decoding, row reads, masks and
previews share the pixel path in [jpeg_xl.mbt](../../jpeg_xl.mbt).
It unwraps the container once per decode and passes the codestream to
`decode_into`, with storage supplied by the caller. This avoids a second
full tile, including on JavaScript, which stores samples as byte pairs.
Binary16 words are expanded to binary32 on write. A narrower integer
stream is expanded only for 16-bit TIFF output.

`Unsupported` lets the caller try the frame renderer and then the
general reader. Retry from the start and overwrite the entire destination.
The DNG reader also retries blocks that exhaust the direct reader's
cumulative model budget. The standalone `decode` API owns its allocation
and enforces its limits directly. Invalid data and truncated sections
stop pixel decoding. None of the readers applies the codestream
orientation to TIFF samples.

The DNG header check used 1,271 block occurrences across 66 IFDs.
All 62 Modular main blocks and 229 mask blocks matched their stored tile or
strip size, channel count, depth and group count. The Modular path
reported `Unsupported` for all 980 VarDCT blocks before handing them
to the VarDCT path.

## Reconstruction

The fast path handles regular gradient and weighted prediction.
The general tree walker supports predictors 0–13, custom weights,
previous-channel properties, and inverse RCT, palette and squeeze
transforms. A group can use its own transform chain. A global delta
palette uses neighbours across group boundaries, so its index planes
are assembled before expansion. For squeeze, small leading bands
belong to the global section. The remaining bands are assembled by
resolution, then joined in reverse transform order. At odd edges, only
bands that intersect the group get local channel numbers. This matters
when a prediction tree selects different residuals by channel. A group
with no intersecting bands has no header.

Two details of the [ISO/IEC 18181-1 preview](VARDCT.md#sources) were
checked against generated streams with known residuals and `djxl` 0.13.0.

- For property 1 the first full-resolution group uses stream number
  `1 + 3 × LF group count + 17`. At widths 257 and 2049 with 256-pixel
  groups, a two-leaf tree switching at 21 and 24 respectively produces
  zeroes in the first group and ones in all subsequent groups. Passes
  advance by the full group count. Counting TOC entries instead selects
  the wrong leaf.
- H.6.4 implicit palette entries were checked with negative indices
  down to −143 and with all 14 predictors. The measured positive-sign
  triplets at indices 20, 28, 31 and 52 are (−45, −45, −24),
  (−45, −24, 24), (0, 0, −64) and (96, 96, 0). The opposite-sign
  entries negate these values.

## Reference and probe log

- [JPEG XL work plan](https://jpeg.org/jpegxl/workplan.html) and [ISO catalogue](https://www.iso.org/standard/85066.html) — identify the codestream and container parts. The catalogue is an index, not a copy of the full standard.
- [libjxl format overview](https://github.com/libjxl/libjxl/blob/main/doc/format_overview.md) — check box ordering, fragment concatenation, group sizes, TOC layout and restoration filters.
- `cjxl` 0.13.0, `-d 0 -e 1`, 6×4 RGB with and without `--container=1` — compare the wrapping of one small frame.
- `cjxl -d 0 -e 1`, 513×2 grayscale, rows filled with 5 and 6 — establish section boundaries for a one-column final group. The header test substitutes dummy bytes for the payload.
- `cjxl -d 0 -e 7`, 6×4 RGB with and without `--modular_predictor=6` — prepare predictor and small-palette probes. The source pixels are `(x+1, 40y, 255((x+y) mod 2))`.
- `cjxl --help -v -v -v -v` — identify the switches for gradient, RCT, palette and channel compaction experiments.
- `cjxl -d 0 -e 1 -P 5 -X 0 -Y 0 --modular_palette_colors=0` on flat and ramp grayscale inputs, and tiny RGB inputs with `-C 6` — distinguish palette transforms from the shared prefix/run model. The 256×3 RGB ramp confirmed that distance token 1 repeats the preceding value.
- `djxl --num_threads=1` on the hand-built 40-byte test stream — verify that a literal and a run in each of two groups, followed by a one-pixel group, reconstruct 513 zeros.

## Early decoder measurements

### Prefix coding at `fa93328`

`decode` returns interleaved unscaled UInt16 words. The group scratch space
stores signed values for the gradient and west-west predictors and inverse
YCoCg-R. Entropy tables belong to the model, while each section has a new
reader and independent run history. At `fa93328`, a run could repeat only
the last integer. The current [distance decoder](distance.mbt) also
copies runs from earlier positions.

The Native comparison at 9d7b9f78e used the current DNG block API for
14 gradient main images (806,113,920 samples) and the current JPEG XL
reader's gray stream at the original 8-bit precision for 229 mask blocks
(194,469,376 samples including tile padding). All samples matched.
The main block bytes also matched the previously recorded libjxl
reference at codestream precision. The corpus stays outside the repository.

### Adaptive coding at `f6aceb8`

A 4096-slot ANS table holds the symbol, its frequency and the inverse
rank within its bucket. This reverses the mapping used by our
[ANS writer](../jxl_encode/vardct_ans.mbt). The default weighted predictor
retains two rows of errors per plane. That revision handled a single leaf,
static channel choices or a tree of property 15 splits with weighted leaves.
Palettes could supply explicit RGB triples or compact individual channels
before YCoCg-R. Custom weights, delta or implicit palette entries,
squeeze and mixed per-pixel predictors returned `Unsupported` in those
tests. See [Reconstruction](#reconstruction) for current support.

Additional probes used `djxl` 0.13.0 with one thread and PGM/PPM output.

- Encoded controlled residuals and compared explicit weights with the default to check the fixed-point scale, rounding and signed-error clamp.
- Varied the row width from 1 to 64 to distinguish which errors are repeated in the first and last columns. Six further seeded patterns covered 65,299 pixels at residual amplitudes from 2 to 1,000. Native, Wasm and Wasm-GC each matched all 66,211 pixels across these eleven streams.
- Decoded the hand-packed 48×1 gray test to verify inverse bucket ranks and three ANS refills, and the 7×8 gray test to check error-dependent histogram selection.
- Decoded the hand-packed 6×4 two-colour test to confirm the ordering of the RGB palette rows and the index plane.
- Checked a 10×3 gray ramp with a 16-bit extension and a repeat crossing row boundaries. A longer run in one mutation caused `djxl` to reject that stream. The end-of-stream checks below separate run length from erroneous padding.
- Repacked the 7×8 prediction test with HybridUint parameters 4/2/0 and two histograms to verify that the ANS state and the reconstructed values did not change.
- Varied the two histograms on two more 7×8 streams with positive and mixed-sign corrections to check the order of the ANS refill and following literal bits.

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

The standalone reader accepts up to 640 MiB for a complete file. It
reads a bare stream or a single `jxlc` box in place. It bounds both
the concatenated `jxlp` payload and each bit-addressed section at
128 MiB. The direct DNG path still passes streams above 128 MiB to
the general reader. The container scan visits at most 65,536 boxes
after the signature, counting the file type. Each dimension is at
most 1,048,576 on read or 262,144 on write. The output limit is
160,000,000 samples across all channels (320,000,000 bytes).
One group uses up to 12 MiB for three 1024×1024 signed planes. A global
delta palette also uses a full signed index raster. Grouped squeeze
limits the reconstructed planes to 40 million samples before allocating
band storage. Weighted prediction needs 40 bytes per column of the
current plane plus a 20-byte
edge record, including for palette planes. The decoder shares 1,024
precomputed integer weights. A compact error tree can cache up to 2,048
histogram references per model. The shared model budget charges up to
1,048,576 slots for entropy tables, alphabet widths, tree fields and palette entries
across all sections. Each local ANS histogram uses its own 4,096-slot
table while decoding a group, including histograms for the prediction
tree and context maps. Once the group is complete, the next group can
refill those tables. A single local pixel histogram can also reuse a
prefix table of the same width. Only new allocations count against the
budget. Global tables stay separate. Prediction trees have at most
8,191 nodes (including leaves) and at most 36 splits along any path.
Tests of 392 ordinary `cjxl` Modular encodes with dimensions from
19×18 to 2048×1536 included 34 RGB images with depths from 33 to 36.
These can now use the independent reader. The node and model budgets
apply regardless of depth.
Reconstructed values must stay within ±131,071 before inverse transforms.

The directory must cover the frame exactly. Empty required sections
fail before allocating the sample array. On Linux x86-64 the release
Native probe peaked at 357,596 KiB for 8152×6112 RGB and 388,044 KiB
for 8160×6120 RGB, including the input in both cases.
An over-limit 8000×6667 RGB header and a missing final group
with a matching byte count each stayed below 19 MiB.

Twelve small streams, every byte truncation, single-bit mutations and
8,500 seeded mixed mutations gave 30,517 inputs. Native, Wasm and Wasm-GC
each returned 3,774 images and 26,743 errors with no process traps.
Two further streams exercised the fast gradient and adaptive paths.
Truncating the payload together with the directory length, replacing
each payload byte with every other value and mixing seeded mutations
gave another 13,266 inputs including the two originals. Each target
returned 587 images and 12,679 errors.
This exercises bounded failure. A mutation can also encode a valid image.

### Which inputs still need fallback?

The 43,783 inputs above give 43,391 distinct combinations of payload
and TIFF parameters. The [fallback experiment](VARDCT.md#extended-modular-and-frame-coverage-before-the-january-changes)
identified 1,826 cases readable only with the general reader. All were
mutations of 13 of the 14 Modular test streams. The 14 originals decoded
directly. None of these counts represents a camera model or a DNG file.

The table groups the 1,826 cases by the first condition encountered.
The last three columns compare `45be882af` with `djxl` 0.13.0 at codestream
precision (`--bits_per_sample=0 --num_threads=1`).

| First condition | Cases | Identical | Different | djxl rejected |
|---|---:|---:|---:|---:|
| Nonzero bits up to the next byte | 1,142 | 1,120 | 17 | 5 |
| Nonzero bytes after alignment | 229 | 214 | 12 | 3 |
| Last copy extends past the requested symbols | 310 | 304 | 5 | 1 |
| Copy before the first literal | 2 | 2 | 0 | 0 |
| Palette with zero stored colours | 2 | 1 | 1 | 0 |
| Hybrid integer exceeds the reader's range | 87 | 87 | 0 | 0 |
| Prediction exceeds ±131,071 | 51 | 51 | 0 | 0 |
| Adaptive prediction exceeds ±131,071 | 1 | 1 | 0 | 0 |
| Wrong final ANS state with LZ77 | 2 | 0 | 0 | 2 |

ISO/IEC 18181-1 C.1 and C.3.3 allow the history to start with zeroes
and a copy to end with repetitions left. H.6.4 allows all palette
entries to be implicit. These features can occur in a single DNG tile.
The [tests](decode_wbtest.mbt) exercise all three, along with truncation
and a nonzero section tail. The independent reader now matches both
references for 54 of the 310 copies. The other 256 have nonzero tails,
as do both initial copies and both palettes. In four further cases
rejected by `45be882af` the last group starts with a zero copy. The four
513×1 images now match `djxl` sample for sample. The DNG path retains
all 8,446 prior successes byte for byte.

The 1,772 remaining fallbacks first hit a nonzero section tail
(1,631), a wide hybrid integer (87), a prediction limit (52) or a
bad ANS state (2). A diagnostic build with a higher prediction bound
revealed 34 more nonzero tails and one more wide integer. The strict
reader keeps the section, ANS and arithmetic checks. Removing the
general reader would still break compatibility with earlier releases.

## Single-threaded comparison

The gradient path keeps a bit window across pixels. It checks the first
1,024 entries of the prefix table and falls back to the full reader for
codes longer than ten bits, runs or large literals. The adaptive path
looks up a histogram from the signed prediction error when the tree fits
a small table. It reads the ANS refill and the integer extension from
one word. Both paths check the number of consumed bits at each row end.

Native release build, MoonBit 1.0.0-rc3+59b6157b9, Linux x86-64,
Ryzen 7 6800H, one thread pinned to CPU 14. The two readers run in the
same executable. Read the DNG header and copy its compressed blocks
before starting the timer. Compare the time to return all sample arrays
from `RawImage::decode_block` at 9d7b9f78e and from `decode` here.
For the mask batch use the current reader's single-channel float stream,
then round to the original eight bits outside the timer. Check every
sample against the first reference output after each run.

Discard one warm-up per reader, then alternate which reader goes first
for four timed pairs. Sum the per-image medians for main images. Time
the 229 mask blocks together, including repeats. Times exclude file I/O,
block extraction, comparison, DNG assembly and development.

| Input | Sample count | Current (ms) | Modular (ms) | Speedup |
| --- | ---: | ---: | ---: | ---: |
| 14 gradient images | 806,113,920 | 10,557.5 | 8,553.5 | 1.23× |
| 4 adaptive images | 146,313,216 | 9,378.5 | 5,565.0 | 1.69× |
| All 18 main images | 952,427,136 | 19,936.0 | 14,118.5 | 1.41× |
| 12 masks | 194,469,376 | 4,774.5 | 846.5 | 5.64× |
| Main images and masks | 1,146,896,512 | 24,710.5 | 14,965.0 | 1.65× |

On this shared machine all 18 main-image medians decreased. The smallest
reduction was 5.1% (512.5 to 486.5 ms). The largest single-block RGB input
by sample count, 149,817,600 words, took 1,411.5 ms compared with 1,697.5 ms.
These figures describe Native block decoding only. Wasm and Wasm-GC were
checked for sample equality.

## Integration measurements at 6108985

Against `45be882af`, all 30 photographs matched for Native CLI `info`,
`raw` and default `develop`. Six truncated copies failed without output
with both the CLI and `djxl`. The same photographs plus 1,244 DNGs
and 831 JXL files contained 16,317 distinct compressed payloads.
Each different combination of payload, stored dimensions, precision,
channel count, sample format and dithering was decoded independently
through the TIFF block path on Native. Of 16,393 combinations, 64 failed
on both builds and the others matched byte for byte across 2,776,866,213
samples (little-endian UInt16 or Float32). Whole-file CLI coverage
and the block corpus overlap.

Of 43,783 mutations and controls, 35,267 failed and 8,516 decoded on
each build, with the same acceptance and output for each input. At
that revision the general reader handled non-canonical section padding, partial
runs, wide residuals and mixed ANS/LZ77 pixel streams. This preserves
the existing reader's tolerance, including two damaged mixed streams
that `djxl` rejects. This comparison describes compatibility. It makes no conformance
claim for every accepted file.

Each release build decoded three independent Modular blocks (4000×3000
RGB, 1008×1008 RGB and a mask) and one 1008×1008 VarDCT control on CPU 14.
The two runs per build alternated baseline first and baseline last.
Each process warmed up once and timed two decodes from memory, including
TIFF validation and sample conversion. The table sums per-block medians
of four observations in milliseconds. Both runs were checked against
the Native baseline output hash. Peak RSS in MiB is the largest Linux
process high-water mark in each set, including runtime, retained output
and serialization. It does not isolate the decoder's own allocations.

| Backend | Modular, before → after | VarDCT control | Peak RSS |
| --- | ---: | ---: | ---: |
| Native | 470.0 → 308.5 | 32.0 → 33.0 | 255.5 → 255.7 |
| Wasm | 907.5 → 472.5 | 70.5 → 69.0 | 416.1 → 415.4 |
| Wasm-GC | 1174.4 → 706.6 | 82.1 → 85.5 | 622.0 → 590.2 |
| JavaScript | 8330.7 → 2860.2 | 453.2 → 472.8 | 494.2 → 447.7 |

With the general decoder still linked, the compacted studio engines
grew from 1,845,798 to 1,883,877 bytes (Wasm) and from 1,707,970 to
1,740,504 bytes (Wasm-GC). With gzip level 9 the same files grew from
630,687 to 644,233 bytes and from 600,611 to 609,925 bytes respectively.
These sizes exclude the page and test drivers.
