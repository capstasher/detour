// Detour: shared helpers for settings, exits, site rules and the PAC script.
// Imported by the background service worker and by the popup/options pages.

// Proxy types Brave can use. SOCKS4 is left out on purpose: Brave looks up the site's address
// itself before handing it to a SOCKS4 proxy, which would leak every detoured site to your
// normal DNS server. SOCKS5, HTTP and HTTPS proxies look sites up on the far side.
export const SCHEMES = {
  socks5: { label: 'SOCKS5', pac: 'SOCKS5', auth: false },
  http: { label: 'HTTP', pac: 'PROXY', auth: true },
  https: { label: 'HTTPS', pac: 'HTTPS', auth: true },
};

export const IMGUR_DOMAINS = ['imgur.com', 'imgur.io'];

export const MAX_EXITS = 8;
// Proxies people run on their own computer, which "Find exits on this PC" looks for: Tor
// Browser (9150) and the Tor service (9050), an SSH tunnel (ssh -D 1080), and 25344-25351, the
// ports Detour's README suggests for wireproxy and similar tools.
export const TOR_PORTS = [9150, 9050];
export const FIRST_LOCAL_PORT = 25344;
export const LOCAL_EXIT_PORTS = Array.from({ length: MAX_EXITS }, (_, i) => FIRST_LOCAL_PORT + i);
export const SCAN_PORTS = [...TOR_PORTS, 1080, ...LOCAL_EXIT_PORTS];
const PORT_LABELS = { 9150: 'Tor Browser', 9050: 'Tor', 1080: 'SSH tunnel' };
export const localExitLabel = (port) => PORT_LABELS[port] || '';

// A site's country: an ISO 3166 code such as US or JP, or ANY for "whichever exit works".
export const ANY = '*';
const COUNTRY_RE = /^[A-Z]{2}$/;
export const isCountry = (code) => COUNTRY_RE.test(String(code || '')) && code !== 'T1';

export const DEFAULT_SETTINGS = {
  enabled: true,
  exits: [],
  fallbackDirect: false,
  domains: IMGUR_DOMAINS,
  defaultCountry: 'US',
  siteCountries: {},
};

// Where a site goes when none of the exits in its country can take it: a local port nothing
// listens on, so the request fails instead of quietly going out directly.
export const NO_EXIT_ROUTE = 'SOCKS5 127.0.0.1:9';

export const PROXY_PRESETS = [
  { id: 'ssh', label: 'SSH tunnel', hint: 'ssh -D 1080 you@server', proxy: { scheme: 'socks5', host: '127.0.0.1', port: 1080 } },
  { id: 'wireproxy', label: 'wireproxy', hint: 'WireGuard, SOCKS5 on 25344', proxy: { scheme: 'socks5', host: '127.0.0.1', port: 25344 } },
  { id: 'gluetun', label: 'Gluetun (Docker)', hint: 'HTTP proxy on port 8888', proxy: { scheme: 'http', host: '127.0.0.1', port: 8888 } },
];

// Suffixes where the "site" is one label further left (example.co.uk, someone.github.io).
// Not the full Public Suffix List, just enough to avoid routing a whole shared host.
const MULTI_LABEL_SUFFIXES = new Set([
  'co.uk', 'org.uk', 'me.uk', 'ac.uk', 'gov.uk', 'ltd.uk', 'plc.uk', 'net.uk', 'sch.uk', 'nhs.uk',
  'com.au', 'net.au', 'org.au', 'co.nz', 'org.nz', 'co.jp', 'ne.jp', 'or.jp', 'co.kr', 'co.in',
  'com.br', 'com.mx', 'com.ar', 'com.tr', 'com.cn', 'com.hk', 'com.sg', 'com.tw', 'co.za', 'co.il',
  'github.io', 'gitlab.io', 'pages.dev', 'workers.dev', 'netlify.app', 'vercel.app', 'web.app',
  'firebaseapp.com', 'herokuapp.com', 'appspot.com', 'blogspot.com', 'wordpress.com', 'tumblr.com',
  'substack.com', 'neocities.org', 'cloudfront.net', 'azureedge.net', 'azurewebsites.net',
  'b-cdn.net', 'r2.dev', 's3.amazonaws.com',
]);

