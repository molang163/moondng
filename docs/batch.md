# 把暗房里的调整套到一批 DNG

仓库自带一张适马 fp 原片和一份从暗房保存的[参数](../examples/light.moondng.json)。在仓库根目录运行下面的命令，得到 `_build/photos/7280.jpg`。这张照片加了 0.8 档曝光，长边 1600 像素，JPEG 质量 92。

```sh
moon build --release --target native cmd/moondng
cli=_build/native/release/build/cmd/moondng/moondng.exe
"$cli" batch examples _build/photos --recipe examples/light.moondng.json
```

## 保存自己的参数

用同一版本的离线暗房打开一张 DNG，调好后打开「导出照片」，选好格式和大小。在这个分支上，保存参数的入口是浏览器控制台里的 `window.moondngSaveRecipe()`。调用成功会下载一个 `.moondng.json` 文件，并返回 `true`。配方支持普通 JPEG、PNG 和 PPM。还没打开照片、正在导出，或选择了原值、DNG 或 HDR JPEG 时，返回 `false`。界面按钮待接入。

把下载的文件放在方便找到的位置。比如保存为 `sunset.moondng.json` 后，可以对整个目录应用一次。

```sh
"$cli" batch "原片" "成片" --recipe sunset.moondng.json
```

- 只处理输入目录这一层的非隐藏 DNG，扩展名不区分大小写。按文件名排序，成功一张就打印一个路径。输出沿用原文件名，换成 `.jpg`、`.png` 或 `.ppm`。网页有时会用拍摄时间替换纯数字文件名。
- 输出目录不存在时自动创建。已存在的成片不会覆盖。坏片、失效链接或同名冲突会逐张报错，后面的照片仍会处理。全部成功返回 0，有文件失败或目录无法读取返回 1，命令用法或参数内容有误返回 2。重跑时请换一个输出目录。
- 一份参数只记录当前照片的调整和导出设置。裁切和局部蒙版也会按相对位置套用，主体位置不同的照片最好先清除这两项。黑白传感器会忽略全局色彩调整，三通道以外的相机保留原白平衡。每张 JPEG 的拍摄信息来自它自己的 DNG。

## 为什么能对上

局部明暗和噪声估计会用到打开照片时的概览图，JPEG 的重启间隔又与图带高度有关。因此参数里也保存了当时的取样范围和触屏模式。命令行按每张原片的尺寸重新计算取样步长，与暗房共用裁切、显影、图带和编码代码。处理完一张才读下一张，输出按图带写到临时文件，完成后才改成最终文件名。

在仓库样片上，桌面参数得到 354075 字节的 JPEG，触屏参数得到 354078 字节。各自与同一版本暗房的下载文件逐字节一致。比较时请使用同一份参数。不同的取样范围、编辑位置或软件版本都可能改变文件。

## 复测

先安装 [暗房测试依赖](../.github/requirements-studio.txt) 和 Playwright 的 Chromium。以下测试离线打开网页，实际调整曝光、白平衡、细节、裁切、镜像和径向蒙版，保存参数和成片。它还会重开文件、把彩色照片的调整粘贴到黑白照片，并将六份下载与两个命令行的输出逐字节比较。

```sh
moon build --release --target native,wasm cmd/moondng
python3 studio/build.py _build/darkroom.html
python3 tools/test_cli.py _build/native/release/build/cmd/moondng/moondng.exe
python3 tools/test_batch.py --html _build/darkroom.html \
  --cli _build/native/release/build/cmd/moondng/moondng.exe \
  --cli _build/wasm/release/build/cmd/moondng/moondng.wasm
```
