# moondng

[Open the online darkroom](https://molang163.github.io/moondng/) · [Download the offline version with a sample DNG](https://github.com/molang163/moondng/releases/latest/download/moondng-example.html) · [简体中文](README.zh-CN.md) · [Mooncakes](https://mooncakes.io/docs/molang163/moondng) · [User guide](docs/guide.md)

Develop camera and phone DNGs in pure MoonBit. Open the darkroom, pick a sample, adjust exposure and export a JPEG. Your own photos stay on your device.

In [0.5.2 tests](docs/cameras.md#phones-tested-with-052), the CLI developed all 167 phone DNGs. Every raw sample matched the Adobe DNG SDK in 165 of them.

![The darkroom on a desktop and a phone showing sensor readings](docs/darkroom-en.jpg)

Shown here is [LG H815 sample #1043](tools/samples.tsv), CC0. The website, offline download and Mooncakes package are at **0.5.2**. To try the [January features](#january-features-source-only), use the **`next/0.6` source** below.

## Try a real DNG

Install Git and [MoonBit](https://www.moonbitlang.com/download/) with **`moonc` 1.0.0-rc3 or newer**. Run these commands in an empty directory in Bash or PowerShell. The [example](examples/develop/main.mbt) needs network access on first use. It runs without a C compiler or Python.

```sh
moon version --all
git clone --branch next/0.6 --depth 1 https://github.com/molang163/moondng.git
cd moondng
moon update
moon run examples/develop --target wasm --release -- examples/7280.dng _build/fp.png
```

Open `_build/fp.png` to see a bicycle and color chart under red light. The camera crop in the bundled [Sigma fp DNG](docs/sources.md) gives a 1920 × 1080 image. Choose a new output name for each run.

## Library example

In an existing MoonBit project, use just the last installation command. To try the bundled photo, start in the repository root and create a project beside it. The Mooncakes package omits the DNG.

```sh
cd ..
moon new rawdemo
cd rawdemo
moon update
moon add molang163/moondng@0.5.2
```

Replace `cmd/main/moon.pkg` with

```moonbit
import {
  "molang163/moondng" @dng,
  "moonbitlang/core/async/fs",
}

supported_targets = "native+wasm"

pkgtype(kind: "executable")
```

Replace `cmd/main/main.mbt` with

```moonbit
async fn main {
  let raw = @dng.decode(@fs.read_binary("../moondng/examples/7280.dng"))
  let image = raw.develop(exposure=-0.5, bits=16)
  @fs.write_binary("fp16.png", image.png(), create_mode=CreateNew)
}
```

The first command writes a 16-bit PNG at −0.5 EV to `rawdemo/fp16.png`. The second returns to the repository.

```sh
moon run cmd/main --target wasm --release
cd ../moondng
```

[Metadata, thumbnails and custom color processing](examples/README.md) · [Library API and file I/O](docs/guide.md#library-example) · [Scene API](docs/guide.md#edit-a-scene-from-this-checkout)

## Command line

From the repository root, inspect capture settings, check compatibility and image digests, export uncropped samples and develop a 16-bit PNG.

```sh
moon run cmd/moondng --target wasm --release -- info examples/7280.dng
moon run cmd/moondng --target wasm --release -- check examples/7280.dng
moon run cmd/moondng --target wasm --release -- raw examples/7280.dng _build/fp.raw
moon run cmd/moondng --target wasm --release -- develop examples/7280.dng _build/fp16.png --bits 16 --exposure -0.5
```

For the Sigma file, `check` reports `absent` in `image_digest.status` because it has no stored digest. With a digest, [a single flipped bit](docs/verification.md#元数据与原件) can trigger `mismatch` even if the photo still exports.

[RAW sample formats](docs/guide.md#raw-sample-formats) · [All develop options](docs/guide.md#develop-options) · [Native builds and PowerShell](docs/guide.md#inspect-a-compressed-dng-with-the-native-cli) · [TIFF reader comparison](docs/guide.md#what-the-tiff-readers-return)

## Offline darkroom

Open the downloaded `moondng-example.html` even when offline. Use **Adjust** to edit, or open **Info → Development steps** and press **1–4** to see the Bayer mosaic, demosaicing, white balance and final color. Export JPEG, PNG, PPM or uncropped RAW samples.

For the January version, run this from the repository root and open `_build/moondng.html`. Both `python3` commands on this page require Python 3. On Windows you can use `python`. [Controls and shortcuts](docs/guide.md#offline-darkroom) · [How it works](docs/studio.md)

```sh
python3 studio/build.py _build/moondng.html
```

## January features (source only)

**[Camera look](docs/camera-look.md)**. Choose **Camera** in the presets to start from the embedded preview’s colors and brightness, then fine-tune the result. Download a Canon example and print the settings below. Without a reliable match the CLI prints `null`.

```sh
python3 tools/verify_raw.py --fetch-only --sample 2649 --cache "$HOME/.cache/moondng"
moon run cmd/moondng --target wasm --release -- camera-look "$HOME/.cache/moondng/2649.dng"
```

**[External camera profiles](docs/camera-profiles.md#standalone-dcp--外部相机配置)**. The Canon sample above permits profile export. Save its color profile as a `.dcp` and develop with it, or substitute another profile for this camera.

```sh
moon run cmd/moondng --target wasm --release -- export-profile "$HOME/.cache/moondng/2649.dng" _build/canon.dcp
moon run cmd/moondng --target wasm --release -- develop "$HOME/.cache/moondng/2649.dng" _build/canon.png --camera-profile _build/canon.dcp
```

**[HDR photos](docs/ultra-hdr.md)**. When exporting JPEG, set **Highlights** to **HDR**. Compatible apps and displays can show brighter highlights. Other viewers see a regular JPEG.

```sh
moon run cmd/moondng --target wasm --release -- develop examples/7280.dng _build/hdr.jpg --exposure 1 --ultra-hdr
```

**[Recipes and batch export](docs/batch.md)**. Edit one photo and choose **Save recipe** in the export dialog. Apply it to a single photo or an entire folder. Both commands below produce the same JPEG.

```sh
moon run cmd/moondng --target wasm --release -- develop examples/7280.dng _build/one.jpg --recipe examples/light.moondng.json
moon run cmd/moondng --target wasm --release -- batch examples _build/photos --recipe examples/light.moondng.json
```

**[Write a DNG or make a smaller DNG](docs/writing.md)**. The first command saves edits and a fresh preview in a copy with the original samples. The second allows lossy compression to save space. [The copy can still be larger](docs/writing-phones.md). Keep the original.

```sh
moon run cmd/moondng --target wasm --release -- convert examples/7280.dng _build/copy.dng --recipe examples/edits.json
moon run cmd/moondng --target wasm --release -- convert examples/7280.dng _build/small.dng --lossy
```

**[Merge a burst](docs/burst.md)**. Put three equal-exposure Bayer DNGs of the same scene in `shots` with the names below. Merge them to reduce noise while keeping white balance adjustable. For bracketed exposures, add `--bracket`.

```sh
moon run cmd/moondng --target wasm --release -- burst shots/a.dng shots/b.dng shots/c.dng _build/night.dng
```

## Scope

The library, CLI and darkroom share one decoder. It reads Bayer, X-Trans, monochrome and LinearRaw DNGs. It cannot open CR3, NEF or ARW directly. Some DNG 1.7.1.0 combinations remain unsupported. See [coverage](docs/dng-coverage.md), [tested cameras](docs/cameras.md) and [JPEG XL limits](docs/jpeg-xl-limits.md).

Each input image and each padded block can contain up to 256 million pixels and 512 million samples across all channels. The browser accepts 256 MiB per file. The CLI can read 512 MiB in total. Low memory can stop processing below these limits.

[Detailed scope](docs/guide.md#scope) · [Metadata and originals](docs/metadata.md) · [Previews, depth and masks](docs/auxiliary-images.md) · [Implementation · 中文](docs/implementation.md)

## Verification

[![CI](https://github.com/molang163/moondng/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/molang163/moondng/actions/workflows/ci.yml)

[CI](.github/workflows/ci.yml) runs the example on Linux, macOS and Windows and compares Wasm and native CLI PNGs byte for byte. Tests compare [sensor samples](docs/verification.md#传感器原值) individually with LibRaw and other decoders, and [rendered color](docs/verification.md#显影白点与基准曝光) in blocks with the Adobe DNG SDK. [Reproduce](tools/README.md) · [Changes](CHANGELOG.md)

## License

[Apache-2.0](LICENSE) · [NOTICE](NOTICE) · [Technical references and fixture licenses](docs/sources.md)

The [JPEG XL decoder](internal/jxl/README.md) is based on [suica/jxl 0.1.1](docs/sources.md#jpeg-xl) ([MIT](internal/jxl/LICENSE-MIT)). The encoder adapts parts of libjxl-tiny (BSD-3-Clause).

**This product includes DNG technology under license by Adobe.**

**This product includes Gain Map technology under license by Adobe.**
