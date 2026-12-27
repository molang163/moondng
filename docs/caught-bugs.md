# 检查抓到过哪些真实错误

**This product includes DNG technology under license by Adobe.**

从读不进原片到成片发粉，四次修复用到了四种对照。下文的编号对应 [CC0 原片清单](../tools/samples.tsv)和[补充清单](../tools/compat_samples.tsv)。

## 读不进小蚁 #3229

小蚁 YIAC 3 把 1,200 万个原值分成 192 块存储。旧版读到无损 JPEG 的类别 16 时，只接受代表 −32768 的一种写法，遇到其他值就报错。这份 DNG 1.0 实际写了正负两种差值。

逐块检查发现，类别后面还有 16 位数据。[修复](https://github.com/molang163/moondng/commit/647181fd69622c5815c3724166fe7a63300b31e4)后先按实际差值加上预测值，再取低 16 位。用 LibRaw 独立解包，两边 12,000,000 个值全部相同。

## 大疆 #5140 预览的颜色偏了

Mavic 3 的 JPEG 预览把色度样本放在对应亮度样本的位置。旧版按采样格中心插值。较大预览的 2,073,600 个通道值里，有 1,207,747 个取值不对，最大相差 77 级。

[参考程序](../tools/verify_auxiliary_photos.py)单独读取颜色分量，按 TIFF 声明的位置和 JPEG 的采样比例插值，由此发现了取样位置的偏差。[修复](https://github.com/molang163/moondng/commit/9d317a39bd9af88aecd8c2d8e88af60c5041b2e1)后，33 张同类预览的 927,847,920 个值全部吻合。

## 哈苏 #3009 裁剪后最后一行取错了

在 L1D-20c 原片的临时副本上，只改用户裁剪、缩放和方向。边界本应是整数，浮点计算却让它落到了相邻像素一侧。最后一行有 32 个像素取错了行，16 位通道最多相差约 2,518 级。

[参考程序](../tools/verify_user_crop.py)用分数计算边界，再从原始读数独立扣黑电平、缩放和旋转。修复时只校正[整数和半像素附近的舍入误差](https://github.com/molang163/moondng/commit/d34da6518e30336f1c343b28cdddcf69f48cee0d)，并按[原坐标的精度](https://github.com/molang163/moondng/commit/b216f66b4cfd7654abd4227e7d82c19230bd97ec)处理相近边界。32 × 256 个像素全部回到半个码值的舍入范围内。

## 树莓派 #4169 亮白处发粉

IMX477 的原值能和 LibRaw 对上，显影后白色却偏粉。旧版对白点和通道饱和的处理让绿色落后于红蓝。[调整白点及绿色恢复](https://github.com/molang163/moondng/commit/d840e50263e64ce02e73ccf73ca7caec44fcd0ec)后，又让[颜色变换和缩放](https://github.com/molang163/moondng/commit/1e687487161c882cf444d7a80317d04987779a26)保留中性高光。

[检测](../tools/verify_display.py)先在 Adobe 参考图里找出三个通道均值都达到 250 的 16 × 16 亮白块，再看默认成片同一位置。按 8 位画面计算，红蓝均值减去绿色后大于 6 就记为偏粉。修复前 832 块全部偏粉，修复后为 0 块。[完整对照](verification.md#显影白点与基准曝光)也列出其他照片的变化。

## 在本机复查

按[测试说明](../tools/README.md)准备原生 release 程序和 Python 环境。最后一项需要自备 Adobe DNG SDK 1.7.1 的 `dng_validate`，把其绝对路径设为 `DNG_VALIDATE`。以下命令检查当前版本。我们也按上文顺序用旧提交 `99acb46`、`3394d13`、`80cefbd`、`5ea1ae7` 构建的原生程序重现了四个错误。

```sh
cache=~/.cache/moondng
py=~/.cache/moondng-env/bin/python
cli=_build/native/release/build/cmd/moondng/moondng.exe
python3 tools/verify_raw.py --cache "$cache" --sample 3229 --sample 3009 --sample 5140 --sample 4169 --fetch-only
"$py" tools/verify_raw.py --cache "$cache" --cli "$cli" --sample 3229
"$py" tools/verify_auxiliary_photos.py --cache "$cache" --cli "$cli" --sample 5140
"$py" tools/verify_user_crop.py --cache "$cache" --cli "$cli"
"$py" tools/verify_display.py --cache "$cache" --cli "$cli" --dng-validate "$DNG_VALIDATE" --sample 4169
```
