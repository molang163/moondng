# 手持连拍合成

连续拍 3–15 张等曝光的 Bayer DNG。锁定快门、感光度、光圈、焦距和方向，尽量让高光保留细节。合成发生在去马赛克之前，之后仍能调白平衡、曝光和显影算法。

## 试用

```sh
moon build cmd/moondng --target native --release
cli=_build/native/release/build/cmd/moondng/moondng.exe
"$cli" burst night.dng shots/*.dng
"$cli" develop night.dng night.png
"$cli" burst fixed.png --reference 0 --exposure 1 shots/*.dng
python3 tools/build_burst.py
python3 studio/build.py _build/studio.html --no-samples
```

断网打开本机的 `_build/burst.html`，拖入照片或点选文件，可指定参考帧、取消合成、预览及下载 PNG 和 DNG。把下载的 `burst.dng` 拖到 `_build/studio.html`，就能继续调整、对比和导出。两个页面都内嵌了引擎。

触屏、低内存设备和较大批次只用一个 Worker，其他设备可用两个 Worker 分担上下两段。两个 Worker 分别解码，主线程只转交文件句柄和可转移缓冲区。每个 Worker 保留紧凑的原始样本，同一时刻只匹配参考帧和一张候选帧的金字塔。8 张 4032×3024 的 16 位样本每份约 186 MiB，浏览器峰值还包括金字塔、合成结果、显影和编码。

命令行的参考下标从 0 起。省略时自动选帧。`.raw` 输出整幅未旋转的小端 16 位样本。标准输出 JSON 给出参考下标、使用标记、各帧整体位移、黑白电平和噪声参数。`--exposure` 只用于 PNG。已有文件不会被覆盖。

## 库接口与取舍

导入 `molang163/moondng` 为 `@dng`，导入 `molang163/moondng/burst` 为 `@burst`。给 `@burst.merge(images)` 传入解码好的 `Array[@dng.RawImage]`，返回值可直接调用 `.develop()`。保存 DNG 或分批处理时使用同一套接口。

```moonbit
let plan = @burst.prepare(images, reference=0)
let pixels = plan.rows(y=0, height=plan.height)
let merged = plan.finish(pixels)
let file = plan.dng(original_files[plan.reference], pixels)
```

`prepare` 可传入未裁剪的传感器行范围 `y`、`height`。同一计划内的 `rows` 可以乱序调用，也可让不同 Worker 各准备一段。在任意行切开时，两边计算同一个完整小块，只写各自的行。按行拼好后把整幅样本交给 `finish` 或 `dng`。输入样本在这些调用期间应保持只读。

1. 核对机型、尺寸、方向、有效区和 Bayer 排列。用快门 × ISO / 光圈² 检查曝光，容差 8%。标签不足时无法确认等曝光。自动选帧先用粗略的亮度分布排除离群照片，再用扣除噪声能量后的细节选清楚的一张。
2. 按每帧自己的黑白电平归一化，保留低于黑电平的随机波动。把一个 2×2 Bayer 单元合成一个亮度样本，最多建五层金字塔。先求全局平移，再逐级搜索局部块。`plan.alignments[i].at(x, y)` 用有效区左上角为原点，给出从参考帧指向第 i 帧的传感器像素偏移。
3. 四个 Bayer 相位各自在自己的网格上插值。根据 `NoiseProfile` 的信号相关方差和插值后的噪声大小，检查每个 8×8 块的差值能量、均值漂移和单点离群值。没有噪声标签时，按亮度分组，取同色样本对角差分的绝对值中位数估计噪声。散粒噪声不能超过平坦区域的总噪声，用这个约束避免亮部纹理干扰估计。空间域加权节省逐块频谱存储，运动边界可回退到参考帧，代价是细纹与移动区域降噪较弱。
4. 输出 16 位线性码值，以无损 JPEG 存进 DNG，重新计算黑白电平和噪声参数。噪声模型取参与帧的方差和除以帧数²，只描述理想静止区。遮挡、画面边缘和拒绝合成的区域仍可能接近单帧噪声。只有一张可用时原样返回，写 DNG 也保留原文件。

只接受已解码的 8–16 位单样本 Bayer 照片。先展开线性化表，拒绝依赖原始码值的 OpcodeList1，保留归一化后的校正。大幅转动、近距离视差、重复纹理、频闪和缺乏静止参照时容易配错。连拍不能恢复每张都已过曝的细节。

## 包围曝光

