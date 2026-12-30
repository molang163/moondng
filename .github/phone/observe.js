// SPDX-License-Identifier: Apache-2.0
// Observe the actual File before the app clears the input, and the JPEG it
// hands to the browser. Do not change the picker's accept list or save files.
(() => {
  const probe = window.phoneProbe = {};
  const hex = a => Array.from(a, x => x.toString(16).padStart(2, "0")).join("");
  async function record(key, file) {
    try {
      const bytes = await file.arrayBuffer();
      const digest = await crypto.subtle.digest("SHA-256", bytes);
      probe[key] = {name: file.name, size: file.size, type: file.type,
        header: hex(new Uint8Array(bytes, 0, Math.min(16, bytes.byteLength))),
        sha256: hex(new Uint8Array(digest))};
      if (key === "output") probe.share = navigator.canShare?.({files: [file]}) ?? false;
    } catch (error) {
      probe.error = String(error);
    }
  }
  document.addEventListener("change", event => {
    if (event.target.id === "file" && event.target.files.length)
      record("input", event.target.files[0]);
  }, true);
  const create = URL.createObjectURL;
  URL.createObjectURL = file => {
    const url = create.call(URL, file);
    if (file instanceof File && file.name.toLowerCase().endsWith(".jpg"))
      record("output", file);
    return url;
  };
})();
