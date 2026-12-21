# moondng

[English](README.md) · [公开接口](pkg.generated.mbti) · [实测记录](docs/verification.md) · [测试指南](tools/README.md) · [变更记录](CHANGELOG.md)

[![CI](https://github.com/molang163/moondng/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/molang163/moondng/actions/workflows/ci.yml)

**用纯 MoonBit 读取 DNG 里的感光点原值，把 Bayer 马赛克显影为彩色照片。**
库、命令行和浏览器共用一套代码。原始采样以 16 位无符号整数保存，显影用双精度浮点数计算，最后才量化成 8 位或 16 位 RGB。当前支持**未压缩、16 位容器、条带存储的 Bayer DNG**。

![由 Canon PowerShot S3 IS 真实感光数据显影的湖岸和树林](docs/canon-5098.png)

上图来自 [raw.pixls.us 的 CC0 样片 #5098](tools/samples.tsv)。文件最外层只有 256 × 192 的预览图，原始图藏在子目录里。moondng 读出 2888 × 2136 个感光点，显影后按相机指定范围裁成 2816 × 2112。文档把默认 PNG 等比缩到 864 × 648 展示。

## 先出一张照片

安装 [MoonBit 工具链](https://www.moonbitlang.com/download/)，在仓库根目录运行以下命令。测试时使用 `moon 0.1.20261207` 和 `moonc v1.0.0-rc2`。这里用 Python 3.9 以上版本下载并校验公开样片。使用已有 DNG 时，解码和显影只需要编译好的程序。

```sh
moon build --release --target native
python3 tools/verify_raw.py --fetch-only --sample 5098 --cache ~/.cache/moondng
cli=_build/native/release/build/cmd/moondng/moondng.exe
photo=~/.cache/moondng/5098.dng
"$cli" info "$photo"
"$cli" raw "$photo" _build/sensor.raw
"$cli" develop "$photo" _build/lake.png
"$cli" develop "$photo" _build/linear.ppm --bits 16 --tone linear
moon run examples/probe --target native --release -- "$photo"
```

- `info` 输出 JSON，可以查看主图目录偏移、Bayer 排列、条带、电平、裁剪范围、方向和相机矩阵。
- `raw` 把完整传感器按行导出，每个值占两个字节，小端序。没有文件头、行填充、减黑、裁剪或旋转。
- `develop` 根据后缀输出 PNG 或二进制 PPM。上面的 `_build/lake.png` 可以直接看。所有输出都要求使用新路径，避免覆盖原片和已有文件。

| 参数 | 选项与含义 |
| --- | --- |
| `--stage` | `sensor` 归一化灰度，`demosaic` 去马赛克，`balanced` 白平衡，`srgb` 成片（默认） |
| `--tone` | `natural` 提亮暗部并压低溢出高光的饱和度（默认），`clip` 只应用 sRGB 传递曲线，`linear` 保持线性 |
| `--bits` | 每通道 `8` 位（默认）或 `16` 位 |
| `--exposure` | −16 到 +16 EV，默认 0。加一档就是把线性值乘二。成片还会叠加相机和配置文件的基准曝光。 |
| `--orientation` | 用 TIFF 方向值 1 到 8 覆盖相机标签。1 保留原方向，6 顺时针 90°，8 逆时针 90°。 |

各显影阶段都会应用裁剪、方向、所选曝光和色调，输出前也会限制在可编码范围。比较中间值可用 `--tone linear --bits 16`。要看未经处理的传感器数据，用 `raw` 或直接读库里的 `samples`。

## 浏览器离线暗房

```sh
python3 tools/build_demo.py
python3 tools/build_demo.py --sample-cache ~/.cache/moondng
```

第一条生成 `_build/moondng.html`，第二条额外生成带 Canon 实拍样片的 `_build/moondng-example.html`。用支持 Wasm-GC 的浏览器打开任意一个文件，无需启动服务器。

拖入 DNG 后，可以切换四个阶段、调曝光和色调、修正方向、按 100% 查看，或将鼠标指向照片读出对应的传感器坐标、通道和原值。解码在浏览器后台线程里完成，页面策略禁止网络连接。

RAW 保存全部原始感光数据，PNG 保存完整分辨率的 8 位 RGB。选「线性导出」时，`Image::preview_rgb8` 只给屏幕预览应用 sRGB 曲线，PNG 保留线性值并标注 `gAMA = 1`。

## 在自己的 MoonBit 项目里使用

可以直接通过[本地工作区](https://docs.moonbitlang.com/en/latest/toolchain/moon/workspace.html)使用这个仓库。把 `moondng` 和自己的 `myproject` 目录并排放好，在父目录运行 `moon work init moondng myproject`。已有工作区就用 `moon work use moondng`。

在自己项目的 `moon.mod` 的 `import` 块里加入 `"molang163/moondng@0.1.0"`。使用它的包在 `moon.pkg` 中导入以下依赖。

```moonbit
import {
  "molang163/moondng" @dng,
}
```

例如，下面的函数接收 DNG 的全部字节，增加半档曝光，返回完整的 16 位 PNG 文件内容。

```moonbit
fn to_png(bytes : Bytes) -> Bytes raise @dng.DngError {
  let photo = @dng.decode(bytes)
  photo.develop(bits=16, exposure=0.5).png()
}
```

只读元数据可以调用 `@dng.inspect_dng(bytes)`，它会验证主图布局，无需分配像素缓冲区。`decode` 返回 `meta` 和 `samples`，`linearize` 在有效感光区域内做减黑和归一化，`bilinear` 还原单个位置的相机 RGB。[可运行示例](examples/probe/main.mbt)把成片左上角映射回传感器。对 #5098 来说，屏幕 (0, 0) 对应原片 (56, 16)，红色感光点原值为 341。

## 支持范围

- 读取大小端 Classic TIFF，遍历相邻 IFD 和 SubIFD。先按图像用途和尺寸选出完整 CFA 主图，再检查压缩方式。主图不支持时会报错。
- 支持每个像素一个无符号 16 位采样、无行填充的单条带和多条带。支持 RGGB、GRBG、GBRG、BGGR，矩形排列和 RGB 色平面顺序，最大 2 × 2 黑电平重复阵列、单一白电平、有效区域、默认裁剪和八种方向。
- 用 `AsShotNeutral` 或 `AsShotWhiteXY` 确定白平衡，处理模拟增益、校准签名、有符号颜色矩阵和可选的 `ForwardMatrix`，再经过 Bradford 白点适配。双线性去马赛克。当前只选一组标定，优先 D65，未做双光源插值。
- 暂不支持 BigTIFF、打包的 10/12/14 位、压缩或分块主图、LinearRaw、行列交错、非单位像素缩放、线性化表、逐行逐列黑电平差值和强制处理指令。跳过可选指令，缺少 GainMap 补偿时可能保留镜头暗角。
- 限制为每边 10 万像素、总计 1 亿采样、64 个目录、每目录 4096 个标签。CLI 文件上限 512 MiB，浏览器 256 MiB。显影需要多个完整尺寸的缓冲区，设备可用内存也会限制实际可处理的照片大小。

## 复现验证

```sh
moon check --deny-warn
moon check --target all --deny-warn
moon fmt --check
moon info
moon test --target all
moon build --release --target all
python3 tools/test_cli.py _build/native/release/build/cmd/moondng/moondng.exe
```

七张未压缩实拍 DNG 覆盖四种 Bayer 排列，共 **64,942,272 个原始值**，与 LibRaw 解包结果逐个相同。另两张的 RAW 主图使用 JPEG 压缩，三个命令均明确拒绝。独立的 NumPy 参考程序逐通道核对显影各阶段。另有 Native、Wasm、Wasm-GC 和 JS 四个后端的真实输出对照。详见[实测记录与算法说明](docs/verification.md)和[测试命令](tools/README.md)。

## 许可

[Apache-2.0](LICENSE) · [第三方来源和许可](docs/sources.md)

This product includes DNG technology under license by Adobe.
