# Chrome Web Store listing

Everything the developer dashboard asks for, ready to paste. Make the upload zip with
`python tools/package.py` (it leaves out the development-only `key`).

## Store listing tab

**Name:** Detour

**Summary** (from `manifest.json`, 132 characters at most):
Send only the sites you choose through Tor or a proxy in the country you pick. Everything else connects normally.

**Category:** Privacy & Security

**Language:** English

**Description** (plain text; it says up front that Detour isn't a VPN, so nobody installs it
expecting one):

```
Detour sends only the sites you choose through an exit in another country. Everything else connects normally.

It's made for sites that aren't available where you live. Add a site, and Detour sends it (and its subdomains) through your exit, while the rest of your browsing is left alone. Each site can have its own country: the United States by default, Japan for a site that only works in Japan, or any country.

What you need
Detour doesn't come with a VPN or servers of its own. You give it an exit, which can be:
• Tor Browser (free, no account). Keep it open and click Find Tor.
• A proxy from your VPN or a proxy service, with its username and password.
• Your VPN's WireGuard file. Browsers can't open VPN connections themselves, so this route uses wireproxy: a small, free, open-source program for Windows, macOS and Linux. It runs on your computer without admin rights and doesn't change your network settings. Many VPN services let you download WireGuard files, some on free plans. Setup takes a few minutes: https://github.com/capstasher/detour#using-your-vpns-wireguard-file-wireproxy
• Any other proxy on your computer, such as an SSH tunnel.

Features
• Automatic fallback: give a country two or three exits. If one stops working, Detour moves on to the next.
• Fails closed: if all of a site's exits are down, the site doesn't load, rather than quietly loading without the detour (unless you choose otherwise).
• Detoured sites always use HTTPS, and are looked up at the exit, not by your normal DNS server.
• The toolbar button shows what was detoured on each page, and suggests sites that look blocked. Right-click a broken image to detour its site.

Privacy
Detour has no servers, no accounts, no analytics and no remote code, and your settings stay on your device. To check that your exits work and where they come out, it asks Cloudflare's public IP-check page. Detour is open source: https://github.com/capstasher/detour
```

**Graphics:** icon `extension/icons/on-128.png`; small promo tile `store/promo-440x280.png`;
marquee `store/marquee-1400x560.png`; screenshots (1280×800) in `store/`.

## Privacy practices tab

**Single purpose:**
Route the sites the user chooses through a proxy or Tor exit in the country the user picks,
leaving all other browsing unchanged.

**Permission justifications:**

| Permission | Justification |
| --- | --- |
| `proxy` | Detour's single purpose is routing the sites the user lists through their chosen proxy or Tor exit. It installs a PAC script that sends only those sites to the exits and everything else directly. |
| `webRequest` | Shows the user which requests on the current page were detoured, failed or were refused, notices responses that look geo-blocked (HTTP 451 or a "not available in your country" status) so it can suggest the site, and notices failing or very slow detoured requests so it can switch to a working exit. Only host names and status codes are used, and nothing leaves the device. |
| `webRequestAuthProvider` | Answers the login (HTTP 407) of the user's own proxy with the username and password the user entered for it. Never answers websites' login prompts. |
| `declarativeNetRequestWithHostAccess` | Upgrades plain-HTTP requests to the user's detoured sites to HTTPS, so the proxy or Tor relay can't read or change them. Applies only to the sites on the user's list. |
| `storage` | Stores the user's settings (sites, countries, exits) on the device. |
| `contextMenus` | Adds "Route this site through Detour" to the menu for images, videos and links, so the user can detour a site whose image failed to load. |
| `alarms` | Re-checks the user's exits every few minutes, so a broken exit is noticed and skipped. |
| Host permission `<all_urls>` | The sites a user detours can be any site, and proxy logins, the HTTPS upgrade and per-page notes all apply to them; spotting geo-blocked responses applies to any page. Page content is never read or changed. |

**Are you using remote code?** No, I am not using remote code.

**Data usage**, what the extension handles (all of it stays on the device):

- [x] **Location**: the user's own IP address and country, from exit checks the user starts, to
  compare with where the exits come out. Kept in memory only.
- [x] **Authentication information**: the username and password the user enters for a proxy,
  stored on the device and sent only to that proxy when it asks.
- [x] **Web history**: host names of requests on the current tab (to show what was detoured or
  looked blocked), kept in memory and cleared when the tab or browser closes; and the user's
  list of sites to detour, stored on the device.
- [ ] Personally identifiable information, health, financial and payment, personal
  communications, user activity, website content: not handled.

Certify all three:

- [x] I do not sell or transfer user data to third parties, outside of the approved use cases.
- [x] I do not use or transfer user data for purposes that are unrelated to my item's single purpose.
- [x] I do not use or transfer user data to determine creditworthiness or for lending purposes.

**Privacy policy URL:** https://github.com/capstasher/detour/blob/main/PRIVACY.md

## Before each upload

1. Bump `version` in `extension/manifest.json`.
2. Run the tests (`tests/README.md`), or check the GitHub Actions run passed on all three systems.
3. `python tools/package.py`, then upload `dist/detour-<version>.zip`.
