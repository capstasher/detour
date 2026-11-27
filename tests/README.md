# Tests

The tests run on Windows, macOS and Linux. GitHub Actions runs them on all three for every push
(`.github/workflows/tests.yml`). They load a copy of the extension into a throwaway headless
browser profile. That copy looks for exits on test ports (27344–27351) instead of the real ones,
so the tests never see or touch proxies you actually use.

## What you need

- **Python 3.10 or later**, and `python -m pip install websockets`.
- **A browser that loads unpacked extensions from the command line:** Brave, Chromium or
  [Chrome for Testing](https://googlechromelabs.github.io/chrome-for-testing/). (Branded Google
  Chrome no longer does.)
  - It's found by itself in the usual places. Otherwise, set `DETOUR_BROWSER` to its path. On
    macOS, use the path inside the app bundle (`…/Google Chrome for Testing.app/Contents/MacOS/…`):
    Chrome's helper processes don't start when the `.app` folder has been renamed.
  - Where Chromium's sandbox isn't available (some containers and CI machines), set
    `DETOUR_BROWSER_ARGS=--no-sandbox`.
- **Tor**, on the PATH (`apt install tor`, `brew install tor`), or set `DETOUR_TOR` to it. On
  Windows without either, the tests download the pinned Tor build into `tests/.cache` once, after
  checking its SHA-256.

## Extension: `e2e/run_e2e.py`

```
python tests/e2e/run_e2e.py
```

Checks the following against local test proxies and a real Tor client:

- routing, and routing each site through its own country's exits (failing closed when a country
  has none)
- fallback between exits, including a tunnel that silently dies
- exit checks, Find Tor and Find exits on this PC
- the HTTPS upgrade
- proxy logins
- the fail-closed behaviour
- settings migration

It also reads the browser's NetLog to confirm detoured sites are never looked up with your normal
DNS. Screenshots go to `tests/e2e/out/`.

- **Ports:**
  - `27344`–`27351` (where the test copy looks for exits; test exits on `27345`–`27347`)
  - `18081` (test web server)
  - `18083` (test HTTP proxy)
  - `9339` (browser debugging)

### Imgur and Tor

Imgur turns some Tor exit relays away with *429 Too Many Requests*, especially after a lot of
test runs. If the Tor check fails with 429s, that's Imgur, not Detour: wait a while and run it
again. On GitHub Actions those two checks are reported as SKIP instead of failing.

Imgur also refuses any request whose Referer is `http://127.0.0.1`, so the test pages send no
Referer.

## Settings page: `e2e/ui_check.py`

```
python tests/e2e/ui_check.py
```

Drives the settings page's own controls:

- adding a proxy, and its warnings for plain HTTP and other unencrypted proxies
- refusing bad hosts
- reordering and removing exits
- adding sites and choosing their countries
- what Find Tor says when Tor isn't running
