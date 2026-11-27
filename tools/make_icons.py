"""Draws Detour's icons and mascot pictures from art/mascot.svg.

    python -m pip install pillow websockets
    python tools/make_icons.py

The SVG is rendered by a headless Chromium browser: Brave, Chrome, Edge or Chromium, whichever
is found first. Set DETOUR_BROWSER to a browser's path to pick one. Writes:

    extension/icons/on-{16,32,48,128}.png    toolbar and extensions-page icons (her head)
    extension/icons/off-{16,32,48,128}.png   the same, greyed out and asleep, for when Detour is off
    setup/detour.ico                         Detour setup's Start menu and Apps-list icon
    art/mascot.png, art/mascot-head.png      bigger pictures, for the README and store listings
"""

import base64
import contextlib
import io
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

try:
    from PIL import Image
    from websockets.sync.client import connect
except ImportError:
    sys.exit("This needs Pillow and websockets: python -m pip install pillow websockets")

ROOT = Path(__file__).resolve().parent.parent
SVG = ROOT / "art" / "mascot.svg"
ICONS = ROOT / "extension" / "icons"
ICO = ROOT / "setup" / "detour.ico"
ART = ROOT / "art"

# Icon size -> (detail level, transparent padding in pixels). "m" and "s" are the SVG's simpler
# versions with thicker lines, for sizes where fine lines would only add mush. "xs" (16 px) also
# enlarges her eye and eyepatch, which would otherwise be two or three pixels across.
LEVELS = {16: ("s xs", 0), 24: ("s", 0), 32: ("s", 0), 48: ("m", 1), 64: ("m", 2), 128: ("", 9), 256: ("", 14)}
# How far the outline and white sticker edge reach past the shapes' geometry, in SVG units.
EDGE = {"": 16, "m": 30, "s": 42, "s xs": 50}
SUPERSAMPLE = 8


def find_browser():
    chosen = os.environ.get("DETOUR_BROWSER") or os.environ.get("DETOUR_BRAVE")
    if chosen:
        return chosen
    places = []
    for base in filter(None, (os.environ.get("PROGRAMFILES"), os.environ.get("PROGRAMFILES(X86)"), os.environ.get("LOCALAPPDATA"))):
        places += [Path(base, *p) for p in (("BraveSoftware", "Brave-Browser", "Application", "brave.exe"),
                                             ("Google", "Chrome", "Application", "chrome.exe"),
                                             ("Microsoft", "Edge", "Application", "msedge.exe"),
                                             ("Chromium", "Application", "chrome.exe"))]
    places += [Path("/Applications", app, "Contents", "MacOS", app.removesuffix(".app"))
               for app in ("Brave Browser.app", "Google Chrome.app", "Microsoft Edge.app", "Chromium.app")]
    for place in places:
        if place.is_file():
            return str(place)
    for name in ("brave-browser", "brave", "google-chrome", "chromium", "chromium-browser", "microsoft-edge"):
        if shutil.which(name):
            return shutil.which(name)
    sys.exit("No Chromium browser found. Set DETOUR_BROWSER to the path of Brave, Chrome or Edge.")


