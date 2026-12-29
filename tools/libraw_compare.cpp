// Test-only reference. Compare sensor samples before any crop or rendering.
#include <libraw.h>
#include <algorithm>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <iostream>
#include <vector>

#ifdef MOONDNG_USE_DNGSDK
#include "dng_host.h"
#include "dng_xmp_sdk.h"
struct XmpRuntime {
    XmpRuntime() { dng_xmp_sdk::InitializeSDK(); }
    ~XmpRuntime() { dng_xmp_sdk::TerminateSDK(); }
};
#endif

int main(int argc, char **argv) {
    bool stored = false, second = false;
    if (argc < 3 || argc > 5) {
        std::cerr << "usage: libraw_compare input.dng actual.raw|- [--stored] [--second]\n"
                     "       libraw_compare input.dng - --float\n";
        return 2;
    }
    const bool floating = argc == 4 && !std::strcmp(argv[2], "-") && !std::strcmp(argv[3], "--float");
    for (int i = 3; !floating && i < argc; ++i) {
        if (!stored && !std::strcmp(argv[i], "--stored")) stored = true;
        else if (!second && !std::strcmp(argv[i], "--second")) second = true;
        else return 2;
    }
#ifdef MOONDNG_USE_DNGSDK
    XmpRuntime xmp;
    dng_host host;
#endif
    LibRaw raw;
    if (floating) {
#if LIBRAW_VERSION >= LIBRAW_MAKE_VERSION(0, 21, 0)
        auto &params = raw.imgdata.rawparams;
        params.options &= ~LIBRAW_RAWOPTIONS_CONVERTFLOAT_TO_INT;
        params.use_dngsdk = 0;
        params.use_rawspeed = 0;
#else
        std::cerr << "Float comparisons require LibRaw 0.21 or newer\n";
        return 2;
#endif
    }
    if (second) {
#if LIBRAW_VERSION >= LIBRAW_MAKE_VERSION(0, 21, 0)
        raw.imgdata.rawparams.shot_select = 1;
#else
        raw.imgdata.params.shot_select = 1;
#endif
    }
#ifdef MOONDNG_USE_DNGSDK
    // LibRaw 0.22.3 always delegates JPEG XL to the SDK when available.
    // Keep its native decoders for other formats and request stage 1.
    raw.set_dng_host(&host);
    raw.imgdata.rawparams.use_dngsdk = LIBRAW_DNG_NONE;
    raw.imgdata.rawparams.options &= ~(
        LIBRAW_RAWOPTIONS_DNG_STAGE2 | LIBRAW_RAWOPTIONS_DNG_STAGE3 |
        LIBRAW_RAWOPTIONS_DNG_STAGE2_IFPRESENT | LIBRAW_RAWOPTIONS_DNG_STAGE3_IFPRESENT |
        LIBRAW_RAWOPTIONS_DNG_STAGE23_IFPRESENT_JPGJXL);
#endif
    int err = raw.open_file(argv[1]);
    if (!err && second && raw.imgdata.idata.raw_count != 2) {
        std::cerr << "LibRaw did not find two readings\n";
        return 1;
    }
    if (!err && stored) {
        // LibRaw normally expands LinearizationTable while unpacking. Use
        // an identity curve for the separate pre-table comparison only.
        for (unsigned i = 0; i != 65536; ++i) raw.imgdata.color.curve[i] = i;
    }
    if (!err) err = raw.unpack();
    if (err) {
        std::cerr << "LibRaw: " << libraw_strerror(err) << '\n';
        return 1;
    }

    const auto &data = raw.imgdata.rawdata;
    const size_t width = data.sizes.raw_width, height = data.sizes.raw_height;
    const size_t pitch = data.sizes.raw_pitch;
    if (floating) {
        const size_t channels = data.float_image ? 1 : data.float3_image ? 3 : 0;
        const size_t row = width * channels * sizeof(float);
        if (!row || !height || pitch < row) {
            std::cerr << "No usable LibRaw float mosaic or RGB raster\n";
            return 1;
        }
        // Preserve the reference geometry even if the sample count matches.
        std::cout << height << ' ' << width << ' ' << channels << '\n';
        const char *pixels = channels == 1 ? reinterpret_cast<const char *>(data.float_image)
                                           : reinterpret_cast<const char *>(data.float3_image);
        for (size_t y = 0; y < height; ++y)
            std::cout.write(pixels + y * pitch, row);
        return std::cout ? 0 : 1;
    }
    // The integer LinearRaw decoders may pad each RGB pixel to four words.
    const size_t step = data.raw_image ? 1 : data.color3_image ? 3 : data.color4_image ? 4 : 0;
    const size_t channels = step == 1 ? 1 : 3;
    if (!step || !width || !height || pitch < 2 * width * step || pitch % (2 * step) ||
        (channels == 3 && raw.imgdata.idata.colors != 3)) {
        std::cerr << "No usable LibRaw uint16 mosaic or RGB raster\n";
        return 1;
    }
    // Native-endian reference for the independent NumPy renderer on DNG 1.0.
    if (!std::strcmp(argv[2], "-")) {
        if (!data.raw_image) return 2;
        for (size_t y = 0; y < height; ++y)
            std::cout.write(reinterpret_cast<const char *>(data.raw_image + y * (pitch / 2)), 2 * width);
        return std::cout ? 0 : 1;
    }
    std::ifstream actual(argv[2], std::ios::binary | std::ios::ate);
    if (!actual) {
        std::cerr << "Cannot open " << argv[2] << '\n';
        return 1;
    }
    const std::streamoff bytes = width * height * channels * 2;
    if (actual.tellg() != bytes) {
        std::cerr << "LibRaw " << width << 'x' << height << 'x' << channels
                  << ": Expected " << bytes << " bytes, got " << actual.tellg() << '\n';
        return 1;
    }
    actual.seekg(0);
    size_t differences = 0;
    int max_abs = 0;
    std::vector<unsigned char> row(2 * width * channels);
    for (size_t y = 0; y < height; ++y) {
        if (!actual.read(reinterpret_cast<char *>(row.data()), row.size())) {
            std::cerr << "Cannot read row " << y << '\n';
            return 1;
        }
        const size_t start = y * (pitch / (2 * step));
        for (size_t i = 0; i < width * channels; ++i) {
            const size_t x = i / channels, c = i % channels;
            const auto expected = step == 1 ? data.raw_image[start + x] :
                                  step == 3 ? data.color3_image[start + x][c] :
                                              data.color4_image[start + x][c];
            const int sample = row[2 * i] | (row[2 * i + 1] << 8);
            if (sample == expected) continue;
            max_abs = std::max(max_abs, std::abs(sample - int(expected)));
            ++differences;
            if (differences == 1) {
                std::cerr << "First mismatch at x=" << x << " y=" << y
                          << " channel=" << c << " (zero-based): LibRaw=" << expected
                          << " moondng=" << sample << '\n';
            }
        }
    }
    std::cout << (stored ? "Stored, identity curve: " : "Unpack: ") << "LibRaw " << LibRaw::version() << ", " << width << 'x' << height
              << 'x' << channels << ", pitch=" << pitch << ", differences=" << differences
              << '/' << width * height * channels << ", max_abs=" << max_abs << '\n';
    return differences ? 1 : 0;
}
