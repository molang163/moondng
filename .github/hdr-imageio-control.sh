#!/bin/bash
# SPDX-License-Identifier: Apache-2.0
# macOS >=15, run from source root: bash hdr-imageio-control.sh ~/.moon/bin/moondng
# Input: CC0 examples/7280.dng and a four-band synthetic test (libultrahdr 2.0.2).
# google.jpg: 64x64 RGBA half-float 4 stripes v=.125,.4,1.25,3.5; RGB=(v,v,v), A=1.
# ultrahdr_app -m 0 -p control.rgba16 -a 4 -t 0 -C 0 -w 64 -h 64 -M 0 -s 4 -L 812 -z google.jpg
set -euo pipefail
cli="${1:-$HOME/.moon/bin/moondng}"
sw_vers
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
"$cli" develop examples/7280.dng "$dir/sdr.jpg" --exposure 1
"$cli" develop examples/7280.dng "$dir/hdr.jpg" --exposure 1 --ultra-hdr
"$cli" develop examples/7280.dng "$dir/rgb.jpg" --exposure 1 --ultra-hdr --rgb-gain-map
cd "$dir"
cat >control.m <<'CODE'
// SPDX-License-Identifier: Apache-2.0
#import <Foundation/Foundation.h>
#import <CoreImage/CoreImage.h>
#import <ImageIO/ImageIO.h>
#import <CoreGraphics/CoreGraphics.h>
static CIImage *chart(CGColorSpaceRef linear, BOOL high) {
    static const float light[4] = {0.125, 0.4, 1.25, 3.5};
    NSMutableData *data=[NSMutableData dataWithLength:256*256*16];
    float *p=data.mutableBytes;
    for (int i=0;i<256*256;i++) {
        float v=light[(i%256)/64];
        if (!high && v>1) v=1;
        p[i*4]=p[i*4+1]=p[i*4+2]=v;
        p[i*4+3]=1;
    }
    return [CIImage imageWithBitmapData:data bytesPerRow:256*16 size:CGSizeMake(256,256)
                          format:kCIFormatRGBAf colorSpace:linear];
}
int main(void) {
    @autoreleasepool {
        CGColorSpaceRef linear=CGColorSpaceCreateWithName(kCGColorSpaceExtendedLinearSRGB);
        CGColorSpaceRef display=CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        CIContext *c=[CIContext contextWithOptions:@{kCIContextUseSoftwareRenderer:@YES}];
        CIImage *hi=chart(linear,YES), *lo=chart(linear,NO);
        NSData *jpg=[c JPEGRepresentationOfImage:lo colorSpace:display
                   options:@{kCIImageRepresentationHDRImage:hi}];
        printf("Apple Core Image control %lu bytes\n",(unsigned long)jpg.length);
        if (![jpg writeToFile:@"apple.jpg" atomically:YES]) return 1;
        CGColorSpaceRelease(display);
        CGColorSpaceRelease(linear);
    }
    return 0;
}

CODE
cat >inspect.m <<'CODE'
// SPDX-License-Identifier: Apache-2.0
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <ImageIO/ImageIO.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
static float peak(CGImageSourceRef src, CFStringRef request, size_t *bright) {
    NSDictionary *opt=@{(id)kCGImageSourceDecodeRequest:(id)request,
                         (id)kCGImageSourceShouldAllowFloat:@YES};
    CGImageRef im=CGImageSourceCreateImageAtIndex(src,0,(CFDictionaryRef)opt);
    if (!im) return -1;
    size_t w=CGImageGetWidth(im),h=CGImageGetHeight(im);
    float *p=calloc(w*h*4,sizeof(float));
    CGColorSpaceRef cs=CGColorSpaceCreateWithName(kCGColorSpaceExtendedLinearSRGB);
    CGContextRef c=CGBitmapContextCreate(p,w,h,32,w*16,cs,
            kCGBitmapFloatComponents|kCGBitmapByteOrder32Host|kCGImageAlphaPremultipliedLast);
    if (!p || !c) exit(3);
    CGContextDrawImage(c,CGRectMake(0,0,w,h),im);
    float peak=0;
    *bright=0;
    for (size_t i=0;i<w*h*4;i+=4) {
        float v=fmaxf(p[i],fmaxf(p[i+1],p[i+2]));
        if (!isfinite(v) || p[i+3]<0.99) exit(4);
        peak=fmaxf(peak,v);
        *bright+=v>1.05;
    }
    printf(" %zu-bpc",CGImageGetBitsPerComponent(im));
    free(p); CGContextRelease(c); CGColorSpaceRelease(cs); CGImageRelease(im);
    return peak;
}
int main(int argc, char **argv) {
    int invalid=0,control=0;
    for (int i=1;i<argc;i++) @autoreleasepool {
        NSString *path=[NSString stringWithUTF8String:argv[i]];
        CGImageSourceRef src=CGImageSourceCreateWithURL((CFURLRef)[NSURL fileURLWithPath:path],NULL);
        if (!src || !CGImageSourceGetCount(src)) {printf("%s cannot open\n",argv[i]);invalid++;continue;}
        CFDictionaryRef iso=CGImageSourceCopyAuxiliaryDataInfoAtIndex(src,0,kCGImageAuxiliaryDataTypeISOGainMap);
        CFDictionaryRef apple=CGImageSourceCopyAuxiliaryDataInfoAtIndex(src,0,kCGImageAuxiliaryDataTypeHDRGainMap);
        printf("%s count=%zu ISO=%d Apple=%d",argv[i],CGImageSourceGetCount(src),iso!=NULL,apple!=NULL);
        size_t s=0,h=0;
        float sp=peak(src,kCGImageSourceDecodeToSDR,&s);
        float hp=peak(src,kCGImageSourceDecodeToHDR,&h);
        printf(" SDR=%.6f HDR=%.6f above1.05=%zu\n",sp,hp,h);
        if (sp<=0 || hp<=0) invalid++;
        if ([path isEqualToString:@"sdr.jpg"] && (iso || apple || h)) invalid++;
        if (([path isEqualToString:@"apple.jpg"] || [path isEqualToString:@"google.jpg"] ||
             [path hasPrefix:@"google-"]) && hp>1.2 && h) control++;
        if (iso) CFRelease(iso);
        if (apple) CFRelease(apple);
        CFRelease(src);
    }
    printf("positive controls=%d invalid readings=%d\n",control,invalid);
    return !control || invalid;
}

