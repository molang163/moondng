// SPDX-License-Identifier: Apache-2.0
// Moves blocks of memory between the page and the MoonBit engine.
let api;

function failure({error, errorCode}) {
  return Object.assign(new Error(error), {errorCode});
}
function put(bytes) {
  if (!api.reserve(bytes.byteLength)) throw failure({error: "out of memory", errorCode: "memory"});
  new Uint8Array(api.memory.buffer, api.address() >>> 0, bytes.byteLength).set(bytes);
  return bytes.byteLength;
}
// A file range or a transferred tile belongs to this worker. Once copied,
// release its backing store instead of keeping up to a full RAW until GC.
function putBuffer(buffer) {
  const length = put(new Uint8Array(buffer));
  buffer.transfer?.(0);
  return length;
}
const putText = text => put(new TextEncoder().encode(text));
function take(length, offset = 0) {
  return copy((api.address() >>> 0) + offset, length);
}
function copy(start, length) {
  try {
    return api.memory.buffer.slice(start, start + length);
  } catch (error) {
    // Only classify a range error from this allocation, not unrelated
    // programming errors such as an invalid index elsewhere in the worker.
    if (error instanceof RangeError) error.errorCode = "memory";
    throw error;
  }
}
const takeText = length => new TextDecoder().decode(new Uint8Array(api.memory.buffer, api.address() >>> 0, length));
const need = value => { if (!value) throw new Error("the engine gave no result"); return value };
const checked = value => {
  if (value < 0) throw failure(JSON.parse(takeText(-Number(value))));
  return need(value);
};

// A strip can also carry gain samples. Only lengths cross the Wasm ABI.
function outputParts(size) {
  if (size <= 0n) checked(Number(size));
  const length = Number(size & 0xffffffffn) - 1, extra = Number(size >> 32n);
  const buffer = take(length);
  return extra ? {buffer, gain: take(extra, length)} : {buffer};
}

// Requests are serialized below. Only one file range can be outstanding.
let receiveBytes;
function read(file, start, end) {
  if (!file.proxy) return file.slice(start, end).arrayBuffer();
  return new Promise((resolve, reject) => {
    receiveBytes = ({error, bytes}) => error ? reject(new Error(error)) : resolve(bytes);
    postMessage({kind: "read", id: file.proxy, start, end});
  });
}

async function load(file) {
  if (file.size > 0x7fffffff) throw new Error("DNG exceeds the 2 GiB input limit");
  const part = 1 << 22;
  // file() may grow memory. Only the linear engine can hand out a direct
  // view of the file. Wasm GC arrays are filled through the staging area.
  const address = api.file(file.size) >>> 0;
  const target = address ? new Uint8Array(api.memory.buffer, address, file.size) : null;
  try {
    for (let at = 0; at < file.size; at += part) {
      const bytes = await read(file, at, at + part);
      if (target) {
        target.set(new Uint8Array(bytes), at);
        bytes.transfer?.(0);
      } else {
        api.file_part(at, putBuffer(bytes));
      }
    }
  } catch (error) {
    api.file(0);
    throw error;
  }
}

function picture(size) {
  const note = takeText(size), {at, length, error, errorCode} = JSON.parse(note);
  return {note, error, errorCode, buffer: length ? take(length, at) : null};
}

