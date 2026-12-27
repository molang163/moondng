// SPDX-License-Identifier: Apache-2.0
// c++ -std=c++17 -O2 libraw-denoise.cpp -o libraw-denoise $(pkg-config --cflags --libs libraw)
#include <libraw/libraw.h>
#include <filesystem>
#include <iostream>
#include <string>

static int fail(const char* step, int code) {
    std::cerr << step << ": " << libraw_strerror(code) << '\n';
    return 1;
}

int main(int argc, char** argv) {
    const std::string mode = argc == 4 ? argv[3] : "";
    if (mode != "none" && mode != "fbdd1" && mode != "fbdd2" && mode != "wavelet") {
        std::cerr << "usage: libraw-denoise in.dng out.ppm none|fbdd1|fbdd2|wavelet\n";
        return 2;
    }
    if (std::filesystem::exists(std::filesystem::symlink_status(argv[2]))) {
        std::cerr << "output already exists\n";
        return 2;
    }

    LibRaw raw;
    auto& p = raw.imgdata.params;
    p.user_qual = 0;   // bilinear
    p.user_flip = 0;
    p.output_color = 0;
    p.use_auto_wb = p.use_camera_wb = p.use_camera_matrix = 0;
    for (auto& gain : p.user_mul) gain = 1;
    p.no_auto_bright = 1;
    p.adjust_maximum_thr = 0; // use DNG white level, not the measured peak
    p.bright = p.gamm[0] = p.gamm[1] = 1;
    p.output_bps = 16;
    p.fbdd_noiserd = mode == "fbdd1" ? 1 : mode == "fbdd2" ? 2 : 0;
    p.threshold = mode == "wavelet" ? 100.f : 0.f;

    if (int err = raw.open_file(argv[1])) return fail("open", err);
    const auto& id = raw.imgdata.idata;
    if (!id.dng_version || id.filters < 1000 || id.colors != 3) {
        std::cerr << "expected a Bayer DNG\n";
        return 1;
    }
    if (int err = raw.unpack()) return fail("unpack", err);
    const auto& c = raw.imgdata.color;
    const auto& s = raw.imgdata.sizes;
    std::cerr << "LibRaw " << LibRaw::version() << " " << s.width << "x" << s.height
              << " black=" << c.black << " white=" << c.maximum
              << " mode=" << mode << " fbdd=" << p.fbdd_noiserd << " threshold=" << p.threshold
              << " bilinear cameraRGB16 WB=1,1,1,1 gamma=1 bright=1 auto_bright=off\n";
    if (int err = raw.dcraw_process()) return fail("process", err);
    if (int err = raw.dcraw_ppm_tiff_writer(argv[2])) return fail("write", err);
}
