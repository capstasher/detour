# Chrome Web Store listing

Everything the developer dashboard asks for, ready to paste. Make the upload zip with
`python tools/package.py` (it leaves out the development-only `key`).

## Store listing tab

**Name:** Detour

**Summary** (from `manifest.json`, 132 characters at most):
Send only the sites you choose through Tor or a proxy in the country you pick. Everything else connects normally.

**Category:** Privacy & Security

**Description:**

```
Detour sends only the sites you choose through an exit in another country, and leaves the rest of your browsing alone.

Made for sites that are blocked where you are: add the site, and Detour routes it (and its subdomains) through your exit while everything else connects normally.

• Choose the country for each site: the United States by default, Japan for a site that only works in Japan, or any country.
• Exits: Tor Browser (free, no account), a proxy from your VPN or a proxy service, or a proxy you run on your own computer (an SSH tunnel, or wireproxy with a WireGuard file from your VPN).
• Automatic fallback: add two or three exits per country. If one stops working, Detour moves on to the next.
• Fails closed: if a site's exits are all down, the site fails rather than quietly loading directly (unless you choose otherwise).
• Detoured sites always use HTTPS, and are looked up at the exit, not by your normal DNS server.
• The toolbar badge shows what was detoured on each page, and suggests sites that look blocked. Right-click a broken image to detour its site.

Detour has no servers, no accounts, no analytics and no remote code. Your settings stay on your device. It's open source: https://github.com/capstasher/detour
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