const HOST_RE = /^(?:[a-z0-9-]+(?:\.[a-z0-9-]+)+|\d{1,3}(?:\.\d{1,3}){3})$/;
// Host names, IPv4 addresses or bracketed IPv6 addresses. Nothing else may reach the PAC
// script: a ";" or space here would let a typo add extra routes (such as DIRECT).
const PROXY_HOST_RE = /^(?:[a-z0-9-]+(?:\.[a-z0-9-]+)*|\[[0-9a-f:.]+\])$/i;
const LOOPBACK_RE = /^(?:localhost|127(?:\.\d{1,3}){3}|\[::1\])$/i;

function validPort(value) {
  const n = Number(value);
  return Number.isInteger(n) && n > 0 && n < 65536 ? n : null;
}

export function isValidProxyHost(host) {
  return PROXY_HOST_RE.test(String(host || '').trim());
}

export function isLoopbackHost(host) {
  return LOOPBACK_RE.test(String(host || ''));
}

// Returns a clean exit, or null if it can't be used. `label` and `country` describe it (the
// country is where it last came out, as the checks found).
export function normalizeExit(raw) {
  if (!raw || typeof raw !== 'object' || !SCHEMES[raw.scheme]) return null;
  const host = typeof raw.host === 'string' ? raw.host.trim().toLowerCase() : '';
  const port = validPort(raw.port);
  if (!port || !isValidProxyHost(host)) return null;
  const auth = SCHEMES[raw.scheme].auth;
  // Printable characters only (labels come from file and server names).
  const label = typeof raw.label === 'string' ? raw.label.replace(/[\u0000-\u001F\u007F-\u009F]+/g, ' ').trim().slice(0, 80) : '';
  return {
    scheme: raw.scheme,
    host,
    port,
    username: auth && typeof raw.username === 'string' ? raw.username.trim() : '',
    password: auth && typeof raw.password === 'string' ? raw.password : '',
    label,
    country: isCountry(raw.country) ? raw.country : '',
  };
}

export function exitKey(exit) {
  return `${exit.scheme}://${exit.host}:${exit.port}`;
}

export function isLocalExit(exit) {
  return exit.scheme === 'socks5' && isLoopbackHost(exit.host) && SCAN_PORTS.includes(exit.port);
}

// Plain-HTTP proxies send the saved password in clear text. That's fine on this PC, not over the internet.
export function sendsPasswordInClear(exit) {
  return exit.scheme === 'http' && Boolean(exit.username) && !isLoopbackHost(exit.host);
}

// SOCKS5 and plain-HTTP connections to a proxy aren't encrypted, so on the way to a proxy
// elsewhere, your network can see the names of the sites sent through it. (Not what's on them:
// detoured sites always use HTTPS.)
export function showsSiteNames(exit) {
  return exit.scheme !== 'https' && !isLoopbackHost(exit.host);
}

export function normalizeSettings(raw) {
  const s = raw && typeof raw === 'object' ? raw : {};
  // Detour 1.0 stored a single `proxy`; it becomes the first exit.
  const list = Array.isArray(s.exits) ? s.exits : s.proxy && typeof s.proxy === 'object' ? [s.proxy] : DEFAULT_SETTINGS.exits;
  const exits = [];
  for (const e of list.map(normalizeExit)) {
    if (e && !exits.some((x) => exitKey(x) === exitKey(e)) && exits.length < MAX_EXITS) exits.push(e);
  }
  const domains = [...new Set((Array.isArray(s.domains) ? s.domains : DEFAULT_SETTINGS.domains).map(normalizeDomain).filter(Boolean))];
  // Settings saved before countries existed keep working as before: any exit will do.
  const fresh = !raw || typeof raw !== 'object';
  const defaultCountry = isCountry(s.defaultCountry) || s.defaultCountry === ANY ? s.defaultCountry : fresh ? DEFAULT_SETTINGS.defaultCountry : ANY;
  const siteCountries = {};
  for (const [domain, country] of Object.entries(s.siteCountries && typeof s.siteCountries === 'object' ? s.siteCountries : {})) {
    if (domains.includes(domain) && (isCountry(country) || country === ANY)) siteCountries[domain] = country;
  }
  return {
    enabled: s.enabled !== false,
    exits,
    fallbackDirect: s.fallbackDirect === true,
    domains,
    defaultCountry,
    siteCountries,
  };
}

// The country a listed site goes through: its own choice, or the default.
export function siteCountry(settings, domain) {
  return settings.siteCountries[domain] || settings.defaultCountry;
}

export function isProxyConfigured(s) {
  return s.exits.length > 0;
}

