# 暗房工作原理 · Inside the darkroom

[离线版用法](guide.zh-CN.md#在浏览器里使用暗房) · [Build and use the studio](guide.md#offline-darkroom)

## 从文件到首图

[页面](../studio/app/)由 MoonBit 编译成 JavaScript。[显影引擎](../studio/engine/)在浏览器的 Worker 中运行。触屏设备用普通 Wasm 控制内存，桌面用 Wasm-GC。网站只下载和缓存当前设备需要的引擎。[桥接脚本](../studio/worker.js)读本机文件、交接缓冲区。单文件版把脚本、样式、两种引擎和可选样片放在同一个 HTML 里，打开时无需联网。

[网站](../studio/site-head.html)先显示首页，同时请求界面脚本和引擎。脚本到达之前，选好或拖入的照片会先留在页面里，引擎就绪后自动打开。连接中断时，页面会重新下载缺少的脚本或引擎。引擎运行后才安装 Service Worker，避免和首次下载抢带宽。从 0.5.2 升级时，先关掉本站的所有标签页，再重新打开。后续更新可以自动刷新尚未操作的首页。打开着照片时不会刷新。[构建脚本](../studio/build.py)缩短编译器生成的长名字，让不会同时使用的局部变量共用位置，计算过程不变。

1. 如果 DNG 里有内嵌预览，暗房先用它占位。触屏设备优先选长边达到 1000 像素的最小预览。对于长边超过 2048 像素的三通道基线 JPEG，暗房只用每个 8×8 块的直流系数生成小图。读到 RAW 并生成预览后才能开始调整。
2. 解码器用完整文件校验目录、块位置和压缩头。对于有多个图块或条带的主图，Worker 按原偏移读取各自的文件切片。[块调度](../studio/engine/blocks.mbt)把相邻的小条带合并到一次读取，保留各自的索引、样本类型和 SOF3 超范围计数。按索引拼好所有块后才发布主图。
3. 缩小的拜耳预览合并相邻感光点。看实际像素时，暗房按可见区域取全分辨率数据。拜耳照片在 1:1 和超过原尺寸一半的导出中使用 AHD。CLI 和暗房共用相机颜色变换。
4. 在触屏上拖动滑杆时，暗房先按一半或三分之一的宽高预览，按最近几帧的耗时调整。松手后恢复目标分辨率。导出从原始数据重新渲染，不读取屏幕截图。

## 局部调整与输出

[影调分析](../edit/tone.mbt)用整张缩图估计局部亮度与对比度，让放大查看和分片导出能引用同一张分布图。[蒙版](../edit/mask.mbt)用照片坐标计算渐变、画笔和擦除的覆盖率。颜色、锐化和颗粒按最终构图定位。

[降噪](../edit/denoise.mbt)先在照片的平坦区域估计噪声，再对重叠的 8 × 8 小块做余弦变换，压低与噪声相近的系数。亮度与颜色分开处理，缩小一层后还可以处理跨度更大的色斑。降噪和锐化需要相邻像素，图带两侧会多读相应的边缘，编码时只取中间的有效区域。

[导出](../studio/app/export.mbt)按图带处理。JPEG 用重启标记隔开图带，可以并行编码后按顺序连接。质量 90 及以上使用 4:4:4，其余使用 4:2:0。PNG 把所有行依次送入同一条 zlib 流。RAW 保存未裁剪、未经显影的解码读数。对于有损压缩的原片，丢失的信息无法恢复。

在 1:1 预览和原尺寸导出时，每个 Worker 可以把上一块用完的像素数组交给下一块。只有 `step=1`、数组长度恰好等于宽 × 高 × 3，且数组与浮点 RAW 原值分开存放时，`scene(reuse=...)` 才会重用它。需要同时保留两块画面时，应让它们各用自己的数组。

## 文件与隐私

开图和导出时，暗房会在当前标签页的会话存储中暂记文件大小或照片尺寸，处理结束后清除。如果处理意外中断，重新加载同一标签页时，暗房会提示重新选片，并用一个 Worker、长边最多 720 像素的适屏预览和 16 行的导出图带节省内存。影调分析和 JPEG 重启间隔保持不变。浏览器禁用会话存储时，暗房无法自动识别中断。

- 浏览器允许时，暗房按文件名、大小和最后修改时间在本机保存调整参数。删除网站数据也会清除这些设置。
- 网页版的 [Service Worker](../studio/offline.js) 缓存应用资源。五张公开原片只在点选时下载，成功下载的样片可留在浏览器缓存里。自己选的照片不上传。
- 导出的 JPEG 可能带有相机、镜头、拍摄时间、曝光、作者和版权信息。位置和机身序列号不写进 JPEG。[另存的 DNG](writing.md) 可能保留原片的位置和机身信息。分享副本、附件或标签前请先检查。
- 手机浏览器支持分享文件时，单张照片下载后的提示中会出现**分享**按钮。系统只在点按后接收这份文件。
- 在主界面的**调整**里改曝光、亮度、饱和度和白平衡。按 **W** 后点照片中没有过曝的灰色区域，可以校正白平衡。
- **信息 → 显影过程**用[检查器](../studio/inspect/)独立显影。用 **1–4** 查看这份 DNG 支持的阶段，按 **C** 固定一版做分屏比较。读数来自解码后的感光点，直方图和 PNG 对应当前阶段。这里也能查看附图、下载原值。主界面的裁剪和调色不影响这里的画面。

## From file to preview

MoonBit builds the interface as JavaScript. Touch devices run the rendering engine as Wasm to limit memory use. Desktops use Wasm-GC. The website downloads and caches only the selected engine. The offline HTML includes both. On the website, the start page appears first and requests the interface and the engine together. A photo chosen or dropped before they arrive opens once the engine is ready. The page retries either file after a lost connection. It installs the service worker only after the engine runs. When upgrading from 0.5.2, close all tabs for this site and reopen it to use the new version. Later updates can reload an untouched start page. An open photo is left alone. The build shortens generated names and lets local variables that are never in use together share a place, without changing any calculation. The page can show an embedded JPEG while workers validate the complete file and decode the RAW image. Adjacent short strips share a read. Each block retains its own index, sample type and SOF3 overrange count. The source publishes a complete raster only after the last block arrives.

On touch devices the studio prefers the smallest embedded preview whose longer side reaches 1,000 pixels. For three-component baseline JPEGs over 2,048 pixels on the longer side, it uses the DC coefficient of each 8×8 block to produce a small placeholder.

A reduced Bayer preview combines neighboring sensor samples. Actual-pixel views request the visible region at full resolution. Bayer previews at 1:1 and exports above half size use AHD. The CLI and studio share camera color transforms. During a touch drag the studio can reduce both dimensions to one half or one third. It restores the requested resolution on release. Export renders fresh pixels from the source.

## Local edits and export

Tone analysis uses the reduced full image to guide local contrast across the boundaries of strips and zoomed regions. Gradients, brush strokes and the eraser use photo coordinates. Noise reduction estimates the noise level in flat patches and attenuates weak cosine coefficients in overlapping 8 × 8 blocks. It treats luminance and chroma separately and uses lower resolutions to suppress wider color blotches. The renderer includes surrounding pixels for denoising and sharpening, then encodes the inner rectangle.

JPEG strips have restart markers, so workers can encode them independently. Quality 90 and above uses 4:4:4, lower settings use 4:2:0. PNG feeds successive rows into a single zlib stream. RAW preserves uncropped decoded samples, including the effects of any lossy source compression.

For 1:1 previews and full-size exports, each worker can pass a finished tile’s pixel array to the next call to `scene(reuse=...)`. The array is reused only at `step=1`, with exactly width × height × 3 elements, and only if it is separate from the floating-point RAW samples. Use separate arrays to keep two tiles alive at once.

## Files and privacy

The studio temporarily records the file size or image dimensions in the tab’s session storage while opening or exporting a photo. It clears this entry when processing finishes. If the page stops midway, reloading the same tab prompts you to select the photo again. Recovery uses one worker, a fitted preview up to 720 pixels on the longer side and 16-row export bands. Tone analysis and JPEG restart intervals stay the same. Automatic recovery requires session storage.

The studio uses local storage for edits keyed by filename, size and modification time. Clearing site data removes those settings. The hosted app caches its assets and can cache public samples after selection. Local photographs stay on your device.

JPEG export can carry camera, lens, capture time, exposure, artist and copyright fields. It omits GPS and camera serial numbers. [DNG copies](writing.md) can retain location and camera identifiers. Check copies, tags and attachments before sharing.

On phones that support file sharing, the download notice for a single photo offers **Share**. Only tapping that button hands the file to the system share sheet.

Use **Adjust** to change exposure, brightness, saturation and white balance. Press **W**, then click a neutral area away from clipped highlights to set white balance.

**Info → Development steps** [develops the RAW independently](../studio/inspect/). Press **1–4** to view the stages available for this DNG and **C** to pin a comparison. The probe reads decoded samples. The histogram and PNG follow the current stage. You can also view auxiliary images and save their samples. The main editor’s crop and color changes do not affect this view.
