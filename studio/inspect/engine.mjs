// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

// The compiler's GC objects stay opaque. Pack four bytes per call without
// assuming native endianness, alignment or a particular Wasm memory layout.
export function createEngine(api) {
  function input(bytes) {
    const data = api.allocate(bytes.length);
    // JS exports typed bytes. Wasm-GC keeps its arrays opaque.
    if (data instanceof Uint8Array) {
      data.set(bytes);
      return data;
    }
    const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.length);
    let i = 0;
    for (; i + 4 <= bytes.length; i += 4) api.put32(data, i, view.getInt32(i, true));
    if (i < bytes.length) {
      api.put32(data, i, bytes[i] | (bytes[i + 1] << 8) | (bytes[i + 2] << 16));
    }
    return data;
  }

  function output(data) {
    // Keep ownership on the host even when it transfers this buffer to a worker.
    if (data instanceof Uint8Array) return new Uint8Array(data);
    const length = api.length(data);
    const view = new DataView(new ArrayBuffer((length + 3) & ~3));
    for (let i = 0; i < length; i += 4) view.setInt32(i, api.get32(data, i), true);
    return new Uint8Array(view.buffer, 0, length);
  }

  function json(data) {
    const value = JSON.parse(new TextDecoder().decode(output(data)));
    if (value.error) throw Object.assign(new Error(value.error), {errorCode: value.errorCode});
    return value;
  }

  return {
    load(bytes) { return json(api.load(input(bytes))); },
    select(index) { return json(api.select_layer(index)); },
    render({stage = 3, exposure = 0, orientation = 0, tone = 0, algorithm = 0,
            temperature = 0, tint = 0, single = false, lens = true, brightness = 0,
            saturation = 1, bits = 8, previewEdge = 0, hueSat = true, highlights = false, profileGain = true,
            sample = 0, bestQuality = false, cameraProfile = -1, look = -1, icc = 0,
            align = false, mask = -1, background = 0} = {}) {
      const size = json(api.render(stage, exposure, orientation, tone, algorithm, temperature,
        tint, +single, +lens, brightness, saturation, bits, previewEdge, +hueSat, +highlights, +profileGain,
        sample, +bestQuality, cameraProfile, +look, icc, +align, mask, background));
      return {...size, pixels: output(api.pixels()), alpha: size.hasAlpha ? output(api.alpha()) : null};
    },
    draft({exposure = 0, tone = 0, temperature = 0, tint = 0, single = false,
           brightness = 0, saturation = 1, hueSat = true, profileGain = true, look = -1} = {}) {
      const size = json(api.draft(exposure, tone, temperature, tint, +single, brightness, saturation, +hueSat, +profileGain, +look));
      return {...size, pixels: output(api.draft_pixels())};
    },
    probe(x, y, {stage = -1, lens = -1, sample = -1} = {}) {
      return json(api.probe(x, y, stage, +lens, sample));
    },
    sampleWhite(x, y, single = false) { return json(api.sample_white(x, y, +single)); },
    verify() { return json(api.verify()); },
    attachment(index) {
      const data = output(api.attachment(index));
      if (!data.length) throw new Error("附件为空、损坏或未通过内嵌原件校验");
      return data;
    },
    raw() { return output(api.samples()); },
    png() { return output(api.png()); },
  };
}
