# Changelog

## 0.6.1 · DNG copies, HDR and offline editing · DNG 副本、HDR 和离线编辑

- [DNG copies](docs/writing.md) retain Samsung SEF 107 records and the external DJI MakerNote fields we could identify. A lossy JPEG with sector padding can now be saved without another lossy encode.
- **Smaller** and `convert --lossy` rebuild an unreadable camera preview from the RAW data. If a photo cannot use lossy compression, both save a lossless copy. The command line reports the fallback. An explicit `--distance` still fails in that case.
- Use `develop IN.dng OUT.jpg --recipe FILE --ultra-hdr` to export a [recipe as HDR](docs/ultra-hdr.md). If the gain map is all zero before compression, the command saves a standard JPEG and tells you on stderr.
- **Output can change** for cameras with a two-point tone curve, very large images reduced to tiny previews, rotated crops and color noise reduction in low-memory exports. Exporting a DCP now reports an invalid second-generation gain table that the renderer had to ignore.
- [Burst](docs/burst.md) can select a different reference frame. If the frames do not match, the command identifies both inputs and the conflicting field. Copies with a replacement RAW SubIFD keep the reference camera model, adjustments and metadata links.
- [Camera](docs/camera-look.md) can use a matching smaller JPEG XL preview. Switching photos now finishes the current drag first. Offline updates keep the previous program available to open tabs and can repair incomplete cached engines.
- On touch devices, two workers can share a single copy of multi-channel RAW data when exporting a standard JPEG in strips. Grain and noise reduction tables are built on demand. Lossless JPEG decoding skips an unused read for predictor 7.

- [另存 DNG](docs/writing.md) 时保留三星 SEF 107 尾部记录和已识别的大疆外置厂商备注。原有损 JPEG 末尾带扇区填充时，也能避免再做一次有损压缩。
- 选“瘦身”或用 `convert --lossy` 时，相机预览损坏就用原始数据重建。照片不支持有损编码时，会改存无损副本。命令行会提示已改用无损压缩。这种情况下，显式指定 `--distance` 仍会报错。
- 用 `develop IN.dng OUT.jpg --recipe FILE --ultra-hdr` 把[配方导出为 HDR 照片](docs/ultra-hdr.md)。如果压缩前增益图全为零，命令会保存标准 JPEG，并在标准错误输出中提示。
- **部分成片和预览会变化**。修正了相机两点曲线的插值、超大图缩成小预览时的亮度、旋转裁剪时的取整，以及低内存导出时的色彩降噪。显影时跳过的无效二代增益表，现在导出 DCP 时会明确报错。
- [连拍合成](docs/burst.md)选出的参考帧可能变化。遇到不匹配的照片，命令会指出哪两张、哪个字段不一致。替换 RAW 子目录后，副本会保留参考帧的相机型号、调整和元数据链接。
- [“相机”](docs/camera-look.md)可以利用匹配的较小 JPEG XL 预览。切换照片前，暗房会先完成正在进行的拖动。离线更新时，已打开的页面仍能取到原版本的程序，缓存不完整的图像引擎也能修复。
- 触屏设备分条导出标准 JPEG 时，两个线程可以共用一份多通道原始数据。颗粒和降噪用到的表按需创建。解码无损 JPEG 时，预测器 7 省去了一次多余的读取。

## 0.6.0 · Edit, combine and save DNG photos · 调整、合成和保存 DNG

