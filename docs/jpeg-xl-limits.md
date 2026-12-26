# JPEG XL 解码边界 · JPEG XL limits

**This product includes DNG technology under license by Adobe.**

moondng 在 [suica/jxl 0.1.1](sources.md#jpeg-xl) 的基础上维护[内置解码器](../internal/jxl/README.md)。[DNG 接入代码](../jpeg_xl.mbt)负责检查主图的布局、位深和颜色配置。实拍文件的误差见[单独的表](verification.md#jpeg-xl-主图)。

## 已修复的边界情况

- **熵数据截断。** 同时截去末字节并缩短分组长度表，头部检查仍可通过。读取最后一个混合整数时，解码器现在会报告数据不足，命令行不会生成原始样本文件。[复现用例](../tools/README.md#jpeg-xl-truncation-regression)的最后一个样本应为 7296，旧版可能静默返回 7288。
- **单行 Gabor 和上采样。** 只有一行时，垂直相邻行都映射到这一行，中心权重为 `1 + 2 × w0`。放大单行或单列图像时，从内向外填充镜像边界。末条仅剩一行的 200 × 97 半精度测试图打开和关闭 Gabor 都与 `djxl` 逐位一致。6 × 2 的测试图先缩到 3 × 1 再还原，最大绝对差小于 0.000001。
- **浮点展开。** 内置解码器按原码区分正负零、次正规数、无穷和 NaN。DNG 主图拒绝非有限值。无损半精度测试覆盖 63,488 种有限位模式。

## 主动拒绝

- **XYB 和内嵌 ICC 同时出现。** 当前路径无法可靠逆变换至该 ICC 定义的原始码值。非 XYB 的 ICC 文件保留原码。测试方法见 [verify_jxl_repack.py](../tools/verify_jxl_repack.py)。
- **非 XYB 的 Modular 半精度。** moondng 从整型网格展开原码，在 Gabor 和 EPF 之前检查非有限值。目前不接受需要辅助帧、帧间混合、YCbCr、放大、噪声、样条或补丁的此类输入。这个限制也适用于 VarDCT 所引用的非 XYB Modular 半精度辅助帧。

运行[半精度验证](../tools/README.md#numeric-storage-on-main)可重现最后一条只剩单行、采样缩放、低频辅助帧、非有限值和滤镜前展开的边界。`short.dng` 与 `short-gabor.dng` 采用 96 行加 1 行的布局，末条只改变 Gabor 开关。整数测试见 [jpeg_xl_wbtest.mbt](../jpeg_xl_wbtest.mbt)。

## 有损近黑误差

独立复核在 332 × 240 三通道合成图上，将整数输出与 `djxl` 逐值比较。每行有 239,040 个值。以下为该次复核结果，未将这组图片纳入相机样本统计。

| 传递函数 | 最大绝对差，16 位码值 | 绝对差超过 1 的值数 |
| --- | ---: | ---: |
| PQ | 57 | 1,594 |
| DCI | 457 | 10 |
| 纯幂函数 g0.4545455 | 235 | 2 |

DCI 最大偏差位置的线性差约为 0.0000025。三类曲线在接近零时都可能把微小的线性偏差放大。不能拿几张实拍样片的最大差作为所有文件的误差上限。
