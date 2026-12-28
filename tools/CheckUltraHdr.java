// SPDX-License-Identifier: Apache-2.0
// Android 14+ test only. See docs/ultra-hdr.md for the SDK commands.
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.graphics.Gainmap;
import android.graphics.ImageDecoder;
import android.os.Build;

import java.io.File;
import java.io.IOException;
import java.util.Arrays;

public final class CheckUltraHdr {
    private static void require(boolean ok, String message) {
        if (!ok) throw new AssertionError(message);
    }

    private static Bitmap read(String path, boolean imageDecoder) throws IOException {
        if (imageDecoder) {
            return ImageDecoder.decodeBitmap(ImageDecoder.createSource(new File(path)),
                    (decoder, info, source) -> decoder.setAllocator(ImageDecoder.ALLOCATOR_SOFTWARE));
        }
        Bitmap bitmap = BitmapFactory.decodeFile(path);
        require(bitmap != null, "Cannot decode " + path);
        return bitmap;
    }

    private static void check(String name, float expected, float... values) {
        for (float value : values) {
            require(Math.abs(value - expected) <= 0.0001f,
                    name + " expected " + expected + ", got " + value);
        }
    }

    private static void sameSize(Bitmap a, Bitmap b) {
        require(a.getWidth() == b.getWidth() && a.getHeight() == b.getHeight(),
                "Bitmap sizes differ");
    }

    private static void verify(String[] args, boolean imageDecoder) throws IOException {
        Bitmap plain = read(args[0], imageDecoder);
        Bitmap hdr = read(args[1], imageDecoder);
        require(!plain.hasGainmap(), "Expected an ordinary SDR reference");
        require(hdr.hasGainmap(), "Missing gain map");
        sameSize(plain, hdr);
        int width = hdr.getWidth(), height = hdr.getHeight();
        int[] row = new int[width], reference = new int[width];
        for (int y = 0; y < height; y++) {
            plain.getPixels(reference, 0, width, 0, y, width, 1);
            hdr.getPixels(row, 0, width, 0, y, width, 1);
            require(Arrays.equals(row, reference), "SDR pixels differ at row " + y);
        }
        plain.recycle();

        Gainmap map = hdr.getGainmap();
        float limit = Float.parseFloat(args[3]);
        check("minimum gain", 1, map.getRatioMin());
        check("maximum gain", limit, map.getRatioMax());
        check("gamma", 1, map.getGamma());
        check("SDR offset", 0, map.getEpsilonSdr());
        check("HDR offset", 0, map.getEpsilonHdr());
        check("transition", 1, map.getMinDisplayRatioForHdrTransition());
        check("full HDR", limit, map.getDisplayRatioForFullHdr());

        // Android can store monochrome samples in alpha. The RGB variant
        // must repeat the same code across all three channels.
        Bitmap codes = map.getGainmapContents();
        Bitmap extracted = read(args[2], imageDecoder);
        sameSize(codes, extracted);
        int w = codes.getWidth(), h = codes.getHeight();
        int shift = codes.getConfig() == Bitmap.Config.ALPHA_8 ? 24 : 0;
        int min = 255, max = 0;
        for (int y = 0; y < h; y++) {
            codes.getPixels(row, 0, w, 0, y, w, 1);
            extracted.getPixels(reference, 0, w, 0, y, w, 1);
            for (int x = 0; x < w; x++) {
                int code = (row[x] >>> shift) & 255;
                if (shift == 0 && (row[x] & 0xffffff) != code * 0x010101) {
                    throw new AssertionError("Unequal gain channels at " + x + "," + y);
                }
                if ((reference[x] & 0xffffff) != code * 0x010101) {
                    throw new AssertionError("Gain sample differs at " + x + "," + y
                            + " (" + codes.getConfig() + "): expected " + (reference[x] & 255)
                            + ", got " + code);
                }
                min = Math.min(min, code);
                max = Math.max(max, code);
            }
        }
        System.out.println((imageDecoder ? "ImageDecoder" : "BitmapFactory")
                + " API " + Build.VERSION.SDK_INT + " " + width + "x" + height
                + " SDR unchanged, gain " + w + "x" + h + " " + codes.getConfig()
                + " " + min + ".." + max + ", full HDR " + map.getDisplayRatioForFullHdr());
        extracted.recycle();
        hdr.recycle();
    }

    public static void main(String[] args) {
        try {
            boolean softwareOnly = args.length == 5 && args[4].equals("--software-only");
            require(args.length == 4 || softwareOnly,
                    "Usage: CheckUltraHdr plain.jpg hdr.jpg gain.jpg headroom [--software-only]");
            // Check the decoded pixels even if the default allocator later drops the map.
            verify(args, false);
            verify(args, true);
            if (softwareOnly) {
                System.out.println("Skipped default ImageDecoder (--software-only)");
                return;
            }
            Bitmap image = ImageDecoder.decodeBitmap(ImageDecoder.createSource(new File(args[1])));
            require(image.hasGainmap(), "Missing gain map in default ImageDecoder " + image.getConfig());
            check("full HDR", Float.parseFloat(args[3]), image.getGainmap().getDisplayRatioForFullHdr());
            System.out.println("Default ImageDecoder " + image.getConfig() + " with gain map");
            image.recycle();
        } catch (Exception | AssertionError error) {
            error.printStackTrace(System.err);
            System.exit(1);
        }
    }
}
