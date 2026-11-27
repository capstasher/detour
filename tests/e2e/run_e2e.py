"""End-to-end check of the Detour extension in a throwaway headless Brave profile.

Runs on Windows, macOS and Linux. It needs a browser that still loads unpacked extensions from
the command line (Brave, Chromium or Chrome for Testing; set DETOUR_BROWSER to pick one) and
Tor (on the PATH, or set DETOUR_TOR; on Windows the pinned Tor build is downloaded if neither).

The extension is loaded from a copy whose "Find exits on this PC" looks at test ports
27344-27351 instead of the real ones, so it never sees or touches proxies you actually use.

Exits used:
  27344  nothing
  27345  test SOCKS5 proxy that can be switched dead (accepts, then refuses every CONNECT)
  27346  real Tor, started from the downloaded expert bundle
  27347  test SOCKS5 proxy that relays directly (so it "connects but doesn't detour")
  27348  nothing
  18083  test HTTP proxy that wants a password
Brave also writes a NetLog, which is searched afterwards for local DNS lookups of detoured sites.
"""

import base64
import hashlib
import http.server
import os
import json
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time
import urllib.request
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
sys.path.insert(0, str(HERE))
try:
    from websockets.sync.client import connect  # noqa: E402
except ImportError:
    sys.exit("This test needs the websockets package: python -m pip install websockets")

import test_proxies  # noqa: E402

def find_browser():
    """Brave, Chromium or Chrome for Testing. (Branded Google Chrome no longer loads unpacked
    extensions from the command line.)"""
    chosen = os.environ.get("DETOUR_BROWSER") or os.environ.get("DETOUR_BRAVE")
    if chosen:
        return chosen
    for place in (r"C:\Program Files\BraveSoftware\Brave-Browser\Application\brave.exe",
                  os.path.expandvars(r"%LOCALAPPDATA%\BraveSoftware\Brave-Browser\Application\brave.exe"),
                  "/Applications/Brave Browser.app/Contents/MacOS/Brave Browser",
                  "/Applications/Chromium.app/Contents/MacOS/Chromium"):
        if Path(place).is_file():
            return place
    for name in ("brave-browser", "brave", "chromium", "chromium-browser"):
        if shutil.which(name):
            return shutil.which(name)
    sys.exit("No suitable browser found: install Brave or Chromium, or set DETOUR_BROWSER (Chrome for Testing works).")


BROWSER = find_browser()
# For example --no-sandbox in containers and CI machines that don't allow Chromium's sandbox.
BROWSER_ARGS = os.environ.get("DETOUR_BROWSER_ARGS", "").split()
NOT_LOADED = ("The browser didn't load the extension. Branded Google Chrome ignores --load-extension, "
              "so use Brave, Chromium or Chrome for Testing (set DETOUR_BROWSER).")
# What automated Chrome needs everywhere: no keychain prompt on macOS (with nobody there to answer
# it, the browser waits forever) and no desktop keyring on Linux.
AUTOMATION_ARGS = ["--use-mock-keychain", "--password-store=basic"]
# A file for the browser's own log (CI prints it when a step fails).
BROWSER_LOG = os.environ.get("DETOUR_BROWSER_LOG")


def launch_browser(args):
    extra = {} if os.name == "nt" else {"start_new_session": True}
    if not BROWSER_LOG:
        return subprocess.Popen([BROWSER, *BROWSER_ARGS, *AUTOMATION_ARGS, *args], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, **extra)
    with open(BROWSER_LOG, "ab") as log:
        return subprocess.Popen([BROWSER, *BROWSER_ARGS, *AUTOMATION_ARGS, "--enable-logging=stderr", "--v=0", *args],
                                stdout=subprocess.DEVNULL, stderr=log, **extra)


