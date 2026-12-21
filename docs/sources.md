# Sources and licensing

**This product includes DNG technology under license by Adobe.**

moondng source is licensed under [Apache-2.0](../LICENSE). See [NOTICE](../NOTICE).
The DNG decoder and image processing code were implemented in MoonBit from the
public specification. Neither Adobe's SDK nor LibRaw is linked into the renderer.

## Specifications and runtime

- [Adobe DNG specification and patent license](https://helpx.adobe.com/camera-raw/desktop/dng-and-file-formats/digital-negative.html).
  [DNG 1.7.1.0](https://helpx.adobe.com/content/dam/help/en/photoshop/pdf/DNG_Spec_1_7_1_0.pdf),
  especially the tag descriptions and chapters 5 and 6, defines the sample
  normalization, color matrix direction, camera neutral and forward matrix.
- [W3C PNG specification](https://www.w3.org/TR/png-3/) for chunk framing,
  CRC and scanline filtering. [CSS Color 4](https://www.w3.org/TR/css-color-4/)
  describes sRGB primaries, transfer functions and chromatic adaptation.
- [MoonBit core](https://github.com/moonbitlang/core) is supplied by the toolchain
  under Apache-2.0 with its own [NOTICE](https://github.com/moonbitlang/core/blob/main/NOTICE).
  This includes the experimental `moonbitlang/core/compress/zlib` package used
  for PNG. The HTML builder includes both projects' notices and the Apache
  license in the About dialog. When redistributing compiled programs, include
  applicable notices from the toolchain used for the build.

## Fixtures and documentation image

The synthetic fixtures are original test code. The seven unmodified camera
files are downloaded on demand from [raw.pixls.us](https://raw.pixls.us/).
The [public index](https://raw.pixls.us/json/getrepository.php) marked these
entries [CC0 1.0](https://creativecommons.org/publicdomain/zero/1.0/) on
2026-12-21. The [manifest](../tools/samples.tsv) records source URLs and
SHA-256 hashes. No DNG files are tracked.

[The README photograph](canon-5098.png) is derived from Canon PowerShot S3 IS
#5098 under CC0. The default moondng output was resized for display with
[libvips](https://www.libvips.org/) 8.19.0. There were no additional color
edits. To reproduce it after following the README, run

```sh
vips thumbnail _build/lake.png _build/preview.png 864 --size down
```

The optional local demo embeds that same verified DNG so the browser decodes
the original sensor samples on demand.

## Development tools

These tools are used separately for tests and CI. They are not shipped as
part of the MoonBit decoder or browser runtime.

| Tool | Use and upstream license |
| --- | --- |
| [LibRaw](https://github.com/LibRaw/LibRaw/blob/master/COPYRIGHT) | RAW unpack reference and optional `dcraw_emu` comparison, LGPL 2.1 or CDDL 1.0 |
| [NumPy](https://github.com/numpy/numpy/blob/main/LICENSE.txt) | Independent numerical computation, BSD-3-Clause with bundled notices |
| [tifffile](https://github.com/cgohlke/tifffile/blob/master/LICENSE) | Independent TIFF tag and strip reading, BSD-3-Clause |
| [Pillow](https://github.com/python-pillow/Pillow/blob/main/LICENSE) | PNG verification, MIT-CMU |
| [Playwright for Python](https://github.com/microsoft/playwright-python/blob/main/LICENSE) | Local offline Chrome tests, Apache-2.0 |
| [checkout](https://github.com/actions/checkout), [cache](https://github.com/actions/cache), [setup-node](https://github.com/actions/setup-node), [setup-moonbit](https://github.com/moonbit-community/setup-moonbit) | GitHub Actions, MIT. Revisions are pinned in [CI](../.github/workflows/ci.yml). |
