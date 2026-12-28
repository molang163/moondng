// SPDX-License-Identifier: Apache-2.0
import { open, DngError, type Options } from "../_build/js-api/moondng.mjs";

function read(bytes: ArrayBuffer | Uint8Array, options: Options) {
  const file = open(bytes);
  const preview = file.preview();
  if (preview) new Blob([preview.bytes], { type: preview.type });
  const raw: Uint16Array | Uint32Array | Float32Array = file.raw().pixels;
  if (options.recipe) file.develop({ recipe: options.recipe });
  const image = file.develop(options);
  new Blob([image.png()], { type: "image/png" });
  if (image.bits === 8) return new ImageData(image.rgba(), image.width);
  const rgb: Uint16Array = image.pixels;
  // @ts-expect-error RGBA is only available on 8-bit images.
  image.rgba();
  // @ts-expect-error Header metadata is read-only.
  file.info.width = 1;
  // @ts-expect-error Unsupported output depth.
  file.develop({ bits: 12 });
  return { raw, rgb };
}
try {
  read(new ArrayBuffer(0), { exposure: 1, maxSize: 1024 });
} catch (error) {
  if (error instanceof DngError && error.code === "unsupported") console.log(error.message);
}
