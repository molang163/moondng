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
