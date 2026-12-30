# Camera look · “相机”按钮

[Camera in the darkroom](guide.md#offline-darkroom) · [暗房里的“相机”按钮](guide.zh-CN.md#在浏览器里使用暗房) · [外部相机配置 / DCP](camera-profiles.md#standalone-dcp--外部相机配置)

This product includes DNG technology under license by Adobe.

`moondng camera-look INPUT.dng` prints one editable preset as JSON or `null`
when there is no reliable match. A photo that already looks like its preview
gets the default settings. An unreadable RAW fails with a nonzero exit status.
The preset describes this shot, so two photos from one camera can produce
different settings.

`moondng camera-look INPUT.dng` 输出这张照片的调整参数。默认效果本来就接近预览时，
输出的就是默认参数。没有可信结果时输出 `null`，RAW 读不出来时以非零状态退出。
同一台相机拍的两张照片也可能得到不同的参数。

## 怎样从预览估计参数

1. `Metadata::camera_preview` 只查目录和文件头，挑最大的可用主预览。它需要彩色图像，
   短边至少 96 像素，允许旋转后宽高比相差至多 10%。通常先把 sRGB 参考图缩到
   长边不超过 720 像素。如果最大的预览是 JPEG XL，点「相机」或运行命令时，会优先选
   长边至少 720 像素的最小彩色主预览。两张图的宽高比要一致（允许缩放和旋转后有
   一像素的舍入误差），预览设置摘要要相同或都缺省。如果选中的 JPEG XL 小图长边
   不超过 1024 像素，两端都用它的原尺寸。暗房可以直接复用打开时显示过的小图，
   最多保留 3 MiB 的 RGB 像素。小图解码或颜色转换失败时，再试最大的预览。
   部分带镜头校正或线性化处理的 RAW 在打开时就会缓存 JPEG 参考图。
   所有候选都失败时保留原有调整。
2. 命令行和暗房都用拍摄时的白平衡，按原图长边除以 1280 后向上取整的步长
   对整张 RAW 取样。暗房优先复用步长相同的完整概览。步长不同时，部分线性化
   或带镜头校正的照片会在生成概览时备好第二张网格。镜头校正只做一次，
   从同一行校正后的像素分别累加显示和拟合所需的网格。
   窗口大小、缩放、裁剪和已有的调整都不影响预设 JSON。
   导出时若用了不同的显影采样，两份 JPEG 的像素仍可能略有差别。
3. 把默认显影缩到长边 144 像素，和预览各分成 24 × 24 块。用块的明度相关性
   在八种旋转和镜像中挑方向。画面太平、彩色块少于 2.5% 或相关性不超过 0.76
   就放弃。
4. 用四分之三的块做阻尼最小二乘，减小异常块的权重。先调曝光、亮度、对比度、
   黑色、饱和度和可用的白平衡，再按需试阴影、高光、曲线和混色器。
   余下四分之一检查取整后的参数。误差须减少超过 10% 且超过 0.8 个拟合单位。
   这里用 D65 Lab 明度加压缩过的色度。初始误差不高于 2 就不再拟合，直接用默认参数。
5. 在长边 192 像素上用 CIEDE2000 逐个检查混色器的八个色相段。按预览的 OKLab
   色相分组，色度至少 0.04 且该组占全图至少 0.3% 才计入。每个计入的色相段
   都得改善。可以撤掉全局饱和度调整或只试混色器。
   如果这些尝试都失败，但单用混色器已通过留出检查，且只有一个占全图不到 1% 的
   色相段未改善（红、橙、黄除外），依次将该段的三项调整缩至原值的一半、四分之一、
   零。取第一个通过全部检查的结果。都没通过时，初始误差低于 3.2 就用默认参数，
   否则返回空值。大多数拟合成功的照片，剩余误差都比 3.2 小。

## How the fit works

1. `Metadata::camera_preview` checks directories and headers for the largest usable primary
   color preview. Its short edge must be at least 96 pixels and its aspect ratio must agree
   within 10% after rotation. Normally the sRGB reference is reduced to at most 720 pixels
   on the long edge.
   If the largest preview is JPEG XL, the command and the Camera button first try the
   smallest primary color preview with a long edge of at least 720 pixels. The aspect
   ratios must match within one pixel after scaling and rotation. Preview settings digests
   must match or both be absent. Both paths use a selected JPEG XL copy at its stored
   size if its long edge is at most 1024 pixels. This lets the studio reuse the image
   displayed during loading, retaining at most 3 MiB of RGB pixels. If decoding or color
   conversion fails, try the largest preview. The studio caches a JPEG reference at open
   for some RAWs with lens correction or linearization. If no candidate works, the edits
   stay unchanged.
2. The CLI and studio sample the entire as-shot RAW with a step of `ceil(long_edge / 1280)`.
   The studio can reuse a full-frame overview at that step. For expensive lens corrections
   it can accumulate the display and fitting grids independently from the same corrected
   rows. Window size, zoom, crop and prior edits have no part in the preset JSON. Different
   sampling during subsequent development can still cause small differences in exported pixels.
3. Compare a 144-pixel-long default render and the preview on a 24 × 24 grid of mean colors.
   Pick the best of eight orientations by lightness correlation. Skip flat scenes, fewer
   than 2.5% colored patches and correlation at or below 0.76.
4. Damped least squares fits three quarters of the patches, downweighting outliers. Start
   with exposure, brightness, contrast, blacks, saturation and, when available, white balance.
   Try shadows, highlights, curves and the mixer as needed. Score rounded settings on the
   remaining quarter. The error uses weighted D65 Lab with compressed chroma. It must fall
   by both more than 10% and more than 0.8 in those units. A photo that starts at 2 or below
   keeps the default settings without a fit.
5. At a long edge of 192 pixels, check CIEDE2000 for each of the eight mixer hue bands.
   Use preview pixels of OKLab chroma ≥ 0.04 and require each counted band to cover ≥ 0.3%
   of the frame. Every counted band must improve. The fitter can drop the global saturation
   change or try the mixer alone. If all attempts fail but the mixer alone passes the holdout
   and misses just one band covering less than 1% of the frame (excluding red, orange and
   yellow), retry its three adjustments at half, quarter and zero strength, in order.
   Return the first result that passes all checks. If none does, a photo that started below
   3.2 keeps the default settings and any other match is declined. Most successful fits end
   up below that error.

## Measurements · 实拍复测

| Photos / 照片 | Candidates / 有候选 | Improved / 改善 | Close already / 本来就接近 | Null / 放弃 | Median ΔE00 / 中位数 | Median drop / 降幅中位数 | Hue bands better / same / worse · 色相段改善 / 持平 / 变差 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 60 shots (44 phone, 16 camera) / 手机 44 张、相机 16 张 | 59 | 48 | 7 | 5 | 5.812 → 2.311 | 58.63% | 155 / 40 / 0 |
| 15 extra phone shots / 另测手机 15 张 | 15 | 11 | 2 | 2 | 7.414 → 2.668 | 60.10% | 45 / 11 / 0 |

将命令行输出重新读回，按同一网格渲染默认版和调整版，长边 720。参考图由完整
机内预览缩到 720。三张图再用 Pillow Lanczos 缩到长边 192，由 Little CMS 2 算
D50 Lab 下逐像素 ΔE00 的全图均值，越低越接近预览。每张先算 `100 × (1 − 调整后 / 默认)`
再取中位数。本来就接近的和放弃的都沿用默认值，降幅计零。主样本中有一张构图不符，
目录检查就跳过了，参考图仅用于计分。其余 4 张在拟合阶段放弃。另有 6 张无可用预览的对照全部返回空值，
未计入表中。把空值统一记成 `null` 并去掉行尾换行后，81 份原生命令行输出与暗房的
Wasm、Wasm GC 两种引擎逐字节相同。

Replay the CLI JSON at the same sampling step for both the default and adjusted 720-pixel
renders. Use the full embedded preview reduced to 720 as the reference. Resize all three to
a long edge of 192 with Pillow Lanczos and average per-pixel ΔE00 in D50 Lab using Little
CMS 2. Lower means closer to the preview. Take the median of `100 × (1 − adjusted / default)`
across photos, counting unchanged settings as zero improvement. One of the 60 failed the framing
check and its reference was used only for scoring. Another 4 were declined during fitting.
Six further controls without a usable preview all returned `null` and are excluded from
the table. On all 81 inputs the native CLI and both studio engines (Wasm and Wasm GC)
agreed byte for byte after representing empty results as `null` and stripping the CLI newline.

**局部仍可能变差。** 把主样本 60 张的计分图各分成固定的 10 × 10 块，6,000 块中有
170 块色差升高，分布在 21 张照片里。[CC0 样片 1797](../tools/samples.tsv)（Leica Q）
全图均值从 6.91 降到 5.32，仍有 2 块变差，单独量船头上方的水面则从 4.51 升到 5.69。

**Local errors can grow.** On a fixed 10 × 10 grid per photo, 170 of 6,000 blocks across
21 of the 60 photos got worse. On CC0 sample 1797 (Leica Q), the frame mean fell from
6.91 to 5.32, yet two blocks got worse and the mean error for a separate crop of water
above the bow rose from 4.51 to 5.69.

| 十块平均 ΔE00 / Mean ΔE00 of ten blocks | 变化中位数 / Median change | 变差 / Worse | 增幅中位数、最大值 / Median, max rise |
| --- | ---: | ---: | ---: |
| 每版各取误差最大的十块 / Highest errors in each version | −3.797 | 0/60 | — |
| 按同一位置取增幅最大的十块 / Largest increases at paired locations | −0.292 | 11/60 | +0.477, +1.218 |

## Reproduce · 复跑

From the repository root / 在仓库根目录运行

```bash
python3 tools/camera_regions.py
python3 tools/verify_raw.py --cache "$HOME/.cache/moondng" --fetch-only --sample 1797
moon build --release --target native -j 1 cmd/moondng
_build/native/release/build/cmd/moondng/moondng.exe camera-look "$HOME/.cache/moondng/1797.dng"
moon test --target all -j 1 camera_preview_wbtest.mbt
moon test --target all -j 1 edit/camera_look_wbtest.mbt
```

<details>
<summary>Grid, whole frame and water on 1797 · 复算分块、1797 全图和水面色差</summary>

[逐张数据](../tools/camera_regions.tsv)含每张的变差块占比（`worse_pct`）。[脚本](../tools/camera_regions.py)
按长边 192 的图横纵各以 `floor(i × 边长 / 10)` 为界，先算块内逐像素均值。变化为调整后减默认，
大于零就计为变差。`worst10` 每版各自排序，`rise10` 按同一块的变化从高到低取十块。
水面另取 720 × 480 图左上角起算的 `[360,450) × [240,320)`。

The [per-photo table](../tools/camera_regions.tsv) includes the percentage of blocks that
got worse (`worse_pct`). The [script](../tools/camera_regions.py) splits each axis at
`floor(i × length / 10)` on the 192-pixel scoring image and averages pixel errors per block.
Positive changes (adjusted minus default) count as worse. `worst10` ranks each version
separately. `rise10` takes the ten highest signed changes at matching locations.
The water crop is `[360,450) × [240,320)` from the top left of the 720 × 480 images.

10 组沿用已有图，另 50 组用 `b3c7cf9` 离线重放，预设 JSON 和三张 PPM 的 SHA-256 全部与旧记录
相同。表中三列哈希对应默认、参考、调整版缩到计分尺寸后的逐行 RGB8 字节，不含文件头。
数字编号可查 [CC0 原片哈希](../tools/audit_display.tsv)，`local-*` 原片不分发。

We reused 10 saved sets. For the other 50, replay at `b3c7cf9` matched all four recorded
SHA-256 hashes (preset JSON and three PPM files). The table hashes the default, reference
and adjusted images **at scoring size**, in row-major RGB8 order without headers.
Numeric IDs have [CC0 DNG hashes](../tools/audit_display.tsv). The `local-*` inputs are
not distributed.

Run in Bash from a Git checkout with MoonBit, Python 3, Pillow, a C compiler, pkg-config and
Little CMS 2 development files (measured with Pillow 13.0.0 and Little CMS 2.20).
This measures the committed version in a temporary directory.
The last two lines are the frame and the crop, in that order.

在 Git 仓库根目录用 Bash 运行。需要 MoonBit、Python 3、Pillow、C 编译器、pkg-config
和 Little CMS 2 开发文件（本次使用 Pillow 13.0.0 和 Little CMS 2.20）。
在临时目录测当前提交，最后两行依次输出全图和水面色差。

```bash
(
set -eu
cache="$HOME/.cache/moondng"
python3 tools/verify_raw.py --cache "$cache" --fetch-only --sample 1797
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
git archive HEAD | tar -xf - -C "$work"
cd "$work"
mkdir replay
cat > replay/moon.pkg <<'PKG'
import {
  "molang163/moondng" @dng,
  "molang163/moondng/edit",
  "molang163/moondng/internal/output",
  "moonbitlang/core/async/fs",
  "moonbitlang/core/env",
  "moonbitlang/core/json",
  "moonbitlang/core/encoding/utf8",
}
supported_targets = "native"
pkgtype(kind: "executable")
PKG
cat > replay/main.mbt <<'MBT'
///|
async fn main {
  let args = @env.args()
  let data = @fs.read_binary(args[1])
  let raw = @dng.decode(data)
  let plain = @edit.Edits::new()
  let parsed = @json.parse(@fs.read_text(args[2]))
  let edits = if parsed is Null { plain } else { @edit.Edits::parse(parsed) }
  let (w, h) = raw.scene_size()
  let step = (w.max(h) - 1) / 1280 + 1
  let tile = raw.scene(step~)
  let scene = @edit.Scene::new(tile.width, tile.height, tile.data, step=step.to_double())
  let scale = (720.0 / w.max(h).to_double()).min(1.0)
  let width = (w.to_double() * scale).round().to_int()
  let height = (h.to_double() * scale).round().to_int()
  async fn render(name : String, e : @edit.Edits) -> Unit {
    let photo = @output.photo(raw, e)
    let maps = @edit.Analysis::deferred(scene, photo)
    let view = @edit.Renderer::new(photo, maps, scene, width, height, scale~)
    let rgb = view.render(e).bytes()
    @fs.write_binary(name, @utf8.encode("P6\n\{width} \{height}\n255\n"), create_mode=CreateOrTruncate)
    @fs.write_binary(name, rgb, append=true)
  }
  render("base.ppm", plain)
  render("fit.ppm", edits)
  if raw.meta.camera_preview(data) is Some(index) {
    let camera = @dng.decode_auxiliary(data, index~).develop()
    @fs.write_binary("camera.ppm", camera.ppm(), create_mode=CreateOrTruncate)
  }
}
MBT
moon build --release --target native -j 1 cmd/moondng replay
_build/native/release/build/cmd/moondng/moondng.exe camera-look "$cache/1797.dng" > preset.json
_build/native/release/build/replay/replay.exe "$cache/1797.dng" preset.json
python3 tools/camera_regions.py --check 1797 base.ppm camera.ppm fit.ppm

cc -O2 -x c - -o score $(pkg-config --cflags --libs lcms2) <<'C'
#include <lcms2.h>
#include <stdio.h>
int main(void) {
  cmsHPROFILE rgb = cmsCreate_sRGBProfile(), lab = cmsCreateLab4Profile(NULL);
  cmsHTRANSFORM t = cmsCreateTransform(rgb, TYPE_RGB_8, lab, TYPE_Lab_DBL,
                                      INTENT_RELATIVE_COLORIMETRIC, cmsFLAGS_NOOPTIMIZE);
  if (!t) return 1;
  unsigned char raw[9];
  cmsCIELab p[3];
  double a = 0, b = 0;
  int n = 0;
  while (fread(raw, 1, 9, stdin) == 9) {
    cmsDoTransform(t, raw, p, 3);
    a += cmsCIE2000DeltaE(p, p+1, 1, 1, 1);
    b += cmsCIE2000DeltaE(p+2, p+1, 1, 1, 1);
    ++n;
  }
  if (!n) return 1;
  printf("%.2f -> %.2f\n", a/n, b/n);
}
C
python3 - <<'PY'
from PIL import Image
import subprocess
images = [Image.open(name + ".ppm") for name in ("base", "camera", "fit")]
images[1].thumbnail((720, 720), Image.Resampling.LANCZOS)
assert all(im.size == (720, 480) for im in images)
for sample in (lambda im: im.resize((192, 128), Image.Resampling.LANCZOS),
               lambda im: im.crop((360, 240, 450, 320))):
    a, b, c = (sample(im).tobytes() for im in images)
    triples = b"".join(a[i:i+3] + b[i:i+3] + c[i:i+3] for i in range(0, len(a), 3))
    subprocess.run(["./score"], input=triples, check=True)
PY
)
```

</details>
