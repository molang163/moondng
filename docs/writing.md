# 保存原始感光值和调整

**This product includes DNG technology under license by Adobe.**

在[暗房](guide.zh-CN.md#在浏览器里使用暗房)选择**导出 → DNG**，可以选无损或瘦身。修改过照片时，选**调整 → 带上**就能把调整写进副本。要把同一套调整用于多张成片，见[配方和批量导出](batch.md)。

在仓库根目录执行，输出请选择新文件名。默认转存会保留原始感光值。需要缩小文件时，可以明确选择[有损 JPEG XL](#用有损-jpeg-xl-另存一份较小的-dng)。

```sh
moon run cmd/moondng --target wasm --release -- convert examples/7280.dng _build/adjusted.dng --recipe examples/edits.json
moon run cmd/moondng --target wasm --release -- recipe _build/adjusted.dng
moon run cmd/moondng --target wasm --release -- verify _build/adjusted.dng
```

第一条默认保留已有压缩块，只压缩未压缩的主图。写完从磁盘读回，把所有通道、遮黑边和浮点零的符号逐值核对，同时检查新摘要和调整。只有核对成功才会用指定的文件名保存。强行中断时，同目录可能留下一份隐藏的 `.moondng-*.tmp` 临时文件，可以用原来的输出名重试。第二条能读到 [示例配方](../examples/edits.json) 的曝光 +0.75、色温 5100 K 和色调 −6，第三条应显示 `51111` 和 `"matches": true`。只想压小原片就省掉 `--recipe`，已有的 XMP 会逐字节保留。原本已经压缩过的文件可能变大。

**归档前先验原片。** `convert` 显示的 `verified` 只说明新副本通过了写入和读回检查。要确认原片的感光值是否与拍摄时记录的摘要一致，请在转存前运行 `moondng verify INPUT.dng`。没有摘要和摘要不符都会返回 1。用 `moondng check INPUT.dng` 查看 `image_digest.status`，`absent` 表示无摘要可核，`mismatch` 表示不一致。

Native 端把上面的 `wasm` 换成 `native`。JS 与 Wasm GC 端用 Node 处理文件，编码、解码和像素核对都在 MoonBit 中完成。

```sh
moon build cmd/convert --target js,wasm-gc --release
node cmd/convert/main.mjs --target js convert examples/7280.dng _build/node.dng --recipe examples/edits.json
node cmd/convert/main.mjs --target wasm-gc recipe _build/node.dng
```

## 调整存在哪里

`--recipe` 和 `@write.parse_recipe` 都接受以下输入。后者返回调整参数和预览采样设置。只需调整参数可用 `@write.parse_edits`。

- 调整本身。只调一个色带和裁剪宽度，可以写 `{"mixer":[{"hue":23}],"geometry":{"width":0.75}}`。色带从红色开始，省略的后续色带取中性值。曲线上的点用 0 到 1 表示，横坐标递增，相邻点至少隔 1/256。要把一张照片的调整用于下一张，把 `recipe` 命令的输出存为 JSON，再交给 `--recipe`。
- 暗房保存的第 1 版 `.moondng.json`。文件里有完整的 `edits` 对象和预览采样设置 `sampling`。长边、质量和输出位深只用于单独导出的成片。
- 从 DNG 读出的配方。`recipe` 命令输出含 `version`、`edits` 和 `sampling` 的 JSON。旧文件没有采样设置时只返回调整参数。两种结果都能直接交给 `convert` 或 `develop` 的 `--recipe`。`batch` 需要带导出格式的完整配方。

在暗房里同时打开多张照片时，胶片条会占用一部分预览区，配方里保存的采样高度（`sampling.height`）可能比单独打开时小。

重复键、拼错的调整名、超出范围的值或保存时会丢失的点都会报错。比如局部曝光少写了最后一个字母，错误信息会指出 `locals[0].exposur`。

写入配方时，如果原片没有 XMP 或标签为空，程序会新建带 `xpacket` 起止标记的 UTF-8 数据包。已有的外层标记原样保留。

主目录的 XMP（标签 700）里有两份信息。

- `crs:` 是 Adobe Camera Raw 的基础参数，包括曝光、明暗、白平衡、清晰度和饱和度等。传入配方会更新这些全局设置。若原片的 RDF 容器为空，首次保存会补上描述节点。缺省滑杆取暗房默认值，已有的其他命名空间、配置、快照和嵌套外观继续保留。
- `moondng:Edits` 是暗房配方的 UTF-8 JSON，经 Base64 编码。`recipe` 命令只读这份配方，缺失时输出 `null`。笔刷、局部蒙版和色调映射在不同软件里没有一一对应的表现。内嵌预览显示调整后的效果。默认显影仍从感光值开始，调整不会写进这些值。

指定配方后，命令行和 `@write.verify` 会分别核对暗房配方与写入的全局 Camera Raw 属性。读回时若配方或同一项全局调整重复，或含有多余的自动色调设置，核对会失败。在仓库样片、带原有 XMP 的 #2649 和红米 #3974 上，Adobe XMP Toolkit 读回的 47 个 Camera Raw 属性都符合示例，包括八个色带的默认值。另在前两张里把红色色相改成 +23、橙色饱和度改成 −21、橙色明亮度改成 +31，三项都能单独读回。Adobe `dng_validate` 重写仓库样片后，仍能取出这两份设置。未用 Lightroom 或 Camera Raw 桌面界面做视觉对照。

## 内嵌预览

在文件管理器里看 DNG，看到的通常是相机或显影软件存进去的预览。转存时按下面三种情况处理。

| 操作 | 副本里的预览 |
| --- | --- |
| 无损转存，省略 `--recipe` | 原来的预览和缩略图逐字节保留 |
| 有损转存，省略 `--recipe` | 把相机的大预览缩到长边 1600，保留相机的显色。长边已在 1600 以内的预览原样保留。没有预览时用默认设置显影 |
| 指定 `--recipe`，无损或有损 | 按原片和这份调整重新显影，替换首帧的大预览，长边最多 1600 |

没有更改配方时，IFD0 里长边不超过 256 像素且能正常读取的缩略图会逐字节保留，反复瘦身也不会重压。更换或清除配方时会一起重绘缩略图。新图都是质量 80、4:2:0 的 sRGB JPEG，不放大小图。只更新首帧的普通预览，保留缩小的 RAW、遮罩、深度图和后续帧。相机的单条带 YCbCr JPEG 可以先按各分量的采样率缩小，再转成 RGB，避免为五千万像素的预览另建全尺寸 RGB 图。需要重新显影时会先解码一份原始图像，再逐条带输出 JPEG。

用库时可以把配方里的编辑参数和采样范围传给 `@write.convert_verified(source, edits~, sampling~)`。只给编辑参数时，采样范围默认为 2048 × 2048，按桌面方式计算。预览和单独导出的 JPEG 共用显影流程。DNG 读者还要应用 IFD0 的方向，所以写入前先把旋转、镜像和裁剪框变回存储方向。新预览记录应用名 `moondng` 和设置名 `Camera`、`Default` 或 `Recipe`。后两种把编辑参数序列化为 UTF-8 JSON，用这串字节的 MD5 写入 `PreviewSettingsDigest`。相机缩图无法得知原有的显影参数，省略这项。

[预览检查脚本](../tools/verify_preview.py) 需要 Pillow、NumPy、tifffile 和 Adobe `dng_validate`。脚本比较标签和摘要，在同一存储方向、尺寸和采样设置下逐像素对照独立导出的 JPEG，并检查 Adobe 是否出现新诊断。加 `--lossy` 可复测带配方的有损副本。

用仓库样片和两张佳能照片（#2649、#1031）试过，预览和缩略图解码后都与对应的导出图逐像素相同。另把样片的方向分别设为 TIFF 的八种取值，配合旋转、镜像和斜裁，逐一做了相同的对照。查看器会先解码 JPEG 再旋转，直接导出竖图则先旋转再压缩。两者的 JPEG 分块不一定重合。把这八组显示结果缩到 128 × 128 对照，按 8 位刻度计算，最大的均方根误差是 0.83。

不带调整做普通无损转存，两张佳能的预览和附图合计 1,204,276 字节，逐字节相同。另用 iPhone 12 Pro 的 #4264 做有损转存，语义遮罩的 146,585 字节也全部保留。

```sh
moon build cmd/moondng --target native --release
python3 tools/verify_preview.py examples/7280.dng --sdk /path/to/dng_validate
```

## 从零写一张

[可运行示例](../examples/create/main.mbt) 构造一块 640 × 480 的 RGGB 传感器，生成 12 位色阶，再解码对照 307,200 个感光值。

```sh
moon run examples/create --target wasm --release -- _build/ramp.dng
```

在 `moon.pkg` 中导入 `"molang163/moondng" @dng`、`"molang163/moondng/write"`。[完整接口](../write/pkg.generated.mbti) 支持三种来源。

| 手里有的材料 | 调用方式 |
|---|---|
| 原 DNG 与可选配方 | `@write.convert(source, edits~)`，用 `@write.verify(source, result, edits~)` 复核。`@write.read_edits(result)` 取回调整参数 |
| 全幅像素与相机信息 | `@write.encode(data, width~, height~, bits~, camera~)`，彩色相机提供行优先的 XYZ 到相机 3×3 矩阵、标定光源和三项 AsShotNeutral |
| 合成像素与参考 DNG | `@write.replace(source, data, bits~, black~, white~, noise_profile~)`，沿用相机配置和裁剪，清掉旧预览、遮罩、线性化表和摘要，再为新像素生成摘要 |

像素按未旋转、未裁剪的传感器坐标逐行排列。Bayer、X-Trans 和单色每点一个值，LinearRGB 每点依次 R、G、B。滤色阵列从有效区域左上角开始。`U16` 可写 8–16 位，`U32` 写 32 位，`F32` 可写 16、24 或 32 位。窄格式装不下原值时会报错。实拍若像 Galaxy S23 #6734 那样有超出 SOF3 标称精度的原值，转存会扩到 16 位并保留原白电平。

## 分块与兼容性

默认的 `--compression auto` 通常会原样复制已压缩的主图块。部分大疆照片的 JPEG 块末尾带有依赖扇区对齐的相机填充数据，这时会重新做无损压缩，感光值不变。DNG 1.0 的无损 JPEG 使用旧的差分和补位规则，升级文件版本时也会无损重编。若主图未压缩，1–4 通道的 8–16 位整数通常用无损 JPEG（`jpeg`），32 位整数和浮点用带预测器的 Deflate（`deflate`）。明确指定 `jpeg`、`jxl`、`deflate` 或 `none` 会重新编码，`none` 写未压缩条带。JPEG 用 SOF3 左值预测和每块独立的 Huffman 表，目标约 128 KiB 未压缩数据。能整除时把相邻两列或四列 CFA 分到不同分量，让预测器跟随同色感光点。块边补齐的样本不会参与原图摘要。

原片已用有损 JPEG（`Compression=34892`）时，`auto` 会逐字节保留原 JPEG 块和共享表。这样不会再损失细节，也无法恢复拍摄时已丢弃的信息。LibRaw 读取这类原片时会应用相机的多项式曲线，保留码流也保住了这种读法。指定 `--compression jpeg` 可强制把解码值改存为无损 SOF3，文件可能变大，LibRaw 导出的值也可能因曲线处理不同而改变。

重新编码为无损格式时会检查较宽的 JPEG XL 和无损 JPEG 码流。只有原码超出 TIFF 标称位深时，才把这些 9–15 位图的输出改为 16 位。原码、线性化表和白电平均沿用原图。例如，10 位图中的 1024 仍写成 1024，缺省白电平 1023 会明确写入文件。多块图可能需要多解码一遍来确定位深。

`@write.transcode(source)` 返回 `(enc, rows)`。在 `enc.rows_needed()` 大于零时，把 `enc.pull(rows)` 返回的各块按顺序交给输出端。最后把 `enc.finish()` 返回的目录放在所有块之前。新建与替换可直接使用 `Encoder::new` 和 `Encoder::replace`。改过像素请用替换接口。未压缩、SOF3 和 Deflate 每 256 行按摘要所需的逻辑小块计算，和实际压缩分块相互独立。预览、Exif、GPS、相机配置与私有数据可能相互引用，移动目录时需同步修正指针，不能移动的 MakerNote 要留在原位置。

经典 TIFF 可先预留 `enc.header_size` 字节再回填。预计可能超过 4 GiB 时先分开保存各块，等最终大小确定再拼接，BigTIFF 的目录更宽。

分段核对时，从写好的文件读回前 `enc.header_size` 字节，用 `@write.Verifier::new(source, header, file_size, edits~, sampling~, kept_original=enc.kept_original(), lossy_jxl?=enc.lossy_distance())` 开始。每次按 `check.next_range()` 给的偏移和字节数取数据，交给 `check.push(data)`。若要的行还在缓存里，字节数为零，传入 `b""`。返回 `None` 时调用 `check.finish()`，确认没有漏行且摘要一致。

四端命令行每次从磁盘读回最多 1 MiB 的文件头，和 `enc.finish()` 的结果逐字节对照，覆盖目录、相机信息、预览和其他帧。全部相同后复用这份文件头，按行分段核对主图。它们会保留最多 512 MiB 的源文件，输出上限是 2,147,483,647 字节。多帧附图可能很大，源文件若只有一条压缩条带或采用全局交错排列，也可能需要一幅解码缓冲。

少数三星手机把末尾的 YCbCr 预览长度写成实际字节数的两倍。只有单条带、偶数宽高、特定的位深标法和文件结尾都与每像素 1.5 字节吻合时，才按实际长度保存预览。预览的原始内容和位深标签沿用原片，Adobe 仍会指出原有的位深问题。

转存三星 DNG 时，写出器会检查文件末尾的 SEF 107 索引。记录的偏移、长度、类型和名称长度都有效，且数据连续时，整段记录会随副本保存并在读回时逐字节核对。拍摄模式、专业模式白平衡、拍摄时间和移动国家码等私有信息也会留在副本里。其他版本、索引损坏或记录不连续的尾部不复制。

部分大疆 DNG 的厂商备注（MakerNote）指向备注之外的数据。写出器会把已核实的两种小端布局中的数据留在原偏移处。FC4382、FC9113、FC9184 的备注只有 0x1002 一项。FC9287 的四项备注中，0x1001 的 20 字节后面紧跟着 0x1002 的数据。其他布局仍保留备注本体，不推测外部引用，也无法恢复旧副本已丢失的数据。

## 用有损 JPEG XL 另存一份较小的 DNG

**保留原片。** 有损压缩会改变像素，适合制作可继续调整的副本。读这种副本的软件需要支持 JPEG XL。下面的命令只在输出路径不存在时写入。

苹果自带的软件也能打开瘦身副本。在 macOS 26.7.3（Intel）上，用 Core Image 强制显影 RAW 和用 `sips` 另存 PNG 各试了两次，六张原片和它们的有损副本都能出图。按同一种读法比较长边 320 像素的图，副本与原片的线性平均亮度最多相差约 0.0164 档（#2649）。

六张是 #5961、#7280、#2649、#2640、#915 和 #7751，距离均为 0.2，其中 #7280 用 `--distance` 强制有损。测 #915 时副本还没有写明默认裁切尺寸，读出的原片和副本都是 4032 × 3024。

```sh
moon run cmd/moondng --target wasm --release -- convert examples/7280.dng _build/small.dng --lossy
moon run cmd/moondng --target wasm --release -- convert examples/7280.dng _build/custom.dng --distance 0.3 --recipe examples/edits.json
```

`--lossy` 对已识别为有损的主图沿用自动模式，避免再次损失。通常会原样复制压缩块。如果有损 JPEG（`Compression=34892`）末尾的非零填充依赖原文件的扇区边界，就把解码后的通道值改用无损 JPEG 保存。这时副本可能更大。给 #1033 人工补上这类填充后，瘦身副本从 2,485,248 字节增至 9,050,354 字节，31,363,200 个通道值与输入一致。

对其他原片，Bayer 和单色图试用距离 0.2，线性 RGB 试用 0.5。只有整份 DNG 比同样调整下的无损副本更小时才采用有损结果。大小相同也选无损。暗房的「瘦身」遵循同一规则。

例如第一条命令会把适马 #7280 从 2,190,336 字节压到 886,668 字节，并提示已选无损。强制距离 0.2 则是 1,104,442 字节。带上示例配方时，两个结果分别为 1,035,014 和 1,118,652 字节。

`--distance` 接受 0.1 到 3，单独写也会启用有损压缩。指定距离会按该值重新编码，即使原片已有损。数值越小通常越接近原图。两者均可搭配 `--recipe`，均与 `--compression` 互斥。`--compression jpeg` 和 `--compression jxl` 都是无损压缩。

为避免每张照片都压缩两次，程序先算无损主图至少要占多少字节。已压缩的主图按原块长度和偶数字节对齐计数。未压缩的主图会用无损 JPEG，每个样本至少要 1 位 Huffman 码，再加横向预测差值的必需位数。每块的首列、填充和标记都不计入这部分差值。若有损整份文件已小于或等于这个下限，直接选有损，因为无损文件还得加文件头。否则把无损文件头、预览和元数据也算进去，必要时按块试编码，超过有损大小就停止。

用 Pixel 6 Pro 的 16 位原片 #5961 运行 `convert --lossy`。在同一物理核上交替跑五轮，补边前（`e7c8f33`）和补边后（`d54deea`）的文件分别为 5,642,092 和 5,642,432 字节。Native 命令行的中位耗时分别为 2.311 和 2.271 秒，进程峰值内存（RSS）的中位数分别为 38.2 和 39.9 MiB。

网页和库可调用 `@write.convert_verified(source, edits?, lossy=true)`。传入原文件字节和可选的 `@edit.Edits`，得到已读回校验的 DNG 字节。省略 `lossy` 会逐值核对原始感光值。要指定距离，用 `@write.convert(source, compression=LossyJPEGXL(0.3))`，再用 `@write.verify(source, result, lossy_jxl=0.3)`。`enc.kept_original()` 只在原样复制时为真，`enc.lossy_distance()` 只在本次有损编码时返回距离。有损校验检查每个块能否解码、距离和布局是否正确、摘要和配方是否匹配。它不能衡量画质。

X-Trans、32 位整数、浮点或黑电平布局超出有损编码范围时，`--lossy` 会直接按默认方式无损保存，在标准错误中提示原因。显式指定 `--distance` 仍会报错。

瘦身时，若读不出需要缩放的相机预览或缩略图，程序会从 RAW 重新显影，并在标准错误中提示。流式编码器的 `preview_rebuilt` 字段与 `convert_verified` 的同名回调会报告这次修复。显式更换配方时本来就会重绘预览，不触发这条提示。

`convert_verified` 的可选回调 `fallback` 在改存无损时收到 `true`。若原因是该图不支持有损编码，`lossy_unavailable` 也会收到 `true`。流式调用 `transcode` 时可读 `enc.lossy_unavailable`。写 `AutoLossyJPEGXL` 时，在最后一次 `pull` 后调用 `enc.smaller_lossless()`。若返回 `Some((alt, reader))`，丢弃已暂存的块，改用这对对象写入和验证。若返回 `None`，继续用原编码器。

传入 `progress=p => report(p)` 可以接收整数百分比。预览占 0–15%，亮度统计和编码占 15–50%，读回校验占 50–100%。进度只递增，摘要校验通过后才报告 100。

输入支持 8–16 位整数 Bayer、单色和三通道 LinearRaw。黑电平最多按 2 × 2 重复，暂不支持逐行、逐列偏差和存储域的校正指令。先在线性化和扣黑后统计有效区域各通道的亮度范围，再用三次曲线给暗部多分配一些码值。两端各允许舍去约十万分之一的极端值。文件把反变换写在 `OpcodeList2` 的开头，解码器会在原有镜头校正之前还原亮度。[内嵌预览](#内嵌预览)单独写入，保留语义遮罩等辅助图。

Bayer 把每个 2 × 2 单元的四个位置分开，按半幅宽高分块。右侧和底部不足一块时，在各自平面内重复最靠边的同色像素，并写明原有效区和默认裁切尺寸。需要补边且带主图透明度蒙版的照片不能用这种方式瘦身。

Bayer 的行列交错系数均为 2，要求 DNG 1.7.1。单色和三通道不做交错，要求 DNG 1.7。所有块用 16 位 JPEG XL VarDCT，`JXLDistance` 记录所选距离。纯 MoonBit 编码器没有与 libjxl 一一对应的速度和工作量档位，因此省去这两项可选提示。

[实拍对照脚本](../tools/verify_lossy_jxl.py) 需要 NumPy、tifffile、imagecodecs、Adobe DNG SDK 1.7.1 的 `dng_validate` 和接入该 SDK、定义了 `MOONDNG_USE_DNGSDK` 的 [libraw_compare](../tools/libraw_compare.cpp)。要复现下表的结果，把 `input.dng` 换成表中原片的路径，例如 [Pixel 6 Pro #5961](../tools/samples.tsv)。表中三张佳能和仓库自带的适马 #7280 会超过下文的文件大小上限，脚本会返回非零。

```sh
moon build cmd/moondng --target native --release
python3 tools/verify_lossy_jxl.py --libraw _build/libraw_compare input.dng
```

脚本先用 Adobe 的 `-lossyMosaicJXL`（Bayer）或 `-proxy 65535`（三通道）生成参照文件，再把它的距离传给 `convert`。逐块用 libjxl 解码，独立计算摘要，把 libjxl、moondng 和 LibRaw 读出的数据与 Adobe 第一阶段的像素比较。逆颜色变换有浮点舍入，前两者最多允许相差一个 16 位码值。LibRaw 与 Adobe 共用 JPEG XL 解码路径，要求完全一致。

画质用同一套 Adobe 默认显影比较。原片和两份副本都输出 16 位 RGB TIFF，分别对原片计算所有通道的均方根误差，再除以 257 换成 8 位刻度。显影误差高于 Adobe 副本、整份文件超过体积上限、出现新诊断或读回失败，脚本都会返回非零。

脚本沿用 0.6.0 的体积上限，通常是 Adobe 副本的 1.25 倍。只有按原片 SHA-256 识别的佳能 #2649 单列为 1.26 倍，这张小图需要从 1920 × 1080 补到 1920 × 1152。

保留相机缩略图后，佳能 #2649、#1031、#6584 的整份文件分别是 Adobe 的 1.34、1.40、3.29 倍，三张都超过上限。它们的未压缩缩略图分别占 109,824、131,328、195,075 字节。#6584 的缩略图比主图的 62,442 字节还大。单看主图压缩块，三张分别是 Adobe 的 1.13、0.98、1.08 倍。

下表用 `--distance` 指定压缩距离，按 raw.pixls.us 的实拍编号列出字节数。moondng 和 Adobe 两列都算整份文件，预览一列列出 moondng 文件里预览和缩略图占用的字节数。末列是显影误差，越小越好。每行两份副本使用相同距离。#6584 采用 Adobe 为这张小图选择的 1.0。

| 相机 | 距离 | 原片 | moondng（含预览） | 其中预览 | Adobe | 误差（moondng / Adobe） |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Galaxy S23 Ultra #7104 | 0.5 | 79,999,280 | 3,653,741 | 173,925 | 3,915,584 | 0.4702 / 0.5013 |
| Pixel 8 Pro #7751 | 0.2 | 45,101,750 | 20,029,242 | 237,149 | 17,409,032 | 0.5239 / 0.6462 |
| Pixel 6 Pro #5961 | 0.2 | 11,932,956 | 5,642,432 | 119,277 | 5,102,682 | 0.5469 / 0.5620 |
| 小米 HM NOTE 1LTE #3974 | 0.2 | 16,412,202 | 7,367,926 | 173,337 | 6,474,608 | 0.4614 / 0.6783 |
| EOS 5D Mark III #2649 | 0.2 | 1,831,164 | 1,666,340 | 269,136 | 1,240,510 | 0.2489 / 0.3849 |
| EOS 5D Mark III #1031 | 0.5 | 63,674,890 | 1,077,928 | 262,813 | 769,196 | 1.1926 / 1.1994 |
| EOS-1D X #6584 | 1.0 | 2,689,240 | 263,608 | 195,075 | 80,194 | 2.6419 / 2.8264 |

七份副本共 261,098,928 个 16 位样本，libjxl 和接入 SDK 的 LibRaw 与 Adobe 读数相同，moondng 最多相差 1。这里比较的是副本在不同读者中的读数，原片与副本的画质差异见表中末列。另测 iPhone 12 Pro #4264，四方可以读回，Adobe 的代理写出报分块数量不符，无法做同距离对照。

整份文件还包括附图和相机数据。比如 #7104 原有约 8.32 MB 的预览，#1031 的副本保留了 Adobe 代理文件省去的私有数据。单看 #7104 主图，moondng 用 3,421,002 字节，Adobe 用 3,848,451 字节。把进入 Adobe 编码器的同一批 16 位分块交给 cjxl 0.13.0，以相同距离、工作量 7、解码速度档 4 编码，主图用 4,360,068 字节。这个比较只覆盖表内的拍摄条件。

用 `d54deea` 在桌面 Chrome 159、Ryzen 7 6800H 单核、Wasm GC 上各跑五轮。从读文件到返回字节并校验，#7104 和 #7751 的中位耗时分别为 12.89 和 11.21 秒。计入主机和模块间的复制，排除模块加载、计时后做的 SHA-256 和保存到磁盘。手机及 Lightroom 尚未实测。用装有 Playwright 和 Chrome 的环境运行[计时脚本](../tools/benchmark_convert.py)，加 `--before 旧版.wasm` 可交替计时。

```sh
moon build cmd/convert --target wasm-gc --release
python3 tools/benchmark_convert.py --distance 0.2 input.dng
```

## 可选的无损 JPEG XL

用 `--compression jxl` 或给写出函数传 `compression=LosslessJPEGXL`。要求读者支持 DNG 1.7 和 JPEG XL。普通版 LibRaw 0.22.3 拒绝这种文件，接入 Adobe DNG SDK 的版本可以读取。若要兼顾旧软件，保留默认的 `auto`。

```sh
moon run cmd/moondng --target wasm --release -- convert examples/7280.dng _build/jxl.dng --compression jxl --recipe examples/edits.json
```

支持一或三通道的 8–16 位整数和 16 位浮点。每块最大 256 × 256，用纯 MoonBit 写独立的 Modular 码流，`JXLDistance` 为零。整数放在 16 位码流的低位，不做缩放。8 位输入的 TIFF 位深也扩到 16 位，保留原白电平和线性化表，避免带 SDK 的 LibRaw 把两个相邻的字节当成一个感光值。半精度浮点按原始位模式编码。

三通道整数图像通常有不少细节在红、绿、蓝三个通道里重复。编码器逐块比较直接写 RGB 和可逆地拆成亮度、两个色差（YCoCg-R）各需多少字节，连同码表和补齐位一起算，只写较小的一种。色差可以为负，计算时用 32 位有符号整数，只需额外保留上一行。

JPEG XL 和原样保留的有损 JPEG 先对每个压缩块的有效字节求 MD5，若有共享 JPEG 表则在末尾追加表的 MD5。按目录顺序拼接这些摘要求一次 MD5 就得到标签 51111。块间对齐字节和独立透明蒙版不计入。换压缩方式后这个摘要会变，命令行仍会逐值比较解码前后的感光数据。

下表只计主图压缩数据，单位为字节。用 `cjxl` 0.13.0 对同一批带边缘填充的块逐块做无损编码，`-d 0 -e 7`，扣除容器开销。Adobe DNG SDK 1.7.1 按自己的方式对完整图像分组和重排。#7280 上 SDK 选择了普通无损 JPEG，因此该格留空。

| 实拍 | moondng | cjxl | Adobe JPEG XL |
|---|---:|---:|---:|
| #7280 | 788,820 | 841,861 | — |
| #2671 | 456,119 | 463,847 | 395,519 |
| #2649 | 1,367,660 | 1,264,253 | 1,230,925 |
| #3974 | 8,100,279 | 7,797,607 | 7,441,193 |
| #1031 | 16,995,278 | 14,498,771 | 14,325,579 |
| #6734 | 20,504,954 | 18,783,697 | 18,765,721 |

在三通道的 #1031 上，逐块选择色差编码把主图从 19,677,266 字节减到 16,995,278 字节，省了 13.63%。同一张照片的另一份压缩原片 #1032 得到相同的主图摘要。#6734 从 21,264,212 字节减到 20,504,954 字节，超出 4095 的 7,489 个值也全部保留。这两种照片上，`cjxl` 和 Adobe 都能压得更小。

用 Ryzen 7 6800H 单核 Native release 对 #1031 转存，含示例配方和读回核对。直接写 RGB（`a3277c1`）与逐块选择交替跑七轮，耗时中位数分别为 1.859 和 2.275 秒，峰值内存中位数为 107,648 和 107,788 KiB。

另一次在 #3974 上用同一版本（`f443946`）交替跑七轮，无损 JPEG 用 0.948 秒、峰值 35,400 KiB，JPEG XL 用 1.000 秒、峰值 37,964 KiB。其他任务的负载随时间变化，速度只在同一批里比较。

[对照脚本](../tools/verify_jxl_write.py) 用 imagecodecs 调用 libjxl 逐块读回，用 Python 复算摘要，并对照 moondng 的原值和默认成片、Adobe 的第一阶段原值与诊断、原始标签和附图。`--sizes` 额外运行 `cjxl` 和 `dng_validate -losslessJXL`，只适用于整数输入。可加 `--example-edits` 指向下文的 Adobe XMP 读取器，或加 `--libraw-jxl` 指向用 `MOONDNG_USE_DNGSDK` 编译的 [libraw_compare](../tools/libraw_compare.cpp) 做整数对照。后者与 Adobe 共用 JPEG XL 解码路径。

```sh
moon build cmd/moondng --target native --release
python3 tools/verify_jxl_write.py --sizes examples/7280.dng
```

## 实测与复现

[三款手机的 DNG 另存实测](writing-phones.md)对比了自动和瘦身两种模式的体积、耗时与原值。以 Galaxy S24 Ultra 的一张照片为例，自动模式保留已压缩的主图，整份文件为 59.8 MB。瘦身模式重新编码，文件缩到 2.6 MB，原值随之改变。

[257 份实拍的历史对照](writing-sizes.md)列出了 212 个机型的体积、各解码器的逐值结果和无法对照的样本。165 份原本未压缩的 DNG 合计节省 46.49%。这轮测试使用旧版自动模式，当时多数已压缩的主图会重新编码。

用 `Encoder` 分 257 次写入一幅 32,768 × 65,538 的 16 位单色图，输出 4,295,101,984 字节的 BigTIFF，最后一条带从偏移 4,294,970,912 开始。tifffile 读取目录后，按生成公式逐行核了 2,147,549,184 个值，并用 Python 独立复算了标签 51111，两项均一致。Native 写入进程峰值为 97,400 KiB。

另用 67 × 53 的合成图覆盖四种传感器、13 种精度及自动压缩和未压缩两种模式。moondng 与 Adobe 各自读回的 104 张都和生成公式一致。LibRaw 对照程序能输出其中 96 张，也都一致，另外 8 张是 32 位整数。

写预览会用多少内存，取决于能否复用相机的图。用 Native release（`2bf9027`）转存 Galaxy S23 Ultra 的 #7104，`--lossy` 缩小相机预览，峰值为 465,600 KiB。无损转存加示例配方需要解码原图并重新显影，峰值为 738,560 KiB。两次都包含读回校验，各测一次。

下面三组历史计时测的是写入配方但还未重新生成预览的版本。

Ryzen 7 6800H 单核、Native release 转存 4208 × 3120 的 10 位红米 #3974，包含读写、示例配方与逐值核对。将完整读回（`4606513`）和分段读回交替运行七轮取中位数。原图 16,412,202 字节，两版相同模式的输出逐字节一致。

| 方式 | 输出字节 | 用时 | 峰值内存 |
|---|---:|---:|---:|
| 无损 JPEG，完整读回 | 8,251,002 | 0.540 秒 | 44,492 KiB |
| 无损 JPEG，分段读回 | 8,251,002 | 0.539 秒 | 36,168 KiB |
| 未压缩，完整读回 | 16,415,158 | 0.254 秒 | 54,492 KiB |
| 未压缩，分段读回 | 16,415,158 | 0.252 秒 | 45,504 KiB |

多帧 PENTAX K-70 #1753 的文件头中有 88,015,634 字节附图。用同一台机器和示例配方，整份复制文件头的版本（`bff553e`）与一次分配、分块核对的版本交替跑五轮。峰值内存中位数从 363,580 降到 275,664 KiB，用时中位数分别为 1.853 秒和 1.888 秒。两版输出的 114,786,744 字节完全相同。

读完一行图块就释放缓存。调用方刚好要这一整行时，直接交出解码后的像素。和仍保留上一行的版本（`04f3562`）在同一台机器上交替跑五轮，均用自动压缩、示例配方和读回核对。三份输出分别与旧版逐字节相同。下面是各自的中位数，红米这张未压缩原片的峰值略有上升。

| 样片 | 旧版峰值 | 新版峰值 | 旧版用时 | 新版用时 |
|---|---:|---:|---:|---:|
| Canon EOS 5D Mark III #1033 | 95,648 KiB | 56,856 KiB | 0.901 秒 | 0.888 秒 |
| 红米 #3974 | 36,024 KiB | 37,452 KiB | 0.552 秒 | 0.552 秒 |
| Galaxy S23 #6734 | 121,268 KiB | 116,036 KiB | 1.542 秒 | 1.521 秒 |

[对照脚本](../tools/verify_convert.py) 需要 NumPy、tifffile、LibRaw 开发包、pkg-config、C++ 编译器和单独安装的 `dng_validate`。每套解码器分别比较转存前后，另查辅助图字节、标签、摘要、默认成片和新增诊断。与 Adobe 的体积比较只计双方写出的主图 SOF3 数据。

```sh
moon build cmd/moondng --target native --release
python3 tools/verify_convert.py examples/7280.dng > _build/convert.jsonl
python3 tools/verify_convert.py --summary _build/convert.jsonl
```

要核对 Adobe 参数，另用 Adobe XMP Toolkit 的头文件、XMPCore 静态库与 nlohmann/json.hpp 编译 [read_crs.cpp](../tools/read_crs.cpp)。在 Linux 上将 `XMP` 指向 SDK 的 `xmp/toolkit`，`XMPCORE` 指向编好的静态库。工具只用于测试，依据见[资料和许可](sources.md)。

```sh
c++ -std=c++17 -DUNIX_ENV=1 -DNDEBUG -DXMP_StaticBuild=1 -DAdobePrivate=1 -DENABLE_CPP_DOM_MODEL=0 \
  -isystem "$XMP/public/include" -isystem "$XMP" tools/read_crs.cpp "$XMPCORE" -lexpat -pthread -o _build/read-crs
python3 tools/verify_convert.py --example-edits _build/read-crs examples/7280.dng
```
