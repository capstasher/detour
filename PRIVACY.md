# Privacy policy

Detour is a browser extension. It has no servers, no accounts, no analytics, no ads and no
remote code. Nothing about you is sent to the people who make Detour, and nothing is sold or
shared.

## What Detour keeps, and where

- **Settings**, in the browser's extension storage on this device (not synced to your account):
  - your list of sites, and the country chosen for each
  - your exits: type, address and port, a name, and the country each one was last seen in
  - for HTTP and HTTPS proxies only, the username and password you enter
- **What Detour noticed on each tab**, kept in memory and cleared when the tab or the browser
  closes:
  - host names of detoured, blocked, refused or failed requests, never full addresses or page
    content
  - the results of the latest exit checks, including the IP address and country each exit
    showed, and your own

## What Detour sends, and where

- **Requests to the sites you list** go through your exits (your proxy, or Tor) instead of
  directly. That's what Detour is for. Whoever runs the exit can see which of those sites you
  visit, but not what you load from them: Detour makes them use HTTPS.
- **Exit checks** ask Cloudflare's public trace page which IP address and country requests come
  from: `https://<host>/cdn-cgi/trace` on `www.cloudflare.com`, `cloudflare.com`,
  `one.one.one.one`, `1.1.1.1`, `1.0.0.1`, `cloudflare-dns.com`,
  `1dot1dot1dot1.cloudflare-dns.com`, `dash.cloudflare.com` and `developers.cloudflare.com`.
  - **When:** after you add an exit, when a detoured request fails or is very slow, and every
    5–10 minutes while you have fallbacks.
  - **Background checks** only go through your exits.
  - **Checks you start** (Test connection, Find exits on this PC, Find Tor) also make two requests
    directly (one over IPv4, one by name), so Detour can compare with your own IP and country.
  - Cloudflare's privacy policy covers those requests.
- **Find exits on this PC and Find Tor** only connect to `127.0.0.1` (this computer), on ports
  9150, 9050, 1080 and 25344–25351, and only when you click them.
- **Proxy logins** go only to the proxy they belong to, when it asks for them.
- Nothing else is sent anywhere.

## Removing your data

Removing Detour from your browser deletes its settings and everything it noted. Turning Detour
off stops all of the above and gives the browser's proxy settings back.
