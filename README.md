# moondng

[简体中文](README.zh-CN.md) · [Library](#library-example) · [CLI](#cli-and-library) · [Offline darkroom](#offline-darkroom) · [Camera list](docs/cameras.md) · [How it works · 中文](docs/implementation.md) · [Changes](CHANGELOG.md)

[![CI](https://github.com/molang163/moondng/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/molang163/moondng/actions/workflows/ci.yml)

**Develop camera DNGs in pure MoonBit.** Read uncropped sensor samples, inspect calibration or make an 8/16-bit PNG, PPM or floating-point PFM. The library, CLI and browser darkroom share one decoder for Bayer, X-Trans, monochrome and multichannel LinearRaw. No native codec is required.

## Try a real DNG

Install [MoonBit](https://www.moonbitlang.com/download/) and Git. This [Wasm example](examples/develop/main.mbt) needs network access on first use. It runs without a C compiler or Python.

```sh
git clone https://github.com/molang163/moondng.git
cd moondng
moon update
moon run examples/develop --target wasm --release -- examples/7280.dng _build/fp.png
```

Open `_build/fp.png` to see a bicycle and color chart under red light. The [bundled Sigma fp file](docs/sources.md) is CC0. moondng reads the 1936 × 1090 Bayer image and applies the camera crop to produce a 1920 × 1080 PNG. Pick a fresh output name to run it again.

[Read camera settings, make a thumbnail or process a scene one row at a time](examples/README.md). Each example takes one command.

## Install the library

In your own MoonBit project, install [moondng 0.4.0](https://mooncakes.io/docs/molang163/moondng@0.4.0) and follow the [complete example](#library-example).

```sh
moon update
moon add molang163/moondng@0.4.0
```

![Offline darkroom comparing two edits of an LG H815 DNG](docs/darkroom.jpg)

LG H815, [raw.pixls.us #1043](tools/samples.tsv), CC0. The split pins the original edit on the left and shows Malvar at −0.65 EV on the right. See a [same-exposure comparison of all three methods](docs/verification.md#去马赛克).

## Inspect a compressed DNG with the native CLI

Run from the moondng repository root. Native builds require a C compiler. This example uses Python 3.9+ to download and verify a Canon file.

**macOS and Linux (zsh or Bash)**

```sh
moon build --release --target native
python3 tools/verify_raw.py --fetch-only --sample 2649 --cache ~/.cache/moondng
cli=_build/native/release/build/cmd/moondng/moondng.exe
photo=~/.cache/moondng/2649.dng
"$cli" info "$photo"
"$cli" check "$photo"
"$cli" extract "$photo" preview _build/preview.png
"$cli" raw "$photo" _build/sensor.raw
"$cli" develop "$photo" _build/photo.png --algorithm malvar
"$cli" develop "$photo" _build/linear.ppm --algorithm ahd --bits 16 --tone linear
moon run examples/probe --target native --release -- "$photo"
```

**Windows (PowerShell)**

```powershell
moon build --release --target native
$cache = Join-Path $HOME '.cache/moondng'
python tools/verify_raw.py --fetch-only --sample 2649 --cache $cache
$cli = './_build/native/release/build/cmd/moondng/moondng.exe'
$photo = Join-Path $cache '2649.dng'
& $cli info $photo
& $cli check $photo
& $cli extract $photo preview _build/preview.png
& $cli raw $photo _build/sensor.raw
& $cli develop $photo _build/photo.png --algorithm malvar
& $cli develop $photo _build/linear.ppm --algorithm ahd --bits 16 --tone linear
moon run examples/probe --target native --release -- $photo
```

The Canon EOS 5D Mark III file contains a 256 × 143 uncompressed thumbnail, a 1904 × 1064 JPEG preview and a 1920 × 1080 CFA image in 32 lossless JPEG tiles. `extract … preview` chooses the larger preview. Expect 4,147,200 bytes of uncropped RAW and a 1904 × 1064 color image after the default crop. Existing files are protected. Use a new output path for each run.

### What the TIFF readers return

On [Canon #2649](tools/samples.tsv#L11), `t-ujiie-g/tiff`, `moonbitstack/moonimage` and `mizchi/image` returned the 256 × 143 thumbnail. `riantr/moonbit_image` stopped at an unsupported TIFF field type. moondng found the 1920 × 1080 Bayer image in a SubIFD and developed a 1904 × 1064 photograph.

On LG #1043 and Sigma #7280, `t-ujiie-g/tiff` recovered every sensor value that `moondng raw` did. [See the four libraries, versions, entry points and reproducible comparisons](docs/tiff-readers.md).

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

A DNG can hold several full-resolution RAW frames. moondng picks the largest by pixel count and keeps the first one it encounters in a tie. For example, it develops one frame from a four-frame Pentax K-1 file. It does not merge the frames.

| `info` fields | `raw` and browser export | Bytes per sample |
| --- | --- | --- |
| `sample_format=1`, `bits=8…16` | `uint16` | 2 |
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

Start in the parent directory of the `moondng` checkout. This places the new project beside the checkout so it can use the Sigma sample. The Mooncakes package omits the DNG.

```sh
moon new myproject
cd myproject
moon update
moon add molang163/moondng@0.4.0
```

Replace `cmd/main/moon.pkg` with

```moonbit
import {
  "molang163/moondng" @dng,
  "moonbitlang/core/async/fs",
  "moonbitlang/core/env",
}

supported_targets = "native+wasm"

pkgtype(kind: "executable")
```

Replace `cmd/main/main.mbt` with

```moonbit
///|
async fn main {
  guard @env.args()[1:] is [input, output] else {
    println("usage: moon run cmd/main --target wasm -- INPUT.dng OUTPUT.png")
    @env.exit(2)
  }
  let photo = @dng.decode(@fs.read_binary(input))
  let image = photo.develop(bits=16, exposure=-0.5)
  @fs.write_binary(output, image.png(), create_mode=CreateNew)
  println("\{photo.meta.model}  \{image.width} x \{image.height}")
}
```

Run this in `myproject` to develop the Sigma file at −0.5 EV. You can substitute your own DNG path. The program writes a 16-bit PNG and refuses to overwrite an existing file.

```sh
moon run cmd/main --target wasm --release -- ../moondng/examples/7280.dng fp16.png
```

Only the file I/O example is limited to Wasm and Native. The [library](pkg.generated.mbti) also runs on Wasm-GC and JS. For an in-memory input use `@dng.decode(bytes).develop().png()` and handle `@dng.DngError`. See the [sensor probe](examples/probe/main.mbt) and [JS/Wasm adapter](web/engine.mjs).

- `inspect_dng` reads metadata and validates the layout and initial scan headers. `decode` reads all samples. For large BigTIFFs, `inspect_dng_at` and `decode_at` accept a 64-bit size and an asynchronous range reader.
- `raw.value_at(x, y, plane=0)` returns an uncropped value or `None` outside the image. `raw.data[i]` returns a `Double` from `U16`, `U32` or `F32` storage. The legacy `raw.samples` and `raw.sample_at` only expose `U16`. For wider or floating data they return an empty array and `None`.
- Use `raw.sensor_plane(sample=0)` for CFA data. `meta.black_at` uses active-area coordinates. Map stored coordinates through `raw.mosaic_site` before calling `meta.color_at`. A trimmed site or early warp can leave no exact match.
- `meta.display_size(best_quality=true)` predicts the size for `raw.develop(best_quality=true)`. `color_transform` reports gains, matrix and interpolation weight. For a [thumbnail](examples/develop/main.mbt), call `develop(preview_edge=320)`, then `adjust()` on the view in `image.preview`. `image.preview_rgb8()` returns the full image.
- In the checkout (unavailable in Mooncakes 0.4.0), `raw.scene_size()` and `raw.scene(x=0, y=0, width=512, height=320)` address a viewport after cropping and rotation. The [scene example](examples/scene/main.mbt) checks an independently rendered window and compares the two color passes with `develop()`.

For local development, run `moon work init moondng myproject` in their parent to create a [workspace](https://docs.moonbitlang.com/en/latest/toolchain/moon/workspace.html). Run `moon tree` in `myproject` to see which copy it uses. To try the installed package again, open a new terminal in `myproject` and run `export MOON_WORK=off` in zsh or Bash, or `$env:MOON_WORK = "off"` in PowerShell.

### Edit a scene from this checkout

```sh
moon run examples/scene --target wasm --release -- examples/7280.dng
```

Keep `SceneTile.data` as the original shot-balanced camera RGB (three interleaved floats per pixel). For each edit, copy a row, run `scene_color().to_linear`, adjust linear sRGB, then run `to_display` and the sRGB transfer function. Create the color settings once per edit. Positions are full-size pixel centers starting at `(0.5, 0.5)`. A horizontal row advances by `(1, 0)`. This keeps spatial profiles aligned. Clipping at capture white limits subsequent white balance changes. Pass the same `lens` setting to `scene_size`, `scene` and `scene_color` so optional trims leave spatial color edits aligned. For recovered highlights, pass `recovery=frame.recovery_row(y)` to `to_linear`. This preserves extra brightness even when a highlight and a shadow share a scaled pixel. The row is empty by default. Use `develop` for full-precision export.

At `step=1` common Bayer windows read only a local neighborhood from the decoded raster, including the footprint of a single streaming lens warp. Some corrections, highlight recovery and irregular CFAs can still require the whole plane. At `step=4` the output has one pixel per 4×4 block, including partial edge blocks. Simple Bayer previews combine measured sites by color before demosaicing. They can differ from downsampling a finished image.

## Scope

The [DNG 1.7.1.0 coverage table](docs/dng-coverage.md) distinguishes real photographs, synthetic tests and unsupported combinations. Native CR3, NEF and ARW files are outside this project's scope.

- **Storage.** Classic TIFF and BigTIFF, both byte orders, SubIFDs, strips, tiles, separate planes and interleaving. Uncompressed 8–32-bit unsigned integers or 16/24/32-bit floats. Deflate with DNG predictors for 32-bit unsigned or floating samples.
- **Compression.** Lossless JPEG SOF3, 8-bit lossy JPEG LinearRaw and selected integer and binary16 JPEG XL images via [suica/jxl 0.1.1](docs/sources.md#jpeg-xl). See [JPEG XL restrictions](docs/jpeg-xl-limits.md), including a truncated stream that can go undetected.
- **Development.** Four Bayer orders, X-Trans, monochrome and up to 16 LinearRaw channels subject to the codec. Linearization, black and white levels, [14 opcode types](docs/dng-coverage.md#7--opcode-processing--校正指令), white balance, [camera profiles](docs/camera-profiles.md), fractional crops and all eight orientations. Unsupported required operations fail.
- **Other data.** [Read metadata and recover originals](docs/metadata.md) with `tags`, `tag`, `original` and `verify`. Use [`extract`](docs/auxiliary-images.md) for previews, enhanced and reduced RAW, depth and masks. Check attachments and JSON for location and camera identifiers before sharing.
- **Memory.** The browser accepts files up to 256 MiB. The CLI reads large BigTIFFs by range with a cumulative 512 MiB budget. Full-size sample and output buffers can still exhaust memory on smaller devices.

## Verification

[Version 0.4.0 rendered 90 of 91 distinct CC0 files](https://github.com/molang163/moondng/blob/v0.4.0/docs/cameras.md) at full size, covering 25 brands and 69 model names. This includes converted files. Blackmagic #7317 stores DCT data where a 12-bit CFA image requires lossless Huffman JPEG. Both `info` and `develop` rejected it in that release.

| What was compared | Result |
| --- | --- |
| [Uncropped integer samples](docs/verification.md#传感器原值) | 1,251,840,006 values across 67 files matched LibRaw 0.22.3. Another 97,718,400 RGB8 values from two lossy JPEG files matched libjpeg-turbo. |
| [Eleven further camera regressions](docs/verification.md#额外相机回归) | 214,785,408 stored samples matched LibRaw. The four backends produced identical RAW and default RGB8 for each file. These inputs are outside the 91-file survey. |
| [Floating-point data](docs/verification.md#浮点与分块存储) | 140,304,000 binary32 exports matched LibRaw and tifffile/imagecodecs bit for bit across six encodings of one scene. |
| [JPEG XL](docs/verification.md#jpeg-xl-主图) | Four main images and one enhanced image differed from `djxl` by at most one 16-bit code. All 221,817,600 Samsung values matched. |
| [Display color](docs/verification.md#显影白点与基准曝光) | With the reference settings documented there, 78 of 84 files had a median 16 × 16 block difference of at most 0.25 on a 0–255 scale against the Adobe SDK. This measures block color. See the [demosaicing tests](docs/verification.md#去马赛克) for fine detail. |

[Reproduce the checks](tools/README.md) · [Regressions caught by the tests](CHANGELOG.md#regression-coverage) · [Performance and memory](docs/benchmarks.md)

## License

[Apache-2.0](LICENSE) · [NOTICE](NOTICE) · [Technical references and fixture licenses](docs/sources.md)

**This product includes DNG technology under license by Adobe.**
