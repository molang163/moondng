"""Run the native CLI on six CC0 originals and pin both sides before Mac readback."""
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import sys

EXPECTED = {
    "5961": "a054700e715b91f0f18a3ed3f544da48a0fc623e2e5c04b5de51a90027d25522",
    "7280": "389d0686516796db6aaa11403eb612caca78bc19315c5679bdc1aa0ed7e8b604",
    "2649": "73b9cc0e378ebd49851404112717567fbf670b7c2a9d4cf9bd0fb2e41fa9f8f6",
    "2640": "877d21a5f519c14de241c723042b583f859cbfcfdcc10c03399d7b8ef1e325d3",
    "915": "a6cc9211247ab93f939e576fba80b8f5e68b29513a9f89465e311c211e694830",
    "7751": "5345e8cd4b21709895c51b3cb954db09ff9244b4fd07a5c229a439907ba15eda"
}

def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def build(cli, dest):
    dest.mkdir(parents=True, exist_ok=False)
    samples = {}
    for line in Path("tools/samples.tsv").read_text().splitlines():
        if line and line[0].isdigit():
            num, _, _, digest, url = line.split("\t")
            samples[num] = (Path.home()/".cache/moondng"/(num+".dng"), digest, url)
    samples["7280"] = (Path("examples/7280.dng"),
                        "80ae0b8fdce3f58286fc194513c6ec0080ab07caca753408b00ca72c90e5ad0c",
                        "https://raw.pixls.us/getfile.php/7280/nice/")
    with (dest/"manifest.jsonl").open("x") as report, (dest/"ORIGIN.txt").open("x") as origin:
        print("CC0 1.0 https://creativecommons.org/publicdomain/zero/1.0/\n"
              "Source DNGs from raw.pixls.us. Copies made by moondng using lossy JPEG XL.",file=origin)
        for num in ("5961","7280","2649","2640","915","7751"):
            photo, digest, url = samples[num]
            if sha(photo) != digest:
                raise ValueError("wrong source #"+num)
            print(num,url,file=origin)
            src = dest / (num+"_source.dng")
            out = dest / (num+"_lossy.dng")
            shutil.copyfile(photo,src)
            args = ["--lossy"]
            if num == "7280":
                args += ["--distance","0.2"]
            subprocess.run([cli,"convert",src,out,*args],check=True)
            before, after = [json.loads(subprocess.check_output([cli,"info",path])) for path in (src,out)]
            if after["compression"] != 52546 or abs(after["jxl_distance"]-0.2) >= 1e-7:
                raise ValueError("expected new JPEG XL at distance 0.2")
            if any(before[k] != after[k] for k in ("active","crop","orientation")):
                raise ValueError("crop changed")
            if sha(src) != digest or sha(out) != EXPECTED[num]:
                raise ValueError("unexpected input or conversion #"+num)
            for path,info in [(src,before),(out,after)]:
                row = dict(name=path.stem,sha=sha(path),size=path.stat().st_size,
                           width=info["width"],height=info["height"],active=info["active"],
                           crop=info["crop"],tile=[info["tile_width"],info["tile_height"]])
                print(json.dumps(row),file=report,flush=True)
                print(json.dumps(row),flush=True)


if __name__ == "__main__":
    build(*(Path(arg).resolve() for arg in sys.argv[1:]))
