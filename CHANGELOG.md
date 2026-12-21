# Changelog

## Unreleased

The module version is 0.1.0. This entry covers the first working version on
the main branch. No release artifact or registry package has been published.

### Added

- Classic TIFF and DNG metadata, primary CFA selection, single and multiple
  16-bit strips, full sensor export and camera JSON inspection.
  [Issue #1](https://github.com/molang163/moondng/issues/1) · [PR #2](https://github.com/molang163/moondng/pull/2)
- Double-precision normalization, bilinear reconstruction, as-shot white balance,
  camera transforms, exposure, crop, orientation and 8/16-bit RGB PNG and PPM.
  [Issue #3](https://github.com/molang163/moondng/issues/3) · [PR #4](https://github.com/molang163/moondng/pull/4)
- Offline Wasm-GC darkroom, precise sensor cursor, JS adapter, four-backend
  output checks and a CLI benchmark. [PR #5](https://github.com/molang163/moondng/pull/5)
- A runnable MoonBit pixel probe, bilingual instructions and a [measured
  comparison](docs/verification.md) on public CC0 inputs.
- Camera coverage for all four Bayer layouts, including the Pixel 2 XL's
  four distinct fractional black levels and the HUAWEI AUM-L29's GBRG pattern.

### Regression coverage

| Input or failure mode | Handling and test |
| --- | --- |
| An uncompressed preview could be mistaken for a compressed primary image. | Select by image role first. The [camera check](tools/verify_raw.py) rejects both compression-7 photos in all three CLI commands. |
| A strip within the file can still point inside a directory. | Check directory intervals, with [overlap fixtures](tiff_wbtest.mbt) for the preview and raw IFD. |
| Nonstandard interleaving or scaling would silently scramble image geometry. | Reject non-unit SubTileBlockSize, RowInterleaveFactor, ColumnInterleaveFactor and DefaultScale in [layout tests](tiff_wbtest.mbt). |
| BaselineExposureOffset was omitted from the profile exposure. | Add it to BaselineExposure. The [profile exposure test](tiff_wbtest.mbt) covers signed offsets. |
| A module worker failed when opening the local HTML directly. | Embed a classic worker and [open both generated files in offline Chrome](tools/test_browser.py). |
| [Linear preview looked too dark](https://github.com/molang163/moondng/issues/7) when compared to the downloaded PNG. | Apply the sRGB transfer only for display. [Reopen each PNG](tools/test_browser.py) and compare sampled canvas pixels, including linear export. |
| Reopening invalid data could leave callers with old image state. | Clear state on every load and [verify empty exports after a truncated input](tools/verify_backends.mjs). |

See [supported inputs and limitations](README.md#scope) before processing a new camera format.
