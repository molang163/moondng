# Camera profiles · 相机配置

This product includes DNG technology under license by Adobe.

Version 0.4.0 introduced embedded profile selection. Use the [CLI](../README.md#command-line) to import and export [DCP files](#standalone-dcp--外部相机配置).
These examples use [CC0 DNGs](../tools/samples.tsv). Run from the repository root with fresh output names.

从 0.4.0 起可选择内嵌配置。用[命令行](../README.zh-CN.md#命令行)可以读写[外部 DCP](#standalone-dcp--外部相机配置)。下面的命令在仓库根目录运行，输出文件名需要尚未使用。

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

On the SIGMA sd Quattro [#6757](../tools/compat_samples.tsv), choose `--camera-profile Monochrome` or `--camera-profile 6` for a grayscale rendering. Both forward matrices project the three camera channels onto the gray axis. Full-rank matrices keep their previous behavior. For a rank-deficient `ForwardMatrix`, moondng uses the Adobe DNG SDK’s white-point test. With every input set to 1, each XYZ component must be within 0.01 of D50.

SIGMA sd Quattro [#6757](../tools/compat_samples.tsv) 用 `--camera-profile Monochrome` 或 `--camera-profile 6` 显影成黑白。两个光源下的前向矩阵都把三通道投到灰轴上。满秩矩阵沿用原来的显影算法。只有 `ForwardMatrix` 秩不足时，才要求它通过 Adobe DNG SDK 的白点检查。输入各通道均为 1 时，输出的 X、Y、Z 分量与 D50 白点各相差不超过 0.01 才能显影。

When several profiles are present, an unnamed profile appears as `Embedded`. If the extra profile itself cannot be read, `ExtraCameraProfiles` explains why it was skipped. Use the indices in the remaining `info` list. Three-channel cameras ignore reduction matrices.

有多套配置时，缺少名称的配置显示为 `Embedded`。附加配置本身无法读取时，`ExtraCameraProfiles` 会说明跳过它的原因。选择时按 `info` 剩余列表的序号。三通道相机忽略降维矩阵。

When opening a file, moondng checks the matrices in the main profile and any extra profile selected at capture time. It checks other profiles when you select them. If moondng repairs matrix coefficients while reading a profile, it checks the repaired matrix immediately.

打开文件时，moondng 会检查主配置和拍摄时选中的附加配置里的矩阵。其他配置在选用时检查。如果读取配置时修复了矩阵系数，moondng 会立即检查修复后的矩阵。

If the main calibration is invalid, `info` and `check` report the problem and `raw` can still extract samples. Rendering fails when it needs the invalid calibration. A valid alternative profile can still be used. A truncated extra profile (CR) is skipped with a warning. A truncated main image or an out-of-file field in the main profile still causes an error. The shared 128 MiB limit on profile tables includes the v1 gain map in the raw SubIFD.

主配置的颜色标定有误时，`info` 和 `check` 会提示原因，`raw` 仍可提取原值。显影用到错误的标定才会报错，也可选用其他有效配置。附加配置（CR）越界或截断时只跳过这一套，并给出提示。主图截断、主配置字段越界仍会报错。配置表总量上限为 128 MiB，包含 RAW 子目录中的第一版增益图。

An unusable optional table behaves like an absent one. For example, an extra profile with a damaged gain map can inherit the main profile’s gain map. The third hue/saturation map requires a usable third calibration. With three calibrations, moondng applies all three maps together or warns and omits the incomplete set. Adobe DNG SDK 1.7.1 rejects some incomplete sets that moondng can render without the maps.

可选表损坏时按缺少该表处理。例如附加配置的增益图损坏时，可沿用主配置的增益图。第三组标定可用时才读取第三张色相饱和度表。三光源配置需要三张表配套使用，缺失或损坏其中一部分时，会给出提示并忽略整组表。部分缺表样例会被 Adobe DNG SDK 1.7.1 拒绝，moondng 可以跳过这组表继续显影。

On 32 × 24 test images with a 96-byte `ProfileGainTableMap`, Adobe DNG SDK 1.7.1 ignored an unknown TIFF type. It rejected three other cases with exit code 106 (zero spacing, invalid grid dimensions and a non-finite DOUBLE). moondng recovers these three images too. In all four cases it warns and omits only the gain map.

用 32 × 24 测试图和 96 字节的 `ProfileGainTableMap` 对照时，Adobe DNG SDK 1.7.1 会忽略 TIFF 类型未知的表。间距为零、网格尺寸错误、DOUBLE 参数非有限这三例，SDK 均以 106 退出。moondng 对这三例也做了容错。四例都会给出提示，只忽略该增益图。

Use [the library import](../README.md#library-example) and decode once. The returned views share sensor samples. A PFM stores RGB float32, little-endian, last row first. `FloatImage.pixels` has the first row first.

按[示例导入库](../README.zh-CN.md#库调用示例)后，只需解码一次，切换配置会复用传感器数据。`FloatImage.pixels` 从上到下存小端 RGB float32，`pfm()` 按 PFM 约定从底行写起。

```moonbit
pub fn render_profile(data : Bytes, index : Int32) -> Bytes raise @dng.DngError {
  let photo = @dng.decode(data)
  let choice = photo.with_profile(index)
  choice.develop_float(look=true).pfm()
}
```

## Standalone DCP · 外部相机配置

`export-profile` copies the selected embedded profile by default. Both `export-profile` and `develop` accept `--camera-profile` with an exact embedded name or a zero-based index from `info`. In `develop`, an exact embedded name wins. Use `./name.dcp` if a local file has the same name. Use the Native or Wasm CLI for external files. The [Node entry point](ultra-hdr.md) supports embedded names and indices only. Use a new output path for each command.

`export-profile` 和 `develop` 的 `--camera-profile` 都接受内嵌配置的完整名称或 `info` 中从 0 开始的编号。下面从 Lumia 930 导出第 2 套配置，再用它显影。省略 `--camera-profile` 时导出 `info` 中的 `selected_profile`。内嵌配置与同目录的文件重名时，写 `./name.dcp` 选文件。外部文件请用原生或 Wasm 命令行读取。[Node 入口](ultra-hdr.md)只接受内嵌配置的名称和编号。输出路径需要尚未使用。

```sh
"$cli" export-profile "$cache/2916.dng" _build/flash.dcp --camera-profile 1
"$cli" develop "$cache/2916.dng" _build/from-file.ppm --camera-profile _build/flash.dcp --bits 16
"$cli" develop "$cache/2916.dng" _build/from-name.ppm --camera-profile Flash --bits 16
cmp _build/from-name.ppm _build/from-file.ppm
```

`@dng.export_dcp(source, index=1)` returns the DCP bytes. `@dng.decode_with_dcp(source, dcp)` appends the external profile to `meta.camera_profiles` and selects it. Use `with_profile` to switch back. The BigTIFF range APIs are `export_dcp_at` and `decode_with_dcp_at`. The original negative supplies white balance, base exposure and the calibration matrices when signatures match. A DCP may restrict use to an exact `UniqueCameraModel`. Camera profiles and an active `--icc` transform are mutually exclusive.

库接口 `@dng.export_dcp(source, index=1)` 返回 DCP 字节。`@dng.decode_with_dcp(source, dcp)` 把外部配置追加到 `meta.camera_profiles` 并选中它，之后可用 `with_profile` 切回原片配置。按范围读 BigTIFF 时用对应的 `_at` 接口。白平衡和基准曝光取自要显影的照片，签名匹配时才使用该照片的相机标定矩阵。DCP 若指定了 `UniqueCameraModel`，机型须完全相同。启用 ICC 时不能再选相机配置。

Export requires a usable color matrix. It preserves the original profile data, including copyright and model restrictions. It copies only profiles with `ProfileEmbedPolicy` 0 (the default) or 3. Policies 1, 2 and unknown codes stop export. See [DNG 1.7.1, pp. 48, 51–52](sources.md#specifications-and-runtime).

导出需要有效的颜色矩阵，保留配置数据、版权和机型限制。依据 [DNG 1.7.1 第 48、51–52 页](sources.md#specifications-and-runtime)，只有 `ProfileEmbedPolicy` 为 0（默认）或 3 时才允许复制，1、2 和未知值都会停止导出。


### SDK comparison · SDK 对照

[The independent SDK helper](../tools/dcp_sdk.cpp) reads both the DNG and the exported file. Adobe DNG SDK 1.7.1 accepted all nine DCPs and matched their rendering data to the corresponding embedded profiles. Native and Wasm exported identical bytes. In moondng, switching from embedded to exported profiles left all full-size 16-bit RGB values unchanged with `--look on`.

[SDK 对照工具](../tools/dcp_sdk.cpp) 分别读取 DNG 和导出的配置。7 款相机共 9 套配置，Adobe DNG SDK 1.7.1 的 `ParseExtended`、`IsValid` 和 `EqualData` 全部通过。原生与 Wasm 导出字节一致。在 moondng 里启用 `--look on`，使用原片配置或我们导出的文件，全分辨率 RGB16 逐值相同。SIGMA fp #7280 的复制策略为 1，命令拒绝导出。

We also rendered files rewritten by the SDK. It normalizes and rounds color matrices. The three Lumia 930 profiles changed by a mean absolute 0.58–0.61 levels out of 65535, with a peak of 70. The other six had no pixel differences. Both renders used moondng. For custom illuminants the SDK helper uses host byte order. It reverses the byte order for the other eight profiles.

另让 SDK 重写配置再交给 moondng 显影。SDK 会归一化并舍入颜色矩阵。Lumia 930 的 Generic、Flash、Indoor fluorescent 三套配置，按单通道计算的平均绝对差分别为 0.608、0.596、0.584，最大差为 41、70、34（满量程 65535）。佳能 5D III、Pixel 8 Pro、sd Quattro 的 Monochrome 和三组 HDR+ 的差均为 0。SDK 1.7.1 写 Pixel 8 Pro 的自定义光源块时使用主机字节序，强制写成相反字节序会使 SDK 自己读回失败。其余八套用相反字节序测试。

For #6757 we also compared the full 5424 × 3616 RGB16 image with `dng_validate -profile Monochrome -cs1 -16 -tif`. Across 58,839,552 channels the 95th percentile absolute difference was 1641 out of 65535, with a peak of 1680. Disabling Adobe's automatic black adjustment by setting only `DefaultBlackRender=1` in a copy of this profile reduced those values to 2 and 3. Each moondng pixel had equal R, G and B.

#6757 还与 `dng_validate -profile Monochrome -cs1 -16 -tif` 的 5424 × 3616 成片逐值比对。58,839,552 个 RGB16 通道值的绝对差，95 分位为 1641，最大 1680，满量程 65535。在副本的这套配置里只加 `DefaultBlackRender=1` 关闭 Adobe 自动黑场后，95 分位降到 2，最大 3。moondng 输出的每个像素均满足 R = G = B。

To reproduce, build `tools/dcp_sdk.cpp` as a separate C++17 executable using the include paths, defines, object files and link libraries of your local [DNG SDK 1.7.1 validator](../tools/README.md#optional-adobe-comparison). Replace `dng_validate.cpp` and its object file with the helper. Keep XMP enabled. The test needs Python and NumPy. Pass `--hdrplus "$DATA"` with the [burst cache](burst.md#12-组实拍) to include the three HDR+ samples.

复现时，在本机 [DNG SDK 1.7.1 的验证工具构建](../tools/README.md#optional-adobe-comparison) 中用 `tools/dcp_sdk.cpp` 替代 `dng_validate.cpp` 作为入口，保留 XMP，按 C++17 单独编译到 `_build/dcp_sdk`。脚本需要 Python 和 NumPy。另加 `--hdrplus "$DATA"` 时会读取[连拍样片](burst.md#12-组实拍)中的三组。

```sh
moon build cmd/moondng --target native --release
moon build cmd/moondng --target wasm --release
python3 tools/verify_raw.py --fetch-only --cache "$cache" --sample 2916 --sample 1031 --sample 7751 --sample 7280 --sample 6757
python3 tools/test_dcp.py --cache "$cache" --sdk _build/dcp_sdk
```


## Rendering order · 显影顺序

For `srgb` with `natural` or `clip`, an SDR profile with a look table or tone curve enables the look by default, including any accompanying RGB tables. The library, CLI and darkroom use the selected profile. `--look off` or `look=false` skips these three steps. Calibration, white-point clipping and camera exposure remain active. HDR profile looks, standalone RGB tables and looks on linear or PFM output require explicit opt-in. ICC selects its own path.

在 `srgb` 阶段选 `natural` 或 `clip` 时，如果当前 SDR 配置有风格表或曲线，库、命令行和暗房都会默认启用相机风格，一起使用随附的局部颜色表。用 `--look off` 或 `look=false` 可跳过这三项，色彩校准、白点限幅和相机基准曝光仍然生效。对于 HDR 配置、单独的局部颜色表、线性和 PFM 输出，需要显式开启风格。ICC 走独立流程。

1. The file's calibration signature gates the camera calibration matrices. Interpolate a pair in reciprocal temperature. For a triple, [moondng](../triple.mbt) uses distance in reciprocal megakelvin and 10,000 × Duv. Normalize inverse distances raised to 1.5, subtract 1/9 with a floor of zero, raise to 1.63 and normalize again. A coincident light gets full weight. This empirical choice also drives hue tables. Adobe defines no unique three-light kernel. Custom lights use xy directly or integrate the spectrum against the [CIE observer](sources.md).
2. Divide the largest camera-neutral component by each component to get the gains. For SDR display, cap balanced camera channels at white **before** color conversion. For extra planes without a forward matrix, project the measured neutral through XYZ and back to define a consistent clipping point. For a channel whose XYZ coefficients are all zero, retain its measured neutral. With two planes and no forward matrix, the two measurements leave one XYZ direction undetermined. For SDR with a specified illuminant, add the missing component of that white in proportion to mean balanced intensity. This preserves both measured responses. Use the forward matrix if present, otherwise invert the color transform with the applicable reduction or least-squares method. Apply the hue and saturation calibration in linear ProPhoto RGB before exposure. Limit SDR display inputs before the table regardless of the look setting.
3. Evaluate the spatial gain at baseline exposure using the active-area coordinates, even after a trim. Prefer the chosen profile's V2 map over IFD0 V2, then fall back to raw V1. Accept misplaced IFD0 V1 for compatibility. `--profile-gain off` disables this stage. User exposure scales the result.
4. Apply the enabled look table in ProPhoto RGB, limiting SDR display channels again after exposure. Then apply the negative baseline adjustment below and any enabled natural cubic profile curve. Both map the smallest and largest channels and interpolate the middle one. Finally apply the enabled RGB tables. Profile tables take precedence over IFD0. Same-name masks combine by maximum coverage. An empty name covers the background. Both weighted sum and sequential composition are supported.
5. Apply user brightness and saturation. Skip the additional natural tone curve for a profile curve, an ICC transform or output-referred XYZ. Integer exports clip at the output. Float output preserves out-of-range color values that reach this stage. It cannot recover clipped sensor samples. HDR profile processing follows the tag-specific encodings and extends the last curve slope. It does not produce a display-specific HDR signal.

1. 相机校准矩阵只在签名匹配时生效。双光源按倒色温插值。三光源同时看色温和色偏，越接近拍摄白点的标定占比越大。矩阵和色相表用同一组权重。三光源的具体权重是本项目的经验算法。自定光源可直接给出 xy，也可用 CIE 标准观察者对光谱积分。
2. 用相机中性值的最大分量除以各分量，算出各通道增益。SDR 显示先对做过白平衡的相机通道限幅，再转颜色。超过三个通道且没有前向矩阵时，将实测中性值投影到 XYZ 再映回相机，确定能还原成白色的限幅点。XYZ 系数全为零的通道保留实测中性值。双通道且没有前向矩阵时，两个测量值无法唯一确定 XYZ。若给出了白点，SDR 显示按两个平衡通道的平均亮度补回白点缺失的分量，保持相机测到的两个值不变。优先用前向矩阵，否则反解颜色变换，按需使用降维矩阵或最小二乘法。曝光前在 ProPhoto RGB 里校正色相和饱和度。无论风格开关如何，SDR 显示都先限幅再查表。
3. 在基准曝光下计算局部增益，裁边后仍用有效区坐标。优先使用当前配置中的第二版增益表，其次是 IFD0 第二版，最后才看 RAW 目录第一版，也兼容放在 IFD0 的第一版。用户调曝光不改变查表位置。
4. 若使用风格表，曝光后在 ProPhoto RGB 中查表，SDR 显示在查表前再次限幅。随后按下文处理负基准曝光，再使用启用的相机曲线。两条曲线都只映射最小与最大通道，中间通道保持相对位置。最后使用启用的局部颜色表。配置内的颜色表优先于 IFD0。同名蒙版取最大覆盖率，空名称用于背景，可按权重求和或依次合成。
5. 最后调整亮度、饱和度。相机曲线、ICC 或已有输出色调的图像会跳过额外的自然曲线。浮点导出保留到达输出端的负值和超白值，无法找回传感器已截断的信号。HDR 配置按不同标签进行编码与还原，曲线终点之外按末端斜率延伸。网页仍显示 SDR。

### White point and table limits · 白点和查表边界

For SDR display with two or three illuminants, moondng first maps D50 (x = 0.3457, y = 0.3585, Y = 1) through each `ColorMatrix`. If the largest response is positive and outside 0.99–1.01, it divides that matrix by the response. This keeps an arbitrary scale factor from changing the mix, including when solving for the white point. The tolerance follows Adobe DNG SDK 1.7.1. moondng keeps double precision instead of rounding the coefficients to four decimals. Single-illuminant selection and linear output use the original coefficients.

双光源和三光源的 SDR 显影先用同一个 D50 白点（x = 0.3457，y = 0.3585，Y = 1）分别计算各组颜色矩阵的响应。如果最大通道为正且不在 0.99–1.01 内，就用它除这组矩阵的每个系数。这样反求白点、插值时，某组矩阵整体偏大不会额外增加它的权重。容差沿用 Adobe DNG SDK 1.7.1 的做法，系数保留双精度，不舍入到四位小数。单光源模式和线性输出仍使用文件中的系数。

When both `AsShotNeutral` and `AsShotWhiteXY` are absent, moondng uses D55 (x = 0.3324, y = 0.3474), following the SDK. On the inverse color-matrix path, it limits each Bradford cone response ratio from D50 to the source white to 0.1–10. This keeps very warm whites usable even when the short-wave response crosses zero.

拍摄白平衡的两个标签都缺失时，moondng 和 SDK 一样选用 D55（x = 0.3324，y = 0.3474）。反解颜色矩阵时，从 D50 到拍摄白点的三个 Bradford 锥体响应比各自限在 0.1–10。这样即使极暖白点的短波响应降到零以下，仍能计算色适应。

The linear/sRGB encoding tags for hue/saturation and look tables apply only with multiple value planes. A single-plane HDR look table works on linear values and can preserve values above 1. RGB tables use trilinear interpolation. The [profile checks](../tools/audit_profiles.py) account for differences from Adobe SDK 1.7.1 in RGB interpolation, single-plane HDR looks, HDR curve extrapolation and automatic black rendering.

色相饱和度表和风格表只有在明度层数大于 1 时才使用线性或 sRGB 编码标签。单层 HDR 风格表直接处理线性值，可以保留大于 1 的亮度。RGB 表采用三线性插值。[配置对照](../tools/audit_profiles.py)分别核对两端在 RGB 插值、单层 HDR 风格表、HDR 曲线外推和自动黑场上的不同处理。

### Negative camera exposure · 负基准曝光

DNG 1.7.1 defines the meaning of `BaselineExposure` but leaves the display curve to the renderer. We [measured](verification.md#显影白点与基准曝光) the following behavior with Adobe `dng_validate` 1.7.1 (2835). For negative effective camera EV, including the selected profile offset, use `s = 2^EV` and the following SDR mapping on 0 ≤ x ≤ 1.

```text
y = s × x + (1 − s) × max(0, (x − 0.25) / 0.75)²
```

Shadows scale linearly up to 0.25 and white stays at 1. Positive baseline exposure, manual EV and the baseline in linear, PFM and HDR profile paths use linear gain. When reducing an image, limit each source pixel at camera white before averaging. Optional Bayer highlight recovery can retain estimated green above camera white when lowering exposure. It cannot reconstruct a region with all channels saturated.

DNG 1.7.1 规定了 `BaselineExposure` 的含义，显示曲线由显影器决定。上式来自对 Adobe 工具的[实测](verification.md#显影白点与基准曝光)。相机基准曝光加上所选配置的偏移后若为负，SDR 显示在 0.25 以下等比例压暗，往上平滑过渡，白色仍为 1。正基准曝光、用户手动曝光以及线性、PFM、HDR 配置中的基准曝光都用线性增益。缩小时，先按相机白点逐像素限幅，再求平均。可选的 Bayer 高光恢复可在减曝光时保留超过白点的绿色估计值。所有通道都已饱和时无法找回原始亮度。

Hue/saturation and look tables accept two dimensions (one value layer), SHORT dimensions and rows that omit the zero-saturation entry. The omitted entry uses the first colored neighbor’s hue shift and saturation scale. Unknown encoding values such as 9 select linear encoding. Trailing bytes after a complete gain map or RGB table are ignored.

色相饱和度表和风格表若只写两维，明度层数按 1 处理。维数也接受 SHORT。每行省略的零饱和度节点沿用相邻第一个有色节点的色相偏移和饱和度倍率。编码值为 9 等未知值时按线性编码处理。增益图或 RGB 表数据完整时，忽略末尾的多余字节。

At zero saturation, a HueSatMap or LookTable must preserve brightness. A finite, nonnegative value scale other than 1 at these entries is reset to 1. This is reported once per affected table. All other entries retain their stored values. See the [SIGMA sd Quattro comparison](verification.md#额外相机回归).

色相饱和度校准表和风格表都应保持灰色的亮度。仅在饱和度为零且亮度倍率为有限非负数时，把非 1 倍率修正为 1，每张受影响的表提示一次，其他节点保持原值。参见 [SIGMA sd Quattro 实测](verification.md#额外相机回归)。

## ICC and limits · ICC 和边界

- `--icc as-shot` and `--icc current` select the input transform stored by the camera or an editor. The optional pre-matrix acts on camera samples in file order. The transform produces D50 XYZ or Lab, then linear sRGB. This replaces camera white balance, baseline exposure, local profile gain and look. Use the final stage without a named profile, white balance override, single illuminant or highlight recovery. User exposure remains available.
- Supported ICC v2/v4 inputs include gray TRC, RGB matrix/TRCs and A2B0 via mft1, mft2 or mAB. A floating-point-only D2B0 transform is unsupported. `info.icc_warnings` reports unsupported or malformed ICC data. The default DNG path and the other valid ICC profile remain available. Selecting a broken profile explicitly fails. An out-of-file TIFF payload is always an error.
- Up to 64 embedded profiles, 128 MiB of combined table and ICC payload, one million HSV entries per table, 65,536 curve knots and 4,194,304 gains. Decoding checks the semantic masks referenced by any profile, even with the look disabled. `info` does not decompress mask pixels. Use [extract](auxiliary-images.md) to export a standalone or aligned mask.
- `default_black_render` is a rendering hint. moondng reports it and applies no extra automatic flare subtraction. The sensor's black level is still subtracted. Group name, copyright, embedding policy and maximum output hint are metadata. The library does not redistribute profiles separately.

使用 `--icc as-shot` 或 `--icc current` 时，按文件通道顺序应用对应的前置矩阵和 ICC，再从 D50 XYZ 或 Lab 转到线性 sRGB。它接管相机白平衡、基准曝光、局部增益和风格。只用于成片阶段，不能同时指定相机配置、手调白平衡、单光源或高光修复，仍可调整曝光。支持 ICC v2/v4 的灰度、RGB 矩阵加曲线、三种 A2B0 查表路径。仅有浮点 D2B0 或内容损坏的 ICC 配置会在 `info.icc_warnings` 中给出原因，显式选择它会报错。默认 DNG 显影和另一份完好的配置仍可使用。TIFF 字段指向文件范围外仍会直接报错。

最多 64 套内嵌配置，查表与 ICC 数据合计最多 128 MiB。每张 HSV 表最多 100 万个节点，每条曲线最多 65,536 个点，单张局部增益表最多 4,194,304 个值。解码时会检查所有配置引用的蒙版，关闭风格也一样。`info` 不解压蒙版像素。用 [extract](auxiliary-images.md) 可导出独立蒙版或对齐后的蒙版。黑色渲染策略、分组、版权、嵌入策略和最大输出提示通过元数据提供。引擎仍会扣除传感器黑电平，没有额外的自动杂散光扣除。

[Run the checks · 复现](../tools/README.md#camera-profiles) · [Measured results · 实测](verification.md#相机配置与颜色) · [Sources · 来源](sources.md)
