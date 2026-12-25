# Reading a DNG through TIFF APIs · 同一张 DNG，各个库读到了什么

A DNG can contain both a finished preview and an array of measurements from the sensor. On the two Canon files, the main Bayer image is in a SubIFD. On the LG and Sigma files it is in the first IFD. A CFA value is a single sensor reading. Developing a color photograph also involves the camera calibration, demosaicing and cropping.

下表记录了 2026 年 12 月 25 日用 MoonBit 原生后端调用各库公开接口的结果。两张佳能原片的主图在子目录，LG 和适马的主图在首个目录。尺寸的单位是像素，CFA 是单通道的感光点读数。结果只适用于[这四份文件](../tools/samples.tsv)和列出的版本、入口。

| Reader / 读取入口 | Canon #2649 | Canon #5098 | LG #1043 | Sigma #7280 |
| --- | --- | --- | --- | --- |
| [t-ujiie-g/tiff 0.1.1](https://mooncakes.io/docs/t-ujiie-g/tiff@0.1.1) `read_tiff` + `Window::block` | RGB 256×143 | RGB 256×192 | CFA 5312×2988 | CFA 1936×1090 |
| [moonbitstack/moonimage 0.4.0](https://mooncakes.io/docs/moonbitstack/moonimage@0.4.0/tiff) `decode_pages` | RGB 256×143 | RGB 256×192 | Unsupported CFA | Unsupported CFA |
| [riantr/moonbit_image 0.3.16](https://mooncakes.io/docs/riantr/moonbit_image@0.3.16) `decode_tiff` | Unsupported type 8 | Unsupported type 10 | Unsupported type 10 | Unsupported type 10 |
| [mizchi/image 0.5.0](https://mooncakes.io/docs/mizchi/image@0.5.0) `decode_tiff_pages` | Preview 256×143 | Preview 256×192 | Unsupported 10-bit samples | Unsupported CFA |
| [moondng 99acb46](https://github.com/molang163/moondng/commit/99acb4665a7dd291560adbedd531dc0107273b90) `raw` | CFA 1920×1080 | CFA 2888×2136 | CFA 5312×2988 | CFA 1936×1090 |
| moondng `develop` | RGB 1904×1064 | RGB 2816×2112 | RGB 5312×2988 | RGB 1920×1080 |

On both Canon files each page reader returned one thumbnail. On LG and Sigma, `t-ujiie-g/tiff` recovered **all 17,982,496 sensor values**. The 10-bit LG codes already occupy two bytes each. Widening the 8-bit Sigma codes to 16 bits without scaling gave a byte-for-byte match with `moondng raw` on both files. The comparison is before linearization and black subtraction.

两种分页接口在每张佳能原片上都只列出一张缩略图。LG 的 15,872,256 个采样和适马的 2,110,240 个采样经 `t-ujiie-g/tiff` 解包后，统一成小端 16 位整数，与 `moondng raw` 逐值相同。这里保留了黑电平，适马的码值还没经过线性化查表。表中 `type 8` 和 `type 10` 指 TIFF 字段类型，`Unsupported CFA` 指光度解释值 32803。

<details>
<summary>Reproduce in a temporary MoonBit project · 在独立临时目录里复跑</summary>

Follow the [native build steps](../tools/README.md#build-and-run-without-a-sample-cache), then run this block at the repository root with Bash and Python 3.9+. The four libraries are test inputs only. The commands fetch the four CC0 files, check their SHA-256, print the PPM headers and reader results, compare both CFA arrays and remove the temporary directory.

先按[验证说明](../tools/README.md)编译原生 CLI，再从仓库根目录运行下列命令。它会下载并校验四份 CC0 样片，核对解码结果，退出时清理临时目录。四个对照库只安装在测试项目中。

```bash
(
set -e
export MOON_WORK=off
cli="$PWD/_build/native/release/build/cmd/moondng/moondng.exe"
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
python3 tools/verify_raw.py --fetch-only --cache "$work" \
  --sample 2649 --sample 5098 --sample 1043 --sample 7280
cd "$work"
for id in 2649 5098 1043 7280; do
  "$cli" raw "$id.dng" "$id.raw"
  "$cli" develop "$id.dng" "$id.ppm"
  head -n 3 "$id.ppm"
done
cat > moon.mod <<'MOD'
name = "local/probe"

import {
  "t-ujiie-g/tiff@0.1.1",
  "moonbitstack/moonimage@0.4.0",
  "riantr/moonbit_image@0.3.16",
  "mizchi/image@0.5.0",
}
MOD
cat > moon.pkg <<'PKG'
import {
  "t-ujiie-g/tiff" @tj,
  "moonbitstack/moonimage/tiff" @mi,
  "riantr/moonbit_image" @ri,
  "mizchi/image" @mz,
  "moonbitlang/core/async/fs",
  "moonbitlang/core/env",
}

pkgtype(kind: "executable")

supported_targets = "+native"
PKG
cat > main.mbt <<'MBT'
async fn main {
  for path in @env.args()[1:] {
    let data = @fs.read_binary(path)
    println(path)
    try {
      let (images, little) = @tj.read_tiff(data)
      for i in images {
        let bands = Array::makei(i.samples, n => n)
        let w = @tj.Window::new(i, little, 0, 0, i.width, i.height, bands, 0.0)
        for n in 0..<(i.across() * i.down()) {
          let start = i.offsets[n].to_int()
          w.block(n, data[start:start + i.counts[n].to_int()], false)
        }
        println("tiff: \{i.width}x\{i.height} photo=\{i.photometric} bands=\{w.bands.length()}")
        if i.samples == 1 {
          @fs.write_binary(path + ".band", Bytes::from_array(w.bands[0]), create_mode=CreateNew)
        }
      }
    } catch {
      e => println("tiff: \{e}")
    }
    try {
      for i in @mi.decode_pages(data) {
        println("moonimage: \{i.width}x\{i.height}")
      }
    } catch {
      e => println("moonimage: \{e}")
    }
    try {
      let i = @ri.decode_tiff(data)
      println("moonbit_image: \{i.width}x\{i.height}")
    } catch {
      e => println("moonbit_image: \{e}")
    }
    try {
      for i in @mz.decode_tiff_pages(data) {
        println("image: \{i.width}x\{i.height}")
      }
    } catch {
      e => println("image: \{e}")
    }
  }
}
MBT
moon run . --target native --release -- 2649.dng 5098.dng 1043.dng 7280.dng
python3 - <<'PY'
from pathlib import Path
for name in ("1043", "7280"):
    band = Path(name + ".dng.band").read_bytes()
    if name == "7280":
        wide = bytearray(2 * len(band))
        wide[::2] = band
        band = wide
    assert band == Path(name + ".raw").read_bytes()
    print(name, len(band) // 2, "matching values")
PY
)
```

</details>
