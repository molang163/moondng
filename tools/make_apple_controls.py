"""Linux only. Reuse three checksum-pinned images from run 52453057176."""
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

from make_dngs import sha

HEAD = "7cc79b45eba368cb851a2a5e8a2f4b8147f073f5"
PINNED = {
    "5961_source": "3a859e917a91698a3e15ce3b3721a48a1fb1296873e0697d3bf7c2793297200d",
    "5961_lossy": "b2687bca78d8b74108132fefa77dae160ae24c4c9c10db780495ec06a277c289",
    "bracket": "7f7e896bb130f4e015328b9368eb9626a015d92ec5f3b0118ebaae078ccc3d12",
    "885_source": "6275226bfa2d86ba479130999d045ea0b8da6be4b011130c9eb91cd6a0eb2233",
}
ORDER = ("5961_source", "5961_lossy", "5961_sdk_lossy", "bracket", "bracket_sdk", "885_source")
CREDIT = """Google Pixel 6 Pro, raw.pixls.us #5961, photographer not named in the
image or the public sample index. https://raw.pixls.us/getfile.php/5961/nice/
5961_source is the original, 5961_lossy was converted with moondng --lossy,
5961_sdk_lossy was rewritten from the original by Adobe DNG SDK 1.7.1 (-lossyMosaicJXL).
885_source is Simon Harhues' Canon EOS 5D Mark III HDRMerge v0.5.0 DNG.
https://raw.pixls.us/getfile.php/885/nice/
These four files are CC0 1.0. https://creativecommons.org/publicdomain/zero/1.0/

Google HDR+ Burst Photography Dataset, Samuel W. Hasinoff, Dillon Sharlet,
Ryan Geiss, Andrew Adams, Jonathan T. Barron, Florian Kainz, Jiawen Chen
and Marc Levoy, 2016. https://hdrplusdata.org/dataset.html
bracket is a moondng Float32 merge of 33TJ_20150606_224837_294 frames N000,
N001 and N009. bracket_sdk was rewritten from bracket by Adobe DNG SDK 1.7.1 (-dng).
Both adaptations are CC BY-SA 4.0. https://creativecommons.org/licenses/by-sa/4.0/
The same terms apply to the respective previews. SDK rewrites: 由 Adobe SDK 改写。
"""


def main(cli, sdk, original, out):
    if subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip() != HEAD:
        raise ValueError("run in the pinned engine checkout")
    out.mkdir(parents=True, exist_ok=False)
    rows = {}
    for name in ("5961_source", "885_source", "bracket"):
        src = original / (name + ".dng")
        if sha(src) != PINNED[name]:
            raise ValueError("unexpected input SHA-256 for " + name)
        shutil.copyfile(src, out / src.name)
    cmds = {
        "5961_lossy": [cli, "convert", "5961_source.dng", "5961_lossy.dng", "--lossy"],
        "5961_sdk_lossy": [sdk, "-lossyMosaicJXL", "-dng", "5961_sdk_lossy.dng", "5961_source.dng"],
        "bracket_sdk": [sdk, "-dng", "bracket_sdk.dng", "bracket.dng"],
    }
    for name in ORDER:
        path = out / (name + ".dng")
        if name in cmds:
            subprocess.run(cmds[name], cwd=out, check=True, timeout=240)
        digest = sha(path)
        if name in PINNED and digest != PINNED[name]:
            raise ValueError("unexpected SHA-256 for " + name)
        info = json.loads(subprocess.check_output([cli, "info", path]))
        fields = {k: info.get(k) for k in ("width", "height", "bits", "compression",
                                             "samples_per_pixel", "sample_format", "jxl_distance")}
        if name in ("5961_lossy", "5961_sdk_lossy"):
            if (fields["compression"] != 52546 or fields["samples_per_pixel"] != 1 or
                    abs(fields["jxl_distance"] - 0.2) > 0.0001):
                raise ValueError("expected single-plane lossy JPEG XL")
        if name in ("bracket", "bracket_sdk"):
            if (fields["bits"], fields["sample_format"], fields["samples_per_pixel"]) != (32, 3, 1):
                raise ValueError("expected a Float32 mosaic")
            with tempfile.TemporaryDirectory() as tmp:
                raw = Path(tmp) / "pixels.raw"
                subprocess.run([cli, "raw", path, raw], check=True)
                fields["raw_sha"] = sha(raw)
        row = dict(name=name, file=path.name, sha=digest, size=path.stat().st_size, **fields)
        rows[name] = row
        print(json.dumps(row), flush=True)
    if rows["bracket"]["raw_sha"] != rows["bracket_sdk"]["raw_sha"]:
        raise ValueError("SDK rewrite changed bracket values")
    (out / "ORIGIN.txt").write_text(
        f"{HEAD}\nCLI SHA-256: {sha(cli)}\nDNG validator SHA-256: {sha(sdk)}\n"
        "Recovered 5961_source, 885_source and bracket from run 52453057176. "
        "The merge is byte identical to the one from the pinned CLI.\n" + CREDIT)
    (out / "manifest.jsonl").write_text("".join(json.dumps(r) + "\n" for r in rows.values()))
    if {p.name for p in out.iterdir()} != {"ORIGIN.txt", "manifest.jsonl", *(n + ".dng" for n in ORDER)}:
        raise ValueError("unexpected files in the one-day artifact")


if __name__ == "__main__":
    main(*(Path(arg).resolve() for arg in sys.argv[1:]))
