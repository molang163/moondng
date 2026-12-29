#!/bin/bash
# SPDX-License-Identifier: Apache-2.0
# macOS 15+. Run at the root of 403f6ec (the ImageIO MPF order change).
# Source 1: CC0 raw.pixls.us 7280, examples/7280.dng.
# Source 2: CC0 raw.pixls.us 6584, Canon EOS-1D X, tools/regression_samples.tsv.
# DNG SHA-256 0c07c60ceda8e724534ed24ae56ec73f6040a3c9040127fcba7dc3305e59396b.
# moondng develop 6584.dng hdr-low-6584.jpg --brightness 0.85 --quality 82 --ultra-hdr
# Only the second JPEG, without EXIF, is needed alongside this script.
set -euo pipefail
cli="${1:-$HOME/.moon/bin/moondng}"
here="$(cd "$(dirname "$0")" && pwd)"
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
sw_vers
cp "$here/hdr-low-6584.jpg" "$dir/low.jpg"
for name in bright near below dark; do
    case "$name" in
        bright) ev=1;;
        near) ev=-1;;
        below) ev=-2;;
        dark) ev=-5;;
    esac
    "$cli" develop examples/7280.dng "$dir/$name-plain.jpg" --exposure "$ev"
    "$cli" develop examples/7280.dng "$dir/$name.jpg" --exposure "$ev" --ultra-hdr
done
"$cli" develop examples/7280.dng "$dir/rgb.jpg" --exposure 1 --ultra-hdr --rgb-gain-map
cd "$dir"
shasum -a 256 *.jpg
cat >photos.py <<'PYTHON'
# SPDX-License-Identifier: Apache-2.0
# All generated samples come from public CC0 data or a synthetic ramp.
import sys, struct, hashlib
from pathlib import Path
def check(b,expected):
    assert hashlib.sha256(b).hexdigest()==expected
def read(name):
    return Path(name+'.jpg').read_bytes()
def save(name,b):
    with open(name+'.jpg','xb') as f:f.write(b)
def parts(b):
    assert b[:2]==b'\xff\xd8'
    pos=2
    while pos<len(b):
        assert b[pos]==255,(pos,b[pos:pos+12])
        n=struct.unpack_from('>H',b,pos+2)[0]+2
        assert n>=4 and pos+n<=len(b)
        yield pos,b[pos+1],b[pos:pos+n]
        if b[pos+1]==218:return
        pos+=n
    raise ValueError('missing SOS')
def without_gain(b):
    seg=list(parts(b))
    sos=seg[-1][0]
    eoi=b.index(b'\xff\xd9',sos+len(seg[-1][2]))+2
    def keep(t,s):
        return not (t==226 and s[4:].startswith((b'MPF\0',b'urn:iso:std:iso:ts:21496:')) or
                    t==225 and s[4:].startswith(b'http://ns.adobe.com/'))
    return b[:2]+b''.join(s for _,t,s in seg[:-1] if keep(t,s))+b[sos:eoi],b[eoi:]
def omit_icc(b):
    assert b.count(b'ICC_PROFILE\0')==1
    return b.replace(b'ICC_PROFILE\0',b'_CC_PROFILE\0')
def dissect(b):
    p=next(i for i,t,s in parts(b) if s[4:8]==b'MPF\0')
    assert b[p:p+10]==b'\xff\xe2\x00XMPF\0MM'
    size=struct.unpack_from('>I',b,p+62)[0]
    ln,off=struct.unpack_from('>II',b,p+78)
    assert p+8+off==size==len(b)-ln and b[size-2:size+2]==b'\xff\xd9\xff\xd8'
    q=next(i for i,t,s in parts(b) if t==219)
    return p,b[:q],b[q:size],b[size:]
