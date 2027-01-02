# moondng user guide

[Back to the quick start](../README.md) · [简体中文](guide.zh-CN.md)

[Native CLI](#inspect-a-compressed-dng-with-the-native-cli) · [RAW samples](#raw-sample-formats) · [Recipes and bursts](#recipes-and-bursts) · [Develop options](#develop-options) · [Library](#library-example) · [Scene API](#edit-a-scene-from-this-checkout) · [Darkroom](#offline-darkroom) · [Scope](#scope) · [Verification](#verification)

Follow the [quick start](../README.md#try-a-real-dng) to get the source. Run `moon version --all` to check that `moonc` is `1.0.0-rc3` or newer. Run `moon upgrade` if your compiler is older. Unless you are creating a separate project, run commands from the repository root.

Try camera look, external profiles, HDR export, recipes, DNG writing and burst merging [from the command line](../README.md#command-line).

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

On [Canon #2649](../tools/samples.tsv#L11), `t-ujiie-g/tiff`, `moonbitstack/moonimage` and `mizchi/image` returned the 256 × 143 thumbnail. `riantr/moonbit_image` stopped at an unsupported TIFF field type. moondng found the 1920 × 1080 Bayer image in a SubIFD and developed a 1904 × 1064 photograph.

On LG #1043 and Sigma #7280, `t-ujiie-g/tiff` recovered every sensor value that `moondng raw` did. [See the four libraries, versions, entry points and reproducible comparisons](tiff-readers.md).

## CLI reference

`check` reports [compatibility and image digests](metadata.md#compatibility--读取兼容性). A compatibility issue or a digest mismatch sets exit status 1. A missing image digest is allowed. Use `verify` to require a digest and include any embedded original. Header diagnostics are available under **Info → Compatibility** in the darkroom and through `@dng.inspect_dng(data).compatibility` in MoonBit.

### RAW sample formats

`info` emits JSON, including the selected IFD, layout, levels, crop, corrections, profiles and first SOF3 scan when present. `raw` writes headerless little-endian samples in raster order, including masked margins. Each pixel contributes `samples_per_pixel` interleaved values even for separate planes. Typical Bayer, X-Trans and monochrome images have one value per site, RGB LinearRaw has three. The camera may already have interpolated or combined frames.

A DNG can hold several full-resolution RAW frames. moondng picks the largest by pixel count and keeps the first one it encounters in a tie. For example, it develops one frame from a four-frame Pentax K-1 file. It leaves the other three frames out. [Burst merging](burst.md) takes separate DNG files.

| `info` fields | `raw` and browser export | Bytes per sample |
| --- | --- | --- |
| `sample_format=1`, `bits=8…16` | `uint16` | 2 |
| `sample_format=1`, `bits=17…32` | `uint32` | 4 |
| `sample_format=3`, `bits=16, 24, 32` | IEEE `float32` | 4 |

`raw … --linearized` applies only the DNG lookup table. A nonempty table produces `uint16`. With no table this is identical to `raw`. Both modes preserve black levels and omit correction opcodes.

For lossy JPEG (`Compression=34892`), `raw` exports the reconstructed codes (0–255) of each channel before the camera curves. Compression has already discarded information. `develop` applies required `OpcodeList2` curves after normalization and before white balance, even with `--lens off`.

### Recipes and bursts

- `develop IN.dng OUT.jpg --recipe FILE` keeps the size, quality and preview sampling of a studio recipe. Match the extension to its JPEG, PNG or PPM format. With [edits alone](../examples/edits.json), the extension selects the format for full-size 8-bit output at JPEG quality 92.
- To match a studio HDR download, save the JPEG recipe before selecting HDR, then run `develop IN.dng OUT.jpg --recipe FILE --ultra-hdr --rgb-gain-map`. The studio uses RGB gain maps. Omit `--rgb-gain-map` for grayscale. Only `--ultra-hdr` and its options `--headroom`, `--gain-map-scale` and `--rgb-gain-map` can accompany a recipe. HDR requires a JPEG extension and rejects PNG and PPM recipes. Set exposure and quality in the recipe.
- `batch IN_DIR OUT_DIR --recipe FILE` applies the same rendering to DNG files in one directory in filename order. Supply a [complete recipe with a format](../examples/light.moondng.json) because there is no output extension. The [batch command](batch.md) reports bad inputs and existing outputs, then continues with the remaining files.
- `convert IN.dng OUT.dng --recipe FILE` saves edits and a fresh preview in a copy. Omit the recipe to [convert the DNG](writing.md) alone. `auto` keeps the compressed image as it is. A few files that would be misread after the move (some DJI photos and old DNG 1.0 files) are compressed again without loss. The sensor values stay the same. Explicit `--compression jpeg` and `--compression jxl` re-encode losslessly. `--lossy` uses `auto` for known lossy images to avoid a second lossy encode. For other images it uses lossy compression only if the file is smaller than the lossless copy. `--distance 0.3` forces lossy re-encoding. Omit `--compression` with either option. Run `recipe IN.dng` to print the edits and any saved sampling settings, or `null` if absent.
- `burst a.dng b.dng c.dng out.dng --reference b.dng` merges an [equal-exposure Bayer burst](burst.md). Put the output after all inputs. Omit the reference to choose automatically, or give a unique filename or the exact input path. With `--bracket`, choose one of the shortest exposures.
  If the camera, orientation, size, active area or Bayer pattern differs, the error names both paths and shows both values. This check uses the specified reference or, before automatic selection, the first input.
- `denoise IN.dng OUT.dng --strength 0.7` reduces noise in [a single Bayer DNG](burst.md#单张-raw-降噪) and saves a new DNG.
- `camera-look IN.dng` estimates [editable settings](camera-look.md) from this photo’s embedded preview. It prints `null` if there is no reliable match. The separate `--look` option controls profile rendering.
- `export-profile IN.dng OUT.dcp --camera-profile 1` exports the second embedded profile. Omit the option for the selected profile. The embedding policy can prohibit export. Load an [external profile](camera-profiles.md#standalone-dcp--外部相机配置) with `develop IN.dng OUT.png --camera-profile ./OUT.dcp`.

Choose new output paths. Usage or recipe errors return 2. File or processing errors return 1.

### Develop options

| `develop` option | Effect |
| --- | --- |
| `--recipe FILE` | Apply a [studio recipe or edit JSON](#recipes-and-bursts). With the same recipe, color noise reduction samples the same area as the studio, including after low-memory recovery. |
| `--quality N` | JPEG quality from 1 to 100 (default 92). |
| `--ultra-hdr` | Add a [gain map](ultra-hdr.md) to an sRGB JPEG. If all gain codes are zero, the CLI saves a standard JPEG, reports this on stderr and exits with status 0. The next three options require this flag. |
| `--headroom N` | HDR peak divided by SDR white, 1.01–32 (default 4). |
| `--gain-map-scale N` | Divide each gain map dimension by 1, 2, 4 (default) or 8. |
| `--rgb-gain-map` | Repeat the gain in all three channels for readers without grayscale support. |
| `--image N` | Develop the enhanced or reduced RAW at index N from [`info`](auxiliary-images.md). Defaults to the main RAW. |
| `--mask N`, `--background` | Use a matching alpha or semantic mask. The default is `transparent` for PNG. Choose `black` or `white` for PNG or PPM. |
| `--stage` | `sensor`, `demosaic`, `balanced` or `srgb` (default) |
| `--algorithm` | `bilinear` (default), `malvar` (5 × 5) or `ahd` (adaptive variant) |
| `--temperature`, `--tint` | 1667–15000 K, −150 to +150. Omit for as-shot balance. |
| `--camera-profile` | Use an exact name or zero-based index from `info`, or a path to a `.dcp` file. Defaults to the as-shot name when found, then profile 0. |
| `--profile` | `auto` combines up to three illuminants within that profile. `single` prefers daylight. |
| `--look` | Display output uses the [profile’s rendering](camera-profiles.md) by default when the selected SDR profile has a look table or tone curve. Use `off` to skip it, or `on` to opt into a look with linear output, an HDR profile or standalone RGB tables. |
| `--icc` | `as-shot` or `current` uses the corresponding embedded input transform. Default `off` uses DNG calibration. |
| `--lens`, `--hue-sat` | Both default to `on`. `--lens off` skips only optional corrections. `sensor` shares the final trim but skips list 3 channel corrections. `--hue-sat off` disables profile hue/saturation maps. |
| `--profile-gain` | `on` (default) applies ProfileGainTableMap local brightness compensation in the final stage. Use `off` to compare. |
| `--highlights` | `on` estimates green in near-neutral clipped highlights in the final stage. Default `off`. |
| `--exposure`, `--brightness`, `--saturation` | −16 to +16 EV, −1 to +1 midtones, 0 to 2 chroma. Defaults 0, 0, 1. |
| `--tone`, `--bits` | `natural` (default), `clip`, `linear`. 8 (default) or 16 bits per RGB channel. |
| `--sample N` | Choose a zero-based CFA reading (default 0). RAW export keeps all readings. |
| `--best-quality` | Multiply both default scale factors by the file's BestQualityScale before rotation. |
| `--orientation` | Override the file's orientation with TIFF 1–8. Unknown (9) displays in stored order like 1. For the upside-down Nexus 5X sample #1110, use 3 to rotate 180°. |

The extension selects JPEG, PNG, binary PPM or floating-point PFM. JPEG requires 8-bit sRGB with natural or clip tone. Use `--tone linear --bits 16` for normalized integer output. PFM uses linear float32 and retains negative and above-white output values. Omit `--bits` for PFM. On RGB LinearRaw, `sensor` and `demosaic` both expose level-corrected camera RGB. Malvar, AHD and green highlight recovery require Bayer input. All stages include crop and orientation.

## Library example

Start in the parent directory of the `moondng` checkout. This places the new project beside the checkout so it can use the Sigma sample. The Mooncakes package omits the DNG.

```sh
moon new myproject
cd myproject
moon update
moon add molang163/moondng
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

Only the file I/O example is limited to Wasm and Native. The [library](../pkg.generated.mbti) also runs on Wasm-GC and JS. For an in-memory input use `@dng.decode(bytes).develop().png()` and handle `@dng.DngError`. See the [sensor probe](../examples/probe/main.mbt) and [JS/Wasm adapter](../studio/inspect/engine.mjs).

- `inspect_dng` reads metadata and validates the layout and initial scan headers. `decode` reads all samples. For large BigTIFFs, `inspect_dng_at` and `decode_at` accept a 64-bit size and an asynchronous range reader.
- `raw.value_at(x, y, plane=0)` returns an uncropped value or `None` outside the image. `raw.data[i]` returns a `Double` from `U16`, `U32` or `F32` storage. The legacy `raw.samples` and `raw.sample_at` only expose `U16`. For wider or floating data they return an empty array and `None`.
- Use `raw.sensor_plane(sample=0)` for CFA data. `meta.black_at` uses active-area coordinates. Map stored coordinates through `raw.mosaic_site` before calling `meta.color_at`. A trimmed site or early warp can leave no exact match.
- `meta.display_size(best_quality=true)` predicts the size for `raw.develop(best_quality=true)`. `color_transform` reports gains, matrix and interpolation weight. For a [thumbnail](../examples/develop/main.mbt), call `develop(preview_edge=320)`, then `adjust()` on the view in `image.preview`. `image.preview_rgb8()` returns the full image.
- To decode individual strips or tiles, start with `let raw = @dng.decode_header(file)` using the complete file. For each entry in `raw.blocks()`, read `length` bytes at `offset` and pass just those bytes to `raw.decode_block(index, bytes)`. Call `raw.put_block(index, block)` once per result, in any order. The last call makes the full raster available.
- `raw.scene_size()` and `raw.scene(x=0, y=0, width=512, height=320)` address a viewport after cropping and rotation. The [scene example](../examples/scene/main.mbt) checks an independently rendered window and compares the two color passes with `develop()`.

For local development, run `moon work init moondng myproject` in their parent to create a [workspace](https://docs.moonbitlang.com/en/latest/toolchain/moon/workspace.html). Run `moon tree` in `myproject` to see which copy it uses. To try the installed package again, open a new terminal in `myproject` and run `export MOON_WORK=off` in zsh or Bash, or `$env:MOON_WORK = "off"` in PowerShell.

### Edit a scene from this checkout

Return to the root of the `moondng` checkout.

```sh
moon run examples/scene --target wasm --release -- examples/7280.dng
```

Keep `SceneTile.data` as the original shot-balanced camera RGB (three interleaved floats per pixel). For each edit, copy a row, run `scene_color().to_linear`, adjust linear sRGB, then run `to_display` and the sRGB transfer function. Create the color settings once per edit. Positions are full-size pixel centers starting at `(0.5, 0.5)`. A horizontal row advances by `(1, 0)`. This keeps spatial profiles aligned. Clipping at capture white limits subsequent white balance changes. Pass the same `lens` setting to `scene_size`, `scene` and `scene_color` so optional trims leave spatial color edits aligned. For recovered highlights, pass `recovery=frame.recovery_row(y)` to `to_linear`. This preserves extra brightness even when a highlight and a shadow share a scaled pixel. The row is empty by default. Use `develop` for full-precision export.

At `step=1` common Bayer windows read only a local neighborhood from the decoded raster, including the footprint of a single streaming lens warp. Some corrections, highlight recovery and irregular CFAs can still require the whole plane. At `step=4` the output has one pixel per 4×4 block, including partial edge blocks. Simple Bayer previews combine measured sites by color before demosaicing. They can differ from downsampling a finished image.

## Offline darkroom

[Open the online darkroom](https://molang163.github.io/moondng/) in your browser. Choose one of the five sample photos or open your own DNG. The browser processes your photo locally without uploading it.

For offline use, [download the darkroom with a sample DNG](https://github.com/molang163/moondng/releases/latest/download/moondng-example.html) and open `moondng-example.html` in your browser.

To build the editor from source, run the following command in the repository root. On Windows, use `python` in place of `python3`.

```sh
python3 studio/build.py _build/moondng.html
```

Open `_build/moondng.html` directly in a browser. Touch devices use Wasm. Desktop browsers need Wasm-GC. The single file includes the Sigma fp DNG from the quick start. Click the thumbnail, select files or drop your own DNGs. You can disconnect before opening the page. Add `--no-samples` for a smaller file.

- **Adjust** exposure, brightness and white balance, or start from a preset. Press **W** and click a neutral area to set white balance. Pinch or scroll to zoom and drag to pan. Hold Compare to see the original, or press and hold the photo on a phone. Double-click a slider to reset it. The arrow next to a group heading resets the whole group. On a phone, tap the number to type a value.
- **Crop** or add a **Local** adjustment with a brush, linear gradient or radial mask. The browser remembers edits locally when storage is available. The DNG stays unchanged. Use the filmstrip to copy global adjustments to another photo.
- **Export** a full-size or reduced JPEG, an 8/16-bit PNG or PPM, or the uncropped RAW samples. Choose one photo, all edited photos or the whole strip. JPEG carries selected camera and exposure tags. Location and camera serial numbers are omitted. On supported phones, tap **Share** in the download notice for a single photo.
- **Info → Development steps** opens a separate view for checking the decoder. Press **1–4** to follow a Bayer image from the mosaic to the finished color. **Z** switches to 100%, **C** pins a comparison and **J** marks clipped pixels on screen. Inspect individual samples, choose a demosaicing method, camera profile or auxiliary image, and save its PNG or samples. These controls are independent of the main edits.
- Choose **Camera** in the presets to estimate color and brightness from the [embedded preview](camera-look.md). You can still adjust the sliders. Try another preset if there is no reliable match.
- Choose **Merge burst** and select 2–15 consecutive Bayer DNGs from one camera. The darkroom detects [equal or bracketed exposures](burst.md). Continue editing the merged photo.
- **Export → JPEG → Highlights → HDR** adds a [gain map](ultra-hdr.md) that compatible viewers use to display brighter highlights.
- **Export → DNG → Size** offers **Lossless** and **Smaller**. Smaller allows lossy compression, so keep the original. After editing, choose **Edits → Include** to save your changes in the [copy](writing.md). Check for location and camera identifiers before sharing.
- For standard JPEG, PNG or PPM, choose **Save recipe**. Drop the recipe onto another open photo to apply the edits, or [process an entire folder](batch.md) on the command line.

To host the installable version with five [CC0 examples](../studio/photos/gallery.tsv), build a directory and serve it over HTTPS or localhost.

```sh
python3 studio/build.py _build/site --gallery
```

The build downloads missing examples, verifies their checksums and makes [smaller copies](../studio/photos/gallery.tsv) of four of them. To embed all five in one offline file, replace `_build/site` with `_build/gallery.html` (about 92 MB). On the hosted site, a visitor downloads each DNG only when selecting it. A broken download continues where it stopped. After the first visit the service worker can reopen the app offline. Your own photos are processed locally. See [how the studio works](studio.md) for the preview and export pipelines.

## Scope

The [DNG 1.7.1.0 coverage table](dng-coverage.md) distinguishes real photographs, synthetic tests and unsupported combinations. Native CR3, NEF and ARW files are outside this project's scope.

- **Storage.** Classic TIFF and BigTIFF, both byte orders, SubIFDs, strips, tiles, separate planes and interleaving. Uncompressed 8–32-bit unsigned integers or 16/24/32-bit floats. Deflate with DNG predictors for 32-bit unsigned or floating samples. The reader also accepts 8- and 16-bit unsigned Deflate RAW. Like Adobe DNG SDK, it flags these encodings as nonstandard.
- **Compression.** Lossless JPEG SOF3, 8-bit lossy JPEG LinearRaw and [JPEG XL with 8–16 bit unsigned or binary16 samples](jpeg-xl-limits.md). For a multi-frame block the decoder returns the final displayed canvas.
- **Development.** Four Bayer orders, X-Trans, monochrome and up to 16 LinearRaw channels subject to the codec. Linearization, black and white levels, [14 opcode types](dng-coverage.md#7--opcode-processing--校正指令), white balance, [camera profiles](camera-profiles.md), fractional crops and all eight orientations. Unsupported required operations fail.
- **Other data.** [Read metadata and recover originals](metadata.md) with `tags`, `tag`, `original` and `verify`. Use [`extract`](auxiliary-images.md) for previews, enhanced and reduced RAW, depth and masks. Check attachments and JSON for location and camera identifiers before sharing.
- **Input size.** Each side is limited to 100,000 pixels. An image and each padded tile must fit both 256 million pixels and 512 million stored samples. Count width × height × samples per pixel, including separate planes. A single-channel Bayer image can use the full 256 million pixels. Three-channel LinearRaw fits up to 170,666,666 pixels. Each decoded sample takes two or four bytes. [JPEG XL](jpeg-xl-limits.md) has a separate per-block memory budget.
- **Output size.** After cropping and scaling, PNG and PPM can contain up to 256 million pixels, with the same side limit. Floating-point RGB uses 12 bytes per pixel. A PFM image or an individual `scene` tile can contain up to 178,956,967 pixels, allowing 40 bytes for the PFM header. Request smaller tiles or increase the scene step for a larger image.
- **Memory.** The browser accepts files up to 256 MiB each. The CLI has a cumulative read limit of 512 MiB and reads large BigTIFFs by range. Decoded samples, processing buffers and output can use substantially more memory than the file itself. Even within the size limits, the runtime can terminate before reporting an error if the device or process runs out of memory.

## Verification

The linked reports give the versions and test conditions for these results.

On 2026-12-26, version 0.4.0 produced a full-size image for [90 of 91 distinct CC0 files](https://github.com/molang163/moondng/blob/v0.4.0/docs/cameras.md), covering 25 brands and 69 model names including converted files. Version 0.5.0 also reads [Blackmagic #7317, #4439 and #4440](verification.md#blackmagic-12-位有损-jpeg). Their 12-bit CFA tiles use lossy SOF1 under compression 7, so `check` flags a nonstandard encoding.

| What was compared | Result |
| --- | --- |
| [Uncropped integer samples](verification.md#传感器原值) | 1,251,840,006 values across 67 files matched LibRaw 0.22.3. Another 97,718,400 RGB8 values from two lossy JPEG files matched libjpeg-turbo. |
| [Eleven further camera regressions](verification.md#额外相机回归) | 214,785,408 stored samples matched LibRaw. The four backends produced identical RAW and default RGB8 for each file. These inputs are outside the 91-file survey. |
| [Floating-point data](verification.md#浮点与分块存储) | 140,304,000 binary32 exports matched LibRaw and tifffile/imagecodecs bit for bit across six encodings of one scene. |
| [JPEG XL](verification.md#jpeg-xl-主图) | Four main images and one enhanced image differed from `djxl` by at most one 16-bit code. All 221,817,600 Samsung values matched. |
| [Display color](verification.md#显影白点与基准曝光) | With the reference settings documented there, 78 of 84 files had a median 16 × 16 block difference of at most 0.25 on a 0–255 scale against the Adobe SDK. This measures block color. See the [demosaicing tests](verification.md#去马赛克) for fine detail. |

[Reproduce the checks](../tools/README.md) · [Regressions caught by the tests](../CHANGELOG.md#regression-coverage) · [Performance and memory](benchmarks.md)
