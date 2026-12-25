# Camera profiles · 相机配置

This product includes DNG technology under license by Adobe.

**Source checkout required.** The published 0.3.0 package predates these APIs.
These examples use [CC0 DNGs](../tools/samples.tsv). Run from the repository root with fresh output names.

**请从源码构建。** 已发布的 0.3.0 没有这些新接口。下面的命令在仓库根目录运行，输出文件名需要尚未使用。

```sh
moon build --release --target native
cli=_build/native/release/build/cmd/moondng/moondng.exe
cache=~/.cache/moondng
python3 tools/verify_raw.py --fetch-only --cache "$cache" --sample 2916 --sample 7751
"$cli" info "$cache/2916.dng"
"$cli" develop "$cache/2916.dng" _build/generic.png --camera-profile Generic
"$cli" develop "$cache/2916.dng" _build/indoor.png --camera-profile "Indoor fluorescent"
"$cli" develop "$cache/7751.dng" _build/pixel.png --look on --bits 16
"$cli" develop "$cache/7751.dng" _build/pixel.pfm --look on
```

## Choosing a profile · 选配置还是选光源

Lumia 930 #2916 contains three named profiles. Each has two illuminants. Pixel 8 Pro #7751 has one profile with three illuminants. Set `--camera-profile` to a name or zero-based index. The default is the first exact match for `AsShotProfileName`, otherwise index 0. The CLI checks names before numbers and asks for an index on a duplicate name. The independent `--profile auto|single` controls interpolation within that choice.

Lumia 930 #2916 带有三套命名配置，每套有两种标定光源。Pixel 8 Pro #7751 则在一套配置里提供三种标定光源。前者用 `--camera-profile` 切换配置，后者用 `--profile auto` 综合光源，或用 `--profile single` 选单组标定。命令行先查完整名称，再查从 0 开始的序号。重名时请用序号。默认匹配拍摄时名称，找不到就用第 0 套。

