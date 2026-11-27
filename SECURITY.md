# Security

Detour exists to get around country blocks, so it shouldn't make you less safe while doing it.
This page covers:

- what Detour protects against, and what it doesn't
- what the security reviews for versions 1.1 and 1.2 found and changed
- the limits that remain

## What Detour does and doesn't protect

**It does:**

- **Detoured sites appear to come from your exit's country.** You choose which sites; Imgur is on
  the list by default.
- **It fails closed.** If every exit for a site's country is down, or the country has no exits,
  the site fails instead of quietly loading directly. Loading it directly anyway is an option you
  have to turn on. The PAC script is set as *mandatory*, so if Brave ever couldn't run it,
  requests fail rather than go out directly.
- **Detoured sites are looked up at the exit, not by your normal DNS server.** Your ISP doesn't
  see those lookups. This was checked in Brave's network log, including pages that use
  `dns-prefetch` and `preconnect` hints.
- **Detoured sites always use HTTPS.** Neither your VPN provider nor a Tor relay can read or alter
  what you load from them.

**It doesn't:**

- **Make you anonymous.** A detoured page's third-party content (fonts, ads, other CDNs) loads
  directly unless you detour those sites too, so they and the page can still learn your real IP.
  Use Tor Browser for anonymity.
- **Hide which sites you detour from your exit.** Your VPN provider, or the Tor exit relay, sees
  the host names (for example `i.imgur.com`) but not the content.
- **Change anything for sites that aren't on your list.**

## Review of version 1.2

Version 1.2 lets the extension set up exits itself, through a helper that browsers start with
*native messaging*, and routes each site through exits in its own country.

