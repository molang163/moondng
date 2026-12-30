// SPDX-License-Identifier: Apache-2.0
// Linux benchmark only. Neither library is linked into either MoonBit module.
#define _POSIX_C_SOURCE 200809L
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include <jpeglib.h>
#include <jxl/decode.h>
#include <jxl/encode.h>

#define CHECK(expr) do { if (!(expr)) { fprintf(stderr, "%s failed\n", #expr); exit(1); } } while (0)
#define JXL(expr) CHECK((expr) == JXL_ENC_SUCCESS)

enum { W = 2048, H = 1536 };

static uint16_t sample(int i, int channels) {
    int x = i / channels % W, y = i / channels / W;
    int v = x * 29 + y * 17 + i % channels * 257;
    return v ^ (((x * 151 + y * 731) ^ (x * y * 11)) & 255);
}

static double now_us(void) {
    struct timespec t;
    CHECK(clock_gettime(CLOCK_MONOTONIC, &t) == 0);
    return t.tv_sec * 1e6 + t.tv_nsec / 1e3;
}

static void report(double start) {
    printf("%.3f\n", now_us() - start);
    FILE *f = fopen("/proc/self/status", "r");
    char line[256];
    CHECK(f);
    while (fgets(line, sizeof(line), f))
        if (strncmp(line, "VmHWM:", 6) == 0) {
            fputs(line, stdout);
            fclose(f);
            return;
        }
    exit(1);
}

static size_t encode_jpeg(uint16_t *pixels, int channels, uint8_t **out) {
    struct jpeg_compress_struct c;
    struct jpeg_error_mgr err;
    unsigned long size = 0;
    c.err = jpeg_std_error(&err);
    jpeg_create_compress(&c);
    jpeg_mem_dest(&c, out, &size);
    c.image_width = W;
    c.image_height = H;
    c.input_components = channels;
    c.in_color_space = JCS_UNKNOWN;
    jpeg_set_defaults(&c);
    c.data_precision = 16;
    jpeg_enable_lossless(&c, 1, 0);
    jpeg_start_compress(&c, TRUE);
    while (c.next_scanline < H) {
        J16SAMPROW row = pixels + c.next_scanline * W * channels;
        CHECK(jpeg16_write_scanlines(&c, &row, 1) == 1);
    }
    jpeg_finish_compress(&c);
    jpeg_destroy_compress(&c);
    return size;
}

static void decode_jpeg(const uint8_t *data, size_t size, int channels, uint16_t *pixels) {
    struct jpeg_decompress_struct c;
    struct jpeg_error_mgr err;
    c.err = jpeg_std_error(&err);
    jpeg_create_decompress(&c);
    jpeg_mem_src(&c, data, size);
    CHECK(jpeg_read_header(&c, TRUE) == JPEG_HEADER_OK);
    c.out_color_space = c.jpeg_color_space = JCS_UNKNOWN;
    CHECK(jpeg_start_decompress(&c));
    CHECK(c.output_width == W && c.output_height == H &&
          c.output_components == channels && c.data_precision == 16);
    while (c.output_scanline < H) {
        J16SAMPROW row = pixels + c.output_scanline * W * channels;
        CHECK(jpeg16_read_scanlines(&c, &row, 1) == 1);
    }
    CHECK(jpeg_finish_decompress(&c));
    jpeg_destroy_decompress(&c);
}

static void decode_jxl(const uint8_t *data, size_t size, int channels, uint16_t *pixels) {
    JxlDecoder *dec = JxlDecoderCreate(NULL);
    CHECK(dec);
    CHECK(JxlDecoderSubscribeEvents(dec, JXL_DEC_BASIC_INFO | JXL_DEC_FULL_IMAGE) == JXL_DEC_SUCCESS);
    CHECK(JxlDecoderSetInput(dec, data, size) == JXL_DEC_SUCCESS);
    JxlDecoderCloseInput(dec);
    CHECK(JxlDecoderProcessInput(dec) == JXL_DEC_BASIC_INFO);
    JxlBasicInfo info;
    CHECK(JxlDecoderGetBasicInfo(dec, &info) == JXL_DEC_SUCCESS);
    CHECK(info.xsize == W && info.ysize == H && info.num_color_channels == (uint32_t)channels &&
          info.bits_per_sample == 16 && !info.exponent_bits_per_sample && !info.num_extra_channels);
    CHECK(JxlDecoderProcessInput(dec) == JXL_DEC_NEED_IMAGE_OUT_BUFFER);
    JxlPixelFormat format = {channels, JXL_TYPE_UINT16, JXL_NATIVE_ENDIAN, 0};
    CHECK(JxlDecoderSetImageOutBuffer(dec, &format, pixels,
                                      W * H * channels * sizeof(*pixels)) == JXL_DEC_SUCCESS);
    CHECK(JxlDecoderProcessInput(dec) == JXL_DEC_FULL_IMAGE);
    CHECK(JxlDecoderProcessInput(dec) == JXL_DEC_SUCCESS);
    JxlDecoderDestroy(dec);
}

