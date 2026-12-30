# Sources and licensing

**This product includes DNG technology under license by Adobe.**

**This product includes Gain Map technology under license by Adobe.**

moondng source is licensed under [Apache-2.0](../LICENSE). See [NOTICE](../NOTICE).
The DNG decoder, writer and image processing code were implemented in MoonBit from the
public specification. Neither Adobe's SDK nor LibRaw is linked into the renderer.

## Specifications and runtime

- [Exif 2.32](https://www.cipa.jp/std/documents/e/DC-X008-Translation-2019-E.pdf) defines camera, copyright, photographic sensitivity and GPS fields. [IPTC IIM 4.2](https://iptc.org/std/IIM/4.2/specification/IIMV4.2.pdf) describes the record and character-set encoding. [XMP](https://developer.adobe.com/xmp/docs/xmp-specifications/) is exposed as an intact packet.
- DNG 1.7.1.0 pp. 42–43, 55, 66 and 88–93 describe the original-file archive, image and original digests, sequence and statistics. The private MoonBit digest routine implements [RFC 1321](https://www.rfc-editor.org/rfc/rfc1321.html) for DNG interoperability only. It provides no authentication.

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
- DNG 1.7.1.0 pp. 48 and 51–52 describe the standalone profile directory and copying policies. The [DCP comparison](camera-profiles.md#sdk-comparison--sdk-对照) uses a [separate test executable](../tools/dcp_sdk.cpp) built locally against Adobe DNG SDK 1.7.1 to parse, match and rewrite profiles.
- DNG 1.7.1.0 pp. 58–59 and 105–122 define the three opcode lists and their numeric domains. We used a local build of Adobe DNG SDK 1.7.1 `dng_validate` under the SDK license as an independent test tool for stage images and trim coordinates. Neither SDK sources nor binaries are distributed here. See [measurements](verification.md#校正指令与坐标).
- [TIFF 6.0 and BigTIFF](https://libtiff.gitlab.io/libtiff/specification/bigtiff.html), [RFC 1950](https://www.rfc-editor.org/rfc/rfc1950) and DNG 1.7.1.0 pp. 16–22, 56 and 97 cover directory layouts, numeric samples, predictors and block order. For 24-bit floating-point byte order only, we also checked the Adobe DNG SDK reader (`dng_read_image.cpp`) against HDRMerge, LibRaw and tifffile. No SDK code is included.
- [TIFF 6.0](https://download.osgeo.org/libtiff/doc/TIFF6.pdf), sections 20–21, and [TIFF Technical Note 2](https://libtiff.gitlab.io/libtiff/specification/technote2.html) cover YCbCr coding ranges, sample positions, separate planes and JPEGTables. DNG pp. 16–22, 53–55 and 65–70 specify auxiliary image roles, preview settings and depth.
- [ITU-T T.81](https://www.w3.org/Graphics/JPEG/itu-t81.pdf), Annexes A, B,
  C, D, E, F, G, H and J, for transform and predictive coding, entropy
  decoding, scan order, successive approximation and hierarchical frames. The [inverse
  transform](../idct.mbt) factors the eight-point cosine matrix in A.3.3,
  rounds the factors to 13 fractional bits and retains two fractional bits
  between passes. B.2.4.1 requires 8-bit quantizers for 8-bit samples.
  DNG 1.7.1.0 pp. 20–21 and 114 describe the permitted compression and
  MapPolynomial.
- The standalone SOF3 check (`.modules/interop.py` in the checkout) extracts one frame from
  [pydicom-data at abc42b9](https://github.com/pydicom/pydicom-data/blob/abc42b90985fb6cf385aa4af766d2c9c94a257a4/data_store/data/JPGLosslessP14SV1_1s_1f_8b.dcm)
  ([MIT license](https://github.com/pydicom/pydicom-data/blob/abc42b90985fb6cf385aa4af766d2c9c94a257a4/LICENSE),
  © 2020 Dicom in Python). It uses pydicom to handle [DICOM PS3.5 A.4](https://dicom.nema.org/medical/dicom/current/output/chtml/part05/sect_A.4.html)
  encapsulation and libjpeg-turbo 3 as the independent codec. The fixture
  stays outside the repository.
- The Native comparison (`.modules/reference.c`) calls the public libjpeg-turbo
  3.2.2 lossless 16-bit scanline API and the libjxl 0.13.0 lossless encoder
  API in a separate test process. Both standalone MoonBit modules use core only.
- [Malvar, He and Cutler (2004)](https://www.microsoft.com/en-us/research/publication/high-quality-linear-interpolation-for-demosaicing-of-bayer-patterned-color-images/)
  for the 5 × 5 linear filters. [Hirakawa and Parks (2005)](https://doi.org/10.1109/TIP.2004.838691)
  for adaptive homogeneity-directed interpolation. The [MoonBit variant](../ahd.mbt)
  uses green and camera color differences and keeps measured sites unchanged.
- CIE 2019, [Colour-matching functions of CIE 1931 standard colorimetric observer](https://doi.org/10.25039/CIE.DS.xvudnb9b), International Commission on Illumination (CIE), Vienna, AT. The [data table](../illuminant_cie.mbt) retains the [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/) license and original values. The [CSV](https://files.cie.co.at/Publications-datasets/CIE_xyz_1931_2deg.csv) has SHA-256 `fa663e3535a7e0763a745993a1f0a192eb0275ac46ad2d1befd7626841e713c1`. Each of its three functions is normalized to equal area when integrating a custom illuminant.
- [Krystek (1985)](https://doi.org/10.1002/col.5080100109) for a rational
  approximation to the Planckian locus in CIE 1960 uv. See also
  [CIPA DC-X010](https://www.cipa.jp/std/documents/e/DC-X010-2017.pdf#page=18).
  Tint units and the bounds of the editable white are choices in moondng.
  [ICC ROMM RGB](https://registry.color.org/rgb-registry/files/ROMMRGB.pdf)
  documents the D50 RGB space used for profile hue/saturation maps.
- The [ICC v2 specifications](https://www.color.org/v2spec/) and [ICC.1:2022](https://archive.color.org/specification/ICC.1-2022-05.pdf) define device-to-PCS transforms. The [test tool](../tools/verify_icc.py) calls the system [Little CMS 2](https://github.com/mm2/Little-CMS) library (MIT) for an independent comparison. No Little CMS code or profile is shipped. The custom illuminant and three-light checks also use measurements from a separately installed Adobe DNG SDK tool. See [profile details](camera-profiles.md).
- [Sharma, Wu and Dalal (2005)](https://doi.org/10.1002/col.20070) describe
  CIEDE2000, used to check the colors in [camera presets](../edit/camera_look_delta.mbt).
  The [authors' reference pairs](https://hajim.rochester.edu/ece/sites/gsharma/ciede2000/)
  provide expected differences for the tests.
- [W3C PNG specification](https://www.w3.org/TR/png-3/) for chunk framing,
  CRC and scanline filtering. [CSS Color 4](https://www.w3.org/TR/css-color-4/)
  describes sRGB primaries, transfer functions and chromatic adaptation.
- [MoonBit core](https://github.com/moonbitlang/core) is supplied by the toolchain
  under Apache-2.0 with its own [NOTICE](https://github.com/moonbitlang/core/blob/main/NOTICE).
  This includes the experimental `moonbitlang/core/compress/zlib` package used
  for PNG and Deflate DNG blocks. The HTML builder includes both projects' notices and the Apache
  license in the About dialog. When redistributing compiled programs, include
  applicable notices from the toolchain used for the build.

## DNG writing

- The [MoonBit writer](../write/) uses the TIFF, BigTIFF and DNG specifications above.
  [ITU-T T.81](https://www.w3.org/Graphics/JPEG/itu-t81.pdf), Annexes H and K,
  describe lossless prediction and length-limited Huffman coding.
  [RFC 1951](https://www.rfc-editor.org/rfc/rfc1951) describes DEFLATE.
  We checked tile dimensions and component grouping against Adobe DNG SDK 1.7.1
  (`dng_ifd::FindTileSize` and `dng_image_writer::WriteDNG`) and compared
  the encoded payload sizes with files produced by its validator.
- Samsung SEF 107 record and index offsets were checked directly in
  raw.pixls.us #6728, #6734 and #7783. ExifTool 13.68 was used only to
  compare the camera fields before and after rewriting the files.
- The two DJI MakerNote layouts and absolute offsets were verified against
  the original bytes of raw.pixls.us #7823 and #8041 and camera samples
  from the DJI FC9113 and FC9184.
- DNG 1.7.1.0 pp. 13, 21–23 and 53–55 describe preview directories, JPEG
  storage and preview metadata. We checked the layout and optional fields
  against Adobe DNG SDK 1.7.1 (`dng_preview.cpp`, `dng_ifd.cpp`,
  `dng_validate.cpp`) and a file rewritten with `dng_validate -dng`.
  [verify_preview.py](../tools/verify_preview.py) uses Pillow to decode
  the embedded and separately exported JPEGs for the pixel comparison.
- The [XMP specifications](https://developer.adobe.com/xmp/docs/xmp-specifications/)
  and [Camera Raw namespace](https://developer.adobe.com/xmp/docs/xmp-namespaces/crs/)
  describe the metadata format. We checked the later basic panel property names
  against a [Camera Raw preset example](https://community.adobe.com/questions-563/camera-raw-presets-saving-incorrectly-in-15-0-180961).
  The additional `moondng:Edits` property is specific to this project.
- [read_crs.cpp](../tools/read_crs.cpp) is a test-only client of the separately
  installed Adobe XMP Toolkit and [JSON for Modern C++](https://github.com/nlohmann/json)
  (MIT). [libraw_dump.cpp](../tools/libraw_dump.cpp) uses the public LibRaw API
  for independent sample checks. Neither helper is part of the MoonBit packages,
  CLI or offline editor. No SDK or LibRaw source is included.

## Ultra HDR JPEG

- The [Ultra HDR Image Format](https://developer.android.com/media/platform/hdr-image-format)
  defines the linear luminance ratio, log coding, GContainer directory and
  XMP fields. See the [Adobe Gain Map specification and patent license](https://helpx.adobe.com/camera-raw/desktop/hdr-and-advanced-output/gain-map.html).
- [CIPA DC-007](https://www.cipa.jp/std/documents/e/DC-X007_E.pdf) defines
  the MP Index and offsets in a multi-picture JPEG. The primary image carries
  a generated sRGB ICC profile from the existing MoonBit JPEG XL color package.
- For [ISO 21496-1](https://www.iso.org/standard/86775.html) we used the public
  [Android dual-metadata guidance](https://developer.android.com/media/platform/hdr-image-format#iso_21496_1_compatibility)
  and checked the binary field layout against [Skia's reader](https://skia.googlesource.com/skia/+/refs/heads/main/src/codec/SkGainmapInfo.cpp).
  See also [Apple's HDR image overview](https://developer.apple.com/videos/play/wwdc2024/10177/).
- The [Android decoder check](../tools/CheckUltraHdr.java) follows Android's
  [Ultra HDR display guide](https://developer.android.com/media/grow/ultra-hdr/display)
  and reads the public [Gainmap](https://developer.android.com/reference/android/graphics/Gainmap)
  fields. It runs separately from the MoonBit encoder. See Android's
  [R_8 buffer format](https://developer.android.com/reference/android/hardware/HardwareBuffer#R_8)
  and [ImageDecoder hardware allocation](https://android.googlesource.com/platform/frameworks/base/+/android-14.0.0_r1/libs/hwui/jni/ImageDecoder.cpp#437)
  for the distinction between decoding the JPEG and retaining the gain map
  in a hardware bitmap.
- DNG 1.7.1.0 pp. 86–88 and 94–96 describe the spatial profile table,
  dynamic range and matching profile groups. See [the export notes](ultra-hdr.md)
  for the choices specific to this renderer and for reproducible comparisons.

## JPEG XL

- The standalone encoder (`.modules/jxl`) uses moondng's lossless prefix
  coder and writes a whole-image group directory. We checked field layouts
  against our Modular reader, dimensions and precision against the
  [libjxl level 5 limits](https://libjxl.github.io/libjxl/api_encoder.html#c.JxlEncoderSetCodestreamLevel),
  and the output against `djxl` and `jxlinfo` 0.13.0.
  The [standalone reader](../.modules/jxl/README.md) uses moondng's
  [single-frame Modular implementation](https://github.com/molang163/moondng/tree/2efa705387d2f16a3579f74c3a549410dc283893/internal/jxl_modular).
  Its format notes cover ISO/IEC 18181-1 and 18181-2 and the
  [libjxl format overview](https://github.com/libjxl/libjxl/blob/main/doc/format_overview.md).
  The interoperability test generates bare and boxed inputs with `cjxl`.

- moondng implements the [Modular reader](../internal/jxl_modular/README.md) and [VarDCT renderer](../internal/jxl_modular/VARDCT.md) in MoonBit. These notes list the format references, generated inputs, comparisons with `djxl` and cases that require the fallback. The DNG reader tries these implementations first for both header checks and sample decoding.

- For lossy DNG writing we compared Adobe DNG SDK 1.7.1 `dng_validate -lossyMosaicJXL` and `-proxy 65535` with `cjxl` on the same pre-encoding samples. We consulted `dng_negative.cpp` for the tone range and inverse polynomial, and `dng_jpeg_image.cpp` and `dng_jxl.cpp` for tile input and compression hints. The [MoonBit implementation](../write/compand.mbt) builds a local table from half-code boundaries and keeps the original linear correction opcodes after the inverse curve. No SDK code is included.

- The [VarDCT encoder](../internal/jxl_encode) uses the transform, default quantization weights, coefficient order and coding contexts in [libjxl-tiny at 8eae181](https://github.com/libjxl/libjxl-tiny/tree/8eae18172059d54f5c734ca814f23b96eebff859/encoder) as references. See [NOTICE](../NOTICE) for the adapted files and BSD-3-Clause terms. The MoonBit code uses a scaled 8×8 DCT, a local activity estimate and one group per tile.

- The [lossless encoder](../internal/jxl_encode) writes a single Modular group per DNG tile. Its bitstream layout, predictor edge rules and hybrid integers were checked against the [MoonBit decoder](../internal/jxl) and the ISO/IEC 18181-1 fields it parses. The forward YCoCg-R lifting steps for integer RGB invert [Modular RCT 6](../internal/jxl/modular/rct.mbt). The input is unscaled sensor data. Adobe DNG SDK 1.7.1 (`dng_jxl.cpp`) and libjxl's `djxl` were used to check the integer output type and code alignment. The encoder does not link either library.

- suica and the jxl.mbt contributors ported [jxl-oxide 0.12.6](https://github.com/tirr-c/jxl-oxide/tree/c0cc4c7ea57c1207f38ff2970d94757470613be4) by Wonwoo Choi and the jxl-oxide contributors to MoonBit. We imported the decoder and selected tests from [suica/jxl 0.1.1](https://mooncakes.io/docs/suica/jxl@0.1.1) under the [MIT option](../internal/jxl/LICENSE-MIT). The [source revision](https://github.com/suica/jxl.mbt/tree/1ffb109e10bb2a6c031399d822033df3011b7241) corresponds to the registry archive with SHA-256 `408a9ff21dfc51f9f3bffe0612c01ec0cab89c4493071c1e03d41f0f0478f051`. [NOTICE](../NOTICE) includes the copyright and license texts for the decoder and its components. The offline darkroom embeds those notices.
- moondng supplies the [DNG integration](../jpeg_xl.mbt) that reads TIFF blocks, checks channel counts and precision, and writes the stored samples. [Local changes to the decoder](../internal/jxl/README.md#local-changes) cover truncated input, one-row filtering, Modular floating-point frames, ICC and transfer functions, entropy decoding and inverse transforms. See the [supported combinations](jpeg-xl-limits.md) and [tests against djxl](verification.md#jpeg-xl-主图).
- [DNG 1.7.1.0](dng-coverage.md) pp. 21–22, 56, 97–99 and 125–126 cover compressed samples, interleaving, encoder tags and version compatibility. [ISO/IEC 18181-1:2024](https://www.iso.org/standard/85066.html), L.2.2, specifies the inverse XYB scaling. See [ITU-R BT.2100-3](https://www.itu.int/dms_pubrec/itu-r/rec/bt/R-REC-BT.2100-3-202502-I%21%21PDF-E.pdf), Tables 4, 5 and Note 5i, for PQ and HLG.
- [libjxl 0.13.0](https://github.com/libjxl/libjxl/releases/tag/v0.13.0) tools `cjxl`, `djxl` and `jxlinfo` are independent test programs. The [CI workflow](https://github.com/molang163/moondng/blob/main/.github/workflows/ci.yml) checks the SHA-256 of the static Linux archive before extracting them. No native libjxl code is linked into moondng.

## Fixtures and documentation images

The synthetic fixtures are original test code. The two-reading fixture follows the
[documented SuperCCD pattern](https://www.barrypearson.co.uk/articles/dng/specification.htm).
The [four-color layout examples](https://www.barrypearson.co.uk/articles/dng/innovation.htm)
provide context for interpreting the filter tags. No photographs or code from
these pages are included. The test tools fetch the 70 files in `samples.tsv`,
including one expected rejection, on demand from
[raw.pixls.us](https://raw.pixls.us/).
The [public index](https://raw.pixls.us/json/getrepository.php) marked these
entries [CC0 1.0](https://creativecommons.org/publicdomain/zero/1.0/) on
2026-12-23 UTC. The [manifest](../tools/samples.tsv) records source URLs and SHA-256,
including all four [quality experiment](../tools/quality.py) inputs.

The repository includes one unmodified DNG for the [Wasm example](../examples/develop/main.mbt).
[Sigma fp #7280](../tools/samples.tsv#L40) is [CC0 1.0](https://creativecommons.org/publicdomain/zero/1.0/),
rechecked against the public index on 2026-12-25 UTC. The SHA-256 of
[`examples/7280.dng`](../examples/7280.dng) is `80ae0b8fdce3f58286fc194513c6ec0080ab07caca753408b00ca72c90e5ad0c`.
[`.moonignore`](../.moonignore) excludes this file from the Mooncakes package.

The [ColorChecker layout](https://calibrite.com/wp-content/uploads/2023/08/ColorChecker-Passport-Photo-2-Guide_-EN_0123.pdf#page=2)
identifies the photographed patches in #1376 and #4169. Their absolute
reflectance and lighting are unknown.

The [HDRMerge manifest](../tools/verify_storage.py) gives the six source URLs and SHA-256 values. [RawDB Canon EOS 5D Mark III](https://rawdb.dnglab.org/api/sets/Canon/EOS%205D%20Mark%20III) listed them as CC0 1.0 on 2026-12-23 UTC. Raw.pixls.us #4183, #884, #4178 and #883 have identical hashes to the 24-bit plain, 24-bit Deflate, 32-bit plain and 32-bit Deflate entries respectively. The BigTIFF rewrap uses LG #3864. The layout tests use #2649 and #1031. Half-precision JPEG XL tests use a re-encoded FP16 crop plus original synthetic data. The [LibRaw 0.22.3 source archive](https://www.libraw.org/data/LibRaw-0.22.3.tar.gz) is compiled only for testing and verified by SHA-256 in CI.

The [JPEG XL manifest](../tools/verify_jxl.py) records URLs, checksums and sample-specific error bounds for five additional CC0 files, verified 2026-12-23 UTC. It includes [RawDB Samsung S24](https://rawdb.dnglab.org/api/sets/Samsung/S24), [RawDB Apple iPhone 15 Pro](https://rawdb.dnglab.org/api/sets/Apple/iPhone%2015%20Pro) and raw.pixls.us #7783 and #7023. Only #7023's enhanced IFD uses JPEG XL among the two full-resolution images tested there. The repacked crops come from #2649 and #1031. Artificial ramps, transfer tests and patches do not establish camera compatibility.

The [additional manifest](../tools/extra_samples.tsv) contains 10 more CC0 1.0 DNG files with SHA-256 and raw.pixls.us links. Together these four lists form the [91-file survey](verification.md#附加图像). The JPEG scans generated by the validation tools reuse public source coefficients or synthetic data. The tools generate those scans locally.

The separate [camera regression manifest](../tools/compat_samples.tsv) lists additional raw.pixls.us files under CC0 1.0. URLs, licenses and SHA-256 values were checked on 2026-12-26 UTC. These files are outside the 91-file survey. The [white point comparison](verification.md#用白点排查手机照片偏色) gives links and SHA-256 values for three more CC0 photographs.

All photographs below use those CC0 files. [libvips](https://www.libvips.org/)
8.19.0 was used for thumbnail sizing and arranging the crops.

- [Lake preview](canon-5098.png) uses #5098, default output resized to 864 px.
- [Darkroom](darkroom.jpg) and its [English version](darkroom-en.jpg) put two
  offline browser captures of #1043 together, 1440 × 900 with the Clear look
  and 390 × 844 at the first development step. The filmstrip includes #7023,
  #7273, #2130 and #4264.
- [Branches](branches.png) compares three renders of #1297 at identical settings.
  Crop each at (2414, 846), size 64 × 64, place bilinear, Malvar and AHD
  side by side with one-pixel gaps, then enlarge 5× with nearest neighbors.
- [Studio thumbnails](../studio/photos/) show #7280 and the five
  [gallery photographs](../studio/photos/gallery.tsv) developed with moondng.
  The default offline HTML embeds #7280. A gallery build uses the five
  complete CC0 originals from raw.pixls.us, either embedded for offline use
  or downloaded on demand when serving a site directory.
- [Start page picture](../studio/photos/hero.avif) is #7751 at +0.25 EV and
  saturation 1.2, cropped to its middle and resized to 1200 × 545.

## Development tools

- [dnglab 0.8.0](https://github.com/dnglab/dnglab/releases/tag/v0.8.0) (LGPL-2.1) embedded a CC0 source for the original-file recovery check. [Exiv2 0.28.9](https://exiv2.org/) (GPL-2.0-or-later) wrote IPTC records to temporary copies. Both ran as separate test tools. Their code and generated files are excluded from the distribution.

These tools are used separately for tests and CI. They are not shipped as
part of the MoonBit decoder or browser runtime.

| Tool | Use and upstream license |
| --- | --- |
| [Google libultrahdr 2.0.2](https://github.com/google/libultrahdr/blob/v2.0.2/LICENSE-APACHE) | External test decoder for JPEG_R, Apache-2.0. Only the optional [comparison tool](../tools/uhdr_ref.cpp) links it. |
| [LibRaw](https://github.com/LibRaw/LibRaw/blob/master/COPYRIGHT) | RAW unpack reference and optional `dcraw_emu` comparison, LGPL 2.1 or CDDL 1.0 |
| [librtprocess 9a85827](https://github.com/CarVac/librtprocess/tree/9a858270acb2096e2e403d932760ee688fcac425) (GPLv3) and libtiff | The optional [local demosaicing comparison](../tools/benchmark_demosaic/README.md#reproduce-on-linux) links both libraries. Neither ships with the MoonBit library, CLI or darkroom. |
| [NumPy](https://github.com/numpy/numpy/blob/main/LICENSE.txt) | Independent numerical computation, BSD-3-Clause with bundled notices |
| [tifffile](https://github.com/cgohlke/tifffile/blob/master/LICENSE) | Independent TIFF tag and strip reading, BSD-3-Clause |
| [imagecodecs](https://github.com/cgohlke/imagecodecs/blob/master/LICENSE) | Packed samples, JPEG and PNG reference decoding, synthetic JPEG encoding, BSD-3-Clause with bundled codec notices |
| [libjpeg-turbo](https://github.com/libjpeg-turbo/libjpeg-turbo/blob/main/LICENSE.md) | JPEG reference via imagecodecs (3.2.1/8.0 locally), cjpeg and jpegtran for alternative scan layouts, IJG and modified BSD licenses with bundled notices |
| [Pillow](https://github.com/python-pillow/Pillow/blob/main/LICENSE) | PNG, JPEG and ImageCms preview verification, MIT-CMU |
| [Playwright for Python](https://github.com/microsoft/playwright-python/blob/main/LICENSE) | Local offline Chrome tests, Apache-2.0 |
| [checkout](https://github.com/actions/checkout), [cache](https://github.com/actions/cache), [setup-node](https://github.com/actions/setup-node), [setup-moonbit](https://github.com/moonbit-community/setup-moonbit) | GitHub Actions, MIT. Revisions are pinned in [CI](https://github.com/molang163/moondng/blob/main/.github/workflows/ci.yml). |

## Handheld RAW bursts

- Samuel W. Hasinoff, Dillon Sharlet, Ryan Geiss, Andrew Adams, Jonathan T.
  Barron, Florian Kainz, Jiawen Chen and Marc Levoy,
  [Burst photography for high dynamic range and low-light imaging on mobile cameras](https://www.hdrplusdata.org/hdrplus.pdf),
  ACM Transactions on Graphics 35(6), 2016, and the
  [supplement](https://hdrplusdata.org/hdrplus_supp.pdf). The MoonBit implementation
  uses Bayer-cell pyramids and local block registration. It estimates subpixel
  shifts from symmetric gradients and tests residuals in the spatial domain.
- The same authors' [Google HDR+ Burst Photography Dataset](https://hdrplusdata.org/dataset.html)
  and [storage notes](https://storage.googleapis.com/hdrplusdata/README.html),
  licensed [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/).
  The [burst comparison](burst.md) identifies twelve scenes from
  `gs://hdrplusdata/20171106_subset/`. Inputs come from `bursts/<scene>/`.
  Google reference indices and merged RAWs come from `results_20171023/<scene>/`.
  The originals stay outside the repository. Locally generated comparison sheets
  crop, white-balance, brighten, scale and label this material and retain
  attribution and the same license. The [single-image noise comparison](burst.md#单张实测)
  uses crops and aligned averages from [22 of these frames](../tools/raw_noise/frames.sha256)
  under the same license.
