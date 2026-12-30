# MoonBit 无损 JPEG 编解码

[English](README.md) · [接口](pkg.generated.mbti) · [示例](example/main.mbt)

读写自带霍夫曼表的无损 JPEG 码流（SOF3，ITU-T T.81 附录 H）。只依赖 MoonBit 核心库，保留无符号整数原值和通道顺序。读 DICOM 或 TIFF 时先从容器取出 JPEG 帧。普通有损 JPEG 和 JPEG-LS 需要其他解码器。

## 在另一个工程里试用

模块目前通过本地路径安装。用 MoonBit 1.0.0-rc3，在本目录执行下面的命令。它会在临时目录新建工程，通过 [MoonBit 工作区](https://docs.moonbitlang.com/en/stable/toolchain/moon/commands.html) 引用这份源码。四个后端各打印一次 `true` 就表示读回一致。JS 需要 Node，Native 需要 C 编译器。

```sh
unset MOON_WORK
codec="$PWD"
cd "$(mktemp -d)"
mkdir app
cat > app/moon.mod <<'EOF'
name = "sample/app"
version = "0.1.0"
import { "molang163/ljpeg@0.1.0", }
EOF
cp "$codec/example/moon.pkg" "$codec/example/main.mbt" app/
moon work init app "$codec"
for target in native wasm wasm-gc js; do
  moon -C app run . --target "$target" --release --frozen
done
```

接入自己的项目时，把 `"molang163/ljpeg@0.1.0"` 加进 `moon.mod` 的依赖，把本模块目录加入工作区，再在 [moon.pkg](example/moon.pkg) 导入 `"molang163/ljpeg"`。

```mbt
fn main {
  let gray : FixedArray[UInt16] = [0, 1024, 65535, 42, 32768, 60000]
  let data = @ljpeg.encode(gray, width=3, height=2, channels=1, bits=16)
  let h = @ljpeg.read_header(data)
  let image = @ljpeg.decode(data)
  println(h == image.header && gray == image.samples)
}
```

## 传入数据和处理错误

- `UInt16` 采样按行存储，通道交错排列。宽高各 1 至 65,535，1 至 4 个同分辨率通道，每个值 2 至 16 位。宽 × 高 × 通道数最多 1 亿。
- `encode` 保留所有位。可以指定 `predictor=1` 至 `7`，默认在最多 128 × 128 个像素上估算七种预测器的开销。
- `read_header` 只需读到首个扫描头末尾，返回首次扫描的预测器、点变换和以 MCU 为单位的重启间隔。`decode` 检查全部扫描和结束标记。重启间隔须为整行 MCU 的倍数。点变换省去的低位补零。
- `JpegError` 区分参数有误（`InvalidArgument`，包括超出位深的值）、码流损坏（`Invalid`）、截断（`Truncated`）、格式不支持（`Unsupported`）和超限（`LimitExceeded`）。超过 1,048,576 个采样时，解码器先用几行缓冲验证码流，再分配整图。

本模块遵循 [Apache-2.0](LICENSE)，来源见 [NOTICE](NOTICE)。
