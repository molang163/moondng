# JPEG XL 解码边界 · JPEG XL limits

**This product includes DNG technology under license by Adobe.**

以下记录适用于 [suica/jxl 0.1.1](sources.md#jpeg-xl) 和 [moondng 的接入代码](../jpeg_xl.mbt)。依赖保持原样。实拍文件的误差见[单独的表](verification.md#jpeg-xl-主图)。这里区分已知可能静默出错的输入、主动拒绝的路径和有损还原的数值偏差。

## 可能静默出错

同时截去熵数据末字节并缩短分组长度表，可能漏掉不完整的最后一个混合整数。按[最小复现步骤](../tools/README.md#known-jpeg-xl-truncation-case)操作，`djxl` 拒绝，当前依赖可能正常返回，最后一个值从 7296 变成 7288。文件长度、分组长度和画布检查不能证明熵数据完整。常规截断和错误分组长度另有拒绝测试。

## 主动拒绝

- **单行 Gabor。** 在 0.1.1 的 `src/render/filter_gabor.mbt:133`，单行分支的分母写作 `1.0 + 2.0 + w0`，正确写法是 `1.0 + 2.0 * w0`。独立复核用 `cjxl` 默认有损设置将 200 × 97 图切成每条 32 行，最后一条仅 1 行，旧版最大差 53,824 个 16 位码值。现在逐帧检查颜色采样尺寸，包括参考帧和低频辅助帧。仅在启用 Gabor、采样高为 1、宽大于 1 时拒绝，报告块号和原因。6 × 2 的图用 `--resampling=2 --gaborish=1` 时采样为 3 × 1，也受影响。单列、单点以及关闭 Gabor 的单行仍能读取。
- **XYB 和内嵌 ICC 同时出现。** 当前路径无法可靠逆变换至该 ICC 定义的原始码值。非 XYB 的 ICC 文件保留原码。测试方法见 [verify_jxl_repack.py](../tools/verify_jxl_repack.py)。
- **非 XYB 的 Modular 半精度。** 依赖的 `src/image/lib.mbt` 中 `parse_integer_sample` 把指数为零的数按正规数处理，例如零会变成 2⁻¹⁵。Inf 和 NaN 也可能变成有限值。moondng 从公开接口取整型网格，按 IEEE binary16 展开后再调用 Gabor 和 EPF，保留正负零和次正规数，拒绝非有限值。若需要先经过辅助帧、帧间混合、YCbCr、放大、噪声、样条或补丁处理，当前无法在处理前获得可靠的原码，明确拒绝。这个限制也适用于 VarDCT 所引用的非 XYB Modular 半精度辅助帧。VarDCT 本身的浮点重建另有对照。

运行[半精度验证](../tools/README.md#numeric-storage-on-main)可重现最后一条只剩单行、采样缩放、低频辅助帧、非有限值和滤镜前展开的边界。`short.dng` 与 `short-gabor.dng` 采用 96 行加 1 行的布局，末条只改变 Gabor 开关。整数测试见 [jpeg_xl_wbtest.mbt](../jpeg_xl_wbtest.mbt)。

## 有损近黑误差

独立复核在 332 × 240 三通道合成图上，将整数输出与 `djxl` 逐值比较。每行有 239,040 个值。以下为该次复核结果，未将这组图片纳入相机样本统计。

| 传递函数 | 最大绝对差，16 位码值 | 绝对差超过 1 的值数 |
| --- | ---: | ---: |
| PQ | 57 | 1,594 |
| DCI | 457 | 10 |
| 纯幂函数 g0.4545455 | 235 | 2 |

DCI 最大偏差位置的线性差约为 0.0000025。三类曲线在接近零时都可能把微小的线性偏差放大。不能拿几张实拍样片的最大差作为所有文件的误差上限。
