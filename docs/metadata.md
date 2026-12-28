# Read and recover DNG metadata · 读取元数据和恢复原件

This product includes DNG technology under license by Adobe.

Follow the [native CLI example](guide.md#inspect-a-compressed-dng-with-the-native-cli). The following example uses the CC0 Canon EOS 5D Mark III DNG from that guide. Use a fresh output path each time.

按[原生命令行示例](guide.zh-CN.md#用原生命令行查看压缩原片)编译并下载原片，用佳能 #2649 检查拍摄参数、提取 XMP 并校验原片。输出文件不能已存在。

```sh
cli=_build/native/release/build/cmd/moondng/moondng.exe
photo=~/.cache/moondng/2649.dng
"$cli" info "$photo"
"$cli" check "$photo"
"$cli" tags "$photo"
"$cli" tag "$photo" ifd0 700 _build/canon.xmp
"$cli" verify "$photo"
```

Look for ISO 100, 1/53 s, a 6,303-byte XMP packet and one matching digest. The offline darkroom offers these file operations under **Info**. It checks the main file even while a preview or mask is selected. The download name for a recovered original ends in `-original.raw`, regardless of the stored filename or actual format.

这份样片的感光度是 ISO 100，曝光时间是 1/53 秒，XMP 共 6,303 字节，有一项摘要可校验。离线暗房在**信息**中提供附件提取和校验。切到预览图或蒙版后，校验对象仍是整份文件中的原片。浏览器把内嵌原件保存为以 `-original.raw` 结尾的文件，不执行文件标签里的路径。

**Privacy · 隐私**　Review JSON and extracted files before sharing them. They may contain GPS coordinates, serial numbers, authorship or a complete source photograph. The page works locally and omits location and serial numbers from its display. 分享前请检查 JSON 和附件。它们可能含有地点、序列号、署名或完整的原始照片。网页在本机处理，界面不展示坐标和序列号。

## Compatibility · 读取兼容性

`moondng check FILE` compares the version declarations with the features the file uses. For #2649 it reports a DNG 1.3 file, a declared minimum reader of 1.1 and a calculated floor of 1.0. A conservative declaration is fine. For #4264 the file declares 1.4 but carries a semantic mask and a profile gain table introduced in 1.6. Both are optional, so the report flags the file version twice while leaving the reader floor unchanged.

`moondng check FILE` 比较文件声明与实际使用的功能。#2649 自报 DNG 1.3，要求读取器至少支持 1.1。按主图所用功能推算，最低需要 1.0。相机把要求写高一点没问题。#4264 自报 1.4，却包含 1.6 才引入的语义蒙版和局部增益表。两项都可选，因此报告有两条版本提示，主图的最低要求仍为 1.0。

| Result / 结果 | CLI / 命令行 |
| --- | --- |
| No issues and image digests match or are absent · 无提示，图像摘要一致或缺失 | Exit 0, JSON with empty `issues` · 返回 0，JSON 中问题列表为空 |
| Compatibility issue or image digest mismatch · 有兼容提示或图像摘要不符 | Exit 1, JSON plus a diagnostic on stderr · 返回 1，输出 JSON，错误流给出提示 |
| Cannot read the structure, digest field or required samples · 文件结构、摘要字段或所需采样无法读取 | Exit 1, diagnostic on stderr without a report · 返回 1，错误流给出原因，无 JSON |

`check` adds `image_digest.status` and `image_digest.checks` to the report. The status is `match` when all stored image digests agree, `mismatch` when any differs, or `absent` when neither tag is present. Each check lists `tag`, `expected`, `actual` and `matches`. In MoonBit, `check_dng` and `check_dng_at` return the compatibility report and the array of image checks. A mismatch never blocks `raw` or `develop`.

`check` 的 `image_digest.status` 有三种结果。`match` 表示所有图像摘要一致，`mismatch` 表示至少一项不符，`absent` 表示两个标签都没有。`image_digest.checks` 逐项列出标签编号、文件自带值、实算值和匹配结果。MoonBit 的 `check_dng` 和 `check_dng_at` 返回兼容报告和图像摘要结果数组。摘要不符仍可用 `raw` 导出采样或用 `develop` 显影。

Read the header checks from `info` under `compatibility`, from `@dng.inspect_dng(bytes).compatibility` or in the darkroom under **Info → Compatibility**. `file_version` identifies the declared format. `backward_version` is the declared minimum, or the first two version bytes followed by zeros if `backward_version_explicit` is false. The largest value in `requirements` gives `minimum_reader`, starting at 1.0.0.0. See [Appendix A](dng-coverage.md#appendix-a--backward-compatibility--向后兼容) for the 20 rules and [verification](verification.md#读取兼容性) for the real files.

`info` 的 `compatibility`、库的 `@dng.inspect_dng(bytes).compatibility` 和暗房的**信息 → 兼容性**显示文件头检查结果。`file_version` 是文件版本，`backward_version` 是声明的最低读取版本。若 `backward_version_explicit` 为假，后者按文件版本前两位补两个零。`minimum_reader` 从 1.0.0.0 起算，取 `requirements` 中各项要求的最大值。参见[附录 A 的 20 条规则](dng-coverage.md#appendix-a--backward-compatibility--向后兼容)和[实拍核对](verification.md#读取兼容性)。

A strip or tile can include extra bytes after its complete payload. For uncompressed blocks the stored dimensions determine the row stride. For Deflate, `check` inflates the main image to verify the output length and Adler-32 before reporting a trailer. `info` only inspects the zlib header. The existing short trailer convention for a single packed strip stays quiet. Overlaps, missing samples and damaged checksums still fail.

条带或分块在完整数据后可以有尾部填充。未压缩数据按存储尺寸计算行长。对于 Deflate，`check` 会解压主图，核对输出长度和 Adler-32 后再提示有填充，`info` 只读 zlib 头。原有的单条带紧凑打包短尾仍按正常文件处理。块重叠、样本缺失和校验错误仍会报错。

For lossless JPEG, `info` checks `Tq` in the SOF3 frame header and `Se` and `Ah` in the first scan header (SOS) of each main-image strip or tile. It reports nonzero values that the decoder ignores. A header-only `check` covers the same fields. When verifying an image digest, `check` also reads later scans and reports these fields once per file.

对于无损 JPEG，`info` 逐条带或分块检查主图的 SOF3 帧头和首个扫描头（SOS）。帧头中的 `Tq` 或首个扫描头中的 `Se`、`Ah` 非零时，解码器会忽略这些值并给出提示。只读文件头时，`check` 的检查范围相同。核对图像摘要时，`check` 还会读到后续扫描头，整份文件只提示一次。

`issues` identifies version conflicts and missing or malformed fields. Checks cover orientation, the camera identifier, multichannel color matrices, stored black estimates with masked areas, auxiliary photometric types, enhancement descriptions and semantic names. Structural requirements for layouts, CFA tags and transforms are enforced while reading. The check does not decode every image or certify the entire file. Use `raw` to test the main samples, `extract` to read a particular layer and [`verify`](#originals-and-checks--原件和摘要) to include the embedded original in digest checks.

`issues` 列出版本冲突及缺失或有误的字段。检查包括方向、相机标识、多通道颜色矩阵、遮光区对应的黑电平估计、附图类型、增强说明和语义名称。存储布局、CFA 标签及变换的必要条件在读取时直接检查。检查通过不能证明所有图层都能解码或整份文件合规。用 `raw` 读完主图采样，`extract` 检查指定图层，[`verify`](#originals-and-checks--原件和摘要) 同时核对内嵌原件摘要。

If a directory repeats a tag, the last entry supplies the value. Exif, GPS and interoperability directories are terminal. A nonzero next pointer there is reported and ignored. A damaged optional field can be omitted while the image and other fields remain readable. See `issues` for details. The reader still checks the file ranges of known TIFF types, including earlier entries of a repeated tag. `verify` accepts a 16-byte digest stored as BYTE or UNDEFINED and fails on a malformed digest.

同一目录重复写了一个标签时，读取最后一项。Exif、GPS 和互操作目录是末端目录，遇到非零的后继指针会提示并忽略。可选字段写错时，程序会尽量保留图像和其余字段，具体原因见 `issues`。已知 TIFF 类型的存储范围照常检查，包括被后项覆盖的标签。`verify` 接受 BYTE 或 UNDEFINED 存储的 16 字节摘要，摘要格式损坏时明确失败。

A zero-count entry remains visible in `tags` and yields zero bytes with `tag`. The last entry wins even when empty. Optional fields then use their normal defaults. Missing required sample locations, precision or dimensions still block decoding. Padded DNG version fields use the first four bytes. A version shorter than four bytes is invalid. All these recoveries produce a warning and `check` exits with 1.

元素数为零的标签仍能在 `tags` 中看到，`tag` 导出零字节。最后一项为空时也不会读回前面的旧值。可选字段沿用缺省处理，缺少必要的采样位置、位深或尺寸仍会拒绝解码。DNG 两个版本字段有多余字节时取前四个，不足四个时报错。读者能继续处理的这些情况也会给出提示，`check` 返回 1。

If the first image directory points into a numeric tag value, the tag's length could be wrong. A plausible second directory makes the file ambiguous and stops decoding. The [Redmi Note example](verification.md#额外相机回归) points inside a matrix and its apparent directory would extend into the sensor strip. The reader reports the conflict and keeps the image.

首个图像目录的后继指针落在数值标签内时，标签长度也可能写错。如果那里仍可能有一幅图像，解码会停止，避免漏掉真正的主图。[红米 Note 样本](verification.md#额外相机回归)的指针落在矩阵里，按那里的项数读目录又会占用传感器数据。这个冲突可以判明，程序给出提示后继续解码。

Signed Exif fractions preserve valid exposure, aperture and focal length measurements. Two out-of-range coordinates discard the GPS fix including altitude. Rational noise coefficients undergo the same range checks as doubles.

有符号分数保存的有效快门、光圈和焦距仍可读取。经纬度都越界时，整组定位连同海拔一起略去。分数形式的噪声系数与双精度系数接受相同的范围检查。

A main image with an undefined `DefaultCropSize` fraction uses the active width or height for that axis. For example, `[0/0, 18/1]` on a 32 × 24 active area with zero origin gives a 32 × 18 crop. An all-zero `ActiveArea` uses the full image. Both repairs appear in `check`. An explicit zero size such as 0/1, an inverted rectangle or a crop outside the active area still fails. An enhanced image with two undefined crop dimensions inherits the main crop.

主图的 `DefaultCropSize` 分母为零时，按轴补入有效区的宽或高。例如有效区为 32 × 24、裁切起点为零时，`[0/0, 18/1]` 得到 32 × 18。四项全零的 `ActiveArea` 按整图处理。这两种修复在 `check` 中都有提示。明确写成 0/1 的零尺寸、颠倒的矩形和越界裁切仍报错。增强图的两个尺寸都未定义时，沿用主图裁切。

A color matrix or balance vector with the wrong number of entries is ignored independently. For example, three entries in a three-channel `CameraCalibration` give the default identity matrix for that light. Other lights keep their own matrices. A full set of numbers is read in the stored TIFF type. For a list of light codes, only the first code applies. `info` and `check` report these repairs. A missing third light or third color matrix leaves the first pair available. You can still export raw samples if the remaining matrices cannot support color rendering.

颜色矩阵或平衡向量的项数不对时，只忽略该项。例如三通道相机的 `CameraCalibration` 只写了三个数，该光源就用默认单位矩阵，其他光源的矩阵照用。数量正确的数值按实际 TIFF 类型读取，光源编号写了多个时取第一个。`info` 和 `check` 都会报告这些修复。第三组缺光源或颜色矩阵时仍可使用前两组。即使剩余矩阵不足以显影，也能导出原值。

Undefined elements of black levels, their row and column deltas and camera matrices count as zero. The remaining calibration must still be usable. `BaselineExposure` and `BaselineExposureOffset` each default independently to 0 EV. An all-zero `AsShotNeutral` or a zero coordinate in `AsShotWhiteXY` leaves the white balance unspecified. A partially zero neutral limits gains to 1,000. The 0/0 markers for unknown lens parameters and `NoiseReductionApplied` are valid.

黑电平、行列修正和相机矩阵中分母为零的项按零处理，恢复后的标定仍须可用。`BaselineExposure` 和 `BaselineExposureOffset` 分别默认取 0 EV。`AsShotNeutral` 全零或 `AsShotWhiteXY` 任一坐标为零时按未指定白平衡处理。中性向量部分为零时，增益最高为 1,000。镜头参数和 `NoiseReductionApplied` 中表示未知的 0/0 是合法值。

Unreadable preview text, an invalid noise estimate or a malformed JPEG XL encoder hint is omitted independently. This keeps other fields available. A layer without a readable semantic name cannot be extracted as a named mask.

例如，预览说明、噪声估计、JPEG XL 编码提示损坏时，会单独略去有问题的字段，其余信息仍可读。语义名称无法读取的图层不能当作具名蒙版提取。

## Fields · 字段

The CLI `info` result mirrors [Metadata](../pkg.generated.mbti) from `inspect_dng`. Missing optional fields can be absent in JSON. TIFF/EP fields in IFD0 fill gaps in the dedicated Exif directory. The following names apply to both CLI and library.

`info` 和库的 `inspect_dng` 用同一套字段名。优先读取独立 Exif 目录，缺项再从首目录找 TIFF/EP 信息。可选项在 JSON 中可能省略。

| Field | Meaning · 用法 |
| --- | --- |
| `capture` | Camera, lens, date, seconds, f-number, ISO, focal length in mm, copyright, GPS in signed degrees, IDs and stored digests. Interrupted GPS fixes have no usable location. 相机、镜头、日期、曝光秒数、光圈、感光度、焦距、版权、经纬度、标识及文件自带的摘要。定位中断时不输出坐标。 |
| `capture.iso_tag` | When `iso` comes from an extended Exif field, this is its tag number (34865 for SOS, 34866 for REI, 34867 for ISO speed). 当感光度取自扩展字段时，这里给出对应标签号，分别表示标准输出感光度、推荐曝光指数和 ISO 速度。 |
| `capture.packets`, `capture.iptc` | Packet locations and ordered IIM records. Repeated keywords stay separate. ASCII and declared UTF-8 application text are decoded when possible. 附件目录和有序 IPTC 数据集，保留重复关键词。其他编码或二进制内容可取原字节。 |
| `hints`, `masked_areas` | Noise models, sensitivity to sharpening, linear range, shadow and other rendering hints, masked sensor rectangles. An invalid masked rectangle drops the whole list with a warning. No automatic denoising or black re-estimation is inferred. 噪声模型、锐化、线性区间、阴影等提示和遮光矩形。任一遮光矩形无效时提示并忽略整组。保留相机黑电平，不擅自降噪或重估。 |
| `default_user_crop` | Top, left, bottom and right as fractions of the default crop before orientation. Affects rendering, aligned masks and probes. Full RAW export stays uncropped. 相对于默认画框的上、左、下、右边界，先裁剪再旋转。显影、蒙版对齐和取样都会使用，原值导出保留完整传感器范围。 |
| `sequence`, `image_stats` | Sequence ID and order (first frame 1, unknown index or count 0), per-plane and weighted means and distributions. 序列标识、帧次序、分通道及加权均值和分布。帧号从 1 开始，0 表示帧号或总数未知。 |

## Tag bytes · 标签原文

`tags` / `list_tags` return a directory, decimal tag, TIFF field type and element count. JSON encodes 64-bit `count` and packet `byte_count` as decimal strings. Pass the returned directory and tag to `tag` / `tag_bytes` for the value in file byte order, with no TIFF entry or alignment padding. An unknown field type can be listed but cannot be sized for extraction.

`tags` / `list_tags` 给出目录名、十进制标签、TIFF 类型和元素数。JSON 用十进制字符串保存 64 位计数，元素数和字节数要分开看。`tag` / `tag_bytes` 按文件原字节序提取标签值，排除目录项和对齐填充。未知类型可列出，无法推断长度时拒绝提取。

- `ifd0`, `raw`, `aux-N`, `exif`, `gps`, `interop` identify standard directories. A directory is listed once. `raw` can also address a main image in IFD0. 同一目录只列一次，主图在首目录时也能用 `raw` 读取。
- Other image-chain directories use `ifd-N`. Private pointers typed IFD/IFD8 or Kodak tag 33424 use names such as `ifd0.65000.0`, followed by `.next` for a linked directory. Use the returned name. 依照明确的目录指针查私有目录，不把任意整数猜成偏移。
- XMP (700), IPTC (33723), MakerNote (37500) and DNGPrivateData (50740) are available byte for byte. `parse_iptc` accepts an IIM stream. XMP stays an intact packet for an XML reader. MakerNote offsets can depend on the original file. `maker_note_safe` reports the writer's flag. XMP 原样交给 XML 阅读器。私有数据和厂商备注保留原文，不解释厂商协议。即使能导出，备注里的偏移也可能依赖原文件。

## Originals and checks · 原件和摘要

When `capture.packets` contains `original`, use `moondng original INPUT.dng OUTPUT` to recover the embedded file. This requires IFD0 tag 50828. The Canon example above has XMP only. Select a fork with `--part raw|resource|thm|thm-resource`. Missing parts fail before writing. `embedded_original` returns all four forks and their type and creator codes. `unpack_original` accepts just the compressed tag bytes and has no access to a separate digest.

只有首目录带 50828 的文件能用 `original` 提取原件。上面的佳能示例只有 XMP 附件。`--part` 可选择原文件、资源分支、THM 伴随文件及其资源分支。缺少指定部分时不会写文件。库函数 `embedded_original` 返回全部分支和类型、创建者代码。直接传入压缩标签值的 `unpack_original` 不会读取外部摘要。

`verify_digests` checks each stored digest independently. `verify` prints the tag, expected and computed values and `matches`. It exits with 1 on a mismatch or an empty list. Ordinary inspection and rendering do not trigger this extra read. A DNG checksum detects accidental changes and provides no proof of authorship.

`verify` 逐项返回文件自带值、实算值和匹配结果。没有摘要时输出 `[]`，和发现不符一样返回 1。平时查看信息或显影不会自动做这次读取。摘要用于发现意外损坏，不能证明拍摄者身份。

| IFD0 tag | Input to the DNG checksum · 校验对象 |
| --- | --- |
| 50972 | Legacy integer rows in little-endian order, before linearization. Floating point or a full transparency mask uses the newer tile rule. 旧版按行读取未线性化的整幅整数原值。浮点或带全尺寸透明蒙版时用新版分块规则。 |
| 51111 | Logical tiles up to 256 × 256, in plane order within a tile. Combine the full-resolution transparency mask where present. 新版按逻辑块、通道、行、列计算，包含适用的全尺寸透明蒙版。 |
| 50973 | Entire stored 50828 value including indices and compressed data. `original` checks this first if present. 比较压缩标签整体，含索引。若文件提供此摘要，恢复原件前会先检查。 |

For main compression 34892 or 52546, both image tags use the stored compressed blocks instead, including shared JPEG tables when present. See [verification](verification.md#元数据与原件) for test coverage and limits. 主图使用这两种压缩时，两种图像摘要均按所存压缩块计算，另计适用的共享 JPEG 表。

## Bounds · 资源限制

Use `list_tags_at`, `tag_bytes_at`, `embedded_original_at` and `verify_digests_at` for large BigTIFF inputs with an `Int64` length and an async range reader. Each call has a cumulative 512 MiB read budget. A web input is limited to 256 MiB. The four original forks may expand to 512 MiB in total. The reader allows 64 linked metadata directories, 16 MiB and 65,536 DataSets for IPTC, 64 KiB for sequence info, 4,096 statistics records and 1,024 points per sampled distribution.

大文件用带 `_at` 后缀的接口，传入 64 位文件长度和异步分段读取函数。每次调用累计读取上限 512 MiB，网页单文件 256 MiB，原件四个分支解压后合计最多 512 MiB。可追踪 64 个元数据目录。IPTC 最多 16 MiB、65,536 项，序列信息最多 64 KiB，统计记录最多 4,096 条，每组分布最多 1,024 个采样点。