拍 2–15 张同一场景的不同曝光，最短的一张应能保住高光。命令行加 `--bracket`，库里用 `let result = @burst.bracket(images)`。用 `result.raw.develop()` 显影，或用 `result.dng(original_files[result.reference])` 保存。离线连拍示例目前只合成等曝光照片，浮点 DNG 可在暗房里继续调。

```sh
"$cli" burst sunset.dng --bracket short.dng long.dng
"$cli" develop sunset.dng sunset.png --exposure 1
```

每张都要有快门和 ISO，光圈值需要全部提供或全部省略。按快门 × ISO / 光圈² 算曝光比，最大与最小相差须超过 8%。以最小值为准，若有多张就取其中最清楚的，也可用 `--reference` 指定其中一张。对齐前把短曝光亮度放大到待匹配帧的尺度。合成时把长曝光的信号除以曝光比，噪声方差除以曝光比²，按方差倒数加权。插值邻点超过白电平的 86% 开始减权，达到 98% 就舍弃。整组长曝光都没有可信样本时会报错。

结果是线性 Float32 Bayer，黑电平 0、白电平 1，保留负的噪声波动。高光主要来自短曝光，暗处还用了长曝光，整张图无法用一对线性噪声参数描述，所以省略 `NoiseProfile`。`.raw` 是小端 Float32，JSON 的 `exposure_ratios` 按输入顺序给出曝光比。相机若对不同 ISO 使用不同曲线，或者两张之间照明变了，曝光比会失准。

## 单张 RAW 降噪

只有一张时可以单独降噪。输出仍是能调白平衡和曝光的 Bayer DNG。强度默认为 1，取值 0–1。想保留低反差的草叶、头发等细纹，可以调低强度。0 会原样返回输入文件。

```sh
"$cli" denoise shot.dng clean.dng --strength 0.7
"$cli" develop clean.dng clean.png --exposure 1
```

库里用 `@burst.denoise(image, strength=0.7)` 取得 `RawImage`，或用 `@burst.denoise_dng(bytes, strength=0.7)` 直接取得 DNG 字节。输入限制与连拍相同。每个 2×2 Bayer 单元在周围 5×5 个单元里找相似区域。按 `NoiseProfile` 或从照片估计的方差，判断两块 3×3 邻域之间的差异能否用噪声解释。四个位置共用一个权重，各自只与相同位置的像素平均。每次处理 64 行单元，上下各多读 3 行。孤立的弱细节仍可能被当作噪声抹平。输出改为 16 位线性码值，各处降噪量不同，去掉原来的全局 `NoiseProfile`。

## 实测与复查

`moon test burst --target all --release` 使用已知位移、独立噪声和移动物体。八张手持模拟图的静止区降噪 2.66 倍，达到 √8 的 94.1%。静止块的二维位移平均误差为 0.171 像素。另测 3 张和 15 张静止图，降噪分别为 1.72 和 3.84 倍。

| 真值测试 | 单张 | 直接平均 | 合成 |
|---|---:|---:|---:|
| 静止区 RMSE（原始码值） | 12.13 | 55.46 | 4.56 |
| 移动物体扫过区域的 RMSE | 11.89 | 938.27 | 7.53 |
| 另一组斜边的局部对比度相对真值 | 99.87% | 28.27% | 99.92% |

### 12 组实拍

