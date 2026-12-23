# Sources and licensing

**This product includes DNG technology under license by Adobe.**

moondng source is licensed under [Apache-2.0](../LICENSE). See [NOTICE](../NOTICE).
The DNG decoder and image processing code were implemented in MoonBit from the
public specification. Neither Adobe's SDK nor LibRaw is linked into the renderer.

## Specifications and runtime

- [Adobe DNG specification and patent license](https://helpx.adobe.com/camera-raw/desktop/dng-and-file-formats/digital-negative.html).
  [DNG 1.7.1.0](https://helpx.adobe.com/content/dam/help/en/camera-raw/digital-negative/jcr_content/root/content/flex/items/position/position-par/download_section_733958301/download-1/DNG_Spec_1_7_1_0.pdf),
  especially the tag descriptions and chapters 5–7, defines the sample
  normalization, color matrix direction, camera neutral, forward matrix and
  processing instructions. The lossless JPEG differences for older DNG
  versions come from the DNG compression rules. See also LinearRaw under
  PhotometricInterpretation, per-plane normalization in chapter 5 and
  ProfileGainTableMap on pp. 71–73 and 88. The [coverage table](dng-coverage.md)
  uses the PDF under Adobe's specification download heading. Page 21
  explicitly includes CFA (32803) for JPEG XL in this copy.
- [ITU-T T.81](https://www.w3.org/Graphics/JPEG/itu-t81.pdf), Annexes A, B,
  C, E, F and H, for the cosine transform, JPEG framing, Huffman tables,
  scans, sequential DCT decoding and lossless prediction. The [inverse
  transform](../idct.mbt) factors the eight-point cosine matrix in A.3.3,
  rounds the factors to 13 fractional bits and retains two fractional bits
  between passes. B.2.4.1 requires 8-bit quantizers for 8-bit samples.
  DNG 1.7.1.0 pp. 20–21 and 114 describe the permitted compression and
  MapPolynomial.
- [Malvar, He and Cutler (2004)](https://home.cis.rit.edu/~cnspci/references/dip/demosaicking/malvar2004.pdf)
  for the 5 × 5 linear filters. [Hirakawa and Parks (2005)](https://doi.org/10.1109/TIP.2004.838691)
  for adaptive homogeneity-directed interpolation. The [MoonBit variant](../ahd.mbt)
  uses green and camera color differences and keeps measured sites unchanged.
- [Krystek (1985)](https://doi.org/10.1002/col.5080100109) for a rational
  approximation to the Planckian locus in CIE 1960 uv. See also
  [CIPA DC-X010](https://www.cipa.jp/std/documents/e/DC-X010-2017.pdf#page=18).
  Tint units and the bounds of the editable white are choices in moondng.
  [ICC ROMM RGB](https://registry.color.org/rgb-registry/files/ROMMRGB.pdf)
  documents the D50 RGB space used for profile hue/saturation maps.
- [W3C PNG specification](https://www.w3.org/TR/png-3/) for chunk framing,
  CRC and scanline filtering. [CSS Color 4](https://www.w3.org/TR/css-color-4/)
  describes sRGB primaries, transfer functions and chromatic adaptation.
- [MoonBit core](https://github.com/moonbitlang/core) is supplied by the toolchain
  under Apache-2.0 with its own [NOTICE](https://github.com/moonbitlang/core/blob/main/NOTICE).
  This includes the experimental `moonbitlang/core/compress/zlib` package used
  for PNG. The HTML builder includes both projects' notices and the Apache
  license in the About dialog. When redistributing compiled programs, include
  applicable notices from the toolchain used for the build.

## Fixtures and documentation images

The synthetic fixtures are original test code. The 63 camera files, including one
expected rejection, are downloaded on demand from
[raw.pixls.us](https://raw.pixls.us/).
The [public index](https://raw.pixls.us/json/getrepository.php) marked these
entries [CC0 1.0](https://creativecommons.org/publicdomain/zero/1.0/) on
2026-12-23 UTC. The [manifest](../tools/samples.tsv) records source URLs and SHA-256,
including all four [quality experiment](../tools/quality.py) inputs.
No DNG files are tracked. The [ColorChecker layout](https://calibrite.com/wp-content/uploads/2023/08/ColorChecker-Passport-Photo-2-Guide_-EN_0123.pdf#page=2)
identifies the photographed patches in #1376 and #4169. Their absolute
reflectance and lighting are unknown.

All photographs below use those CC0 files. [libvips](https://www.libvips.org/)
8.19.0 was used for thumbnail sizing and arranging the crops.

- [Lake preview](canon-5098.png) uses #5098, default output resized to 864 px.
- [Darkroom](darkroom.jpg) is an offline browser capture of #1043 at 1440 × 900,
  bilinear at 0 EV on A and Malvar at −0.65 EV on B.
- [Branches](branches.png) compares three renders of #1297 at identical settings.
  Crop each at (2414, 846), size 64 × 64, place bilinear, Malvar and AHD
  side by side with one-pixel gaps, then enlarge 5× with nearest neighbors.
- [Welcome photographs](../web/photos/) are reduced Malvar renders of #1043,
  #5098, #2671 and #5961. An optional local HTML build embeds the complete
  #5098 DNG or all four originals so the browser can decode them offline.

## Development tools

These tools are used separately for tests and CI. They are not shipped as
part of the MoonBit decoder or browser runtime.

| Tool | Use and upstream license |
| --- | --- |
| [LibRaw](https://github.com/LibRaw/LibRaw/blob/master/COPYRIGHT) | RAW unpack reference and optional `dcraw_emu` comparison, LGPL 2.1 or CDDL 1.0 |
| [NumPy](https://github.com/numpy/numpy/blob/main/LICENSE.txt) | Independent numerical computation, BSD-3-Clause with bundled notices |
| [tifffile](https://github.com/cgohlke/tifffile/blob/master/LICENSE) | Independent TIFF tag and strip reading, BSD-3-Clause |
| [imagecodecs](https://github.com/cgohlke/imagecodecs/blob/master/LICENSE) | Packed samples, JPEG and PNG reference decoding, synthetic JPEG encoding, BSD-3-Clause with bundled codec notices |
| [libjpeg-turbo](https://github.com/libjpeg-turbo/libjpeg-turbo/blob/main/LICENSE.md) | 8-bit sequential JPEG reference via imagecodecs (3.2.1/8.0 locally), IJG and modified BSD licenses with bundled notices |
| [Pillow](https://github.com/python-pillow/Pillow/blob/main/LICENSE) | PNG verification, MIT-CMU |
| [Playwright for Python](https://github.com/microsoft/playwright-python/blob/main/LICENSE) | Local offline Chrome tests, Apache-2.0 |
| [checkout](https://github.com/actions/checkout), [cache](https://github.com/actions/cache), [setup-node](https://github.com/actions/setup-node), [setup-moonbit](https://github.com/moonbit-community/setup-moonbit) | GitHub Actions, MIT. Revisions are pinned in [CI](../.github/workflows/ci.yml). |
