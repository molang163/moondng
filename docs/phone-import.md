# 在手机里选 DNG、存成片

微信里点开链接，建议先把链接交给 Safari 或 Chrome，再选本地原片。相册选不到 DNG，或拿到 JPEG、HEIC 时，改从「文件」选原片。先用样片试一次导出，能在系统里重新找到照片再调自己的 RAW。切换浏览器时，已选的文件、调整和离线缓存不会随链接一起转移。

[用 iPhone 做一次 10 分钟检查](iphone-check.md)

## 从微信打开网页

以下查阅日期均为 2026-12-30。微信的网页、公众号 JS-SDK 和小程序是三个不同的入口。暗房用普通网页接口，不把照片交给微信服务器。没有查到微信为任意外部网页公布的逐版本能力表。以下资料只能用来选测试点，微信内的结果仍需用实际客户端确认。

- **安卓微信**。[优测的 H5 兼容性记录](https://developer.cloud.tencent.com/article/2476098)（2024-12-12）在一批微信网页上看到多个 XWeb 版本，也记录了使用系统内核的情况。客户端版本或 UA 里有 Chrome 字样都不能证明走的是系统 Chrome。
- **iOS 微信**。[微信 WKWebView 适配说明](https://developers.weixin.qq.com/doc/service/guide/h5/adapt_ios.html)（更新于 2026-03-05）明确区分 Safari 和微信容器的行为。普通 WKWebView 可以帮助排查系统一侧的差别，无法复现微信的菜单、权限、网址检查或下载策略。

| 环节 | 可核实的限制和暗房的判断依据 |
| --- | --- |
| 选片 | [安卓 WebView](https://developer.android.com/reference/android/webkit/WebChromeClient#onShowFileChooser(android.webkit.WebView,android.webkit.ValueCallback,android.webkit.WebChromeClient.FileChooserParams)) 默认取消选片，宿主要接管请求。[安卓照片选择器](https://developer.android.com/training/data-storage/shared/photopicker)可按媒体类型筛选。[微信网页选图个案](https://www.cnblogs.com/nextgg/p/17261833.html)（2023-03-27）报告安卓、iOS 多选行为不同。[微信 JS-SDK](https://developers.weixin.qq.com/doc/service/guide/h5/jssdk.html)（2026-07-04）选图返回本地 ID。「原图」选项没有承诺网页能拿到逐字节相同的 DNG。两端微信对 DNG 的可见性和原样交付均未查到保证。 |
| 照片图库与文件 | [Apple 的 ProRAW 说明](https://support.apple.com/zh-cn/119916)（2024-04-19）区分未编辑的 DNG 和分享编辑版时可能得到的 JPEG。[WebKit 267277](https://bugs.webkit.org/show_bug.cgi?id=267277)（2024-03-05）记录了 iOS 文件输入的 HEIC 转码和接受类型的关系，没有给出 ProRAW 结论。用实际收到的文件头和 SHA-256 判断，不能只看缩图、文件名或 MIME。可在「照片」里[导出未修改的原片](https://support.apple.com/zh-cn/111762)（2026-12-17），再从「文件」选择。 |
| 下载 blob | [链接的 download 属性](https://developer.mozilla.org/en-US/docs/Web/API/HTMLAnchorElement/download)（2026-10-12）表达下载意图和建议文件名。[安卓 DownloadListener](https://developer.android.com/reference/android/webkit/DownloadListener)通知宿主，[WKDownloadDelegate](https://developer.apple.com/documentation/webkit/wkdownloaddelegate)可指定保存位置。[WebKit 216918](https://bugs.webkit.org/show_bug.cgi?id=216918)（2024-01）在部分容器复测通过。[微信 H5 个案](https://developer.aliyun.com/article/906395)（2022-05-02）报告直接下载失败。没查到两端微信处理本地 blob 下载的统一规则。要找到系统文件才能算保存成功。 |
| 长按图片 | [微信 iOS 适配说明](https://developers.weixin.qq.com/doc/service/guide/h5/adapt_ios.html)（2026-03-05）记录了长按时客户端另取资源导致保存失败的情况。[另一个微信实测](https://juejin.cn/post/7711691119734915087)（2026-11-25）中，长按画布无菜单，长按 blob 图片也没存下来，不能推广到所有版本。展示图片时要[保留对象 URL 到关闭为止](https://developer.mozilla.org/en-US/docs/Web/URI/Reference/Schemes/blob)。不能为换一个可访问的网址而上传用户的成片。 |
| 系统分享 | [Web Share 规范](https://www.w3.org/TR/2023/REC-web-share-20230530/)（2023-05-30）要求安全上下文和用户刚刚触发的动作。对成片本身调用 `canShare({files})`，再让用户点一次分享。[微信的分享配置](https://developers.weixin.qq.com/doc/service/guide/h5/jssdk.html)（2026-07-04）设置链接、标题和图标。没查到两端微信承诺能把本地 JPEG、DNG 交给系统分享面板。 |
| 断网重开 | 网站要在[安全上下文中注册 Service Worker](https://developer.mozilla.org/en-US/docs/Web/API/ServiceWorkerContainer/register)。[安卓系统 WebView](https://developer.android.com/reference/android/webkit/ServiceWorkerController)从 API 24 提供相关控制接口。[WebKit 的实现记录](https://bugs.webkit.org/show_bug.cgi?id=210451)（2020-04）涉及宿主权限和绑定域名。没有查到微信对任意外站的注册、缓存留存保证。必须让新页面在源站不可达时重新加载，留在已打开的页面上不算。 |
| Wasm 内存 | [WebAssembly.Memory](https://developer.mozilla.org/en-US/docs/WebAssembly/Reference/JavaScript_interface/Memory/Memory)以 64 KiB 为一页，预留请求可能被限制，[扩容也可能失败](https://developer.mozilla.org/en-US/docs/WebAssembly/Reference/Memory/grow)。没有查到安卓 XWeb 或 iOS 微信为普通外部网页保证的内存数值。小游戏限制、手机总内存、模拟器配置都不能当作该网页的可用内存。 |

暗房的[选片入口](../studio/index.html)用 `.dng,.tif,.tiff,image/x-adobe-dng` 和多选。[下载](../studio/app/dom.mbt)用成片 File 的对象 URL，[单张分享](../studio/app/main.mbt)在用户另点一次时交给系统。[离线缓存](../studio/offline.js)只服务网站。判断一次操作是否走通，要把选片、解码、生成文件、文件落盘和重新打开分开记录。

## 系统选择器实测

2026-12-30，用 `45be882af` 的暗房和公开的 [CC0 样片](../studio/photos/gallery.tsv)做测试。两台都是模拟器，只访问本机测试站。微信有自己的菜单和权限，表中两个测试壳的结果只适用于各自的配置。

| 入口 | 打开 | 相册选片 | 文件选片 | 调整 | 相册选片后导出 | 文件选片后导出 | 断网重开 |
| --- | --- | --- | --- | --- | --- | --- | --- |
| [安卓 Chrome](#安卓-15) | 通 | 通 | 通 | 通 | 通 | 通 | 通 |
| [安卓 WebView 壳](#安卓-15) | 通 | 通 | 通 | 通 | 断 | 断 | 通 |
| [iOS Safari](#ios-262) | 通 | 通 | 通 | 通 | 通 | [核验中断](#ios-262) | 通 |
| [iOS WKWebView 壳](#ios-262) | 通 | 通 | 通 | 通 | 断 | 断 | 断 |
| 安卓微信 | 待真机 | 待真机 | 待真机 | 待真机 | 待真机 | 待真机 | 待真机 |
| iOS 微信 | 待真机 | 待真机 | 待真机 | 待真机 | 待真机 | 待真机 | 待真机 |

「通」表示这次操作成功，「断」表示这次没有走通。「待真机」表示需要装有微信的真手机。Safari 从「文件」选片后已经点了系统的「下载」，核验在读回成片前中断，保存结果未知。

- **选片**要核对网页收到的文件和原件的 SHA-256，并等到照片显示。**调整**要改曝光并看到画面变化。
- **导出**要在下载目录里找到这次新写入的 JPEG，且字节数和 SHA-256 都与网页生成的文件一致。只弹出提示、出现分享按钮或在内存中生成成片，都不能算下载成功。
- **断网重开**要在测试站不可达时重新打开暗房。没下载过的样片仍需联网。

### 安卓 15

[选片、导出与断网重开，步骤 8、9](https://github.com/molang163/moondng/actions/runs/52665141853/job/162982793288#step:8:1) · [测试入口](../.github/phone/android/pick.py) · [WebView 壳](../.github/phone/android/MainActivity.java)

Pixel 6 模拟器，Chrome 和系统 WebView 都是 124.0.6367.219。把 [LG G4 的 #1043](../studio/photos/gallery.tsv) 写入系统的下载集合，再读回核对。系统照片选择器里能看见它，网页收到 `18.dng`，从文件管理器收到 `1043.dng`。四次收到的都是 20,027,632 字节，SHA-256 均为 `6719693cddbbe348781592144cbd2ac375adbb8ed80e9e8753f429e2a89c97c9`。数字文件名在暗房里按拍摄时间显示。

先从相册打开，再离开页面、断开模拟器到测试站的端口、重新打开。确认新页面来自 Service Worker，未缓存的网址不可达，再从文件管理器选片。两个入口都调到 +0.8 EV，导出原尺寸普通 JPEG，质量 92。四份文件均为 5,223,692 字节，SHA-256 均为 `b84e568ecd6a5ac20ba58f9b01e46609e8f94805814c63d5b4296e07379cf6ce`，与[原生命令行对照](https://github.com/molang163/moondng/actions/runs/52606832265/job/162786598503)一致。

Chrome 两次都从 `/sdcard/Download/20161227_150823.jpg` 取回了文件。WebView 壳只负责把系统选择器的结果交回网页，没有实现下载。网页生成了 JPEG，但下载、相机和图片目录里都找不到它。网页也没有检测到能分享这份文件的系统接口。仅凭页面上的保存提示，无法确认用户拿到了照片。

### iOS 26.2

[四次选片、WKWebView 导出与断网重开](https://github.com/molang163/moondng/actions/runs/52680076714/job/163031934174#step:7:1) · [Safari 从相册下载](https://github.com/molang163/moondng/actions/runs/52693700373/job/163076472740#step:7:1) · [Safari 从文件选片、确认下载后超时](https://github.com/molang163/moondng/actions/runs/52699844540/job/163102602718#step:7:1) · [测试入口](../.github/phone/ios/pick.py) · [WKWebView 壳](../.github/phone/ios/PhoneRaw.m)

iPhone 17 Pro 模拟器。把 iPhone 12 Pro 拍的 #4264 放进「文件」中 PhoneRaw 的文稿目录，再用 `simctl addmedia` 导入「照片」。XCUITest 分别点「照片图库」和「选取文件」。Safari 和 WKWebView 四次收到的都是 `4264.dng`，29,195,592 字节，SHA-256 均为 `e91e77a4533ed7cce551d83330676ea5c47dd5e55fb38adda7819366afdbdfc2`，与原件一致。没有转成 JPEG 或 HEIC。

四次都把曝光从 0 调到 +1 EV，画面变亮。导出原尺寸普通 JPEG，质量 92。Safari 的相册入口和 WKWebView 的两条入口都读到了网页生成的成片，均为 4,720,046 字节，SHA-256 均为 `e55bf545bd90aaceea06e73d07f5b555ff93cbeb10811e5bbeceb2f3b1541b94`。用同一份配方在原生命令行运行 `moondng develop 4264.dng out.jpg --recipe edits.moondng.json` 得到相同的 JPEG。复核时要用暗房另存的完整配方，包括触屏取样范围（这次是 1182 × 1128）。

首次在 Safari 导出时，脚本停在系统的下载确认框。随后分开补测了两条入口。

- 从相册选片，点「下载」后，在模拟器的 `Library/Safari/Downloads` 子目录找到了同一份 `20201229_142445.jpg`。没有在「文件」App 里再打开它。
- 从文件选片，点「下载」后等了 220 秒，脚本仍没收到网页的成片信息，没能拿到 SHA-256 去核对下载目录。末帧里，下载确认框已经关闭，暗房仍显示调到 +1 EV 的照片。

WKWebView 壳没有接管下载。页面两次都提示已保存，并显示「分享」，但模拟器数据目录里找不到新增或改写的同一份 JPEG。这里没有点分享，能否用分享另存还需单测。

断网测试中，测试站关闭所有 GET 连接，只接收测量结果。Safari 打开新地址时由 Service Worker 接管，直接请求没缓存的网址也确实失败了。WKWebView 重新启动后无法打开暗房。
