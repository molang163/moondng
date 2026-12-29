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
python3 - "$dir/full.moondng.json" <<'RECIPE'
import json, sys
with open('examples/light.moondng.json') as src,open(sys.argv[1],'x') as f:
    json.dump(dict(json.load(src),edge=0),f)
RECIPE
"$cli" develop examples/7280.dng "$dir/exif.jpg" --recipe "$dir/full.moondng.json"
cd "$dir"
cat >bars.json <<'CHART'
{"64": "eNrdVXtQlFUU/32PfbDQyAqaNc60KhY5SstCiFvKSyEYGXHBgmym2V2WZRnYXb/dhXBsBl+9/lKz0v4wNEvLfyDFV41BWZFjk0YZ0IwlWdjDEVFQgvg691tktwkxi5lmOt/cc3/fOee7e8/Zc+9Pbpe/Q3Redm42OA7g6IHcxZfnZmU9WWBZlp27dIni4ItBIhqBKrdfsuRkGopLHjcgTKx2nxc3F1qj/wzTQNs83L5ElDp8dpp7aJRK9OO0ZBHhWGcQlzNsC+I1DNf4vX7CmxiWiixZhHcTjncG8UmGbUF8lWG7V6J4fjrhh6sqA/bQvhHlcK8opDmbxnQshgs+eFEJK2phQAGSSOfQWxUC8BOuoQg/ygn5YCFPJqEiSBThJksZHIQRqt/6s8DCY7Isvxuy5R0DGlMA3ZGQLf4hQB8FtH4WsoVq6rVKVsUk0uDLyoDePcAdJUDMKVpn5Y1CTnTcTWplUGqVAw89TqqVgyy5lL8dCYRMMNIwyV2YGZDcZpfPY/b5S5XZ7zObEpMXpJjnJSqLyt8gCzzHhGmeiSgwrRJFQVSr1GplaCK0NDRqtTZSG6FjQigqUhfFXtgiwU95lSCodBq1RnfbIjdDr0U60gVOD17PCXpOPo57KG+Vsj1utNd5QVSpNbSNSApoiqbtCwJtWkU7Ju/T5IeoV02ekZihjllu1cxcFWtau3mndlZmY8sUy+meuCSbtC5CN/XOaXfdPfve++Lvn5P8YMr81AXmrMVLsnMeyc0rLFrx6GPUBPZSR5mz3FXh8weqa56qXb1+w8Znnn3u+Re2vLj1pZdf2bb91V2v737jzT1733r7nf0Hmg4eOnzk6AcfHv/o409aPz3xRduXX535ur2j81zX9+d/+LH7wk8/X+69crWv/9r1gd9YXhwE7oaMmRcVgePZf6BheXF8DQvQi6oZierJGcs11lUxM01rtbGZm3c2tkTMSrL0TLFJp3VT45LPzb7MUlMy+3uJrftHmY0mFsqrC8X5BdnIz8ccSkgLoQHQKDdbotHYwCnNzrLlG3jFztrYpCQvMKUa/POtJNJx4ESlTTsRJXDUFoIeaRg4W6fDYCZTJlLXTiBeGOiu5+sWnWLqJKmFveQYrr2A+kkH4kntZ2oNOdJ2rKboizpSv7LvvmWO7h0TvKDcIbdTNVbe6vilh51tfmQOvpf0ZSB61MeFxSnzmLxi/AuvKPeYmP6f8YpuhFeGaDwxwivFYbxSGcYrdWG8sjWMV/YSjh7hlcMMj/BKK8N2l532z7WzuzHIMdz5cThmkXJvhnhjbF5ZSshNd6qVmGRcbvHsAlL7qHs3hWy27cChjcC0zpAtrh6YtAE4+Pm43DKy21u9B3MmqAX3r/hhGHmFnoBkd5gNTo/HWekwVLpsgfJSyVBtSjAmmOYasjylDsnMzBVeh9NQnWqca8jw+yWXzWzIsbrc+VavIbfK6nRMDI80I1JLXR/NEQX8by//TmhZPmkYmt/jHHpPRnNaf8VgW3+xjG2Xfj8q42LF9QdaXuu9ItOhRse+S8s67MP29/t/kdG0T+74A+kqa3s=", "256": "eNrtV3tsU1UY/+6jj3UjrGwgKol3Y2gdsLTdnKMKexQ6u7A4uqGbmJi+1pV0bbltN0cw2Xj42F+8fOAfBCYK+ods8hoSCSjqIBhBFLeZgEx0aDQZk4HDhet3bstubxxDdInR9Ls55/zOd75+5/xOz705P6Fb+BZSyyxWC1AUAIUPCH10ndVsfqbC9rjFuniROEBXAxqrB6j3h3lbaQlXXfMUB3Fmd4aCcGvDHFfPkhrgzFy4c0tyuUNObAewuHicHFNWIU73RHEdwY4oXkVwYzgYRryeYL7KZka8A7HOE8UnCXZE8RWCnUEe4+kZiB+t90Wc0rohxe1fWomtBcsMWAheCEEQfGCHJuCgAnKxLsVePUQgjLgRI8JQhygENhwpQVQFPEb40VMLbsQg7d+acwDzDwuCcEjylR0G6MgH0ByUfLpHALQpAF2fST5pT4N23i66WCx0bS3A4E6ASTUAaacwz7KbGznRcbfYK07cq1II4OPBvXKjx4r8nZCDyAh6LEahDzIjvN/kDQVMobBLbMMhk9GQNy/fNNcgJhW+ATPQFDFS08RYhtQKlmVYpUKpFIsqSY1FpVSqk9VJGmKIUpI1KaRDkkR/SisYRqFRKVWaOzbhCGjV5A1hKC3QWorRUsIxuA95K8TlUaNnnWZYhVKFy0jGgH2puHyGwUUrcMU4+hyOA6tVTMkwFCvTlthVmSvSjS0btqtnlnQcnWo7PZCV6+BXJ2mm3TX97ntm3f+A7sHsvIfyHy6YZzIvXGQpfcxaVlm19Ikn8RA4Xe5aT513eSgcaWh8tmnlmrXrnn/hxZdaN27a/PIrr7625fW2N3a8+dbOXW+/896evfv2H+g8+P6HHx37+JNPu46f+OLMl1+d/bq7p/dC33cXv/+h/9KPP10e/PXK0NVrvw1fJ7wIz5s2Ji/cBIom/4GK8KLoRhKgZRUZBuWU4iUq+4q0TGOLOr1kw/aOo0kzc20DUx38ac20rLwLsy4TaiKzv0Zs9d9iNkpM4tUH1eUVFigvh2wkpAamHUAlftkMen07JR52wpZup0U/OcZGkTxDqkkZ8q8S24JJssVj2gspDIXHgtFCIQyfa9aADrbR0WbyXgmT5nejfHhV/KCOGe6X93+JD6abF5yUD5+XJ7/RdEk+WYl8sj3y8GsnZMkLt66UT3ZKPtnP8vD5g/Lk/VsTxBPEE8QTxBPEE8T/88SFHqEb7wzLbndJLYq7AdOxNtqvGSqG1NExKi5ObMdUX/o/qS/xts8W/WvqSxNTXyNYno6pr+o49eWLU1/Nceprc5z62oU4Naa+OgmOqa8ugp1eJ66f6iYKIqrEqIvjKLEForqQ1NXY6msxIj8qDzvqrXEVWKANoGAI73jrJZ9jC8CBdQDTeyVf1jaAyWsB9n8+rgKLrfZ2/ShnhGqg/pGKugFllYEI73SbOE8g4PG5OZ/XEalz8VyDMUefY5zDmQMuN28i7uVBt4drKNDP4YrDYd7rMHGldq+/3B7krPV2j3ti1NYRSFbjO1FEoVD630qkXlATPoUwcm/bodbZ53W739XtPm6a3dn2wWDr9b7WkU0T4BZ6/gDYWjbD", "1024": "eNrt3WlsFGUYB/BnZvbqtoYul6gkLpeuCGS7RYRVjrbQ2obGUooWMTG72+12SdtdZrctJZiUy4NPXB74gUBFQT8oyC2RgKICwQgiWGoCUtGi0QQqhyBhfN7Zwq6Rw45Eo/m/zcz7zDvHvs878+vXR2vRvqHMovzCfJIkIon/SGuTqwrz8p4pKX08v3DiBP2EXE7cTG6imtq4WlqQ6yyf+pSTUpovEIvSjRs/4/wRsSc6NJS63tIqgrEA96d5q1D5x/mRZRz3DCXiKhH7E/FsETfEo3GOF4lYLSvN43g1x65QIt4vYn8iPiviQFTl6+W+HD9aU10XSM6bMoK1UyZzn89bXxpPYYpRlKrJR43kpBLK5n0BH9VQHcU5buAr4lTFUYxK+UwuR2Wk8hW1PFJJQY4puX7zjhGN3qFp2vbkWNEOovUjiOzbkmOuR4gcGUR7PkuOJdc06lN9+pCJN7mykqhjDdEdU4l6HODnTLu6kLf7uhuslVNfqwKK8F+I1yrII4Wcf4CGceQhN28erY3616m13nAs4o3FK/Q+HvN6soaPGuEdmqU/VPua8kiWRBN7WTSTIvZmk0kxWcwWi75Z02y8WS0WW7otzS4aRxnp9gxxIB6SuFU2K4rZbrVY7V1u2k5y2Ey8HorkINkhKQ5J2033ct5mfXrStW9dVkxmi5Wnkc4XbMrk6SsKT9rMM+azz/J5MjnM3ftl5Vh6TPJZ+8/o6ZmzeJVtQO76Xb1KD54emO1X56bZe9/Z5667B913v+uBwcMfGvHwyFHevPET8gseKyyaXDbliSf5IwhUBCtDVeHpsXhdfcPMxlnz5i947vkXXly4ZOmyl15+5dXlrzW/vvqNN9esfevt9zZs3LR5y9Zt73/40e6PP/l0z959Xxz68vCRr1qOtp5o+/bkd9+3n/rhxzMdv5w9d/7CrxcvibwkzvNqu25evAiSLN6BVeQlyQ3iAofJ3C/L0j1nktU3o0d/zxxbz9zFq9bvShuQXXq6l189aO89cPiJQWdEanpmfy2xuYYyu5ZYMq82Ki8uyafiYhrMCdlIWUdk1f+zZbnd6yT9YxfZyutkfVx8xh49eUXsZjb+8b+S9TBRbK7+mbZShiLxZ6E4aCxdPNZkJxetlLvaddto5C7R/eYx+pOzjf2gS7nYbvTOn41NVW4as9/oTx43urBXGk8ZfSW5Rl/JBqOTvbDP4MKOXTHL6Cs5YPSV/GR0sqM7jC5s+wrABEzABEzABEzABEzABEzABEzABEzABEzABEzABEzABEzABEzABEzABEzABEzABEzABEzABEzABEzABEzABEzABEzABEzABEzABEzABEzABEzABEzABEzABEzABEzABEzABEzABEzABEzABEzABEzABEzABEzABEzABEzABEzABEzABEzABEzABEzABEzABEzABEzABEzABEzABEzABEzABEzABMz/DEztqNaitdG0WxV/HZdSWVbu7BPHU8/lUOa1c1LKdXp/3arG7j9VNdar6JrG/WtVje2dVY0v8/Z0Z1Xj8pSqxtUpVY2bUqoaL0uparyW48zOqsZbRdxZ1XiPiAPhAM9fahGVeRMVjqWTN6lwPEav2pusWnz9qsYTOaqlIJ9Tb17ZONJMNPIckbIoOeZfTrRlAVGf1uTYwJVE3eYTbf78ppWNO2d7q+NEzhzaSPpb1YmvUNHkSJ0aCHqdoUgkVB10Vof9dVUVqrPeM8w9zDPEmRepCKpeMTw9Ggw560e6hzhz4nE17Pc6C3zh2mJf1FlY4wsFb08V452UbhMfsyQ56H9beriVbCKfsXT5nuaFruaFD25NdMdden+pTexd7+716sfb9aPmDzoSo+8kLrq8FLfiVtz6j96qHf0d0SSqxQ=="}
CHART
cat >cases.py <<'CASES'
# SPDX-License-Identifier: Apache-2.0
# This is a test for the two known CC0 samples, not a generic JPEG parser.
from pathlib import Path
from hashlib import sha256
from struct import pack, unpack_from
import base64, json, zlib
def markers(b):
    assert b[:2]==b'\xff\xd8'
    i=2
    while i<len(b):
        assert b[i]==255,(i,b[i:i+4].hex())
        n=2+unpack_from('>H',b,i+2)[0]
        assert 4<=n<=len(b)-i
        yield i,b[i+1],b[i:i+n]
        if b[i+1]==218:return
        i+=n
    raise ValueError('missing SOS')
