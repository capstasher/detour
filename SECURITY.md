# Security

Detour exists to get around country blocks, so it shouldn't make you less safe while doing it.
This page covers:

- what Detour protects against, and what it doesn't
- what the security reviews found and changed
- the limits that remain
- what each permission is for

## What Detour does and doesn't protect

**It does:**

- **Detoured sites appear to come from your exit's country.** You choose which sites, and which
  country each one uses. Imgur is on the list by default.
- **It fails closed.** If every exit for a site's country is down, or the country has no exits,
  the site fails instead of quietly loading directly. Loading it directly anyway is an option you
  have to turn on. The PAC script is set as *mandatory*, so if the browser ever couldn't run it,
  requests fail rather than go out directly.
- **Detoured sites are looked up at the exit, not by your normal DNS server.** Your ISP doesn't
  see those lookups. This is checked in the browser's network log, including pages that use
  `dns-prefetch` and `preconnect` hints.
- **Detoured sites always use HTTPS.** Neither the proxy's operator nor a Tor relay can read or
  alter what you load from them.

**It doesn't:**

- **Make you anonymous.** A detoured page's third-party content (fonts, ads, other CDNs) loads
  directly unless you detour those sites too, so they and the page can still learn your real IP.
  WebRTC, used for calls, doesn't go through proxies either. Use Tor Browser for anonymity.
- **Hide which sites you detour from your exit.** The proxy's operator, or the Tor exit relay,
  sees the host names (for example `i.imgur.com`) but not the content.
- **Hide site names on the way to an unencrypted proxy.** With a SOCKS5 or plain-HTTP proxy on
  another computer, your network sees the names of the sites you send through it. Detour warns
  about this when you add one and on its row in settings; HTTPS proxies don't have the problem.
- **Change anything for sites that aren't on your list.**

## Review of version 2.0

Version 2.0 is the extension alone, with nothing to install. This review prepared it for the
Chrome Web Store.

| Found or decided | Risk | Change | Checked by |
| --- | --- | --- | --- |
| Version 1 shipped a Windows installer and a native helper the extension talked to | A local program the browser could start was extra attack surface, and Windows-only | Removed. No native messaging, no downloads access, no programs on your computer | review |
| Permissions | Unused permissions are risk without benefit | `nativeMessaging` and the optional `downloads` are gone; every remaining permission is listed below with what it's for | review |
| SOCKS5 and plain-HTTP proxies on other computers | Your network sees the names of the sites sent through them | Warned about when adding one and on its row in settings | UI test |
| "Find exits on this PC" scanned local ports by itself on first visit | Surprising background activity | Only runs when you click it (or Find Tor). It only ever connects to `127.0.0.1`, on a fixed list of ports | review |
| Two scans at once (two settings tabs) | The later scan undid changes made in between | A running scan is shared | e2e test |
| Dual-stack (IPv4 and IPv6) computers | An exit that doesn't detour was reported as "in your own country" instead of "your own IP" | Checks you start ask directly over IPv4 and IPv6 and compare with both | e2e test |
| The `key` in `manifest.json` | None in use, but it fixes the ID | Kept for unpacked development only; `tools/package.py` leaves it out of the store zip | review |
| Tests | Tests could have used or changed the proxies you really use | The tests' copy of the extension only looks at test ports | e2e test |

Re-checked for 2.0:

- **Passwords never leave the background worker.** The settings page and popup only get "has a
  login". Proxy logins are only ever sent in answer to that proxy's own login request (a 407),
  matched by host and port, never to a website.
- **Nothing runs that isn't in the package.** No remote code, no `eval`, no content scripts, no
  web-accessible resources, and pages never insert HTML from data.
- **Only Detour's own pages can talk to its background worker.** There's no
  `externally_connectable`.
- **The only requests Detour makes itself** are exit checks to Cloudflare's `/cdn-cgi/trace`
  (on the fixed hosts listed in [PRIVACY.md](PRIVACY.md)) and, when you click Find exits on this
  PC or Find Tor, checks through proxies on `127.0.0.1`.
- **Settings stay on this device.** They're in the browser's local extension storage, not synced
  to your account. Per-tab notes are kept in memory and cleared when the browser closes.
- **Everything that reaches the PAC script is checked.** Site names are cut down to plain host
  names, and proxy hosts and ports are validated, so nothing can add routes such as `DIRECT`.

## Review of version 1.1

| Found | Risk | Change | Checked by |
| --- | --- | --- | --- |
| PAC script wasn't marked mandatory | If the browser failed to load it, detoured sites would silently go direct | `mandatory: true`: fails closed | e2e test |
| SOCKS4 proxy type offered | The browser resolves names itself for SOCKS4, leaking detoured sites to your normal DNS server | SOCKS4 removed; old settings using it are dropped | e2e test |
| Plain `http://` requests to detoured sites | The exit (proxy or Tor relay) could read or change them | Session rule upgrades them to HTTPS before they leave | e2e test |
| HTTP proxies with a password | Basic auth crosses the network in clear text | Warning when adding one, and on its row in settings | UI test |
| Messages to the background worker | Any extension page could ask for status or start checks | Only Detour's own pages are answered | review |
| Status codes' reason phrases shown in the popup | A site could put misleading text in Detour's popup | Cut to 80 printable characters and shown as a quote | e2e test |
| Proxy logins matched by host only | Credentials could be offered to a different port on that host | Matched by host **and** port, only for proxy (407) challenges | e2e test |
| Shared suffixes accepted as sites (`co.uk`, `github.io`) | One typo would route thousands of unrelated sites through the exit | Rejected | UI test |
| Exit checks carried a `?detour=` marker, and every check paired a direct request with requests through each exit | Cloudflare could link your real IP and your exits' IPs, and tell they were Detour checks | Marker removed; background checks no longer make the direct request (only the ones you start do) | review |
| The browser falls back to the next exit silently | A dead exit kept costing a 30-second wait on some requests | Slow or failed detoured requests trigger a check; routine checks every 10 minutes with fallbacks | e2e test |

## Known limits

- **Proxy passwords are stored unencrypted** in the browser's extension storage on your
  computer. Extensions have no access to the system keychain. They aren't synced anywhere.
- **Local proxies usually have no password.** A proxy on `127.0.0.1` (Tor Browser, an SSH tunnel,
  wireproxy) can be used by any program on the same computer. They still can't read HTTPS
  content. Don't run them on a computer shared with accounts you don't trust.
- **No automatic updates when loaded unpacked.** Security fixes need a new download; the Chrome
  Web Store version updates itself.

## Permissions

The browser shows "Read and change all your data on all websites" for Detour; the `proxy`
permission alone implies it. Detour never reads or changes page content.

| Permission | Used for |
| --- | --- |
| `proxy` | Routing only the listed sites through your exits (a PAC script) |
| `webRequest`, host access to all sites | Seeing which requests were detoured, blocked (HTTP 451 or a "not available in your country" status), refused or failed, and spotting slow ones. Host names, status codes and error codes only; never page content, and nothing leaves your computer |
| `webRequestAuthProvider` | Answering your own proxy's login request |
| `declarativeNetRequestWithHostAccess` | Upgrading detoured sites to HTTPS |
| `storage` | Your settings, on this device only |
| `contextMenus` | "Route this site through Detour" |
| `alarms` | Re-checking exits every few minutes |

## Reporting a problem

Please report security issues privately, not in a public issue: on the GitHub repository's
**Security** tab, choose **Report a vulnerability**.
