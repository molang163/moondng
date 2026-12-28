# 在 JavaScript 里打开 DNG

在仓库根目录用 MoonBit 和 Node.js 构建一次。第一次构建要先用 `moon update` 准备好项目依赖。

```sh
node js/build.mjs
node js/examples/convert.mjs examples/7280.dng node.png
python3 js/examples/convert.py examples/7280.dng python.png
```

双击 `_build/js-api/drop.html`，拖入一张 DNG 或点「选择文件」。这个 HTML 包含解码器和 Worker，拷到别的电脑上也能断网打开。示例源码在 [examples](examples)，HTML 要用构建出的版本。

Node 和 Python 两个例子都会生成 PNG，遇到同名文件就报错。Python 用标准库启动本机的 Node 进程，直接复用同一个 JS 文件。这样不用另装 Python 包、Wasm 运行时或原生扩展，代价是每次转换都要启动 Node。一次处理很多文件时，可以在同一个 Node 进程里逐张调用。

## 接入自己的项目

复制 `_build/js-api/moondng.mjs` 和同目录的 `moondng.d.mts`，两者放在一起。运行时只需要前者。模块只导出 `open` 和 `DngError`。完整类型和范围见 [声明文件](moondng.d.mts)，类型示例用 TypeScript 5.9 检查。

```js
import { open, DngError } from "./moondng.mjs";

function thumbnail(bytes) {
  try {
    const file = open(bytes);
    console.log(file.info.model, file.info.width, file.info.height);
    return file.develop({ exposure: 0.5, temperature: 5200, maxSize: 800 }).png();
  } catch (e) {
    if (e instanceof DngError) console.warn(e.code, e.message);
    throw e;
  }
}
```

- `open(bytes)` 接受 `Uint8Array`、Node 的 `Buffer` 或 `ArrayBuffer`。它会复制输入并读文件头。`info` 的宽高已经考虑默认裁切、像素比例和方向。没有记录的拍摄参数会省略。
- `preview()` 取最大的主预览，缺少渲染预览时再找缩小的 RAW，都没有就返回 `null`。能独立打开的单段 JPEG 保留原字节和编码尺寸，不额外写入外层 TIFF 方向。需要拼接、补表、裁边或其他处理的预览会显影成 PNG。可以直接用 `new Blob([preview.bytes], { type: preview.type })`。
- `raw()` 返回独立的原值副本。16 位以内的整数用 `Uint16Array`，较宽的整数用 `Uint32Array`，浮点样本用 `Float32Array`。行内按像素、通道排列，未旋转。CFA 行按 DNG 马赛克起点排列。重复黑电平不含逐行逐列修正。黑白电平属于线性化之后的值域，例如示例照片的原始码只有 8 位，白电平却是 4095。
- `develop()` 给出与命令行默认显影相同的 sRGB。可设曝光档数 `exposure`、色温 `temperature`、色调 `tint`、饱和度倍数 `saturation` 和位深 `bits`。默认 8 位，可用 `new ImageData(image.rgba(), image.width)`。16 位图用 `Uint16Array`。两种图的 `pixels` 都是 RGB 交错排列，`png()` 会保存修改过的像素。
- `maxSize` 是长边上限。大图按能满足上限的最小整数步长在场景阶段缩小，再做显示颜色和色调变换。1920×1080 设为 256 会得到 240×135。它仍需解码整张传感器，适合快速预览。缩小时只有三色相机可以改白平衡。
- `DngError.code` 用 `invalid` 表示损坏或无效的输入，`unsupported` 表示暂不支持的特性，`invalid_option` 表示调用参数错误。像素解码延迟到第一次 `raw()` 或 `develop()`，因此读取文件头和后续调用都可能报错。

所有方法都是同步的。大图放在 Worker 里处理，用可转移缓冲区把结果传回页面。一个 `Dng` 对象会保留输入和已解码的样本，处理完就释放引用。只想浏览文件夹时，先试 `preview()`，可以省去主图解码。

## 套用暗房参数

在暗房点「保存参数」，得到完整的 `.moondng.json` 文件。把文件内容当字符串传给 `recipe`，也可以直接试仓库里的 [示例参数](../examples/light.moondng.json)。

```js
import { readFileSync } from "node:fs";
import { open } from "./_build/js-api/moondng.mjs";

const file = open(readFileSync("examples/7280.dng"));
const recipe = readFileSync("examples/light.moondng.json", "utf8");
const image = file.develop({ recipe });
console.log(image.width, image.height, image.bits); // 1600 900 8
```

这里和命令行 `batch` 共用裁切、采样、降噪和分段显影。返回值仍是 RGB 图像，按参数文件的长边和位深输出。保存为 JPEG 的配方会取压缩前的像素，`image.png()` 仍然生成 PNG。配方缺字段、版本不支持，或与曝光、位深、尺寸等选项同时传入，都会抛出 `invalid_option`。

## 复跑对照

准备好仓库的 [浏览器测试依赖](../.github/requirements-studio.txt) 和 Chrome 或 Playwright Chromium 后运行。可用 `--browser` 指定可执行文件。

```sh
moon build --release --target native cmd/moondng
node js/build.mjs
npx --yes --package=typescript@5.9.3 tsc --strict --noEmit --module nodenext --target es2022 js/test-types.mts
python3 tools/test_js_api.py --cli _build/native/release/build/cmd/moondng/moondng.exe
```

检查脚本自带合成样片，另用仓库里的 SIGMA fp 实拍对比 Node、Python 和断网 Chromium 画布的每个像素。TypeScript 仅用于开发检查。
