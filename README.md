# Detour

<p align="center"><img src="art/ukai-tan.png" width="380" alt="Ukai-tan, Detour's mascot, beside a traffic cone and a detour sign: a plush-doll girl with teal hair, a black-and-yellow striped eyepatch, an orange safety vest and yellow wellies"><br>
<sub>Ukai-tan (迂回たん), Detour's mascot. <i>Ukai</i> is Japanese for "detour".</sub></p>

A browser extension that sends only the sites you pick through an exit in another country.
Everything else connects normally. It was made for Imgur, which is blocked in the UK. Anyone
hotlinking an Imgur image then shows a big purple "not available in your country" box instead.
It works for any site that's blocked where you are, and each site can use a different country:
the United States for most things, say, and Japan for a site that only works in Japan.

Detour is one extension for Brave, Chrome, Edge, Vivaldi, Opera and other Chromium browsers, on
Windows, macOS and Linux alike. With Tor or a proxy there's nothing else to install. To use your
VPN's WireGuard file, you also run [wireproxy](#using-your-vpns-wireguard-file-wireproxy), a small
free program.

```
Browser ── imgur.com ─────────► United States: exit 1 ── a proxy from your VPN, US server ──► Imgur
  │                                            exit 2 ── another US proxy                    (fallback)
  ├───── a Japan-only site ───► Japan:         exit 3 ── a proxy in Japan
  ├───── sites set to "any" ──► anywhere:      exit 4 ── Tor Browser's connection
  └───── every other site ────► straight out, as normal
```

An **exit** is a proxy that Detour sends a site through, so the site sees you in the proxy's
country. Detour sends each listed site through the exits in that site's country, using the first
one that works. If it stops working, Detour moves on to the next. The rest of your browsing, and
the rest of your computer, isn't affected.

## Install

Detour will be in the Chrome Web Store. Until then, load it from this repository:

1. Download this repository (**Code → Download ZIP**) and unzip it somewhere it can stay.
2. Open your browser's extensions page: `brave://extensions`, `chrome://extensions`,
   `edge://extensions`, `vivaldi://extensions` or `opera://extensions`.
3. Turn on **Developer mode**, click **Load unpacked** and choose the `extension` folder.

Detour's settings open on **Add exits**.

## Adding exits

Browsers can't make VPN (WireGuard or OpenVPN) connections themselves, so Detour uses proxies.
In Detour's settings, click **Add exits** and choose where the exit comes from:

