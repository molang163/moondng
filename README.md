# moondng

[简体中文](README.zh-CN.md) · [API](pkg.generated.mbti) · [DNG coverage](docs/dng-coverage.md) · [Validation](docs/verification.md) · [Benchmarks](docs/benchmarks.md) · [Reproduce the tests](tools/README.md) · [Changes](CHANGELOG.md)

[![CI](https://github.com/molang163/moondng/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/molang163/moondng/actions/workflows/ci.yml)

**Develop DNG photographs in pure MoonBit, including Bayer, X-Trans, monochrome and multichannel LinearRaw.** Inspect camera calibration, recover uncropped samples and export 8/16-bit PNG or PPM. The library, CLI and offline Wasm-GC darkroom share the same decoder and double-precision processing pipeline. No native codec is required.

**On `main`, unreleased** · Build from source for [additional sensors](docs/verification.md#单色与非拜耳阵列), [wide integers, floating point, Deflate and BigTIFF](docs/verification.md#浮点与分块存储), [JPEG XL](docs/verification.md#jpeg-xl-主图), [8-bit lossy JPEG LinearRaw](docs/verification.md#有损-jpeg-主图), [embedded profiles](docs/camera-profiles.md), [auxiliary images](docs/auxiliary-images.md) and [metadata recovery and compatibility checks](docs/metadata.md). Mooncakes 0.3.0 covers stages 1–3.

![Offline darkroom comparing two edits of an LG H815 DNG](docs/darkroom.jpg)

LG H815, [raw.pixls.us #1043](tools/samples.tsv), CC0. The split pins the original edit on the left and shows Malvar at −0.65 EV on the right. See a [same-exposure comparison of all three methods](docs/verification.md#去马赛克).

## Install the library

Install [moondng 0.3.0 from Mooncakes](https://mooncakes.io/docs/molang163/moondng@0.3.0) in the root of your MoonBit project.

```sh
moon add molang163/moondng@0.3.0
```

Then [import the package and develop a PNG](#library-example). That section also covers local development in a MoonBit workspace. The CLI, darkroom and test commands below run from the [source repository](https://github.com/molang163/moondng).

## Try a real DNG

Install [MoonBit](https://www.moonbitlang.com/download/) and run these commands from the repository root. This [Wasm example](examples/develop/main.mbt) uses the bundled [Sigma fp DNG](docs/sources.md) (CC0). No C compiler or Python is needed. The first run needs network access for the Mooncakes index and dependencies.

```sh
moon update
moon run examples/develop --target wasm --release -- examples/7280.dng _build/fp.png
```

Open `_build/fp.png` to see a bicycle and color chart under red light. The example develops the 1936 × 1090 Bayer image and applies the camera crop to produce a 1920 × 1080 PNG. Choose a new output name to run it again.

### Inspect a compressed DNG with the native CLI

The native build requires a C compiler. This example uses Python 3.9+ to download and verify a Canon file.

```sh
MOON_WORK=off moon build --release --target native
python3 tools/verify_raw.py --fetch-only --sample 2649 --cache ~/.cache/moondng
cli=_build/native/release/build/cmd/moondng/moondng.exe
photo=~/.cache/moondng/2649.dng
"$cli" info "$photo"
"$cli" check "$photo"
"$cli" extract "$photo" preview _build/preview.png
"$cli" raw "$photo" _build/sensor.raw
"$cli" develop "$photo" _build/photo.png --algorithm malvar
"$cli" develop "$photo" _build/linear.ppm --algorithm ahd --bits 16 --tone linear
MOON_WORK=off moon run examples/probe --target native --release -- "$photo"
```

The Canon EOS 5D Mark III file contains a 256 × 143 uncompressed thumbnail, a 1904 × 1064 JPEG preview and a 1920 × 1080 CFA image in 32 lossless JPEG tiles. `extract … preview` chooses the larger preview. Expect 4,147,200 bytes of uncropped RAW and a 1904 × 1064 color image after the default crop. Existing files are protected. Use a new output path for each run.

### What the TIFF readers return

On that same [Canon file](tools/samples.tsv#L11), [t-ujiie-g/tiff 0.1.1](https://mooncakes.io/docs/t-ujiie-g/tiff@0.1.1) (`read_tiff`, TIFF/BigTIFF directories and raster blocks) lists a 256 × 143 image. [moonimage 0.3.2](https://mooncakes.io/docs/moonbitstack/moonimage@0.3.2) (`tiff.decode`, general TIFF image decoding) returns that preview. moondng follows the SubIFD to the 1920 × 1080 Bayer image, decodes the lossless JPEG tiles and uses the camera's black levels, white balance and color calibration to develop the photo.

## Offline darkroom

```sh
python3 tools/build_demo.py
```

Open `_build/moondng.html` directly in a Wasm-GC browser. Drop a DNG or use the file picker. The engine runs inside a local worker. There is no server, network request or photo upload. To embed four complete CC0 camera files for an offline demonstration, run

```sh
python3 tools/verify_raw.py --fetch-only --cache ~/.cache/moondng \
  --sample 1043 --sample 5098 --sample 2671 --sample 5961
python3 tools/build_demo.py --sample-cache ~/.cache/moondng --gallery
```

Open `_build/moondng-gallery.html` and choose the mountain, lake, clouds or valley. Omit `--gallery` for `_build/moondng-example.html` with just #5098. The welcome thumbnails are only navigation. Opening a sample decodes its embedded DNG.

- Use **1–4** for the mosaic, demosaiced camera RGB, balanced camera RGB and final color. **Z** toggles 100%, use the wheel or pinch to zoom and drag to pan. Point at a pixel to inspect the nearest sample before corrections.
- **C** pins edit A. Change the method on B and drag the divider to compare edges. The histogram and elapsed times describe the current render. Select **取灰** and click a mid-gray area of B for white balance.
- Dragging uses an approximate linear-light preview up to 900 px on the long edge. Release to recompute the full image. Only the full render can be exported. Double-click a slider to reset it. Undo/redo up to 64 edits with Ctrl/Cmd+Z and Shift+Ctrl/Cmd+Z. Opening another photo clears that history.
- Press **J** to mark pure black and pure white in the displayed image, or toggle each warning below the histogram. In split view the histogram follows B. These display aids do not change the export or measure sensor saturation.
- Monochrome files offer **1** for sensor brightness and **4** for the final image. X-Trans uses green-guided color differences. For sites with multiple readings the selector switches between them, including in a pinned comparison. Best-quality size appears when the camera specifies an extra scale.
- For RGB LinearRaw, **1** and **2** show unbalanced camera RGB. The probe reads three codes, reconstructed from JPEG when the source is lossy. Toggle local brightness compensation at the final stage on images with a profile gain table.
- The Chinese UI saves 8/16-bit PNG and uncropped RAW. Linear PNG keeps linear codes with `gAMA = 1`. The canvas displays these with the sRGB curve. Some viewers lose precision in dark areas of a linear 16-bit file.
- On the final image, select a camera profile and toggle its look, tone curve and local color tables. SDR looks with a table or curve start enabled. A file with an embedded ICC transform offers that as a separate rendering choice. Profile edits participate in undo, comparison and full-size PNG export.

## CLI and library

`check` prints [a compatibility report](docs/metadata.md#compatibility--读取兼容性) and exits with status 1 on a discrepancy. Open **原片信息 → 读取兼容性** in the darkroom or use `@dng.inspect_dng(data).compatibility` in MoonBit. A missing camera identifier, for example, can be reported while still allowing sample export. Use `verify` for embedded digests.

`info` emits JSON, including the selected IFD, layout, levels, crop, corrections, profiles and first SOF3 scan when present. `raw` writes headerless little-endian samples in raster order, including masked margins. Each pixel contributes `samples_per_pixel` interleaved values even for separate planes. Typical Bayer, X-Trans and monochrome images have one value per site, RGB LinearRaw has three. The camera may already have interpolated or combined frames.

| `info` on `main` | `raw` and browser export | Bytes per sample |
| --- | --- | --- |
| `sample_format=1`, `bits=8…16` | `uint16` as in 0.3.0 | 2 |
| `sample_format=1`, `bits=17…32` | `uint32` | 4 |
| `sample_format=3`, `bits=16, 24, 32` | IEEE `float32` | 4 |

`raw … --linearized` applies only the DNG lookup table. A nonempty table produces `uint16`. With no table this is identical to `raw`. Both modes preserve black levels and omit correction opcodes.

For lossy JPEG (`Compression=34892`), `raw` exports the reconstructed codes (0–255) of each channel before the camera curves. Compression has already discarded information. `develop` applies required `OpcodeList2` curves after normalization and before white balance, even with `--lens off`.

| `develop` option | Effect |
| --- | --- |
| `--image N` | Develop the enhanced or reduced RAW at index N from [`info`](docs/auxiliary-images.md). Defaults to the main RAW. |
| `--mask N`, `--background` | Use a matching alpha or semantic mask. Output transparent PNG by default, or choose `black` or `white` for PNG or PPM. |
| `--stage` | `sensor`, `demosaic`, `balanced` or `srgb` (default) |
| `--algorithm` | `bilinear` (default), `malvar` (5 × 5) or `ahd` (adaptive variant) |
| `--temperature`, `--tint` | 1667–15000 K, −150 to +150. Omit for as-shot balance. |
| `--camera-profile` | Select the exact profile name or zero-based index from `info`. Defaults to the as-shot name when found, then profile 0. |
| `--profile` | `auto` combines up to three illuminants within that profile. `single` prefers daylight. |
| `--look` | Display output uses a [camera look](docs/camera-profiles.md) by default when the selected SDR profile has a look table or tone curve. Use `off` to skip it, or `on` to opt into a look with linear output, an HDR profile or standalone RGB tables. |
| `--icc` | `as-shot` or `current` uses the corresponding embedded input transform. Default `off` uses DNG calibration. |
| `--lens`, `--hue-sat` | Both default to `on`. `--lens off` skips only optional corrections. `sensor` shares the final trim but skips list 3 channel corrections. `--hue-sat off` disables profile hue/saturation maps. |
| `--profile-gain` | `on` (default) applies ProfileGainTableMap local brightness compensation in the final stage. Use `off` to compare. |
| `--highlights` | `on` estimates green in near-neutral clipped highlights in the final stage. Default `off`. |
| `--exposure`, `--brightness`, `--saturation` | −16 to +16 EV, −1 to +1 midtones, 0 to 2 chroma. Defaults 0, 0, 1. |
| `--tone`, `--bits` | `natural` (default), `clip`, `linear`. 8 (default) or 16 bits per RGB channel. |
| `--sample N` | Choose a zero-based CFA reading (default 0). RAW export keeps all readings. |
| `--best-quality` | Multiply both default scale factors by the file's BestQualityScale before rotation. |
| `--orientation` | Override the file's orientation with TIFF 1–8. Unknown (9) displays in stored order like 1. For the upside-down Nexus 5X sample #1110, use 3 to rotate 180°. |

The extension selects PNG, binary PPM or floating-point PFM. Use `--tone linear --bits 16` for normalized integer output. PFM uses linear float32 and retains negative and above-white output values. Omit `--bits` for PFM. On RGB LinearRaw, `sensor` and `demosaic` both expose level-corrected camera RGB. Malvar, AHD and green highlight recovery require Bayer input. All stages include crop and orientation.

### Library example

For a local dependency, place this checkout beside your project and run `moon work init moondng myproject` from their parent for a new [workspace](https://docs.moonbitlang.com/en/latest/toolchain/moon/workspace.html). Add `"molang163/moondng@0.3.0"` to the `import` block in your `moon.mod`. The workspace resolves moondng locally. Moon needs `suica/jxl@0.1.1` from the registry or its cache.

```moonbit
// moon.pkg
import {
  "molang163/moondng" @dng,
}
```

```moonbit
// In a .mbt file in the same library package
pub fn to_png(data : Bytes) -> Bytes raise @dng.DngError {
  let raw = @dng.decode(data)
  raw.develop(bits=16, exposure=-0.5).png()
}
```

`inspect_dng` validates layout and initial scan headers without allocating the mosaic. `decode` reads every sample. On `main` use `raw.value_at(x, y, plane=0)` for uncropped coordinates (`None` outside the image) or `raw.data[i]` for a `Double`. The underlying `SampleData` variants are `U16`, `U32` and `F32`. The 0.3.0 accessors `raw.samples` and `raw.sample_at` still work for `U16`. Wider integers and floats return an empty legacy array and `None` to avoid narrowing. `linearize` produces the active mosaic for Bayer only. Use `raw.sensor_plane(sample=0)` for any CFA. `meta.black_at(x, y, sample=0)` starts at the active area. For `meta.color_at`, first translate stored coordinates through `raw.mosaic_site(x, y)` to account for trims before demosaicing. It returns `None` for a discarded site or when an early warp prevents an exact match. Use `meta.display_size(best_quality=true)` for the size of `raw.develop(best_quality=true)`. `color_transform` exposes the gains, matrix and interpolation weight. `develop(preview_edge=900)` returns an optional `EditPreview` for interactive edits. See the [sensor probe](examples/probe/main.mbt) and [JS/Wasm adapter](web/engine.mjs).

## Scope

**The goal is full compatibility with [Adobe DNG 1.7.1.0](https://helpx.adobe.com/camera-raw/desktop/dng-and-file-formats/digital-negative.html).** The published 0.3.0 library covers stages 1–3. It cannot yet decode a lossy JPEG or JPEG XL main image. The [coverage table](docs/dng-coverage.md) documents how the source handles each tag, opcode and compatibility rule. Some combinations have only synthetic tests. See [JPEG XL limits](docs/jpeg-xl-limits.md), including a truncated stream that can escape detection.

| Stage | Status | Scope |
| --- | --- | --- |
| 1 | Completed · [0.1.0](https://mooncakes.io/docs/molang163/moondng@0.1.0) | Uncompressed Bayer in 16-bit containers |
| 2 | Completed · [0.2.0](https://github.com/molang163/moondng/pull/12) (no separate registry release) | Uncompressed 8–16-bit and lossless JPEG Bayer, including tiles |
| 3 | Completed · [0.3.0](https://mooncakes.io/docs/molang163/moondng@0.3.0) | Interleaved integer LinearRaw with red, green and blue samples at every pixel |
| 4 | On `main`, unreleased | Lossy JPEG (`34892`), lossless and lossy JPEG XL (`52546`) and row/column interleaving |
| 5 | On `main`, unreleased | [Storage and numeric formats](https://github.com/molang163/moondng/issues/31), [sensor layouts](https://github.com/molang163/moondng/issues/33), [opcodes](https://github.com/molang163/moondng/issues/35), [profiles](https://github.com/molang163/moondng/issues/37), [auxiliary images](https://github.com/molang163/moondng/issues/39), [metadata](https://github.com/molang163/moondng/issues/41) and [version and required-tag checks](https://github.com/molang163/moondng/issues/43) |

Native CR3, NEF and ARW files are separate formats and fall outside the DNG project.

### Additional support on main

- [Inspect metadata, recover embedded files and verify digests](docs/metadata.md). Try `tags`, `tag`, `original` and `verify`. The darkroom can also extract attachments and verify the current file locally. Review JSON and attachments for location and equipment IDs before sharing.
- Rendering follows `DefaultUserCrop` before orientation. `info` reports exposure, lens, noise models, masked rectangles, image statistics and sequence order. Sensor exports retain the full frame.

- Select [embedded camera profiles](docs/camera-profiles.md) without decoding the sensor again. Try the three calibrations in Pixel 8 Pro #7751 or the three separate profiles in Lumia 930 #2916. Includes custom illuminants, profile gain v2, HDR profile math, masked color tables and selected ICC v2/v4 transforms. [Tested scope](docs/verification.md#相机配置与颜色)
- Process the [14 DNG opcodes](docs/dng-coverage.md#7--opcode-processing--校正指令) in file order. This includes tangential and fisheye warps, repeated Bayer repairs, trims, curves and per-row or per-column adjustments. `info` and `Metadata.opcode_lists` show the default and required-only choices. `RawImage::sensor_bounds` reports the surviving sensor region. RAW exports retain the original dimensions.
- On #2644 (X100S), default rendering now corrects the optional list 2 vignetting. `--lens off` retains the previous result. #1955 (GR II) requires the correction in list 1 even with `--lens off`.
- Monochrome LinearRaw preserves the same value in all three output channels. CFA uses the file’s filter pattern, including X-Trans, layouts 1–9 and 2–7 distinct filter colors. Limits are 64 × 64 sites per period and 16 readings per site. LinearRaw accepts 1–16 channels, subject to codec limits. The diagnostic RGB views show up to three camera channels. The final color transform uses all of them, with forward matrices, explicit reduction or least squares.
- Black repeats can have up to 1,000,000 entries across all readings. Per-row and per-column deltas participate in both subtraction and the per-plane white range. Fractional crop, DefaultScale and optional BestQualityScale are applied before orientation. [Camera evidence and synthetic coverage](docs/verification.md#单色与非拜耳阵列).

- Classic TIFF and BigTIFF support both byte orders. For BigTIFF above 512 MiB the CLI uses random reads. `inspect_dng_at` and `decode_at` take an `Int64` size and an asynchronous `(offset, length)` reader. The cumulative read budget is 512 MiB and the browser file limit is 256 MiB. When the directory address exceeds signed 32 bits, `meta.ifd_offset` is −1 and `meta.ifd_offset64` contains the original address.
- Uncompressed 8–32-bit unsigned or 16/24/32-bit floating-point data. Deflate supports 32-bit unsigned and floating samples, with predictors 1, 2, 3 and 34892–34895 as applicable. Interleaved and separate planes, strips, tiles and `SubTileBlockSize` are supported. The engine restores the block order before undoing whole-image row and column interleaving.
- `@dng.decode`, the CLI and the offline darkroom support [JPEG XL](jpeg_xl.mbt) in 8–16-bit integer and selected binary16 Bayer and RGB LinearRaw strips and tiles. The pure MoonBit dependency [suica/jxl 0.1.1](https://mooncakes.io/docs/suica/jxl@0.1.1) is used under MIT. [Source and notices](docs/sources.md#jpeg-xl). A first source build needs access to Mooncakes or a populated cache.
- `raw` exports decoded codes before linearization. `info` reports TIFF `bits`, stream `jxl_bits` and any distance, effort or decode-speed tags. A missing distance leaves the compression mode unknown. Some cameras store narrower codes in a 16-bit stream. moondng checks the range without rescaling. This also rejects lossy highlights above the declared range.
- Integer JPEG XL accepts one complete still in a bare stream or container, including low-frequency and patch references. Non-XYB ICC data keeps its codes. Animation, extra channels, embedded previews, rotated streams, XYB with ICC and single-row Gabor filtering across multiple samples are rejected. Half precision has [additional limits and test cases](docs/jpeg-xl-limits.md).
- `info` reports `predictor`, `planar_configuration`, block dimensions, interleave factors and `big_tiff`. Uncompressed and Deflate predictor 1 use TIFF byte order for FP24, matching HDRMerge and the Adobe reader. Packed unsigned 24-bit codes use high bits first.
- Use [`extract`](docs/auxiliary-images.md) for primary and alternative previews, reduced RAW, enhanced images, depth, transparency and semantic masks. `develop --image` edits another RAW layer. `--mask` exports transparent PNG or composites over black or white. The offline darkroom exposes the same layer and mask choices.
- The [JPEG decoder](jpeg_dct.mbt) accepts shared TIFF tables and in-stream tables. 8-bit LinearRaw under 34892 supports sequential, progressive, arithmetic and hierarchical JPEG. Under compression 7, 8-bit gray and YCbCr previews use baseline JPEG and high-precision YCbCr uses lossless SOF3. [Photographs and synthetic tests](docs/verification.md#附加图像)

### What 0.3.0 reads today

- Classic TIFF in either byte order, IFD chains and SubIFDs, strips and tiles. Single-sample rectangular RGGB/GRBG/GBRG/BGGR Bayer and interleaved three-channel LinearRaw. Uncompressed 8–16 bits or lossless Huffman JPEG SOF3, 1–4 components with unit sampling, predictors 1–7 and whole-row restart intervals. [Real files and synthetic cases](docs/verification.md) are reported separately.
- Linearization tables, up to 2 × 2 black levels, per-channel white levels, active area, default crop and all eight orientations. Selected DNG bad-pixel, gain, vignetting and radial warp opcodes. As-shot neutral or xy, dual illuminants, calibration signatures, forward matrices, Bradford adaptation and SDR hue/saturation maps.
- Other unsupported features include planar or floating-point LinearRaw, non-unit scaling or interleaving, black level deltas, tangential warp or full DNG color look pipeline. Unsupported required operations fail. Unknown optional operations can be skipped. Camera JPEGs can use different tone and color choices.
- Up to 100 million sites, 100,000 pixels per axis, 64 directories and 4096 entries per directory. CLI inputs up to 512 MiB, browser inputs up to 256 MiB. Full-size sample, mosaic and output buffers can exhaust memory on smaller devices.

## Verification

The [camera list](docs/cameras.md) covers 25 brands and 69 model names, including DNGs made with third-party software. On 90 of 91 distinct CC0 files, the native CLI read the metadata and developed a full-size color or grayscale photo. Blackmagic #7317 was rejected as expected.

[Run the checks](tools/README.md) or inspect [the evidence and limits](docs/verification.md). Across the 53 Bayer and seven RGB LinearRaw CC0 files tested for 0.3.0, **1,088,138,822 stored samples matched LibRaw**. Ten also have a separately checked linearization table. Rendering is compared to independent NumPy calculations. [The first version](https://github.com/molang163/moondng/tree/e8938f9d4c47e62015af42ca24648100437f16e6) remains available for comparison.

Three monochrome files and one X100S X-Trans image add **84,943,104 stored samples**, all equal to LibRaw. Staggered grids and four-color transforms have synthetic tests. The Ricoh GR II adds **16,268,800** matching samples. [Opcode checks](docs/verification.md#校正指令与坐标) compare both real and synthetic images against independent calculations.

On `main`, two more files (#1033 and #1023) add **97,718,400 decoded RGB values**. The maximum absolute error was 0 against libjpeg-turbo at 8 bits and 0 against LibRaw 0.22.3 after applying the files’ curves in its 16-bit unpack domain. #7317 still fails explicitly because its 12-bit CFA uses DCT under compression 7.

Four CC0 JPEG XL main images and the enhanced image of #7023 were compared with `djxl`. All **221,817,600** Samsung values matched. The iPhone and Canon comparisons differed by at most one 16-bit code. [Measurements and synthetic cases](docs/verification.md#jpeg-xl-主图) · [Time and memory](docs/benchmarks.md#jpeg-xl-on-main-unreleased).

Six CC0 [HDRMerge DNGs](docs/verification.md#浮点与分块存储) contain **140,304,000 floating-point samples**. The binary32 exports matched LibRaw 0.22.3 and tifffile/imagecodecs bit for bit. These are six encodings of one scene. The sparse 8.6 GB BigTIFF, separate planes and half-precision JPEG XL cases are repacked or synthetic tests.

The [91-file survey](docs/verification.md#附加图像) compared 118 auxiliary images. All values matched for 114 images. Four JPEG XL layers differed by at most one code. Depth and transparency tests use synthetic files. [Compatibility checks](docs/verification.md#读取兼容性) reported 11 issues in ten of the 90 readable headers. The LG Nexus 5X (#1110) stores an unknown orientation (9). We report it, keep the stored order and match all **12,354,240** samples against LibRaw. Only #7317 failed header inspection.

## License

[Apache-2.0](LICENSE) · [NOTICE](NOTICE) · [Technical references and fixture licenses](docs/sources.md)

**This product includes DNG technology under license by Adobe.**
