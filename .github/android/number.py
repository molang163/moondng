"""Compare just the exposure-to-filmstrip gesture on two frozen mobile sites."""
import json
from pathlib import Path

import check as t

# Listen in the capture phase, without intercepting a gesture or changing focus.
LISTEN = """() => {
  const $ = s => document.querySelector(s);
  const label = n => n?.tagName && (n.tagName + (n.id ? '#'+n.id : '') +
    (n.className && typeof n.className === 'string' ? '.'+n.className : ''));
  const vv = visualViewport;
  const state = () => [$('#name').textContent, document.documentElement.className];
  window.records = [];
  window.record = (event, e) => {
    const a = e?.target, r = $('#strip .frame:last-child').getBoundingClientRect();
    const entry = {event, at:Date.now(), state:state(), active:label(document.activeElement),
      number:$('#adjust input[aria-label=Exposure]').value, panel:$('#adjust').scrollTop,
      inputY:$('#adjust input[aria-label=Exposure]').getBoundingClientRect().top,
      view:[vv.offsetLeft,vv.offsetTop,vv.width,vv.height,vv.scale],
      frame:[r.left,r.top,r.right,r.bottom]};
    if (a) Object.assign(entry, {target:label(a), photo:a.closest('.frame')?.title,
      x:e.clientX, y:e.clientY, screen:[e.screenX,e.screenY], trusted:e.isTrusted, type:e.pointerType});
    records.push(entry);
  };
  for (const event of ['focus','input','change','blur','pointerdown','pointerup','pointercancel','click'])
    document.addEventListener(event, e => record(event,e), {capture:true,passive:true});
  for (const event of ['resize','scroll'])
    vv.addEventListener(event, () => record(event), {passive:true});
  const observer = new MutationObserver(() => record('state'));
  observer.observe(document.documentElement,{attributes:true,attributeFilter:['class']});
  observer.observe($('#name'),{childList:true,characterData:true,subtree:true});
}"""


def finger(page, locator):
    # Same 1080x2400 Pixel 6 / Chrome 124 as check.start_chrome. In the system
    # screenshot the full toolbar ends at y=278. Account for the IME pan.
    x, y, visible, hit = locator.evaluate("""el => {
        const r=el.getBoundingClientRect(), v=visualViewport, scale=devicePixelRatio*v.scale;
        const cx=r.left+r.width/2, cy=r.top+r.height/2, x=cx-v.offsetLeft, y=cy-v.offsetTop;
        const hit=document.elementFromPoint(cx,cy);
        return [Math.round(x*scale),278+Math.round(y*scale),
            x>=0 && x<v.width && y>=0 && y<v.height,
            [hit?.tagName, hit?.className, hit?.closest('.frame')?.title]];
    }""")
    print("ANDROID point", x, y, "visible", visible, "hit", hit)
    if not visible:
        return None
    t.shell("input", "tap", str(x), str(y))
    return {"screenX": x, "screenY": y}


def trial(page, label, method):
    frames = page.locator("#strip .frame")
    field = page.locator('#adjust input[aria-label="Exposure"]')
    track = page.locator("#adjust").get_by_role("slider", name="Exposure", exact=True)
    page.evaluate("() => {records.length=0; record('before')}")
    if method == "android":
        finger(page, field)
        page.wait_for_timeout(1200)
    field.fill("1.4")
    t.expect(field).to_be_focused()
    if method != "direct":
        page.wait_for_timeout(1200)
        if label.endswith("-1"):
            t.shot(label+"-keyboard")
        print("IME", label, t.shell("dumpsys input_method | grep -E 'mInputShown=|mShowRequested=' | head -3"))
    if method == "blank":
        # The film's centre is the space after + and before 1:1, away from both photos.
        finger(page, page.locator(".film"))
        page.wait_for_timeout(1200)
        page.evaluate("record('after-blank')")
    point = finger(page, frames.last) if method == "android" else t.tap(page, frames.last)
    try:
        t.expect(page.locator("#name")).to_have_text("second.dng", timeout=5000)
        within = True
    except AssertionError:
        within = False
        t.shot(label+"-miss")
        page.wait_for_timeout(1800)
    # Observe selection independently from the time needed to decode the DNG.
    switched = page.locator("#name").text_content() == "second.dng"
    if switched or page.locator("html.waiting").count():
        t.ready(page, "second.dng")
        switched = True
    events = page.evaluate("() => { record('end'); return records }")
    value = track.get_attribute("aria-valuenow")
    row = dict(label=label, point=point, within=within, switched=switched, exposure=value, events=events)
    with (t.OUT/"number.jsonl").open("a") as f:
        print(json.dumps(row), file=f)
    print("RESULT", label, point, "nameIn5s", within, "switched", switched, "exposure", value)
    last = None
    for e in events:
        if e["event"] == "state" and e["state"] == last:
            continue
        last = e["state"]
        if e["event"] not in ("resize", "scroll"):
            print("TRACE", label, e["at"], e["event"], e.get("target"), e.get("photo"),
                  e.get("x"), e.get("y"), e.get("type"), e.get("trusted"), "inputY", round(e["inputY"]), "vv", *[round(v,2) for v in e["view"]],
                  "frame", *[round(z,1) for z in e["frame"]], *e["state"], e["number"])
    if switched:
        t.tap(page, frames.first)
        t.ready(page, "7273.dng")
    print("BACK", label, track.get_attribute("aria-valuenow"), field.input_value())
    return within and switched and value == "0" and track.get_attribute("aria-valuenow") == "1.4"


def run(pw, page, repeats=3):
    (t.ROOT/"base").symlink_to(Path("old").resolve(), target_is_directory=True)
    results = {}
    for version, path, folder in (("e77e30531", "base", "old"), ("d438a7ebb", "moondng", "site")):
        page.goto(t.URL)
        page.evaluate("() => { localStorage.clear(); sessionStorage.clear() }")
        info = t.open_site(page, path, Path(folder))
        assert info["worker"].endswith("sw.js?mobile")
        t.sample(page, "7273")
        page.evaluate("""async () => {
            const data = new DataTransfer();
            const blob = await (await fetch("samples/1043.dng")).blob();
            data.items.add(new File([blob], "second.dng", {type:"image/x-adobe-dng"}));
            document.documentElement.dispatchEvent(new DragEvent("drop", {dataTransfer:data}));
        }""")
        t.ready(page, "second.dng")
        frames = page.locator("#strip .frame")
        t.expect(frames).to_have_count(2)
        t.tap(page, frames.first)
        t.ready(page, "7273.dng")
        page.evaluate(LISTEN)
        field = page.locator('#adjust input[aria-label="Exposure"]')
        for method in ("direct", "blank", "settled", "android"):
            for n in range(1, (repeats if method in ("direct", "blank") else 1)+1):
                # Start at +1.90 on both versions. Do not rely on preserving a
                # pending value across a file drop, a separate bug on e77e30531.
                # The original vertical swipe moved the panel 86.86 CSS pixels.
                page.locator("#adjust").evaluate("el => el.scrollTop=86.85714721679688")
                field.fill("1.9")
                field.press("Enter")
                page.wait_for_timeout(1200)
                label = f"{version}-{method}-{n}"
                results[label] = trial(page, label, method)
    print("OUTCOMES", results)
    assert all(results.values()), [k for k,v in results.items() if not v]


if __name__ == "__main__":
    t.main(run)