- Save a [DNG copy](docs/writing.md) with your adjustments and an updated preview. `convert` preserves the sensor values by default and checks the copy before giving it its final name. **Smaller** and `--lossy` use lossy JPEG XL only when it saves space over the lossless copy. Set `--distance` to force lossy encoding.
- Use [Camera](docs/camera-look.md) to match the embedded preview with settings you can adjust. Save a [recipe](docs/batch.md) and apply it to a folder with `batch`. The darkroom now skips failed photos during batch export and reports which ones it skipped.
- Combine [2–15 Bayer frames](docs/burst.md) to reduce noise or recover highlights from bracketed exposures. Use `denoise` for a single frame. You can keep editing the result as a DNG.
- Export an [Ultra HDR JPEG](docs/ultra-hdr.md) with a gain map for compatible displays. Other viewers show the standard JPEG. You can also [export a camera profile](docs/camera-profiles.md) and develop with an external DCP file.
- The darkroom's start page fits laptop windows, marks samples that need a connection while offline, and opens one sample directly at its sensor readings. Fixed a crash in Chrome when opening several large photos in succession.
- Read and develop photos from [JavaScript](js/README.md) in a browser or Node.js. MoonBit programs can [encode and decode lossless JPEG](docs/components/sof3/README.md) without a DNG container.
- **Default colors may change.** The renderer now matches each display matrix to D50 white before blending. This changed the default RGB output for [81 photos in the 257-file test set](tools/regress_display.tsv). The original sensor values are unchanged.
- For 8-bit lossy JPEG XL CFA and LinearRaw images, [blue-noise dithering](docs/jpeg-xl-limits.md) when converting floating-point values to integers can change raw samples by at most one level compared with 0.5.2. Lossless integer samples and rendered previews are unaffected.
- Reopening a straightened photo restores the full saved crop even after a rotation or flip, and a fixed aspect ratio can retain more of the image.
- Existing local shadow or highlight edits can change both 8-bit and 16-bit output because feathered or overlapping masks no longer reverse brightness gradients.
- `develop` now writes an ordinary sRGB JPEG for `.jpg` or `.jpeg` without `--ultra-hdr`. For both ordinary and Ultra HDR JPEGs, the CLI and darkroom limit each side to 65,500 pixels after cropping and resizing so browsers can open the result.
- Extract the [NV16 preview](docs/auxiliary-images.md) from DJI Osmo Action #3214 despite its 4:2:0 tag. `check` reports the mismatch.
- On SIGMA sd Quattro #6757, `--camera-profile Monochrome` or `--camera-profile 6` now renders in grayscale because the [rank-deficient forward matrices pass the D50 white-point check](docs/camera-profiles.md).
- MoonBit callers can construct `DngError` values. The optional `linear=true` argument to `RawImage::scene` preserves highlights above camera white. The studio inspector now includes an `errorCode` when reporting a `DngError`.
- **CLI exit codes changed since 0.5.2.** Invalid numeric arguments such as `develop --exposure 17` or `--exposure nan` now exit with 2 instead of 1 before opening the photo. An out-of-range `--sample` index also changes from 1 to 2. The upper bound depends on how many readings the photo contains, so moondng checks it after opening the file. A classic TIFF input over the 512 MiB limit now exits with 1 instead of 2. Use 2 for command errors and 1 for file or processing errors.

- 把调整和更新后的预览一起存进 [DNG 副本](docs/writing.md)。`convert` 默认保留原始感光值，读回核对成功后才用指定文件名保存。选“瘦身”或加 `--lossy`，只有整份文件比无损副本更小时才用有损 JPEG XL。指定 `--distance` 则会按给定距离重新做有损压缩。
- 点[“相机”](docs/camera-look.md)让照片接近内嵌预览的效果，再按自己的喜好微调。把调整存成[配方](docs/batch.md)，用 `batch` 就能套用到整个文件夹。暗房批量导出时会跳过出错的照片，提示哪些照片需要重试。
- [合成 2–15 张拜耳原片](docs/burst.md)，用等曝光连拍降噪，或用包围曝光保住高光。单张照片也能用 `denoise` 降噪。结果可以存成 DNG 继续调整。
- 导出带增益图的 [Ultra HDR JPEG](docs/ultra-hdr.md)。支持的屏幕能显示更亮的高光，普通看图软件仍能看到标准 JPEG。还可以[导出相机配置](docs/camera-profiles.md)，或用外部 DCP 文件显影。
- 暗房首页适配笔记本窗口，断网时会标出哪些样片需要联网。有一张样片点开就能直接查看原始感光值。修复了在 Chrome 中连续打开多张大图时暗房可能崩溃的问题。
- 在浏览器和 Node.js 中用 [JavaScript](js/README.md) 读取、显影照片。MoonBit 程序也能单独[编解码无损 JPEG 码流](docs/components/sof3/README.md)。
- **同一张照片默认显影的颜色可能会变。** 现在先把各个显示矩阵的白点响应对齐到 D50，再混合矩阵。257 份测试文件中有 [81 张的默认 RGB 输出发生变化](tools/regress_display.tsv)，原始感光值不变。
- 读取 8 位有损 JPEG XL 的 CFA 或 LinearRaw 主图时，浮点值转整数改用[蓝噪声抖动](docs/jpeg-xl-limits.md)，原始感光值与 0.5.2 相比最多差 1 级。无损整数和已显影预览不受影响。
- 拉直照片后再旋转或镜像，重新打开时也能恢复完整的裁剪框，按固定比例裁剪时可以保留更多画面。
- 羽化或重叠的蒙版调整局部阴影、高光时，亮度渐变不再出现明暗反转，沿用旧配方导出的 8 位和 16 位成片都可能变化。
- `develop` 输出 `.jpg` 或 `.jpeg` 时，不加 `--ultra-hdr` 就能生成普通 sRGB JPEG。为让浏览器能打开成片，命令行和暗房导出普通或 Ultra HDR JPEG 时，裁剪和缩放后的每条边最多 65,500 像素。
- 大疆 Osmo Action #3214 的预览虽然标成了 4:2:0，现在也能按实际的 [NV16 布局](docs/auxiliary-images.md)提取，`check` 会提示标签与布局不符。
- SIGMA sd Quattro #6757 的[前向矩阵虽然秩不足，但通过了 D50 白点检查](docs/camera-profiles.md)，现在用 `--camera-profile Monochrome` 或 `--camera-profile 6` 都能显影成黑白照片。
- MoonBit 调用方可以直接构造 `DngError`。调用 `RawImage::scene` 时可选传 `linear=true`，保留超出相机白点的高光。暗房检查接口报告 `DngError` 时会同时提供 `errorCode`。
- **命令行退出码有变动。** 和 0.5.2 相比，`develop --exposure 17`、`--exposure nan` 等无效数值会在读图前报错，退出码从 1 改为 2。`--sample` 超出照片实际读数范围时，退出码也从 1 改为 2。这个上限需要读图后才能确定。经典 TIFF 格式的输入超过 512 MiB 时从 2 改为 1。脚本可用 2 判断命令有误，用 1 判断文件或处理过程出错。