// Turns whatever someone typed or pasted ("https://i.imgur.com/abc.png", "*.imgur.com",
// "Imgur.com.") into a bare hostname rule, or null if it isn't one.
export function normalizeDomain(input) {
  if (typeof input !== 'string') return null;
  let s = input.trim().toLowerCase();
  if (!s) return null;
  s = s.replace(/^\*?\.+/, '');
  let host;
  try {
    host = new URL(/^[a-z][a-z0-9+.-]*:\/\//.test(s) ? s : `http://${s}`).hostname;
  } catch {
    return null;
  }
  host = host.replace(/\.+$/, '').replace(/^www\./, '');
  // A shared suffix such as co.uk or github.io would send thousands of unrelated sites through the exit.
  if (MULTI_LABEL_SUFFIXES.has(host)) return null;
  return HOST_RE.test(host) ? host : null;
}

export function hostOf(url) {
  try {
    const { hostname } = new URL(url);
    return hostname ? hostname.toLowerCase().replace(/\.$/, '') : null;
  } catch {
    return null;
  }
}

export function isWebUrl(url) {
  return typeof url === 'string' && /^https?:\/\//i.test(url);
}

export function ruleSet(domains) {
  return new Set(domains);
}

// Returns the rule that covers `host` (the host itself or one of its parent domains), or null.
export function findRule(host, rules) {
  if (!host) return null;
  let h = host.toLowerCase().replace(/\.$/, '');
  for (;;) {
    if (rules.has(h)) return h;
    const dot = h.indexOf('.');
    if (dot < 0) return null;
    h = h.slice(dot + 1);
  }
}

// Best guess at the site a host belongs to: i.imgur.com → imgur.com, cdn.bbc.co.uk → bbc.co.uk.
export function siteDomain(host) {
  const h = String(host || '').toLowerCase().replace(/\.$/, '').replace(/^www\./, '');
  if (!h.includes('.') || /^\d{1,3}(?:\.\d{1,3}){3}$/.test(h)) return h;
  const labels = h.split('.');
  for (const k of [3, 2]) {
    if (labels.length > k && MULTI_LABEL_SUFFIXES.has(labels.slice(-k).join('.'))) {
      return labels.slice(-(k + 1)).join('.');
    }
  }
  return labels.slice(-2).join('.');
}

export function describeProxy(proxy) {
  if (!proxy?.host || !proxy?.port) return 'no exit set';
  return `${SCHEMES[proxy.scheme].label} ${proxy.host}:${proxy.port}`;
}

export function proxyToken(exit) {
  const host = exit.host.includes(':') && !exit.host.startsWith('[') ? `[${exit.host}]` : exit.host;
  return `${SCHEMES[exit.scheme].pac} ${host}:${exit.port}`;
}

// Brave tries these in order and moves on to the next one if an exit can't be reached.
// DIRECT is only added if you asked for it, so detoured sites never quietly go out directly.
export function routeFor(exits, fallbackDirect) {
  return [...exits.map(proxyToken), ...(fallbackDirect ? ['DIRECT'] : [])].join('; ');
}

// The PAC script Brave runs for every request: listed domains (and their subdomains) go to the
// exits for their country, everything else connects directly. `rules` maps each domain to a
// key of `routes` (a country code, or ANY). `probes` routes a few test hosts through one
// specific exit while Detour checks which exits work.
export function buildPac({ rules, routes, probes = {} }) {
  return `// Generated by the Detour extension.
var RULES = ${JSON.stringify(rules)};
var ROUTES = ${JSON.stringify(routes)};
var PROBES = ${JSON.stringify(probes)};
function FindProxyForURL(url, host) {
  var h = String(host).toLowerCase();
  if (h.charAt(h.length - 1) === '.') h = h.substring(0, h.length - 1);
  if (Object.prototype.hasOwnProperty.call(PROBES, h)) return PROBES[h];
  for (;;) {
    if (Object.prototype.hasOwnProperty.call(RULES, h)) return ROUTES[RULES[h]] || ${JSON.stringify(NO_EXIT_ROUTE)};
    var dot = h.indexOf('.');
    if (dot < 0) return 'DIRECT';
    h = h.substring(dot + 1);
  }
}
`;
}

export async function loadSettings() {
  const { settings } = await chrome.storage.local.get('settings');
  return normalizeSettings(settings);
}

export async function saveSettings(settings) {
  await chrome.storage.local.set({ settings: normalizeSettings(settings) });
}

// Read-modify-write helper: `change` receives a copy of the current settings and edits it.
export async function updateSettings(change) {
  const current = await loadSettings();
  const next = structuredClone(current);
  change(next);
  await saveSettings(next);
  return normalizeSettings(next);
}
