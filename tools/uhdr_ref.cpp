// SPDX-License-Identifier: Apache-2.0
// Test-only decoder using the public libultrahdr API. See docs/ultra-hdr.md.
#include "ultrahdr_api.h"
#include <algorithm>
#include <cfloat>
#include <cmath>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <iomanip>
#include <iostream>
#include <memory>
#include <sstream>
#include <stdexcept>
#include <vector>

using namespace std;
namespace fs = std::filesystem;
static_assert(__BYTE_ORDER__ == __ORDER_LITTLE_ENDIAN__);

void check(uhdr_error_info_t s, const char* op) {
    if (s.error_code != UHDR_CODEC_OK)
        throw runtime_error(string(op) + " (" + to_string(s.error_code) + ") " +
                            (s.has_detail ? s.detail : "libuhdr error"));
}

int main(int argc, char** argv) try {
    if (argc < 3 || argc > 4) {
        cerr << "usage: uhdr_ref input.jpg output_prefix [display_boost >= 1]\n";
        return 2;
    }
    const string prefix = argv[2];
    float boost = FLT_MAX;
    if (argc == 4) {
        char* end = nullptr;
        boost = strtof(argv[3], &end);
        if (*end || !isfinite(boost) || boost < 1)
            throw runtime_error("display_boost must be finite and >= 1");
    }
    ifstream in(argv[1], ios::binary | ios::ate);
    if (!in || in.tellg() <= 0) throw runtime_error(string("cannot read or empty: ") + argv[1]);
    vector<char> data(in.tellg());
    if (!in.seekg(0).read(data.data(), data.size())) throw runtime_error("short read");
    for (auto suffix : {".base.jpg", ".gain.jpg", ".rgba16f", ".json"}) {
        string output = prefix + suffix;
        if (fs::exists(output) && fs::equivalent(output, argv[1]))
            throw runtime_error("input conflicts with output: " + output);
    }
    uhdr_compressed_image_t input{data.data(), data.size(), data.size(),
                                  UHDR_CG_UNSPECIFIED, UHDR_CT_UNSPECIFIED, UHDR_CR_UNSPECIFIED};
    unique_ptr<uhdr_codec_private_t, decltype(&uhdr_release_decoder)> decoder(
        uhdr_create_decoder(), uhdr_release_decoder);
    auto* d = decoder.get();
    if (!d) throw runtime_error("cannot create decoder");
    check(uhdr_dec_set_image(d, &input), "set_image");
    check(uhdr_dec_set_out_img_format(d, UHDR_IMG_FMT_64bppRGBAHalfFloat), "set_format");
    check(uhdr_dec_set_out_color_transfer(d, UHDR_CT_LINEAR), "set_transfer");
    check(uhdr_dec_set_out_max_display_boost(d, boost), "set_max_display_boost");
    check(uhdr_dec_probe(d), "probe");
    auto* base = uhdr_dec_get_base_image(d);
    auto* gain = uhdr_dec_get_gainmap_image(d);
    auto* m = uhdr_dec_get_gainmap_metadata(d);
    if (!base || !base->data || !base->data_sz || !gain || !gain->data || !gain->data_sz || !m)
        throw runtime_error("missing JPEG or gain map metadata");
    check(uhdr_decode(d), "decode");
    auto* out = uhdr_get_decoded_image(d);
    if (!out || !out->planes[0] || out->fmt != UHDR_IMG_FMT_64bppRGBAHalfFloat ||
        out->ct != UHDR_CT_LINEAR || out->stride[0] < out->w)
        throw runtime_error("missing or invalid linear RGBAF16 output");

    auto save = [&](const string& suffix, const void* bytes, size_t length,
                    unsigned rows = 1, size_t step = 0) {
        ofstream f(prefix + suffix, ios::binary);
        if (!f) throw runtime_error("cannot create " + prefix + suffix);
        for (unsigned y = 0; y < rows; ++y)
            f.write(static_cast<const char*>(bytes) + y * step, length);
        f.close();
        if (!f) throw runtime_error("cannot write " + prefix + suffix);
    };
    ostringstream json;
    json << setprecision(9) << "{\n  \"libuhdr\": \"" UHDR_LIB_VERSION_STR "\","
         << "\n  \"width\": " << out->w << ", \"height\": " << out->h
         << ",\n  \"gainmap_width\": " << uhdr_dec_get_gainmap_width(d)
         << ", \"gainmap_height\": " << uhdr_dec_get_gainmap_height(d)
         << ",\n  \"base_bytes\": " << base->data_sz << ", \"gainmap_bytes\": " << gain->data_sz
         << ",\n  \"source_stride_pixels\": " << out->stride[0]
         << ", \"row_bytes\": " << out->w * 8u
         << ",\n  \"format\": \"linear RGBAF16LE\", \"color_gamut\": " << out->cg
         << ",\n  \"display_boost\": " << min(boost, m->hdr_capacity_max)
         << ",\n  \"hdr_capacity_min\": " << m->hdr_capacity_min
         << ", \"hdr_capacity_max\": " << m->hdr_capacity_max
         << ",\n  \"use_base_cg\": " << m->use_base_cg;
    auto triple = [&](const char* name, const float* v) {
        json << ",\n  \"" << name << "\": [" << v[0] << ", " << v[1] << ", " << v[2] << "]";
    };
    triple("min_content_boost", m->min_content_boost);
    triple("max_content_boost", m->max_content_boost);
    triple("gamma", m->gamma);
    triple("offset_sdr", m->offset_sdr);
    triple("offset_hdr", m->offset_hdr);
    json << "\n}\n";
    auto metadata = json.str();
    save(".base.jpg", base->data, base->data_sz);
    save(".gain.jpg", gain->data, gain->data_sz);
    save(".rgba16f", out->planes[0], out->w * 8u, out->h, out->stride[0] * 8u);
    save(".json", metadata.data(), metadata.size());
    cout << metadata;
    return 0;
} catch (const exception& e) {
    cerr << "uhdr_ref: " << e.what() << '\n';
    return 1;
}