[Google HDR+ 数据与许可](sources.md#handheld-raw-bursts)中，每组取 `payload_N000.dng` 等连续编号的输入、`reference_frame.txt` 和 `merged.dng`，放进 `DATA/<组号>/`。安装 NumPy、tifffile、imagecodecs、Pillow ≥ 10.1 后运行 `python3 tools/compare_burst.py "$cli" DATA pictures`，可重做四列局部放大图和 `metrics.tsv`。两组 2015 年 6 月 6 日和 12 日的 N009 是长曝光，按数据集说明排除。2014 年犀牛组没有有效曝光标签。

固定 Google 的参考帧。按各自黑白电平归一化，在公共有效区计算与 Google 合成 RAW 的 PSNR，峰值为 1，单位 dB。暗部列是平坦暗区 RMSE 相对单张的降幅。边缘列把 2×2 Bayer 单元平均后的梯度投影到 Google 最强的 1% 同向坐标轴梯度上，Google 自身为 1。这个值衡量边缘对比度，无法代替分辨率测试。

| 组号和场景 | 张数 | 单张 | 直接平均 | 合成 | 暗部降幅 | 合成边缘 |
|---|---:|---:|---:|---:|---:|---:|
| `0030_20151121_161242_822` 红叶 | 5 | 52.799 | 45.908 | 58.281 | 55.8% | 1.012 |
| `0030_20151214_101221_477` 向日葵 | 8 | 56.573 | 36.412 | 60.782 | 59.0% | 0.990 |
| `0047_20160609_133132_746` 夜间河岸 | 7 | 46.446 | 40.070 | 50.301 | 57.7% | 1.008 |
| `0127_20161018_111029_303` 教堂 | 7 | 46.044 | 46.083 | 54.317 | 61.8% | 0.962 |
| `0127_20161107_171749_524` 行人和滑板 | 9 | 44.675 | 38.058 | 50.085 | 47.5% | 0.995 |
| `0132_20160917_175200_202` 餐盘 | 3 | 53.233 | 39.452 | 57.069 | 51.8% | 0.998 |
| `33TJ_20150606_224837_294` 暗室酒杯 | 9 | 39.433 | 31.457 | 48.129 | 67.0% | 0.974 |
| `33TJ_20150607_135208_428` 飞鸟 | 10 | 46.033 | 35.213 | 51.928 | 51.0% | 1.047 |
| `33TJ_20150612_201525_012` 夕阳 | 9 | 51.860 | 41.947 | 58.897 | 59.4% | 1.001 |
| `4742_20150918_130425_235` 山洞 | 8 | 52.355 | 30.097 | 54.138 | 62.1% | 1.019 |
| `5066_20151225_152852_273` 水面 | 4 | 52.862 | 41.270 | 55.331 | 52.0% | 1.033 |
| `5a9e_20141006_102246_788` 犀牛 | 6 | 48.019 | 31.803 | 49.348 | 32.4% | 1.020 |

与 Google 的距离在 12 组都缩小了。逐组取中位数，PSNR 比单张高 4.81 dB，比直接平均高 16.69 dB。平坦暗区 RMSE 比单张低 56.7%。单张、平均、合成的边缘响应中位数为 1.027、0.379、1.005。滑板和飞鸟各取固定的 192×192 区域，合成的 RMSE 相对单张低 43.2% 和 27.8%，相对平均低 69.1% 和 91.4%。图中仍能看到极暗处的彩噪，尤其是夕阳那组提亮约 223 倍时。Google 结果也有噪声，实拍数据只表示与它的差异，不能从中推算真实降噪倍数。

### 长短曝光对照

模拟 1、4、8 倍曝光时，暗部 RMSE 从 12.07 降到 2.17，运动区从 12.05 降到 7.82。长曝光饱和处与短曝光相差不到 0.001 个原始码值。

实拍用上表两组含长曝光的 N000 和 N009，运行 `python3 tools/test_bracket.py DATA --verify-all`。比较对象为 Google 用九张短曝光合成的 RAW。平均列先把长曝光折算到短曝光的尺度，再直接平均。平坦暗区沿用前表的划分，高光取按曝光比预计长曝光会饱和的位置。表中均为归一化 RMSE，越小越接近参考图。

| 场景 | 曝光比 | 区域 | 短曝光 | 直接平均 | 包围合成 |
|---|---:|---|---:|---:|---:|
| 暗室酒杯 | 1.96 | 暗部 | 0.008520 | 0.005873 | 0.004761 |
| 暗室酒杯 | 1.96 | 高光 | 0.044673 | 0.329921 | 0.044634 |
| 夕阳 | 4.33 | 暗部 | 0.000782 | 0.001560 | 0.000432 |
| 夕阳 | 4.33 | 高光 | 0.006665 | 0.107981 | 0.006664 |

### 单张实测

模拟斜边两侧的平坦区 RMSE 从 12.09 降到 2.69 个原始码值，去掉噪声标签后为 2.58。两种情况下的边缘对比度都是已知真值的 99.96%。

实拍取上表教堂、河岸和山洞各两个 256×256 裁块。每组选一张作为输入，其余 6、6、7 张对齐平均作为参考。参考图仍有噪声和插值误差。每个引擎对参考图关闭降噪，按自己的双线性去马赛克结果衡量误差。比较中央 224×224 的线性相机 RGB，报告六块的平均 PSNR 和色差误差（R−G、G−B 的 RMSE × 1000）。另外在输入副本中隐藏噪声标签，测同一算法的估计分支。

| 处理方式 | PSNR（dB）↑ | 色差误差 ↓ | 单块耗时（ms） |
|---|---:|---:|---:|
| moondng 关闭降噪 | 47.515 | 7.137 | 15.611 |
| 原暗房，亮度与彩色降噪均为 0 | 47.515 | 7.137 | 25.202 |
| 原暗房，两项均为 50 | 49.652 | 4.038 | 56.767 |
| 单张 RAW，读取噪声标签 | 51.708 | 3.661 | 20.157 |
| 单张 RAW，估计噪声 | 51.495 | 3.655 | 22.337 |
| LibRaw 0.22.3 关闭降噪 | 47.508 | 7.142 | 5.573 |
| LibRaw FBDD 1 | 49.004 | 5.439 | 8.151 |
| LibRaw FBDD 2 | 48.606 | 5.642 | 11.537 |
| LibRaw 小波，阈值 100 | 48.126 | 6.712 | 8.743 |

单张 RAW 的 PSNR 在这六块上都高于暗房两项设为 50 的结果，平均高 2.06 dB。LibRaw 的三个设置都更快。各方法轮换九轮，先取每块耗时中位数，再取六块的中位数。原生命令行计时包括进程启动、解码、处理、写出 16 位 PPM，暗房两项还包括显示渲染。画质比较用显示渲染前的数据。

下面的命令沿用上面的 `DATA` 目录，另需 C++17、pkg-config 和 LibRaw 开发包。输出目录 `_build/noise/samples` 须为新目录。清单记录每一块用了哪些帧。

```sh
repo=$PWD
(cd DATA && sha256sum -c "$repo/tools/raw_noise/frames.sha256")
python3 tools/raw_noise/build_refs.py DATA _build/noise/samples
moon build tools/raw_noise --target native --release
c++ -std=c++17 -O2 tools/raw_noise/libraw-denoise.cpp -o _build/noise/libraw-denoise \
    $(pkg-config --cflags --libs libraw)
python3 tools/raw_noise/compare.py _build/noise/samples \
    _build/native/release/build/tools/raw_noise/raw_noise.exe _build/noise/libraw-denoise
```

### 耗时与内存

用 4032×3024 的向日葵 8 张，自动选中第 7 张。Linux、Ryzen 7 6800H、MoonBit rc3，命令行各预热一次再交替跑五轮，启动、读入、对齐、合成、写 RAW 合计中位数为原生 1.993 秒、Wasm 5.175 秒。原生、Wasm、JS、Wasm-GC 选帧和 RAW 逐字节一致。

Chrome 159 断网禁用 GPU，合成并生成 DNG 和 PNG 时，Linux 渲染进程峰值 RSS 在桌面双 Worker 为 964 MiB，在 360×780 触屏模拟单 Worker 为 786 MiB。两种模式下载的文件都与原生一致。另将两组包围曝光的浮点 DNG 拖到离线暗房，调亮 0.8 EV 后均能导出 4144×3056 的 PNG。这里测的是桌面 Chrome 的渲染进程，未在实体手机上测量。

```sh
moon build cmd/moondng --target wasm --release
moon build cmd/burst --target js --release
moon build cmd/burst --target wasm-gc --release
set -- DATA/0030_20151214_101221_477/payload_N*.dng
python3 tools/benchmark_burst.py --verify-all "$@"
"$cli" burst auto.png "$@"
"$cli" burst auto.dng "$@"
python3 tools/test_burst.py --expected auto.png --expected-dng auto.dng \
    --studio _build/studio.html "$@"
```

最后一步另需 Chrome 和支持 `Locator.drop` 的 Python Playwright。它会把下载的 DNG 交给离线暗房，导出一次 PNG，调亮 0.8 EV 再导出，验证尺寸和亮度。

单张降噪用河岸全图 `DATA/0047_20160609_133132_746/payload_N002.dng`，把邻域比较中重复的边界检查移到循环范围里。每个后端先预热，再与改动前的 `a9e3098` 交替跑五轮。从启动到写完无损 DNG，原生中位数从 1.338 秒变为 1.324 秒，Wasm 从 13.163 秒降到 4.338 秒。新版峰值 RSS 分别为 83.6 MiB 和 138.2 MiB。四端 DNG 与改动前逐字节一致。用 `python3 tools/benchmark_burst.py --denoise --verify-all DATA/0047_20160609_133132_746/payload_N002.dng` 可复测耗时和文件一致性。