def parts(d):
    m=list(markers(d))
    [(p,_,mp)]=[(i,t,s) for i,t,s in m if t==226 and s[4:8]==b'MPF\0']
    assert len(mp)==90 and mp[8:10]==b'MM'
    n=unpack_from('>I',mp,62)[0]
    length,delta=unpack_from('>II',mp,78)
    assert p+8+delta==n and n+length==len(d)
    assert d[n-2:n+2]==b'\xff\xd9\xff\xd8' and d[-2:]==b'\xff\xd9'
    return p,mp,d[:p]+d[p+90:n],d[m[-1][0]:n],d[n:]
def move(d,first=None,early=True):
    pos,mp,main,scan,aux=parts(d)
    if first:
        _,tag,old=next(markers(main))
        assert tag==224 and old[4:8]==b'JFIF' and first[4:10]==b'Exif\0\0'
        main=main[:2]+first+main[2+len(old):]
    at=next(i for i,t,s in markers(main) if t==(219 if early else 218))
    piece=bytearray(mp)
    size=len(main)+len(piece)
    piece[62:66]=pack('>I',size)
    piece[78:86]=pack('>II',len(aux),size-(at+8))
    final=main[:at]+piece+main[at:]+aux
    assert parts(final)==(at,piece,main,scan,aux)
    return final
