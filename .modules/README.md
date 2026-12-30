# Standalone codecs · 独立编解码模块

| Local module | What it does | 用法 |
| --- | --- | --- |
| [molang163/ljpeg](ljpeg/README.md) | Lossless JPEG (SOF3), header, encoding and decoding | [无损 JPEG 读头、编解码](ljpeg/README.zh-CN.md) |
| [molang163/jxl](jxl/README.md) | Single-frame lossless Modular JPEG XL, header, encoding and decoding | [单帧无损 JPEG XL 读头、编解码](jxl/README.zh-CN.md) |

Each directory works on its own. The examples create a temporary [MoonBit workspace](https://docs.moonbitlang.com/en/stable/toolchain/moon/commands.html) outside the repository and use source paths. Neither module needs moondng, C libraries or network access. The names and versions are provisional.

两个目录各自可用。示例会在仓库外用 [MoonBit 工作区](https://docs.moonbitlang.com/en/stable/toolchain/moon/commands.html) 从本地加载所选模块。无需安装 moondng、链接 C 库或联网。名称和版本暂定。

## Use both in one app · 两个模块一起用

Follow either example above, include both imports in `moon.mod` and `moon.pkg`, and run `moon work init app /path/to/ljpeg /path/to/jxl`. Here is a complete SOF3 to JPEG XL example for 12-bit RGB. Both APIs use interleaved `UInt16` values, so there is no rescaling or channel shuffle.

按上面的示例建工程，在 `moon.mod` 和 `moon.pkg` 中分别加入两个模块的导入项，执行 `moon work init app /path/to/ljpeg /path/to/jxl`。下面用 12 位 RGB 演示无损 JPEG 转 JPEG XL。两个接口都用交错排列的 `UInt16`，不必缩放码值或重排通道。

```mbt
fn main {
  let src : FixedArray[UInt16] = [1, 0, 2, 4095, 3, 17]
  let a = @ljpeg.encode(src, width=2, height=1, channels=3, bits=12)
  let frame = @ljpeg.decode(a)
  let { width, height, channels, bits, .. } = frame.header
  let b = @jxl.encode(frame.samples, width~, height~, channels~, bits~)
  println(frame.samples == src && @jxl.decode(b).samples == src)
}
```

When handling errors, match the constructor, e.g. `@ljpeg.JpegError::Truncated(why)`, `@jxl.EncodeError::InvalidArgument(why)` or `@jxl.DecodeError::Unsupported(why)`. The string is for people. The JPEG XL encoder accepts only gray or RGB, 8–16 bits. Check the header and the source color model before converting an unfamiliar frame.

处理错误时可以匹配 `@ljpeg.JpegError::Truncated(why)`、`@jxl.EncodeError::InvalidArgument(why)` 或 `@jxl.DecodeError::Unsupported(why)`，把 `why` 显示给用户。JPEG XL 编码只支持 8 至 16 位灰度或 RGB。转存外部文件前，要确认帧头和原图的颜色模型。

## Sharing code · 怎样和主库共用

Keep the DNG engine self-contained while the standalone modules are local. Adding either as a dependency would require a workspace or published versions for every clean build. The SOF3 source and tests match the engine byte for byte, with different import paths. Both JPEG XL writers share the prefix coder. The DNG writer uses one group per tile, supports CFA prediction and stores 9–15 bit codes in a 16-bit stream. The standalone writer divides one image into groups and preserves the declared precision. A single public API would need to expose those DNG choices.

目前建议主库仍能独立构建。直接改成依赖这两个本地模块，会要求每次全新构建都配置工作区，或者先发布模块。SOF3 的源码和测试逐字节相同，只有导入路径不同。两套 JPEG XL 写出共用前缀编码。DNG 每瓦片一组，支持 CFA 预测，还会把 9 至 15 位原值写进 16 位码流。独立模块给整张图分组，保留声明的位深。强行合成一套公开接口会把 DNG 的特殊选项也带给普通应用。

For JPEG XL decoding, `check.py` compares the 15 shared source and test files when the checkout includes `internal/jxl_modular`. The standalone reader has no fallback for VarDCT or other features outside its [Modular subset](jxl/README.md#reading-an-image).

若当前分支包含 `internal/jxl_modular`，`check.py` 会逐字节对照 JPEG XL 解码共用的 15 份源码和测试。独立模块遇到 VarDCT 等[支持范围](jxl/README.zh-CN.md)以外的功能时，需要调用方另选解码器。

Moon 0.1.20261218 packages nested build caches when the module directories are visible. Under `.modules` the two archives stay separate, and building them does not change the engine archive. At release time, consider using the standalone SOF3 module in the engine once its version is available and both APIs can keep their error types compatible.

实测 Moon 0.1.20261218 会把普通子目录里的模块编译缓存装入主包，放在 `.modules` 后两份归档彼此独立，构建它们也不会改变主库的归档。以后若正式发布并能保留错误类型兼容性，可先考虑让主库引用独立的 SOF3 模块。

## Verify a clean install · 从空工程验证

Run `python3 .modules/check.py` from the checkout with Python 3.9+, MoonBit, Node and a C compiler. Each archive is built locally and extracted into a separate temporary directory. The script checks the shared sources, license files and module graph, then runs the packaged tests and the README example on each target. It never publishes a package.

在仓库根目录执行 `python3 .modules/check.py`，需要 Python 3.9 以上、MoonBit、Node 和 C 编译器。脚本将两个本地归档分别解压到仓库外的空目录，核对共用源码、许可和依赖树，再用包内测试与 README 示例逐端验证。整个过程只用本地文件。

Linux x86-64, Moon 0.1.20261218, moonc 1.0.0-rc3. Sizes in bytes. The archive includes both READMEs, tests and license. Each release executable includes its runtime. 归档包含双语说明、测试和许可，示例的发布构建包含运行时，单位均为字节。

| Module | Archive | Native | Wasm | Wasm GC | JS |
| --- | ---: | ---: | ---: | ---: | ---: |
| ljpeg | 26,523 | 535,840 | 35,130 | 30,127 | 151,840 |
| jxl | 57,446 | 606,112 | 83,928 | 62,586 | 310,731 |

## Independent decoders · 外部编解码器对照

For this test only, install libjpeg-turbo 3 (`cjpeg`) and libjxl 0.13 (`cjxl`, `djxl` and `jxlinfo`) on the executable path. Run from the repository root. The Python environment and the [public test file](https://github.com/pydicom/pydicom-data/blob/abc42b90985fb6cf385aa4af766d2c9c94a257a4/data_store/data/JPGLosslessP14SV1_1s_1f_8b.dcm) stay in a temporary directory. The test checks the file's SHA-256 before reading it.

这项对照另需 libjpeg-turbo 3 的 `cjpeg` 和 libjxl 0.13 的 `cjxl`、`djxl`、`jxlinfo`。在仓库根目录运行。Python 环境、公开样本及其 [MIT 许可](https://github.com/pydicom/pydicom-data/blob/abc42b90985fb6cf385aa4af766d2c9c94a257a4/LICENSE) 都放在临时目录，脚本先核对 SHA-256。

```sh
tmp=$(mktemp -d)
python3 -m venv "$tmp/env"
"$tmp/env/bin/python" -m pip install numpy tifffile imagecodecs==2026.11.11 pydicom==3.0.1
src=https://api.github.com/repos/pydicom/pydicom-data/contents
ref=abc42b90985fb6cf385aa4af766d2c9c94a257a4
curl -fsSL -H 'Accept: application/vnd.github.raw+json' "$src/LICENSE?ref=$ref" -o "$tmp/LICENSE"
curl -fsSL -H 'Accept: application/vnd.github.raw+json' "$src/data_store/data/JPGLosslessP14SV1_1s_1f_8b.dcm?ref=$ref" -o "$tmp/frame.dcm"
"$tmp/env/bin/python" .modules/interop.py "$tmp/frame.dcm"
```

Each row below passed independently with the Native and Wasm drivers built from the local archives. The codecs only consume or produce a bare frame. Python handles the DICOM encapsulation and its optional even-length padding. No DICOM data ships with the modules.

下表各项分别通过 Native 和 Wasm，从本地归档构建。模块只收发 JPEG 或 JPEG XL 码流。DICOM 的封装、拆帧和偶数字节补齐交给 Python。样本不随模块分发。

| Check · 对照 | Coverage per target · 每端实测 |
| --- | --- |
| libjpeg-turbo 3.2.1 via imagecodecs | 2–16 bits × 1–4 channels × predictors 1–7, 420 cases and 813,750 exact samples in each direction |
| cjpeg 3.2.2 | 7 predictors, 24 row restarts per stream |
| DICOM JPEG Lossless Process 14, selection 1 | 1024 × 768, 8-bit gray, 786,432 exact samples. Decode, encode, rewrap and read again |
| djxl and jxlinfo 0.13.0 | 97 images, 8–16 bits, gray and RGB, sRGB and linear. All 7,664,115 codes match at original precision |
| cjxl 0.13.0 | 16 lossless files, bare and boxed, 8- and 16-bit gray and RGB. All 1,604,888 codes match. A VarDCT file returns `Unsupported` |

## Native performance · 单核速度和内存

On Linux, use the Python environment above, `djxl`, `pkg-config`, `cc` and the development headers for libjpeg-turbo 3 and libjxl. From the checkout, run `"$tmp/env/bin/python" .modules/bench.py`. Only the separate [reference program](reference.c) links these libraries.

在 Linux 装好上面的 Python 环境、`djxl`、`pkg-config`、`cc`、libjpeg-turbo 3 和 libjxl 的开发包，在仓库根目录运行 `"$tmp/env/bin/python" .modules/bench.py`。只有独立的 C 对照程序链接这两个库。

One pinned CPU on a Ryzen 7 6800H, Linux x86-64, MoonBit 1.0.0-rc3 release, GCC 16.2.1 `-O3` for C. The two inputs are deterministic 2048 × 1536 gradients with fine noise, 16 bits per sample. The MoonBit and C decoders read identical files made by libjpeg-turbo (SOF3 predictor 1) and libjxl (lossless sRGB, effort 3). Each cell gives median codec time in ms, peak process memory in MiB and file size in bytes.

实测固定在 Ryzen 7 6800H 的一个核上。两张输入都是 2048 × 1536、每通道 16 位的渐变叠加固定噪声。MoonBit 和 C 解码时读取同一份文件，分别由 libjpeg-turbo（SOF3 预测器 1）和 libjxl（无损 sRGB，effort 3）生成。表中每格依次为中位耗时（毫秒）、进程峰值内存（MiB）和文件大小（字节）。

| Operation · 操作 | Implementation · 实现 | Gray · 灰度 | RGB |
| --- | --- | ---: | ---: |
| SOF3 encode | MoonBit | 76.54 / 21.02 / 3,628,621 | 236.22 / 55.09 / 10,881,415 |
| SOF3 encode | libjpeg-turbo 3.2.2 | 87.34 / 23.21 / 3,628,621 | 270.08 / 58.21 / 10,881,519 |
| SOF3 decode | MoonBit | 68.21 / 15.05 / 3,628,621 | 237.77 / 37.07 / 10,881,519 |
| SOF3 decode | libjpeg-turbo 3.2.2 | 28.33 / 15.76 / 3,628,621 | 73.71 / 34.73 / 10,881,519 |
| JPEG XL encode | MoonBit | 77.53 / 15.09 / 3,558,432 | 318.43 / 35.08 / 8,398,602 |
| JPEG XL encode | libjxl 0.13.0 effort 3 | 296.11 / 88.67 / 3,516,756 | 864.38 / 164.49 / 7,904,225 |
| JPEG XL encode | libjxl 0.13.0 effort 7 | 3,088.73 / 89.54 / 3,506,377 | 6,546.64 / 178.47 / 4,567,936 |
| JPEG XL decode | MoonBit | 383.05 / 15.08 / 3,516,756 | 979.41 / 35.09 / 7,904,225 |
| JPEG XL decode | libjxl 0.13.0 | 209.44 / 18.05 / 3,516,756 | 629.64 / 34.87 / 7,904,225 |

After one warm-up the script rotates the order across five fresh processes per case. Timing excludes file I/O, input generation and verification. Peak memory is the largest Linux `VmHWM` through the codec call, including the input and runtime. The script decodes each distinct encoded file independently, checks every sample and requires repeatable bytes. It also checks every timed decode. On these two images MoonBit takes 2.4–3.2 times as long as libjpeg-turbo to decode SOF3 and 1.6–1.8 times as long as libjxl to decode JPEG XL. The MoonBit JPEG XL encoder uses less time and memory, but the RGB file is 84% larger than with effort 7. Ratios depend on image content.

预热一次后，每项换序跑五次，每次用独立进程。计时剔除文件读写、输入生成和结果核对。内存取编解码结束时五次中最高的 Linux `VmHWM`，包含输入和运行时。脚本独立解码每种编码结果，逐值核对，检查重复编码的字节一致性，也核对每次解码结果。两张图上，MoonBit 解码 SOF3 的用时约为 libjpeg-turbo 的 2.4 至 3.2 倍，解码 JPEG XL 的用时约为 libjxl 的 1.6 至 1.8 倍。MoonBit 的 JPEG XL 编码用时和峰值内存较低，RGB 文件比 effort 7 大 84%。换一张图，比例也会变。
