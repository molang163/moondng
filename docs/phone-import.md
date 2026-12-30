# 在手机里选 DNG、存成片

微信里点开链接，建议先把链接交给 Safari 或 Chrome，再选本地原片。相册选不到 DNG，或拿到 JPEG、HEIC 时，改从「文件」选原片。先用样片试一次导出，能在系统里重新找到照片再调自己的 RAW。切换浏览器时，已选的文件、调整和离线缓存不会随链接一起转移。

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
