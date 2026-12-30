# Lossless JPEG XL for MoonBit

[中文](README.zh-CN.md) · [API](pkg.generated.mbti) · [Example](example/main.mbt)

Encode an entire grayscale or RGB image as a JPEG XL file with MoonBit core alone. The encoder returns a bare, single-frame Modular codestream. Write those bytes directly to a `.jxl` file. This version provides encoding only.

## Try it locally

Start in this directory with MoonBit 1.0.0-rc3. This creates an app outside the checkout and adds this source to its [local workspace](https://docs.moonbitlang.com/en/stable/toolchain/moon/commands.html). The example checks the JPEG XL signature and prints `true` on each target. Use Node for JS and a C compiler for Native.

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

In an existing app add `"molang163/jxl@0.1.0"` to the imports in `moon.mod`, add the local directory to the workspace and import `"molang163/jxl"` in [moon.pkg](example/moon.pkg).

```mbt
fn main {
  let rgb : FixedArray[UInt16] = [255, 0, 0, 0, 128, 255]
  let data = @jxl.encode(rgb, width=2, height=1, channels=3, bits=8)
  println(data[:].has_prefix(b"\xff\x0a"))
}
```

## Data and errors

- Supply row-major, interleaved `UInt16` samples. Use `channels=1` for gray or `channels=3` for RGB. Use `bits=8` through `16`. For example, pass 12-bit samples in the range 0–4095. The encoder preserves the original bit depth.
- The default transfer function is sRGB. Pass `linear=true` for linear light. The label never changes a sample. There is no alpha channel, embedded ICC profile, animation or lossy mode.
- Width and height are each 1–262,144. The limit is 160,000,000 samples across all channels. Match `EncodeError` to distinguish `InvalidArgument` (shape, bit depth or value) from `LimitExceeded`.
- Internally the encoder predicts each 256 × 256 group separately. Edge groups contain only the remaining pixels. The encoder compares reversible RGB decorrelation with plain RGB and keeps coding tables between passes. It never builds a second full image.
- To inspect the stored codes with libjxl, run `djxl image.jxl pixels.pnm --bits_per_sample=0`. The PNM maximum for 12-bit input is 4095. Other output formats may rescale to their native precision.

Licensed under [Apache-2.0](LICENSE). See [NOTICE](NOTICE) for attribution.
