# JPEG XL for moondng

This is a local copy of [suica/jxl 0.1.1](https://mooncakes.io/docs/suica/jxl@0.1.1),
a MoonBit port of jxl-oxide 0.12.6. We use the [MIT license](LICENSE-MIT).
See [NOTICE](../../NOTICE) for the original and third-party notices.

- [Upstream source](https://github.com/suica/jxl.mbt/tree/1ffb109e10bb2a6c031399d822033df3011b7241)
- Mooncakes registry archive SHA-256 `408a9ff21dfc51f9f3bffe0612c01ec0cab89c4493071c1e03d41f0f0478f051`

The import keeps the production MoonBit files from `src/` and the bitstream, Modular and
DCT unit tests. It changes the package paths to `molang163/moondng/internal/jxl`
and drops unused test imports. The upstream tools, corpora and workspaces
are omitted. The DNG entry point is [jpeg_xl.mbt](../../jpeg_xl.mbt).

The initial import also updates deprecated buffer and set calls, removes
unused imports and unused error declarations, runs `moon fmt` and regenerates
the internal package interfaces with `moon info`.

## Local changes

- Propagate end-of-input when reading a hybrid integer payload
  ([upstream issue 3](https://github.com/suica/jxl.mbt/issues/3)).
- Decode signed zero, subnormals, infinity and NaN in Modular floating-point
  samples ([issue 2](https://github.com/suica/jxl.mbt/issues/2)). The DNG
  reader rejects non-finite sensor values.
- Correct the mirrored centre weight of a one-row Gabor filter
  ([issue 1](https://github.com/suica/jxl.mbt/issues/1)). Fill the upsampling
  border from the inside out so a one-row or one-column input repeats
  its actual samples across the entire filter footprint.

Run `moon test --target all` for the component tests and the [DNG
regressions](../../jpeg_xl_wbtest.mbt). See [the verification commands](../../tools/README.md#jpeg-xl-on-main)
for comparisons against `djxl`.
