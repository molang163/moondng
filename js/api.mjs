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

const nativeLittleEndian = new Uint8Array(Uint16Array.of(1).buffer)[0] === 1;

// Both the raw copy and the developed raster own their bytes. A 12 MP RGB16
// result can reuse its 72 MB allocation instead of copying every channel.
function words(bytes, littleEndian) {
  const values = new Uint16Array(bytes.buffer, bytes.byteOffset, bytes.byteLength / 2);
  if (littleEndian !== nativeLittleEndian) {
    for (let i = 0; i < values.length; i++) values[i] = (values[i] >>> 8) | (values[i] << 8);
  }
  return values;
}

function image({ width, height, bits, pixels }) {
  const count = width * height;
  if (bits === 16) {
    // MoonBit's RGB16 raster is in PNG/PPM (big-endian) order.
    const codes = words(pixels, false);
    return {
      width, height, bits, pixels: codes,
      png() {
        if (!codes.length) invalid("the pixel buffer was transferred");
        // Swap a copy for the encoder, leaving the caller's native words intact.
        const data = nativeLittleEndian ? pixels.slice() : pixels;
        if (nativeLittleEndian) words(data, false);
        return engine.png(width, height, bits, data);
      },
    };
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
  if (!(bytes instanceof ArrayBuffer || bytes instanceof Uint8Array))
    invalid("expected a Uint8Array or ArrayBuffer");
  if (bytes.byteLength === 0) throw new DngError("invalid", "empty or transferred DNG");
  if (bytes instanceof ArrayBuffer) bytes = new Uint8Array(bytes);
  if (bytes.byteLength > 0x7fffffff) throw new DngError("unsupported", "DNG exceeds 2 GiB");
  // Snapshot even a Buffer subarray. Editing or transferring the input later
  // must not change which bytes the lazy decoder sees.
  const file = checked(engine.load(new Uint8Array(bytes)));
  return {
    info: file.info,
    preview: () => checked(file.preview()),
    raw() {
      const raw = checked(file.raw());
      if (raw.pixels instanceof Uint8Array) raw.pixels = words(raw.pixels, true);
      return raw;
    },
    develop(options = {}) {
      if (!options || typeof options !== "object" || Array.isArray(options))
        invalid("expected a develop options object");
      if (options.recipe !== undefined) {
        if (typeof options.recipe !== "string") invalid("recipe must be a JSON string");
        if (Object.keys(options).some(key => key !== "recipe" && options[key] !== undefined))
          invalid("recipe cannot be combined with other options");
        return image(checked(file.replay(options.recipe)));
      }
      for (const [key, value] of Object.entries(options)) {
        if (key === "recipe") continue;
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