CODE
cat >cases.py <<'CODE'
# SPDX-License-Identifier: Apache-2.0
# Only header rearrangements of the two known moondng frames and a libuhdr control.
from pathlib import Path
from hashlib import sha256
from struct import pack,unpack_from
sig=b'urn:iso:std:iso:ts:21496:-1\0'
xmp=b'http://ns.adobe.com/xap/1.0/\0'
def loc(d):
    return [d.find(tag) for tag in (b'MPF\0',sig,b'\xff\xdb',b'\xff\xc0',b'\xff\xc4',b'\xff\xdd',b'\xff\xda')]
def save(name,d):
    Path(name+'.jpg').write_bytes(d)
    print(name,sha256(d).hexdigest()[:16],loc(d))
def variants(label):
    d=Path(label+'.jpg').read_bytes()
    pos=d.index(b'MPF\0')-4
    assert d[pos:pos+10]==b'\xff\xe2\x00XMPF\0MM'
    n=unpack_from('>I',d,pos+62)[0]
    assert d[n-2:n+2]==b'\xff\xd9\xff\xd8' and n==pos+8+unpack_from('>I',d,pos+82)[0]
    primary,aux=d[:n],d[n:]
    mp=primary[pos:pos+90]
    main=primary[:pos]+primary[pos+90:]
    def place(jpeg,at,second=aux,header=mp):
        piece=bytearray(header)
        size=len(jpeg)+len(piece)
        piece[62:66]=pack('>I',size)
        piece[78:86]=pack('>II',len(second),size-(at+8))
        v=jpeg[:at]+piece+jpeg[at:]+second
        assert v[size-2:size+2]==b'\xff\xd9\xff\xd8'
        assert v[v.index(b'\xff\xda'):size]==primary[primary.index(b'\xff\xda'):]
        return v
    assert place(main,pos)==d
    before=main.index(b'\xff\xdb')
    early=place(main,before)
    save(label+'-mp-before-dqt',early)
    save(label+'-mp-before-sof',place(main,main.index(b'\xff\xc0')))
    save(label+'-mp-before-dht',place(main,main.index(b'\xff\xc4')))
    save(label+'-mp-after-jfif',place(main,20))
    if label=='google':return
    save(label+'-mp-before-dri',place(main,main.index(b'\xff\xdd')))
    save(label+'-mp-before-iso',place(main,main.index(sig)-4))
    save(label+'-mp-no-representative',place(main,pos,header=mp[:58]+b'\x00'+mp[59:]))
    save(label+'-early-no-representative',place(main,before,header=mp[:58]+b'\x00'+mp[59:]))
    save(label+'-no-xmp',d.replace(xmp,b'_t'+xmp[2:]))
    save(label+'-early-no-xmp',early.replace(xmp,b'_t'+xmp[2:]))
    save(label+'-early-no-iso',early.replace(sig,b'_rn'+sig[3:]))
    save(label+'-early-no-mpf',early.replace(b'MPF\0',b'_PF\0'))
    save(label+'-early-no-icc',early.replace(b'ICC_PROFILE\0',b'_CC_PROFILE\0'))
    # Add an Exif IFD with just Orientation=1, keeping every other segment.
    exif=bytes.fromhex('ffe100224578696600004d4d002a00000008000101120003000000010001000000000000')
    assert len(exif)==36
    e=main[:2]+exif+main[20:]
    save(label+'-exif',place(e,pos+16))
    save(label+'-exif-early',place(e,before+16))
    g=aux.index(sig)-4
    assert aux[g:g+4]==b'\xff\xe2\x00['
    first=aux[:2]+aux[g:g+93]+aux[2:g]+aux[g+93:]
    save(label+'-gain-iso-first',place(main,pos,first))
    save(label+'-early-gain-iso-first',place(main,before,first))
    save(label+'-early-gain-iso-first-no-xmp',place(main,before,first).replace(xmp,b'_t'+xmp[2:]))