def graft(base,gain):
    # Retain all gain-related metadata from the donor. Transplant DQT through
    # EOI together. The primary length and relative auxiliary offset change.
    _,_,scan,_=dissect(base)
    p,prefix,_,aux=dissect(gain)
    head=bytearray(prefix)
    n=len(head)+len(scan)
    struct.pack_into('>I',head,p+62,n)
    struct.pack_into('>I',head,p+82,n-(p+8))
    result=bytes(head)+scan+aux
    assert dissect(result)[2:]==(scan,aux)
    assert without_gain(result)[0]==without_gain(base)[0]
    return result
def split(name):
    b=read(name)
    x,aux=without_gain(b)
    save(name+'-strip',x)
    print(name,'primary',len(x),'tail',len(aux),'sha256',hashlib.sha256(x).hexdigest())
    if aux:
        if name.startswith('apple-') and not aux.startswith(b'\xff\xd8'):
            print(name, 'secondary SOI after',aux.find(b'\xff\xd8'),'bytes')
            if b'\xff\xd8' not in aux:return x
            aux=aux[aux.index(b'\xff\xd8'):]
        assert aux.startswith(b'\xff\xd8')
        save(name+'-gain',aux)
    return x
if __name__=='__main__' and sys.argv[1]=='cli':
    expected={'bright':'4754612cf5c53328786ad20ca807ef4fd74b16bb5ecaf2ba5075f2ebaef89908',
              'rgb':'345a20c136f09bdda654538c30ae4233e1aba669435ed9f9894dcadb212aa59b',
              'near':'458b503f9bf97c8ab23a4e9a8b04e22401131442927f7ec3e21df3e369a76041',
              'below':'872faa60feccd50db274912081afd902db5e7abe423732857bac5c3397f96e7a',
              'dark':'4f79bea2af73eda0118948115286c5b20fb1684e76fd03b1662549c6205388a5',
              'low':'7bfadab045b5f2983b2fd65ab2cad3ce094d78457cb28687f285ab831416324b'}
    for name,sha in expected.items():
        data=read(name)
        check(data,sha)
        dissect(data)
        plain=split(name)
        if name=='low':
            # Hash of a separate ordinary JPEG from the native CLI at 403f6ec.
            check(plain,'6f8774c4ae8e3b5092abc099d530db5a344b47849ae32789fbb7ecafc39dbb6a')
            save('low-plain',plain)
        elif name=='rgb':
            assert plain==read('bright-plain')
        else:
            assert plain==read(name+'-plain')
        print('same as standalone plain JPEG:',name)
    for name,origin,donor in [('bright-zero','bright','dark'),('dark-active','dark','bright')]:
        save(name,graft(read(origin),read(donor)))
        assert split(name)==read(origin+'-plain')
    for name in ['bright','dark','low','near']:
        save(name+'-noicc',omit_icc(read(name)))
        assert split(name+'-noicc')==omit_icc(read(name+'-plain'))
elif __name__=='__main__':
    for path in sorted(Path('.').glob('apple-*.jpg')):
        print('Apple encoder',path.name,hashlib.sha256(path.read_bytes()).hexdigest())
        split(path.stem)
