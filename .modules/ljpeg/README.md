# Lossless JPEG for MoonBit

[中文](README.zh-CN.md) · [API](pkg.generated.mbti) · [Example](example/main.mbt)

Read and write self-contained Huffman lossless JPEG streams (SOF3, ITU-T T.81 Annex H). The codec preserves unsigned sample values and channel order. It works with MoonBit core alone. For DICOM or TIFF, extract the JPEG frame first. Ordinary DCT JPEG and JPEG-LS use different codecs.

## Try it locally

This is a local module. Start in this directory with MoonBit 1.0.0-rc3. This creates a separate app in a temporary directory, connects it to this source through a [MoonBit workspace](https://docs.moonbitlang.com/en/stable/toolchain/moon/commands.html) and prints `true` on each target. Use Node for JS and a C compiler for Native.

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

In an existing app add `"molang163/ljpeg@0.1.0"` to the imports in `moon.mod`, add the local directory to the workspace and import `"molang163/ljpeg"` in [moon.pkg](example/moon.pkg).

```mbt
fn main {
  let gray : FixedArray[UInt16] = [0, 1024, 65535, 42, 32768, 60000]
  let data = @ljpeg.encode(gray, width=3, height=2, channels=1, bits=16)
  let h = @ljpeg.read_header(data)
  let image = @ljpeg.decode(data)
  println(h == image.header && gray == image.samples)
}
```

## Data and errors

- Supply row-major, interleaved `UInt16` samples. Width and height are each 1–65,535. Use 1–4 equally sampled channels, 2–16 bits per sample and at most 100,000,000 samples in total.
- `encode` uses full precision. Pass `predictor=1` through `7` to force a method. By default the encoder estimates all seven costs on a grid of at most 128 × 128 pixels.
- `read_header` needs only the prefix through the first scan header. It reports the first scan's predictor, point transform and restart interval in MCUs. Call `decode` to validate all scans and the end marker. Restart intervals must span whole MCU rows. Low bits discarded by a point transform decode as zero.
- Match `JpegError` to distinguish `InvalidArgument` (including out-of-range samples), `Invalid`, `Truncated`, `Unsupported` and `LimitExceeded`. Frames above 1,048,576 samples are checked with a rolling row buffer before allocating the image.

Licensed under [Apache-2.0](LICENSE). See [NOTICE](NOTICE) for attribution.
