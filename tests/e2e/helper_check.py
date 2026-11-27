"""Checks the whole path from Detour's settings page to its Windows helper, in headless Brave:
Brave finds the helper through the registry (registered by Detour setup's own Register-Helper),
starts it for the real extension ID, and the page adds an exit from a WireGuard file and removes
it again. Uses a sandbox install in %TEMP%\\detour-tests on ports 26440+. Whatever the browsers'
registry entries for the helper were before (your real install, or nothing) is put back after.

    python tests/e2e/helper_check.py
"""
import json
import shutil
import socket
import subprocess
import sys
import tempfile
import time
import winreg
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import run_e2e as e2e  # noqa: E402

EXT_ID = "miikagepjppgohmcaaacildfndpmhooa"
FIRST_PORT = 26440
KEYS = [rf"Software\{b}\NativeMessagingHosts\com.detour.helper" for b in (r"Google\Chrome", r"Microsoft\Edge", "Chromium")]
SANDBOX = Path(tempfile.gettempdir()) / "detour-tests" / "browser-helper"
CONFIG = """[Interface]
PrivateKey = td0onzPFO7fkAvAAWy9D5pySyNa9rrAbBhFEiL7I5G8=
Address = 10.2.0.2/32
DNS = 10.2.0.1

[Peer]
PublicKey = oRcXzehVdTka0vN2uhBAQJr2y9cvjzdxgT68Iv/iPGM=
AllowedIPs = 0.0.0.0/0
Endpoint = 192.0.2.10:51820
"""
POWERSHELL = r"C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe"

ok = []


def check(name, cond, detail=""):
    ok.append(bool(cond))
    print(("PASS  " if cond else "FAIL  ") + name + (f"  [{detail}]" if detail else ""))


def read_key(path):
    try:
        with winreg.OpenKey(winreg.HKEY_CURRENT_USER, path) as k:
            return winreg.QueryValue(k, None)
    except OSError:
        return None


def restore_key(path, value):
    if value is None:
        try:
            winreg.DeleteKey(winreg.HKEY_CURRENT_USER, path)
        except OSError:
            pass
    else:
        winreg.SetValue(winreg.HKEY_CURRENT_USER, path, winreg.REG_SZ, value)


def port_open(port):
    with socket.socket() as s:
        s.settimeout(1)
        return s.connect_ex(("127.0.0.1", port)) == 0


def powershell(script):
    return subprocess.run([POWERSHELL, "-NoProfile", "-ExecutionPolicy", "Bypass", "-Command", script], capture_output=True, text=True, timeout=120)


def stop_sandbox_exits():
    powershell(f"""Get-CimInstance Win32_Process -Filter "Name = 'wireproxy.exe' OR Name = 'tor.exe'" |
        Where-Object {{ $_.ExecutablePath -like '*\\detour-tests\\browser-helper\\*' }} | ForEach-Object {{ Stop-Process -Id $_.ProcessId -Force }}""")