def save(name,d):
    with open(name+'.jpg','xb') as out:out.write(d)
    print(name,sha256(d).hexdigest(),'MPF',parts(d)[0])
old={'hdr':'3e82367b3f7c34ccfa20d4b1a594bcc14ef0e0f7a7d71ff17efbbe3143668cf4',
     'rgb':'e92388a622c822ddf13431fea4cc8ab884cf6fec768b1561e9f055135f9b8305'}
def cases():
    sdr=Path('sdr.jpg').read_bytes()
    assert sha256(sdr).hexdigest()=='04e58da3c47ade50b839fc3974daf31eb5770ddb8f64a801a26b956c5a19d88d'
    tiny=bytes.fromhex('ffe100224578696600004d4d002a00000008000101120003000000010001000000000000')
    real=next(markers(Path('exif.jpg').read_bytes()))[2]
    assert len(tiny)==36 and len(real)==278
    for label in old:
        data=Path(label+'.jpg').read_bytes()
        assert move(data)==data
        late=move(data,early=False)
        assert sha256(late).hexdigest()==old[label]
        save('late-'+label,late)
        save('min-'+label,move(data,tiny))
        save('late-min-'+label,move(data,tiny,False))
        save('real-'+label,move(data,real))
    # Google libultrahdr 2.0.2. Four neutral stripes, linear .125/.4/1.25/3.5.
    # Their input codestreams and gain maps remain untouched.
    for w,enc in json.loads(Path('bars.json').read_text()).items():
        save('google-'+w+'-bars',move(zlib.decompress(base64.b64decode(enc))))