## 0.5.2 · Phone DNGs and embedded previews · 手机原片与内嵌预览

- Open and develop OnePlus 10 Pro 5G photos that used to fail because the camera wrote too few values in its calibration matrices. Run `check` to see which matrices moondng skipped.
- Extract [embedded previews](docs/auxiliary-images.md) from more phones. This includes JPEG previews from Xiaomi 14 Ultra, 15 Ultra and 17 Ultra, POCO X8 Pro, OPPO Find X8 Pro, OnePlus 13, Samsung Galaxy S23 and S24+, and NV21 previews from Galaxy S9, S9+, S10, S21 and S22 Ultra.
- Keep using a [camera profile](docs/camera-profiles.md) when an optional color table is damaged. moondng warns and skips only the affected table or the set that must be used together. If the calibration itself is unusable, you can still extract the sensor values with `raw` and develop with another valid profile when available.

- 一加 10 Pro 5G 的部分照片以前因为标定矩阵缺少数值而打不开。现在可以正常打开和显影，用 `check` 能看到跳过了哪些矩阵。
- 恢复更多手机的[内嵌预览](docs/auxiliary-images.md)。小米 14 Ultra、15 Ultra、17 Ultra、POCO X8 Pro、OPPO Find X8 Pro、一加 13、三星 Galaxy S23 和 S24+ 可以提取此前读不出的 JPEG 预览。三星 Galaxy S9、S9+、S10、S21 和 S22 Ultra 可以提取 NV21 预览。
- [相机配置](docs/camera-profiles.md)中的可选颜色表损坏时，moondng 会给出提示，只跳过损坏的表或必须配套使用的那组表。即使标定本身无法使用，仍能用 `raw` 提取传感器原值。有其他有效配置时，也可以换一套显影。

## 0.5.1 · More phone and camera DNGs, faster first previews

- Open Xiaomi 14 Ultra and OPPO Find X8 Pro files with nonstandard camera tone curves. Keep ordered points within range even when the endpoints differ from the specification. If points are out of order, ignore just the curve. Run `check` to see which point caused the warning.
- Open iPhone 17 Pro Max and Samsung Galaxy S24 Ultra (50 MP) photos that previously failed on bright highlights. RAW export preserves the full values from a 16-bit JPEG XL stream even when the DNG declares 9–15 bits. When developing the photo, an index beyond the linearization table uses its last entry. [Details and limits](docs/jpeg-xl-limits.md)
- Open files from Adobe Project Indigo and the DJI Mavic 2 Pro when the camera leaves the crop size undefined. Recover only the missing dimensions. An explicit zero-sized crop still fails.
- Repair marked bad pixels in monochrome images such as Leica Q2 Monochrom DNGs. This also covers rows, columns and rectangular defects. [Reproduce the comparison](tools/verify_mono_bad_pixels.py)
- Show the first preview sooner in the browser. The darkroom starts with one worker, then brings the others online. It reuses corrected sensor rows while keeping the same order of operations for Bayer previews.
- Read single-frame JPEG XL images with animation timing, embedded previews or supported extra channels. Accept unsigned 8-bit and 16-bit Deflate strips and tiles with a compatibility warning. Handle missing optional fractions, BYTE orientation tags and small highlight overshoots in lossless JPEG (SOF3).

## 0.5.0 · Offline photo editor and reusable RAW tiles