if __name__=='__main__':
    print('Offsets: MPF,ISO,DQT,SOF,DHT,DRI,SOS')
    for p in sorted(Path('.').glob('*.jpg')):
        d=p.read_bytes()
        print(p.name,sha256(d).hexdigest(),loc(d))
    for name in ['google','hdr','rgb']:variants(name)

CODE
python3 -m base64 -d >google.jpg <<'SAMPLE'
/9j/4AAQSkZJRgABAQAAAQABAAD/4gJoSUNDX1BST0ZJTEUAAQEAAAJYAAAAAAQwAABtbnRyUkdC
IFhZWiAAAAAAAAAAAAAAAABhY3NwAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAQAA9tYAAQAA
AADTLQAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAlk
ZXNjAAAA8AAAAGRyWFlaAAABVAAAABRnWFlaAAABaAAAABRiWFlaAAABfAAAABR3dHB0AAABkAAA
ABRyVFJDAAABpAAAAChnVFJDAAABzAAAAChiVFJDAAAB9AAAAChjcHJ0AAACHAAAADxtbHVjAAAA
AAAAAAEAAAAMZW5VUwAAAEYAAAAcAEQAaQBzAHAAbABhAHkAIABQADMAIABHAGEAbQB1AHQAIAB3
AGkAdABoACAAcwBSAEcAQgAgAFQAcgBhAG4AcwBmAGUAcgAAWFlaIAAAAAAAAIPeAAA9vv///7tY
WVogAAAAAAAASr4AALE2AAAKuVhZWiAAAAAAAAAoOwAAEQwAAMjNWFlaIAAAAAAAAPbWAAEAAAAA
0y1wYXJhAAAAAAAEAAAAAmZmAADypwAADVkAABPQAAAKWwAAAAAAAAAAcGFyYQAAAAAABAAAAAJm
ZgAA8qcAAA1ZAAAT0AAAClsAAAAAAAAAAHBhcmEAAAAAAAQAAAACZmYAAPKnAAANWQAAE9AAAApb
AAAAAAAAAABtbHVjAAAAAAAAAAEAAAAMZW5VUwAAACAAAAAcAEcAbwBvAGcAbABlACAASQBuAGMA
LgAgADIAMAAyADL/4gAidXJuOmlzbzpzdGQ6aXNvOnRzOjIxNDk2Oi0xAAAAAAD/2wBDAAIBAQEB
AQIBAQECAgICAgQDAgICAgUEBAMEBgUGBgYFBgYGBwkIBgcJBwYGCAsICQoKCgoKBggLDAsKDAkK
Cgr/2wBDAQICAgICAgUDAwUKBwYHCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoK
CgoKCgoKCgoKCgoKCgr/wAARCABAAEADAREAAhEBAxEB/8QAHwAAAQUBAQEBAQEAAAAAAAAAAAEC
AwQFBgcICQoL/8QAtRAAAgEDAwIEAwUFBAQAAAF9AQIDAAQRBRIhMUEGE1FhByJxFDKBkaEII0Kx
wRVS0fAkM2JyggkKFhcYGRolJicoKSo0NTY3ODk6Q0RFRkdISUpTVFVWV1hZWmNkZWZnaGlqc3R1
dnd4eXqDhIWGh4iJipKTlJWWl5iZmqKjpKWmp6ipqrKztLW2t7i5usLDxMXGx8jJytLT1NXW19jZ
2uHi4+Tl5ufo6erx8vP09fb3+Pn6/8QAHwEAAwEBAQEBAQEBAQAAAAAAAAECAwQFBgcICQoL/8QA
tREAAgECBAQDBAcFBAQAAQJ3AAECAxEEBSExBhJBUQdhcRMiMoEIFEKRobHBCSMzUvAVYnLRChYk
NOEl8RcYGRomJygpKjU2Nzg5OkNERUZHSElKU1RVVldYWVpjZGVmZ2hpanN0dXZ3eHl6goOEhYaH
iImKkpOUlZaXmJmaoqOkpaanqKmqsrO0tba3uLm6wsPExcbHyMnK0tPU1dbX2Nna4uPk5ebn6Onq
8vP09fb3+Pn6/+IAWE1QRgBNTQAqAAAACAADsAAABwAAAAQwMTAwsAEABAAAAAEAAAACsAIABwAA
ACAAAAAyAAAAAAADAAAAAAX7AAAAAAAAAAAAAAAAAAAEWQAAAQQAAAAA/9oADAMBAAIRAxEAPwD5
3oAKAPtCgAoA+zKACgD3ygAoA/nnoAKAPtCgAoA+zKACgD3ygAoA/nnoAKAPtCgAoA+zKACgD3yg
AoA/nnoAKAPtCgAoA+zKACgD3ygAoA/nnoAKAPtCgAoA+zKACgD3ygAoA/nnoAKAPtCgAoA+zKAC
gD3ygAoA/nnoAKAPtCgAoA+zKACgD3ygAoA/nnoAKAPtCgAoA+zKACgD3ygAoA//2f/Y/+IAW3Vy
bjppc286c3RkOmlzbzp0czoyMTQ5NjotMQAAAAAAQAAAAAAAAAABAAAAAgAAAAEAAAAAAAAAAQBZ
9UEAEAAAAAAAAQAAAAEAAAAAAAAAAQAAAAAAAAAB/+AAEEpGSUYAAQEAAAEAAQAA/+ICMElDQ19Q
Uk9GSUxFAAEBAAACIAAAAAAEQAAAbW50clJHQiBYWVogAAAAAAAAAAAAAAAAYWNzcAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAEAAPbWAAEAAAAA0y0AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAKZGVzYwAAAPwAAABcclhZWgAAAVgAAAAUZ1hZWgAA
AWwAAAAUYlhZWgAAAYAAAAAUd3RwdAAAAZQAAAAUclRSQwAAAagAAAAQZ1RSQwAAAbgAAAAQYlRS
QwAAAcgAAAAQY2ljcAAAAdgAAAAMY3BydAAAAeQAAAA8bWx1YwAAAAAAAAABAAAADGVuVVMAAAA+
AAAAHABzAFIARwBCACAARwBhAG0AdQB0ACAAdwBpAHQAaAAgAEwAaQBuAGUAYQByACAAVAByAGEA
bgBzAGYAZQByAABYWVogAAAAAAAAb6IAADj1AAADkFhZWiAAAAAAAABimQAAt4UAABjaWFlaIAAA
AAAAACSgAAAPhAAAts9YWVogAAAAAAAA9tYAAQAAAADTLXBhcmEAAAAAAAAAAAABAABwYXJhAAAA
AAAAAAAAAQAAcGFyYQAAAAAAAAAAAAEAAGNpY3AAAAAAAQgAAW1sdWMAAAAAAAAAAQAAAAxlblVT
AAAAIAAAABwARwBvAG8AZwBsAGUAIABJAG4AYwAuACAAMgAwADIAMv/+AEpTb3VyY2U6IGdvb2ds
ZSBsaWJ1aGRyIHYyLjAuMiwgQ29kZXI6IGxpYmpwZWcgdjgwLCBBdHRyaWI6IEdhaW5NYXAgSW1h
Z2X/2wBDAAIBAQEBAQIBAQECAgICAgQDAgICAgUEBAMEBgUGBgYFBgYGBwkIBgcJBwYGCAsICQoK
CgoKBggLDAsKDAkKCgr/wAALCAAQABABAREA/8QAHwAAAQUBAQEBAQEAAAAAAAAAAAECAwQFBgcI
CQoL/8QAtRAAAgEDAwIEAwUFBAQAAAF9AQIDAAQRBRIhMUEGE1FhByJxFDKBkaEII0KxwRVS0fAk
M2JyggkKFhcYGRolJicoKSo0NTY3ODk6Q0RFRkdISUpTVFVWV1hZWmNkZWZnaGlqc3R1dnd4eXqD
hIWGh4iJipKTlJWWl5iZmqKjpKWmp6ipqrKztLW2t7i5usLDxMXGx8jJytLT1NXW19jZ2uHi4+Tl
5ufo6erx8vP09fb3+Pn6/9oACAEBAAA/APw38Gf8vP8AwD/2avvT9lj/AJjv/br/AO1q+C/Bn/Lz
/wAA/wDZq+9P2WP+Y7/26/8Atav/2Q==
SAMPLE
xcrun clang -mmacosx-version-min=15.0 -framework Foundation -framework CoreGraphics -framework ImageIO inspect.m -o inspect
if xcrun clang -mmacosx-version-min=15.0 -framework CoreImage -framework Foundation -framework CoreGraphics -framework ImageIO control.m -o control; then
  ./control || echo 'Apple control generation failed, check libuhdr bar pattern'
fi
python3 cases.py
./inspect *.jpg