PYTHON
cat >apple.m <<'OBJC'
// SPDX-License-Identifier: Apache-2.0
#import <Foundation/Foundation.h>
#import <CoreImage/CoreImage.h>
#import <CoreGraphics/CoreGraphics.h>
#include <stdio.h>
#include <stdlib.h>
static CIImage *ramp(CGColorSpaceRef linear) {
    const int edge=1024;
    NSMutableData *data=[NSMutableData dataWithLength:edge*edge*16];
    float *p=data.mutableBytes;
    for(int i=0;i<edge*edge;i++) {
        float x=(float)(i%edge)/(edge-1);
        float v=0.025f+0.55f*x;
        p[i*4]=p[i*4+1]=p[i*4+2]=v;
        p[i*4+3]=1;
    }
    return [CIImage imageWithBitmapData:data bytesPerRow:edge*16 size:CGSizeMake(edge,edge)
                        format:kCIFormatRGBAf colorSpace:linear];
}
static void writePair(CIContext *c, CGColorSpaceRef cs, NSString *name, CIImage *lo, CIImage *hi) {
    if (!lo || !hi) {fprintf(stderr,"missing input\n");exit(10);}
    NSData *jpg=[c JPEGRepresentationOfImage:lo colorSpace:cs options:@{kCIImageRepresentationHDRImage:hi}];
    if (![jpg writeToFile:name atomically:YES]) {fprintf(stderr,"Apple encode failed %s\n",name.UTF8String);return;}
    printf("Apple %s %lu bytes\n",name.UTF8String,(unsigned long)jpg.length);
}
int main(void) {
    @autoreleasepool {
        CGColorSpaceRef cs=CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        CGColorSpaceRef lin=CGColorSpaceCreateWithName(kCGColorSpaceExtendedLinearSRGB);
        CIContext *c=[CIContext contextWithOptions:@{kCIContextUseSoftwareRenderer:@YES}];
        for(NSString *name in @[@"bright",@"near",@"low",@"dark"]) @autoreleasepool {
            NSURL *url=[NSURL fileURLWithPath:[name stringByAppendingString:@"-plain.jpg"]];
            CIImage *lo=[CIImage imageWithContentsOfURL:url];
            if ([name isEqualToString:@"bright"]) {
                CIImage *hi=[lo imageByApplyingFilter:@"CIExposureAdjust" withInputParameters:@{kCIInputEVKey:@1.5}];
                writePair(c,cs,@"apple-photo.jpg",lo,hi);
            }
            // Both source frames are the same photograph, with no gain applied.
            writePair(c,cs,[NSString stringWithFormat:@"apple-%@-zero.jpg",name],lo,[CIImage imageWithContentsOfURL:url]);
        }
        writePair(c,cs,@"apple-gradient-zero.jpg",ramp(lin),ramp(lin));
        CGColorSpaceRelease(lin);CGColorSpaceRelease(cs);
    }
    return 0;
}
OBJC
cat >read.m <<'OBJC'
// SPDX-License-Identifier: Apache-2.0
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <ImageIO/ImageIO.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>