| Found or decided | Risk | Change | Checked by |
| --- | --- | --- | --- |
| A local program that browsers can start on the extension's behalf | New attack surface on the PC | Browsers start it only for Detour's extension ID (the registration's `allowed_origins`). It accepts a fixed list of requests (add from a file or text, NordVPN, Tor, remove, restart) and never runs anything it's sent. WireGuard files go through the same clean-up as setup's | helper test, browser test |
| The helper reads WireGuard files the browser downloaded | A helper that reads files by path could be pointed at other files | Only `.conf` and `.zip` files, only local paths (no network paths), never inside Detour's own folder (whether the path is given in short 8.3 or long form). It never sends contents back | helper test |
| Private keys and the helper's replies | A key could end up in the browser | Replies never include file contents or keys, and anything shaped like a WireGuard key is blanked from them as well | helper test |
| Stray output on the helper's stdout | Would garble messages | The helper writes the stream itself and discards everything else; its launcher is silent (`@echo off`). A message that isn't valid gets an error and the helper stops | helper test |
| NordVPN token typed into the settings page | A credential passes through the browser | Password field, sent to the helper once over native messaging (never on a command line), checked for shape, used once, never saved | helper test (stand-in API) |
| Two changes at once (two browser windows) | Could corrupt the exit list | One request at a time, across helper processes (a named mutex) | review |
| Fixed extension ID (`key` in `manifest.json`) | Anyone can load an unpacked copy with the same ID in developer mode | Such a copy can only ask the helper to add, start or remove exits, which any program running as you can do anyway; it can't read keys or files through it | review |
| Sites set to a country with no exit | Could fall through to a direct connection | Routed to a local port nothing listens on, so they fail (unless direct fallback is on); the popup says why | e2e test |
| Access to downloads | Download history | Optional permission, asked for only when you use "pick up my download". Used only while waiting, for `.conf`/`.zip` files whose download started after you clicked. The picked-up file is deleted afterwards (it holds your key) unless you untick that | review |
| Adding an exit restarted every exit | Interrupted the others mid-page | The launcher can start a single exit | helper test |
| Dual-stack (IPv4 and IPv6) PCs | An exit that doesn't detour was reported as "in your own country" instead of "your own IP" | Checks you start ask directly over IPv4 and IPv6 and compare with both | e2e test |
| Tests and a real install | Tests could talk to your real helper | Browser tests load a copy of the extension without the fixed ID; the one test that needs the helper registers a sandbox and puts your registration back | browser test |

## Review of version 1.1

### Browser extension

| Found | Risk | Change | Checked by |
| --- | --- | --- | --- |
| PAC script wasn't marked mandatory | If Brave failed to load it, detoured sites would silently go direct | `mandatory: true`: fails closed | e2e test |
| SOCKS4 proxy type offered | Brave resolves names itself for SOCKS4, leaking detoured sites to your normal DNS server | SOCKS4 removed; old settings using it are dropped | e2e test |
| Plain `http://` requests to detoured sites | The exit (VPN or Tor relay) could read or change them | Session rule upgrades them to HTTPS before they leave | e2e test |
| HTTP proxies with a password | Basic auth crosses the network in clear text | Warning when adding one, and on its row in settings | – |
| Messages to the background worker | Any extension page could ask for status or start checks | Only Detour's own pages are answered | review |
| Status codes' reason phrases shown in the popup | A site could put misleading text in Detour's popup | Cut to 80 printable characters and shown as a quote | e2e test |
| Proxy logins matched by host only | Credentials could be offered to a different port on that host | Matched by host **and** port, only for proxy (407) challenges | e2e test |
| Shared suffixes accepted as sites (`co.uk`, `github.io`) | One typo would route thousands of unrelated sites through the exit | Rejected | review |
| Exit checks carried a `?detour=` marker, and every check paired a direct request with requests through each exit | Cloudflare could link your real IP and your VPN IPs, and tell they were Detour checks | Marker removed; background checks no longer make the direct request (only the ones you start do) | review |
| Brave falls back to the next exit silently | A dead exit kept costing a 30-second wait on some requests | Slow or failed detoured requests trigger a check; routine checks every 10 minutes with fallbacks | e2e test |

Still true, and re-checked:

- Passwords never leave the background worker (the settings page and popup only get "has a login").
- The extension has no content scripts, no web-accessible resources and no remote code.
- Its pages use the default Manifest V3 content security policy and never insert HTML from data.

### Windows setup

| Found | Risk | Change | Checked by |
| --- | --- | --- | --- |
| wireproxy logs `Resolving address for <site>` for every lookup, and 1.0 saved that to `wireproxy.log` | A list of sites you detoured, sitting on disk | Exits run with no log file at all; upgrading deletes the old log | integration test |
| WireGuard files without a `DNS =` line | wireproxy then looks sites up with your normal DNS, outside the VPN | Setup adds a DNS server that's reached through the tunnel | unit test |
| wireproxy downloaded as "latest", checked only against that same release's checksum file | A compromised release would be installed without question | wireproxy and Tor are pinned: version, archive SHA-256 and executable SHA-256 are written into the script. Tor's hashes were checked against the Tor Browser Developers signing key | integration test |
| WireGuard files copied as-is | `PostUp`/`PreUp` script lines are code (wireproxy ignores them, but other tools might not) | Only the keys wireproxy needs are kept | unit test |
| Downloaded WireGuard files left in Downloads | Extra copies of your private key | Setup offers to delete them once imported | – |
| A custom install folder (for example `C:\Detour`) is writable by other accounts on the PC | Another account could replace wireproxy and have it run as you at sign-in | The install folder is locked to you, SYSTEM and Administrators; setup refuses to take over a folder with other files | integration test |
| The 1.0 launcher ran wireproxy through `cmd /c` with full paths | Paths with `%` or `&` (possible in Windows user names) could break or change the command | Programs are started directly, with no shell | unit test |
| Uninstall removed shortcuts by name | A copy installed elsewhere could remove the real one's shortcuts | Only shortcuts and the Apps entry that point into the install folder are touched | integration test |
| NordVPN access token | A credential | Typed hidden, sent once to `api.nordvpn.com` over HTTPS, never saved or logged | unit test (mock API) |
| Tor | – | Client only, no control port, SOCKS listener on 127.0.0.1, never exits in your own country, notice-level log only (Tor removes addresses from it) | integration test |

## Known limits

- **Local exits have no password.** They listen on `127.0.0.1` without authentication, because
  Brave can't log in to SOCKS5 proxies. Other programs and other Windows accounts on the same PC
  could use them, or could start their own proxy on a port first. They still can't read HTTPS
  content. Don't use Detour on a PC shared with accounts you don't trust.
- **Proxy passwords are stored unencrypted** in the browser's extension storage on your PC.
  Extensions have no access to the system keychain. Exits from Detour setup need no password.
- **Your WireGuard private keys** are in `%LOCALAPPDATA%\Detour\exits\<n>\wireguard.conf`, which
  only you, SYSTEM and Administrators can read. If you delete a device in your VPN account, remove
  that exit too.
- **The helper runs as you.** It can only do what its requests allow, but any program already
  running as you could start it too (or do the same work itself). It adds nothing an attacker on
  your account couldn't already do.
- **Which browsers find the helper.** Brave, Chrome, Vivaldi and Opera read Chrome's list of
  native messaging helpers; Edge and Chromium have their own, and setup registers all three. Only
  Brave has been tested.
- **No automatic updates while Detour is installed in developer mode.** Pinned wireproxy and Tor
  builds also don't update themselves. Security fixes need a new Detour release; once it's in the
  Chrome Web Store, the extension updates itself.
- **VBScript.** Exits start hidden through a small VBScript, and Microsoft plans to remove
  VBScript from Windows eventually. A future release needs another way to do this.
- **Permissions.** The extension asks for "read and change all your data on all websites" (the
  `proxy` permission alone implies it). The table below says what each permission is for.

| Permission | Used for |
| --- | --- |
| `proxy` | Routing only the listed sites through your exits |
| `webRequest`, host access to all sites | Seeing which requests were detoured, blocked (451 / reason phrase), refused or failed, and spotting slow ones. URLs and status codes only, never page content |
| `webRequestAuthProvider` | Answering your own proxy's login prompt |
| `declarativeNetRequestWithHostAccess` | Upgrading detoured sites to HTTPS |
| `storage` | Your settings (on this device only) |
| `contextMenus` | "Route this site through Detour" |
| `alarms` | Re-checking exits every few minutes |
| `nativeMessaging` | Asking Detour's Windows helper to add, start and remove exits |
| `downloads` (optional, asked for when used) | Picking up the WireGuard file you download from your VPN, and deleting that copy afterwards |

## Reporting a problem

Please report security issues privately, not in a public issue: on the GitHub repository's
**Security** tab, choose **Report a vulnerability**.
