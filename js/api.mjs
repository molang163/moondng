// SPDX-License-Identifier: Apache-2.0
// build.mjs places the MoonBit engine in the same module.

class DngError extends Error {
  constructor(code, message) {
    super(message);
    this.name = "DngError";
    this.code = code;
  }
}

function checked(value) {
  if (value?.code) throw new DngError(value.code, value.message);
  return value;
}

function invalid(message) {
  throw new DngError("invalid_option", message);
}

function image({ width, height, bits, pixels }) {
  const count = width * height;
  if (bits === 16) {
    // MoonBit's RGB16 raster is in PNG/PPM (big-endian) order.
    const codes = new Uint16Array(count * 3);
    for (let i = 0; i < codes.length; i++)
      codes[i] = pixels[i * 2] * 256 + pixels[i * 2 + 1];
    return { width, height, bits, pixels: codes, png() {
      if (!codes.length) invalid("the pixel buffer was transferred");
      const data = new Uint8Array(codes.byteLength);
      for (let i = 0; i < codes.length; i++) {
        data[i * 2] = codes[i] >>> 8;
        data[i * 2 + 1] = codes[i];
      }
      return engine.png(width, height, bits, data);
    }};
  }
  return {
    width, height, bits, pixels,
    png() {
      if (!pixels.length) invalid("the pixel buffer was transferred");
      return engine.png(width, height, bits, pixels);
    },
    rgba() {
      if (!pixels.length) invalid("the pixel buffer was transferred");
      const out = new Uint8ClampedArray(count * 4);
      for (let i = 0, j = 0; i < pixels.length; i += 3, j += 4) {
        out[j] = pixels[i];
        out[j + 1] = pixels[i + 1];
        out[j + 2] = pixels[i + 2];
        out[j + 3] = 255;
      }
      return out;
    },
  };
}

const keys = ["exposure", "temperature", "tint", "saturation", "maxSize", "bits"];

function open(bytes) {
  if (bytes instanceof ArrayBuffer) bytes = new Uint8Array(bytes);
  if (!(bytes instanceof Uint8Array)) invalid("expected a Uint8Array or ArrayBuffer");
  if (bytes.byteLength > 0x7fffffff) throw new DngError("unsupported", "DNG exceeds 2 GiB");
  // Snapshot even a Buffer subarray. Editing or transferring the input later
  // must not change which bytes the lazy decoder sees.
  const file = checked(engine.load(new Uint8Array(bytes)));
  return {
    info: file.info,
    preview: () => checked(file.preview()),
    raw: () => checked(file.raw()),
    develop(options = {}) {
      if (!options || typeof options !== "object" || Array.isArray(options))
        invalid("expected a develop options object");
      for (const [key, value] of Object.entries(options)) {
        if (!keys.includes(key)) invalid("unknown option " + key);
        if (value !== undefined && !Number.isFinite(value)) invalid(key + " must be a finite number");
      }
      const { exposure = 0, temperature = NaN, tint = 0, saturation = 1,
              maxSize = 0x7fffffff, bits = 8 } = options;
      if (!Number.isInteger(maxSize) || maxSize <= 0 || maxSize > 0x7fffffff)
        invalid("maxSize must be a positive 32-bit integer");
      if (bits !== 8 && bits !== 16) invalid("bits must be 8 or 16");
      return image(checked(file.develop(exposure, temperature, tint, saturation, maxSize, bits)));
    },
  };
}
