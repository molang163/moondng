// Test-only helper for verify_convert.py. Emit uncropped, native-endian samples.
#include <libraw.h>
#include <cstdio>
#include <cstring>

int main(int argc, char **argv) {
    const bool stored = argc == 4 && std::strcmp(argv[3], "--stored") == 0;
    if (argc != 3 && !stored) return 2;
    LibRaw reader;
    auto &params = reader.imgdata.rawparams;
    params.options &= ~LIBRAW_RAWOPTIONS_CONVERTFLOAT_TO_INT;
    params.use_dngsdk = 0;
    params.use_rawspeed = 0;
    int error = reader.open_file(argv[1]);
    if (!error && stored) {
        // Preserve codes before the linearization table, as in libraw_compare.
        for (unsigned i = 0; i != 65536; ++i) reader.imgdata.color.curve[i] = i;
    }
    if (!error) error = reader.unpack();
    if (error) {
        std::fprintf(stderr, "LibRaw: %s\n", libraw_strerror(error));
        return 1;
    }

    const auto &data = reader.imgdata.rawdata;
    const auto &size = data.sizes;
    const void *pixels = nullptr;
    unsigned channels = 1, bytes = 2;
    if (data.raw_image) pixels = data.raw_image;
    else if (data.color3_image) { pixels = data.color3_image; channels = 3; }
    else if (data.color4_image) { pixels = data.color4_image; channels = 4; }
    else if (data.float_image) { pixels = data.float_image; bytes = 4; }
    else if (data.float3_image) { pixels = data.float3_image; channels = 3; bytes = 4; }
    else if (data.float4_image) { pixels = data.float4_image; channels = 4; bytes = 4; }

    const size_t row = size.raw_width * channels * bytes;
    const size_t pitch = size.raw_pitch ? size.raw_pitch : row;
    if (!pixels || !row || !size.raw_height || pitch < row) {
        std::fprintf(stderr, "No usable LibRaw raster\n");
        return 1;
    }
    FILE *file = std::fopen(argv[2], "wbx");
    if (!file) return 2;
    for (size_t y = 0; y < size.raw_height; ++y) {
        if (std::fwrite(static_cast<const char *>(pixels) + y * pitch, 1, row, file) != row)
            return 2;
    }
    if (std::fclose(file)) return 2;
    std::printf("%s %u %u %u %u\n", bytes == 2 ? "uint" : "float",
                unsigned(size.raw_width), unsigned(size.raw_height), channels, bytes);
}
