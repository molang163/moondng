# DNG 1.7.1.0 coverage · 标准覆盖表

**This product includes DNG technology under license by Adobe.**

[English scope](../README.md#scope) · [中文范围](../README.zh-CN.md#支持边界) · [Camera tests / 实拍验证](verification.md) · [Reproduce / 复现](../tools/README.md)

This table compares [0.3.0](https://github.com/molang163/moondng/tree/a04b5ee0f2f6f2003720fa557fc6037504510158) with [0.4.0](https://github.com/molang163/moondng/tree/v0.4.0). Later changes are marked in the relevant rows. See [DNG writing](writing.md) for the writer. Metadata-only hints, optional transforms and known limitations are identified separately. A successful decode or compatibility check does not certify the whole file.

本表对照 0.3.0 和 0.4.0，逐项说明读取、显影和提取数据的范围。后续变化在相应行标明，另见[写出 DNG](writing.md)。成功解码或通过兼容性检查都不能证明整份文件合规。

| Key / 标记 | Meaning / 含义 |
| --- | --- |
| **0.3.0** | Published, within the stated limits · 已发布，以本行限制为准 |
| **0.4.0** | Added or changed in this version · 此版本新增或调整 |

The last column links to tests in this checkout. Run `moon test coverage_wbtest.mbt --target wasm` for the boundary cases added here. The [tools guide](../tools/README.md) lists inputs for the independent checks. A link shows a tested case, not every possible combination. Resource limits are moondng policies.

最后一列链接到仓库中的测试。运行 `moon test coverage_wbtest.mbt --target wasm` 可复核本表补测的边界。外部对照所需的文件和命令见[工具说明](../tools/README.md)。每行只列代表性用例。内存、条目数等上限由本实现设置。

Page numbers refer to the [PDF][spec] on [Adobe’s download page][adobe]. The [JPEG XL table][jxl] includes CFA (32803). See the [current limits](jpeg-xl-limits.md) and [regression tests](verification.md#jpeg-xl-主图).

页码以 [Adobe 下载区][adobe]的 [1.7.1.0 PDF][spec] 为准。[第 21 页][jxl]明确列出 JPEG XL 的 CFA 类型（32803）。另见[当前限制](jpeg-xl-limits.md)和[回归测试](verification.md#jpeg-xl-主图)。

## Preface and 1 · 前言与引言 · pp. 9–12

DNG builds on TIFF 6.0 and TIFF/EP. The introduction explains RAW capture and interchange. The 1.7 and 1.7.1 changes are tracked below. Native CR3, NEF and ARW are separate formats. An original file embedded in a DNG is covered by chapter 4.

DNG 以 TIFF 6.0 和 TIFF/EP 为基础。引言说明传感器数据和交换格式的用途。下表包含 1.7 和 1.7.1 的变更。直接解码 CR3、NEF、ARW 等其他格式不在项目范围内，但 DNG 内嵌原文件的处理仍列入第 4 章。

## 2 · File structure and image roles · 文件结构与图像用途

| PDF | 0.3.0 | Changes in 0.4.0 / 0.4.0 新增或调整 | Tests / 复核 |
| --- | --- | --- | --- |
| 13 | Byte-based input, Classic TIFF II/MM, IFD links, SubIFD trees, strips and tiles · 按内容读取，支持大小端、目录树、条带和分块 | **0.4.0** · Accept DNG in .TIF/.TIFF files in the browser too · 网页也可选用 TIF/TIFF 后缀的 DNG | [tiff](../tiff_wbtest.mbt) · [raw](../raw_wbtest.mbt) · [browser](../tools/test_browser.py) |
| 13–14 | Preserve masked borders on raw export, use the active area for rendering, repair selected defects · 原值保留遮光边，显影使用有效区，可修复部分坏点 | **0.4.0** · Validate MaskedAreas and apply OpcodeList1 bad-pixel repairs · 校验遮光矩形，按第一张指令表修补坏点 | [raw](../raw_wbtest.mbt) · [sensor_hints](../sensor_hints_wbtest.mbt) · [bad_pixels](../bad_pixels_wbtest.mbt) |
| 14 | Selected TIFF/EP and camera fields in IFD0 · 首目录中的部分相机信息 | **0.4.0** · [Exif, TIFF/EP, GPS, IPTC, XMP bytes, private IFDs and opaque MakerNotes](metadata.md) · 拍摄信息、数据包和私有目录，厂商备注按原文提取 | [metadata](../tools/verify_metadata.py) · [capture](../capture_wbtest.mbt) |
| 14–16 | Primary profile and a subset of opcodes · 主配置及部分校正指令 | **0.4.0** · Additional profiles, selection by name or index, all 14 opcode types within the limits in chapter 7 · 附加配置、按名称或序号选择、第 7 章的 14 种校正指令，限制见下文 | [profiles](../tools/verify_profiles.py) · [warp](../tools/verify_warp.py) · [opcodes](../tools/verify_opcodes.py) |
| 16 | Integer RAW only · 仅整数主图 | **0.4.0** · Finite FP16/24/32, unassociated alpha and proxy dimensions · 有限浮点、非预乘透明度和代理图原始尺寸 | [storage](../tools/verify_storage.py) · [auxiliary](../tools/verify_auxiliary.py) · [auxiliary_info](../auxiliary_info_wbtest.mbt) |
| 16–18 | Auxiliary IFDs are skipped during main-image selection · 选主图时跳过附加图像 | **0.4.0** · [Preview selection, depth, enhanced RAW, semantics and alignment](auxiliary-images.md) · 选择预览、读取深度和增强图、对齐并合成蒙版 | [auxiliary](../tools/verify_auxiliary.py) · [auxiliary_photos](../tools/verify_auxiliary_photos.py) |
| 18–19 | 32-bit offsets · 32 位偏移 | **0.4.0** · BigTIFF II/MM, 64-bit counts, offsets, types 16–18 and bounded [random reads](../random_access.mbt) · 大小端、64 位目录、计数、偏移和按需读取，累计 512 MiB 上限 | [random_access](../random_access_wbtest.mbt) · [bigtiff](../tools/verify_bigtiff.py) |

## 3 · TIFF tags and codecs · TIFF 标签与编码

| PDF · Field / 字段 | 0.3.0 | Changes in 0.4.0 / 0.4.0 新增或调整 | Tests / 复核 |
| --- | --- | --- | --- |
| 20 · `NewSubFileType` | Largest CFA or LinearRaw IFD with value 0 or absent · 选取面积最大的全分辨率 RAW 主图 | **0.4.0** · Primary/reduced and alternative previews (1, 0x10001), transparency (4, 5), depth (8, 9), enhanced (16), semantic (0x10004) · 各类预览及附加图像 | [cli](../tools/test_cli.py) · [auxiliary](../tools/verify_auxiliary.py) |
| 16, 20 · `BitsPerSample`, `SampleFormat` | Equal unsigned 8–16 bits, MSB-first packing at 9–15 bits · 各通道等位深，非整字节高位在前 | **0.4.0** · Unsigned 17–32 bits and FP16/24/32. Equal precision and format per plane · 每平面位深和类型须相同 | [raw](../raw_wbtest.mbt) · [numeric](../numeric_wbtest.mbt) |
| 20 · `Compression` 1 | Uncompressed strips and tiles · 未压缩条带与分块 | **0.4.0** · Wide and floating samples, separate planes · 高位深整数、浮点及分平面 | [layouts](../tools/verify_layouts.py) · [storage](../tools/verify_storage.py) |
| 18–22 · [Previews](auxiliary-images.md) · 1, 7, 8, 34892 | Skipped · 跳过 | **Current** · TIFF 8/16-bit YCbCr and WhiteIsZero, RGB JPEG, lossy JPEG and integer Deflate. Warn on nonstandard layouts · 可提取未压缩 YCbCr 和白零灰度、RGB JPEG、有损 JPEG 和整数 Deflate，非标准布局会提示 | [preview_color](../tools/verify_preview_color.py) |
| 20–21 · 7 | Huffman lossless JPEG SOF3, 1–4 components, 1×1 sampling, predictors 1–7, point transform, multiple scans, whole-row restarts · 无损，限整行重启 | **0.4.0** · SOF3 with 1–255 components, 1–4 per scan, whole MCU row restarts and shared tables. SOF0 for 8-bit BlackIsZero and YCbCr previews, SOF3 with chroma subsampling at higher precision · 无损支持多分量、整行重启及共享表。8 位灰度及 YCbCr 预览用基线编码，高位深 YCbCr 支持无损色度子采样。**Current** · Wider SOF3 frames retain unscaled codes. For 9–15 bit TIFF, highlights may exceed the nominal maximum by up to 1/32 of the code range · SOF3 精度可高于 TIFF 位深，原值不缩放。9–15 位 TIFF 允许高光超出标称上限，余量为码域的 1/32 | [jpeg](../jpeg_wbtest.mbt) · [jpeg_tables](../tools/verify_jpeg_tables.py) · [preview_color](../tools/verify_preview_color.py) |
| 18, 21–22 · 8 and `Predictor` | No Deflate · 无 Deflate 解码 | **0.4.0** · Unsigned 32-bit and floating RAW, planar or chunky, predictors 1, 2, 3 and 34892–34895 by type. Also transparency, depth and semantic masks. **Current** · Report and decode nonstandard 8- and 16-bit unsigned Deflate RAW · 主图整数和浮点按类型还原差分，另支持透明度、深度及语义蒙版。**当前版本**可读取不合规范的 8 位和 16 位无符号整数 Deflate 主图并提示 | [layouts](../tools/verify_layouts.py) · [storage](../tools/verify_storage.py) · [auxiliary](../tools/verify_auxiliary.py) |
| 18, 21 · 34892 | No lossy JPEG · 无有损 JPEG 解码 | **0.4.0** · 8-bit LinearRaw with sequential, progressive, arithmetic and hierarchical DCT, planar, interleaved and shared tables. 8-bit semantic masks require baseline · 8 位 LinearRaw 的顺序、渐进、算术和分层 DCT，分平面、交错、共享表。8 位语义蒙版限基线编码 | [linear](../tools/verify_linear.py) · [dct_modes](../tools/verify_dct_modes.py) · [hierarchical](../tools/verify_hierarchical.py) · [semantic_masks](../semantic_masks_wbtest.mbt) |
| 18, 21–22 · 52546 | No JPEG XL · 无 JPEG XL 解码 | **0.4.0** · Unsigned 8–16 bit and a binary16 subset, including enhanced and preview IFDs. [Frame, color and integrity limits](jpeg-xl-limits.md) · 8–16 位整数及部分半精度，含增强图与预览。帧组合、色彩与完整性检查有限制 | [jxl](../tools/verify_jxl.py) · [jxl_half](../tools/verify_jxl_half.py) · [jxl_previews](../tools/verify_jxl_previews.py) |
| 22–23 · `PhotometricInterpretation` | 32803 with `CFARepeatPatternDim` and `CFAPattern` for the four 2×2 Bayer patterns, or 34892 with interleaved RGB · 四种拜耳排列或交错三通道 | **0.4.0** · Mono and multichannel LinearRaw, X-Trans, staggered and multicolor CFA, multiple readings, separate planes, previews and masks · 单色、多通道、非拜耳和错位阵列、多路读数、分平面、预览和蒙版 | [xtrans](../tools/verify_xtrans.py) · [multicolor](../tools/verify_multicolor.py) · [monochrome](../tools/verify_monochrome.py) |
| 23 · `Orientation` | All eight orientations, including mirrors. Missing values fall back to 1 · 八种方向含镜像，缺失时按 1 处理 | **0.4.0** · Report a missing value, LONG or 9 (stored order). **Current** · Also accept a single BYTE and treat 0 as stored order, with a warning. When IFD 0 lacks the tag, use the raw IFD if present. Overrides accept 1–8 · **0.4.0** 主图方向缺失、LONG 或 9（保持原顺序）时提示。**当前版本**也接受单个 BYTE，值为 0 时保持原顺序，这两种情况都会提示。IFD 0 缺失时可取原图目录中的方向。手动指定限 1–8 | [geometry](../geometry_test.mbt) · [compatibility](../compatibility_wbtest.mbt) · [BYTE/LONG](../coverage_wbtest.mbt) |

`34892` means LinearRaw in the photometric field, lossy JPEG in the compression field and horizontal differencing at stride two in the predictor field. For compression 1 and 7, **0.3.0** accepts only TIFF `Predictor=1` (the default), independent of the SOF3 predictor. JPEG XL permits one or three planes, unsigned 8–16 bits or float16, subject to the image role and the list on [p. 21][jxl].

同一个数字 `34892` 在三个字段中分别表示 LinearRaw、有损 JPEG 和跨两列水平差分。**0.3.0** 对压缩值 1 和 7 只接受 TIFF 默认值 `Predictor=1`，这与 SOF3 内部的预测器相互独立。JPEG XL 限一或三平面、8–16 位无符号整数或 16 位浮点，具体还受图像用途和[第 21 页][jxl]类型清单约束。

**0.4.0** checks the JPEG XL canvas, block lengths and one visible full-size frame. It accepts a 16-bit stream for 9–15 bit TIFF samples only if every decoded code fits. A nonempty lookup table can expand the white level. The decoder accepts non-XYB ICC codes directly and rejects XYB with ICC, animation, extra channels, embedded previews and stream rotation. See [tests and limits](verification.md#jpeg-xl-主图). DNG p. 125 recommends a minimum backward version of 1.7 for the writer. Reading a valid JPEG XL payload with an older declaration is deliberate.

**0.4.0** 在解码前检查 JPEG XL 画布、块长度和唯一的完整显示帧。9–15 位原码放进 16 位码流时逐值检查，查表后白电平可以更高。非 XYB 的 ICC 码流直接取值。XYB 加 ICC、动画、附加通道、流内预览和旋转会报错。第 125 页对写入方建议的最低向后兼容版本为 1.7，读取时允许实拍原片保留较早的版本声明。

**After 0.4.0** the decoder accepts XYB with embedded ICC and returns linear sRGB or linear gray, matching libjxl and Adobe DNG SDK stage 1. It also decodes one-row Gabor filters and finite Modular half-float frames, and rejects incomplete entropy data. The current reader uses TIFF orientation, skips embedded previews and handles extra channels including spot colors. It composites partial and multiple frames onto the canvas and returns the last displayed frame. It scales 9–15 bit streams to the full 16-bit range for 16-bit TIFF output. See the [current JPEG XL limits](jpeg-xl-limits.md).

**0.4.0 之后**支持带内嵌 ICC 的 XYB，按 libjxl 默认输出和 Adobe DNG SDK 第一阶段取线性 sRGB 或线性灰度。也能读取单行 Gabor 和有限的 Modular 半精度帧，熵数据截断时会报错。当前版本按 TIFF 方向显示，跳过内嵌预览，支持专色等附加通道。局部帧和多帧按画布合成，取最后一个显示帧。16 位 TIFF 中的 9–15 位码流映射到 16 位满量程。详见[当前 JPEG XL 限制](jpeg-xl-limits.md)。

**0.4.0** also requires TIFF `Predictor=1` for compression 34892 and 52546. It decodes [#1033](../tools/samples.tsv#L62) and [#1023](../tools/samples.tsv#L66), which **0.3.0** rejects. It still rejects [#7317](../tools/samples.tsv#L13). Its 12-bit CFA uses DCT under compression 7, where lossless JPEG is required.

**0.4.0** 对压缩值 34892 和 52546 也要求 TIFF `Predictor=1`。已能解码 **0.3.0** 无法打开的 [#1033](../tools/samples.tsv#L62) 和 [#1023](../tools/samples.tsv#L66)。[#7317](../tools/samples.tsv#L13) 的 12 位 CFA 主图标为压缩值 7，按规范须用无损 JPEG，实际用了 DCT，仍明确拒绝。

**After 0.4.0** the reader handles the [Blackmagic extension](verification.md#blackmagic-12-位有损-jpeg) for tiled 12-bit CFA images. Each SOF1 row stores two CFA rows in order. `check` reports a `Compression` issue on these files.

**0.4.0 之后**增加了对 [Blackmagic 分块 12 位 CFA](verification.md#blackmagic-12-位有损-jpeg) 的兼容。SOF1 的一行依次存放两行 CFA 数据，`check` 会指出 `Compression` 不符合规范。

[Numeric storage](../numeric.mbt) · [Deflate](../deflate.mbt) · [BigTIFF](../random_access.mbt) · [Independent results / 独立对照](verification.md#浮点与分块存储)

The compatibility report flags a low `DNGVersion` for CFA layouts 6–9 (1.3), floating-point samples, Deflate and lossy JPEG (1.4), or JPEG XL (1.7). A readable image can still be decoded. Like Adobe DNG SDK 1.7.1, moondng rejects a `DNGBackwardVersion` below 1.1 for a non-default active area, 1.2 for non-default sub-tiles or row interleaving, or 1.7 for column interleaving. Column interleaving at 1.7.0 produces a warning about the 1.7.1 requirement.

对于 CFA 排列 6–9（1.3）、浮点、Deflate 和有损 JPEG（1.4）、JPEG XL（1.7），`DNGVersion` 偏低会产生提示，数据有效时仍可解码。与 Adobe DNG SDK 1.7.1 一致，非默认有效区要求 `DNGBackwardVersion` 至少为 1.1，非默认子块和行交错要求至少为 1.2，列交错要求至少为 1.7。列交错声明 1.7.0 时可读取，并提示应为 1.7.1。

[IFD selection / 主图选择](../tiff.mbt) · [Layout / 存储](../metadata.mbt) · [Unpacking / 解包](../raw.mbt) · [SOF3](../internal/ljpeg/decode.mbt) · [DCT](../jpeg_dct.mbt) · [Hierarchy / 分层](../jpeg_hierarchical.mbt) · [JPEGTables](../jpeg_tables.mbt) · [JPEG XL](../jpeg_xl.mbt)

## 4 · DNG tags · DNG 专用标签

All 118 tag definitions on pp. 24–98 are grouped below. Metadata hints are checked and exposed through the library and `info`. A reader cannot infer a missing camera-specific hint from image dimensions alone.

下表按用途列出第 24–98 页的 118 个标签。提示类信息经检查后由库和 `info` 提供。仅凭像素尺寸无法推断缺失的相机提示，例如像素是否为正方形。

### Base tags · 基础标签

| PDF | Tags / 标签 | Status and limits / 阶段与范围 | Tests / 复核 |
| --- | --- | --- | --- |
| 24 | `DNGVersion`, `DNGBackwardVersion` | **0.3.0** · Version 1.x, minimum reader version ≤ 1.7.1.0 and ≤ file version · 检查声明的最低读取版本。**0.4.0** · [Check the minimum against active features](#appendix-a--backward-compatibility--向后兼容) · 依据实际功能核对声明。**Source / 当前源码** · DNGVersion ≥ 1.0, minimum reader ≤ 1.7.1.0. Warn on newer major versions and inconsistent declarations · 按最低读取版本判断，主版本较新或声明矛盾时提示 | [compatibility](../compatibility_wbtest.mbt) · [cli](../tools/test_cli.py) |
| 25 | `UniqueCameraModel`, `LocalizedCameraModel` | **0.3.0** · The former fills in a missing or empty TIFF Model · 前者用于补缺。**0.4.0** · Report both names and check the required ASCII identifier in IFD 0 · 读取两种机型名称，检查首目录必填的 ASCII 机型标识 | [compatibility](../compatibility_wbtest.mbt) · [metadata](../tools/verify_metadata.py) |
| 26 | `CFAPlaneColor`, `CFALayout` | **0.3.0** · RGB order, layout 1 · 仅 RGB 顺序和矩形。**0.4.0** · Pattern up to 64 × 64, 2–7 distinct colors, layouts 1–9 · 最大 64 × 64 周期，2–7 色和全部九种布局 | [multicolor](../tools/verify_multicolor.py) · [two_channel](../tools/verify_two_channel.py) · [64×64](../coverage_wbtest.mbt) |
| 27–29 | `LinearizationTable`, `BlackLevelRepeatDim`, `BlackLevel`, `WhiteLevel` | **0.3.0** · Shared lookup, up to 2×2 black pattern and per-plane white · 共用查表、最大 2×2 黑电平和分通道白电平。**0.4.0** · Wide lookup indices, up to 1,000,000 black entries across planes, unsigned 32-bit ranges, float white defaults to 1 · 查表支持宽索引，各通道黑电平合计最多 100 万项，支持无符号 32 位，浮点默认白电平为 1 | [layouts](../tools/verify_layouts.py) · [sensor](../tools/verify_sensor.py) · [10⁶](../coverage_wbtest.mbt) |
| 28–29 | `BlackLevelDeltaH`, `BlackLevelDeltaV` | **0.4.0** · Signed per-column and per-row corrections relative to ActiveArea · 以有效区为准的有符号行列差量 | [sensor](../tools/verify_sensor.py) · [mosaic](../mosaic_wbtest.mbt) |
| 30 | `DefaultScale`, `BestQualityScale` | **0.4.0** · Default pixel scaling and optional best-quality size before orientation · 先按默认或最佳质量缩放，再修正方向 | [sensor](../tools/verify_sensor.py) · [scale](../scale_wbtest.mbt) |
| 31 | `DefaultCropOrigin`, `DefaultCropSize` | **0.3.0** · Relative to active area, rounded edges · 相对有效区，边界取整。**0.4.0** · Fractional origin and size, area reduction and bilinear enlargement · 小数起点与尺寸，面积缩小、双线性放大。**Current** · Undefined main crop dimensions default per axis · 主图按轴补齐分母为零的尺寸 | [tiff](../tiff_wbtest.mbt) · [sensor](../tools/verify_sensor.py) · [scale](../scale_wbtest.mbt) |
| 31–34 | `CalibrationIlluminant1`, `CalibrationIlluminant2`, `ColorMatrix1`, `ColorMatrix2`, `CameraCalibration1`, `CameraCalibration2` | **0.3.0** · One or two RGB calibrations, 3×3 matrices · 一至两组 RGB 标定。**0.4.0** · Multichannel matrices · 多通道矩阵。**0.4.0** · Custom illuminants · 自定光源。**Current** · [Read nonstandard numeric types and isolate incomplete matrices](metadata.md) · 兼容非标准数值类型，单独忽略不完整矩阵 | [color tags](../color_tags_wbtest.mbt) · [color](../color_wbtest.mbt) · [illuminant](../illuminant_wbtest.mbt) · [profiles](../tools/verify_profiles.py) |
| 34–35 | `ReductionMatrix1`, `ReductionMatrix2` | **0.4.0** · Explicit 3 × N reduction for N > 3 when no forward matrix is used · 无前向矩阵时按指定矩阵降维 | [profile_math](../tools/verify_profile_math.py) · [multicolor](../tools/verify_multicolor.py) |
| 35–37 | `AnalogBalance`, `AsShotNeutral`, `AsShotWhiteXY`, `BaselineExposure` | **0.3.0** · RGB analog balance, neutral or xy white, exposure in EV · 模拟平衡、拍摄白平衡、基准曝光。**0.4.0** · N-channel balance and neutral · 多通道平衡和中性向量。**Current** · Handle [undefined white balance and exposure](metadata.md) · 处理未定义的白平衡和曝光 | [tiff](../tiff_wbtest.mbt) · [color](../color_wbtest.mbt) · [two_channel](../tools/verify_two_channel.py) · [multicolor](../tools/verify_multicolor.py) |
| 37–40 | `BaselineNoise`, `BaselineSharpness`, `BayerGreenSplit`, `LinearResponseLimit`, `ChromaBlurRadius`, `AntiAliasStrength`, `ShadowScale` | **0.4.0** · Sensor and rendering hints · 噪声、锐化、绿色差异、线性范围、色度、抗锯齿与阴影提示 | [sensor_hints](../sensor_hints_wbtest.mbt) |
| 39–42 | `CameraSerialNumber`, `LensInfo`, `DNGPrivateData`, `MakerNoteSafety`, `RawDataUniqueID` | **0.4.0** · Equipment, private payload handling and raw identity · 设备信息、私有数据处理和原片标识 | [capture](../capture_wbtest.mbt) · [metadata](../tools/verify_metadata.py) |
| 42–43 | `OriginalRawFileName`, `OriginalRawFileData` | **0.4.0** · Recover embedded originals and companion data · 提取内嵌原文件及附属数据 | [digests](../tools/verify_digests.py) · [original_archive](../original_archive_wbtest.mbt) |
| 44 | `ActiveArea`, `MaskedAreas` | **0.3.0** · The active rectangle determines the image area. **0.4.0** · Validate masked rectangles and report missing black estimates. **Current** · Report an all-zero active rectangle and use the full image. Warn and discard the entire mask list for a missing active area or invalid rectangles. Invalid active bounds or over 1,024 rectangles still fail · 有效区决定成像范围。**0.4.0** 起检查遮光区和黑电平估计。**当前版本**将四项全零的有效区按整图处理并提示。在有效区缺失或遮光矩形无效时提示并忽略整组遮光区。有效区越界或遮光矩形超过 1,024 个仍报错 | [sensor_hints](../sensor_hints_wbtest.mbt) · [compatibility](../compatibility_wbtest.mbt) |
| 45–46 | `AsShotICCProfile`, `AsShotPreProfileMatrix`, `CurrentICCProfile`, `CurrentPreProfileMatrix` | **0.4.0** · Embedded ICC v2/v4 matrix, gray or A2B0 with optional pre-matrix · 内嵌 ICC 矩阵、灰度或查表路径及前置矩阵 | [icc](../tools/verify_icc.py) · [icc](../icc_wbtest.mbt) |

### 1.2–1.4

| PDF | Tags / 标签 | Status and limits / 阶段与范围 | Tests / 复核 |
| --- | --- | --- | --- |
| 47 | `ColorimetricReference` | **0.4.0** · Scene, output and HDR-capable output. Skip scene tone mapping for both output modes · 区分场景和两种输出参考，后两者跳过场景色调映射 | [develop](../develop_wbtest.mbt) |
| 47–48 | `CameraCalibrationSignature`, `ProfileCalibrationSignature` | **0.3.0** · Use camera calibration on signature match, else identity · 签名不匹配时改用单位矩阵 | [tiff](../tiff_wbtest.mbt) · [profiles](../tools/verify_profiles.py) |
| 48–49 | `ExtraCameraProfiles`, `AsShotProfileName`, `ProfileName` | **0.4.0** · CR directories, as-shot name, explicit name or index · 附加配置目录、拍摄时名称和手动选择 | [cli](../tools/test_cli.py) · [profiles](../tools/verify_profiles.py) · [profiles_big](../profiles_big_wbtest.mbt) |
| 49, 59–61 | `NoiseReductionApplied`, `NoiseProfile` | **0.4.0** · Prior denoising and noise models · 既有降噪程度和噪声模型 | [sensor_hints](../sensor_hints_wbtest.mbt) · [metadata](../tools/verify_metadata.py) |
| 49–51, 64–65 | `ProfileHueSatMapDims`, `ProfileHueSatMapData1`, `ProfileHueSatMapData2`, `ProfileHueSatMapEncoding` | **0.3.0** · One or two SDR tables, linear or sRGB value encoding · 一至两张 SDR 表，支持线性或 sRGB 明度编码。**0.4.0** · HDR and three-table use. Apply encoding only with multiple value layers · 支持 HDR 和三张表。明度层数大于 1 时才应用编码 · Accept SHORT or two dimensions, fill omitted zero-saturation entries and report unknown encodings · 兼容 SHORT 和二维尺寸，补齐零饱和度列，提示未知编码 | [optional tables](../tools/verify_optional_tables.py) · [profile_math](../tools/verify_profile_math.py) · [triple](../triple_wbtest.mbt) |
| 51–52 | `ProfileToneCurve`, `ProfileEmbedPolicy`, `ProfileCopyright` | **0.4.0** · Natural cubic spline. HDR extrapolates with the final slope. Read policy and copyright, no profile export · 自然三次样条。HDR 超过右端点后沿末端斜率延伸。读取嵌入策略和版权，不单独导出配置。**0.5.1** · Warn on nonstandard endpoints and use the stored curve. SDR holds the nearest endpoint outside the sampled range. Warn and ignore an invalid point list while retaining the profile · 端点不合规时提示并照用原曲线，SDR 在采样区间外取最近端点值。点列无效时提示并忽略曲线，仍可用该相机配置。**0.6.0** · [DCP import and export · 外部配置读写](camera-profiles.md#standalone-dcp--外部相机配置) | [profile_math](../tools/verify_profile_math.py) · [curve](../profile_curve_wbtest.mbt) · [huesat](../huesat_wbtest.mbt) |
| 52–53 | `ForwardMatrix1`, `ForwardMatrix2` | **0.3.0** · White-balanced RGB to D50 XYZ · 白平衡后的 RGB 转 D50 XYZ。**0.4.0** · N-channel forward transform · 多通道前向变换 | [color](../color_wbtest.mbt) · [two_channel](../tools/verify_two_channel.py) |
| 53–55 | `PreviewApplicationName`, `PreviewApplicationVersion`, `PreviewSettingsName`, `PreviewSettingsDigest`, `PreviewColorSpace`, `PreviewDateTime` | **0.4.0** · Embedded preview metadata, settings and color · 内嵌预览的生成信息、设置和色域 | [auxiliary_info](../auxiliary_info_wbtest.mbt) · [preview_color](../preview_color_wbtest.mbt) |
| 55–56, 66 | `RawImageDigest`, `OriginalRawFileDigest`, `NewRawImageDigest` | **0.4.0** · Validate stored image and original-file digests · 校验图像及内嵌原文件摘要 | [digests](../tools/verify_digests.py) · [digests](../digests_wbtest.mbt) |
| 56 | `SubTileBlockSize` | **0.4.0** · Restore local blocks including partial edges before interleaving · 重排子块及边缘余块，再还原行列 | [storage](../storage_wbtest.mbt) · [layouts](../tools/verify_layouts.py) |
| 56 | `RowInterleaveFactor` | **0.4.0** · Restore rows across strips and tiles for 1, 7, 8, 34892 and 52546 · 全部已支持的压缩方式都按整图还原交错行 | [layouts](../tools/verify_layouts.py) · [raw](../raw_wbtest.mbt) |
| 56–57, 63–64 | `ProfileLookTableDims`, `ProfileLookTableData`, `ProfileLookTableEncoding` | **0.4.0** · Optional look before the tone curve (linear or sRGB encoding for multiple value layers only) · 曲线前可用风格表。明度层数大于 1 时才应用线性或 sRGB 编码 · The same recovery rules as HueSatMap · 与色相表共用回退规则 | [optional tables](../tools/verify_optional_tables.py) · [profiles](../tools/verify_profiles.py) · [profile_math](../tools/verify_profile_math.py) |
| 58–59 | `OpcodeList1`, `OpcodeList2`, `OpcodeList3` | **0.3.0** · Selected operations in each list · 三张表均有部分实现。**0.4.0** · All three lists, see chapter 7 for placement and limits · 三张表的适用位置和限制见第 7 章 | [opcodes](../tools/verify_opcodes.py) · [opcodes](../opcodes_wbtest.mbt) |
| 62 | `DefaultUserCrop`, `DefaultBlackRender` | **0.4.0** · Apply the user crop before orientation and report the black rendering hint · 在方向校正前应用用户裁剪，提供黑色渲染提示 | [user_crop](../tools/verify_user_crop.py) · [sensor_hints](../sensor_hints_wbtest.mbt) |
| 63 | `BaselineExposureOffset` | **0.3.0** · Add the profile offset to the exposure baseline · 将配置偏移加入基准曝光 | [tiff](../tiff_wbtest.mbt) · [profile_math](../tools/verify_profile_math.py) |
| 65–67 | `OriginalDefaultFinalSize`, `OriginalBestQualityFinalSize`, `OriginalDefaultCropSize`, `RawToPreviewGain` | **0.4.0** · Read original dimensions. Undo preview gain when developing reduced RAW · 读取代理图的原始尺寸。显影缩小 RAW 时抵消预览增益 | [auxiliary_info](../auxiliary_info_wbtest.mbt) · [auxiliary](../tools/verify_auxiliary.py) |

### 1.5–1.7.1

| PDF | Tags / 标签 | Status and limits / 阶段与范围 | Tests / 复核 |
| --- | --- | --- | --- |
| 68–70 | `DepthFormat`, `DepthNear`, `DepthFar`, `DepthUnits`, `DepthMeasureType`, `EnhanceParams` | **0.4.0** · Depth interpretation and enhanced image parameters · 深度换算与增强图参数 | [auxiliary_info](../auxiliary_info_wbtest.mbt) · [auxiliary](../tools/verify_auxiliary.py) |
| 71–73, 88 | `ProfileGainTableMap` | **0.3.0** · V1 in the Raw IFD, with IFD0 as a compatibility fallback · 第一版局部增益按规范读原片目录，找不到时兼容首目录的写法。**0.4.0** · Prefer V2 in the chosen profile, then V2 in IFD0 · 选中配置的第二版优先，其次为主目录的第二版 | [profile_gain](../profile_gain_wbtest.mbt) · [profile_math](../tools/verify_profile_math.py) · [optional tables](../tools/verify_optional_tables.py) |
| 73–81 | `SemanticName`, `SemanticInstanceID`, `MaskSubArea`, `RGBTables` | **0.4.0** · Instance IDs, cropped mask placement, standalone export and weighted or sequential color tables with trilinear interpolation · 实例编号、裁剪蒙版定位、独立导出。颜色表用三线性插值，按权重或顺序应用 | [auxiliary](../tools/verify_auxiliary.py) · [rgb_tables](../tools/verify_rgb_tables.py) · [optional tables](../tools/verify_optional_tables.py) |
| 81–83 | `CalibrationIlluminant3`, `ColorMatrix3`, `CameraCalibration3`, `ReductionMatrix3`, `ProfileHueSatMapData3`, `ForwardMatrix3` | **0.4.0** · Third calibration and shared weights for matrices and hue maps · 第三组标定，矩阵和色相表共用权重 | [triple](../triple_wbtest.mbt) · [profiles](../tools/verify_profiles.py) · [RGBW](../coverage_wbtest.mbt) |
| 83–85 | `IlluminantData1`, `IlluminantData2`, `IlluminantData3` | **0.4.0** · Custom xy or spectral data, CIE 1931 observer · xy 或光谱自定光源，采用 CIE 1931 标准观察者 | [illuminant](../illuminant_wbtest.mbt) · [profiles](../tools/verify_profiles.py) |
| 86–88 | `ProfileGainTableMap2` | **0.4.0** · Byte, short, half or float gain values, range and gamma · 四种增益格式、值域和伽马 | [profile_gain](../profile_gain_wbtest.mbt) · [profile_math](../tools/verify_profile_math.py) · [optional tables](../tools/verify_optional_tables.py) |
| 88–93 | `ImageSequenceInfo`, `ImageStats` | **0.4.0** · Sequence identity, frame order, weighted and per-plane statistics · 序列标识、帧顺序、加权和分通道统计 | [image_stats](../image_stats_wbtest.mbt) · [digests](../tools/verify_digests.py) |
| 94–96 | `ProfileDynamicRange`, `ProfileGroupName` | **0.4.0** · HDR transfer, output hint and group. Preserve overrange in float PFM · HDR 编解码、输出提示和分组，浮点 PFM 保留超范围结果 | [profile_math](../tools/verify_profile_math.py) · [huesat](../huesat_wbtest.mbt) · [UTF-8](../coverage_wbtest.mbt) |
| 97 | `ColumnInterleaveFactor` | **0.4.0** · Restore columns across strips and tiles for 1, 7, 8, 34892 and 52546 · 全部已支持的压缩方式都按整图还原交错列 | [layouts](../tools/verify_layouts.py) · [jxl_repack](../tools/verify_jxl_repack.py) |
| 97–98 | `JXLDistance`, `JXLEffort`, `JXLDecodeSpeed` | **0.4.0** · Report encoder hints separately for each JPEG XL image. Zero distance indicates lossless, positive indicates lossy, absence is unknown · 每张 JPEG XL 图单独报告编码参数。距离为 0 表示无损，正值表示有损，缺失时不推断 | [jpeg_xl](../jpeg_xl_wbtest.mbt) · [jxl](../tools/verify_jxl.py) · [auxiliary_photos](../tools/verify_auxiliary_photos.py) |

[Metadata guide / 元数据用法](metadata.md) · [Metadata / 元数据](../metadata.mbt) · [Profile gain / 局部增益](../profile_gain.mbt) · [Hue and saturation / 色相饱和度](../huesat.mbt)

## 5 · Stored samples to linear values · 从原始码值到线性值

| PDF | 0.3.0 | Changes in 0.4.0 / 0.4.0 新增或调整 | Tests / 复核 |
| --- | --- | --- | --- |
| 99 · Linearization / 线性化 | Apply the lookup table, using the last entry above its range · 超出范围时取表尾 | **0.4.0** · Includes 17–32-bit indices and tables above 65,536 entries. Nonempty tables on float inputs are rejected · 支持宽索引和超过 65,536 项的表，浮点图像出现非空表会报错 | [layouts](../tools/verify_layouts.py) · [lens](../lens_wbtest.mbt) · [FP16](../coverage_wbtest.mbt) |
| 99 · Black subtraction / 扣黑 | Use the repeating pattern relative to the active area · 从有效区左上角计算周期 | **0.4.0** · Larger patterns and horizontal/vertical deltas · 更大周期和行列差量 | [sensor](../tools/verify_sensor.py) · [mosaic](../mosaic_wbtest.mbt) |
| 99 · Normalization and clipping / 归一化与裁切 | Divide by white minus the maximum black for that plane, clamp to [0, 1] · 各平面独立归一化 | **0.4.0** · Wide and float ranges, maximum over realizable phases including both deltas · 支持宽整数及浮点，计入行列差量并按实际存在的相位求最大值 | [mosaic](../mosaic_wbtest.mbt) · [sensor](../tools/verify_sensor.py) |

[Stored samples / 原始采样](../raw.mbt) · [CFA](../mosaic.mbt) · [X-Trans and other arrays / 非拜耳阵列](../pattern.mbt) · [Camera and synthetic checks / 实拍与合成验证](verification.md#单色与非拜耳阵列) · [LinearRaw](../linear.mbt) · [Independent reference / 独立对照](../tools/render_reference.py)

## 6 · Camera color to CIE XYZ · 相机色彩转换

| PDF | 0.3.0 | Changes in 0.4.0 / 0.4.0 新增或调整 | Tests / 复核 |
| --- | --- | --- | --- |
| 100–101 | Three-channel matrix model, calibration signatures, one or two illuminants, interpolation in reciprocal temperature · 三通道矩阵、签名、单光源或双光源倒色温插值 | **0.4.0** · N-channel matrices, three calibrations and custom illuminants · 多通道标定、三光源和自定光源 | [profiles](../tools/verify_profiles.py) · [color](../color_wbtest.mbt) · [illuminant](../illuminant_wbtest.mbt) |
| 101–102 | xy white ↔ camera neutral, iterative white estimation · 白点和相机中性色双向换算 | **0.4.0** · Least-squares estimate for N > 3 and three-illuminant interpolation · 通道超过三个时用最小二乘法估计白点，支持三光源插值 | [triple](../triple_wbtest.mbt) · [color](../color_wbtest.mbt) |
| 102–103 | Forward matrix or inverse transform with Bradford adaptation, then sRGB · 前向矩阵或逆变换与色适应 | **0.4.0** · Reduction, pseudoinverse and rectangular forward matrices · 多通道降维、伪逆及非方形前向矩阵 | [profile_math](../tools/verify_profile_math.py) · [multicolor](../tools/verify_multicolor.py) · [two_channel](../tools/verify_two_channel.py) |
| 103–104 | SDR hue, saturation and value mapping in RIMM RGB · 在 RIMM RGB 中应用 SDR 色相、饱和度与明度映射 | **0.4.0** · HDR tables, with HDR looks enabled explicitly. The 1.2 note recommends reserving slot 3 for custom light so old readers can still use the first pair · 支持 HDR 表，HDR 风格须显式开启。1.2 兼容建议面向写入方，将自定光源留在第三组可供旧版读取器继续使用前两组 | [profile_math](../tools/verify_profile_math.py) · [profiles](../tools/verify_profiles.py) |

[White balance / 白平衡](../temperature.mbt) · [Matrices / 矩阵](../color.mbt) · [Processing order / 处理顺序](../develop.mbt) · [Profile paths and limits / 配置流程与限制](camera-profiles.md)

## 7 · Opcode processing · 校正指令

The three lists act on stored codes, linear values and reconstructed channels, in order (pp. 58–59). **0.3.0** handled a subset. **0.4.0** reads the big-endian records and tracks both the default and required-only sequences. An unknown opcode or a minimum version above 1.7.1.0 is skipped if optional and rejected if required. Bit 1 permits omissions in a preview. The editor uses full-quality processing. Each operation clips its own result (p. 105). A malformed record boundary always fails.

三张表分别处理存储码值、线性值和重建后的通道。**0.4.0** 按大端读表，分别记录默认和仅执行必选指令两条路径。未知指令或最低版本高于 1.7.1.0 时，可选的跳过，必选的报错。标志位 1 允许预览省略该项，暗房仍按完整质量计算。每条指令独立限幅，记录长度越界一律报错。`info` 的 `applied` 和 `required_only` 分别表示两条路径会执行的指令。

| ID · PDF | Opcode / 指令 | Status and limits / 阶段与范围 | Tests / 复核 |
| --- | --- | --- | --- |
| 1 · 106–108 | `WarpRectilinear` | **0.4.0** · Radial and tangential terms, shared or per plane · 径向和切向，可共用或分通道 | [warp](../tools/verify_warp.py) · [warp_models](../warp_models_wbtest.mbt) · [warp](../warp_wbtest.mbt) |
| 2 · 108–110 | `WarpFisheye` | **0.4.0** · Angle polynomial, shared or per plane · 鱼眼角度多项式，可共用或分通道 | [warp](../tools/verify_warp.py) · [warp_models](../warp_models_wbtest.mbt) |
| 3 · 110–111 | `FixVignetteRadial` | **0.4.0** · All three lists · 三张表均可校正暗角 | [vignette](../tools/verify_vignette.py) · [render](../tools/verify_render.py) |
| 4 · 111–112 | `FixBadPixelsConstant` | Bayer lists 1–2. **0.5.1** also accepts single-plane LinearRaw in any list with a 16-bit integer buffer · 拜耳图限前两表。0.5.1 也支持单通道 LinearRaw，三张表均要求执行时为 16 位整数 | [SDK](../tools/verify_mono_bad_pixels.py) · [bad_pixels](../bad_pixels_wbtest.mbt) · [opcodes](../opcodes_wbtest.mbt) |
| 5 · 112 | `FixBadPixelsList` | Points and rectangles, same stage limits as ID 4 since **0.5.1** · 先修点再修矩形，可与 4 号组合。0.5.1 起适用范围同 4 号 | [SDK](../tools/verify_mono_bad_pixels.py) · [bad_pixels](../bad_pixels_wbtest.mbt) · [opcodes](../opcodes_wbtest.mbt) |
| 6 · 113 | `TrimBounds` | **0.4.0** · Each trim resets the origin for the next operation · 每次裁边后重设原点 | [opcodes](../tools/verify_opcodes.py) · [opcodes](../opcodes_wbtest.mbt) |
| 7 · 113 | `MapTable` | **0.4.0** · 1–65536 entries, extend short tables with the last entry · 1–65,536 项，短表沿用最后一项 | [opcodes](../tools/verify_opcodes.py) · [opcodes](../opcodes_wbtest.mbt) |
| 8 · 114 | `MapPolynomial` | **0.4.0** · Degrees 0–8 · 0–8 次多项式 | [lens](../lens_wbtest.mbt) · [linear](../linear_wbtest.mbt) · [opcodes](../tools/verify_opcodes.py) |
| 9 · 115–116 | `GainMap` | **0.4.0** · Bilinear spatial gain · 双线性插值增益图 | [lens](../lens_wbtest.mbt) · [render](../tools/verify_render.py) |
| 10 · 116–117 | `DeltaPerRow` | **0.4.0** · Per-row offset · 逐行偏移 | [opcodes](../tools/verify_opcodes.py) · [opcodes](../opcodes_wbtest.mbt) |
| 11 · 117 | `DeltaPerColumn` | **0.4.0** · Per-column offset · 逐列偏移 | [opcodes](../tools/verify_opcodes.py) · [opcodes](../opcodes_wbtest.mbt) |
| 12 · 118 | `ScalePerRow` | **0.4.0** · Per-row scale · 逐行缩放 | [opcodes](../tools/verify_opcodes.py) · [opcodes](../opcodes_wbtest.mbt) |
| 13 · 119 | `ScalePerColumn` | **0.4.0** · Per-column scale · 逐列缩放 | [opcodes](../tools/verify_opcodes.py) · [opcodes](../opcodes_wbtest.mbt) |
| 14 · 120–122 | `WarpRectilinear2` | **0.4.0** · Radius and reciprocal model. After applying an optional ID 14, skip only an immediately following ID 1 or 2 in the same list · 自定半径和倒数模型。执行可选的 14 后，只跳过同表紧跟的 1 或 2 | [warp](../tools/verify_warp.py) · [opcodes](../opcodes_wbtest.mbt) · [warp_models](../warp_models_wbtest.mbt) |

IDs 7–13 honor the area, plane range and row/column pitches. On single-plane LinearRaw, IDs 4–5 follow the SDK’s phase-dependent repair. For isolated rows we transpose the column calculation and write to the declared row. SDK 1.7.1 writes four rows up and four columns right. Limits include 1024 records and 16 MiB per list, a one-million-site repair budget, 36 million channel samples in the warp row cache and 150 million in a full-frame buffer. Since 0.4.0, development builds have replaced the 4,096-box limit with [bounds over continuous intervals of radius](../warp_validity.mbt). They check the radial derivative and the full Jacobian on the active image, including the clamped regions of ID 14. Page 121 calls for a one-to-one function f. The implementation checks the resulting coordinate map and accepts a constant scale. If double precision cannot separate a curve from a fold, the reader skips the optional correction or rejects the required one. Unsupported required operations fail explicitly.

7–13 号按区域、通道、行列步长执行。对单通道 LinearRaw，4、5 号按指令给出的相位选择邻点。孤立单行按单列转置计算，写回指定行。SDK 1.7.1 在此处会向上写偏四行、向右写偏四列。每张表最多 1024 条、16 MiB，坏点展开预算 100 万个位置。畸变行缓存和整图缓存分别限制为 3600 万、1.5 亿个通道采样。0.4.0 之后的开发版改为[按连续半径区间检查](../warp_validity.mbt)，取消了原来的 4096 个矩形上限。检查覆盖径向导数和有效图像内的完整雅可比矩阵，含 14 号的半径截断区。第 121 页要求函数 f 一一对应。本实现检查实际坐标映射，允许恒定缩放。双精度仍无法区分曲线和折叠时，跳过可选校正，拒绝必选校正。无法执行的必选操作会报错。

[Lists / 指令表](../opcodes.mbt) · [Planes / 整图运算](../opcode_plane.mbt) · [Point operations / 逐点运算](../lens.mbt) · [Defects / 坏点](../bad_pixels.mbt) · [Warp / 畸变](../warp.mbt) · [Evidence / 验证](verification.md#校正指令与坐标)

## Appendix A · Backward compatibility · 向后兼容

The [compatibility report](../compatibility.mbt) compares the declared minimum with the highest applicable reader requirement, starting at 1.0. If `DNGBackwardVersion` is absent, use the first two bytes of `DNGVersion` followed by two zeros (p. 24). Optional features may be newer than the file declares without raising its minimum reader version. See [the CLI and examples](metadata.md#compatibility--读取兼容性).

[兼容性报告](../compatibility.mbt)从 1.0 开始，按下表取必选功能所需版本的最大值，与文件声明的最低读取版本比较。缺少 `DNGBackwardVersion` 时，按第 24 页保留 `DNGVersion` 前两字节，其余置零。可选功能可能晚于文件声明的版本，但不一定提高最低读取版本。详见[检查命令和例子](metadata.md#compatibility--读取兼容性)。

| No. · PDF | Feature and version rule / 功能与版本规则 | Current reader / 当前处理 | Tests / 复核 |
| --- | --- | --- | --- |
| 1 · 123 | Stored masked pixels require active bounds, minimum 1.1 · 保留遮光像素时指定有效区 | Enforce for non-default ActiveArea · 非默认有效区读取时强制检查 | [compatibility](../compatibility_wbtest.mbt) · [sensor_hints](../sensor_hints_wbtest.mbt) |
| 2 · 123 | Legacy category 16 for DNG 1.0, standard lossless JPEG from 1.1 · 旧版无损差值编码 | Select by file version · 按文件版本选择编码规则 | [jpeg](../jpeg_wbtest.mbt) · [tiff](../tiff_wbtest.mbt) |
| 3 · 123 | Non-default sub-tile blocks, 1.2 · 非默认子块 | Enforce on read · 读取时强制检查 | [tiff](../tiff_wbtest.mbt) · [storage](../storage_wbtest.mbt) |
| 4 · 124 | Non-default row interleaving, 1.2 · 非默认行交错 | Enforce on read · 读取时强制检查 | [tiff](../tiff_wbtest.mbt) · [storage](../storage_wbtest.mbt) |
| 5 · 124 | Non-default preview color space, 1.2 · 非默认预览色域 | Compare each preview with its photometric default · 按预览的颜色类型比较默认值 | [compatibility](../compatibility_wbtest.mbt) · [metadata](../tools/verify_metadata.py) |
| 6 · 124 | CFA layouts 6–9, 1.3 · 错位排列 | Report low version declarations · 声明版本偏低时提示 | [compatibility](../compatibility_wbtest.mbt) · [multicolor](../tools/verify_multicolor.py) |
| 7 · 124 | Required opcodes set a version floor, starting at 1.3 · 按必选指令确定最低版本 | Check all three lists, including required fallbacks. Ignore flag bit 1 for the floor · 覆盖三张表及必选后备指令，允许预览省略不等于可选 | [compatibility](../compatibility_wbtest.mbt) · [opcodes](../opcodes_wbtest.mbt) |
| 8 · 124 | Floating-point main image, 1.4 · 浮点主图 | Report low version declarations · 声明版本偏低时提示 | [numeric](../numeric_wbtest.mbt) · [compatibility](../compatibility_wbtest.mbt) · [storage](../tools/verify_storage.py) |
| 9 · 124 | Full-resolution transparency IFD (4), 1.4 · 全分辨率透明度 | Exclude reduced masks (5) · 不计缩小透明度图 | [compatibility](../compatibility_wbtest.mbt) · [auxiliary](../tools/verify_auxiliary.py) |
| 10 · 124 | Deflate main image, 1.4 · Deflate 主图 | Report low version declarations · 声明版本偏低时提示 | [cli](../tools/test_cli.py) · [numeric](../numeric_wbtest.mbt) · [compatibility](../compatibility_wbtest.mbt) |
| 11 · 125 | Lossy JPEG main image, 1.4 · 有损 JPEG 主图 | Check 8-bit LinearRaw · 检查 8 位线性相机数据 | [jpeg_dct](../jpeg_dct_wbtest.mbt) · [metadata](../tools/verify_metadata.py) · [linear](../tools/verify_linear.py) |
| 12 · 125 | Optional depth map · 深度图本身不提高最低版本 | Check 1.5 and depth type 51177 · 检查版本 1.5 和深度图类型 51177 | [compatibility](../compatibility_wbtest.mbt) · [auxiliary](../tools/verify_auxiliary.py) |
| 13 · 125 | Optional enhanced image · 增强图本身不提高最低版本 | Require 1.5 and LinearRaw. Warn if EnhanceParams is missing, reject an empty value on extraction · 检查 1.5 和线性相机数据。缺增强参数时提示，提取时拒绝显式空值 | [compatibility](../compatibility_wbtest.mbt) · [auxiliary_photos](../tools/verify_auxiliary_photos.py) |
| 14 · 125 | Optional semantic mask · 语义蒙版本身不提高最低版本 | Check 1.6, mask type 52527 and SemanticName · 检查 1.6、蒙版类型 52527 和语义名称 | [compatibility](../compatibility_wbtest.mbt) · [metadata](../tools/verify_metadata.py) |
| 15 · 125 | Optional spatial profile gain · 可选的局部增益表 | Check 1.6 for V1 · 检查第一版增益的引入版本 1.6 | [metadata](../tools/verify_metadata.py) · [profile_gain](../profile_gain_wbtest.mbt) |
| 16 · 125 | Required extended warp, 1.6 · 必选的第 14 号指令 | Include the opcode header version · 同时核对指令头中的版本 | [compatibility](../compatibility_wbtest.mbt) · [warp](../tools/verify_warp.py) |
| 17 · 125 | Custom illuminant 255 in slot 1 or 2, 1.6. A third calibration alone does not raise the minimum · 前两组使用自定光源才触发此要求 | Check IFD 0 and camera profiles · 检查首目录和相机配置目录 | [compatibility](../compatibility_wbtest.mbt) · [profiles](../tools/verify_profiles.py) |
| 18 · 125 | JPEG XL main image, 1.7 · JPEG XL 主图 | Report low version declarations. JPEG XL previews alone do not raise the floor · 声明版本偏低时提示。仅预览采用 JPEG XL 时不抬高下限 | [compatibility](../compatibility_wbtest.mbt) · [numeric](../numeric_wbtest.mbt) |
| 19 · 125–126 | Non-default column interleaving, 1.7.1 · 非默认列交错 | Warn at 1.7.0 and reject below it · 1.7.0 时提示，低于此版本拒绝读取 | [tiff](../tiff_wbtest.mbt) · [compatibility](../compatibility_wbtest.mbt) |
| 20 · 126 | Optional gain table in a camera profile IFD · 相机配置目录内的可选增益表 | Check V2 in 1.7. Use the precedence on p. 88 · 检查第二版增益的引入版本 1.7，优先级按第 88 页 | [profile_gain](../profile_gain_wbtest.mbt) · [profile_math](../tools/verify_profile_math.py) |

[adobe]: https://helpx.adobe.com/camera-raw/desktop/dng-and-file-formats/digital-negative.html
[spec]: https://helpx.adobe.com/content/dam/help/en/camera-raw/digital-negative/jcr_content/root/content/flex/items/position/position-par/download_section_733958301/download-1/DNG_Spec_1_7_1_0.pdf
[jxl]: https://helpx.adobe.com/content/dam/help/en/camera-raw/digital-negative/jcr_content/root/content/flex/items/position/position-par/download_section_733958301/download-1/DNG_Spec_1_7_1_0.pdf#page=21
