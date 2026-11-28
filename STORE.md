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

In the dashboard's order. Each text fits its 1,000-character box.

The dashboard warns that broad host permissions may mean an in-depth review. That's expected, and
it only means a longer wait. Its two suggestions don't fit Detour:
- `activeTab` only grants one tab, briefly, after a click on the toolbar button. Detour has to
  answer proxy logins and notice failing exits in the background, on whatever sites the user
  detours.
- Listing sites in the manifest needs the sites known in advance, and the user chooses them.

Narrowing host access wouldn't change what users are told either. Chrome treats the `proxy`
permission as access to all sites: it's flagged "implies full URL access" and can't be optional.
So the install prompt says "Read and change all your data on all websites" either way. The one
real alternative is asking for each site as the user adds it (optional host permissions). That
would cost the automatic "looks blocked" suggestions unless the user opts in.

**Single purpose:**

```
Detour sends only the websites the user chooses through an exit (a proxy or Tor connection the user sets up) in the country the user picks, so those sites see the user in that country. All other browsing is left unchanged. Everything else Detour does supports that one purpose: checking that the exits work and where they come out, switching to another exit when one fails, upgrading detoured sites to HTTPS, and showing which requests on a page were detoured or look blocked in the user's country.
```

**proxy:**

```
Detour's single purpose is sending the sites the user lists through the user's own proxy or Tor exit. It uses chrome.proxy to set a PAC script that sends those sites (and their subdomains) to the exits in each site's country, and everything else directly. The script is mandatory, and unless the user allows a direct fallback it has none, so a listed site never quietly loads without its exit. Turning Detour off clears the proxy setting.
```

**storage:**

```
chrome.storage.local keeps the user's settings on the device: the sites to detour and each one's country, and the user's exits (type, address, port, a name, the country each came out in, and, for HTTP and HTTPS proxies, the username and password the user entered). chrome.storage.session, which stays in memory, keeps the per-tab notes and the latest exit-check results while the browser runs, so they survive the service worker restarting. Nothing is synced or sent anywhere.
```

**webRequest:**

```
Detour watches requests in order to: (1) show the user, for the current tab, which requests were detoured and which failed or were turned away; (2) spot responses that look blocked in the user's country (HTTP 451, or status text such as "not available in your country") and suggest detouring that site; (3) notice detoured requests that fail or are very slow, and re-check the exits so it can switch to one that works. It also answers the user's proxy logins (see webRequestAuthProvider). It uses only host names, status codes, status text and error codes. It never reads request or response bodies, headers or cookies, and nothing it sees leaves the device.
```

**webRequestAuthProvider:**

```
When one of the user's own HTTP or HTTPS proxies asks for its login (HTTP 407), Detour answers with the username and password the user saved for that proxy. It only answers challenges that come from a proxy (isProxy) whose host and port match one of the user's exits, so it never answers a website's login prompt or any other proxy. If the proxy rejects the login, Detour stops and tells the user instead of retrying.
```

**declarativeNetRequestWithHostAccess:**

```
Detour adds one session rule (upgradeScheme) that upgrades plain-HTTP requests to the sites on the user's list to HTTPS, so the proxy or Tor relay carrying them can't read or change them. The rule only covers the user's listed sites, and it's removed when Detour is turned off.
```

**contextMenus:**

```
Adds one item, "Route this site through Detour", to the right-click menu for images, video, audio and links. Choosing it adds that item's site to the user's list, for example when an image didn't load because its site is blocked in the user's country.
```

**alarms:**

```
Schedules exit checks: a re-check every few minutes while the user has fallback exits, so a broken exit is noticed and skipped, and a single check shortly after a detoured request fails or is very slow.
```

**Host permission justification** (`<all_urls>`):

```
The sites a user detours can be any website, and Detour needs access to them to answer their proxy's login (webRequestAuthProvider), upgrade them to HTTPS (declarativeNetRequestWithHostAccess) and note, per tab, which of their requests were detoured or failed (webRequest). Spotting responses that look blocked in the user's country, so Detour can suggest a site, has to work on any page too. Detour has no content scripts: it never reads, changes or injects anything into page content.
```

**Are you using remote code?** No, I am not using remote code.

**Data usage.** Google counts data that's only handled on the device
([FAQ](https://developer.chrome.com/docs/webstore/program-policies/user-data-faq), questions 3
and 4), so tick these five:

- [x] **Personally identifiable information**: the proxy username the user enters, which can be
  an email address or account name. Google's FAQ lists usernames as personal information.
- [x] **Authentication information**: the proxy username and password. They're stored on the
  device and sent only to that proxy, when it asks.
- [x] **Location**: the user's own IP address and country, from checks the user starts, to
  compare with where the exits come out. Kept in memory only.
- [x] **Web history**: the user's list of sites (stored on the device), and the host names of
  detoured, blocked or failed requests on each tab (in memory, cleared when the tab closes).
- [x] **User activity**: the form's example is "network monitoring". Detour watches the browser's
  requests (host names, status codes and text, errors) to route sites and spot problems.
- [ ] Health information, financial and payment information, personal communications and
  website content: not handled. Detour never reads page content.

Certify all three:

- [x] I do not sell or transfer user data to third parties, outside of the approved use cases.
- [x] I do not use or transfer user data for purposes that are unrelated to my item's single purpose.
- [x] I do not use or transfer user data to determine creditworthiness or for lending purposes.

**Privacy policy URL:** https://github.com/capstasher/detour/blob/main/PRIVACY.md

## Test instructions tab

Leave the username and password empty, and put this in the instructions box. Reviewers can't
test a proxy extension without an exit; Tor gives them one with no account.

```
Detour sends the sites you list through an "exit" that you provide. It has no servers of its own, so testing needs an exit. The quickest is Tor Browser (free, no account, no credentials needed):

1. Install Tor Browser from https://www.torproject.org/download/, open it and click Connect. Leave it running.
2. Install Detour. Its settings open on "Add exits". Choose "Tor", then click "Find Tor". Tor is added as an exit.
3. Click "Let sites use any country" (Tor can't choose a country).
4. Under "Sites to detour", type torproject.org and click Add.
5. Open https://check.torproject.org. It says "Congratulations. This browser is configured to use Tor.", because that site now goes through Tor. Every other site still connects directly.
6. Turn Detour off with the switch at the top of its settings page or popup, and reload: the page now says you are not using Tor.

Detour's toolbar popup shows what was detoured on the current tab, and "Test connection" shows where detoured sites come out.
```

## Before each upload

1. Bump `version` in `extension/manifest.json`.
2. Run the tests (`tests/README.md`), or check the GitHub Actions run passed on all three systems.
3. `python tools/package.py`, then upload `dist/detour-<version>.zip`.