if __name__=='__main__':cases()
CASES
python3 cases.py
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
        setbuf(stdout,NULL);
        for (NSString *path in @[@"sdr.jpg",@"hdr.jpg",@"rgb.jpg",@"dark.jpg",
               @"min-hdr.jpg",@"min-rgb.jpg",@"real-hdr.jpg",@"real-rgb.jpg",
               @"late-hdr.jpg",@"late-rgb.jpg",@"late-min-hdr.jpg",@"late-min-rgb.jpg"]) {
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
            int late=[path hasPrefix:@"late-"];
            int ok = !errors && sPeak>0.01 && sPeak<1.03 && (dark || maxDiff<=0.001);
            if (plain || dark) ok &= !above && maxGain<0.025 && (plain ? (!iso && !apple) : iso!=NULL);
            else if (late) ok &= hPeak>0 && hPeak<4.3; // the old placement need only decode
            else ok &= iso && above>0 && hPeak>1.2 && hPeak<4.3 && maxGain>0.2;
            printf(" SDR=%.6f HDR=%.6f above1.05=%zu lift=%.6f baseChanged=%zu maxBaseDelta=%.7f invalid=%zu %s\n",
                   sPeak,hPeak,above,maxGain,dark?0:differs,dark?0:maxDiff,errors,ok?(late?"NEGATIVE-READABLE":"PASS"):"FAIL");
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
status=0
./check || status=1
cat >chart.m <<'OBJC'
// SPDX-License-Identifier: Apache-2.0
#import <Foundation/Foundation.h>
#import <CoreImage/CoreImage.h>
#import <ImageIO/ImageIO.h>
#import <CoreGraphics/CoreGraphics.h>
static CIImage *chart(CGColorSpaceRef linear, BOOL high, int edge, int kind) {
    static const float light[4] = {0.125, 0.4, 1.25, 3.5};
    NSMutableData *data=[NSMutableData dataWithLength:edge*edge*16];
    float *p=data.mutableBytes;
    for (int i=0;i<edge*edge;i++) {
        int x=i%edge;
        float v=kind ? 0.125f+3.375f*x/(edge-1) : light[x/(edge/4)];
        float y=(float)(i/edge)/(edge-1);
        float rgb[3]={v,kind==2?v*(.25f+.75f*y):v,kind==2?v*(1-.65f*y):v};
        for(int c=0;c<3;c++)p[i*4+c]=!high && rgb[c]>1 ? 1 : rgb[c];
        p[i*4+3]=1;
    }
    return [CIImage imageWithBitmapData:data bytesPerRow:edge*16 size:CGSizeMake(edge,edge)
                          format:kCIFormatRGBAf colorSpace:linear];
}
int main(void) {
    @autoreleasepool {
        CGColorSpaceRef linear=CGColorSpaceCreateWithName(kCGColorSpaceExtendedLinearSRGB);
        CGColorSpaceRef display=CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        CIContext *c=[CIContext contextWithOptions:@{kCIContextUseSoftwareRenderer:@YES}];
        const int sizes[]={256,1024,2048};
        for(int i=0;i<3;i++) for(int g=0;g<3;g++) @autoreleasepool {
            int e=sizes[i];
            CIImage *hi=chart(linear,YES,e,g), *lo=chart(linear,NO,e,g);
            NSData *jpg=[c JPEGRepresentationOfImage:lo colorSpace:display
                       options:@{kCIImageRepresentationHDRImage:hi}];
            NSString *path=[NSString stringWithFormat:@"apple-%d-%@.jpg",e,g==2?@"color":(g?@"gradient":@"bars")];
            if (![jpg writeToFile:path atomically:YES]) return 1;
        }
        CIImage *photo=[CIImage imageWithContentsOfURL:[NSURL fileURLWithPath:@"sdr.jpg"]];
        CIImage *hi=[photo imageByApplyingFilter:@"CIExposureAdjust" withInputParameters:@{kCIInputEVKey:@1.5}];
        NSData *jpg=[c JPEGRepresentationOfImage:photo colorSpace:display
                    options:@{kCIImageRepresentationHDRImage:hi}];
        if (![jpg writeToFile:@"apple-photo.jpg" atomically:YES]) return 2;
        CGColorSpaceRelease(display);
        CGColorSpaceRelease(linear);
    }
    return 0;
}
OBJC
cat >inspect.m <<'OBJC'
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
    setbuf(stdout,NULL);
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
        else if (iso && hp>1.2 && h) control++;
        if (iso) CFRelease(iso);
        if (apple) CFRelease(apple);
        CFRelease(src);
    }
    return invalid ? 2 : (control ? 0 : 1);
}
OBJC
xcrun clang -O2 -mmacosx-version-min=15.0 -framework Foundation -framework CoreGraphics -framework ImageIO -framework CoreImage chart.m -o chart
xcrun clang -O2 -mmacosx-version-min=15.0 -framework Foundation -framework CoreGraphics -framework ImageIO inspect.m -o inspect
./chart
good=0
missed=0
for f in apple-*.jpg google-*.jpg; do
    rc=0
    ./inspect "$f" 2>err.log || rc=$?
    cat err.log
    warnings=$(grep -ci 'too few samples' err.log || true)
    if [ "$rc" = 0 ] && [ "$warnings" = 0 ]; then
        echo "$f: HDR positive"
        good=$((good+1))
    else
        echo "$f: NOT a positive control, exit=$rc, too-few-samples=$warnings"
        missed=$((missed+1))
        if [ "$rc" -gt 1 ]; then status=1; fi
    fi
done
echo "Separate chart diagnostics: confirmed HDR $good, inconclusive/failed $missed"
if [ "$good" -eq 0 ]; then status=1; fi
exit "$status"
