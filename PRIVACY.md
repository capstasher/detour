# Privacy policy

Detour has no servers, no accounts, no analytics and no remote code. Nothing about you is sent to
the people who make Detour.

## What the extension keeps

- **Settings** are kept in the browser's extension storage on this device. They include:
  - your list of sites, and the country chosen for each
  - your exits (type, address, port, a name such as "Proton VPN US-FREE#34", and the country they
    were last seen in)
  - for HTTP/HTTPS proxies only, the username and password you enter
- **What Detour noticed on each tab** is kept in memory and cleared when the browser closes:
  - host names of detoured, blocked, refused or failed requests, never full addresses or page
    content
  - the results of the latest exit checks, including the IP address and country each exit
    showed

## What the extension sends, and where

- **Requests to the sites you list** go through your exits, meaning your VPN, Tor or proxy,
  instead of directly. That's what Detour is for. Whoever runs the exit can see which of those
  sites you visit, but not what you load from them (Detour forces HTTPS for them).
- **Exit checks** ask Cloudflare's public trace page which IP address and country requests come
  from. The page is `https://<host>/cdn-cgi/trace`, on `www.cloudflare.com`, `cloudflare.com`,
  `one.one.one.one`, `1.1.1.1`, `1.0.0.1`, `cloudflare-dns.com`, `1dot1dot1dot1.cloudflare-dns.com`,
  `dash.cloudflare.com` and `developers.cloudflare.com`.
  - **When:** after adding exits, when something fails, and every 5–10 minutes when you have
    fallbacks.
  - **Background checks** only go through your exits.
  - **Checks you start** (Test connection, Find exits on this PC) also make two requests directly
    (one over IPv4, one by name, which may use IPv6), so Detour can compare against your own IP
    and country.
  - Cloudflare's privacy policy covers those requests.
- **Detour's Windows helper**, on this PC, is sent what you ask it to do: the path of a WireGuard
  file you downloaded, the contents of one you chose, a NordVPN access token, or an exit to remove
  or restart. Native messaging is a direct channel between the browser and the helper; nothing
  goes over the network.
- **Downloads:** only if you let Detour pick up your WireGuard download. It then looks at downloads
  that finish while it's waiting, ignores everything but `.conf` and `.zip` files, and deletes the
  one it picked up (unless you untick that). It doesn't read your download history otherwise.
- Nothing else is sent anywhere.

## What Detour's helper and Detour setup (Windows) do

- **Downloads**, only for what you choose to install:
  - wireproxy, from `github.com/windtf/wireproxy`
  - Tor, from `archive.torproject.org`
- **Opens your VPN's website** (from Detour's settings, or setup) so you can download a WireGuard
  file. You sign in there, not in Detour.
- **NordVPN only:** sends the access token you paste to `api.nordvpn.com`, once, to fetch your
  WireGuard key and a list of servers in the country you chose. The token isn't saved.
- **Checks each exit** with the same Cloudflare trace request, and, if you're in the UK, with one
  request for `i.imgur.com/removed.png`.
- **Keeps on disk, in `%LOCALAPPDATA%\Detour`:**
  - the WireGuard files, which hold your private keys
  - Tor's working files and its notice-level log, which never contains the sites you visit
  - **no browsing logs**

## Removing your data

Uninstalling Detour (Settings → Apps → Detour) deletes everything setup and the helper created,
including the helper's registration with your browsers. Removing the extension from your browser
deletes its settings.
