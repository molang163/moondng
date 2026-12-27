# moondng

Develop DNG photos from cameras and phones, read capture settings and export sensor samples in pure MoonBit.

[简体中文](README.zh-CN.md) · <!-- ONLINE -->[Download the offline darkroom 0.4.0 with a Canon DNG](https://github.com/molang163/moondng/releases/download/v0.4.0/moondng-example.html) · [Mooncakes 0.4.0](https://mooncakes.io/docs/molang163/moondng@0.4.0) · [User guide](docs/guide.md)

Building from source requires [MoonBit](https://www.moonbitlang.com/download/) with **`moonc` 1.0.0-rc3 or newer**. Check with `moon version --all` and run `moon upgrade` if your compiler is older. The offline download needs only a browser with Wasm-GC.

![The source build of the darkroom on a desktop and a phone showing sensor readings](docs/darkroom-en.jpg)

The screenshot shows the source build with the Clear preset on [LG H815 sample #1043](tools/samples.tsv), CC0. The phone magnifier shows the filter color at each sensor site. [Compare three demosaicing methods at the same exposure](docs/verification.md#去马赛克).

## Try a real DNG

Install Git and MoonBit. This [Wasm example](examples/develop/main.mbt) needs network access on first use. It runs without a C compiler or Python.

```sh
git clone https://github.com/molang163/moondng.git
cd moondng
moon update
```

From the repository root, run this command.

```sh
moon run examples/develop --target wasm --release -- examples/7280.dng _build/fp.png
```

Open `_build/fp.png` to see a bicycle and color chart under red light. The bundled [Sigma fp DNG](docs/sources.md) is CC0. moondng reads the 1936 × 1090 Bayer image and applies the camera crop to produce a 1920 × 1080 PNG. Use a new output name each time. Existing files are protected.

## Library example

In an existing project, run `moon add molang163/moondng@0.4.0`. To try the bundled photo, start in the repository root and create a project beside it. The Mooncakes package omits the DNG.

```sh
cd ..
moon new rawdemo
cd rawdemo
moon update
moon add molang163/moondng@0.4.0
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

[Metadata, thumbnails and custom color processing](examples/README.md) · [Library API and file I/O](docs/guide.md#library-example) · [Scene API in the checkout](docs/guide.md#edit-a-scene-from-this-checkout)

## Command line

Run these from the repository root to inspect the file, check compatibility and image digests, export uncropped samples and develop a 16-bit PNG.

```sh
moon run cmd/moondng --target wasm --release -- info examples/7280.dng
moon run cmd/moondng --target wasm --release -- check examples/7280.dng
moon run cmd/moondng --target wasm --release -- raw examples/7280.dng _build/fp.raw
moon run cmd/moondng --target wasm --release -- develop examples/7280.dng _build/fp16.png --bits 16 --exposure -0.5
```

[RAW sample formats](docs/guide.md#raw-sample-formats) · [All develop options](docs/guide.md#develop-options) · [Native builds and PowerShell](docs/guide.md#inspect-a-compressed-dng-with-the-native-cli) · [TIFF reader comparison](docs/guide.md#what-the-tiff-readers-return)

## Offline darkroom

Open the downloaded `moondng-example.html`. Choose the Canon sample or drop in your own DNG. For Bayer images, press **1–4** to see the mosaic, demosaicing, white balance and final color. Adjust exposure, then export a PNG or save the RAW samples. The browser processes photos locally, even offline.

For the crop, local edits and batch export shown in the source build, run this in the repository root. On Windows you can use `python` in place of `python3`.

```sh
python3 studio/build.py _build/moondng.html
```

Open `_build/moondng.html` and try the Sigma sample. Edit in **Adjust**. Check each stage separately under **Info → Development steps**. Export JPEG, PNG, PPM or RAW samples. [Shortcuts, export and hosting](docs/guide.md#offline-darkroom) · [How the darkroom works](docs/studio.md)

## Scope

The library, CLI and darkroom share one decoder and require no external codecs. Some DNG 1.7.1.0 combinations remain unsupported. See the [coverage table](docs/dng-coverage.md) and [tested cameras](docs/cameras.md).

| Area | Supported | Limits |
| --- | --- | --- |
| Input | Bayer, X-Trans, monochrome and LinearRaw DNG | No direct CR3, NEF or ARW input. Only one frame is selected |
| Compression | Uncompressed, lossless JPEG and selected lossy JPEG, Deflate and JPEG XL variants | [JPEG XL limits](docs/jpeg-xl-limits.md) depend on bit depth and encoding |
| Development | Black and white levels, white balance, camera profiles, lens corrections, crop and rotation | Unsupported required corrections fail |
| Output | CLI exports PNG, PPM, floating-point PFM and RAW samples | The browser accepts up to 256 MiB per input. Full-size output also depends on available memory |

[Detailed scope](docs/guide.md#scope) · [Metadata and originals](docs/metadata.md) · [Previews, depth and masks](docs/auxiliary-images.md) · [Implementation · 中文](docs/implementation.md)

## Verification

[![CI](https://github.com/molang163/moondng/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/molang163/moondng/actions/workflows/ci.yml)

- [CI](.github/workflows/ci.yml) runs the example above on Linux, macOS and Windows and compares the Wasm and native CLI PNGs byte for byte.
- Version 0.4.0 developed [90 of 91 distinct CC0 files](https://github.com/molang163/moondng/blob/v0.4.0/docs/cameras.md) at full size. See also the [Blackmagic results](docs/verification.md#blackmagic-12-位有损-jpeg) for the source build.
- Tests compare [sensor samples](docs/verification.md#传感器原值) individually with LibRaw and other decoders, and [rendered color](docs/verification.md#显影白点与基准曝光) in blocks with the Adobe DNG SDK. [Reproduce](tools/README.md) · [Results](docs/guide.md#verification) · [Changes](CHANGELOG.md)

## License

[Apache-2.0](LICENSE) · [NOTICE](NOTICE) · [Technical references and fixture licenses](docs/sources.md)

The [JPEG XL decoder](internal/jxl/README.md) includes [suica/jxl 0.1.1](docs/sources.md#jpeg-xl) under the [MIT license](internal/jxl/LICENSE-MIT). Suica and the jxl.mbt contributors ported jxl-oxide 0.12.6 by Wonwoo Choi and contributors to MoonBit. moondng adds [DNG block and sample handling](jpeg_xl.mbt), fixes truncated streams, one-row filtering, floating-point and color decoding, and speeds up entropy decoding and inverse transforms.

**This product includes DNG technology under license by Adobe.**
