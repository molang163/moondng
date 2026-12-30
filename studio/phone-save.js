// SPDX-License-Identifier: Apache-2.0
// A hint for instructions only. An unknown host may also ignore downloads.
function embeddedBrowserHint(ua = navigator.userAgent) {
  if (/\bMicroMessenger\//i.test(ua)) return "wechat";
  if (/\bAndroid\b.*;\s*wv\b/i.test(ua)) return "android-webview";
  return "";
}

// Call on demand for a single finished export, outside the gesture area.
// Keep the file available for the native image menu until the view closes.
function createSaveImage(file) {
  if (!(file instanceof File) || !file.size ||
      (file.type !== "image/jpeg" && file.type !== "image/png")) return null;
  const image = new Image();
  image.alt = file.name;
  let url = URL.createObjectURL(file);
  function close() {
    if (!url) return;
    image.remove();
    image.removeAttribute("src");
    URL.revokeObjectURL(url);
    url = null;
  }
  image.addEventListener("error", close, {once: true});
  image.src = url;
  return {image, close};
}
