// SPDX-License-Identifier: Apache-2.0
// Test-only reader. Link with the Adobe XMP Toolkit to inspect DNG tag 700.
#include <fstream>
#include <iostream>
#include <iterator>
#include <string>
#include <nlohmann/json.hpp>
#define TXMP_STRING_TYPE std::string
#define XMP_INCLUDE_XMPFILES 0
#include "XMP.incl_cpp"

static int read_crs(const std::string& packet) {
    SXMPMeta meta;
    // Decline SDK recovery, which otherwise silently drops duplicate fields.
    meta.SetErrorCallback([](void*, XMP_ErrorSeverity, XMP_Int32, XMP_StringPtr) {
        return false;
    });
    meta.ParseFromBuffer(packet.data(), static_cast<XMP_StringLen>(packet.size()));
    SXMPIterator properties(meta, kXMP_NS_CameraRaw,
                            kXMP_IterJustLeafNodes | kXMP_IterOmitQualifiers);
    nlohmann::json values = nlohmann::json::object();
    std::string path, value;
    while (properties.Next(nullptr, &path, &value)) {
        // Keep the SDK paths of nested properties, including array indices.
        values[path.substr(path.find(':') + 1)] = value;
    }
    if (values.empty()) {
        std::cerr << "No Camera Raw properties in " << kXMP_NS_CameraRaw << '\n';
        return 1;
    }
    std::cout << values.dump(2) << '\n';
    return 0;
}

int main(int argc, char** argv) {
    if (argc != 2) {
        std::cerr << "usage: read-crs TAG700.xmp\n";
        return 2;
    }
    std::ifstream input(argv[1], std::ios::binary);
    if (!input) {
        std::cerr << "Cannot open XMP packet\n";
        return 2;
    }
    std::string packet(std::istreambuf_iterator<char>(input), {});
    if (!SXMPMeta::Initialize()) return 2;
    int status = 1;
    try {
        status = read_crs(packet);
    } catch (const XMP_Error& error) {
        std::cerr << "Adobe XMP " << error.GetID() << ": " << error.GetErrMsg() << '\n';
    }
    SXMPMeta::Terminate();
    return status;
}
