"""Makes the zip to upload to the Chrome Web Store (or Edge Add-ons).

    python tools/package.py

Writes dist/detour-<version>.zip with the contents of extension/, minus the manifest's "key"
(it only keeps the ID stable when Detour is loaded unpacked; the store gives it its own ID) and
minus stray files such as .DS_Store. Fails if the manifest asks for anything unexpected, so a
permission can't slip into a release unnoticed.
"""

import json
import sys
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
EXT = ROOT / "extension"
DIST = ROOT / "dist"

# What Detour may ask for. Changing these needs a matching justification in STORE.md and SECURITY.md.
PERMISSIONS = {"proxy", "storage", "webRequest", "webRequestAuthProvider", "declarativeNetRequestWithHostAccess", "contextMenus", "alarms"}
HOSTS = {"<all_urls>"}
JUNK = {".DS_Store", "Thumbs.db", "desktop.ini"}


def main():
    manifest = json.loads((EXT / "manifest.json").read_text(encoding="utf-8"))
    problems = []
    if set(manifest.get("permissions", [])) != PERMISSIONS:
        problems.append(f"permissions changed: {sorted(set(manifest.get('permissions', [])) ^ PERMISSIONS)}")
    if set(manifest.get("host_permissions", [])) != HOSTS:
        problems.append(f"host permissions changed: {manifest.get('host_permissions')}")
    for key in ("optional_permissions", "optional_host_permissions", "content_scripts", "web_accessible_resources", "externally_connectable", "content_security_policy"):
        if key in manifest:
            problems.append(f"unexpected {key}")
    if len(manifest.get("description", "")) > 132:
        problems.append("description is longer than 132 characters")
    if problems:
        sys.exit("Not packaging: " + "; ".join(problems))

    manifest.pop("key", None)
    version = manifest["version"]
    DIST.mkdir(exist_ok=True)
    out = DIST / f"detour-{version}.zip"
    with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z:
        z.writestr("manifest.json", json.dumps(manifest, indent=2, ensure_ascii=False) + "\n")
        for path in sorted(EXT.rglob("*")):
            if path.is_file() and path.name != "manifest.json" and path.name not in JUNK and not path.name.startswith("."):
                z.write(path, path.relative_to(EXT).as_posix())
    print(f"Wrote {out} ({out.stat().st_size // 1024} KB)")


if __name__ == "__main__":
    main()
