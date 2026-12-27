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
```

断网打开本机的 `_build/burst.html`，拖入照片或点选文件，可指定参考帧、取消合成、预览及下载 PNG 和 DNG。页面内嵌编译好的 MoonBit 引擎。触屏、低内存设备和较大批次只用一个 Worker，其他设备可用两个 Worker 分担上下两段。两个 Worker 分别解码，主线程只转交文件句柄和可转移缓冲区。每个 Worker 保留紧凑的原始样本，同一时刻只匹配参考帧和一张候选帧的金字塔。8 张 4032×3024 的 16 位样本每份约 186 MiB，浏览器峰值还包括金字塔、合成结果、显影和编码。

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
3. 四个 Bayer 相位各自在自己的网格上插值。根据 `NoiseProfile` 的信号相关方差和插值后的噪声大小，检查每个 8×8 块的差值能量、均值漂移和单点离群值。没有噪声标签时，用同色样本的对角差分，在不同亮度段估计噪声。空间域加权节省逐块频谱存储，运动边界可回退到参考帧，代价是细纹与移动区域降噪较弱。
4. 输出 16 位线性码值，重新计算黑白电平和噪声参数。噪声模型取参与帧的方差和除以帧数²，只描述理想静止区。遮挡、画面边缘和拒绝合成的区域仍可能接近单帧噪声。只有一张可用时原样返回，写 DNG 也保留原文件。

只接受已解码的 8–16 位单样本 Bayer 照片。先展开线性化表，拒绝依赖原始码值的 OpcodeList1，保留归一化后的校正。大幅转动、近距离视差、重复纹理、频闪和缺乏静止参照时容易配错。连拍不能恢复每张都已过曝的细节。

## 复查

`moon test burst --target all` 可重跑合成真值测试。实拍使用 [Google HDR+ 许可和下载位置](sources.md#handheld-raw-bursts)中的 12 组。每个 `DATA/<组号>/` 放连续编号的 `payload_N000.dng` 等输入与对应的 `reference_frame.txt`、`merged.dng`。安装 NumPy、tifffile、imagecodecs、Pillow ≥ 10.1 后运行 `python3 tools/compare_burst.py "$cli" DATA pictures`。

```text
0030_20151214_101221_477  0127_20161107_171749_524  0047_20160609_133132_746
0132_20160917_175200_202  33TJ_20150612_201525_012  33TJ_20150606_224837_294
5a9e_20141006_102246_788  0030_20151121_161242_822  5066_20151225_152852_273
4742_20150918_130425_235  0127_20161018_111029_303  33TJ_20150607_135208_428
```

固定 Google 的参考帧，按各自黑白电平归一化，在公共有效区比较单张、无对齐平均和本实现与 Google 合成 RAW 的距离。PSNR 的峰值为 1。暗部、细节和变化区另外统计 RMSE。变化区包含手抖，Google 结果也有残余噪声和自己的处理偏好，不能由此推算绝对降噪倍数。两组 2015 年 6 月 6 日和 12 日的 N009 是长曝光末帧，按数据集说明排除。2014 年的犀牛组没有有效曝光标签。图片在原始传感器方向按 2×2 单元显示，四列共用白平衡、增益和伽马。
