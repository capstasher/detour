# Detour

<p align="center"><img src="art/ukai-tan.png" width="380" alt="Ukai-tan, Detour's mascot, beside a traffic cone and a detour sign: a plush-doll girl with teal hair, a black-and-yellow striped eyepatch, an orange safety vest and yellow wellies"><br>
<sub>Ukai-tan (迂回たん), Detour's mascot. <i>Ukai</i> is Japanese for "detour".</sub></p>

A browser extension that sends only the sites you pick through an exit in another country.
Everything else connects normally. It was made for Imgur, which is blocked in the UK. Anyone
hotlinking an Imgur image then shows a big purple "not available in your country" box instead.
It works for any site that's blocked where you are, and each site can use a different country:
the United States for most things, say, and Japan for a site that only works in Japan.

```
Brave ── imgur.com ─────────► United States: exit 1 ══ WireGuard ══► your VPN's US server ──► Imgur
  │                                          exit 2 ══ WireGuard ══► another US server          (fallback)
  │                                          exit 3 ══ Tor ════════► Tor, leaving from the US    (last resort)
  ├───── a Japan-only site ─► Japan:         exit 4 ══ WireGuard ══► your VPN's Japan server
  └───── every other site ──► straight out, as normal
```

An **exit** is a private connection to another country that only Detour uses: a server from your
VPN, or Tor. Detour sends each listed site through the exits in that site's country, using the
first one that works. If it stops working, Detour moves on to the next. Your VPN app doesn't need
to be connected, and the rest of your PC isn't affected.

## Install (Windows)

1. Download Detour and unzip it anywhere.
2. Double-click **`Install Detour.cmd`**. It installs into `%LOCALAPPDATA%\Detour` (no admin rights
   needed), then:
   - adds **Detour's helper**, which runs your exits in the background (see below)
   - **finds your browsers** (Brave, Chrome, Edge, Vivaldi, Opera, Chromium) and opens a
     three-step guide in the one you pick
