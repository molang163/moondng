# Bayer and X-Trans interpolation

Which method recovers the two missing colors at each pixel? We know the answers for the four full-color LinearRaw photographs in [quality.py](../quality.py). They contain 43,655,168 pixels in total. The experiment measures interpolation on simulated mosaics. Real sensors can have different noise and aliasing.

RCD and LMMSE each beat AHD on both metrics in 8 of the 16 Bayer cases. RCD did best on the colored spokes but lost at least 2.6 dB to AHD on #4264. LMMSE did best on #4264 and #6728 but produced the most chroma error on #6734. Three-pass Markesteijn improved three X-Trans photographs by 2.94–3.90 dB, lost 0.30 dB on #6734 and took 1.56–1.63 times as long as moondng. No method led on all four photographs.

## Reproduce on Linux

Start at the repository root with MoonBit rc3, CMake, Git, pkg-config, libtiff development files, a C++17 compiler and Python 3.11 or newer. The optional [helper](rtprocess.cpp) links to [librtprocess](https://github.com/CarVac/librtprocess/tree/9a858270acb2096e2e403d932760ee688fcac425) (GPLv3) for this local experiment. The MoonBit library, CLI and standard quality check build and run independently of it.

```sh
work=$(mktemp -d "$HOME/.cache/moondng-bench.XXXXXX")
git clone --no-checkout https://github.com/CarVac/librtprocess.git "$work/rt"
git -C "$work/rt" checkout --detach 9a858270acb2096e2e403d932760ee688fcac425
cmake -S "$work/rt" -B "$work/build" -DOPTION_OMP=OFF -DBUILD_SHARED_LIBS=OFF \
  -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_LIBDIR=lib -DCMAKE_INSTALL_PREFIX="$work/installed"
cmake --build "$work/build" -j 3
cmake --install "$work/build"
export PKG_CONFIG_PATH="$work/installed/lib/pkgconfig"
g++ -std=c++17 -O3 tools/benchmark_demosaic/rtprocess.cpp -o "$work/ref" \
  $(pkg-config --libs --cflags libtiff-4 rtprocess)

export MOON_WORK=off OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1
moon update
moon build --release --target native cmd/moondng
cli=_build/native/release/build/cmd/moondng/moondng.exe
python3 -m venv "$work/venv"
py="$work/venv/bin/python"
"$py" -m pip install numpy Pillow tifffile imagecodecs
cache="$HOME/.cache/moondng"
"$py" tools/quality.py --cache "$cache" --fetch-only
# Choose an idle physical core on this machine with lscpu -p=CPU,CORE.
taskset -c 14,15 "$py" tools/quality.py --cache "$cache" --cli "$cli" --compare "$work/ref"
```

## Method

The script reads the four [CC0 inputs](../samples.tsv) with tifffile and imagecodecs, applies the linearization table when present, subtracts black, normalizes to white and balances the channels using AsShotNeutral. It rounds once to 16-bit linear RGB before dropping two colors per pixel. Every method reads the same uncompressed DNG for a given mosaic and writes a full-frame 16-bit PPM. A change to any measured channel fails the run.

PSNR uses all RGB components including the edges, with 1 as full scale. Chroma RMSE measures errors in R−G and B−G on the same scale. Higher PSNR and lower chroma RMSE are better. Each Bayer range spans RGGB, GRBG, GBRG and BGGR. LMMSE uses setting 2 (gamma and one median pass). The X-Trans pattern comes from #2644. Markesteijn uses three passes and CIELab with an identity camera matrix for these simulated inputs.

Timing covers process startup, reading the DNG, interpolation and writing the PPM. It compares the complete implementations. Only RGGB and X-Trans on photographs are timed. The quality run warms each method up, then five runs rotate the starting method. Every timed PPM must match the warm-up SHA-256. Hashing and scoring take place outside the timer.

## Results

Linux x86-64, one AMD Ryzen 7 6800H core (logical CPUs 14 and 15), moondng `ced405d`, moonc `1.0.0-rc3+59b6157b9`, GCC 16.2.1, libtiff 4.7.2 and librtprocess 0.12.0 with OpenMP off. Times are medians in milliseconds.

| Photograph | Bayer method | PSNR (dB) | Chroma RMSE | RGGB (ms) |
|---|---|---:|---:|---:|
| #1031 | Bilinear | 54.636–54.743 | 0.001876–0.001904 | 314.9 |
| #1031 | Malvar | 59.468–59.686 | 0.001088–0.001118 | 346.5 |
| #1031 | AHD | 60.170–60.372 | 0.001066–0.001095 | 2746.9 |
| #1031 | RCD | 62.006–62.220 | 0.000912–0.000943 | 190.6 |
| #1031 | LMMSE | 60.430–60.769 | 0.001072–0.001117 | 358.4 |
| #4264 | Bilinear | 39.612–39.769 | 0.010613–0.010835 | 404.8 |
| #4264 | Malvar | 46.307–46.685 | 0.005334–0.005520 | 443.9 |
| #4264 | AHD | 50.324–50.784 | 0.003175–0.003299 | 3652.3 |
| #4264 | RCD | 47.118–47.687 | 0.004347–0.004544 | 249.4 |
| #4264 | LMMSE | 52.057–52.177 | 0.002563–0.002678 | 430.0 |
| #6728 | Bilinear | 63.609–63.620 | 0.000678–0.000679 | 415.5 |
| #6728 | Malvar | 69.295–69.325 | 0.000388–0.000389 | 465.7 |
| #6728 | AHD | 70.892–70.896 | 0.000331–0.000331 | 3620.8 |
| #6728 | RCD | 70.211–70.244 | 0.000344–0.000345 | 238.3 |
| #6728 | LMMSE | 74.223–74.341 | 0.000221–0.000224 | 444.7 |
| #6734 | Bilinear | 45.010–45.915 | 0.005533–0.006374 | 374.5 |
| #6734 | Malvar | 46.138–46.265 | 0.004929–0.005616 | 389.0 |
| #6734 | AHD | 45.987–46.657 | 0.005080–0.005874 | 3030.9 |
| #6734 | RCD | 46.269–47.566 | 0.004840–0.005763 | 223.1 |
| #6734 | LMMSE | 45.212–45.279 | 0.006111–0.006479 | 426.2 |

| Photograph | X-Trans method | PSNR (dB) | Chroma RMSE | Time (ms) |
|---|---|---:|---:|---:|
| #1031 | moondng | 57.495 | 0.001662 | 716.2 |
| #1031 | Markesteijn | 61.175 | 0.001033 | 1114.2 |
| #4264 | moondng | 42.557 | 0.008479 | 915.6 |
| #4264 | Markesteijn | 46.460 | 0.005265 | 1492.5 |
| #6728 | moondng | 65.677 | 0.000635 | 992.8 |
| #6728 | Markesteijn | 68.619 | 0.000435 | 1563.7 |
| #6734 | moondng | 46.184 | 0.005882 | 697.9 |
| #6734 | Markesteijn | 45.880 | 0.006074 | 1140.4 |

The 768 × 768 synthetic pattern has sharp colored spokes. Its scores are separate from the photographs.

| Mosaic | Method | PSNR (dB) | Chroma RMSE |
|---|---|---:|---:|
| RGGB | Bilinear | 31.717 | 0.033543 |
| RGGB | Malvar | 31.209 | 0.037990 |
| RGGB | AHD | 30.323 | 0.040327 |
| RGGB | RCD | 33.927 | 0.026748 |
| RGGB | LMMSE | 28.748 | 0.050351 |
| X-Trans | moondng | 27.684 | 0.056294 |
| X-Trans | Markesteijn | 30.717 | 0.037284 |
