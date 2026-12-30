# Standalone codecs · 独立编解码模块

| Local module | What it does | 用法 |
| --- | --- | --- |
| [molang163/ljpeg](ljpeg/README.md) | Lossless JPEG (SOF3), header, encoding and decoding | [无损 JPEG 读头、编解码](ljpeg/README.zh-CN.md) |
| [molang163/jxl](jxl/README.md) | Lossless JPEG XL, whole-image grayscale and RGB encoding | [无损 JPEG XL 整图编码](jxl/README.zh-CN.md) |

Each directory works on its own. The examples create a temporary [MoonBit workspace](https://docs.moonbitlang.com/en/stable/toolchain/moon/commands.html) outside the repository and use source paths. Neither module needs moondng, C libraries or network access. The names and versions are provisional.

两个目录各自可用。示例会在仓库外用 [MoonBit 工作区](https://docs.moonbitlang.com/en/stable/toolchain/moon/commands.html) 从本地加载所选模块。无需安装 moondng、链接 C 库或联网。名称和版本暂定。

## Sharing code · 怎样和主库共用

Keep the DNG engine self-contained while the standalone modules are local. Adding either as a dependency would require a workspace or published versions for every clean build. The SOF3 source and tests match the engine byte for byte, with different import paths. Both JPEG XL writers share the prefix coder. The DNG writer uses one group per tile, supports CFA prediction and stores 9–15 bit codes in a 16-bit stream. The standalone writer divides one image into groups and preserves the declared precision. A single public API would need to expose those DNG choices.

目前建议主库仍能独立构建。直接改成依赖这两个本地模块，会要求每次全新构建都配置工作区，或者先发布模块。SOF3 的源码和测试逐字节相同，只有导入路径不同。两套 JPEG XL 写出共用前缀编码。DNG 每瓦片一组，支持 CFA 预测，还会把 9 至 15 位原值写进 16 位码流。独立模块给整张图分组，保留声明的位深。强行合成一套公开接口会把 DNG 的特殊选项也带给普通应用。

Moon 0.1.20261218 packages nested build caches when the module directories are visible. Under `.modules` the two archives stay separate, and building them does not change the engine archive. At release time, consider using the standalone SOF3 module in the engine once its version is available and both APIs can keep their error types compatible.

实测 Moon 0.1.20261218 会把普通子目录里的模块编译缓存装入主包，放在 `.modules` 后两份归档彼此独立，构建它们也不会改变主库的归档。以后若正式发布并能保留错误类型兼容性，可先考虑让主库引用独立的 SOF3 模块。

## Verify a clean install · 从空工程验证

Run `python3 .modules/check.py` from the checkout with Python 3.9+, MoonBit, Node and a C compiler. Each archive is built locally and extracted into a separate temporary directory. The script checks the shared sources, license files and module graph, then runs the packaged tests and the README example on each target. It never publishes a package.

在仓库根目录执行 `python3 .modules/check.py`，需要 Python 3.9 以上、MoonBit、Node 和 C 编译器。脚本将两个本地归档分别解压到仓库外的空目录，核对共用源码、许可和依赖树，再用包内测试与 README 示例逐端验证。整个过程只用本地文件。

Linux x86-64, Moon 0.1.20261218, moonc 1.0.0-rc3. Sizes in bytes. The archive includes both READMEs, tests and license. Each release executable includes its runtime. 归档包含双语说明、测试和许可，示例的发布构建包含运行时，单位均为字节。

| Module | Archive | Native | Wasm | Wasm GC | JS |
| --- | ---: | ---: | ---: | ---: | ---: |
| ljpeg | 26,523 | 535,840 | 35,130 | 30,127 | 151,840 |
| jxl | 16,703 | 503,040 | 16,590 | 11,152 | 44,793 |
