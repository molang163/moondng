# moondng

A pure MoonBit library in development for reading high-bit-depth Bayer sensor
samples from DNG files and rendering them as sRGB photographs.

The sensor grid stays in file order. Rendering will apply the camera crop and
orientation without changing the original mosaic. The reference coordinate
system for the Bayer pattern is the top left of the active area.

## Development

Use the December 2026 MoonBit toolchain (`moon version --all`).
Run `moon check --deny-warn`, `moon fmt --check`, `moon info` and
`moon test --target all` from this directory.

## License

[Apache-2.0](LICENSE). This product includes DNG technology under license by Adobe.
See the [DNG specification and patent license](https://helpx.adobe.com/camera-raw/desktop/dng-and-file-formats/digital-negative.html).
