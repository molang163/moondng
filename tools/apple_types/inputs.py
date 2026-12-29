"""Generate pinned CC0 controls for an isolated Core Image compatibility check."""
from pathlib import Path
import hashlib
import json
import struct
import subprocess
import sys
import tempfile

PIN = dict(
    source="3a859e917a91698a3e15ce3b3721a48a1fb1296873e0697d3bf7c2793297200d",
    lossy="b2687bca78d8b74108132fefa77dae160ae24c4c9c10db780495ec06a277c289",
    sdk_lossy="c4be37a9e0f5c278455673ff4bea44fb7c94f95e3667320e68eb1e71db73a757",
)
def sha(data):
    return hashlib.sha256(data).hexdigest()

def directory(data, offset=None):
    e = {b"II": "<", b"MM": ">"}[bytes(data[:2])]
    def table(at):
        n, = struct.unpack_from(e+"H", data, at)
        return {struct.unpack_from(e+"H", data, p)[0]:p for p in range(at+2, at+2+n*12, 12)}
    at, = struct.unpack_from(e+"I", data, 4)
    fields = table(at)
    if offset != "root" and 330 in fields and 50975 not in fields:
        at, = struct.unpack_from(e+"I", data, fields[330]+8)
        fields = table(at)
    return e, at, fields

def drop(data, tag, root=False):
    e, at, fields = directory(data, "root" if root else None)
    p = fields[tag]
    end = at+2+12*len(fields)+4
    data[p:end-12] = data[p+12:end]
    data[end-12:end] = bytes(12)
    struct.pack_into(e+"H",data,at,len(fields)-1)

def types(base, order):
    data = bytearray(base)
    e, at, tags = directory(data)
    if e != order:
        raise ValueError("unexpected byte order")
    for k in [50975,52547]:
        p = tags[k]
        if struct.unpack_from(e+"HHII",data,p) != (k,4,1,2):
            raise ValueError("not a LONG 2")
        struct.pack_into(e+"HHIHH", data,p,k,3,1,2,0)
    return data

def padded(base):
    # Preserve the whole active area. Extend each original unpacked row by
    # repeating its last two CFA sites before companding and interleaving.
    data = bytearray(base)
    e, at, tags = directory(data)
    def value(k): return struct.unpack_from("<I",data,tags[k]+8)[0]
    if (e,value(256),value(257),value(278),value(259)) != ("<",4080,3072,256,1):
        raise ValueError("wrong unpacked layout")
    offsets = struct.unpack_from("<12I",data,value(273))
    if offsets[0]+4080*3072*2 != len(data):
        raise ValueError("unexpected strip range")
    data = data[:offsets[0]]
    struct.pack_into("<I",data,tags[256]+8,4096)
    for i,off in enumerate(offsets):
        struct.pack_into("<I",data,value(273)+4*i,len(data))
        struct.pack_into("<I",data,value(279)+4*i,4096*256*2)
        for y in range(256):
            end = off+(y+1)*8160
            data.extend(base[end-8160:end])
            data.extend(base[end-4:end]*8)
    drop(data,51111,root=True)
    return data

def big_endian(work):
    for num in ("915","2433"):
        for tsv in ("samples","regression_samples"):
            for line in Path("tools/"+tsv+".tsv").read_text().splitlines():
                if not line.startswith(num+"\t"):
                    continue
                digest,url = line.split("\t")[-2:]
                src = Path.home()/".cache"/("moondng" if num=="915" else "moondng-all/dng")/(num+".dng")
                if not src.is_file():
                    src = work/(num+".dng")
                    result = subprocess.run(["curl","-fsSL","--max-time","40","--connect-timeout","6",url,"-o",src])
                    if result.returncode:
                        continue
                data = src.read_bytes()
                if sha(data)!=digest or data[:2]!=b"MM":
                    raise ValueError("invalid public original")
                return num,url,data
    raise FileNotFoundError("missing big-endian original")

def build(cli, archive, dest):
    dest.mkdir(parents=True,exist_ok=True)
    if any(dest.iterdir()):
        raise FileExistsError(dest)
    def record(name,b):
        path = dest/(name+".dng")
        with path.open("xb") as f:
            f.write(b)
        row = dict(name=name,sha=sha(b),size=len(b))
        print(json.dumps(row),flush=True)
        with (dest/"manifest.jsonl").open("a") as f:
            print(json.dumps(row),file=f)
    for key,digest in PIN.items():
        name = "5961_"+key
        data = (archive/(name+".dng")).read_bytes()
        if sha(data)!=digest:
            raise ValueError("wrong control "+name)
        record(name,data)
        if key=="lossy":
            data = types(data,"<")
            record("5961_short",data)
        if key!="source":
            data = bytearray(data)
            drop(data,51009)
            record(("5961_sdk" if key=="sdk_lossy" else "5961_short")+"_no_opcode2",data)
    with tempfile.TemporaryDirectory() as tmp:
        tmp = Path(tmp)
        def convert(b,*opts):
            src = tmp/"in.dng"
            dst = tmp/"out.dng"
            src.write_bytes(b)
            subprocess.run([cli,"convert",src,dst,*opts],check=True)
            b = dst.read_bytes()
            dst.unlink()
            return b
        orig = (dest/"5961_source.dng").read_bytes()
        padded_raw = padded(convert(orig,"--compression","none"))
        aligned = convert(padded_raw,"--lossy","--distance","0.2")
        record("5961_aligned",aligned)
        record("5961_aligned_short",types(aligned,"<"))
        sigma = Path("examples/7280.dng").read_bytes()
        if sha(sigma)!="80ae0b8fdce3f58286fc194513c6ec0080ab07caca753408b00ca72c90e5ad0c":
            raise ValueError("wrong Sigma fp")
        record("7280_source",sigma)
        record("7280_short",types(convert(sigma,"--lossy","--distance","0.2"),"<"))
        try:
            num,url,data = big_endian(tmp)
        except FileNotFoundError:
            (dest/"MISSING").write_text("Missing big-endian original\n")
            url = "unavailable"
        else:
            record(num+"_source",data)
            record(num+"_short",types(convert(data,"--lossy","--distance","0.2"),">"))
    (dest/"ORIGIN.txt").write_text(
        "CC0 1.0 https://creativecommons.org/publicdomain/zero/1.0/\n"
        "Google Pixel 6 Pro, raw.pixls.us #5961 (photographer not named), "
        "https://raw.pixls.us/getfile.php/5961/nice/\n"
        "Sigma fp, raw.pixls.us #7280 (see examples), https://raw.pixls.us/getfile.php/7280/nice/\n"
        "Big-endian public original: "+url+"\n"
        "The SDK controls are adaptations of #5961 by Adobe DNG SDK 1.7.1. "
        "Other copies use moondng JPEG XL distance 0.2. Short changes the "
        "interleave tag types only. No_opcode2 removes OpcodeList2. "
        "Aligned pads 16 columns outside the active area before conversion.\n")
    if (dest/"MISSING").exists():
        raise FileNotFoundError("Missing big-endian original")

if __name__=="__main__":
    build(*(Path(a).resolve() for a in sys.argv[1:]))
