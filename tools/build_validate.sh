#!/bin/bash
# Build Adobe's public DNG SDK locally. Run in an empty temporary directory.
set -euo pipefail
if [[ $(uname -s) = Darwin ]]; then
    export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1
    brew list --versions jpeg-xl >/dev/null || brew install jpeg-xl
    brew list --versions jpeg-turbo >/dev/null || brew install jpeg-turbo
    jxl=$(brew --prefix jpeg-xl)
    jpeg=$(brew --prefix jpeg-turbo)
    export SDK_CFLAGS="-I$jxl/include -I$jpeg/include"
    SDK_LDFLAGS="-L$jxl/lib -L$jpeg/lib"
else
    export SDK_CFLAGS=""
    SDK_LDFLAGS=""
fi
if [[ ! -f sdk.zip ]]; then
    curl --fail --location --retry 3 --connect-timeout 15 --max-time 160 \
      https://download.adobe.com/pub/adobe/dng/dng_sdk_1_7_1_2835_20261208.zip -o sdk.zip
fi
echo '4bd01a0346ab1cd41f971e644b94a94e4119311a7a7dea5568e3a258526294f3  sdk.zip' | shasum -a 256 -c -
unzip -qo sdk.zip 'dng_sdk_1_7_1/dng_sdk/source/*' 'dng_sdk_1_7_1/xmp/toolkit/*'
src=dng_sdk_1_7_1/dng_sdk/source
xmp=dng_sdk_1_7_1/xmp/toolkit
mkdir -p obj
# Use the SDK's portable POSIX code path with the XMP core, libjpeg and libjxl.
export CXXFLAGS="-std=c++17 -O1 -w -ferror-limit=3 -include cstring -include cstdio -include ctime -include cstdint -include cstdlib -include limits -include cfloat -include climits -include memory -include algorithm -include tuple -include unistd.h -DqLinux=1 -DqDNGValidateTarget=1 -DqDNGUseXMP=1 -DqDNGXMPFiles=0 -DqDNGSupportVC5=0 -DqDNGUseLibJPEG=1 -I$src -I$xmp -I$xmp/public/include -I$xmp/XMPCore/third-party/boost -DUNIX_ENV=1 -DAdobePrivate=1 -DENABLE_CPP_DOM_MODEL=0 -DXMP_StaticBuild=1 -DNDEBUG"
export XMPFLAGS="-DBUILDING_XMPCORE_LIB=1 -DXMP_COMPONENT_INT_NAMESPACE=AdobeXMPCore_Int -DBUILDING_XMPCORE_AS_STATIC=1"
printf '%s\n' "$xmp"/XMPCore/source/{WXMP*,XMP*,CoreObjectFactoryImpl,ExpatAdapter,ParseRDF}.cpp \
    "$xmp"/source/{UnicodeConversions,XML_Node,XMP_LibUtils}.cpp \
    "$xmp"/third-party/zuid/sources/*.cpp "$src"/*.cpp |
  xargs -P "${JOBS:-3}" -n 1 bash -ec '
    if [[ $0 = */dng_sdk/source/* ]]; then XMPFLAGS=""; fi
    clang++ $CXXFLAGS $SDK_CFLAGS $XMPFLAGS -c "$0" -o "obj/$(basename "$0" .cpp).o"
  '
clang++ obj/*.o -o dng_validate $SDK_LDFLAGS -pthread -lz -ljpeg -ljxl -ljxl_threads -lexpat
./dng_validate 2>&1 | head -n 2 || true
