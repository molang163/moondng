# Lossless JPEG (SOF3) · 无损 JPEG

Import `"molang163/moondng/ljpeg"` in [moon.pkg](moon.pkg). The [six-sample example](main.mbt) needs only MoonBit core and the module's internal JPEG codec. It runs without a DNG file, a native library or a file system. See [the workspace example](../README.md#try-a-separate-project--放进另一个工程) for local use in another project.

SOF3 uses neighbouring samples to predict each value and Huffman-codes the difference (T.81, Annex H). It suits integer camera readings, scientific arrays and medical pixel data. The caller handles containers such as TIFF and DICOM. Ordinary photographic JPEG generally uses a lossy block DCT. JPEG-LS uses a separate standard, T.87. Both require other decoders.

- `read_header(bytes)` needs only the prefix through the first scan header. It returns width, height, channel count, bits per sample and the first scan's predictor, point transform and restart interval.
- `decode(bytes)` checks a complete stream with its own Huffman tables. It returns `header` and row-major `samples` interleaved in frame order, without scaling or color conversion. Restart intervals must span whole MCU rows. A point transform leaves omitted low bits zero.
- `encode(samples, width~, height~, channels~, bits~, predictor?)` writes a single full-precision scan. Pass `predictor=1` through `7` or let it estimate the cost of all seven on a grid of up to 128 × 128 pixels.

Use 1–4 equally sampled channels, 2–16 bits each, dimensions 1–65,535 and at most 100 million samples in total. Above 1,048,576 samples the standalone decoder checks all scans with a rolling row buffer before allocating the image. Match [`JpegError`](../../../ljpeg/pkg.generated.mbti) to distinguish invalid arguments, malformed data, truncation, unsupported features and size limits.

```mbt
fn main {
  let gray : FixedArray[UInt16] = [0, 1024, 65535, 42, 32768, 60000]
  let data = @ljpeg.encode(gray, width=3, height=2, channels=1, bits=16)
  let h = @ljpeg.read_header(data)
  let image = @ljpeg.decode(data)
  println(h == image.header && gray == image.samples)
}
```

在 [moon.pkg](moon.pkg) 中导入 `"molang163/moondng/ljpeg"` 即可。[示例](main.mbt)用六个 16 位灰度值编码、读头、解码，再逐值比对。只依赖 MoonBit 核心库和模块内的 JPEG 编解码器。[另建工程](../README.md#try-a-separate-project--放进另一个工程)也能直接调用。

SOF3 用相邻采样预测当前值，再用霍夫曼编码保存差值，适合相机原值、科学测量和医学图像中的整数像素。TIFF、DICOM 等容器由调用方处理。普通照片 JPEG 常用有损的分块余弦变换，JPEG-LS 遵循另一份标准 T.87，两者都需要其他解码器。

- `read_header` 只需读到第一个扫描头末尾，返回宽、高、通道数、位深及首次扫描的预测器、点变换和重启间隔。
- `decode` 接收自带霍夫曼表的完整码流。返回的 `samples` 按行排列，通道按帧头顺序交错，不缩放、不转色。重启间隔须为整行 MCU 的倍数。点变换省去的低位补零。
- `encode` 写出保留全部位深的单次扫描。可指定 `predictor=1` 至 `7`，默认在最多 128 × 128 个像素上估算七种预测器的开销。

宽高各 1 至 65,535，1 至 4 个同分辨率通道，每通道 2 至 16 位。宽 × 高 × 通道数最多 1 亿。超过 1,048,576 个采样时，独立解码器先用几行缓冲检查所有扫描，再分配整图。[`JpegError`](../../../ljpeg/pkg.generated.mbti) 区分参数错误、码流损坏、截断、不支持的格式和超限。

## Run and measure · 运行和计量

```sh
for target in js wasm-gc wasm native; do
  moon run docs/components/sof3 --target "$target" --release
done
wc -c _build/js/release/build/docs/components/sof3/sof3.js \
  _build/wasm-gc/release/build/docs/components/sof3/sof3.wasm \
  _build/wasm/release/build/docs/components/sof3/sof3.wasm \
  _build/native/release/build/docs/components/sof3/sof3.exe
```

Moon 0.1.20261218, moonc v1.0.0-rc3+59b6157b9, Linux x86-64. Whole example including the runtime, before compression. 示例完整产物含运行时，按压缩前字节计。

| JS | Wasm-GC | Wasm | Native |
| ---: | ---: | ---: | ---: |
| 156,220 | 30,258 | 35,458 | 536,216 |

## Cross-check · 交叉验证

Native and Wasm matched libjpeg-turbo 3.2.1 in both directions for all 420 combinations of precision, channels and predictor (813,750 samples each way). Seven `cjpeg` 3.2.2 streams tested restarts. LibRaw 0.22.3 only decodes. It read both encoders’ outputs in temporary DNGs. On three camera files, we compared our decoded samples with LibRaw, replaced the strips in temporary copies and checked them again with LibRaw. All 57,177,088 samples matched in each pass.

Native 和 Wasm 分别与 libjpeg-turbo 双向核对了位深、通道、预测器的 420 种组合，每个方向 813,750 个值，又读了 7 份带重启标记的码流。LibRaw 只提供解码，两个编码器写出的 840 条码流都装进临时 DNG 交给它读回。三张实拍先比原始条带的解码结果，再用本包重编码并放回临时副本交给 LibRaw。两轮各 57,177,088 个值，全部相同。

Run from the repository root with Python (`numpy`, `tifffile`, `imagecodecs` with libjpeg-turbo 3), `cjpeg`, LibRaw headers, `pkg-config` and a C++ compiler. For Wasm replace `native` with `wasm` and `.exe` with `.wasm`.

在仓库根目录执行，第一步获取并校验[三份 CC0 样本](../../../tools/samples.tsv)。可将 Native 命令的 `native` 和 `.exe` 分别换成 `wasm` 和 `.wasm`。

```sh
cache="$HOME/.cache/moondng"
python3 tools/verify_raw.py --cache "$cache" --fetch-only --sample 873 --sample 1376 --sample 1955
moon build tools/verify_ljpeg --release --target native
c++ -std=c++11 -O2 tools/libraw_dump.cpp $(pkg-config --cflags --libs libraw) -o "$cache/libraw_dump"
python3 tools/verify_ljpeg.py \
  --codec _build/native/release/build/tools/verify_ljpeg/verify_ljpeg.exe \
  --libraw "$cache/libraw_dump" --samples "$cache"
```
