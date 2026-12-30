# MoonBit 无损 JPEG XL

[English](README.md) · [接口](pkg.generated.mbti) · [示例](example/main.mbt)

只依赖 MoonBit 核心库，把整张灰度或 RGB 图编码成 JPEG XL。返回的 `Bytes` 是单帧 Modular 裸码流，可直接写成 `.jxl` 文件。当前版本只提供编码。

## 在另一个工程里试用

用 MoonBit 1.0.0-rc3，在本目录执行下面的命令。它会在仓库外新建工程，通过 [MoonBit 工作区](https://docs.moonbitlang.com/en/stable/toolchain/moon/commands.html) 引用本地源码。示例检查 JPEG XL 文件头，四个后端各打印一次 `true`。JS 需要 Node，Native 需要 C 编译器。

```sh
unset MOON_WORK
codec="$PWD"
cd "$(mktemp -d)"
mkdir app
cat > app/moon.mod <<'EOF'
name = "sample/app"
version = "0.1.0"
import { "molang163/jxl@0.1.0", }
EOF
cp "$codec/example/moon.pkg" "$codec/example/main.mbt" app/
moon work init app "$codec"
for target in native wasm wasm-gc js; do
  moon -C app run . --target "$target" --release --frozen
done
```

接入自己的项目时，把 `"molang163/jxl@0.1.0"` 加进 `moon.mod` 的依赖，把本模块目录加入工作区，再在 [moon.pkg](example/moon.pkg) 导入 `"molang163/jxl"`。

```mbt
fn main {
  let rgb : FixedArray[UInt16] = [255, 0, 0, 0, 128, 255]
  let data = @jxl.encode(rgb, width=2, height=1, channels=3, bits=8)
  println(data[:].has_prefix(b"\xff\x0a"))
}
```

## 传入数据和处理错误

- `UInt16` 采样按行存储，通道交错排列。灰度传 `channels=1`，RGB 传 `channels=3`。`bits` 支持 8 至 16。比如 12 位传 0 至 4095 的原值，文件里也写 12 位。
- 默认标记为 sRGB，线性光数据传 `linear=true`。该选项只改标记，采样值不变。暂不支持透明通道、嵌入 ICC、动画或有损压缩。
- 宽高各 1 至 262,144，宽 × 高 × 通道数最多 1.6 亿。`EncodeError` 区分参数有误（`InvalidArgument`，包括超出位深的值）和尺寸超限（`LimitExceeded`）。
- 编码时按 256 × 256 分组预测，边缘只编码余下的像素。RGB 图像会比较是否使用可逆颜色变换。两次遍历之间只保存编码表，无需复制整张图。
- 用 libjxl 核对原值时执行 `djxl image.jxl pixels.pnm --bits_per_sample=0`。输入为 12 位时，PNM 的最大值为 4095。有些输出格式会将像素缩放到自己的位深。

本模块遵循 [Apache-2.0](LICENSE)，来源见 [NOTICE](NOTICE)。