// The first worker receives the file only with peek. Share the result of
// loading it so open never tries to parse a partial file after a read error.
let previewLoad, cameraCached = false;
const actions = {
  async start({module}) {
    // Bytes yield a module and an instance. A compiled module yields just the instance.
    const result = await WebAssembly.instantiate(module, {
      studio: {progress(id, percent) { postMessage({id, kind: "progress", percent}); }},
    });
    api = (result.instance ?? result).exports;
    return {};
  },
  // Description and embedded preview. The file stays loaded for `open`.
  async peek({file, edge}) {
    previewLoad = load(file);
    await previewLoad;
    try {
      const preview = picture(api.peek(edge));
      if (!preview.error) preview.recipe = takeText(api.read_recipe());
      return preview;
    } finally {
      if (edge === 0) api.file(0);
    }
  },
  async thumbnail({file, edge}) {
    if (file) await load(file);
    return picture(api.thumbnail(edge));
  },
  async open({file, pixels, workers, extra = 0, replica = false}) {
    const start = performance.now();
    await (file ? load(file) : previewLoad);
    const info = takeText(need(api.open(pixels || replica, replica ? 1 : workers, extra, !file && pixels)));
    const {error, errorCode, camera_cached} = JSON.parse(info);
    cameraCached = camera_cached;
    return {info, error, errorCode, blocks: api.block_count(), time: performance.now() - start};
  },
  async convert({id, file, edits, lossy, remove_edits, sampling}) {
    await load(file);
    const size = edits ? putText(JSON.stringify(edits)) : 0;
    const {width, height, touch} = sampling;
    const result = api.convert(id, size, lossy, remove_edits, width, height, touch);
    if (result <= 0n) checked(Number(result));
    const flags = result >> 32n;
    const outcome = flags & 3n;
    return {buffer: take(Number(result & 0xffffffffn)), kept: outcome === 1n,
      fallback: outcome === 2n, lossy_unavailable: outcome === 3n, preview_rebuilt: !!(flags & 4n)};
  },
  async burstAdd({file}) {
    await load(file);
    checked(api.burst_add());
    return {};
  },
  burstAlign() {
    return JSON.parse(takeText(checked(api.burst_align())));
  },
  burstRows({y}) {
    return {y: checked(api.burst_rows(y))};
  },
  async burstFinish({file}) {
    await load(file);
    const size = api.burst_finish();
    if (size <= 0n) checked(Number(size));
    const note = JSON.stringify({used: Number(size >> 32n)});
    return {buffer: take(Number(size & 0xffffffffn)), note};
  },
  async decode({file, index, keep, send}) {
    const start = api.block_offset(index), end = start + api.block_length(index);
    const bytes = await read(file, start, end);
    const length = checked(api.decode_block(index, putBuffer(bytes), keep, send));
    return send ? {buffer: take(length)} : {};
  },
  assemble({index, buffer}) {
    checked(api.put_block(index, putBuffer(buffer)));
    return {};
  },
  // Cuts one rectangle of the photograph into `parts`, given like `x`, `y`,
  // `width` and `height` in photograph pixels.
  tile({x, y, width, height, step, ahd, parts, buffer: spare, overview = false, ultraHdr = false, cameraStep = 0}) {
    const start = performance.now();
    const up = n => Math.ceil(n / step);
    function cut(linear) {
      checked(api.tile(x, y, width, height, step, ahd, linear, cameraStep));
      const list = parts.map(p => {
        if (api.tile_address && p.x === x && p.y === y) {
          const width = up(p.width), height = up(p.height);
          const at = api.tile_address(width, height) >>> 0;
          if (at) {
            // Reuse the helper's transfer buffer for equal-sized JPEG strips.
            const length = width * height * 12;
            if (spare?.byteLength === length) {
              const buffer = spare;
              spare = null;
              new Uint8Array(buffer).set(new Uint8Array(api.memory.buffer, at, length));
              return {x, y, step, width, height, buffer};
            }
            const buffer = copy(at, length);
            return {x, y, step, width, height, buffer};
          }
        }
        const size = checked(api.tile_part((p.x - x) / step, (p.y - y) / step, up(p.width), up(p.height)));
        const width = Number(size >> 32n), height = Number(size & 0xffffffffn);
        return {x: p.x, y: p.y, step, width, height, buffer: take(width * height * 12)};
      });
      if (cameraStep && !overview) {
        const w = Math.ceil(width / cameraStep), h = Math.ceil(height / cameraStep);
        need(api.tile_part(0, 0, w, h, true));
        list[0].camera = {x, y, step: cameraStep, width: w, height: h, buffer: take(w * h * 12)};
      }
      api.tile_end(overview && !linear);
      return list;
    }
    const list = cut(false);
    if (ultraHdr) cut(true).forEach((part, i) => { list[i].linear = part.buffer; });
    return {parts: list, time: performance.now() - start};
  },
  flat() {
    return {buffer: take(api.flat_parts())};
  },
  noise({buffer}) {
    api.noise(putBuffer(buffer));
    return {};
  },
  scene({slot, width, height, x, y, step, buffer, linear, recycle}) {
    if (buffer.byteLength !== width * height * 12) throw Error("invalid scene tile");
    if (linear && (slot !== 1 || linear.byteLength !== width * height * 12))
      throw Error("invalid linear tile for Ultra HDR");
    function write(index, bytes) {
      if (api.scene_address) {
        const at = api.scene_address(index, width, height, x, y, step) >>> 0;
        new Uint8Array(api.memory.buffer, at, bytes.byteLength).set(new Uint8Array(bytes));
        if (!recycle) bytes.transfer?.(0);
      } else {
        putBuffer(bytes);
        api.scene(index, width, height, x, y, step);
      }
    }
    write(slot, buffer);
    if (linear) write(2, linear);
    return recycle && api.scene_address ? {buffer} : {};
  },
  render({request, histogram, warm}) {
    const start = performance.now();
    const size = checked(api.render_rgba(putText(request)));
    if (warm) return {};
    return {buffer: take(size), histogram: histogram ? take(4096, size) : null, time: performance.now() - start};
  },
  neutral({x, y}) {
    return {white: takeText(need(api.neutral(x, y)))};
  },
  suggest({request}) {
    return {edits: takeText(checked(api.suggest(putText(request))))};
  },
  async cameraLook({file}) {
    if (!cameraCached) await load(file);
    return {edits: takeText(api.camera_look())};
  },
  output({request}) {
    return {buffer: take(checked(api.output_start(putText(request))) - 1)};
  },
  strip({request, index}) {
    return outputParts(api.output_strip(putText(request), index));
  },
  finish({scanSize, buffer}) {
    const parts = outputParts(api.output_finish(putBuffer(buffer), scanSize));
    // The page appends this part to the Blob even for a plain JPEG.
    parts.gain ??= new ArrayBuffer(0);
    return parts;
  },
  samples({first, count}) {
    return {buffer: take(checked(api.sample_range(first, count)))};
  },
  details() {
    return {info: takeText(need(api.details()))};
  },
  async verify({file}) {
    await load(file);
    return {checks: takeText(checked(api.verify_digests()))};
  },
  async attachment({file, index}) {
    await load(file);
    return {buffer: take(checked(api.read_attachment(index)))};
  },
  async auxiliary({file, index, align}) {
    await load(file);
    return {buffer: take(checked(api.auxiliary(index, align)))};
  },
  async inspectOpen({file, index}) {
    if (file) await load(file);
    return {info: takeText(need(api.inspect_open(index)))};
  },
  inspectRender({request}) {
    const start = performance.now();
    const info = JSON.parse(takeText(need(api.inspect_render(putText(request)))));
    if (info.error) throw failure(info);
    const buffer = take(need(api.inspect_pixels()));
    const alpha = info.hasAlpha ? take(need(api.inspect_alpha())) : null;
    return {...info, buffer, alpha, time: performance.now() - start};
  },
  inspectProbe({x, y, stage, lens, sample}) {
    return {info: takeText(need(api.inspect_probe(x, y, stage, lens, sample)))};
  },
  inspectSave({raw}) {
    return {buffer: take(need(api.inspect_save(raw)))};
  },
  inspectClose() {
    api.inspect_close();
    return {};
  },
};

let queue = Promise.resolve();
onmessage = ({data}) => {
  if (data.kind === "bytes") {
    receiveBytes(data);
    receiveBytes = undefined;
    return;
  }
  queue = queue.then(async () => {
    try {
      const reply = await actions[data.kind](data);
      const buffers = [reply.buffer, reply.gain, reply.histogram, reply.alpha];
      for (const part of reply.parts ?? []) buffers.push(part.buffer, part.linear, part.camera?.buffer);
      postMessage({kind: data.kind, id: data.id, ...reply}, buffers.filter(Boolean));
    } catch (e) {
      const trap = typeof WebAssembly !== "undefined" && e instanceof WebAssembly.RuntimeError;
      postMessage({kind: data.kind, id: data.id, error: String(e?.message ?? e), errorCode: trap ? "trap" : e?.errorCode});
    }
  });
};
