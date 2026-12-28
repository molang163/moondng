# Auxiliary images · 附加图像

**This product includes DNG technology under license by Adobe.**

[English](#read-and-develop-a-layer) · [中文](#选择和显影附图) · [API](../pkg.generated.mbti) · [Tests / 复现](../tools/README.md#auxiliary-images) · [Measurements / 数据](verification.md#附加图像)

## Read and develop a layer

The auxiliary image APIs are available in moondng 0.4.0. These CLI examples run from the repository root with three CC0 files. The [verification environment](../tools/README.md#compare-stored-samples-and-lossy-jpeg-codes) supplies the Python dependencies for downloading and checking them.

```sh
MOON_WORK=off moon build --release --target native
cli=_build/native/release/build/cmd/moondng/moondng.exe
cache=~/.cache/moondng
out=$(mktemp -d)
python3 tools/verify_auxiliary_photos.py --cache "$cache" --fetch-only

"$cli" info "$cache/7023.dng"
"$cli" extract "$cache/7023.dng" preview "$out/preview.png"
"$cli" extract "$cache/7023.dng" 1 "$out/enhanced.raw"
"$cli" develop "$cache/7023.dng" "$out/enhanced.png" --image 1 --bits 16 --exposure 0.5
"$cli" extract "$cache/7273.dng" 2 "$out/alternative.ppm"
"$cli" extract "$cache/4264.dng" 1 "$out/sky.png" --align --bits 16
"$cli" develop "$cache/4264.dng" "$out/sky-only.png" --mask 1 --bits 16
"$cli" develop "$cache/4264.dng" "$out/white.ppm" --mask 1 --background white
echo "$out"
```

Read the zero-based `auxiliary[].index` from `info` each time. It identifies a directory in one file. The CLI never overwrites an existing path. `raw`, `decode` and `develop` without `--image` always use the main RAW. `extract … preview` chooses the largest primary rendered preview, falling back to a reduced RAW. It never picks an alternative or enhanced image. `preferred_preview` is absent when neither choice exists.

| CC0 file | Layers by index | What the commands demonstrate |
| --- | --- | --- |
| #7023 | 0 RGB thumbnail, 1 enhanced LinearRaw, 2 YCbCr preview, 3–5 smaller LinearRaw images | Select 2 automatically, save the stored codes of 1 and edit 1 in camera space |
| #7273 | 0 thumbnail, 1 primary preview, 2 alternative rendering | Open 2 explicitly even though 1 has more pixels |
| #4264 | 0 color preview with an ICC profile, 1 sky mask | Export the aligned sky map or use it as alpha on the developed RAW |

### MoonBit

Import `molang163/moondng` as `@dng` in a project using the [local checkout](guide.md#library-example). Both functions take the full contents of a file. Use the second with a semantic mask or a matching transparency image.

```mbt
fn preview_png(bytes : Bytes) -> Bytes raise @dng.DngError {
  let layer = @dng.decode_auxiliary(bytes)
  layer.develop().png()
}

fn masked_png(bytes : Bytes, index : Int32) -> Bytes raise @dng.DngError {
  let raw = @dng.decode(bytes)
  let mask = @dng.decode_auxiliary(bytes, index~)
  raw.develop(bits=16, mask~).png()
}
```

- `inspect_dng(bytes).auxiliary` lists the directories. `Metadata::preferred_preview()` returns an optional index. Selection and full payload validation are separate operations. A listed layer can fail to decode.
- `decode_auxiliary_at(size, read_at, index~)` reads selected BigTIFF ranges with 64-bit offsets. It shares the [random access limits](dng-coverage.md) of the main decoder.
- `layer.data.to_le_bytes()` and `extract … .raw` return uncropped, unoriented, interleaved values in the [CLI numeric format](guide.md#raw-sample-formats). A baseline DCT preview yields gray or RGB8 codes in 16-bit words. A lossless YCbCr preview yields full-size Y, Cb, Cr after chroma interpolation. Both exports contain decoded samples.
- `layer.camera_image` is present for rendered-from-RAW layers. Use its `develop` method to adjust exposure, white balance and applicable RAW controls. `EnhanceParams` describes processing already present in the enhanced data. moondng does not run the named denoiser.
- A numeric layer renders as linear grayscale. `layer.develop(align=true)` projects its values onto the relevant RAW crop. `layer.distance_at(x,y)` uses stored depth coordinates and the reported distance units. An unknown calibration can yield `None`. An infinite far endpoint can yield positive infinity.
- `Image.alpha` holds straight alpha separately from `pixels`, in the image's bit depth and big-endian order for 16 bits. `png()` preserves alpha. `ppm()` carries only RGB. Select `background=Black` or `background=White` during development to flatten. The CLI requires opaque output for PPM and rejects masks on PFM. Masked development uses the full image.

If an enhanced LinearRaw image omits `EnhanceParams`, `check` warns and the image can still be developed. An explicitly empty value fails extraction. A reduced transparency mask can be exported at its stored size without a matching reduced RAW. Alignment and compositing require the matching image.

RGB previews with Compression 7 use the frame header to distinguish lossless SOF3 from 8-bit DCT. `check` looks for a DCT marker in the first 64 KiB of the first block. Other nonstandard previews that produce a warning include 8-bit lossy JPEG (34892), 8/16-bit integer Deflate and uncompressed 8/16-bit WhiteIsZero. WhiteIsZero inverts only the displayed intensity. A nonpositive `RawToPreviewGain` is ignored with a warning on rendered gray, RGB and YCbCr previews.

Uncompressed 8/16-bit YCbCr previews follow TIFF sampling and positioning rules. The default for missing tag 530 is 2×2. A single interleaved strip with exactly three samples per pixel is read as 4:4:4. Both image and block dimensions must fit whole sampling cells. Interpolation uses adjacent samples across block boundaries. The raw export interleaves full-resolution Y, Cb and Cr values by pixel.

For a full-frame JPEG stored in one strip, `check` reports contradictory strip heights or a single sample paired with three 8-bit YCbCr depths. Extraction checks the JPEG dimensions and component count against the expected image. A lone LONG value of 1 for `ReferenceBlackWhite` in such a preview selects the full JPEG range and raises a warning.

The DJI Osmo Action preview in sample #3214 reports 4:2:0 but stores NV16. For a DJI single strip with co-sited 2×2 tags, the reader checks that its byte count fits two 8-bit planes padded separately to a multiple of 16 rows. It reads Y followed by interleaved Cb, Cr at half the horizontal resolution. `check` reports the mismatch.

Some Samsung previews use one uncompressed YCbCr strip marked `BitsPerSample=12` or `(4,2,0)`. moondng reports this as NV21 and reads 8-bit Y followed by interleaved Cr, Cb pairs, one per 2×2 cell. The strip occupies 3 × width × height / 2 bytes. A count twice that size is accepted only when the actual strip ends exactly at EOF. Converted files use the actual byte count. `extract … .raw` exports RGB8 values in 16-bit words.

## 选择和显影附图

同一个 DNG 可以包含多张用途不同的图。上方命令从源码构建，下载并校验三份公开样片，输出写到新建的临时目录。`info` 里的 `auxiliary` 按文件列出每张附图的编号、尺寸、用途和编码。编号从 0 开始，只对这份文件有意义。列出目录时不会预先解码每一张图。

增强图缺少 `EnhanceParams` 时，`check` 会提示，仍可显影。标签存在却写了空字符串时，提取会报错。缩略透明蒙版缺少同尺寸的缩略 RAW 时可按原尺寸导出，不能对齐或合成。

压缩编号 7 的 RGB 预览按帧头区分无损 SOF3 和 8 位 DCT。`check` 会在首块的前 64 KiB 内检查 DCT 标记。8 位有损 JPEG（34892）、8/16 位整数 Deflate 和未压缩的 8/16 位白零灰度预览也会提示。白零灰度只在显示时反相。已显影的灰度、RGB 或 YCbCr 预览若把 `RawToPreviewGain` 写成零或负数，会忽略该增益并提示。

未压缩的 8/16 位 YCbCr 预览按 TIFF 采样和定位规则读取。缺少标签 530 时默认按 2×2 采样。单条带交错存储且长度恰好是每像素三个样本时按 4:4:4 读取。图像和块的宽高都要容纳整数个采样单元。色度跨块插值后，原值按像素交错导出全分辨率的 Y、Cb 和 Cr。

单条带存放整幅 JPEG 时，条带行数偏小，或三项 8 位 YCbCr 位深却只标一个通道，`check` 都会提示。提取时仍会核对 JPEG 帧的尺寸和通道数。这类预览的 `ReferenceBlackWhite` 若仅有一个 LONG 值 1，会提示并按 JPEG 全范围解码。

大疆 Osmo Action 样片 #3214 的预览标为 4:2:0，实际是 NV16。遇到大疆单条带、同位采样且标为 2×2 的预览，会先核对字节数是否恰好容纳两个分别补齐到 16 行整数倍的 8 位平面。第一平面是亮度 Y，第二平面每行按水平方向每两个像素存一对 Cb、Cr。`check` 会提示布局与标签不符。

部分三星预览把未压缩的 YCbCr 单条带标成 `BitsPerSample=12` 或 `(4,2,0)`。moondng 会提示按 NV21 读取，先读整幅 8 位亮度，再为每个 2×2 区域读一对交错的 Cr、Cb。条带实际占 3 × 宽 × 高 / 2 字节。只有条带按实际长度恰好读到文件末尾时，才接受写成两倍的字节数。转存后按实际长度记录。`extract … .raw` 导出 RGB8，每个值占两字节。

- **主图和预览**。直接用 `raw` 或 `develop` 始终读主图。`extract … preview` 优先取面积最大的普通成品预览，其次取缩小的 RAW。备选预览和增强图需要明确指定编号。以 #7023 为例，自动选择的是 2 号预览，1 号是降噪后的增强图。#7273 的 2 号是另一种预览效果。
- **导出原值**。`extract … .raw` 按原图坐标逐行输出小端、交错的解码值。8 位 DCT 预览解成灰度或 RGB，每个值占两字节。无损 YCbCr 导出补齐色度分辨率的 Y、Cb、Cr。要看存储方向的成片用 `--orientation 1`。文件名为 `.png` 或 `.ppm` 时可选 `--bits 8` 或 `--bits 16`。
- **显影**。缩小 RAW 和增强图支持 `develop --image`。增强图用本层的黑白电平，并继承适用的相机标定和裁剪。读取 `EnhanceParams` 可以知道已有的处理。照片里已保存的降噪结果可以继续调色。缩小 RAW 的 `RawToPreviewGain` 在相机色彩变换前恢复。`Metadata.proxy` 提供代理图对应的原始尺寸。
- **颜色**。成品预览使用自身的 ICC 或 `PreviewColorSpace`，支持灰度 γ2.2、sRGB、Adobe RGB 和 ProPhoto RGB。优先看 IFD 内的 ICC，再看码流内的配置。JPEG XL 的显式 DNG 色域优先于码流内的通用颜色枚举。缺省灰度取 γ2.2，缺省彩色取 sRGB。未知色域没有可用配置、不同块的色彩信息冲突或超出 [ICC 支持范围](camera-profiles.md)时，仍能单独取原值，转换颜色会报错。另见 [JPEG XL 限制](jpeg-xl-limits.md)。
- **深度与蒙版**。`--align` 把深度、透明度或语义蒙版映射到对应 RAW 的显影裁剪，考虑有效区、`MaskSubArea`、畸变、缩放和方向。未对齐时输出本层的线性灰度。库的 `distance_at` 按线性或倒数距离换算，单位和测量方式见 `Metadata.depth`，校准未知时可能没有结果。
- **合成**。`--mask` 接受语义蒙版或与当前 RAW 匹配的透明度图。不同实例可以同名，选择时看编号与 `semantic_instance_id`。透明 PNG 保留独立的透明度通道。黑白背景在线性光下合成。缩放和变形时按透明度加权，避免无效边缘渗色。深度图不能用作透明度。PPM 需选黑或白，PFM 不支持蒙版。
- **离线暗房**。打开 DNG 后在「图像」中选层，在「蒙版」中选区域。可以单看蒙版、对齐 RAW 裁剪、切换背景或导出。棋盘格只在屏幕上表示透明。每层单独保留编辑历史，回到主图可继续先前的调整。
