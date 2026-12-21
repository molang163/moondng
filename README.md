# moondng

A pure MoonBit library in development for reading high-bit-depth Bayer sensor
samples from DNG files and rendering them as sRGB photographs.

The sensor grid stays in file order. Rendering applies the camera crop and
orientation without changing the original mosaic. The reference coordinate
system for the Bayer pattern is the top left of the active area.

## Inspect, extract and develop

```sh
moon build --release --target native
cli=_build/native/release/build/cmd/moondng/moondng.exe
"$cli" info photo.dng
"$cli" raw photo.dng sensor.raw
"$cli" develop photo.dng photo.png --exposure 0.5
"$cli" develop photo.dng linear.ppm --bits 16 --tone linear
```

`info` emits JSON. `raw` writes the full sensor grid as little-endian uint16
with no header or row padding. Supply a new output path.
\`develop\` produces RGB PNG or PPM from sensor samples, with selectable stages
(\`sensor\`, \`demosaic\`, \`balanced\`, \`srgb\`), 8 or 16 bits per channel and an
optional TIFF orientation override (\`--orientation 1\` to \`8\`).

All commands read
Classic TIFF DNGs with unsigned, uncompressed 16-bit Bayer strips. Compression 7,
tiles, BigTIFF and LinearRaw are rejected even if there is a readable preview.

## Development

Use the December 2026 MoonBit toolchain (`moon version --all`).
Run `moon check --deny-warn`, `moon fmt --check`, `moon info` and
`moon test --target all` from this directory.

## License

[Apache-2.0](LICENSE). This product includes DNG technology under license by Adobe.
See the [DNG specification and patent license](https://helpx.adobe.com/camera-raw/desktop/dng-and-file-formats/digital-negative.html).
