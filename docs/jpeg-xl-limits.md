# JPEG XL 解码边界 · JPEG XL limits

**This product includes DNG technology under license by Adobe.**

以下范围适用于 DNG 主图的 `Compression=52546`。[DNG 读取器](../jpeg_xl.mbt)检查 TIFF 声明和每个压缩块，[内置解码器](../internal/jxl/README.md)还原样本。单独的预览、增强图和蒙版还要满足[各自的要求](auxiliary-images.md)。

## 图像和分块

- 主图限一个或三个平面。各平面位深和样本类型必须一致。分平面时每个块使用单通道码流，三通道交错时使用 RGB 码流。
- 每条带或分块要有独立、完整的码流。可直接存放码流，也可用带 `jxlc` 或按序 `jxlp` 片段的 JPEG XL 容器。画布尺寸必须与该块的存储尺寸一致，包含边缘分块的填充。
- 每块只显示一幅覆盖完整画布的静态图像。可以有低频帧、参考帧和渐进扫描。拒绝动画、码流内的预览、额外通道和非默认码流方向。DNG 自身的预览和方向标签由 TIFF 层处理。
- 单帧宽、高各不超过 100,000 像素，面积不超过 1 亿像素。主图最多存储 3 亿个通道样本。解码单块时，[网格分配器](../internal/jxl/grid/grid.mbt)跟踪的样本缓冲区预算为 1 GiB，整图、输入和其他临时缓冲区另占内存。

## 数值和颜色

- 无符号整数限 8–16 位，码流精度须与 `BitsPerSample` 一致。另接受 16 位码流内右对齐的 9–15 位原码，按数值读取。任何值超出 TIFF 位深都报错，包括有损重建时越界的高光。
- 浮点限 IEEE binary16，指数为 5 位。正负零和次正规数可以读取，拒绝无穷和 NaN。DNG 中的 24 位和 32 位浮点样本须使用其他受支持的压缩方式。
- 非 XYB 码流保留原编码。XYB 带 ICC 时，输出线性 sRGB 或线性灰度，ICC 必须与通道数匹配。仅使用颜色枚举的 XYB 可还原线性、sRGB、BT.709、HLG、PQ、DCI 和显式幂曲线，未知传递函数会报错。
- 有损结果依赖参考工具的浮点舍入。[实拍对照](verification.md#jpeg-xl-主图)和[近黑复测](verification.md#jpeg-xl-近黑复测)中的最大差只适用于所列样本和构建。同版 `djxl` 是否融合乘加，在两张 PQ 样本上就能带来 26 和 17 级的差异。

[复现损坏输入和滤镜测试](verification.md#jpeg-xl-损坏输入与滤镜) · [来源与许可](sources.md#jpeg-xl)