Use [the library import](../README.md#library-example) and decode once. The returned views share sensor samples. A PFM stores RGB float32, little-endian, last row first. `FloatImage.pixels` has the first row first.

按[示例导入库](../README.zh-CN.md#库调用示例)后，只需解码一次，切换配置会复用传感器数据。`FloatImage.pixels` 从上到下存小端 RGB float32，`pfm()` 按 PFM 约定从底行写起。

```moonbit
pub fn render_profile(data : Bytes, index : Int32) -> Bytes raise @dng.DngError {
  let photo = @dng.decode(data)
  let choice = photo.with_profile(index)
  choice.develop_float(look=true).pfm()
}
```

## Rendering order · 显影顺序

1. The file's calibration signature gates the camera calibration matrices. Interpolate a pair in reciprocal temperature. For a triple, [moondng](../triple.mbt) uses distance in reciprocal megakelvin and 10,000 × Duv. Normalize inverse distances raised to 1.5, subtract 1/9 with a floor of zero, raise to 1.63 and normalize again. A coincident light gets full weight. This empirical choice also drives hue tables. Adobe defines no unique three-light kernel. Custom lights use xy directly or integrate the spectrum against the [CIE observer](sources.md).
2. Project through the forward matrix when present. Otherwise invert the color transform, using the reduction matrix or a least-squares solution for extra channels. Map hue and saturation in linear ProPhoto RGB before exposure. With `--look on` the SDR path limits the adjusted HSV value after correction. The default retains the 0.3.0 pre-clipping of SDR calibration inputs.
3. Evaluate the spatial gain at baseline exposure using the active-area coordinates, even after a trim. Prefer the chosen profile's V2 map over IFD0 V2, then fall back to raw V1. Accept misplaced IFD0 V1 for compatibility. `--profile-gain off` disables this stage. User exposure scales the result.
4. With `--look on`, apply the look table, a natural cubic tone curve and then masked RGB tables. The curve maps the largest and smallest channels and preserves the middle channel's relative position. Use the profile's RGB tables in preference to IFD0. Same-name masks combine by maximum coverage. A table with an empty name covers the background. Both weighted sum and sequential composition are supported.
5. Apply user brightness and saturation. Skip the additional natural tone curve for a profile curve, an ICC transform or output-referred XYZ. Integer exports clip at the output. Float output preserves out-of-range color values that reach this stage. It cannot recover clipped sensor samples. HDR profile processing follows the tag-specific encodings and extends the last curve slope. It does not produce a display-specific HDR signal.

1. 相机校准矩阵只在签名匹配时生效。双光源按倒色温插值。三光源同时看色温和色偏，越接近拍摄白点的标定占比越大。矩阵和色相表用同一组权重。三光源的具体权重是本项目的经验算法。自定光源可直接给出 xy，也可用 CIE 标准观察者对光谱积分。
2. 优先用前向矩阵。没有时反解颜色变换，超过三个通道时用降维矩阵或最小二乘法。曝光前在 ProPhoto RGB 里校正色相和饱和度。默认沿用旧版对 SDR 高光逐通道预裁切的做法。开启相机风格后先算色相，调整完明度再限幅。
3. 在基准曝光下计算局部增益，裁边后仍用有效区坐标。优先使用当前配置中的第二版增益表，其次是 IFD0 第二版，最后才看 RAW 目录第一版，也兼容放在 IFD0 的第一版。用户调曝光不改变查表位置。
4. 开启相机风格后，依次使用风格表、自然三次样条曲线和局部颜色表。曲线映射最大与最小通道，中间通道保持相对位置。配置内的颜色表优先于 IFD0。同名蒙版取最大覆盖率，空名称用于背景，可按权重求和或依次合成。
5. 最后调整亮度、饱和度。相机曲线、ICC 或已有输出色调的图像会跳过额外的自然曲线。浮点导出保留到达输出端的负值和超白值，无法找回传感器已截断的信号。HDR 配置按不同标签进行编码与还原，曲线终点之外按末端斜率延伸。网页仍显示 SDR。

## ICC and limits · ICC 和边界

- `--icc as-shot` and `--icc current` select the input transform stored by the camera or an editor. The optional pre-matrix acts on camera samples in file order. The transform produces D50 XYZ or Lab, then linear sRGB. This replaces camera white balance, baseline exposure, local profile gain and look. Use the final stage without a named profile, white balance override, single illuminant or highlight recovery. User exposure remains available.
- Supported ICC v2/v4 inputs include gray TRC, RGB matrix/TRCs and A2B0 via mft1, mft2 or mAB. A floating-point-only D2B0 transform is unsupported. `info.icc_warnings` reports unsupported variants. Explicit selection fails for those profiles. Invalid offsets, truncation or inconsistent channel counts are errors.
- Up to 64 profiles, 128 MiB of combined table and ICC payload, one million HSV entries per table, 65,536 curve knots and 4,194,304 gains. Decoding checks the semantic masks referenced by any profile, even with the look disabled. `info` does not decompress mask pixels. Use [extract](auxiliary-images.md) to export a standalone or aligned mask.
- `default_black_render` is a rendering hint. moondng reports it and applies no extra automatic flare subtraction. The sensor's black level is still subtracted. Group name, copyright, embedding policy and maximum output hint are metadata. The library does not redistribute profiles separately.

使用 `--icc as-shot` 或 `--icc current` 时，按文件通道顺序应用对应的前置矩阵和 ICC，再从 D50 XYZ 或 Lab 转到线性 sRGB。它接管相机白平衡、基准曝光、局部增益和风格。只用于成片阶段，不能同时指定相机配置、手调白平衡、单光源或高光修复，仍可调整曝光。支持 ICC v2/v4 的灰度、RGB 矩阵加曲线、三种 A2B0 查表路径。仅有浮点 D2B0 的配置会给出警告，强行选择时会报错。非法偏移、截断和通道数量冲突直接报错。

最多 64 套配置，查表与 ICC 数据合计最多 128 MiB。每张 HSV 表最多 100 万个节点，每条曲线最多 65,536 个点，单张局部增益表最多 4,194,304 个值。解码时会检查所有配置引用的蒙版，关闭风格也一样。`info` 不解压蒙版像素。用 [extract](auxiliary-images.md) 可导出独立蒙版或对齐后的蒙版。黑色渲染策略、分组、版权、嵌入策略和最大输出提示通过元数据提供。引擎仍会扣除传感器黑电平，没有额外的自动杂散光扣除。

[Run the checks · 复现](../tools/README.md#camera-profiles-on-main) · [Measured results · 实测](verification.md#相机配置与颜色) · [Sources · 来源](sources.md)
