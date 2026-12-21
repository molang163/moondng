# Real camera checks

These development tools are separate from the MoonBit decoder. The published
[sample index](https://raw.pixls.us/json/getrepository.php) supplies the
download URLs, license and SHA-256 values in [samples.tsv](samples.tsv).
All seven entries were marked [CC0 1.0](https://creativecommons.org/publicdomain/zero/1.0/)
on 2026-12-21. The photos are downloaded into a local cache.

Use Python 3.9+, a C++11 compiler, pkg-config and the LibRaw development
headers. From the repository root, run

```sh
moon build --release --target native
python3 tools/verify_raw.py --cache ~/.cache/moondng --fetch-only
python3 tools/verify_raw.py --cache ~/.cache/moondng --cli _build/native/release/build/cmd/moondng/moondng.exe
```

The last command works offline. It rechecks each hash, runs the actual CLI and
compares every little-endian sample to LibRaw's `rawdata.raw_image` after
`open_file` and `unpack`, respecting `raw_pitch`. No subtraction, orientation,
cropping or RGB processing is applied. A mismatch reports the first coordinate
and the total count. For the two compression-7 inputs the CLI must exit with a
diagnostic naming compression 7 and leave no file behind.

[LibRaw](https://github.com/LibRaw/LibRaw) is used only by the test executable,
under its [LGPL 2.1 or CDDL 1.0 terms](https://www.libraw.org/about-libraw).
The library and its source are not distributed with moondng.