| Where from | What you do | Notes |
| --- | --- | --- |
| **Tor** (free, no account) | Open [Tor Browser](https://www.torproject.org/download/), connect, and click **Find Tor** | Keep Tor Browser open (minimised is fine). The Tor service on port 9050 works too. |
| **A proxy from your VPN or a proxy service** | Enter its address, port, username and password | Use HTTPS if it's offered. Browsers can't send a password to a SOCKS5 proxy. |
| **A proxy on this computer** | Start it, then click **Find exits on this PC** | For example an SSH tunnel, or wireproxy with a WireGuard file from your VPN (below) |

- **Countries.** Detour checks where each exit really comes out and labels it with that country.
- **Fallbacks.** Add two or three exits per country. If one stops working, Detour uses the next.
- **Up to 8 exits** in total.

### Using your VPN's WireGuard file (wireproxy)

Browsers can't open VPN connections themselves, so this route takes one small extra program:
[wireproxy](https://github.com/windtf/wireproxy). It turns a WireGuard file into a proxy on your
computer. It's free and open source, runs on Windows, macOS and Linux, needs no admin rights, and
leaves your computer's network settings alone.

1. **Make a folder** for the exit, and open a terminal in it.
2. **Get wireproxy.** Run these two commands (on Windows, type `curl.exe` rather than `curl`):
   ```
   curl -LO https://github.com/windtf/wireproxy/releases/latest/download/wireproxy_darwin_all.tar.gz
   tar -xf wireproxy_darwin_all.tar.gz
   ```
   That file is the one for macOS. On Windows, use `wireproxy_windows_amd64.tar.gz`. On Linux,
   use `wireproxy_linux_amd64.tar.gz`, or `wireproxy_linux_arm64.tar.gz` on ARM. With
   [Scoop](https://scoop.sh) on Windows, `scoop install wireproxy` works too. Getting it with `curl`
   also avoids macOS blocking it as a program from an unidentified developer, which can happen if
   you download it in a browser.
3. **Get a WireGuard file** from your VPN, for a server in the country you want, and save it in the
   folder. Proton VPN's free plan works: **Downloads → WireGuard configuration**.
4. **Make a file called `wireproxy.conf`** in the folder:
   ```
   WGConfig = ./your-vpn-file.conf

   [Socks5]
   BindAddress = 127.0.0.1:25344
   ```
5. **Run** `./wireproxy -s -c wireproxy.conf` (just `wireproxy -s -c wireproxy.conf` if Scoop
   installed it), then click **Find exits on this PC** in Detour.

- **Keep it running.** wireproxy works while its terminal is open. Start it again after you
  restart your computer.
- **More servers:** for the next one, use another folder and port 25345 (and so on, up to 25351).
- **`-s` keeps it quiet.** Without it, wireproxy prints the name of every site it looks up. Don't
  save its output to a file.
- **Check the `DNS =` line.** If the WireGuard file has none under `[Interface]`, add
  `DNS = 1.1.1.1`, so that sites are looked up through the VPN.

### Tor, honestly

Tor is free, and anonymous, but it's slower than a VPN. Some sites refuse Tor: Imgur sometimes
answers Tor relays with *429 Too Many Requests*. When that happens, Detour's popup says so. Tor
also can't pick a country, so Detour uses it for sites set to **Any country**. For something that
just works every time, use a proxy in the country you need and keep Tor as the fallback.

### Countries

Under **Sites to detour**, choose the country sites go through by default. A fresh install uses
the United States. Each site can have its own country, or **Any country** for blocks that only
apply where you are (Imgur is blocked in the UK only, so any other country works).

- A site whose country has no working exit **fails**. It never quietly loads directly, unless you
  turn that on.
- The popup has a country picker for the site you're on.

## Day to day

- **Toolbar icon:**
  - Ukai-tan, Detour's mascot. She goes grey and falls asleep while Detour is off.
  - A green number counts requests detoured on the current page.
  - An orange number means Detour saw something geo-blocked that isn't on your list. Click it to
    add the site.
  - A red **!** means requests couldn't get through your exits.
- **Popup:**
  - Shows what happened on the page and which exit is in use.
  - Warns when an exit is down, is in your own country, or a site's country has no exit.
  - Has an **Always detour this site** switch with its country, an on/off switch and **Test
    connection**.
- **Right-click a broken image (or video, or link)** and choose **Route this site through Detour**.
- **Settings:**
  - Your exits, in the order they're tried, with their country and last check.
  - The site list, with a country for each. Subdomains are included, so `imgur.com` covers
    `i.imgur.com`.

### How fallback works

The browser tries a site's exits in order and skips one it can't reach. It doesn't tell
extensions when that happens, so Detour also checks its exits:

- straight away when a detoured request fails or takes suspiciously long (a dead tunnel can make
  the browser wait about 30 seconds)
- every 10 minutes if you have fallbacks
- every 5 minutes while one is down

Each check asks Cloudflare's `/cdn-cgi/trace` which IP and country a request appears to come from
through each exit. Exits that are broken move to the back of the list until they work again, then
go back to where you put them.

### What it can and can't spot

Detour flags responses that come back as **HTTP 451** ("Unavailable For Legal Reasons") or with a
"not available in your country/region" status. Some blocks look like normal responses. Imgur's
purple placeholder, for example, arrives as an ordinary-looking image over HTTP/2. Use the
right-click option for those.

## Good to know

- **Security and privacy.** See [SECURITY.md](SECURITY.md) for what Detour protects against and
  what it doesn't, and for its security reviews. See [PRIVACY.md](PRIVACY.md) for what leaves
  your computer.
- **Detoured sites always use HTTPS.** Plain `http://` requests to them are upgraded before they
  leave, so the exit can't read or change them. A site with no HTTPS at all won't load through
  Detour.
- **Unencrypted proxies show site names.** On the way to a SOCKS5 or plain-HTTP proxy on another
  computer, your network can see the names of the sites you send through it (not what's on
  them). Detour warns about these; HTTPS proxies don't have this problem.
- **It isn't anonymity.** A detoured page's own third-party content (fonts, ads, other CDNs)
  still loads directly unless you add those sites too, and WebRTC (used for calls) doesn't go
  through proxies, so a site could still learn your real IP that way.
- **Only one extension can control the browser's proxy settings.** If a VPN extension takes over,
  Detour's popup tells you.
- **Private windows:** Detour only works in them if you turn on **Allow in Private** (or
  **Allow in Incognito**) for it. Brave's Tor windows are never affected.

## Upgrading from Detour 1.x

Version 1 came with a Windows installer and helper; version 2 is the extension alone.

- **Exits you made with it keep working** while their wireproxy or Tor keeps running: click
  **Find exits on this PC**.
- **To remove the Windows part** (its exits, its helper and its Start menu entry), use
  **Settings → Apps → Detour → Uninstall**.

## Meet Ukai-tan

<p align="center"><img src="art/faces.png" width="560" alt="Ukai-tan's faces: her usual smile, happy, worried with a sweat drop, and asleep"></p>

Ukai-tan (迂回たん) is Detour's mascot. *Ukai* means "detour", and *-tan* is a cute way of saying
*-chan*. Her eyepatch has the black-and-yellow stripes of a road barrier, she wears a safety vest
and yellow wellies, and she's always happy to show you the way round. She's Detour's toolbar icon
(asleep while it's off), and she turns up in its settings. All of her is drawn in
[`art/mascot.svg`](art/mascot.svg).

## For maintainers

| Path | What it is |
| --- | --- |
| `extension/` | The browser extension (Manifest V3, no remote code). This folder is what gets published. |
| `extension/background.js` | PAC script with a route per country, exit checks and fallback order, proxy logins, HTTPS rule, per-tab notes |
| `extension/lib/rules.js` | Settings, exits, countries, domain matching, PAC generation |
| `tests/` | End-to-end and settings-page tests in a headless browser, on Windows, macOS and Linux. See `tests/README.md`. |
| `.github/workflows/tests.yml` | Runs those tests on all three systems for every push |
| `tools/package.py` | Makes the zip to upload to the Chrome Web Store (without the development-only `key`) |
| `STORE.md` | Text for the store listing: description, permission justifications, privacy answers |
| `art/mascot.svg` | The mascot. Every icon is drawn from it, so edit this rather than the PNGs. |
| `tools/make_icons.py` | Renders the icons and all of Ukai-tan's pictures from the SVG. Needs Pillow, websockets and a Chromium browser. |
| `art/social-preview.png` | The repository's social preview card (GitHub: Settings → Social preview) |

**The `key` in `manifest.json`** only keeps the extension's ID the same when it's loaded
unpacked, so its settings survive moving or updating the folder. The Chrome Web Store gives the
extension its own ID; `tools/package.py` leaves the key out of the zip.
