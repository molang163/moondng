// SPDX-License-Identifier: Apache-2.0
// Independent test executable only. Requires a local Adobe DNG SDK build.
#include "dng_camera_profile.h"
#include "dng_file_stream.h"
#include "dng_host.h"
#include "dng_image_writer.h"
#include "dng_info.h"
#include "dng_negative.h"
#include "dng_tag_values.h"
#include "dng_xmp_sdk.h"
#include <filesystem>
#include <iostream>
#include <stdexcept>
#include <string>

struct XmpRuntime {
    XmpRuntime() { dng_xmp_sdk::InitializeSDK(); }
    ~XmpRuntime() { dng_xmp_sdk::TerminateSDK(); }
};

int main(int argc, char** argv) try {
    if (argc != 4) {
        std::cerr << "usage: dcp_sdk INPUT.dng MOONDNG.dcp NEW-SDK.dcp\n";
        return 2;
    }
    XmpRuntime runtime;
    dng_host host;
    dng_file_stream in(argv[1]);
    dng_info info;
    info.Parse(host, in);
    info.PostParse(host);
    if (!info.IsValidDNG()) throw std::runtime_error("invalid DNG");
    AutoPtr<dng_negative> negative(host.Make_dng_negative());
    negative->Parse(host, in, info);
    negative->PostParse(host, in, info);

    dng_file_stream file(argv[2]);
    const bool little = file.Get_uint8() == 'I';
    file.SetReadPosition(0);
    dng_camera_profile candidate;
    if (!candidate.ParseExtended(file) || !candidate.IsValid(negative->ColorChannels()))
        throw std::runtime_error("SDK rejected external profile");
    const auto& model = candidate.UniqueCameraModelRestriction();
    if (model.NotEmpty() && model != negative->ModelName())
        throw std::runtime_error("external model mismatch");
    for (uint32 i = 0; i < negative->ProfileCount(); ++i) {
        const auto& profile = negative->ProfileByIndex(i);
        if (!profile.EqualData(candidate)) continue;
        if (profile.EmbedPolicy() != 0 && profile.EmbedPolicy() != 3)
            throw std::runtime_error("embedded profile cannot be copied");
        if (std::filesystem::exists(std::filesystem::symlink_status(argv[3])))
            throw std::runtime_error("output already exists");
        // SDK 1.7.1 serializes custom IlluminantData into a native-endian
        // byte block. Exercise the opposite order only for standard lights.
        const bool custom = profile.CalibrationIlluminant1() == lsOther ||
                            profile.CalibrationIlluminant2() == lsOther ||
                            profile.CalibrationIlluminant3() == lsOther;
        tiff_dng_extended_color_profile writer(profile);
        {
            dng_file_stream out(argv[3], true);
            if (!custom) out.SetBigEndian(little);
            writer.Put(host, out);
            out.Flush();
        }
        dng_file_stream written(argv[3]);
        dng_camera_profile roundtrip;
        if (!roundtrip.ParseExtended(written) || !candidate.EqualData(roundtrip))
            throw std::runtime_error("SDK rewrite changed profile render data");
        std::cout << "SDK profile " << i << " matches, " << negative->ColorChannels()
                  << " planes, " << negative->ModelName().Get() << '\n';
        return 0;
    }
    throw std::runtime_error("render data differs from every embedded profile");
} catch (const std::exception& e) {
    std::cerr << e.what() << '\n';
    return 1;
} catch (const dng_exception& e) {
    std::cerr << "DNG SDK error " << e.ErrorCode() << '\n';
    return 1;
}