typedef struct { size_t w,h; float *rgb; unsigned char *display; } Pixels;
static int bad=0;
static void source(NSString *path, int *iso, int *apple) {
    CGImageSourceRef s=CGImageSourceCreateWithURL((CFURLRef)[NSURL fileURLWithPath:path],NULL);
    if (!s || !CGImageSourceGetCount(s)) { fprintf(stderr,"cannot open %s\n",path.UTF8String); exit(2); }
    CFDictionaryRef a=CGImageSourceCopyAuxiliaryDataInfoAtIndex(s,0,kCGImageAuxiliaryDataTypeISOGainMap);
    CFDictionaryRef b=CGImageSourceCopyAuxiliaryDataInfoAtIndex(s,0,kCGImageAuxiliaryDataTypeHDRGainMap);
    *iso=a!=NULL; *apple=b!=NULL;
    printf("%s ISO=%d Apple=%d\n",path.UTF8String,*iso,*apple);
    if (a) CFRelease(a);
    if (b) CFRelease(b);
    CFRelease(s);
}
static void draw(CGImageRef im, void *data, BOOL linear) {
    size_t w=CGImageGetWidth(im),h=CGImageGetHeight(im);
    CGColorSpaceRef cs=CGColorSpaceCreateWithName(linear?kCGColorSpaceExtendedLinearSRGB:kCGColorSpaceSRGB);
    CGBitmapInfo bits=kCGImageAlphaPremultipliedLast |
        (linear?(kCGBitmapFloatComponents|kCGBitmapByteOrder32Host):kCGBitmapByteOrder32Big);
    CGContextRef c=CGBitmapContextCreate(data,w,h,linear?32:8,w*(linear?16:4),cs,bits);
    if (!data || !c) exit(3);
    CGContextDrawImage(c,CGRectMake(0,0,w,h),im);
    CGContextRelease(c); CGColorSpaceRelease(cs);
}
static Pixels decode(NSString *path, int mode) {
    CGImageSourceRef s=CGImageSourceCreateWithURL((CFURLRef)[NSURL fileURLWithPath:path],NULL);
    if (!s) exit(2);
    NSDictionary *options=mode==0 ? nil : @{(id)kCGImageSourceDecodeRequest:
          (id)(mode==1?kCGImageSourceDecodeToSDR:kCGImageSourceDecodeToHDR),(id)kCGImageSourceShouldAllowFloat:@YES};
    CGImageRef im=CGImageSourceCreateImageAtIndex(s,0,(CFDictionaryRef)options);
    CFRelease(s);
    if (!im) {fprintf(stderr,"decode failed mode=%d\n",mode); exit(4);}
    size_t w=CGImageGetWidth(im),h=CGImageGetHeight(im);
    Pixels p={w,h,calloc(w*h*4,sizeof(float)),calloc(w*h*4,1)};
    draw(im,p.rgb,YES);
    draw(im,p.display,NO);
    float peak=0;
    for (size_t i=0;i<w*h*4;i+=4) {
        if (p.rgb[i+3]<.99f || p.display[i+3]!=255) exit(5);
        for (int j=0;j<3;j++) {
            if (!isfinite(p.rgb[i+j])) exit(6);
            peak=fmaxf(peak,p.rgb[i+j]);
        }
    }
    printf("  %zux%zu bpc=%zu linearPeak=%.7f\n",w,h,CGImageGetBitsPerComponent(im),peak);
    CGImageRelease(im);
    return p;
}
static void drop(Pixels x) {free(x.rgb);free(x.display);}
static int code(float v) {
    if (v<=0) return 0;
    if (v>=1) return 255;
    return (int)lround(255*(v<=0.0031308f?12.92*v:1.055*pow(v,1.0/2.4)-.055));
}
static void compare(const char *label, Pixels a, Pixels ref) {
    if (a.w!=ref.w || a.h!=ref.h) exit(7);
    size_t n=a.w*a.h, over1=0,over2=0,changed=0,disp1=0,disp2=0,sum=0;
    int maximum=0,displayMax=0;
    float lin=0;
    for (size_t i=0;i<n*4;i+=4) {
        int delta=0,dd=0;
        for (int j=0;j<3;j++) {
            size_t k=i+j;
            int d=abs(code(a.rgb[k])-code(ref.rgb[k]));
            int v=abs((int)a.display[k]-(int)ref.display[k]);
            if (d>delta) delta=d;
            if (v>dd) dd=v;
            sum+=d;
            lin=fmaxf(lin,fabsf(a.rgb[k]-ref.rgb[k]));
        }
        if (delta>maximum) maximum=delta;
        if (dd>displayMax) displayMax=dd;
        changed+=delta>0;over1+=delta>1;over2+=delta>2;disp1+=dd>1;disp2+=dd>2;
    }
    printf("%s total=%zu linearMax=%.7f sRGB8max=%d changed=%zu gt1=%zu gt2=%zu MAE=%.6f direct8max=%d gt1=%zu gt2=%zu\n",
            label,n,lin,maximum,changed,over1,over2,(double)sum/(3*n),displayMax,disp1,disp2);
}
static void gain(NSString *name) {
    NSString *path=[name stringByAppendingString:@"-gain.jpg"];
    if (![[NSFileManager defaultManager]fileExistsAtPath:path]) {printf("  no attached JPEG found\n");return;}
    CGImageSourceRef s=CGImageSourceCreateWithURL((CFURLRef)[NSURL fileURLWithPath:path],NULL);
    CGImageRef im=s?CGImageSourceCreateImageAtIndex(s,0,NULL):NULL;
    if (!im) {printf("  unable to decode secondary\n");return;}
    size_t w=CGImageGetWidth(im),h=CGImageGetHeight(im);
    unsigned char *p=calloc(w*h*4,1);
    draw(im,p,NO);
    int lo=255,hi=0;
    for (size_t i=0;i<w*h*4;i++) if (i%4!=3) {if(p[i]<lo)lo=p[i];if(p[i]>hi)hi=p[i];}
    printf("  extracted aux %zux%zu rendered range %d..%d\n",w,h,lo,hi);
    free(p);CGImageRelease(im);CFRelease(s);
}
int main(int argc,char **argv) {
    setbuf(stdout,NULL);
    const char *modes[]={"default","SDR","HDR"};
    for (int i=1;i<argc;i++) @autoreleasepool {
        NSString *name=[NSString stringWithUTF8String:argv[i]];
        printf("\nBEGIN %s\n",argv[i]);
        int hasISO=0,hasApple=0,stripISO=0,stripApple=0;
        NSString *full=[name stringByAppendingString:@".jpg"];
        source(full,&hasISO,&hasApple);
        NSString *primary=[name stringByAppendingString:@"-strip.jpg"];
        source(primary,&stripISO,&stripApple);
        if (stripISO || stripApple || (![name hasPrefix:@"apple-"] && !hasISO)) bad=1;
        gain(name);
        printf("  stripped default\n");
        Pixels ref=decode(primary,0);
        Pixels normal={0};
        for(int mode=0;mode<3;mode++){
            printf("  full %s\n",modes[mode]);
            Pixels x=decode(full,mode);
            char label[128];
            snprintf(label,sizeof(label),"%s %s/strip-default",argv[i],modes[mode]);
            compare(label,x,ref);
            if (mode==0) normal=x;
            else {
                printf("  stripped %s\n",modes[mode]);
                Pixels plain=decode(primary,mode);
                snprintf(label,sizeof(label),"%s strip-%s/strip-default",argv[i],modes[mode]);
                compare(label,plain,ref);
                snprintf(label,sizeof(label),"%s %s/strip-%s",argv[i],modes[mode],modes[mode]);
                compare(label,x,plain);
                snprintf(label,sizeof(label),"%s %s/default",argv[i],modes[mode]);
                compare(label,x,normal);
                drop(x);drop(plain);
            }
        }
        NSString *standalone=[name stringByAppendingString:@"-plain.jpg"];
        if ([[NSFileManager defaultManager]fileExistsAtPath:standalone]) {
            source(standalone,&stripISO,&stripApple);
            Pixels x=decode(standalone,0);
            compare("  standalone-default/strip-default",x,ref);
            compare("  full-default/standalone-default",normal,x);
            drop(x);
        }
        drop(normal);drop(ref);
        printf("END %s\n",argv[i]);
    }
    return bad;
}
OBJC

python3 photos.py cli
xcrun clang -O2 -mmacosx-version-min=15.0 -framework Foundation -framework CoreGraphics -framework ImageIO read.m -o probe
# Print both metrics: sRGB8 from extended linear sRGB with clipping, plus the
# OS's direct 8-bit sRGB draw. Count a pixel once at the worst RGB channel.
# Separate runs keep warnings from either stream with their triggering file.
rc=0
run_set() {
    local name
    for name in "$@"; do
        ./probe "$name" 2>&1 | tee "$name.log" || rc=1
        echo "$name too-few-samples=$(grep -ci 'too few samples' "$name.log" || true)"
    done
}
run_set bright rgb near below low dark bright-zero dark-active bright-noicc near-noicc low-noicc dark-noicc
xcrun clang -O2 -mmacosx-version-min=15.0 -framework Foundation -framework CoreGraphics -framework CoreImage -framework ImageIO apple.m -o apple
./apple
python3 photos.py apple
run_set apple-photo apple-gradient-zero apple-near-zero apple-low-zero apple-dark-zero apple-bright-zero
# This is a measurement, not a test of the observed deltas against a threshold.
# The exit code only covers generation, decoding and structural controls.
exit "$rc"