[Open the darkroom](README.md#offline-darkroom) · [Try a scene tile](examples/scene/main.mbt) · [实测与复现](docs/verification.md)

### Offline editing

- Replace the browser demo with a [local editor](docs/studio.md). Open several DNGs, set white balance from a gray patch, crop, reduce noise and apply brushed or graduated adjustments. Compare edits at actual pixel size or inspect the sensor, demosaicing and color stages separately.
- Export one photo or a selection as JPEG, 8/16-bit PNG or PPM. JPEG keeps selected capture settings and omits GPS and body serial numbers. RAW export keeps the uncropped sensor raster.
- Build the editor with `python3 studio/build.py _build/moondng.html`. The default file embeds a Sigma fp DNG. Use `--no-samples` for the smallest download or `--gallery` for [five CC0 photographs](studio/photos/gallery.tsv). The previous `web/` entry point has been retired.

### MoonBit library and CLI

- Building from source now requires `moonc` 1.0.0-rc3 or newer. Check with `moon version --all` and upgrade with `moon upgrade`.
- Read oriented, cropped windows with `RawImage::scene`, reuse float RGB buffers at full size and apply white balance, profiles and exposure with `SceneColor`. Full development keeps double precision through quantization. The new [edit package](edit/pkg.generated.mbti) supports reusable adjustments, masks and strip rendering.
- Decode strips or tiles independently. Pass the complete file to `decode_header`, fetch the ranges returned by `blocks()` and call `decode_block` for each one. One receiver can accept blocks in any order with `put_block`. Samples become available after the last block.
- **CLI change** — `check` now verifies stored main-image digests as well as compatibility. It returns 1 on a mismatch or compatibility issue. A missing digest alone still passes. Use `verify` to require a digest or check the embedded original. Library callers can use `check_dng` or `check_dng_at`.
- Write CLI output to a temporary file beside the destination. Move it into place after a successful write and refuse to overwrite an existing file. Report failed reads, short writes and standard output errors.

### Decoding and rendering

- Raise the image limit to 256 million pixels and cap RAW data at 512 million channel samples. Check compressed strip lengths before allocating the full raster. [A 103 MP GFX 100 test](docs/verification.md#富士-gfx-100) compares the DNG with the source RAF, LibRaw and the Adobe DNG SDK. Available memory and codec limits can be lower.
- Decode paired 12-bit CFA rows in [three Blackmagic DNGs](docs/verification.md#blackmagic-12-位有损-jpeg) and flag their nonstandard lossy JPEG encoding. Validate Deflate trailers and ignore unused floating-point padding outside the image.
- Bundle the [MoonBit JPEG XL decoder](internal/jxl/README.md) derived from suica/jxl 0.1.1. Correct Modular palette deltas, layered color reconstruction and near-black VarDCT rounding. Render XYB previews with an input ICC profile as decoded linear gray or linear sRGB. Read JPEG XL blocks in storage order for all eight codestream orientations, then apply the TIFF orientation once to the assembled image. See [supported streams](docs/jpeg-xl-limits.md) and [licenses](NOTICE).
- **Rendering changes** — Use D55 when both as-shot white tags are absent. Bound extreme chromatic adaptation, skip incomplete optional color tables with a diagnostic and apply opcode offsets and gain planes in the correct units and channels. [Color and correction checks](docs/verification.md#颜色与校正指令交叉验证)
- Reuse Bayer scanlines, lens warp rows and repeated 8-bit LinearRaw colors. Keep the same preview averaging for shadow and dehaze analysis during full-size export. [Measurement methods](docs/benchmarks.md)

## 0.4.0 · Camera profiles, corrections and more sensor formats

[Run the bundled DNG](README.md#try-a-real-dng) · [Camera list](docs/cameras.md) · [How it works · 中文](docs/implementation.md) · [Changes since 0.3.0](docs/dng-coverage.md)

### Rendering defaults and compatibility

- Read full-width lossless JPEG differences in DNG 1.0. Diagnose repeated TIFF tags, nonzero Exif next pointers and malformed optional fields. Preserve usable images and check 16-byte scanner digests stored as UNDEFINED. The offline darkroom shows the affected field next to each warning. [Eleven additional camera and scanner files](docs/verification.md#额外相机回归) · [Issue #48](https://github.com/molang163/moondng/issues/48)
- Read signed capture rationals and rational noise coefficients. Drop an invalid GPS fix when both coordinates are out of range. Treat a baseline exposure of 0/0 as zero before applying the profile offset. Report each recovery.
- Ignore a broken directory link inside a numeric tag only when it cannot lead to another image. Reject ambiguous overlaps to avoid exporting the wrong sensor.
- Accept padded version fields and empty optional tags with a warning. Ignore invalid descriptive hints on a per-field basis. A damaged embedded ICC profile fails when explicitly selected. Required tags, truncated versions and unsafe offsets still fail.
- Keep neutral brightness at zero saturation in camera hue/saturation and look tables. Report each corrected table.
- **Changed default rendering.** Apply a selected SDR camera look table or tone curve and its accompanying RGB tables to display output. Pass `--look off` or `look=false` to skip the look. HDR profiles, linear output and PFM still require opt-in. [Profile controls](docs/camera-profiles.md)
- Balance against the largest camera-neutral component. Limit SDR camera channels before color conversion and preserve white under negative camera baseline exposure. These corrections also apply with the look off. Keep manual exposure linear. [Issue #45](https://github.com/molang163/moondng/issues/45)
- Open LG Nexus 5X DNGs with Orientation 9 in stored order. Keep the original tag, report the unknown value in `check` and require 1–8 for a manual override.
- Compare file and reader versions with the [DNG 1.7.1.0 compatibility rules](docs/dng-coverage.md#appendix-a--backward-compatibility--向后兼容). Use `moondng check FILE`, `Metadata.compatibility` or the offline darkroom. Report discrepancies without losing usable main images. [Issue #43](https://github.com/molang163/moondng/issues/43) · [Real-file checks](docs/verification.md#读取兼容性)
- Reject overlapping masked areas, diagnose missing black estimates and expose JPEG XL settings per layer. Decode linearization tables with more than 65,536 entries on wide samples.
- Add `RawImage::mosaic_site` for trimmed CFA coordinates. Correct the filter color shown by the probe after trims and avoid assigning a unique site through an early warp.

### Metadata, attachments and auxiliary images

- Read [Exif, TIFF/EP, GPS, IPTC, noise models, statistics and sequence data](docs/metadata.md). List and extract tags, including XMP, MakerNote and private IFDs. Recover embedded RAW and THM files and check all three DNG digest tags in MoonBit. Use the new CLI commands or the offline file panel.
- Apply default user crops to development, aligned layers and probes. Fix fractional crop rounding at pixel boundaries. Preserve unknown lens apertures, interrupted GPS fixes and Exif directories with a second link from the image chain. [Evidence](docs/verification.md#元数据与原件)

- List, select and export [auxiliary DNG images](docs/auxiliary-images.md) in the library, CLI and offline darkroom. Develop enhanced or reduced RAW layers and composite aligned masks as RGBA or over black or white. [Issue #39](https://github.com/molang163/moondng/issues/39)
- Decode shared JPEG tables, subsampled YCbCr previews, progressive and arithmetic DCT, and hierarchical LinearRaw. Add dual-channel camera support. Check [118 auxiliary images and synthetic edge cases](docs/verification.md#附加图像).

### Camera color, corrections and reconstruction

- Develop [embedded camera profiles](docs/camera-profiles.md), including custom and triple illuminants, HDR hue maps and ProfileGainTableMap2. Choose a profile by name or index. The optional look applies the camera's color tables, curve and semantic masks. [Issue #37](https://github.com/molang163/moondng/issues/37)
- Add embedded ICC input transforms, floating-point PFM output and the corresponding library APIs. The offline darkroom supports profile and ICC selection. [Verification and limits](docs/verification.md#相机配置与颜色)

- Apply all 14 DNG opcode types in order at their applicable stages, including per-plane warps, trims, table mapping, repeated Bayer repairs and row/column corrections. Read the [limits](docs/dng-coverage.md#7--opcode-processing--校正指令) before processing large images. [Issue #35](https://github.com/molang163/moondng/issues/35)
- Report the default and required-only plans in `info` and the library. The darkroom shows active corrections and tracks source coordinates through trims and warps.
- Decode Ricoh GR II #1955 with its required pre-linearization vignette correction. Fujifilm #2644 now applies optional linear-light vignetting by default. Its RAW export and `--lens off` output are unchanged. [Verification](docs/verification.md#校正指令与坐标)

- Develop monochrome LinearRaw, X-Trans, staggered and multicolor CFA, multiple readings per site and multichannel LinearRaw. Check `meta.bayer.is_bayer()` before using a Bayer-only algorithm. New enum cases are `XTrans` and `OtherCFA`. [Issue #33](https://github.com/molang163/moondng/issues/33)
- Apply larger black repeat tables, column and row deltas, fractional crop and pixel scaling. Select a reading with `--sample N` or opt into the camera's `--best-quality` size. The offline darkroom, split view and probe follow the sensor and size.
- Verify three real monochrome cameras and one X-Trans camera against LibRaw. Compare [additional layouts and multichannel projection](docs/verification.md#单色与非拜耳阵列) with synthetic references.

### Storage and compression

- Decode unsigned 17–32-bit and floating 16/24/32-bit main images, Deflate with all seven DNG predictors, separate planes and sub-tile blocks. Support BigTIFF with exact random reads for large files. [Issue #31](https://github.com/molang163/moondng/issues/31)
- Expose `RawImage.data`, `value_at`, `inspect_dng_at` and `decode_at`. Preserve full unsigned bad-pixel markers. The legacy sample view is empty for wider formats. CLI and darkroom exports use little-endian uint16, uint32 or float32 according to the source. [Export formats](docs/guide.md#raw-sample-formats)
- Decode selected IEEE binary16 JPEG XL paths. Reject single-row Gabor filters across multiple samples in any frame before they can silently change the output. [Remaining JPEG XL limitations](docs/jpeg-xl-limits.md)
- Verify [HDRMerge floats and six renderings](docs/verification.md#浮点与分块存储), repacked layouts, sparse files above 4 GiB and half-precision JPEG XL in CI.

- Open 8-bit RGB LinearRaw DNG main images using lossy JPEG compression
  34892. Decode self-contained SOF0 and SOF1 strips and tiles in MoonBit.
  `raw` exports reconstructed RGB codes before the camera curves.
  [Issue #27](https://github.com/molang163/moondng/issues/27)
- Apply `OpcodeList2` MapPolynomial operations in file order with GainMap
  before white balance. `info` reports `polynomial_count`. The darkroom
  identifies the codec and explains the exported values.
- Check both RGB8 and the LibRaw unpack domain for two CC0 files, with
  separate tests for damaged main images, repacked strips and offline export.
  [Verification](docs/verification.md#有损-jpeg-主图) · [Benchmarks](docs/benchmarks.md)

- Read lossless and lossy JPEG XL (`52546`) integer Bayer and RGB LinearRaw from self-contained strips and tiles. Preserve the original encoding, including right-aligned Samsung codes. Handle progressive and reference-only frames in stills. The pure MoonBit dependency [suica/jxl 0.1.1](docs/sources.md#jpeg-xl) is used under MIT. [Issue #29](https://github.com/molang163/moondng/issues/29)
- Restore row and column interleaving across blocks for every supported codec. Accept empty SHORT linearization tables and check the white level after expansion. Report the JPEG XL precision separately from TIFF precision in `info` and in the offline darkroom.
- Compare four JPEG XL main images and one enhanced image against `djxl`. Regression tests cover D50 Absolute, HLG black, ICC, non-255-nit XYB and cross-backend decoding. [Results and known limitations](docs/verification.md#jpeg-xl-主图) · [Timing and memory](docs/benchmarks.md#jpeg-xl).

### Regression coverage

The [verification guide](tools/README.md) lists the commands for these checks. Camera IDs refer to the public CC0 inputs. Modified copies and synthetic cases are marked separately.

| What went wrong | Repair and verification |
| --- | --- |
| Bright neutrals turned pink on #4169. | Anchor camera white at first saturation and preserve it through display processing. The default render went from 832 pink blocks out of 832 bright blocks to zero. [White comparison](tools/verify_chart.py) · [Measurement](docs/verification.md#显影白点与基准曝光) |
| A modified #3009 used the adjacent row for 32 pixels at a fractional crop edge. | Preserve exact boundaries when rounding. The largest error dropped from 2,518 RGB16 codes to at most half a code. [Crop comparison](tools/verify_user_crop.py) |
| Interpreting the chroma in the #5140 preview as centered changed 1,207,747 values. | Honor the declared sample positions and compare the full previews. [Auxiliary comparison](tools/verify_auxiliary_photos.py) |
| An Exif directory on #4354 appeared through two links. #2915 repeated a tag and had bytes in place of a zero end pointer. | Identify shared directories, keep the last entry, report anomalies and retain cycle and range checks. [Directory regressions](metadata_tags_wbtest.mbt) · [Photo checks](tools/verify_metadata.py) |
| A DNG 1.0 camera used nonconstant 16-bit JPEG residuals. | Read the signed residuals in all 192 tiles of #3229. The 12,000,000 values matched LibRaw. [JPEG regressions](jpeg_wbtest.mbt) |
| Two DJI files used extra version bytes or an empty opcode list. A Sigma profile changed the brightness of gray pixels. | Read the first four version bytes, treat the empty optional list as absent and normalize the affected table entries. Compare all 98,661,120 stored values with LibRaw and every output pixel with the Adobe SDK. [Results and remaining differences](docs/verification.md#额外相机回归) |
| The YI M1 wrote a baseline exposure of 0/0. | Use zero before applying the profile offset. In the Adobe SDK, changing #2055 to 0/1 left every RGB16 value unchanged. A 1/1 control changed 60,098,007 values. [Exposure controls](docs/verification.md#额外相机回归) |
| A Redmi Note directory link pointed into a matrix. A damaged tag count in a test file could also hide a larger main image. | Read all 13,128,960 samples on #3974 and match LibRaw. Reject the ambiguous test file before writing output. [CLI regression](tools/test_cli.py) |
| A synthetic 65,539-entry linearization table exceeded the old index limit. | Read a 16-bit entry using the full input code. Check 17-bit CFA and 32-bit planar RGB, including values beyond the table. [Storage layouts](tools/verify_layouts.py) |
| A synthetic JPEG XL image ended in a single filtered row with errors up to 53,824 codes. | Reject affected Gabor frames before rendering. Keep valid single-row cases. [Limit and reproducer](docs/jpeg-xl-limits.md) |
| Repacking a strip above 4 GiB could hide where padding or a short last strip ended. | Check byte ranges against the original BigTIFF source. [Sparse-file checks](tools/verify_bigtiff.py) |

## 0.3.0 · RGB LinearRaw

Published 2026-12-22 at 15:47 UTC · [Mooncakes 0.3.0](https://mooncakes.io/docs/molang163/moondng@0.3.0) · [Source](https://github.com/molang163/moondng/tree/a04b5ee0f2f6f2003720fa557fc6037504510158) · [Installation checks](docs/verification.md#mooncakes-030)

[Camera RGB](https://github.com/molang163/moondng/pull/17) · [Profile gain](https://github.com/molang163/moondng/pull/18) · [JS storage and offline darkroom](https://github.com/molang163/moondng/pull/19)

- Read integer RGB LinearRaw, including big-endian tiled ProRAW, interleaved
  SOF3 with row restarts and separate black and white levels. Export the
  original RGB codes and bypass Bayer interpolation. [Issue #13](https://github.com/molang163/moondng/issues/13)
- Read page-aligned SOF3 tiles with nonzero trailing padding on the DJI
  FC9287. Require the end marker directly after the decoded scan.
  [Issue #22](https://github.com/molang163/moondng/issues/22)
- Apply ProfileGainTableMap v1 in linear reference RGB at the prescribed
  position in the pipeline. Compare with `--profile-gain off` or use the
  darkroom switch. Warn when #6734 exceeds its nominal SOF3 precision.
- Use `raw.sample_at(x, y, plane=0)` or `@dng.Samples`. JS now stores
  16-bit samples as pairs of bytes so a 50 MP RGB file can be read on V8.
  JS callers using a concrete `FixedArray[UInt16]` or array slices must
  update their code. Other backends retain that type as an alias.
- Show the current histogram side, mark pure black and white without
  affecting exports, and keep split labels short on narrow photos.
- Fix local file reads in WebKit by transferring bytes to the worker. Test
  real downloads in Firefox and WebKit in addition to Chromium.
- Verify seven RGB originals against LibRaw and a separate pixel pipeline.
  Compare four full-color references across four simulated Bayer patterns,
  including a scene where Malvar has less chroma error than AHD.

## Module 0.2.0 · [Bayer engine](https://github.com/molang163/moondng/pull/12)

This intermediate stage was not published separately to Mooncakes.

### Decoding and development

- Decode Huffman lossless JPEG SOF3 in MoonBit, including row restarts,
  multiple scans, old DNG category 16 and padded edge tiles. Decode packed
  8–16 bit strips and tiles. Report the first SOF3 frame and scan parameters.
  [Issue #10](https://github.com/molang163/moondng/issues/10)
- Preserve stored sensor codes separately from linearized values. Apply
  bad-pixel repair, Bayer and RGB gain maps, radial vignetting correction and
  radial distortion in the camera's specified order.
  [Issue #11](https://github.com/molang163/moondng/issues/11)
- Add Malvar and adaptive homogeneity-directed demosaicing, dual-illuminant
  interpolation, manual temperature and tint, SDR hue/saturation maps,
  midtones, saturation and optional green highlight estimation.
- Decode short JPEG differences with an eight-bit prefix table. Share cubic
  sampling positions across channels with identical distortion curves.
  [Paired measurements and reproduction](docs/benchmarks.md)

### Darkroom and library

- Compare A and B at the same zoom, inspect the histogram, pick a neutral
  patch, undo and redo, pan and pinch, and export a full-resolution 16-bit PNG.
  Build a single offline HTML file with zero, one or four embedded originals.
- Use `RawImage::source_position` for coordinates after lens correction and
  `EditPreview` for interactive edits without replacing the export buffer.
- Default rendering now uses available camera calibration and optical
  corrections. To reproduce 0.1.0 on its seven fixtures, pass
  `--profile single --lens off --hue-sat off`. Required opcodes stay enabled.
  Library users constructing metadata or images directly should check the
  [changed fields and signatures](pkg.generated.mbti).

### Regression coverage

| Case | Fix and evidence |
| --- | --- |
| #1022 and #1024 encode the same Canon frame in a strip and 384 tiles. | Match each against LibRaw, then compare the stored arrays and linear 16-bit Malvar images byte-for-byte. |
| #2649 and #2599 have uncompressed previews and compressed main images. | Verify the full sensor against LibRaw. Damage a final tile with its preview intact in [real-file tests](tools/verify_render.py). Keep #7317 as a lossy rejection. |
| #2599 stores zero crop origin as two 0/0 rationals. #7823 and #7273 include bytes after JPEG EOI. | Limit the crop exception to that paired value. Check bounded padding after a complete scan. [JPEG tests](jpeg_wbtest.mbt) |
| A small malformed JPEG could trigger a large allocation. TIFF field values and previews could be read as samples. | Validate scan headers before allocation and check intervals for image segments, fields and directories. [Layout tests](tiff_wbtest.mbt) |
| #5140 declares fewer bytes than the full sensor rows. | Accept the narrowly defined single-strip layout ending exactly at EOF. Expose the recovery in metadata. |
| #1043 has clusters of dead sites. #1052 and #3876 carry coordinate lists. | Find intact same-phase neighbors without reusing repaired values. [Bad-site tests](bad_pixels_wbtest.mbt) |
| #4898 and #3009 put RGB gain and warping in different orders. | Keep the instruction order and verify both against [independent rendering](tools/render_reference.py). |
| Scaling sensor codes and white level together could flip AHD votes at ties. | Account for roundoff in threshold comparisons. [AHD tests](ahd_wbtest.mbt) |
| #915 required lens processing clipped estimated green a second time. | Preserve eligible estimates at the lens ceiling. Check changed pixels against the original clipping mask in the [chart test](tools/verify_chart.py). |
| A frozen comparison could report the edited side's sensor coordinates. A slider returning to its initial value could leave a draft visible. | Keep the two geometries separate, finish edits on pointer release and test full exports and history in [offline Chrome](tools/test_browser.py). |

See the [camera results](docs/verification.md) and [current scope](README.md#scope).

## 0.1.0 · first working baseline

[Mooncakes 0.1.0](https://mooncakes.io/docs/molang163/moondng@0.1.0) · [Source at the end of phase one](https://github.com/molang163/moondng/tree/e8938f9d4c47e62015af42ca24648100437f16e6).

### Added

- Classic TIFF and DNG metadata, primary CFA selection, single and multiple
  16-bit strips, full sensor export and camera JSON inspection.
  [Issue #1](https://github.com/molang163/moondng/issues/1) · [PR #2](https://github.com/molang163/moondng/pull/2)
- Double-precision normalization, bilinear reconstruction, as-shot white balance,
  camera transforms, exposure, crop, orientation and 8/16-bit RGB PNG and PPM.
  [Issue #3](https://github.com/molang163/moondng/issues/3) · [PR #4](https://github.com/molang163/moondng/pull/4)
- Offline Wasm-GC darkroom, precise sensor cursor, JS adapter, four-backend
  output checks and a CLI benchmark. [PR #5](https://github.com/molang163/moondng/pull/5)
- A runnable MoonBit pixel probe, bilingual instructions and a [measured
  comparison](https://github.com/molang163/moondng/blob/e8938f9d4c47e62015af42ca24648100437f16e6/docs/verification.md) on public CC0 inputs.
- Camera coverage for all four Bayer layouts, including the Pixel 2 XL's
  four distinct fractional black levels and the HUAWEI AUM-L29's GBRG pattern.

### Regression coverage

| Input or failure mode | Handling and test |
| --- | --- |
| An uncompressed preview could be mistaken for a compressed primary image. | Select by image role first. Version 0.1.0 rejected the two compression-7 photos. Version 0.2.0 decodes them. |
| A strip within the file can still point inside a directory. | Check directory intervals, with [overlap fixtures](tiff_wbtest.mbt) for the preview and raw IFD. |
| Nonstandard interleaving or scaling would silently scramble image geometry. | Reject non-unit SubTileBlockSize, RowInterleaveFactor, ColumnInterleaveFactor and DefaultScale in [layout tests](tiff_wbtest.mbt). |
| BaselineExposureOffset was omitted from the profile exposure. | Add it to BaselineExposure. The [profile exposure test](tiff_wbtest.mbt) covers signed offsets. |
| A module worker failed when opening the local HTML directly. | Embed a classic worker and [open both generated files in offline Chrome](tools/test_browser.py). |
| [Linear preview looked too dark](https://github.com/molang163/moondng/issues/7) when compared to the downloaded PNG. | Apply the sRGB transfer only for display. [Reopen each PNG](tools/test_browser.py) and compare sampled canvas pixels, including linear export. |
| Reopening invalid data could leave callers with old image state. | Clear state on every load and [verify empty exports after a truncated input](tools/verify_backends.mjs). |

See [supported inputs and limitations](README.md#scope) before processing a new camera format.
