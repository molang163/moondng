# moondng

**Develop RAW photos in pure MoonBit.** moondng reads the DNG files that phones and cameras record, turns them into photographs and writes DNG back. Use it in a browser, on the command line or as a library.

[**Open the darkroom**](https://molang163.github.io/moondng/) · [Offline version](https://github.com/molang163/moondng/releases/latest/download/moondng-example.html) · [User guide](docs/guide.md) · [Mooncakes](https://mooncakes.io/docs/molang163/moondng) · [简体中文](README.zh-CN.md)

![The darkroom on a desktop, with a phone showing sensor readings](docs/darkroom-en.jpg)

- **Nothing to install.** The darkroom runs in the browser of a phone or a computer and keeps working offline after the first visit. Photos stay on the device.
- **Edits like a photo app.** Exposure, white balance, curves, crop, noise reduction and brushes, with a live preview. Exports JPEG, HDR JPEG, PNG and DNG.
- **Checked against Adobe.** [167 photos from 112 phone models](docs/cameras.md#phones-tested-with-052) all open and develop. In 165 of them every sensor value equals the one Adobe's DNG SDK reads.
- **MoonBit all the way down.** TIFF, JPEG, JPEG XL, Deflate, demosaicing, color and the editor itself. No C image library, no JavaScript framework.

## Try it

<a id="offline-darkroom"></a>

### In a browser

[Open the darkroom](https://molang163.github.io/moondng/), pick a sample and drag the sliders. For your own photo, drop in a DNG or choose one on the phone. The page explains how to shoot RAW with common phones.

The [offline version](https://github.com/molang163/moondng/releases/latest/download/moondng-example.html) is one HTML file with a sample inside. [Controls and shortcuts](docs/guide.md#offline-darkroom) · [How it works](docs/studio.md)

<a id="try-a-real-dng"></a>

### From source

You need Git and [MoonBit](https://www.moonbitlang.com/download/) with `moonc` **1.0.0-rc3 or newer**. Check with `moon version --all` and update with `moon upgrade`. This route runs on Wasm, so it needs no C compiler.

```sh
git clone https://github.com/molang163/moondng.git
cd moondng
moon update
moon run examples/develop --target wasm --release -- examples/7280.dng _build/fp.png
```

`_build/fp.png` shows a bicycle and a color chart under red light, developed from the [CC0 Sigma fp DNG](docs/sources.md) in this repository. This example never overwrites existing files, so choose a new name for the next run.

To build the darkroom yourself, run `python3 studio/build.py _build/moondng.html` and open the file.

<a id="library-example"></a>

### In a MoonBit project

Create a project next to the checkout and borrow its sample photo.

```sh
cd ..
moon new rawdemo
cd rawdemo
moon add molang163/moondng
cp ../moondng/examples/7280.dng photo.dng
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

and `cmd/main/main.mbt` with

```moonbit
async fn main {
  let raw = @dng.decode(@fs.read_binary("photo.dng"))
  let image = raw.develop(exposure=-0.5, bits=16)
  @fs.write_binary("photo.png", image.png(), create_mode=CreateNew)
}
```

```sh
moon run cmd/main --target wasm --release
```

`photo.png` is a 16-bit PNG, half a stop darker than the default. [Library guide](docs/guide.md#library-example) · [More examples](examples/README.md)

## Command line

Stay in `rawdemo`. If you have a C compiler, install the native command and develop the sample photo.

```sh
moon install molang163/moondng/cmd/moondng
moondng develop photo.dng photo.jpg --algorithm ahd
```

The sample uses a Bayer sensor. AHD helps preserve fine lines and reduce false colors.

Without a C compiler, skip `moon install`. In the command above and the examples below, replace the leading `moondng` with `moon run ../moondng/cmd/moondng --target wasm --release --`.

Run `cp ../moondng/examples/*.json .` to copy the two recipes. `camera.dng`, `camera.dcp` and the three burst frames stand for your own files.

| To get | Run | In the darkroom |
| --- | --- | --- |
| [The look of the camera's own JPEG](docs/camera-look.md) | `moondng camera-look camera.dng > look.json` | **Camera** preset |
| [A photo with your edits](docs/batch.md) | `moondng develop photo.dng adjusted.jpg --recipe edits.json` | **Export** |
| [The same edits on a whole folder](docs/batch.md) | `moondng batch ../moondng/examples out --recipe light.moondng.json` | Export, **Save recipe** |
| [An HDR photo](docs/ultra-hdr.md) | `moondng develop photo.dng hdr.jpg --ultra-hdr` | Export, Highlights, **HDR** |
| [One clean photo from a burst](docs/burst.md) | `moondng burst a.dng b.dng c.dng night.dng` | **Merge burst** |
| [Edits saved inside the DNG](docs/writing.md) | `moondng convert photo.dng edited.dng --recipe edits.json` | Export, **DNG** |
| [A smaller DNG](docs/writing-phones.md) | `moondng convert photo.dng small.dng --lossy` | Export, DNG, **Smaller** |
| [Colors from a camera profile](docs/camera-profiles.md#standalone-dcp--外部相机配置) | `moondng develop camera.dng profile.png --camera-profile camera.dcp` | |
| [The sensor values](docs/guide.md#raw-sample-formats) | `moondng raw photo.dng photo.raw` | Export, **Data** |
| [A health check](docs/metadata.md) | `moondng check photo.dng` | **Info** |

[All options](docs/guide.md#develop-options) · [Native builds and PowerShell](docs/guide.md#inspect-a-compressed-dng-with-the-native-cli)

## Packages

| Import | Use it to |
| --- | --- |
| `molang163/moondng` | decode and develop DNGs, read metadata, previews, depth maps and sensor values |
| `molang163/moondng/edit` | apply non-destructive edits and render them strip by strip |
| `molang163/moondng/write` | write DNGs with lossless JPEG, JPEG XL or Deflate |
| `molang163/moondng/burst` | align and merge several Bayer RAW frames |
| `molang163/moondng/hdr` | write Ultra HDR JPEGs with a gain map |
| `molang163/moondng/ljpeg` | read and write lossless JPEG streams on their own |

Need only a TIFF directory, a lossless JPEG or a color matrix? See the [small examples](docs/components/README.md).

## How it is checked

[![CI](https://github.com/molang163/moondng/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/molang163/moondng/actions/workflows/ci.yml)

- **Sensor values.** About 4.9 billion samples from 255 DNGs are checked individually against LibRaw, libjpeg or libjxl, depending on the encoding. [Results](docs/verification.md#全量回归)
- **Color.** Developed photos are compared with the Adobe DNG SDK in 16 × 16 pixel blocks, and the differences are published. [Results](docs/verification.md#显影白点与基准曝光)
- **Damaged files.** 200 broken DNGs go through seven commands each. Tests check the input hashes and 1,400 exit codes, require output on success and reject leftover files on failure. [Script](tools/README.md#quick-and-full-regression)
- **Pushes to main and pull requests.** [CI](https://github.com/molang163/moondng/blob/main/.github/workflows/ci.yml) tests native, Wasm, Wasm-GC and JavaScript on Linux, macOS and Windows, and drives the darkroom in Chromium on Linux.

[Reproduce the checks](tools/README.md) · [How it works · 中文](docs/implementation.md) · [Changes](CHANGELOG.md)

<a id="scope"></a>

## Limits

moondng reads DNG only. Convert CR3, NEF or ARW first, for example with Adobe's free DNG Converter. Bayer, X-Trans, monochrome and LinearRaw images work. A few DNG 1.7.1.0 combinations do not, and they are listed in the [coverage table](docs/dng-coverage.md) and the [JPEG XL limits](docs/jpeg-xl-limits.md). See the [tested cameras](docs/cameras.md).

An image can have up to 256 million pixels and 512 million samples. The browser accepts files up to 256 MiB. The CLI reads up to 512 MiB per input and can read larger BigTIFF files in ranges. A device short of memory can stop earlier. [Details](docs/guide.md#scope)

## License

[Apache-2.0](LICENSE) · [NOTICE](NOTICE) · [Technical references and fixture licenses](docs/sources.md)

moondng reads JPEG XL with its own [Modular](internal/jxl_modular/README.md) and [VarDCT](internal/jxl_modular/VARDCT.md) decoders. The [fallback decoder](internal/jxl/README.md) is based on [suica/jxl 0.1.1](docs/sources.md#jpeg-xl) ([MIT](internal/jxl/LICENSE-MIT)). The encoder adapts parts of libjxl-tiny (BSD-3-Clause).

**This product includes DNG technology under license by Adobe.**

**This product includes Gain Map technology under license by Adobe.**
