// SPDX-License-Identifier: Apache-2.0
// External reference for the single-plane, 16-bit mosaics made by quality.py.
#include <rtprocess/librtprocess.h>
#include <tiffio.h>
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <fstream>
#include <iostream>
#include <memory>
#include <stdexcept>
#include <string>
#include <vector>

struct Plane {
    std::vector<float> data;
    std::vector<float *> rows;
    Plane(size_t w, size_t h) : data(w * h), rows(h) {
        for (size_t y = 0; y < h; ++y) rows[y] = data.data() + y * w;
    }
};

int main(int argc, char **argv) try {
    if (argc != 4) throw std::runtime_error("usage: rtprocess METHOD INPUT.dng OUTPUT.ppm");
    const std::string method = argv[1];
    std::unique_ptr<TIFF, decltype(&TIFFClose)> input(TIFFOpen(argv[2], "r"), TIFFClose);
    TIFF *tif = input.get();
    uint32_t w, h;
    uint16_t bits, channels, count, *dim;
    uint8_t *pattern;
    if (!tif || !TIFFGetField(tif, TIFFTAG_IMAGEWIDTH, &w) ||
        !TIFFGetField(tif, TIFFTAG_IMAGELENGTH, &h) ||
        !TIFFGetFieldDefaulted(tif, TIFFTAG_SAMPLESPERPIXEL, &channels) || channels != 1 ||
        !TIFFGetField(tif, TIFFTAG_BITSPERSAMPLE, &bits) || bits != 16 ||
        !TIFFGetField(tif, TIFFTAG_CFAREPEATPATTERNDIM, &dim) ||
        !TIFFGetField(tif, TIFFTAG_CFAPATTERN, &count, &pattern) ||
        dim[0] != dim[1] || (dim[0] != 2 && dim[0] != 6) || count != dim[0] * dim[1])
        throw std::runtime_error("expected a simulated Bayer or X-Trans mosaic");

    Plane raw(w, h), red(w, h), green(w, h), blue(w, h);
    std::vector<uint16_t> line(w);
    for (uint32_t y = 0; y < h; ++y) {
        if (TIFFReadScanline(tif, line.data(), y) < 0) throw std::runtime_error("read row");
        std::copy(line.begin(), line.end(), raw.rows[y]);
    }
    auto keep_going = [](double) { return false; };
    auto src = raw.rows.data(), r = red.rows.data(), g = green.rows.data(), b = blue.rows.data();
    rpError status;
    if (dim[0] == 6 && method == "markesteijn") {
        unsigned cfa[6][6];
        for (int i = 0; i < 36; ++i) cfa[i / 6][i % 6] = pattern[i];
        const float camera[3][4] = {{1, 0, 0, 0}, {0, 1, 0, 0}, {0, 0, 1, 0}};
        status = markesteijn_demosaic(w, h, src, r, g, b, cfa, camera, keep_going, 3, true);
    } else if (dim[0] == 2 && (method == "rcd" || method == "lmmse")) {
        const unsigned cfa[2][2] = {{pattern[0], pattern[1]}, {pattern[2], pattern[3]}};
        status = method == "rcd" ? rcd_demosaic(w, h, src, r, g, b, cfa, keep_going)
                                  : lmmse_demosaic(w, h, src, r, g, b, cfa, keep_going, 2);
    } else {
        throw std::runtime_error("method does not match the mosaic");
    }
    if (status != RP_NO_ERROR) throw std::runtime_error("librtprocess demosaicing failed");

    std::ofstream out(argv[3], std::ios::binary);
    out.exceptions(std::ios::badbit | std::ios::failbit);
    out << "P6\n" << w << ' ' << h << "\n65535\n";
    std::vector<unsigned char> row(6 * w);
    for (uint32_t y = 0; y < h; ++y) {
        auto *p = row.data();
        for (uint32_t x = 0; x < w; ++x) {
            for (float v : {r[y][x], g[y][x], b[y][x]}) {
                if (!std::isfinite(v)) throw std::runtime_error("non-finite output");
                auto code = static_cast<uint16_t>(std::clamp(v, 0.f, 65535.f) + .5f);
                *p++ = code >> 8;
                *p++ = code & 255;
            }
        }
        out.write(reinterpret_cast<char *>(row.data()), row.size());
    }
    out.close();
    return 0;
} catch (const std::exception &e) {
    std::cerr << e.what() << '\n';
    return 1;
}
