# Lossless JPEG XL for MoonBit

[中文](README.zh-CN.md) · [API](pkg.generated.mbti) · [Example](example/main.mbt)

Encode and decode single-frame lossless Modular JPEG XL with MoonBit core alone. Write the bytes from `encode` directly to a `.jxl` file. The reader accepts both bare codestreams and JPEG XL containers.

## Try it locally

Start in this directory with MoonBit 1.0.0-rc3. This creates an app outside the checkout and adds this source to its [local workspace](https://docs.moonbitlang.com/en/stable/toolchain/moon/commands.html). Each target prints `true` if the header and all six 12-bit RGB samples round-trip. Use Node for JS and a C compiler for Native.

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
  let rgb : FixedArray[UInt16] = [0, 128, 4095, 7, 3600, 1024]
  let data = @jxl.encode(rgb, width=2, height=1, channels=3, bits=12)
  let header = @jxl.read_header(data)
  let image = @jxl.decode(data)
  println(header == image.header && image.samples == rgb)
}
```

## Reading an image

- `read_header(data)` checks dimensions, the frame header and section bounds without allocating the pixel array. The compressed pixels are checked during decoding.
- `decode(data)` returns an `Image` with a `header` and interleaved `UInt16` samples in stored row order. Integer codes retain their original 8–16 bit precision. If `header.floating` is true, the values are raw binary16 bit patterns. The reader reports `header.orientation` without rotating pixels or converting colors.
- `decode_into(data, out)` returns the header and writes to an existing `FixedArray[UInt16]` of exactly `width * height * channels` elements. A custom `Output` must accept indexed writes in group order. Discard the output on any error because it may be partially filled.
- Match `DecodeError::Unsupported(_)` to choose another reader. This subset excludes VarDCT, XYB, alpha, embedded ICC profiles, animation, multiple passes and restoration filters. Other cases are `Invalid`, `Truncated` and `LimitExceeded`.
- Each dimension may be at most 1,048,576. The reader limits the whole image to 160 million samples, the file to 640 MiB and each section or combined `jxlp` payload to 128 MiB.
- A prediction tree can have up to 8,191 nodes and depth 32. All sections share a budget of 1,048,576 slots for decoding tables, tree fields and palette entries. Groups reuse local ANS tables in sequence. A valid file with a larger model can still raise `LimitExceeded`.

## Writing an image

- Supply row-major, interleaved `UInt16` samples. Use `channels=1` for gray or `channels=3` for RGB. Use `bits=8` through `16`. For example, pass 12-bit samples in the range 0–4095. The encoder preserves the original bit depth.
- The default transfer function is sRGB. Pass `linear=true` for linear light. The label never changes a sample. There is no alpha channel, embedded ICC profile, animation or lossy mode.
- Width and height are each 1–262,144. The limit is 160,000,000 samples across all channels. Match `EncodeError` to distinguish `InvalidArgument` (shape, bit depth or value) from `LimitExceeded`.
- Internally the encoder predicts each 256 × 256 group separately. Edge groups contain only the remaining pixels. The encoder compares reversible RGB decorrelation with plain RGB and keeps coding tables between passes. It never builds a second full image.
- To inspect the stored codes with libjxl, run `djxl image.jxl pixels.pnm --bits_per_sample=0`. The PNM maximum for 12-bit input is 4095. Other output formats may rescale to their native precision.

Licensed under [Apache-2.0](LICENSE). See [NOTICE](NOTICE) for attribution.
