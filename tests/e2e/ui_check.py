"""Drives the settings page's own controls in headless Brave: adding a proxy (and its warnings),
refusing bad hosts, reordering and removing exits, adding sites and choosing their countries,
and what Add exits shows without Detour's helper.

    python tests/e2e/ui_check.py
"""
import json, shutil, subprocess, sys, tempfile, time
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parent))
import run_e2e as e2e  # noqa: E402

profile = Path(tempfile.mkdtemp(prefix="detour-ui-"))
ext_dir = e2e.extension_copy(profile.parent / f"{profile.name}-extension")
proc = subprocess.Popen([e2e.BRAVE, "--headless=new", f"--user-data-dir={profile}", f"--remote-debugging-port={e2e.CDP_PORT}",
    f"--load-extension={ext_dir}", f"--disable-extensions-except={ext_dir}", "--disable-features=DisableLoadExtensionCommandLineSwitch",
    "--no-first-run", "--no-default-browser-check", "--disable-component-update", "about:blank"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
ok = []
def check(name, cond, detail=""):
    ok.append(bool(cond)); print(("PASS  " if cond else "FAIL  ") + name + (f"  [{detail}]" if detail else ""))
try:
    cdp = e2e.CDP(e2e.wait_for_cdp())
    ext = None
    for _ in range(50):
        ext = next((t["url"].split("/")[2] for t in cdp.send("Target.getTargets")["targetInfos"] if t["type"] == "service_worker"), None)
        if ext: break
        time.sleep(0.2)
    o = cdp.open(f"chrome-extension://{ext}/options.html")
    cdp.wait_loaded(o)
    # Two exits of its own (outside the ports "Find exits on this PC" looks at, so its first-visit
    # scan leaves them alone), so the checks don't depend on what runs on this PC.
    seed = [{"scheme": "socks5", "host": "127.0.0.1", "port": p, "label": f"Test {p}"} for p in (27360, 27361)]
    cdp.ev(o, f"const s = (await chrome.storage.local.get('settings')).settings || {{}}; s.exits = [...{json.dumps(seed)}, ...(s.exits || [])]; await chrome.storage.local.set({{settings: s}}); return 1")
    time.sleep(1)
    time.sleep(3)  # first-visit scan
    exits = lambda: cdp.ev(o, "return (await chrome.storage.local.get('settings')).settings?.exits || []")
    before = len(exits())
    js = """
      document.getElementById('add-toggle').click();
      const set = (id, v) => { const el = document.getElementById(id); el.value = v; el.dispatchEvent(new Event('input')); };
      document.getElementById('scheme').value = 'http'; document.getElementById('scheme').dispatchEvent(new Event('input'));
      set('host', 'proxy.example.net'); set('port', '8080'); set('username', 'me'); set('password', 'pw');
      return !document.getElementById('clear-warning').hidden;"""
    check("plain-HTTP proxy with a password shows the unencrypted warning", cdp.ev(o, js))
    cdp.ev(o, "document.getElementById('scheme').value = 'https'; document.getElementById('scheme').dispatchEvent(new Event('input')); document.getElementById('add-exit').requestSubmit(); return 1")
    time.sleep(0.8)
    ex = exits()
    check("Add a proxy saves the exit with its login", len(ex) == before + 1 and ex[-1]["host"] == "proxy.example.net" and ex[-1]["port"] == 8080 and ex[-1]["username"] == "me" and ex[-1]["scheme"] == "https", ex[-1] if ex else None)
    cdp.ev(o, "document.getElementById('add-toggle').click(); const h = document.getElementById('host'); h.value = 'bad host;DIRECT'; h.dispatchEvent(new Event('input')); document.getElementById('port').value = '80'; document.getElementById('add-exit').requestSubmit(); return 1")
    time.sleep(0.5)
    err = cdp.ev(o, "return document.getElementById('exit-error').textContent")
    check("a host with spaces or ';' is refused", "host name" in err and len(exits()) == before + 1, err)
    time.sleep(0.5)
    rows = cdp.ev(o, "return document.querySelectorAll('#exit-list .exit').length")
    check("exit list shows every exit", rows == len(exits()), rows)
    if rows >= 2:
        first = exits()[0]["port"]
        cdp.ev(o, "document.querySelectorAll('#exit-list .exit')[0].querySelector('[aria-label^=\"Move exit 1 down\"]').click(); return 1")
        time.sleep(0.8)
        check("moving an exit down changes the order", exits()[1]["port"] == first)
    n = len(exits())
    cdp.ev(o, f"document.querySelector('[aria-label=\"Remove exit {n}\"]').click(); return 1")
    time.sleep(0.8)
    check("removing an exit", len(exits()) == n - 1)
    cdp.ev(o, "const i = document.getElementById('add-input'); i.value = 'co.uk  https://Example.ORG/x github.io'; document.getElementById('add-form').requestSubmit(); return 1")
    time.sleep(0.8)
    doms = cdp.ev(o, "return (await chrome.storage.local.get('settings')).settings.domains")
    err = cdp.ev(o, "return document.getElementById('add-error').textContent")
    check("sites: URL normalised, shared suffixes refused with a message", "example.org" in doms and "co.uk" not in doms and "co.uk" in err and "github.io" in err, f"{doms} / {err}")
    stored = lambda: cdp.ev(o, "return (await chrome.storage.local.get('settings')).settings")  # noqa: E731
    # Antarctica: no exit anywhere will be there.
    cdp.ev(o, """const sel = document.querySelector('select[aria-label="Country for example.org"]');
      sel.value = 'AQ'; sel.dispatchEvent(new Event('change')); return 1""")
    time.sleep(0.8)
    check("sites: a site's country can be chosen", stored()["siteCountries"].get("example.org") == "AQ", stored()["siteCountries"])
    warn = cdp.ev(o, "return [...document.querySelectorAll('#domain-list li')].find((li) => li.textContent.includes('example.org'))?.textContent || ''")
    check("sites: a country without exits is pointed out", "No exit in Antarctica yet" in warn, warn[:50])
    cdp.ev(o, "const sel = document.getElementById('default-country'); sel.value = 'GB'; sel.dispatchEvent(new Event('change')); return 1")
    time.sleep(0.8)
    check("sites: the default country can be changed", stored()["defaultCountry"] == "GB", stored()["defaultCountry"])
    cdp.ev(o, "document.getElementById('add-open').click(); return 1")
    time.sleep(1.5)
    missing = cdp.ev(o, "return !document.getElementById('helper-missing').hidden && document.getElementById('add-flow').hidden")
    check("add exits: without the helper, it says how to install it", missing)
    cdp.send("Browser.close"); proc.wait(15)
finally:
    subprocess.run(["taskkill", "/T", "/F", "/PID", str(proc.pid)], capture_output=True)
    # Brave can hold on to the files for a moment after it closes.
    for path in (profile, Path(ext_dir)):
        for _ in range(20):
            shutil.rmtree(path, ignore_errors=True)
            if not path.exists():
                break
            time.sleep(0.5)
print(f"{sum(ok)}/{len(ok)} UI checks passed")
sys.exit(0 if all(ok) else 1)