3. In the browser, follow that guide:
   1. Paste `brave://extensions` (or your browser's equivalent) into the address bar.
   2. Turn on **Developer mode**.
   3. Click **Load unpacked** and paste the folder path.
4. Detour's settings open on **Add exits**. Pick a country and your VPN (or Tor), and Detour does
   the rest. See [Adding exits](#adding-exits).

> **Why can't the installer add the extension for you?** Browsers only accept extensions from
> their web stores, or ones you load yourself in developer mode. Installers that write extensions
> straight into a browser profile are how adware hijacks browsers, so Brave and Chrome block that
> and flag it. Once Detour is in the Chrome Web Store, installing it is one click in any Chromium
> browser, and these steps go away.

### Detour's helper

Browsers can't make VPN connections themselves. So `Install Detour.cmd` adds a small helper to
Windows, and Detour's settings page asks it to add, start and remove exits. You never need to open
it. It runs WireGuard through [wireproxy](https://github.com/windtf/wireproxy) and Tor through the
official Tor build, both downloaded at a pinned, checksum-verified version. Browsers only start
the helper for the Detour extension, and it only does those few things. [SECURITY.md](SECURITY.md)
has the details.

## Adding exits

In Detour's settings, click **Add exits**, choose the **country** the exits should be in, then
where they come from:

| You have | What Detour does | You need |
| --- | --- | --- |
| **Proton VPN**, including the **free plan** | Opens Proton's WireGuard page and picks up the file you download | A Proton account (free is fine) |
| **Mullvad** | Opens Mullvad's WireGuard config generator and picks up the file | Your account number (typed on Mullvad's site, not into Detour) |
| **NordVPN** | Makes the WireGuard files itself from an access token, because Nord doesn't offer them | An access token from your Nord Account (used once, never saved) |
| **Surfshark** | Opens Surfshark's manual-setup guide and picks up the file | A Surfshark account |
| **IVPN, Windscribe, AirVPN, CyberGhost…** | Picks up any WireGuard `.conf` file you download, or one you choose | WireGuard files from your VPN |
| **No VPN** | Installs Tor and makes a Tor exit that only leaves from the country you chose | Nothing. It's free and needs no account. |

- **Picking up downloads.** Detour asks once for access to your downloads, then watches for the
  WireGuard file while you click Download on your VPN's site. It deletes the downloaded copy
  afterwards (that file holds your private key; Detour keeps its own). If you'd rather not grant
  access, use **Choose a file**.
- **Fallbacks.** Download two or three servers per country, and each becomes an exit. If one
  dies, for example a server is down or a file expires, Detour uses the next one in that country.
  A Tor exit makes a good last resort because it doesn't depend on any account.
- **Clean-up.** Detour keeps only what wireproxy needs from each file. It drops any
  `PreUp`/`PostUp` script lines, and adds a DNS server if the file has none, so lookups go through
  the VPN.

Up to 8 exits in total. **Detour setup** in the Start menu can also add, test and remove them, if
you prefer a console window.

### Countries

Under **Sites to detour**, choose the country sites go through by default. A fresh install uses
the United States. Each site can have its own country, or **Any country** for blocks that only
apply where you are (Imgur is blocked in the UK only, so any other country works).

- Detour checks where each exit really comes out, so a server in the wrong country is noticed.
- A site whose country has no working exit **fails**. It never quietly loads directly, unless you
  turn that on.
- The popup has a country picker for the site you're on.

### Tor, honestly

Tor is free, and anonymous, but it's slower than a VPN. Some sites refuse Tor: Imgur sometimes
answers Tor relays with *429 Too Many Requests*. When that happens, Detour's popup says so. A Tor
exit made for a country only uses Tor relays in that country, which works well for countries with
many relays (the United States, Germany, the Netherlands) and less well for others, Japan
included. For something that just works every time, use a VPN exit and keep Tor as the
fallback.

### Why there are no free WireGuard files built in

A WireGuard file is a login: its private key belongs to one VPN account. Shipping one would mean:

- **It wouldn't work.** WireGuard allows one connection per key at a time, so users would keep
  knocking each other offline.
- **The account owner carries the risk.** Everyone's traffic would come from that one account,
  and anything anyone did would be traced to it.
- **Anyone could take it.** The key could be copied out of the download and used anywhere.
- **It breaks the rules.** It's against every VPN's terms, and the key would be revoked as soon as
  it was noticed.

Instead, Detour makes getting your own file quick. Proton's free plan has no data cap and includes
servers in the United States and Japan, among others, and Tor needs no account at all.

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
  - Your exits, in the order they're tried, with their country and last check. Exits the helper
    runs have a **Restart** button if they stop.
  - The site list, with a country for each. Subdomains are included, so `imgur.com` covers
    `i.imgur.com`.

### How fallback works

Brave tries a site's exits in order and skips one it can't reach. Brave doesn't tell extensions
when that happens, so Detour also checks its exits:

- straight away when a detoured request fails or takes suspiciously long (a dead WireGuard tunnel
  makes Brave wait about 30 seconds)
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

## Other setups

- **VPNs with HTTPS proxy servers and service credentials:** in settings, click **Add a proxy by
  hand**, choose HTTPS, and enter the host, port, username and password. Brave can't log in to
  SOCKS5 proxies, so passworded proxies have to be HTTP or HTTPS. Plain HTTP sends the password
  unencrypted, and Detour warns you if you use it.
- **Your own server:** run `ssh -D 1080 you@server`, then use **Add a proxy by hand → SSH tunnel**.
- **OpenVPN-only VPNs (ExpressVPN, PIA…):** run [Gluetun](https://github.com/qdm12/gluetun) in
  Docker with its HTTP proxy on, then use **Add a proxy by hand → Gluetun**.
- **macOS and Linux:** the extension works, but the helper is Windows-only for now. Run
  [wireproxy](https://github.com/windtf/wireproxy) with a SOCKS5 listener on `127.0.0.1:25344`
  (and 25345… for fallbacks), then click **Find exits on this PC**.

## Good to know

- **Security and privacy.** See [SECURITY.md](SECURITY.md) for what Detour protects against and
  what it doesn't, and for its security reviews. See [PRIVACY.md](PRIVACY.md) for what leaves your
  PC.
- **It isn't anonymity.** A detoured page's own third-party content (fonts, ads, other CDNs)
  still loads directly unless you add those sites too.
- **Only one extension can control the browser's proxy settings.** If a VPN extension takes over,
  Detour's popup tells you.
- **Private windows:** Detour only works in them if you turn on **Allow in Private** for it.
  Brave's Tor windows are never affected.
- **Detoured sites always use HTTPS.** Plain `http://` requests to them are upgraded before they
  leave, so the exit can't read or change them. A site that has no HTTPS at all won't load
  through Detour.

## Removing it

Use **Settings → Apps → Detour → Uninstall** (or **Detour setup → Remove Detour from this PC**).
That stops the exits and deletes everything setup added, including the helper's registration.
Then remove the extension on your browser's extensions page.

## Upgrading

Run `Install Detour.cmd` from the new version. Your exits keep running and keep their ports.

**From 1.0 or 1.1:** version 1.2's extension has a fixed ID (the helper only answers that ID), so
your browser treats it as a new extension:

1. Remove the old Detour on your browser's extensions page.
2. Load `%LOCALAPPDATA%\Detour\extension` with **Load unpacked**.
3. Detour finds the exits you already have by itself. Add your sites again (right-clicking a
   broken image is the quick way).

Upgrading from 1.0 also moves its WireGuard config over as exit 1, and deletes its old
`wireproxy.log`, which recorded every site wireproxy looked up.

## Meet Ukai-tan

<p align="center"><img src="art/faces.png" width="560" alt="Ukai-tan's faces: her usual smile, happy, worried with a sweat drop, and asleep"></p>

Ukai-tan (迂回たん) is Detour's mascot. *Ukai* means "detour", and *-tan* is a cute way of saying
*-chan*. Her eyepatch has the black-and-yellow stripes of a road barrier, she wears a safety vest
and yellow wellies, and she's always happy to show you the way round. She's Detour's toolbar icon
(asleep while it's off), and she turns up in its settings and install guide. All of her is drawn in
[`art/mascot.svg`](art/mascot.svg).

## For maintainers

| Path | What it is |
| --- | --- |
| `extension/` | The browser extension (Manifest V3, no remote code) |
| `extension/background.js` | PAC script with a route per country, exit checks and fallback order, proxy logins, HTTPS rule, per-tab notes |
| `extension/lib/rules.js` | Settings, exits, countries, domain matching, PAC generation |
| `extension/lib/helper.js` | Talks to the Windows helper (native messaging) |
| `setup/detour-setup.ps1` | Installer and exit manager (Windows PowerShell 5.1). Run it with `-?` for options. |
| `setup/detour-helper.ps1`, `.cmd` | The helper browsers start for the extension. It loads its work from `detour-setup.ps1`. |
| `setup/install-guide.html` | The "add Detour to your browser" page the installer opens |
| `Install Detour.cmd` | Runs the installer |
| `tests/` | End-to-end tests (headless Brave, real Tor), helper tests and setup tests. See `tests/README.md`. |
| `art/mascot.svg` | The mascot. Every icon is drawn from it, so edit this rather than the PNGs. |
| `tools/make_icons.py` | Renders the toolbar icons, setup's `detour.ico` and all of Ukai-tan's pictures from the SVG. Needs Pillow, websockets and a Chromium browser. |
| `art/social-preview.png` | The repository's social preview card (GitHub: Settings → Social preview) |

**The extension's ID.** The `key` in `extension/manifest.json` fixes the extension's ID
(`miikagepjppgohmcaaacildfndpmhooa`), and `$ExtensionIds` in `setup/detour-setup.ps1` lists the
IDs the helper answers. The key is a public key; no private key is needed for loading unpacked.

**Updating the pinned downloads.** wireproxy and Tor versions and their SHA-256 hashes are pinned
at the top of `setup/detour-setup.ps1`, and setup refuses anything else. To move to a new
release:

1. Download it.
2. Check it. For Tor, verify `sha256sums-signed-build.txt.asc` against the Tor Browser
   Developers key `EF6E 286D DA85 EA2A 4BA7 DE68 4E2C 6E87 9329 8290`. For wireproxy, compare
   with the release's `checksums.txt` and GitHub's asset digests.
3. Update the version, archive hash and executable hash, then run the tests.

**Publishing to the stores.** The extension is ready to submit to the Chrome Web Store and
Microsoft Edge Add-ons: it has no remote code, and every permission has a single purpose (listed
in SECURITY.md). [PRIVACY.md](PRIVACY.md) can serve as the store's privacy policy. The stores give
the extension their own IDs: remove `key` from `manifest.json` in the uploaded copy, add the new
IDs to `$ExtensionIds`, and change the installer's browser step to open the store listing instead
of the developer-mode guide. wireproxy (ISC) and Tor (BSD-3-Clause / GPL builds) are downloaded at
install time, not redistributed.