saved = {k: read_key(k) for k in KEYS}
shutil.rmtree(SANDBOX, ignore_errors=True)
shutil.copytree(e2e.ROOT / "setup", SANDBOX / "setup")
(SANDBOX / "detour.json").write_text(json.dumps({"version": "1.2.0", "firstPort": FIRST_PORT, "exits": []}), encoding="utf-8")
conf = Path(tempfile.mkdtemp(prefix="detour-helper-check-")) / "us-test-1.conf"
conf.write_text(CONFIG, encoding="utf-8")
profile = Path(tempfile.mkdtemp(prefix="detour-helper-profile-"))
proc = None
try:
    r = powershell(f". '{SANDBOX / 'setup' / 'detour-setup.ps1'}' -InstallDir '{SANDBOX}' -FirstPort {FIRST_PORT}; Register-Helper")
    check("Register-Helper registers the helper for the browsers", all((read_key(k) or "").startswith(str(SANDBOX)) for k in KEYS), r.stderr[-300:])
    manifest = json.loads((SANDBOX / "setup" / "com.detour.helper.json").read_text(encoding="utf-8"))
    check("...only for Detour's own extension ID", manifest["allowed_origins"] == [f"chrome-extension://{EXT_ID}/"] and manifest["path"].endswith("detour-helper.cmd"), manifest)

    # The real extension folder, with its fixed ID.
    proc = subprocess.Popen([e2e.BRAVE, "--headless=new", f"--user-data-dir={profile}", f"--remote-debugging-port={e2e.CDP_PORT}",
                             f"--load-extension={e2e.EXT}", f"--disable-extensions-except={e2e.EXT}", "--disable-features=DisableLoadExtensionCommandLineSwitch",
                             "--no-first-run", "--no-default-browser-check", "--disable-component-update", "about:blank"],
                            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    cdp = e2e.CDP(e2e.wait_for_cdp())
    ext = None
    for _ in range(50):
        ext = next((t["url"].split("/")[2] for t in cdp.send("Target.getTargets")["targetInfos"] if t["type"] == "service_worker"), None)
        if ext:
            break
        time.sleep(0.2)
    check("the extension loads with its fixed ID", ext == EXT_ID, ext)
    o = cdp.open(f"chrome-extension://{EXT_ID}/options.html")
    cdp.wait_loaded(o)
    cdp.send("Page.enable", {}, o)
    shown = False
    for _ in range(40):
        shown = cdp.ev(o, "return !document.getElementById('add-panel').hidden && !document.getElementById('add-flow').hidden")
        if shown:
            break
        time.sleep(0.5)
    check("the settings page finds the helper and, with no exits yet, opens Add exits", shown)
    e2e.OUT.mkdir(exist_ok=True)
    cdp.screenshot(o, e2e.OUT / "add-exits.png", 820)
    cdp.ev(o, "[...document.querySelectorAll('#providers .preset')].find((b) => b.textContent.includes('Proton')).click(); return 1")
    time.sleep(0.3)
    cdp.screenshot(o, e2e.OUT / "add-exits-proton.png", 820)
    cdp.ev(o, "[...document.querySelectorAll('#providers .preset')].find((b) => b.textContent.includes('NordVPN')).click(); return 1")
    time.sleep(0.3)
    cdp.screenshot(o, e2e.OUT / "add-exits-nordvpn.png", 820)

    # "Another VPN" -> Choose a file
    cdp.ev(o, "[...document.querySelectorAll('#providers .preset')].find((b) => b.textContent.includes('Another VPN')).click(); return 1")
    time.sleep(0.3)
    doc = cdp.send("DOM.getDocument", {}, o)["root"]["nodeId"]
    node = cdp.send("DOM.querySelector", {"nodeId": doc, "selector": "#provider-steps input[type=file]"}, o)["nodeId"]
    cdp.send("DOM.setFileInputFiles", {"nodeId": node, "files": [str(conf)]}, o)
    exits = []
    for _ in range(120):
        exits = cdp.ev(o, "return (await chrome.storage.local.get('settings')).settings?.exits || []")
        if any(e["port"] == FIRST_PORT for e in exits):
            break
        time.sleep(0.5)
    added = next((e for e in exits if e["port"] == FIRST_PORT), None)
    status_text = cdp.ev(o, "return document.getElementById('add-status').textContent")
    check("choosing a WireGuard file adds an exit through the helper", added and added["managed"] and added["label"] == "WireGuard us-test-1" and added["country"] == "US", f"{added} / {status_text[:120]}")
    check("...which the helper starts on this PC", port_open(FIRST_PORT) and (SANDBOX / "exits" / "1" / "wireguard.conf").exists())
    time.sleep(2)  # let the first check of the new exit finish
    cdp.screenshot(o, e2e.OUT / "add-exits-added.png", 820)

    # Remove it with the x button, accepting the "are you sure" question.
    cdp.events.clear()
    cdp.ev(o, "setTimeout(() => document.querySelector('[aria-label=\"Remove exit 1\"]').click(), 50); return 1")
    dialog = None
    for _ in range(40):
        cdp.pump(0.25)
        dialog = next((e for e in cdp.events if e.get("method") == "Page.javascriptDialogOpening"), None)
        if dialog:
            break
    check("removing a helper exit asks first", dialog and "deleted from this PC" in dialog["params"]["message"], dialog and dialog["params"]["message"])
    if dialog:
        cdp.send("Page.handleJavaScriptDialog", {"accept": True}, o)
    gone = False
    for _ in range(60):
        exits = cdp.ev(o, "return (await chrome.storage.local.get('settings')).settings?.exits || []")
        if not any(e["port"] == FIRST_PORT for e in exits) and not (SANDBOX / "exits" / "1").exists():
            gone = True
            break
        time.sleep(0.5)
    check("...then the helper stops it and deletes it, and the list drops it", gone and not port_open(FIRST_PORT))
    cdp.send("Browser.close")
    proc.wait(15)
    proc = None
finally:
    if proc:
        subprocess.run(["taskkill", "/T", "/F", "/PID", str(proc.pid)], capture_output=True)
    stop_sandbox_exits()
    for k, v in saved.items():
        restore_key(k, v)
    time.sleep(1)
    shutil.rmtree(profile, ignore_errors=True)
    shutil.rmtree(conf.parent, ignore_errors=True)
    shutil.rmtree(SANDBOX, ignore_errors=True)

check("the browsers' registration is back as it was", all(read_key(k) == v for k, v in saved.items()), {k.split('\\')[1]: read_key(k) for k in KEYS})
print(f"{sum(ok)}/{len(ok)} helper-in-browser checks passed")
sys.exit(0 if all(ok) else 1)
