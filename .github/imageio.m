// SPDX-License-Identifier: Apache-2.0
#import <Foundation/Foundation.h>
#import <CoreImage/CoreImage.h>
#include <string.h>
#include <stdint.h>
#import <CoreGraphics/CoreGraphics.h>
#import <ImageIO/ImageIO.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>

typedef struct { size_t w,h; float *rgb; unsigned char *display; float peak; size_t bpc; } Pixels;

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
    p.peak=peak; p.bpc=CGImageGetBitsPerComponent(im);
    CGImageRelease(im);
    return p;
}
static void drop(Pixels x) {free(x.rgb);free(x.display);}
static int code(float v) {
    if (v<=0) return 0;
    if (v>=1) return 255;
    return (int)lround(255*(v<=0.0031308f?12.92*v:1.055*pow(v,1.0/2.4)-.055));
}
static int compare(const char *label, Pixels a, Pixels ref, FILE *deltas) {
    if (a.w!=ref.w || a.h!=ref.h) exit(7);
    size_t n=0, over1=0,over2=0,changed=0,disp1=0,disp2=0,sum=0;
    int maximum=0,displayMax=0;
    float lin=0;
    for (size_t i=0;i<a.w*a.h*4;i+=4) {
        n++;
        int delta=0,dd=0;
        uint16_t pixelSum=0;
        float pixelMax=0;
        for (int j=0;j<3;j++) {
            size_t k=i+j;
            int d=abs(code(a.rgb[k])-code(ref.rgb[k]));
            int v=abs((int)a.display[k]-(int)ref.display[k]);
            if (d>delta) delta=d;
            if (v>dd) dd=v;
            pixelSum+=d;
            pixelMax=fmaxf(pixelMax,fabsf(a.rgb[k]-ref.rgb[k]));
        }
        sum+=pixelSum;
        lin=fmaxf(lin,pixelMax);
        if (deltas) {
            // Native little-endian float plus the two 8-bit maxima and a 16-bit sum.
            unsigned char row[8];
            memcpy(row,&pixelMax,4);
            row[4]=delta;row[5]=dd;
            memcpy(row+6,&pixelSum,2);
            if (fwrite(row,1,8,deltas)!=8) exit(12);
        }
        if (delta>maximum) maximum=delta;
        if (dd>displayMax) displayMax=dd;
        changed+=delta>0;over1+=delta>1;over2+=delta>2;disp1+=dd>1;disp2+=dd>2;
    }
    if (!n) exit(8);
    printf("%s total=%zu linearMax=%.7f sRGB8max=%d changed=%zu gt1=%zu gt2=%zu MAE=%.6f direct8max=%d gt1=%zu gt2=%zu\n",
            label,n,lin,maximum,changed,over1,over2,(double)sum/(3*n),displayMax,disp1,disp2);
    return lin!=0 || displayMax!=0;
}

// Preserve the original Core Graphics row order when sending float pixels to Core Image.
static CIImage *frame(Pixels image, CGColorSpaceRef space) {
    CGContextRef ctx=CGBitmapContextCreate(image.rgb,image.w,image.h,32,image.w*16,space,
        kCGImageAlphaPremultipliedLast|kCGBitmapFloatComponents|kCGBitmapByteOrder32Host);
    if (!ctx) exit(9);
    CGImageRef cg=CGBitmapContextCreateImage(ctx);
    if (!cg) exit(9);
    CIImage *result=[CIImage imageWithCGImage:cg];
    CGImageRelease(cg);
    CGContextRelease(ctx);
    return result;
}

static int encode(void) {
    Pixels lo=decode(@"bright-plain.jpg",0);
    Pixels hi=decode(@"bright.jpg",2);
    if (lo.w!=hi.w || lo.h!=hi.h || hi.peak<=1.05f) return 10;
    size_t highlights=0;
    // Feed identical linear RGB to Apple's two inputs outside actual HDR highlights.
    // This avoids encoding the very readback differences under investigation.
    for (size_t i=0;i<lo.w*lo.h*4;i+=4) {
        float peak=fmaxf(hi.rgb[i],fmaxf(hi.rgb[i+1],hi.rgb[i+2]));
        if (peak>1.05f) highlights++;
        else memcpy(&hi.rgb[i],&lo.rgb[i],4*sizeof(float));
    }
    printf("Apple input: %zu of %zu pixels above 1.05\n",highlights,lo.w*lo.h);
    if (highlights==0 || highlights==lo.w*lo.h) return 10;
    CGColorSpaceRef srgb=CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGColorSpaceRef linear=CGColorSpaceCreateWithName(kCGColorSpaceExtendedLinearSRGB);
    CIContext *c=[CIContext contextWithOptions:@{kCIContextUseSoftwareRenderer:@YES}];
    CIImage *base=frame(lo,linear), *hdr=frame(hi,linear);
    NSData *jpg=[c JPEGRepresentationOfImage:base colorSpace:srgb
                                    options:@{kCIImageRepresentationHDRImage:hdr}];
    BOOL ok=[jpg writeToFile:@"apple.jpg" atomically:YES];
    CGColorSpaceRelease(linear);CGColorSpaceRelease(srgb);
    drop(lo);drop(hi);
    return ok?0:11;
}

int main(int argc,char **argv) {
    setbuf(stdout,NULL);
    if (argc!=2) return 1;
    @autoreleasepool {
        NSString *name=[NSString stringWithUTF8String:argv[1]];
        printf("BEGIN %s\n",argv[1]);
        if ([name isEqualToString:@"encode"]) return encode();
        BOOL local=[name isEqualToString:@"bright"] || [name isEqualToString:@"apple"];
        BOOL diagnostic=[name isEqualToString:@"edge"];
        BOOL expectGain=local || [name isEqualToString:@"normal"];
        NSString *full=[name stringByAppendingString:@".jpg"];
        NSString *plain=[name stringByAppendingString:(local?@"-strip.jpg":@"-plain.jpg")];
        int iso,apple,plainISO,plainApple;
        source(full,&iso,&apple);
        source(plain,&plainISO,&plainApple);
        int bad=plainISO || plainApple || (!diagnostic && (iso!=expectGain || (!expectGain && apple)));
        const char *modes[]={"default","SDR","HDR"};
        for (int mode=local?2:0; mode<=2; mode++) @autoreleasepool {
            printf("%s full, reference (%s)\n",argv[1],modes[mode]);
            Pixels a=decode(full,mode), b=decode(plain,mode);
            char label[128];
            snprintf(label,sizeof(label),"%s %s/%s-%s",argv[1],modes[mode],local?"strip":"plain",modes[mode]);
            FILE *diff=local?fopen([name stringByAppendingString:@".diff"].fileSystemRepresentation,"wb"):NULL;
            if (local && !diff) return 12;
            int changed=compare(label,a,b,diff);
            if (diff && fclose(diff)) return 12;
            if (!diagnostic && !expectGain && changed) bad=1;
            if (local && (a.peak<=1.05f || a.bpc<=8)) bad=1;
            drop(a);drop(b);
        }
        printf("END %s bad=%d\n",argv[1],bad);
        return bad;
    }
}
