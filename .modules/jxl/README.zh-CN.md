# MoonBit 无损 JPEG XL

[English](README.md) · [接口](pkg.generated.mbti) · [示例](example/main.mbt)

只依赖 MoonBit 核心库，读写单帧无损 Modular JPEG XL。`encode` 返回的裸码流可以直接写成 `.jxl` 文件。读取时支持裸码流和 JPEG XL 容器。

## 在另一个工程里试用

用 MoonBit 1.0.0-rc3，在本目录执行下面的命令。它会在仓库外新建工程，通过 [MoonBit 工作区](https://docs.moonbitlang.com/en/stable/toolchain/moon/commands.html) 引用本地源码。示例会读回刚写的 12 位 RGB 图。文件头和六个采样值都一致时，四个后端各打印一次 `true`。JS 需要 Node，Native 需要 C 编译器。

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
  let rgb : FixedArray[UInt16] = [0, 128, 4095, 7, 3600, 1024]
  let data = @jxl.encode(rgb, width=2, height=1, channels=3, bits=12)
  let header = @jxl.read_header(data)
  let image = @jxl.decode(data)
  println(header == image.header && image.samples == rgb)
}
```

## 读取图像

- `read_header(data)` 检查尺寸、帧头和各段边界，无需分配整幅像素。压缩的像素数据要到解码时才会检查。
- `decode(data)` 返回 `Image`，含 `header` 和按文件内行序交错排列的 `UInt16` 采样。整数保留 8 至 16 位原值。若 `header.floating` 为真，每个值存放半精度浮点数的原始 16 位。解码器报告 `header.orientation`，不旋转图像或转换颜色。
- `decode_into(data, out)` 把结果写入现有的 `FixedArray[UInt16]`，返回文件头。数组长度须恰好是 `宽 × 高 × 通道数`。自定义 `Output` 需要允许解码器按分组顺序写入指定下标。出错时缓冲区可能只写了一部分，应丢弃本次结果。
- 遇到 `DecodeError::Unsupported(_)` 时可以另选解码器。本包不支持 VarDCT、XYB、透明通道、嵌入 ICC、动画、多遍编码和恢复滤镜。其他错误包括 `Invalid`（格式错误）、`Truncated`（截断）和 `LimitExceeded`（达到资源上限）。
- 解码时宽高各不超过 1,048,576，整图不超过 1.6 亿个采样，文件不超过 640 MiB。每个数据段及所有 `jxlp` 分片合并后的载荷各不超过 128 MiB。
- 预测树最多有 8191 个节点，深度不超过 36。所有分段的解码表、树字段和调色板等合计最多占用 1,048,576 个槽。各组依次复用局部 ANS 表。模型超过上限时，格式正确的文件也可能触发 `LimitExceeded`。

## 写入图像

- `UInt16` 采样按行存储，通道交错排列。灰度传 `channels=1`，RGB 传 `channels=3`。`bits` 支持 8 至 16。比如 12 位传 0 至 4095 的原值，文件里也写 12 位。
- 默认标记为 sRGB，线性光数据传 `linear=true`。该选项只改标记，采样值不变。暂不支持透明通道、嵌入 ICC、动画或有损压缩。
- 宽高各 1 至 262,144，宽 × 高 × 通道数最多 1.6 亿。`EncodeError` 区分参数有误（`InvalidArgument`，包括超出位深的值）和尺寸超限（`LimitExceeded`）。
- 编码时按 256 × 256 分组预测，边缘只编码余下的像素。RGB 图像会比较是否使用可逆颜色变换。两次遍历之间只保存编码表，无需复制整张图。
- 用 libjxl 核对原值时执行 `djxl image.jxl pixels.pnm --bits_per_sample=0`。输入为 12 位时，PNM 的最大值为 4095。有些输出格式会将像素缩放到自己的位深。

本模块遵循 [Apache-2.0](LICENSE)，来源见 [NOTICE](NOTICE)。
