# DNG 1.7.1.0 coverage · 标准覆盖表

**This product includes DNG technology under license by Adobe.**

[English scope](../README.md#scope) · [中文范围](../README.zh-CN.md#支持边界) · [Camera tests / 实拍验证](verification.md) · [Reproduce / 复现](../tools/README.md)

**Full compatibility with Adobe DNG 1.7.1.0 is the goal.** [0.3.0](https://github.com/molang163/moondng/tree/a04b5ee0f2f6f2003720fa557fc6037504510158) covers stages 1–3. The tables describe what the reader and renderer actually use. A successful decode does not certify the whole file. An ignored tag, a default value or a rejected input does not count as an implemented feature.

**最终目标是完整兼容 Adobe DNG 1.7.1.0。** 已发布的 0.3.0 覆盖前三阶段。表中只把实际能读取、处理的范围列为已支持。能打开主图，不代表能处理所有附加图像和标签，也不能用来判定整份文件合规。

| Key / 标记 | Meaning / 含义 |
| --- | --- |
| **0.3.0** | Published, within the stated limits · 已发布，以本行限制为准 |
| **main** | Available from source, unreleased · 主分支已支持，尚未发布 |
| **5** | All remaining DNG features and combinations · 第五阶段，标准内其余全部功能及组合 |
| — | Not implemented in 0.3.0 · 0.3.0 未实现 |

Page numbers refer to the [PDF][spec] under **DNG 1.7.1.0 Specification** on [Adobe's download page][adobe]. Its [p. 21][jxl] lists CFA (32803) for JPEG XL. For a feature spanning stages, read across the row. The JPEG XL row separates working half-precision paths from unsupported combinations.

页码以 [Adobe 下载区][adobe]的 [1.7.1.0 PDF][spec] 为准。[第 21 页][jxl]明确列出 JPEG XL 的 CFA 类型（32803）。同一行可分阶段完成。例如 JPEG XL 一行单独列出已支持的半精度路径及尚未处理的组合。

## Preface and 1 · 前言与引言 · pp. 9–12

DNG builds on TIFF 6.0 and TIFF/EP. The introduction explains RAW capture and interchange. The 1.7 and 1.7.1 changes are tracked below. Native CR3, NEF and ARW are separate formats. An original file embedded in a DNG is covered by chapter 4.

DNG 以 TIFF 6.0 和 TIFF/EP 为基础。引言说明传感器数据和交换格式的用途。下表包含 1.7 和 1.7.1 的变更。直接解码 CR3、NEF、ARW 等其他格式不在项目范围内，但 DNG 内嵌原文件的处理仍列入第 4 章。

## 2 · File structure and image roles · 文件结构与图像用途

| PDF | 0.3.0 | Planned / 后续 |
| --- | --- | --- |
| 13 | Byte-based input, Classic TIFF II/MM, IFD links, SubIFD trees, strips and tiles · 按内容读取，支持大小端、目录树、条带和分块 | **main** · Accept DNG in .TIF/.TIFF files in the browser too · 网页也可选用 TIF/TIFF 后缀的 DNG |
| 13–14 | Preserve masked borders on raw export, use the active area for rendering, repair selected defects · 原值保留遮光边，显影使用有效区，可修复部分坏点 | **main** · Validate MaskedAreas and apply OpcodeList1 bad-pixel repairs · 校验遮光矩形，按第一张指令表修补坏点 |
| 14 | Selected TIFF/EP and camera fields in IFD0 · 首目录中的部分相机信息 | **main** · [Exif, TIFF/EP, GPS, IPTC, XMP bytes, private IFDs and opaque MakerNotes](metadata.md) · 拍摄信息、数据包和私有目录，厂商备注按原文提取 |
| 14–15 | Primary and extra profiles, all opcode types · 主配置、附加配置和全部指令 | **main** · Named selection and chapter 7 operations · 按名称选取配置，第 7 章校正指令 |
| 16 | — | **main** · Finite FP16/24/32, unassociated alpha and proxy dimensions · 有限浮点、非预乘透明度和代理图原始尺寸 |
| 16–18 | Auxiliary IFDs are skipped during main-image selection · 选主图时跳过附加图像 | **main** · [Preview selection, depth, enhanced RAW, semantics and alignment](auxiliary-images.md) · 选择预览、读取深度和增强图、对齐并合成蒙版 |
| 18–19 | 32-bit offsets · 32 位偏移 | **main** · BigTIFF II/MM, 64-bit counts, offsets, types 16–18 and bounded [random reads](../random_access.mbt) · 大小端、64 位目录、计数、偏移和按需读取，累计 512 MiB 上限 |

## 3 · TIFF tags and codecs · TIFF 标签与编码

| PDF · Field / 字段 | 0.3.0 | main and later / 主分支与后续 |
| --- | --- | --- |
| 20 · `NewSubFileType` | Largest CFA or LinearRaw IFD with value 0 or absent · 选取面积最大的全分辨率 RAW 主图 | **main** · Primary/reduced and alternative previews (1, 0x10001), transparency (4, 5), depth (8, 9), enhanced (16), semantic (0x10004) · 各类预览及附加图像 |
| 20 · `BitsPerSample`, `SampleFormat` | Equal unsigned 8–16 bits, MSB-first packing at 9–15 bits · 各通道等位深，非整字节高位在前 | **main** · Unsigned 17–32 bits and FP16/24/32. Equal precision and format per plane · 每平面位深和类型须相同 |
| 20 · `Compression` 1 | Uncompressed strips and tiles · 未压缩条带与分块 | **main** · Wide and floating samples, separate planes · 高位深整数、浮点及分平面 |
| 20–21 · 7 | Huffman lossless JPEG SOF3, 1–4 components, 1×1 sampling, predictors 1–7, point transform, multiple scans, whole-row restarts · 无损，限整行重启 | **main** · SOF3 with 1–255 components, 1–4 per scan, whole MCU row restarts and shared tables. SOF0 for 8-bit BlackIsZero and YCbCr previews, SOF3 with chroma subsampling at higher precision · 无损支持多分量、整行重启及共享表。8 位灰度及 YCbCr 预览用基线编码，高位深 YCbCr 支持无损色度子采样 |
| 18, 21–22 · 8 and `Predictor` | — | **main** · Unsigned 32-bit and floating RAW, planar or chunky, predictors 1, 2, 3 and 34892–34895 by type. Also transparency, depth and semantic masks · 主图整数和浮点按类型还原差分，另支持透明度、深度及语义蒙版 |
| 18, 21 · 34892 | — | **main** · 8-bit LinearRaw with sequential, progressive, arithmetic and hierarchical DCT, planar, interleaved and shared tables. 8-bit semantic masks require baseline · 8 位 LinearRaw 的顺序、渐进、算术和分层 DCT，分平面、交错、共享表。8 位语义蒙版限基线编码 |
| 18, 21–22 · 52546 | — | **main** · Integer and binary16 subset, including enhanced and preview IFDs · 整数和部分半精度，含增强图和预览。**5** · [Unsupported frame and color combinations](jpeg-xl-limits.md) / 部分帧及颜色组合未支持 |
| 22–23 · `PhotometricInterpretation` | 32803 with `CFARepeatPatternDim` and `CFAPattern` for the four 2×2 Bayer patterns, or 34892 with interleaved RGB · 四种拜耳排列或交错三通道 | **main** · Mono and multichannel LinearRaw, X-Trans, staggered and multicolor CFA, multiple readings, separate planes, previews and masks · 单色、多通道、非拜耳和错位阵列、多路读数、分平面、预览和蒙版 |
| 23 · `Orientation` | All eight orientations, including mirrors. Missing values fall back to 1 · 八种方向含镜像，缺失时按 1 处理 | **5** · Required-tag validation · 必填性检查 |

`34892` means LinearRaw in the photometric field, lossy JPEG in the compression field and horizontal differencing at stride two in the predictor field. For compression 1 and 7, **0.3.0** accepts only TIFF `Predictor=1` (the default), independent of the SOF3 predictor. JPEG XL permits one or three planes, unsigned 8–16 bits or float16, subject to the image role and the list on [p. 21][jxl].

同一个数字 `34892` 在三个字段中分别表示 LinearRaw、有损 JPEG 和跨两列水平差分。**0.3.0** 对压缩值 1 和 7 只接受 TIFF 默认值 `Predictor=1`，这与 SOF3 内部的预测器相互独立。JPEG XL 限一或三平面、8–16 位无符号整数或 16 位浮点，具体还受图像用途和[第 21 页][jxl]类型清单约束。

**main** checks the JPEG XL canvas, block lengths and one visible full-size frame. It accepts a 16-bit stream for 9–15 bit TIFF samples only if every decoded code fits. A nonempty lookup table can expand the white level. The decoder accepts non-XYB ICC codes directly and rejects XYB with ICC, animation, extra channels, embedded previews and stream rotation. See [tests and limits](verification.md#jpeg-xl-主图). DNG p. 125 recommends a minimum backward version of 1.7 for the writer. Reading a valid JPEG XL payload with an older declaration is deliberate.

**main** 在解码前检查 JPEG XL 画布、块长度和唯一的完整显示帧。9–15 位原码放进 16 位码流时逐值检查，查表后白电平可以更高。非 XYB 的 ICC 码流直接取值。XYB 加 ICC、动画、附加通道、流内预览和旋转会报错。第 125 页对写入方建议的最低向后兼容版本为 1.7，读取时允许实拍原片保留较早的版本声明。

**main** also requires TIFF `Predictor=1` for compression 34892 and 52546. It decodes [#1033](../tools/samples.tsv#L62) and [#1023](../tools/samples.tsv#L66), which **0.3.0** rejects. It still rejects [#7317](../tools/samples.tsv#L13). Its 12-bit CFA uses DCT under compression 7, where lossless JPEG is required.

**main** 对压缩值 34892 和 52546 也要求 TIFF `Predictor=1`。已能解码 **0.3.0** 无法打开的 [#1033](../tools/samples.tsv#L62) 和 [#1023](../tools/samples.tsv#L66)。[#7317](../tools/samples.tsv#L13) 的 12 位 CFA 主图标为压缩值 7，按规范须用无损 JPEG，实际用了 DCT，仍明确拒绝。

[Numeric storage](../numeric.mbt) · [Deflate](../deflate.mbt) · [BigTIFF](../random_access.mbt) · [Independent results / 独立对照](verification.md#浮点与分块存储)

`DNGVersion` must reach 1.4 for floating samples, Deflate and lossy JPEG, or 1.7 for JPEG XL. For non-default sub-tiles or interleaved fields the tag descriptions explicitly require a minimum `DNGBackwardVersion`. We enforce those requirements. For the compression methods we tolerate a lower backward-version declaration on otherwise readable camera files, following the distinction between the writer recommendations in Appendix A and the required tag rules.

浮点、Deflate 和有损 JPEG 要求 `DNGVersion` 至少为 1.4，JPEG XL 至少为 1.7。非默认子块、行列交错的标签定义明确要求最低 `DNGBackwardVersion`，读取时会检查。压缩方式在附录中另有针对写入方的向后兼容版本建议，部分实拍文件保留了较早的声明，读取时允许这种情况。

[IFD selection / 主图选择](../tiff.mbt) · [Layout / 存储](../metadata.mbt) · [Unpacking / 解包](../raw.mbt) · [SOF3](../jpeg.mbt) · [DCT](../jpeg_dct.mbt) · [Hierarchy / 分层](../jpeg_hierarchical.mbt) · [JPEGTables](../jpeg_tables.mbt) · [JPEG XL](../jpeg_xl.mbt)

## 4 · DNG tags · DNG 专用标签

All 118 tag definitions on pp. 24–98 are grouped below. Rows without a **0.3.0** or **main** label are pending, even when the reader checks the value or accepts its default. Numbers in the first column are PDF pages.

以下按用途列出第 24–98 页的 118 个标签。未标 **0.3.0** 或 **main** 的标签仍待实现，即使当前程序检查了这个值或允许默认值。首列是 PDF 页码。

### Base tags · 基础标签

| PDF | Tags / 标签 | Status and limits / 阶段与范围 |
| --- | --- | --- |
| 24 | `DNGVersion`, `DNGBackwardVersion` | **0.3.0** · Version 1.x, minimum reader version ≤ 1.7.1.0 and ≤ file version · 检查声明的最低读取版本。**5** · Feature-specific validation · 按功能核对版本 |
| 25 | `UniqueCameraModel`, `LocalizedCameraModel` | **0.3.0** · The former fills in a missing or empty TIFF Model · 前者用于补缺。**main** · Report both names · 提供两种机型名称。**5** · Required ID / 必填机型标识 |
| 26 | `CFAPlaneColor`, `CFALayout` | **0.3.0** · RGB order, layout 1 · 仅 RGB 顺序和矩形。**main** · Pattern up to 64 × 64, 2–7 distinct colors, layouts 1–9 · 最大 64 × 64 周期，2–7 色和全部九种布局 |
| 27–29 | `LinearizationTable`, `BlackLevelRepeatDim`, `BlackLevel`, `WhiteLevel` | **0.3.0** · Shared lookup, up to 2×2 black pattern, per-plane white · 共用查表，黑电平最大 2×2，白电平分通道。**main** · Unsigned 32-bit ranges and default float white of 1 · 无符号 32 位及浮点默认白电平。**main** · Up to 1,000,000 entries across all planes · 各平面共最多 100 万项 |
| 28–29 | `BlackLevelDeltaH`, `BlackLevelDeltaV` | **main** · Signed per-column and per-row corrections relative to ActiveArea · 以有效区为准的有符号行列差量 |
| 30 | `DefaultScale`, `BestQualityScale` | **main** · Default pixel scaling and optional best-quality size before orientation · 先按默认或最佳质量缩放，再修正方向 |
| 31 | `DefaultCropOrigin`, `DefaultCropSize` | **0.3.0** · Relative to active area, rounded edges · 相对有效区，边界取整。**main** · Fractional origin and size, area reduction and bilinear enlargement · 小数起点与尺寸，面积缩小、双线性放大 |
| 31–34 | `CalibrationIlluminant1`, `CalibrationIlluminant2`, `ColorMatrix1`, `ColorMatrix2`, `CameraCalibration1`, `CameraCalibration2` | **0.3.0** · One or two RGB calibrations, 3×3 matrices · 一至两组 RGB 标定。**main** · Multichannel matrices · 多通道矩阵。**main** · Custom illuminants · 自定光源 |
| 34–35 | `ReductionMatrix1`, `ReductionMatrix2` | **main** · Explicit 3 × N reduction for N > 3 when no forward matrix is used · 无前向矩阵时按指定矩阵降维 |
| 35–36 | `AnalogBalance`, `AsShotNeutral`, `AsShotWhiteXY`, `BaselineExposure` | **0.3.0** · RGB analog balance, neutral or xy white, exposure in EV · 模拟平衡、拍摄白平衡、基准曝光。**main** · N-channel balance and neutral · 多通道平衡和中性向量 |
| 37–40 | `BaselineNoise`, `BaselineSharpness`, `BayerGreenSplit`, `LinearResponseLimit`, `ChromaBlurRadius`, `AntiAliasStrength`, `ShadowScale` | **main** · Sensor and rendering hints · 噪声、锐化、绿色差异、线性范围、色度、抗锯齿与阴影提示 |
| 39–42 | `CameraSerialNumber`, `LensInfo`, `DNGPrivateData`, `MakerNoteSafety`, `RawDataUniqueID` | **main** · Equipment, private payload handling and raw identity · 设备信息、私有数据处理和原片标识 |
| 42–43 | `OriginalRawFileName`, `OriginalRawFileData` | **main** · Recover embedded originals and companion data · 提取内嵌原文件及附属数据 |
| 44 | `ActiveArea`, `MaskedAreas` | **0.3.0** · The former defines the active sensor rectangle · 前者确定有效区。**main** · Read the separate masked rectangles · 读取后者指定的遮光矩形 |
| 45–46 | `AsShotICCProfile`, `AsShotPreProfileMatrix`, `CurrentICCProfile`, `CurrentPreProfileMatrix` | **main** · Embedded ICC v2/v4 matrix, gray or A2B0 with optional pre-matrix · 内嵌 ICC 矩阵、灰度或查表路径及前置矩阵 |

### 1.2–1.4

| PDF | Tags / 标签 | Status and limits / 阶段与范围 |
| --- | --- | --- |
| 47 | `ColorimetricReference` | **main** · Scene, output and HDR-capable output. Skip scene tone mapping for both output modes · 区分场景和两种输出参考，后两者跳过场景色调映射 |
| 47–48 | `CameraCalibrationSignature`, `ProfileCalibrationSignature` | **0.3.0** · Use camera calibration on signature match, else identity · 签名不匹配时改用单位矩阵 |
| 48–49 | `ExtraCameraProfiles`, `AsShotProfileName`, `ProfileName` | **main** · CR directories, as-shot name, explicit name or index · 附加配置目录、拍摄时名称和手动选择 |
| 49, 59–61 | `NoiseReductionApplied`, `NoiseProfile` | **main** · Prior denoising and noise models · 既有降噪程度和噪声模型 |
| 49–50, 64 | `ProfileHueSatMapDims`, `ProfileHueSatMapData1`, `ProfileHueSatMapData2`, `ProfileHueSatMapEncoding` | **0.3.0** · One or two SDR tables, linear or sRGB value encoding · 一至两张 SDR 表，支持线性或 sRGB 明度编码。**main** · HDR and three-table use · HDR 和三表处理 |
| 51–52 | `ProfileToneCurve`, `ProfileEmbedPolicy`, `ProfileCopyright` | **main** · Natural cubic spline and metadata. No profile export · 自然三次样条与嵌入策略、版权信息，不单独导出配置 |
| 52–53 | `ForwardMatrix1`, `ForwardMatrix2` | **0.3.0** · White-balanced RGB to D50 XYZ · 白平衡后的 RGB 转 D50 XYZ。**main** · N-channel forward transform · 多通道前向变换 |
| 53–55 | `PreviewApplicationName`, `PreviewApplicationVersion`, `PreviewSettingsName`, `PreviewSettingsDigest`, `PreviewColorSpace`, `PreviewDateTime` | **main** · Embedded preview metadata, settings and color · 内嵌预览的生成信息、设置和色域 |
| 55, 66 | `RawImageDigest`, `OriginalRawFileDigest`, `NewRawImageDigest` | **main** · Validate stored image and original-file digests · 校验图像及内嵌原文件摘要 |
| 56 | `SubTileBlockSize` | **main** · Restore local blocks including partial edges before interleaving · 重排子块及边缘余块，再还原行列 |
| 56 | `RowInterleaveFactor` | **main** · Restore rows across strips and tiles for 1, 7, 8, 34892 and 52546 · 全部已支持的压缩方式都按整图还原交错行 |
| 56–57, 63 | `ProfileLookTableDims`, `ProfileLookTableData`, `ProfileLookTableEncoding` | **main** · Optional look before the tone curve (linear or sRGB V) · 曲线前使用可选的风格表，支持两种明度编码 |
| 58–59 | `OpcodeList1`, `OpcodeList2`, `OpcodeList3` | **0.3.0** · Selected operations in each list · 三张表均有部分实现。**main** · All three lists, see chapter 7 for placement and limits · 三张表的适用位置和限制见第 7 章 |
| 62 | `DefaultUserCrop`, `DefaultBlackRender` | **main** · Apply the user crop before orientation and report the black rendering hint · 在方向校正前应用用户裁剪，提供黑色渲染提示 |
| 63 | `BaselineExposureOffset` | **0.3.0** · Add the profile offset to the exposure baseline · 将配置偏移加入基准曝光 |
| 65–66 | `OriginalDefaultFinalSize`, `OriginalBestQualityFinalSize`, `OriginalDefaultCropSize`, `RawToPreviewGain` | **main** · Original dimensions for proxies and preview gain · 代理图对应的原始尺寸和预览增益 |

### 1.5–1.7.1

| PDF | Tags / 标签 | Status and limits / 阶段与范围 |
| --- | --- | --- |
| 68–70 | `DepthFormat`, `DepthNear`, `DepthFar`, `DepthUnits`, `DepthMeasureType`, `EnhanceParams` | **main** · Depth interpretation and enhanced image parameters · 深度换算与增强图参数 |
| 71–73 | `ProfileGainTableMap` | **0.3.0** · V1 spatial gain in linear reference RGB, Raw IFD then IFD0 · 第一版局部增益。**main** · Prefer V2 in the chosen profile, then V2 in IFD0 · 选中配置的第二版优先，其次为主目录的第二版 |
| 73–81 | `SemanticName`, `SemanticInstanceID`, `MaskSubArea`, `RGBTables` | **main** · Instance IDs, cropped mask placement, standalone export and weighted or sequential color tables · 实例编号、裁剪蒙版定位、独立导出、加权或顺序应用颜色表 |
| 81–83 | `CalibrationIlluminant3`, `ColorMatrix3`, `CameraCalibration3`, `ReductionMatrix3`, `ProfileHueSatMapData3`, `ForwardMatrix3` | **main** · Third calibration and shared weights for matrices and hue maps · 第三组标定，矩阵和色相表共用权重 |
| 83–85 | `IlluminantData1`, `IlluminantData2`, `IlluminantData3` | **main** · Custom xy or spectral data, CIE 1931 observer · xy 或光谱自定光源，采用 CIE 1931 标准观察者 |
| 86–88 | `ProfileGainTableMap2` | **main** · Byte, short, half or float gain values, range and gamma · 四种增益格式、值域和伽马 |
| 88–93 | `ImageSequenceInfo`, `ImageStats` | **main** · Sequence identity, frame order, weighted and per-plane statistics · 序列标识、帧顺序、加权和分通道统计 |
| 94–96 | `ProfileDynamicRange`, `ProfileGroupName` | **main** · HDR transfer, output hint and group. Preserve overrange in float PFM · HDR 编解码、输出提示和分组，浮点 PFM 保留超范围结果 |
| 97 | `ColumnInterleaveFactor` | **main** · Restore columns across strips and tiles for 1, 7, 8, 34892 and 52546 · 全部已支持的压缩方式都按整图还原交错列 |
| 97–98 | `JXLDistance`, `JXLEffort`, `JXLDecodeSpeed` | **main** · Optional JPEG XL encoding parameters. Distance 0 indicates lossless, a positive value indicates lossy · 可选编码参数，距离为 0 表示无损，正值表示有损 |

[Metadata guide / 元数据用法](metadata.md) · [Metadata / 元数据](../metadata.mbt) · [Profile gain / 局部增益](../profile_gain.mbt) · [Hue and saturation / 色相饱和度](../huesat.mbt)

## 5 · Stored samples to linear values · 从原始码值到线性值

| PDF | 0.3.0 | Planned / 后续 |
| --- | --- | --- |
| 99 · Linearization / 线性化 | Apply the lookup table, using the last entry above its range · 超出范围时取表尾 | **main** · Includes unsigned 17–32-bit indices. Nonempty tables on float inputs are rejected · 支持宽整数索引，浮点图像出现非空表会报错 |
| 99 · Black subtraction / 扣黑 | Use the repeating pattern relative to the active area · 从有效区左上角计算周期 | **main** · Larger patterns and horizontal/vertical deltas · 更大周期和行列差量 |
| 99 · Normalization and clipping / 归一化与裁切 | Divide by white minus the maximum black for that plane, clamp to [0, 1] · 各平面独立归一化 | **main** · Floating and wide integer ranges · 浮点及高位深整数。**main** · Maximum over realizable phases including both deltas · 计入两项差量，求实际存在的相位最大值 |

[Stored samples / 原始采样](../raw.mbt) · [CFA](../mosaic.mbt) · [X-Trans and other arrays / 非拜耳阵列](../pattern.mbt) · [Camera and synthetic checks / 实拍与合成验证](verification.md#单色与非拜耳阵列) · [LinearRaw](../linear.mbt) · [Independent reference / 独立对照](../tools/render_reference.py)

## 6 · Camera color to CIE XYZ · 相机色彩转换

| PDF | 0.3.0 | Planned / 后续 |
| --- | --- | --- |
| 100–101 | Three-channel matrix model, calibration signatures, one or two illuminants, interpolation in reciprocal temperature · 三通道矩阵、签名、单光源或双光源倒色温插值 | **main** · N-channel model · 多通道标定。**main** · Three calibrations and custom illuminants · 三光源和自定光源 |
| 101–102 | xy white ↔ camera neutral, iterative white estimation · 白点和相机中性色双向换算 | **main** · Least-squares white point for N > 3 · 多通道最小二乘法求白点。**main** · Three illuminants · 三光源 |
| 102–103 | Forward matrix or inverse transform with Bradford adaptation, then sRGB · 前向矩阵或逆变换与色适应 | **main** · Reduction, pseudoinverse and rectangular forward matrices · 多通道降维、伪逆及非方形前向矩阵 |
| 103–104 | SDR hue, saturation and value mapping in RIMM RGB · 在 RIMM RGB 中应用 SDR 色相、饱和度与明度映射 | **main** · HDR tables and profile rendering. The 1.2 note recommends reserving slot 3 for custom light so old readers can still use the first pair · 处理 HDR 表和完整配置。1.2 兼容建议面向写入方，将自定光源留在第三组可供旧版读取器继续使用前两组 |

[White balance / 白平衡](../temperature.mbt) · [Matrices / 矩阵](../color.mbt) · [Processing order / 处理顺序](../develop.mbt) · [Profile paths and limits / 配置流程与限制](camera-profiles.md)

## 7 · Opcode processing · 校正指令

The three lists act on stored codes, linear values and reconstructed channels, in order (pp. 58–59). **0.3.0** handled a subset. **main** reads the big-endian records and tracks both the default and required-only sequences. An unknown opcode or a minimum version above 1.7.1.0 is skipped if optional and rejected if required. Bit 1 permits omissions in a preview. The editor uses full-quality processing. Each operation clips its own result (p. 105). A malformed record boundary always fails.

三张表分别处理存储码值、线性值和重建后的通道。**main** 按大端读表，分别记录默认和仅执行必选指令两条路径。未知指令或最低版本高于 1.7.1.0 时，可选的跳过，必选的报错。标志位 1 允许预览省略该项，暗房仍按完整质量计算。每条指令独立限幅，记录长度越界一律报错。`info` 的 `applied` 和 `required_only` 分别表示两条路径会执行的指令。

| ID · PDF | Opcode / 指令 | Status and limits / 阶段与范围 |
| --- | --- | --- |
| 1 · 106–107 | `WarpRectilinear` | **main** · Radial and tangential terms, shared or per plane · 径向和切向，可共用或分通道 |
| 2 · 108–109 | `WarpFisheye` | **main** · Angle polynomial, shared or per plane · 鱼眼角度多项式，可共用或分通道 |
| 3 · 110 | `FixVignetteRadial` | **main** · All three lists · 三张表均可校正暗角 |
| 4 · 111 | `FixBadPixelsConstant` | **main** · Bayer lists 1–2, unsigned LONG marker · 前两表的拜耳图，完整无符号标记 |
| 5 · 112 | `FixBadPixelsList` | **main** · Bayer lists 1–2, points and rectangles, repeated repairs with ID 4 · 前两表的拜耳图，点、矩形及与 4 号组合的多次修复 |
| 6 · 113 | `TrimBounds` | **main** · Each trim resets the origin for the next operation · 每次裁边后重设原点 |
| 7 · 113 | `MapTable` | **main** · 1–65536 entries, extend short tables with the last entry · 短表延用最后一项 |
| 8 · 114 | `MapPolynomial` | **main** · Degrees 0–8 · 0–8 次多项式 |
| 9 · 115 | `GainMap` | **main** · Bilinear spatial gain · 双线性插值增益图 |
| 10 · 116 | `DeltaPerRow` | **main** · Per-row offset · 逐行偏移 |
| 11 · 117 | `DeltaPerColumn` | **main** · Per-column offset · 逐列偏移 |
| 12 · 118 | `ScalePerRow` | **main** · Per-row scale · 逐行缩放 |
| 13 · 119 | `ScalePerColumn` | **main** · Per-column scale · 逐列缩放 |
| 14 · 120–122 | `WarpRectilinear2` | **main** · Radius and reciprocal model. After applying an optional ID 14, skip only an immediately following ID 1 or 2 in the same list · 自定半径和倒数模型。执行可选的 14 后，只跳过同表紧跟的 1 或 2 |

IDs 7–13 honor the area, plane range and row/column pitches. IDs 4–5 require a Bayer mosaic, which is no longer present in list 3. Limits include 1024 records and 16 MiB per list, a one-million-site repair budget, 36 million channel samples in the warp row cache and 150 million in a full-frame buffer. A conservative derivative check with a 4096-interval budget can reject a valid but difficult warp. Unsupported required operations fail explicitly.

7–13 号按区域、通道、行列步长执行。4、5 号只用于拜耳阵列，第三表的图像已经重建。每张表最多 1024 条、16 MiB，坏点展开预算 100 万个位置。畸变行缓存和整图缓存分别限制为 3600 万、1.5 亿个通道采样。畸变单调性检查最多处理 4096 个区间，可能保守拒绝难以证明的有效参数。无法执行的必选操作会报错。

[Lists / 指令表](../opcodes.mbt) · [Planes / 整图运算](../opcode_plane.mbt) · [Point operations / 逐点运算](../lens.mbt) · [Defects / 坏点](../bad_pixels.mbt) · [Warp / 畸变](../warp.mbt) · [Evidence / 验证](verification.md#校正指令与坐标)

## Appendix A · Backward compatibility · 向后兼容

The numbers below follow Adobe's 20 compatibility notes. The version column concerns the file's minimum reader version. The last column tracks the underlying feature. **0.3.0** checks the declared version. **5** includes checking it against every feature actually used.

下表按附录的 20 个问题编号。版本列指文件对读取器的最低版本要求，最后一列指对应功能的进度。**0.3.0** 检查文件声明的版本，**第五阶段**补齐按实际功能核对声明的规则。

| No. · PDF | Feature and version rule / 功能与版本规则 | Stage / 阶段 |
| --- | --- | --- |
| 1 · 123 | Stored masked pixels require active bounds, minimum 1.1 · 保留遮光像素时指定有效区 | **0.3.0** |
| 2 · 123 | Legacy category 16 for DNG 1.0, standard lossless JPEG from 1.1 · 旧版无损差值编码 | **0.3.0** |
| 3 · 123 | Non-default sub-tile blocks, 1.2 · 非默认子块 | **main** · Enforce minimum 1.2 / 检查最低版本 |
| 4 · 124 | Non-default row interleaving, 1.2 · 非默认行交错 | **main** · Enforced for supported codecs / 适用于当前支持的压缩方式 |
| 5 · 124 | Non-default preview color space, 1.2 · 非默认预览色域 | **5** |
| 6 · 124 | CFA layouts 6–9, 1.3 · 错位排列 | **5** |
| 7 · 124 | Required opcodes set a version floor, starting at 1.3 · 按必选指令确定最低版本 | **main** · Opcode versions / 指令版本。**5** · File version cross-check / 文件声明核对 |
| 8 · 124 | Floating-point main image, 1.4 · 浮点主图 | **main** · Require `DNGVersion` ≥ 1.4. **5** · Backward-version diagnostics / 已核文件版本，待补向后兼容版本诊断 |
| 9 · 124 | Full-resolution transparency IFD (4), 1.4 · 全分辨率透明度 | **5** |
| 10 · 124 | Deflate main image, 1.4 · Deflate 主图 | **main** · Require `DNGVersion` ≥ 1.4. **5** · Backward-version diagnostics / 已核文件版本，待补向后兼容版本诊断 |
| 11 · 125 | Lossy JPEG main image, 1.4 · 有损 JPEG 主图 | **main** · 8-bit LinearRaw / 8 位线性相机数据 |
| 12 · 125 | Optional depth map · 深度图本身不提高最低版本 | **5** |
| 13 · 125 | Optional enhanced image · 增强图本身不提高最低版本 | **5** |
| 14 · 125 | Optional semantic mask · 语义蒙版本身不提高最低版本 | **5** |
| 15 · 125 | Optional spatial profile gain · 可选的局部增益表 | **0.3.0** · V1 / **main** · V2 |
| 16 · 125 | Required extended warp, 1.6 · 必选的第 14 号指令 | **main** · Rendering / 显影。**5** · File version cross-check / 文件声明核对 |
| 17 · 125 | Custom illuminant 255 in slot 1 or 2, 1.6. A third calibration alone does not raise the minimum · 前两组使用自定光源才触发此要求 | **main** · Process custom data / 处理光源数据。**5** · Backward-version check / 兼容版本检查 |
| 18 · 125 | JPEG XL main image, 1.7 · JPEG XL 主图 | **main** · Read older declarations on real cameras. **5** · Report writer version mismatches / 兼容相机旧声明，待补版本诊断 |
| 19 · 125–126 | Non-default column interleaving, 1.7.1 · 非默认列交错 | **main** · Enforced for supported codecs / 适用于当前支持的压缩方式 |
| 20 · 126 | Optional gain table in a camera profile IFD · 相机配置目录内的可选增益表 | **main** · Profile override / 优先使用配置中的表 |

[adobe]: https://helpx.adobe.com/camera-raw/desktop/dng-and-file-formats/digital-negative.html
[spec]: https://helpx.adobe.com/content/dam/help/en/camera-raw/digital-negative/jcr_content/root/content/flex/items/position/position-par/download_section_733958301/download-1/DNG_Spec_1_7_1_0.pdf
[jxl]: https://helpx.adobe.com/content/dam/help/en/camera-raw/digital-negative/jcr_content/root/content/flex/items/position/position-par/download_section_733958301/download-1/DNG_Spec_1_7_1_0.pdf#page=21
