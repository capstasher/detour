# Tests

All of them run on Windows. They leave your real Detour install, Startup folder, Start menu,
Apps list and the browsers' registration of Detour's helper alone, and they check that they did.

## Extension: `e2e/run_e2e.py`

Loads a copy of the extension into a throwaway headless Brave profile, and checks the following
against local test proxies and a real Tor client. The copy can't touch a real Detour install on
this PC: it has no fixed ID, so Detour's helper won't answer it, and "Find exits on this PC" looks
at test ports instead of your exits' ports.

- routing, and routing each site through its own country's exits (and failing closed when a
  country has none)
- fallback between exits, including a tunnel that silently dies
- exit checks and "Find exits on this PC"
- the HTTPS upgrade
- proxy logins
- the fail-closed behaviour
- settings migration

It also reads Brave's NetLog to confirm detoured sites are never looked up with your normal DNS.
`e2e/ui_check.py` drives the settings page's own controls. `e2e/helper_check.py` checks the whole
path from the settings page to Detour's helper: it registers a sandbox helper the way setup does,
loads the real extension, adds an exit from a WireGuard file and removes it again, then puts the
browsers' registration back as it was.

```
python -m pip install websockets
python tests/e2e/run_e2e.py
python tests/e2e/ui_check.py
python tests/e2e/helper_check.py
```

- **Ports:**
  - `27344`–`27351` (where the test copy looks for exits; test exits on `27345`–`27347`)
  - `26440` (helper_check's sandbox exit)
  - `18081` (test web server)
  - `18083` (test HTTP proxy)
  - `9339` (Brave debugging)
- **Brave location:** set `DETOUR_BRAVE` if Brave isn't in the default place.
- **Tor:** the pinned Tor build is downloaded once into `tests/.cache`, after its SHA-256 is
  checked.
- **Screenshots** go to `tests/e2e/out/`.

### Imgur and Tor

Imgur turns some Tor exit relays away with *429 Too Many Requests*, especially after a lot of
test runs. If the Tor check fails with 429s, that's Imgur, not Detour: wait a while and run it
again.

Imgur also refuses any request whose Referer is `http://127.0.0.1`, so the test pages send no
Referer.

## Windows setup: `setup/run-setup-tests.ps1`

```
powershell -ExecutionPolicy Bypass -File tests\setup\run-setup-tests.ps1
```

1. **Unit tests** dot-source `setup/detour-setup.ps1` and check:
   - how WireGuard files are cleaned up and validated
   - zip handling
   - the launcher
   - the NordVPN flow, against a stand-in API on `127.0.0.1:18777`
2. **Helper tests** (`test_helper.ps1`) talk to `setup/detour-helper.ps1` the way a browser does,
   once through its `.cmd` launcher, against a sandbox install on ports `26420+`. They add exits
   from text, a downloaded file, NordVPN (stand-in API) and Tor, and check that:
   - it refuses files in its own folder, network paths, other file types and odd tokens
   - its replies never contain a private key
   - it removes and restarts single exits, leaving the others running
   - a garbled message gets an error and it stops
3. **The integration run** installs into `%TEMP%\detour-tests\…` on ports `26344+`. It:
   - downloads the pinned wireproxy and Tor and checks their hashes
   - starts a WireGuard exit (to a server that doesn't exist) and a real Tor exit
   - checks that Imgur loads through Tor and that no browsing logs are written
   - checks the install folder's permissions
   - removes an exit, uninstalls, and upgrades a copy of a Detour 1.0 install

Add `-UnitOnly` to run only the unit tests (no downloads).
