#!/bin/bash
# SPDX-License-Identifier: Apache-2.0
# From a moondng source root, on macOS 15 or later.
set -euo pipefail
cli="${1:-$HOME/.moon/bin/moondng}"
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
sw_vers
for mode in sdr hdr rgb dark; do
    args=(--exposure 1)
    case "$mode" in
        hdr)  args+=(--ultra-hdr);;
        rgb)  args+=(--ultra-hdr --rgb-gain-map);;
        dark) args=(--exposure -5 --ultra-hdr);;
    esac
    "$cli" develop examples/7280.dng "$dir/$mode.jpg" "${args[@]}"
    shasum -a 256 "$dir/$mode.jpg"
done
cd "$dir"
cat >check.m <<'OBJC'
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <ImageIO/ImageIO.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
static const size_t w = 1920, h = 1080;
static float *pixels(CGImageSourceRef src, CFStringRef request) {
    NSDictionary *opt = @{(id)kCGImageSourceDecodeRequest:(id)request,
                          (id)kCGImageSourceShouldAllowFloat:@YES};
    CGImageRef im = CGImageSourceCreateImageAtIndex(src, 0, (CFDictionaryRef)opt);
    if (!im || CGImageGetWidth(im) != w || CGImageGetHeight(im) != h) {
        fprintf(stderr,"Unexpected image or geometry\n"); exit(2);
    }
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceExtendedLinearSRGB);
    float *p = calloc(w*h*4, sizeof(float));
    CGContextRef c = CGBitmapContextCreate(p, w, h, 32, w*16, cs,
        kCGBitmapFloatComponents | kCGBitmapByteOrder32Host | kCGImageAlphaPremultipliedLast);
    if (!p || !c) exit(3);
    CGContextDrawImage(c, CGRectMake(0,0,w,h), im);
    CGContextRelease(c);
    CGColorSpaceRelease(cs);
    printf(" %zu-bpc", CGImageGetBitsPerComponent(im));
    CGImageRelease(im);
    return p;
}
int main(void) {
    @autoreleasepool {
        float *base = NULL;
        int bad = 0;
        for (NSString *path in @[@"sdr.jpg",@"hdr.jpg",@"rgb.jpg",@"dark.jpg"]) {
            CGImageSourceRef src = CGImageSourceCreateWithURL((CFURLRef)[NSURL fileURLWithPath:path], NULL);
            if (!src || !CGImageSourceGetCount(src)) return 4;
            CFDictionaryRef iso = CGImageSourceCopyAuxiliaryDataInfoAtIndex(src,0,kCGImageAuxiliaryDataTypeISOGainMap);
            CFDictionaryRef apple = CGImageSourceCopyAuxiliaryDataInfoAtIndex(src,0,kCGImageAuxiliaryDataTypeHDRGainMap);
            printf("%s ISO=%d Apple=%d", path.UTF8String, iso!=NULL, apple!=NULL);
            float *s = pixels(src,kCGImageSourceDecodeToSDR);
            float *v = pixels(src,kCGImageSourceDecodeToHDR);
            if (!base) base=s;
            float sPeak=0, hPeak=0, maxDiff=0, maxGain=0;
            size_t above=0, differs=0, errors=0;
            for (size_t i=0; i<w*h*4; i+=4) {
                float bright=0, diff=0;
                if (s[i+3]<0.99 || v[i+3]<0.99) errors++;
                for (int j=0;j<3;j++) {
                    size_t k=i+j;
                    if (!isfinite(v[k]) || !isfinite(s[k])) errors++;
                    sPeak=fmaxf(sPeak,s[k]); bright=fmaxf(bright,v[k]);
                    diff=fmaxf(diff,fabsf(s[k]-base[k]));
                    maxGain=fmaxf(maxGain,v[k]-s[k]);
                }
                hPeak=fmaxf(hPeak,bright); maxDiff=fmaxf(maxDiff,diff);
                above += bright>1.05; differs += diff>0;
            }
            int dark=[path isEqualToString:@"dark.jpg"], plain=(base==s);
            int ok = !errors && sPeak>0.01 && sPeak<1.03 && (dark || maxDiff<=0.001);
            if (plain || dark) ok &= !above && maxGain<0.025 && (!plain || (!iso && !apple));
            else ok &= above>0 && hPeak>1.2 && hPeak<4.3 && maxGain>0.2;
            printf(" SDR=%.6f HDR=%.6f above1.05=%zu lift=%.6f baseChanged=%zu maxBaseDelta=%.7f invalid=%zu %s\n",
                   sPeak,hPeak,above,maxGain,dark?0:differs,dark?0:maxDiff,errors,ok?"PASS":"FAIL");
            if (!ok) bad=1;
            if (iso) CFRelease(iso);
            if (apple) CFRelease(apple);
            CFRelease(src);
            free(v); if (!plain) free(s);
        }
        free(base);
        return bad;
    }
}
OBJC
xcrun clang -O2 -mmacosx-version-min=15.0 -framework Foundation -framework CoreGraphics -framework ImageIO check.m -o check
./check
