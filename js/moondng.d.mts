// SPDX-License-Identifier: Apache-2.0

/** A malformed DNG, unsupported DNG feature, or invalid caller setting. */
export class DngError extends Error {
  readonly code: "invalid" | "unsupported" | "invalid_option";
  constructor(code: DngError["code"], message: string);
}

/** Read the header now. The first raw() or develop() decodes the sensor.
 * Calls are synchronous. Use a Worker for large files. */
export function open(bytes: Uint8Array | ArrayBuffer): Dng;

export interface Dng {
  readonly info: Info;
  /** Largest primary rendered preview, then a reduced RAW, or null if absent. */
  preview(): Preview | null;
  /** A fresh copy of the stored samples, without crop, rotation or correction. */
  raw(): Raw;
  /** Render interleaved sRGB. Each call starts from the same decoded samples. */
  develop(options?: Options): Image;
}

/** Default developed size, including crop, pixel aspect ratio and orientation.
 * Missing capture fields are omitted. */
export type Info = Readonly<{
  make: string;
  model: string;
  /** DNG version, for example "1.4.0.0". */
  version: string;
  width: number;
  height: number;
  iso?: number;
  /** Shutter time in seconds. */
  exposureTime?: number;
  fNumber?: number;
  /** Actual focal length in millimeters. */
  focalLength?: number;
  /** Original Exif date and time, falling back to TIFF DateTime as stored. */
  dateTime?: string;
}>;

/** Standalone JPEG bytes preserve their own metadata and encoded dimensions.
 * Other previews are developed to an oriented PNG. */
export type Preview = {
  type: "image/jpeg" | "image/png";
  width: number;
  height: number;
  bytes: Uint8Array<ArrayBuffer>;
};

/** Stored raster. Element (x, y, channel) is at (y * width + x) * channels + channel. */
export type Raw = {
  width: number;
  height: number;
  /** Samples at each site, usually one for a color filter array. */
  channels: number;
  /** Original BitsPerSample, independent of the typed array element size. */
  bits: number;
  /** TIFF orientation (1 through 8), not yet applied. */
  orientation: number;
  /** Filter rows at the DNG mosaic origin, e.g. ["RG","GB"], or null for LinearRaw.
   * Letters R G B C M Y W denote the color filters. */
  cfa: string[] | null;
  /** Repeating black levels in row-column-sample order, without row/column deltas.
   * Both black and white are in the domain after any DNG linearization table. */
  black: number[];
  /** One white level per sample channel. */
  white: number[];
  pixels: Uint16Array | Uint32Array | Float32Array;
};

export interface Options {
  /** Studio "Save settings" JSON. Use alone. Applies the saved size, bit depth,
   * crop and edits. Returns the RGB pixels before lossy compression. */
  recipe?: string;
  /** Exposure compensation in stops (-16 to 16). Default 0. */
  exposure?: number;
  /** White balance in kelvins (1667 to 15000). Default as shot. */
  temperature?: number;
  /** White balance tint (-150 to 150). Default 0. */
  tint?: number;
  /** 0 for gray, 1 for unchanged (default), up to 2. */
  saturation?: number;
  /** Positive integer limit for the long side. Reduces the scene in integer
   * steps before display rendering and never enlarges a photo. */
  maxSize?: number;
  /** Bits per RGB channel. Default 8. */
  bits?: 8 | 16;
}

/** Top-to-bottom sRGB rows without padding or alpha. */
export type Image = {
  width: number;
  height: number;
  /** Encode the current RGB pixels as a truecolor PNG at the same depth. */
  png(): Uint8Array<ArrayBuffer>;
} & ({
  bits: 8;
  pixels: Uint8Array<ArrayBuffer>;
  /** Copy RGB with opaque alpha for new ImageData(image.rgba(), image.width). */
  rgba(): Uint8ClampedArray<ArrayBuffer>;
} | {
  bits: 16;
  pixels: Uint16Array<ArrayBuffer>;
});