static void decode(const char *path, int channels, int is_jxl) {
    FILE *f = fopen(path, "rb");
    CHECK(f && fseek(f, 0, SEEK_END) == 0);
    long size = ftell(f);
    CHECK(size > 0 && fseek(f, 0, SEEK_SET) == 0);
    uint8_t *data = malloc(size);
    CHECK(data && fread(data, size, 1, f) == 1);
    fclose(f);
    double start = now_us();
    uint16_t *pixels = malloc(W * H * channels * sizeof(*pixels));
    CHECK(pixels);
    if (is_jxl) decode_jxl(data, size, channels, pixels);
    else decode_jpeg(data, size, channels, pixels);
    report(start);
    for (int i = 0; i < W * H * channels; i++) CHECK(pixels[i] == sample(i, channels));
    free(pixels);
    free(data);
}

static size_t encode_jxl(uint16_t *pixels, int channels, int effort, uint8_t **out) {
    JxlEncoder *enc = JxlEncoderCreate(NULL);
    CHECK(enc);
    JxlBasicInfo info;
    JxlEncoderInitBasicInfo(&info);
    info.xsize = W;
    info.ysize = H;
    info.bits_per_sample = 16;
    info.num_color_channels = channels;
    info.uses_original_profile = JXL_TRUE;
    JXL(JxlEncoderSetBasicInfo(enc, &info));
    JxlColorEncoding color;
    JxlColorEncodingSetToSRGB(&color, channels == 1);
    JXL(JxlEncoderSetColorEncoding(enc, &color));
    JxlEncoderFrameSettings *settings = JxlEncoderFrameSettingsCreate(enc, NULL);
    CHECK(settings);
    JXL(JxlEncoderSetFrameLossless(settings, JXL_TRUE));
    JXL(JxlEncoderFrameSettingsSetOption(settings, JXL_ENC_FRAME_SETTING_EFFORT, effort));
    JxlPixelFormat format = {channels, JXL_TYPE_UINT16, JXL_NATIVE_ENDIAN, 0};
    size_t raw_size = W * H * channels * sizeof(*pixels);
    JXL(JxlEncoderAddImageFrame(settings, &format, pixels, raw_size));
    JxlEncoderCloseInput(enc);
    // The fixed test images fit in their uncompressed byte count.
    size_t left = raw_size;
    uint8_t *next = *out = malloc(left);
    CHECK(next);
    JXL(JxlEncoderProcessOutput(enc, &next, &left));
    JxlEncoderDestroy(enc);
    return raw_size - left;
}

int main(int argc, char **argv) {
    CHECK(argc == 4);
    int channels = atoi(argv[2]);
    CHECK(channels == 1 || channels == 3);
    if (!strcmp(argv[1], "decode") || !strcmp(argv[1], "read-jxl")) {
        decode(argv[3], channels, !strcmp(argv[1], "read-jxl"));
        return 0;
    }
    uint16_t *pixels = malloc(W * H * channels * sizeof(*pixels));
    CHECK(pixels);
    for (int i = 0; i < W * H * channels; i++) pixels[i] = sample(i, channels);
    uint8_t *out = NULL;
    size_t len;
    double start = now_us();
    if (!strcmp(argv[1], "encode")) len = encode_jpeg(pixels, channels, &out);
    else if (!strcmp(argv[1], "jxl3")) len = encode_jxl(pixels, channels, 3, &out);
    else if (!strcmp(argv[1], "jxl7")) len = encode_jxl(pixels, channels, 7, &out);
    else return 2;
    report(start);
    FILE *f = fopen(argv[3], "wbx");
    CHECK(f && fwrite(out, len, 1, f) == 1 && fclose(f) == 0);
    free(out);
    free(pixels);
    return 0;
}
