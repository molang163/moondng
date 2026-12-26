// SPDX-License-Identifier: Apache-2.0
// Moves blocks of memory between the page and the MoonBit engine. The page
// gives the first message the compiled module, so each worker starts fast.
let api;

function put(bytes) {
  if (!api.reserve(bytes.byteLength)) throw new Error("out of memory");
  new Uint8Array(api.memory.buffer).set(bytes);
  return bytes.byteLength;
}
const putText = text => put(new TextEncoder().encode(text));
const take = (length, offset = 0) => api.memory.buffer.slice(offset, offset + length);
const takeText = length => new TextDecoder().decode(new Uint8Array(api.memory.buffer, 0, length));
const need = value => { if (!value) throw new Error("the engine gave no result"); return value };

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
  const part = 1 << 22;
  api.file(file.size);
  for (let at = 0; at < file.size; at += part) {
    api.file_part(at, put(new Uint8Array(await read(file, at, at + part))));
  }
}

const actions = {
  async start({module}) {
    api = (await WebAssembly.instantiate(module, {})).exports;
    return {};
  },
  // Description and embedded preview. The file stays loaded for `open`.
  async peek({file, edge}) {
    await load(file);
    const note = takeText(api.peek(edge)), {at, length} = JSON.parse(note);
    return {note, buffer: length ? take(length, at) : null};
  },
  async open({file, pixels}) {
    const start = performance.now();
    if (file) await load(file);
    return {info: takeText(api.open(pixels)), time: performance.now() - start};
  },
  // Cuts one rectangle of the photograph into `parts`, given like `x`, `y`,
  // `width` and `height` in photograph pixels.
  tile({x, y, width, height, step, ahd, parts}) {
    const start = performance.now();
    need(api.tile(x, y, width, height, step, ahd));
    const up = n => Math.ceil(n / step);
    const list = parts.map(p => {
      const size = need(api.tile_part((p.x - x) / step, (p.y - y) / step, up(p.width), up(p.height)));
      const width = size >>> 16, height = size & 65535;
      return {x: p.x, y: p.y, step, width, height, buffer: take(width * height * 12)};
    });
    api.tile_end();
    return {parts: list, time: performance.now() - start};
  },
  flat() {
    return {buffer: take(api.flat_parts())};
  },
  noise({buffer}) {
    api.noise(put(new Uint8Array(buffer)));
    return {};
  },
  scene({slot, width, height, x, y, step, buffer}) {
    put(new Uint8Array(buffer));
    api.scene(slot, width, height, x, y, step);
    return {};
  },
  render({request, histogram}) {
    const start = performance.now();
    const size = need(api.render(putText(request)));
    return {buffer: take(size), histogram: histogram ? take(4096, size) : null, time: performance.now() - start};
  },
  neutral({x, y}) {
    return {white: takeText(need(api.neutral(x, y)))};
  },
  suggest({request}) {
    return {edits: takeText(need(api.suggest(putText(request))))};
  },
  jpeg({request}) {
    return {buffer: take(need(api.jpeg_start(putText(request))))};
  },
  strip({request, index}) {
    return {index, buffer: take(need(api.jpeg_strip(putText(request), index)))};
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
      const buffers = [reply.buffer, reply.histogram, ...(reply.parts ?? []).map(p => p.buffer)];
      postMessage({kind: data.kind, id: data.id, ...reply}, buffers.filter(Boolean));
    } catch (e) {
      postMessage({kind: data.kind, id: data.id, error: String(e?.message ?? e)});
    }
  });
};