class Browser:
    """Just enough of the Chrome DevTools Protocol to load the SVG and take screenshots.
    Use it in a `with` block, which closes the browser and deletes its profile afterwards."""

    def __enter__(self):
        self.stack = contextlib.ExitStack()
        self.profile = self.stack.enter_context(tempfile.TemporaryDirectory(prefix="detour-icons-", ignore_cleanup_errors=True))
        self.proc = subprocess.Popen(
            [find_browser(), "--headless=new", "--remote-debugging-port=0", f"--user-data-dir={self.profile}",
             "--no-first-run", "--no-default-browser-check", "--disable-extensions", "--hide-scrollbars", "about:blank"],
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        self.stack.callback(self.stop)
        try:
            port_file = Path(self.profile, "DevToolsActivePort")
            for _ in range(200):
                lines = port_file.read_text().split() if port_file.exists() else []
                if len(lines) == 2:
                    break
                time.sleep(0.1)
            else:
                raise RuntimeError("The browser didn't open its debugging port.")
            self.ws = self.stack.enter_context(connect(f"ws://127.0.0.1:{lines[0]}{lines[1]}", max_size=None, open_timeout=15))
            self.next_id = 0
            target = self.send("Target.createTarget", {"url": "about:blank"})["targetId"]
            self.session = self.send("Target.attachToTarget", {"targetId": target, "flatten": True})["sessionId"]
        except BaseException:
            self.stack.close()
            raise
        return self

    def __exit__(self, *exc):
        self.stack.close()

    def stop(self):
        self.proc.terminate()
        try:
            self.proc.wait(10)
        except subprocess.TimeoutExpired:
            self.proc.kill()
            self.proc.wait(10)

    def send(self, method, params=None, page=False):
        self.next_id += 1
        message = {"id": self.next_id, "method": method, "params": params or {}}
        if page:
            message["sessionId"] = self.session
        self.ws.send(json.dumps(message))
        while True:
            reply = json.loads(self.ws.recv(timeout=60))
            if reply.get("id") == self.next_id:
                if "error" in reply:
                    raise RuntimeError(f"{method}: {reply['error']}")
                return reply.get("result", {})

    def js(self, code):
        reply = self.send("Runtime.evaluate", {"expression": f"(async () => {{ {code} }})()", "awaitPromise": True,
                                               "returnByValue": True}, page=True)
        if "exceptionDetails" in reply:
            raise RuntimeError(json.dumps(reply["exceptionDetails"])[:1000])
        return reply["result"].get("value")

    def open(self, path):
        self.send("Page.navigate", {"url": path.as_uri()}, page=True)
        for _ in range(100):
            time.sleep(0.1)
            try:
                if self.js("return document.readyState") == "complete" and self.js("return !!document.getElementById('art')"):
                    break
            except RuntimeError:
                pass
        else:
            raise RuntimeError(f"The browser couldn't load {path}")
        self.send("Emulation.setDefaultBackgroundColorOverride", {"color": {"r": 0, "g": 0, "b": 0, "a": 0}}, page=True)

    def render(self, classes, box, width, height):
        """Draws the SVG region `box` (x, y, w, h in SVG units) with `classes` on its root element."""
        x, y, w, h = box
        self.js(f"""const svg = document.documentElement;
            svg.setAttribute('class', {json.dumps(classes)});
            svg.setAttribute('viewBox', '{x} {y} {w} {h}');
            svg.setAttribute('width', '{width}'); svg.setAttribute('height', '{height}');
            await new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r)));""")
        self.send("Emulation.setDeviceMetricsOverride", {"width": width, "height": height, "deviceScaleFactor": 1, "mobile": False}, page=True)
        shot = self.send("Page.captureScreenshot", {"format": "png", "clip": {"x": 0, "y": 0, "width": width, "height": height, "scale": 1}}, page=True)
        return Image.open(io.BytesIO(base64.b64decode(shot["data"]))).convert("RGBA")

    def bbox(self, classes):
        return self.js(f"""const svg = document.documentElement;
            svg.setAttribute('class', {json.dumps(classes)});
            const b = document.getElementById('art').getBBox();
            return [b.x, b.y, b.width, b.height];""")


def shrink(image, size):
    # Average in premultiplied alpha, so the transparent surroundings don't darken the edges.
    return image.convert("RGBa").resize(size, Image.BOX).convert("RGBA")


def icon(browser, size, off=False):
    level, pad = LEVELS[size]
    classes = " ".join(filter(None, ["head", level, "off" if off else ""]))
    x, y, w, h = browser.bbox(classes)
    side = max(w, h) + 2 * EDGE[level]
    side *= size / (size - 2 * pad)
    box = (x + w / 2 - side / 2, y + h / 2 - side / 2, side, side)
    return shrink(browser.render(classes, box, size * SUPERSAMPLE, size * SUPERSAMPLE), (size, size))


def picture(browser, classes, height):
    x, y, w, h = browser.bbox(classes)
    m = EDGE[""] + 8
    box = (x - m, y - m, w + 2 * m, h + 2 * m)
    width = round(height * box[2] / box[3])
    return shrink(browser.render(classes, box, width * 2, height * 2), (width, height))


def main():
    with Browser() as browser:
        browser.open(SVG)
        ICONS.mkdir(parents=True, exist_ok=True)
        for off in (False, True):
            for size in (16, 32, 48, 128):
                icon(browser, size, off).save(ICONS / f"{'off' if off else 'on'}-{size}.png", optimize=True)
        sizes = sorted(LEVELS)
        frames = [icon(browser, size) for size in sizes]
        frames[-1].save(ICO, sizes=[(s, s) for s in sizes], append_images=frames[:-1])
        picture(browser, "", 1200).save(ART / "mascot.png", optimize=True)
        picture(browser, "head", 512).save(ART / "mascot-head.png", optimize=True)
    print(f"Wrote 8 icons to {ICONS}, {ICO.name} to {ICO.parent} and 2 pictures to {ART}")


if __name__ == "__main__":
    main()
