// SPDX-License-Identifier: Apache-2.0
// XCUITest does the tapping. Report only small measurements to loopback.
(() => {
  const $ = s => document.querySelector(s);
  const {search} = location;
  const seen = new Set();
  function send(step, values) {
    if (seen.has(step)) return;
    seen.add(step);
    fetch("/report" + search, {method: "POST", body: JSON.stringify({step, ...values})});
  }
  const probe = window.phoneProbe;
  const controller = () => navigator.serviceWorker?.controller?.scriptURL;
  let first;
  const timer = setInterval(() => {
    if (!seen.has("open") && $("html.started") && !$("#choose").disabled) {
      send("open", {ua: navigator.userAgent, controller: controller(), width: innerWidth});
      fetch("/network", {cache: "no-store"}).then(r => send("network", {online: r.ok}),
        () => send("network", {online: false}));
    }
    if (probe.error) send("error", {error: probe.error});
    if (probe.input) send("input", {file: probe.input, notice: $("#notice").textContent});
    const canvas = $("html.open:not(.waiting) #base");
    const slider = $('#adjust [role=slider][aria-label="Exposure"]');
    if (canvas?.clientWidth && slider && !$("#export").disabled && !seen.has("adjusted")) {
      const ev = Number(slider.getAttribute("aria-valuenow"));
      const g = canvas.getContext("2d"), values = [];
      for (let y = 1; y < 9; ++y) for (let x = 1; x < 9; ++x)
        values.push(...g.getImageData(canvas.width*x/9, canvas.height*y/9, 1, 1).data.slice(0,3));
      const sum = values.reduce((a,b) => a+b);
      if (Math.max(...values) - Math.min(...values) > 30) {
        if (!ev) {
          first = sum;
          send("ready", {name: $("#name").textContent, sum, size: [canvas.width, canvas.height]});
        } else if (first && first !== sum) send("adjusted", {ev, sum, first});
      }
    }
    if (probe.output) {
      send("output", {file: probe.output, share: probe.share,
        notice: $("#notice").textContent, controller: controller()});
      clearInterval(timer);
    }
  }, 300);
})();
