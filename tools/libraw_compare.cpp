// Test-only reference. Compare sensor samples before any crop or rendering.
#include <libraw.h>
#include <cstring>
#include <fstream>
#include <iostream>
#include <vector>

int main(int argc, char **argv) {
    const bool stored = argc == 4 && !std::strcmp(argv[3], "--stored");
    if (argc != 3 && !stored) {
        std::cerr << "usage: libraw_compare input.dng actual.raw|- [--stored]\n";
        return 2;
    }
    LibRaw raw;
    int err = raw.open_file(argv[1]);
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
    if (!data.raw_image || !width || !height || pitch < 2 * width || pitch % 2) {
        std::cerr << "No usable LibRaw uint16 sensor plane\n";
        return 1;
    }
    // Native-endian reference for the independent NumPy renderer on DNG 1.0.
    if (!std::strcmp(argv[2], "-")) {
        for (size_t y = 0; y < height; ++y)
            std::cout.write(reinterpret_cast<const char *>(data.raw_image + y * (pitch / 2)), 2 * width);
        return std::cout ? 0 : 1;
    }
    std::ifstream actual(argv[2], std::ios::binary | std::ios::ate);
    if (!actual) {
        std::cerr << "Cannot open " << argv[2] << '\n';
        return 1;
    }
    const std::streamoff bytes = width * height * 2;
    if (actual.tellg() != bytes) {
        std::cerr << "Expected " << bytes << " bytes, got " << actual.tellg() << '\n';
        return 1;
    }
    actual.seekg(0);
    size_t differences = 0;
    std::vector<unsigned char> row(2 * width);
    for (size_t y = 0; y < height; ++y) {
        if (!actual.read(reinterpret_cast<char *>(row.data()), row.size())) {
            std::cerr << "Cannot read row " << y << '\n';
            return 1;
        }
        const auto *expected = data.raw_image + y * (pitch / 2);
        for (size_t x = 0; x < width; ++x) {
            const int sample = row[2 * x] | (row[2 * x + 1] << 8);
            if (sample == expected[x]) continue;
            ++differences;
            if (differences == 1) {
                std::cerr << "First mismatch at x=" << x << " y=" << y
                          << " (zero-based): LibRaw=" << expected[x]
                          << " moondng=" << sample << '\n';
            }
        }
    }
    std::cout << (stored ? "Stored, identity curve: " : "Unpack: ") << "LibRaw " << LibRaw::version() << ", " << width << 'x' << height
              << ", pitch=" << pitch << ", differences=" << differences
              << '/' << width * height << '\n';
    return differences ? 1 : 0;
}