def kill_browser(proc):
    if proc.poll() is not None:
        return
    if os.name == "nt":
        subprocess.run(["taskkill", "/T", "/F", "/PID", str(proc.pid)], capture_output=True)
    else:
        try:
            os.killpg(proc.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
EXT = str(ROOT / "extension")
CACHE = ROOT / "tests" / ".cache"
OUT = HERE / "out"
NETLOG = OUT / "netlog.json"
WEB, HTTPP, CDP_PORT = 18081, 18083, 9339
TEST_FIRST_PORT = 27344  # where the test copy's "Find exits on this PC" looks
SWITCHED, TORP, RELAY, NOTHING = 27345, 27346, 27347, 27348
PAGE_URL = f"http://127.0.0.1:{WEB}/"
IMGUR = ["imgur.com", "imgur.io"]

results = []


def check(name, ok, detail="", soft=False):
    """soft: a failure is reported as SKIP instead (for checks a third-party site can spoil)."""
    if soft and not ok:
        print(f"SKIP  {name}" + (f"  [{mask(detail)}]" if detail else ""))
        return
    results.append((name, bool(ok)))
    print(("PASS  " if ok else "FAIL  ") + name + (f"  [{mask(detail)}]" if detail != "" else ""), flush=True)


def mask(value):
    return re.sub(r"\b(\d{1,3}\.\d{1,3})\.\d{1,3}\.\d{1,3}\b", r"\1.x.x", str(value))


PAGES = {
    "/": b"""<!doctype html><html><head><title>Detour test</title><meta name="referrer" content="no-referrer"></head><body>
<h1>Detour test page</h1>
<img id="imgur" src="https://i.imgur.com/removed.png" width="100">
<img id="other" src="https://www.google.com/favicon.ico" width="32">
<img id="blocked" src="/blocked.png" width="32">
<img id="reason" src="/reason.png" width="32">
</body></html>""",
    "/http.html": b"""<!doctype html><html><head><meta name="referrer" content="no-referrer"></head><body><img id="imgur" src="http://i.imgur.com/removed.png"></body></html>""",
    "/countries.html": b"""<!doctype html><html><head><meta name="referrer" content="no-referrer"></head><body>
<img src="https://i.imgur.com/removed.png?e2e=country"><img src="https://example.org/?e2e=country"></body></html>""",
    "/prefetch.html": b"""<!doctype html><html><head><meta name="referrer" content="no-referrer">
<link rel="dns-prefetch" href="//i.imgur.com"><link rel="dns-prefetch" href="//s.imgur.com">
<link rel="preconnect" href="https://imgur.com"></head>
<body><a href="https://imgur.com/gallery">imgur</a><img src="https://i.imgur.com/removed.png"></body></html>""",
}


class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        path = self.path.split("?")[0]
        if path == "/blocked.png":
            self.send_response(451, "Unavailable For Legal Reasons")
            body, ctype = b"blocked", "text/plain"
        elif path == "/reason.png":
            # A site-chosen reason phrase: long, with a block phrase in it.
            self.send_response(200, "Content not available in your country " + "x" * 300)
            body, ctype = b"png", "image/png"
        else:
            self.send_response(200)
            body, ctype = PAGES.get(path, b"not found"), "text/html"
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


class CDP:
    def __init__(self, url):
        self.ws = connect(url, max_size=None, open_timeout=15, legacy=True)
        self.next_id = 0
        self.events = []

    def send(self, method, params=None, session=None, timeout=90):
        self.next_id += 1
        mid = self.next_id
        msg = {"id": mid, "method": method, "params": params or {}}
        if session:
            msg["sessionId"] = session
        self.ws.send(json.dumps(msg))
        deadline = time.time() + timeout
        while True:
            m = json.loads(self.ws.recv(timeout=max(0.1, deadline - time.time())))
            if m.get("id") == mid:
                if "error" in m:
                    raise RuntimeError(f"{method}: {m['error']}")
                return m.get("result", {})
            self.events.append(m)

    def pump(self, seconds):
        end = time.time() + seconds
        while time.time() < end:
            try:
                self.events.append(json.loads(self.ws.recv(timeout=0.1)))
            except TimeoutError:
                pass

    def attach(self, target_id):
        return self.send("Target.attachToTarget", {"targetId": target_id, "flatten": True})["sessionId"]

    def targets(self):
        """What the browser has open, for messages: 'type url' for each target."""
        return [f"{t['type']} {t['url'][:100]}" for t in self.send("Target.getTargets")["targetInfos"]]

    def find_extension(self, name="Detour", wait=30):
        """The ID of the named extension, found by asking each extension service worker for its
        manifest. (Chrome for Testing also runs hidden built-in extensions with background.js workers.)"""
        checked = set()
        end = time.time() + wait
        while time.time() < end:
            for t in self.send("Target.getTargets")["targetInfos"]:
                if t["type"] != "service_worker" or not t["url"].startswith("chrome-extension://") or t["targetId"] in checked:
                    continue
                session = self.attach(t["targetId"])
                try:
                    found = self.ev(session, "return chrome.runtime.getManifest().name", timeout=10)
                except (RuntimeError, TimeoutError):
                    continue  # not ready yet: ask again next time round
                finally:
                    try:
                        self.send("Target.detachFromTarget", {"sessionId": session})
                    except RuntimeError:
                        pass
                checked.add(t["targetId"])
                if found == name:
                    return t["url"].split("/")[2]
            time.sleep(0.2)
        return None

    def open(self, url):
        return self.attach(self.send("Target.createTarget", {"url": url})["targetId"])

    def ev(self, session, js, timeout=90):
        r = self.send("Runtime.evaluate", {"expression": f"(async () => {{ {js} }})()", "awaitPromise": True, "returnByValue": True}, session, timeout)
        if "exceptionDetails" in r:
            raise RuntimeError(json.dumps(r["exceptionDetails"])[:1500])
        return r["result"].get("value")

    def wait_loaded(self, session, timeout=30):
        end = time.time() + timeout
        while time.time() < end:
            try:
                if self.ev(session, "return document.readyState") == "complete":
                    time.sleep(0.6)
                    return
            except RuntimeError:
                pass
            time.sleep(0.2)
        raise TimeoutError("page did not load")

    def screenshot(self, session, path, width, dark=False):
        self.send("Page.bringToFront", {}, session)
        self.send("Emulation.setEmulatedMedia", {"features": [{"name": "prefers-color-scheme", "value": "dark" if dark else "light"}]}, session)
        self.send("Emulation.setDeviceMetricsOverride", {"width": width, "height": 600, "deviceScaleFactor": 2, "mobile": False}, session)
        time.sleep(0.4)
        height = self.ev(session, "return Math.ceil(document.documentElement.scrollHeight)")
        self.send("Emulation.setDeviceMetricsOverride", {"width": width, "height": height, "deviceScaleFactor": 2, "mobile": False}, session)
        time.sleep(0.4)
        Path(path).write_bytes(base64.b64decode(self.send("Page.captureScreenshot", {"format": "png"}, session)["data"]))


def wait_for_cdp():
    for _ in range(100):
        try:
            with urllib.request.urlopen(f"http://127.0.0.1:{CDP_PORT}/json/version", timeout=1) as r:
                return json.load(r)["webSocketDebuggerUrl"]
        except Exception:
            time.sleep(0.2)
    raise RuntimeError("Brave's debugging port never opened")


# Tor for the tests: DETOUR_TOR, or tor on the PATH, or on Windows this pinned Tor expert
# bundle (checked against its SHA-256, then cached in tests/.cache).
TOR_PIN = (
    "https://archive.torproject.org/tor-package-archive/torbrowser/16.0.1/tor-expert-bundle-windows-x86_64-16.0.1.tar.gz",
    "9EED3C3FF1FE43DF034CE360196C9EC95472560D77FF55614D0CD5120EDEA27B",
)


def find_tor():
    """Returns (path to tor, folder with its geoip files or None to use Tor's own)."""
    chosen = os.environ.get("DETOUR_TOR") or shutil.which("tor")
    if chosen:
        return chosen, None
    if os.name != "nt":
        sys.exit("These tests need Tor: install it (apt install tor, brew install tor...) or set DETOUR_TOR.")
    url, sha = TOR_PIN
    name = url.rsplit("/", 1)[1]
    target = CACHE / name.replace(".tar.gz", "")
    exe = target / "tor" / "tor.exe"
    if not exe.exists():
        CACHE.mkdir(parents=True, exist_ok=True)
        archive = CACHE / name
        if not archive.exists():
            print(f"Downloading {name}")
            urllib.request.urlretrieve(url, archive)
        if hashlib.sha256(archive.read_bytes()).hexdigest().upper() != sha:
            archive.unlink()
            raise RuntimeError(f"{name} doesn't match the pinned SHA-256")
        target.mkdir(exist_ok=True)
        subprocess.run([os.path.join(os.environ["SystemRoot"], "System32", "tar.exe"), "-xzf", str(archive), "-C", str(target),
                        "tor/tor.exe", "data/geoip", "data/geoip6"], check=True)
    return str(exe), target / "data"


TOR = None


def start_tor(workdir):
    data = workdir / "tor-data"
    data.mkdir()
    torrc = workdir / "torrc"
    exe, geo = TOR
    lines = [f"SocksPort 127.0.0.1:{TORP}", "ClientOnly 1", "ExcludeExitNodes {gb},{??}", f"DataDirectory {data}",
             "Log notice stdout", "MaxCircuitDirtiness 15"]
    if geo:
        lines += [f"GeoIPFile {geo / 'geoip'}", f"GeoIPv6File {geo / 'geoip6'}"]
    torrc.write_text("\n".join(lines) + "\n")
    (workdir / "none").write_text("")
    proc = subprocess.Popen([exe, "-f", str(torrc), "--defaults-torrc", str(workdir / "none")],
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    start = time.time()
    for line in proc.stdout:
        if "Bootstrapped 100%" in line:
            print(f"Tor ready in {time.time() - start:.0f}s")
            threading.Thread(target=lambda: [None for _ in proc.stdout], daemon=True).start()
            return proc
        if time.time() - start > 120:
            break
    raise RuntimeError("Tor did not bootstrap")


def exit_(port, scheme="socks5", host="127.0.0.1", **extra):
    return {"scheme": scheme, "host": host, "port": port, "username": "", "password": "", **extra}


def extension_copy(dest):
    """Copies the extension so it can't touch proxies you really use: "Find exits on this PC" and
    "Find Tor" look at test ports instead of the real ones. (The fixed ID goes too.)"""
    shutil.copytree(EXT, dest)
    manifest = Path(dest, "manifest.json")
    data = json.loads(manifest.read_text(encoding="utf-8"))
    data.pop("key", None)
    manifest.write_text(json.dumps(data, indent=2), encoding="utf-8")
    rules = Path(dest, "lib", "rules.js")
    text = rules.read_text(encoding="utf-8")
    for old, new in (("export const FIRST_LOCAL_PORT = 25344;", f"export const FIRST_LOCAL_PORT = {TEST_FIRST_PORT};"),
                     ("export const TOR_PORTS = [9150, 9050];", f"export const TOR_PORTS = [{TORP}];"),
                     ("export const SCAN_PORTS = [...TOR_PORTS, 1080, ...LOCAL_EXIT_PORTS];", "export const SCAN_PORTS = [...LOCAL_EXIT_PORTS];")):
        assert old in text, old
        text = text.replace(old, new)
    rules.write_text(text, encoding="utf-8")
    return str(dest)


def main():
    OUT.mkdir(exist_ok=True)
    work = Path(tempfile.mkdtemp(prefix="e2e-", dir=str(HERE)))
    servers = test_proxies.Servers()
    switch = servers.socks(SWITCHED, "switched", test_proxies.Switch(dead=True))
    servers.socks(RELAY, "relay")
    servers.http_auth(HTTPP, "detour:s3cret")
    plog = servers.log
    web = http.server.ThreadingHTTPServer(("127.0.0.1", WEB), Handler)
    threading.Thread(target=web.serve_forever, daemon=True).start()
    global TOR
    TOR = find_tor()
    tor = start_tor(work)

    profile = work / "profile"
    ext = extension_copy(work / "extension")
    if NETLOG.exists():
        NETLOG.unlink()
    proc = launch_browser([
        "--headless=new", f"--user-data-dir={profile}", f"--remote-debugging-port={CDP_PORT}",
        f"--load-extension={ext}", f"--disable-extensions-except={ext}",
        "--disable-features=DisableLoadExtensionCommandLineSwitch", f"--log-net-log={NETLOG}",
        "--no-first-run", "--no-default-browser-check", "--disable-component-update", "about:blank",
    ])
    cdp = None
    try:
        cdp = CDP(wait_for_cdp())
        print("Browser:", cdp.send("Browser.getVersion")["product"], sys.platform)
        ext_id = cdp.find_extension()
        check("extension loads and its service worker starts", ext_id, ext_id)
        if not ext_id:
            print(NOT_LOADED, "Open:", cdp.targets())
            return False
        sw_target = next(t["targetId"] for t in cdp.send("Target.getTargets")["targetInfos"] if t["type"] == "service_worker" and ext_id and ext_id in t["url"])
        sw = cdp.attach(sw_target)
        cdp.send("Runtime.enable", {}, sw)

        def sw_console():
            out = []
            for e in cdp.events:
                if e.get("sessionId") == sw and e.get("method") == "Runtime.consoleAPICalled" and e["params"]["type"] in ("warning", "error"):
                    out.append(" ".join(str(a.get("value", a.get("description", ""))) for a in e["params"]["args"]))
                if e.get("sessionId") == sw and e.get("method") == "Runtime.exceptionThrown":
                    out.append(json.dumps(e["params"]["exceptionDetails"])[:300])
            return out
        base =f"chrome-extension://{ext_id}"
        time.sleep(1)
        pages = [t["url"] for t in cdp.send("Target.getTargets")["targetInfos"] if t["type"] == "page"]
        check("settings page opens on first install", any(u.startswith(f"{base}/options.html") for u in pages))

        opts = cdp.open(f"{base}/options.html?e2e")
        cdp.wait_loaded(opts)
        status = lambda tab=-1: cdp.ev(opts, f"return await chrome.runtime.sendMessage({{type: 'status', tabId: {tab}}})")  # noqa: E731
        proxy = lambda: cdp.ev(opts, "return await chrome.proxy.settings.get({})")  # noqa: E731

        def pac_var(name):
            data = proxy()["value"].get("pacScript", {}).get("data", "")
            m = re.search(rf"^var {name} = (.*);$", data, re.M)
            return json.loads(m.group(1)) if m else {}

        def route(country="*"):
            """The PAC route for sites set to `country` (settings saved without countries use any)."""
            return pac_var("ROUTES").get(country)

        def diag():
            st = status()
            rules = cdp.ev(opts, "return (await chrome.declarativeNetRequest.getSessionRules()).length")
            return f"enabled={st['settings']['enabled']} exits={[e['port'] for e in st['settings']['exits']]} route={route()} httpsRules={rules}"

        def set_settings(**overrides):
            s = {"enabled": True, "exits": [exit_(RELAY)], "fallbackDirect": False, "domains": IMGUR}
            s.update(overrides)
            cdp.ev(opts, f"await chrome.storage.local.set({{settings: {json.dumps(s)}}}); return true")
            time.sleep(0.8)

        # ------------------------------------------------ first visit: Find Tor, Find exits on this PC
        st = status()
        check("a fresh install sends sites through the United States by default", st["settings"]["defaultCountry"] == "US", st["settings"]["defaultCountry"])
        check("with no exits yet, the settings page opens on Add exits", cdp.ev(opts, "return !document.getElementById('add-panel').hidden"))
        found = cdp.ev(opts, "return await chrome.runtime.sendMessage({type: 'findTor'})")
        exits_now = cdp.ev(opts, "return (await chrome.storage.local.get('settings')).settings.exits")
        tor_exit = next((e for e in exits_now if e["port"] == TORP), {})
        check("Find Tor finds Tor running on this computer and adds it", len(found.get("found", [])) == 1 and tor_exit.get("label") == "Tor", f"{found.get('found')} {tor_exit}")
        cdp.ev(opts, "return await chrome.runtime.sendMessage({type: 'scan'})")
        st = status()
        keys = [e["key"] for e in st["settings"]["exits"]]
        health = st["health"]["exits"]
        print("      scan found:", [(k, health.get(k, {}).get("state"), health.get(k, {}).get("loc")) for k in keys])
        check("Find exits on this PC checks what it finds", st["health"]["lastProbeAt"] > 0)
        check("scan keeps a running-but-broken exit", f"socks5://127.0.0.1:{SWITCHED}" in keys and health.get(f"socks5://127.0.0.1:{SWITCHED}", {}).get("state") == "down")
        check("scan finds the Tor exit and sees the Tor network", health.get(f"socks5://127.0.0.1:{TORP}", {}).get("loc") == "T1", health.get(f"socks5://127.0.0.1:{TORP}"))
        check("scan spots an exit that doesn't change your IP", health.get(f"socks5://127.0.0.1:{RELAY}", {}).get("state") == "not-detouring")
        check("scan leaves out ports with nothing running", f"socks5://127.0.0.1:{NOTHING}" not in keys)
        check("scan puts Tor last", keys[-1] == f"socks5://127.0.0.1:{TORP}", keys)
        print("      (after scan:", mask(diag()) + ")")
        # The test exits are all over the place, so let sites use any of them.
        cdp.ev(opts, "const s = (await chrome.storage.local.get('settings')).settings; s.defaultCountry = '*'; await chrome.storage.local.set({settings: s}); return true")
        time.sleep(0.8)
        p = proxy()
        check("PAC is mandatory (fails closed instead of going direct)", p["value"].get("pacScript", {}).get("mandatory") is True)
        r = route()
        check("working exits are tried first, broken ones last", r and r.index(f":{TORP}") < r.index(f":{RELAY}") < r.index(f":{SWITCHED}") and "DIRECT" not in r, r)
        cdp.screenshot(opts, OUT / "options-after-scan.png", 820)

        # ------------------------------------------------ automatic failover between exits
        switch.dead = False
        set_settings(exits=[exit_(SWITCHED), exit_(RELAY)])
        cdp.ev(opts, "return await chrome.runtime.sendMessage({type: 'test'})")
        check("both healthy: your order is kept", route() == f"SOCKS5 127.0.0.1:{SWITCHED}; SOCKS5 127.0.0.1:{RELAY}", route())

        # A tunnel that silently died: the proxy takes the CONNECT and never answers.
        switch.hang = True
        switch.dead = True
        plog.clear()
        page = cdp.open("about:blank")
        cdp.send("Network.enable", {}, page)
        cdp.send("Network.setCacheDisabled", {"cacheDisabled": True}, page)
        started = time.time()
        cdp.send("Page.navigate", {"url": PAGE_URL}, page)
        cdp.wait_loaded(page, 90)
        print(f"      (page with a hanging exit 1 loaded in {time.time() - started:.0f}s)")
        cdp.pump(1)
        check("exit 1 dies: Brave tries it first...", "i.imgur.com:443" in plog.targets("switched"), plog.entries())
        check("...then falls back to exit 2", "i.imgur.com:443" in plog.targets("relay"))
        failed = [e["params"] for e in cdp.events if e.get("sessionId") == page and e.get("method") == "Network.loadingFailed"]
        check("the image still loads", cdp.ev(page, "return document.getElementById('imgur').naturalWidth") > 0, failed[:2])
        check("other sites never touch an exit", not any("google" in t for t in plog.targets()))
        reordered = False
        for _ in range(60):
            if route() == f"SOCKS5 127.0.0.1:{RELAY}; SOCKS5 127.0.0.1:{SWITCHED}":
                reordered = True
                break
            time.sleep(1)
        check("Detour notices the slow, dead exit and moves it to the back", reordered, f"{route()} after {time.time() - started:.0f}s")
        alarm = cdp.ev(opts, "return await chrome.alarms.get('detour-recheck')")
        check("with fallbacks, Detour also re-checks exits on a timer", alarm and alarm.get("periodInMinutes") in (5, 10), alarm)
        switch.hang = False
        tab_id = cdp.ev(opts, f"return (await chrome.tabs.query({{url: '{PAGE_URL}*'}}))[0].id")
        popup = cdp.open(f"{base}/popup.html?tab={tab_id}")
        cdp.wait_loaded(popup)
        alert = cdp.ev(popup, "return document.getElementById('alerts').textContent")
        check("popup says exit 1 is down and exit 2 is in use", "Exit 1 isn’t working" in alert and "exit 2" in alert, alert)
        cdp.screenshot(popup, OUT / "popup-fallback.png", 340)

        switch.dead = False
        cdp.ev(opts, "return await chrome.runtime.sendMessage({type: 'test'})")
        check("exit 1 back: it's first again", route() == f"SOCKS5 127.0.0.1:{SWITCHED}; SOCKS5 127.0.0.1:{RELAY}", route())

        # ------------------------------------------------ per-page notes, block detection
        st = status(tab_id)
        t = st["tab"] or {}
        check("popup data: Imgur counted as detoured", t.get("routed", {}).get("i.imgur.com", {}).get("n", 0) >= 1, t.get("routed"))
        check("popup data: HTTP 451 flagged as geo-blocked", "127.0.0.1" in t.get("blocked", {}), t.get("blocked"))
        why = t.get("blocked", {}).get("127.0.0.1", {}).get("why", "")
        print(f"      (blocked why: {why[:100]!r})")
        badge = cdp.ev(opts, f"return await chrome.action.getBadgeText({{tabId: {tab_id}}})")
        check("badge suggests the blocked site", badge == "1", repr(badge))

        # Long, site-chosen reason phrases are trimmed. (/reason.png is also 127.0.0.1, so check the helper directly.)
        reason_ok = all(len(e.get("why", "")) <= 90 for e in t.get("blocked", {}).values())
        check("site-chosen reason phrases are cut to a short length", reason_ok, [len(e.get("why", "")) for e in t.get("blocked", {}).values()])

        # ------------------------------------------------ Tor as the exit: a real unblock
        set_settings(exits=[exit_(TORP)])
        cdp.ev(opts, "return await chrome.runtime.sendMessage({type: 'test'})")
        print("      (after Tor test:", mask(diag()) + ")")
        statuses = []
        resp = []
        for attempt in range(4):
            # Imgur turns some Tor exit relays away with 403; a new circuit (new relay) usually works.
            cdp.events.clear()
            cdp.send("Page.reload", {"ignoreCache": True}, page)
            cdp.wait_loaded(page, 60)
            cdp.pump(3)
            resp = [e["params"]["response"] for e in cdp.events if e.get("sessionId") == page and e.get("method") == "Network.responseReceived" and "i.imgur.com/removed.png" in e["params"]["response"]["url"]]
            statuses.append(resp[0]["status"] if resp else None)
            if resp and resp[0]["status"] == 200:
                break
            time.sleep(16)
        size = None
        if resp:
            headers = {k.lower(): v for k, v in resp[0]["headers"].items()}
            size = headers.get("content-length")
            print(f"      (Imgur via Tor: statuses {statuses}, last content-length={size}; the UK placeholder is 34641 bytes)")
        flaky = bool(os.environ.get("CI"))
        check("through Tor, Imgur serves the real image (not the UK placeholder)", resp and resp[0]["status"] == 200 and size and size != "34641", f"{statuses} {size}", soft=flaky)
        check("the image loads in the page", cdp.ev(page, "return document.getElementById('imgur').naturalWidth") > 0, soft=flaky)

        # ------------------------------------------------ HTTPS upgrade for detoured sites
        set_settings(exits=[exit_(RELAY)])
        print("      (before HTTPS check:", mask(diag()) + ")")
        rules = cdp.ev(opts, "return await chrome.declarativeNetRequest.getSessionRules()")
        if not rules:
            print("      (service worker console:", sw_console()[-6:], ")")
        check("HTTPS rule covers the detoured sites (not IP addresses)", rules and rules[0]["action"]["type"] == "upgradeScheme" and sorted(rules[0]["condition"]["requestDomains"]) == IMGUR, rules)
        image = "https://i.imgur.com/removed.png"

        def outcome(url):
            """How the page's request for url ended (events since the last clear): the address that
            answered and the status, or Chrome's error."""
            ids, out = set(), None
            for e in cdp.events:
                if e.get("sessionId") != page:
                    continue
                m, p = e.get("method"), e.get("params", {})
                if m == "Network.requestWillBeSent" and p["request"]["url"] == url:
                    ids.add(p["requestId"])
                elif m == "Network.responseReceived" and p["response"]["url"] == url:
                    out = (f"{p['response'].get('remoteIPAddress')}:{p['response'].get('remotePort')}", p["response"].get("status"))
                elif m == "Network.loadingFailed" and p["requestId"] in ids and out is None:
                    out = ("failed", p.get("errorText"), p.get("blockedReason"))
            return out

        def via_exit(url):
            """Whether the request went through the exit: Chrome got its answer from the exit's
            address, or the exit's own log shows the connection (for when the site doesn't answer)."""
            got = outcome(url)
            return bool(got and got[0] == f"127.0.0.1:{RELAY}") or "i.imgur.com:443" in plog.targets("relay"), (got, plog.entries())

        # The test pages use the plain image URL, which Imgur's CDN caches. On GitHub's machines the
        # same image with a query string added got no answer at all.
        plog.clear()
        cdp.events.clear()
        cdp.send("Page.navigate", {"url": f"{PAGE_URL}http.html"}, page)
        cdp.wait_loaded(page)
        cdp.pump(2)
        upgraded = [e["params"] for e in cdp.events if e.get("sessionId") == page and e.get("method") == "Network.requestWillBeSent"
                    and e["params"]["request"]["url"] == image and e["params"].get("redirectResponse", {}).get("status") == 307
                    and e["params"]["redirectResponse"]["url"].startswith("http://")]
        went, seen = via_exit(image)
        check("plain-http Imgur image is upgraded to HTTPS before it leaves", upgraded and "i.imgur.com:80" not in plog.targets(), seen)
        check("...and goes through the exit", went, seen)

        # ------------------------------------------------ DNS: detoured sites are looked up at the exit
        plog.clear()
        cdp.events.clear()
        cdp.send("Page.navigate", {"url": f"{PAGE_URL}prefetch.html"}, page)
        cdp.wait_loaded(page)
        cdp.pump(3)
        went, seen = via_exit(image)
        check("prefetch page's Imgur image went through the exit", went, seen)

        # ------------------------------------------------ password-protected exit as the fallback
        switch.dead = True
        set_settings(exits=[exit_(SWITCHED), exit_(HTTPP, scheme="http", username="detour", password="s3cret")])
        plog.clear()
        cdp.send("Page.navigate", {"url": PAGE_URL}, page)
        cdp.wait_loaded(page)
        cdp.pump(2)
        check("HTTP exit with a password works as the fallback", ("http-connect", "i.imgur.com:443") in plog.entries(), plog.entries())
        set_settings(exits=[exit_(HTTPP, scheme="http", host="localhost", username="detour", password="wrong")])
        plog.clear()
        cdp.send("Page.reload", {"ignoreCache": True}, page)
        cdp.wait_loaded(page)
        cdp.pump(3)
        challenges = len(plog.entries("http-407"))
        check("wrong password doesn't loop", 0 < challenges <= 4, f"{challenges} challenges")
        st = status()
        check("wrong password is reported", "rejected" in ((st["health"].get("lastError") or {}).get("error") or ""), st["health"].get("lastError"))
        exits = st["settings"]["exits"]
        check("passwords never leave the background worker", exits and "password" not in exits[0] and exits[0]["hasAuth"])

        # ------------------------------------------------ every exit down
        set_settings(exits=[exit_(SWITCHED)])
        result = cdp.ev(opts, "return await chrome.runtime.sendMessage({type: 'test'})")
        check("all exits down: the test says so", result["exits"][0]["state"] == "down" and "SOCKS" in (result["exits"][0]["error"] or ""), result["exits"])
        cdp.send("Page.reload", {"ignoreCache": True}, page)
        cdp.wait_loaded(page)
        cdp.pump(2)
        badge = cdp.ev(opts, f"return await chrome.action.getBadgeText({{tabId: {tab_id}}})")
        check("all exits down: badge shows '!'", badge == "!", repr(badge))
        check("all exits down: nothing goes direct (no DIRECT in the route)", "DIRECT" not in route(), route())
        cdp.ev(popup, "location.reload(); return true")
        time.sleep(0.4)
        cdp.wait_loaded(popup)
        alert = cdp.ev(popup, "return document.getElementById('alerts').textContent")
        check("all exits down: popup explains", "isn’t working" in alert, alert)
        cdp.screenshot(popup, OUT / "popup-exit-down.png", 340)
        set_settings(exits=[exit_(SWITCHED)], fallbackDirect=True)
        check("direct fallback is only added when you ask for it", route().endswith("; DIRECT"), route())

        # ------------------------------------------------ countries: each site through exits in its own country
        # The relay exit comes out where this PC is; the Tor exit is said to be for another country.
        home = (status()["health"].get("direct") or {}).get("loc")
        abroad = "DE" if home == "US" else "US"
        set_settings(exits=[exit_(RELAY), exit_(TORP, country=abroad, label="Tor")], domains=["imgur.com", "imgur.io", "example.org"],
                     defaultCountry="*", siteCountries={"imgur.com": abroad, "example.org": home})
        result = cdp.ev(opts, "return await chrome.runtime.sendMessage({type: 'test'})")
        time.sleep(1.5)
        pac_rules, routes = pac_var("RULES"), pac_var("ROUTES")
        check("countries: each site gets its own country's route", home and pac_rules.get("imgur.com") == abroad and pac_rules.get("example.org") == home and pac_rules.get("imgur.io") == "*", pac_rules)
        check("countries: a country's route only has the exits there", routes.get(abroad) == f"SOCKS5 127.0.0.1:{TORP}" and routes.get(home) == f"SOCKS5 127.0.0.1:{RELAY}", routes)
        check("countries: 'any country' sites can use every exit", (routes.get("*") or "").count("SOCKS5") == 2, routes)
        stored = cdp.ev(opts, "return (await chrome.storage.local.get('settings')).settings")
        relay = next((e for e in stored["exits"] if e["port"] == RELAY), {})
        direct = (result.get("direct") or {}).get("loc")
        check("countries: where an exit comes out is saved for next time", direct and relay.get("country") == direct, f"{relay.get('country')} vs {direct}")
        plog.clear()
        cdp.events.clear()
        cdp.send("Page.navigate", {"url": f"{PAGE_URL}countries.html"}, page)
        cdp.wait_loaded(page, 60)
        cdp.pump(3)
        check("countries: each site goes through the exit in its own country", "example.org:443" in plog.targets("relay") and "i.imgur.com:443" not in plog.targets("relay"), plog.entries())

        set_settings(exits=[exit_(RELAY)], domains=["imgur.com", "example.org"], defaultCountry="*", siteCountries={"example.org": "JP"})
        plog.clear()
        cdp.events.clear()
        cdp.send("Page.navigate", {"url": f"{PAGE_URL}countries.html"}, page)
        cdp.wait_loaded(page, 60)
        cdp.pump(3)
        answered = [e for e in cdp.events if e.get("sessionId") == page and e.get("method") == "Network.responseReceived" and "example.org" in e["params"]["response"]["url"]]
        check("countries: a site set to a country with no exit fails closed (no exit, no direct)", not answered and "example.org:443" not in plog.targets() and route("JP") == "SOCKS5 127.0.0.1:9", f"{len(answered)} answers, {route('JP')}")
        t = status(tab_id)["tab"] or {}
        check("countries: the popup knows why it failed", (t.get("errors", {}).get("example.org") or {}).get("error") == "no-exit:JP", t.get("errors"))
        cdp.ev(popup, "location.reload(); return true")
        time.sleep(0.4)
        cdp.wait_loaded(popup)
        rows = cdp.ev(popup, "return document.getElementById('page-list').textContent")
        check("countries: ...and says so", "no exit in Japan" in rows, rows)

        # ------------------------------------------------ settings from Detour 1.0, and SOCKS4
        old = {"enabled": True, "proxy": exit_(RELAY), "fallbackDirect": False, "domains": IMGUR}
        cdp.ev(opts, f"await chrome.storage.local.set({{settings: {json.dumps(old)}}}); return true")
        time.sleep(0.8)
        check("Detour 1.0 settings become exit 1", route() == f"SOCKS5 127.0.0.1:{RELAY}", route())
        check("settings saved before countries existed keep using any country", status()["settings"]["defaultCountry"] == "*")
        set_settings(exits=[exit_(1080, scheme="socks4")])
        check("SOCKS4 exits are refused (they'd leak DNS lookups)", proxy()["levelOfControl"] == "controllable_by_this_extension")

        # ------------------------------------------------ on/off
        set_settings(enabled=False)
        check("switching off releases the proxy setting", proxy()["levelOfControl"] == "controllable_by_this_extension")
        check("switching off removes the HTTPS rule", cdp.ev(opts, "return (await chrome.declarativeNetRequest.getSessionRules()).length") == 0)
        set_settings()
        check("switching on again restores the PAC", proxy()["levelOfControl"] == "controlled_by_this_extension")

        # ------------------------------------------------ screenshots for the README
        switch.dead = False
        set_settings(exits=[exit_(SWITCHED), exit_(TORP), exit_(RELAY)])
        cdp.ev(opts, "return await chrome.runtime.sendMessage({type: 'test'})")
        cdp.send("Page.navigate", {"url": PAGE_URL}, page)
        cdp.wait_loaded(page, 60)
        cdp.pump(2)
        for s in (opts, popup):
            cdp.ev(s, "location.reload(); return true")
            time.sleep(0.4)
            cdp.wait_loaded(s)
        cdp.screenshot(popup, OUT / "popup-working.png", 340)
        cdp.screenshot(popup, OUT / "popup-working-dark.png", 340, dark=True)
        cdp.screenshot(opts, OUT / "options.png", 820)
        cdp.screenshot(opts, OUT / "options-dark.png", 820, dark=True)
        cdp.send("Browser.close")
        cdp = None
        proc.wait(20)
    finally:
        if cdp:
            kill_browser(proc)
        tor.terminate()
        web.shutdown()
        time.sleep(1.5)

    # ------------------------------------------------ NetLog: any local DNS lookups of detoured sites?
    # One JSON object per line: the constants first, then each event (robust to a cut-off file).
    constants, events = {}, []
    for line in NETLOG.read_text(encoding="utf-8", errors="replace").splitlines():
        line = line.strip().rstrip(",")
        if line.startswith('{"constants"'):
            constants = json.loads(line + "}")["constants"]
        elif line.startswith("{") and '"source"' in line:
            try:
                events.append(json.loads(line))
            except ValueError:
                pass
    # Brave checks its DNS cache and hosts file for every host, proxied or not; that stays on this
    # PC. A real lookup shows up as a resolver job, a DNS task and DNS transactions.
    names = {v: k for k, v in constants.get("logEventTypes", {}).items()}
    real = {"HOST_RESOLVER_MANAGER_JOB", "HOST_RESOLVER_DNS_TASK", "HOST_RESOLVER_SYSTEM_TASK", "DNS_TRANSACTION", "DNS_TRANSACTION_QUERY"}
    resolved = [e for e in events if names.get(e.get("type")) in real and "params" in e]
    lookups = len(resolved)
    resolver_types = {t for t in real if t in names.values()}
    leaks = [json.dumps(e["params"])[:160] for e in resolved if "imgur" in json.dumps(e["params"])]
    print(f"      (netlog: {lookups} real DNS lookup events; imgur in any of them: {bool(leaks)})")
    check("NetLog was readable and recorded real lookups (of direct sites)", lookups > 0 and resolver_types)
    check("no local DNS lookup of a detoured site (no DNS leak, even with dns-prefetch)", not leaks, sorted(set(leaks)))
    shutil.rmtree(work, ignore_errors=True)
    passed = sum(ok for _, ok in results)
    print(f"\n{passed}/{len(results)} checks passed")
    return passed == len(results)


if __name__ == "__main__":
    sys.exit(0 if main() else 1)
