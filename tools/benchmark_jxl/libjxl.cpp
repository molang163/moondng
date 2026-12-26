// SPDX-License-Identifier: Apache-2.0
// Standalone single-threaded reference. Never linked into moondng.
#include <jxl/decode.h>
#include <algorithm>
#include <chrono>
#include <cstdint>
#include <fstream>
#include <iostream>
#include <memory>
#include <stdexcept>
#include <vector>

using Block = std::vector<uint16_t>;

static void check(bool ok, const char *what) {
    if (!ok) throw std::runtime_error(what);
}

static Block decode(const uint8_t *bytes, size_t size) {
    std::unique_ptr<JxlDecoder, decltype(&JxlDecoderDestroy)> dec(
        JxlDecoderCreate(nullptr), JxlDecoderDestroy);
    auto *d = dec.get();
    // With no parallel runner, libjxl runs on the calling thread.
    check(d && JxlDecoderSubscribeEvents(d, JXL_DEC_FULL_IMAGE) == JXL_DEC_SUCCESS &&
          JxlDecoderSetInput(d, bytes, size) == JXL_DEC_SUCCESS, "decoder setup");
    JxlDecoderCloseInput(d);
    Block pixels;
    bool complete = false;
    for (;;) {
        const auto status = JxlDecoderProcessInput(d);
        if (status == JXL_DEC_NEED_IMAGE_OUT_BUFFER) {
            JxlBasicInfo info;
            check(JxlDecoderGetBasicInfo(d, &info) == JXL_DEC_SUCCESS, "image header");
            JxlPixelFormat fmt{info.num_color_channels, JXL_TYPE_UINT16, JXL_NATIVE_ENDIAN, 0};
            size_t n = 0;
            check(JxlDecoderImageOutBufferSize(d, &fmt, &n) == JXL_DEC_SUCCESS, "buffer size");
            pixels.resize(n / sizeof(uint16_t));
            check(JxlDecoderSetImageOutBuffer(d, &fmt, pixels.data(), n) == JXL_DEC_SUCCESS, "buffer");
        } else if (status == JXL_DEC_FULL_IMAGE) {
            complete = true;
        } else {
            check(status == JXL_DEC_SUCCESS && complete, "incomplete JPEG XL block");
            return pixels;
        }
    }
}

int main(int argc, char **argv) try {
    check(argc == 3, "usage: libjxl-bench INPUT.dng INDEX.txt");
    std::ifstream file(argv[1], std::ios::binary | std::ios::ate), index(argv[2]);
    check(file && index && file.tellg() > 0, "read input files");
    std::vector<uint8_t> bytes(file.tellg());
    file.seekg(0);
    check(bool(file.read(reinterpret_cast<char *>(bytes.data()), bytes.size())), "short DNG");
    std::vector<std::pair<size_t, size_t>> blocks;
    for (size_t offset, length; index >> offset;) {
        check(index >> length && length && offset <= bytes.size() &&
              length <= bytes.size() - offset, "bad block range");
        blocks.emplace_back(offset, length);
    }
    check(index.eof() && !blocks.empty(), "bad index");
    auto run = [&] {
        std::vector<Block> image;
        for (auto [offset, size] : blocks) image.push_back(decode(bytes.data() + offset, size));
        return image;
    };
    const auto warm = run();
    size_t count = 0;
    for (const auto &tile : warm) count += tile.size();
    std::cout << "libjxl " << blocks.size() << " blocks, " << count << " samples\ntimes (ms)";
    using Clock = std::chrono::steady_clock;
    std::vector<double> times;
    for (int i = 0; i < 3; ++i) {
        const auto start = Clock::now();
        const auto pixels = run();
        times.push_back(std::chrono::duration<double, std::milli>(Clock::now() - start).count());
        check(pixels == warm, "libjxl samples differ from warm-up");
        std::cout << ' ' << times.back();
    }
    std::sort(times.begin(), times.end());
    std::cout << "\nmedian " << times[1] << " ms\n";
} catch (const std::exception &e) {
    std::cerr << e.what() << '\n';
    return 1;
}
