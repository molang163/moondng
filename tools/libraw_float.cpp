// Uncropped native-endian FP32 CFA samples for verify_storage.py.
#include <libraw.h>
#include <iostream>

int main(int argc, char **argv) {
    if (argc != 2) return 2;
    LibRaw raw;
    auto &params = raw.imgdata.rawparams;
    params.options &= ~LIBRAW_RAWOPTIONS_CONVERTFLOAT_TO_INT;
    params.use_dngsdk = 0;
    params.use_rawspeed = 0;
    int err = raw.open_file(argv[1]);
    if (!err) err = raw.unpack();
    if (err) {
        std::cerr << "LibRaw: " << libraw_strerror(err) << '\n';
        return 1;
    }
    const auto &data = raw.imgdata.rawdata;
    const size_t pitch = data.sizes.raw_pitch;
    const size_t row = data.sizes.raw_width * sizeof(float);
    if (!data.float_image || !row || pitch < row || !data.sizes.raw_height) {
        std::cerr << "No usable LibRaw float mosaic\n";
        return 1;
    }
    const char *pixels = reinterpret_cast<const char *>(data.float_image);
    for (size_t y = 0; y < data.sizes.raw_height; ++y)
        std::cout.write(pixels + y * pitch, row);
    return std::cout ? 0 : 1;
}
