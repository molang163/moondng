# Use one part of moondng · 单独调用一个功能

For standalone lossless JPEG or JPEG XL encoding, see `.modules/README.md` in the source checkout. The two local modules work without the moondng engine. The JPEG module also decodes SOF3.

只想用无损 JPEG 或 JPEG XL 编码，见源码仓库的 `.modules/README.md`。两个本地模块都能脱离 moondng 使用，其中 JPEG 也支持 SOF3 解码。

From this checkout, run `moon update` once. The [SOF3 example](sof3/README.md) imports just `molang163/moondng/ljpeg` as `@ljpeg`. The other examples use the root package as `@dng`. Inputs are built in. No camera file or file system API is needed.

在仓库根目录先执行一次 `moon update`。[SOF3 示例](sof3/README.md)只导入 `molang163/moondng/ljpeg`，其余三个使用根包。四个示例都在代码中生成输入，无需相机文件。

```sh
moon run docs/components/sof3 --target js --release
moon run docs/components/tiff --target js --release
moon run docs/components/lossless --target js --release
moon run docs/components/matrix --target js --release
```

- [TIFF](tiff/main.mbt) — `tiff_fields` returns the tag, type and element count for each field in the first Classic TIFF or BigTIFF directory. The example prints tags 256 and 257, each type 4 and count 1. It skips linked directories and field values. The directory can have up to 4,096 entries. The last entry wins for repeated tags. For DNG metadata across directories, use `list_tags` and `tag_bytes`.
- [SOF3 codec](sof3/main.mbt) — `read_header`, `encode` and `decode` work on standalone streams. The decoder gets the sample count from the frame. The example round-trips six 16-bit values.
- [Lossless JPEG with a known sample count](lossless/main.mbt) — `decode_lossless_jpeg` reads a standalone Huffman SOF3 stream. Pass the expected number of samples across all channels, from 1 to 100,000,000. A mismatch raises an error. The four samples are 129, 124, 126 and 128 in scan order. Ordinary photographic JPEG uses a different process.
- [Color](matrix/main.mbt) — `color_transform` returns per-channel gains and a matrix. Apply them in that order. A synthetic camera sees a half-bright neutral patch. The three linear sRGB results are each about 0.5, before a display curve.

**查目录。** 普通 TIFF 和大文件版 BigTIFF 都可以读。例子列出宽和高的两个字段，编号 256 和 257，类型都是 4，各有一个值。这里只看首个目录，最多 4096 项。遇到重复编号取最后一项。不追到附图，不读取宽高的具体数值。要读 DNG 的多个目录和字段内容，用 `list_tags` 和 `tag_bytes`。

**读写无损 JPEG。** 用 `@ljpeg` 编码六个 16 位灰度值，读头、解码后逐值比对。只给码流就能读出尺寸和通道数。

**已知采样总数时用根包解码。** 输入要带上自己的霍夫曼表和无损帧头（SOF3）。传入各个通道合计的采样数，范围是 1 到 1 亿。数量不对会报错。这张小图按行读出 129、124、126、128。常见的有损 JPEG 照片要用别的解码方法。

**换算颜色。** 用一组模拟相机参数，先乘各通道的白平衡增益，再乘矩阵。输入一个亮度为一半的中性灰，输出的红、绿、蓝都接近 0.5。此时还没套屏幕显示曲线。

## Try a separate project · 放进另一个工程

To try any example from this checkout, start beside the `moondng` directory, outside any other MoonBit workspace. The workspace resolves the dependency to local source. The standalone codec needs moondng 0.6.0 or newer.

在 `moondng` 源码目录旁新建工程，确保上层没有其他 MoonBit 工作区。下面的工作区让依赖指向本地源码。独立编解码包从 0.6.0 起才有。把两处 `sof3` 换成 `lossless`、`tiff` 或 `matrix` 可以试其他示例。

```sh
unset MOON_WORK
mkdir -p client/cmd
cat > client/moon.mod <<'EOF'
name = "example/consumer"
version = "0.1.0"
import {
  "molang163/moondng@0.6.0",
}
EOF
moon work init moondng client
cp -r moondng/docs/components/sof3 client/cmd/
cd client
moon run cmd/sof3 --target js --release
```

## What reaches the JS file · 哪些代码会进成品

The package manager still fetches the module and its dependencies. The compiler removes unused functions from a release build. To compare with a program that decodes, develops and writes PNG, run the four examples first. In the repository root, use an unused directory called `control`. Only build this comparison program. It has no real input. With `MOON_WORK=off`, the build writes to the same `_build` directory as the first four examples.

包管理器会下载整个模块及其依赖。这里查的是最后生成的 JavaScript。先运行开头四个示例，再在仓库根目录创建临时的 `control` 目录。对照程序调用解码、显影和 PNG 编码。输入是空字节，只编译，不运行。`MOON_WORK=off` 让产物和开头四个示例放在同一个 `_build` 目录里。

```sh
mkdir control
cp docs/components/tiff/moon.pkg control/
cat > control/main.mbt <<'EOF'
fn main {
  let image = @dng.decode(b"").develop()
  println(image.png().length())
}
EOF
MOON_WORK=off moon build control --target js --release
cd _build/js/release/build
wc -c docs/components/*/*.js control/control.js
for f in docs/components/*/*.js control/control.js; do
  echo "$f"
  grep -oE 'JpegReader|Tiff|Camera9transform|RawImage7develop|internal3jxl|raw__ifds' "$f" | sort -u
done
```

Measured on [2f4fd2e](https://github.com/molang163/moondng/tree/2f4fd2ee3915d54d2b3b0a3092d315ce821efd40) with Moon `0.1.20261218` and `moonc 1.0.0-rc3+59b6157b9`, before compression. The last column lists which of the six search terms appear in each release build. Sizes and generated names can change with the source or compiler.

用上面的源码和编译器版本构建发布版，统计压缩前的文件大小。最后一栏只列出六个搜索词中实际出现的词。源码或编译器变化后，大小和符号名都可能变。

| Program / 程序 | JS bytes / 字节 | Matches / 搜到的词 |
| --- | ---: | --- |
| TIFF | 76,535 | `Tiff` |
| Standalone SOF3 / 独立读写 | 156,220 | `JpegReader` |
| Root decoder / 根包解码 | 118,812 | `JpegReader` |
| Color / 颜色 | 121,143 | `Camera9transform` |
| Decode → develop → PNG / 解码、显影、导出 | 4,560,975 | All six / 全部六个 |
