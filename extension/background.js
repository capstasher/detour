// Detour: background service worker.
//
// Installs a PAC script so that only the domains you list go through your exits (VPN
// connections, Tor or proxies), each through exits in the country you chose for it. Keeps
// checking which exits work and where they come out, so Brave tries a working one first,
// answers proxy password prompts, and keeps per-tab notes (what was detoured, what looks
// geo-blocked, what failed) for the toolbar badge and popup.

import {
  ANY,
  MAX_EXITS,
  NO_EXIT_ROUTE,
  SCAN_PORTS,
  SCHEMES,
  TOR_PORTS,
  buildPac,
  describeProxy,
  exitKey,
  findRule,
  hostOf,
  isLocalExit,
  isCountry,
  isProxyConfigured,
  isWebUrl,
  loadSettings,
  localExitLabel,
  normalizeSettings,
  proxyToken,
  routeFor,
  ruleSet,
  sendsPasswordInClear,
  showsSiteNames,
  siteCountry,
  siteDomain,
  updateSettings,
} from './lib/rules.js';

// Cloudflare answers /cdn-cgi/trace on all of these with the IP and country a request came
// from. Each exit being checked gets its own host so the checks can run side by side.
const PROBE_HOSTS = [
  'www.cloudflare.com', 'cloudflare.com', 'one.one.one.one', '1.1.1.1', '1.0.0.1',
  'cloudflare-dns.com', '1dot1dot1dot1.cloudflare-dns.com', 'dash.cloudflare.com', 'developers.cloudflare.com',
];
const PROBE_TIMEOUT_MS = 15000;
const DIRECT_TIMEOUT_MS = 6000;
const AUTO_PROBE_GAP_MS = 30 * 1000;
const RECHECK_ALARM = 'detour-recheck';
const SOON_ALARM = 'detour-check-soon';
const RECHECK_MINUTES = 5; // while an exit is down
const ROUTINE_MINUTES = 10; // with fallbacks, to notice an exit that quietly stopped working
const HTTPS_RULE_ID = 1;
const ALL_RESOURCE_TYPES = [
  'main_frame', 'sub_frame', 'stylesheet', 'script', 'image', 'font', 'object', 'xmlhttprequest',
  'ping', 'csp_report', 'media', 'websocket', 'webtransport', 'webbundle', 'other',
];
// Reason phrases some sites send with geo-blocked responses (Imgur: "200 Content not available in your country").
const BLOCK_PHRASE = /not (?:available|viewable|accessible) in your (?:country|region|location)|unavailable for legal reasons|geo-?(?:blocked|restricted)/i;
const IGNORED_ERRORS = new Set([
  'net::ERR_ABORTED',
  'net::ERR_BLOCKED_BY_CLIENT',
  'net::ERR_BLOCKED_BY_RESPONSE',
  'net::ERR_BLOCKED_BY_ORB',
  'net::ERR_CACHE_MISS',
]);
// Errors that suggest an exit stopped working (rather than the site itself failing).
const EXIT_ERRORS = /PROXY|SOCKS|TUNNEL|TIMED_OUT|CONNECTION_(?:RESET|CLOSED|FAILED|REFUSED)/;
// A detoured request that takes this long to get an answer probably sat waiting on a dead exit
// before Brave moved on to the next one.
const SLOW_CONNECT_MS = 8000;
const MAX_HOSTS_PER_TAB = 40;
const COLORS = { ok: '#0E9F7E', warn: '#C2410C', bad: '#D93025' };
const ALL_URLS = { urls: ['<all_urls>'] };
const icons = (state) => Object.fromEntries([16, 32, 48, 128].map((n) => [n, `icons/${state}-${n}.png`]));
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

let settings = null;
let rules = new Set();

const tabs = new Map(); // tabId -> { routed, blocked, stillBlocked, refused, errors }, each { host: { n, ... } }
// exits: exitKey -> { state: ok | same-country | not-detouring | down, ip, loc, error, at }
let health = { exits: {}, direct: null, lastProbeAt: 0, lastError: null, lastOk: 0, lastProxyError: null };
let lastTest = null;

let probeRoutes = null; // { probe host: PAC route } while exits are being checked
const probeErrors = new Map(); // probe host -> Brave's error code for it
let probeQuietUntil = 0; // proxy errors caused by our own checks are ignored until then

// The worker's own settings changes run one at a time, so two of them can't overwrite each other.
let settingsQueue = Promise.resolve();
function changeSettings(change) {
  const job = settingsQueue.then(() => updateSettings(change));
  settingsQueue = job.catch(() => {});
  return job;
}

function setSettings(next) {
  settings = next;
  rules = ruleSet(next.domains);
}

function isRouted(host) {
  return Boolean(host && settings.enabled && isProxyConfigured(settings) && findRule(host, rules));
}

// The route a listed domain takes: its country, or ANY.
function routeKeyFor(domain) {
  return siteCountry(settings, domain);
}

// Where an exit comes out: what the last check saw, or failing that, what it was set up for.
// (Tor shows up as the "T1" pseudo-country, so Tor exits rely on the country they were made for.)
function exitCountry(exit) {
  const loc = health.exits[exitKey(exit)]?.loc;
  return isCountry(loc) ? loc : exit.country || null;
}

// The exits a route uses, best first.
function exitsFor(key) {
  const list = orderedExits();
  return key === ANY ? list : list.filter((e) => exitCountry(e) === key);
}

function isProbeHost(host) {
  return Boolean(probeRoutes && host && Object.prototype.hasOwnProperty.call(probeRoutes, host));
}

// Restores state the worker had before Brave suspended it. Session storage lives in memory
// only, so none of this (which includes host names from your tabs) is written to disk.
const ready = (async () => {
  try {
    const { state } = await chrome.storage.session.get('state');
    if (state) {
      for (const [id, t] of Object.entries(state.tabs || {})) tabs.set(Number(id), t);
      health = { ...health, ...state.health, exits: { ...state.health?.exits } };
      lastTest = state.lastTest || null;
    }
  } catch {
    // Session storage is a convenience; starting empty is fine.
  }
  setSettings(await loadSettings());
})();

let saveTimer = 0;
function saveSoon() {
  clearTimeout(saveTimer);
  saveTimer = setTimeout(() => {
    chrome.storage.session.set({ state: { tabs: Object.fromEntries(tabs), health, lastTest } }).catch(() => {});
  }, 300);
}

/* ---------------------------------------------------------------- proxy settings */

const RANK = { ok: 0, unknown: 1, 'same-country': 2, 'not-detouring': 3, down: 4 };

function exitState(exit) {
  return health.exits[exitKey(exit)]?.state || 'unknown';
}

// Your order, except that exits known to be broken move behind the ones that work.
function orderedExits() {
  return settings.exits
    .map((exit, i) => ({ exit, i, rank: RANK[exitState(exit)] }))
    .sort((a, b) => a.rank - b.rank || a.i - b.i)
    .map((x) => x.exit);
}

let applyQueue = Promise.resolve();
let lastPac = null;
function applyProxy() {
  applyQueue = applyQueue.then(async () => {
    await ready;
    const active = settings.enabled && isProxyConfigured(settings);
    try {
      if (active || probeRoutes) {
        const pacRules = {};
        const routes = {};
        for (const domain of active ? settings.domains : []) {
          const key = routeKeyFor(domain);
          pacRules[domain] = key;
          if (routes[key]) continue;
          // A country with no exits fails closed too, unless you asked for direct fallback.
          const exits = exitsFor(key);
          routes[key] = exits.length || settings.fallbackDirect ? routeFor(exits, settings.fallbackDirect) : NO_EXIT_ROUTE;
        }
        const data = buildPac({ rules: pacRules, routes, probes: probeRoutes || {} });
        if (data !== lastPac) {
          // mandatory: if Brave ever couldn't run the script, it fails closed instead of
          // quietly sending detoured sites out directly.
          await chrome.proxy.settings.set({ scope: 'regular', value: { mode: 'pac_script', pacScript: { data, mandatory: true } } });
          lastPac = data;
        }
      } else if (lastPac !== '') {
        await chrome.proxy.settings.clear({ scope: 'regular' });
        lastPac = '';
      }
    } catch (err) {
      lastPac = null;
      console.warn('Detour: could not apply proxy settings', err);
    }
    await syncHttpsRule(active).catch((err) => console.warn('Detour: could not update the HTTPS rule', err));
    await chrome.action.setIcon({ path: icons(settings.enabled ? 'on' : 'off') }).catch(() => {});
  });
  return applyQueue;
}

// Detoured sites always use HTTPS, so neither the exit's operator (your VPN, or a Tor relay)
// nor anyone between it and the site can read or change what you load. (Sites listed by IP
// address are left alone: they rarely have certificates.) It's a session rule: kept in memory,
// added again whenever the browser starts.
let httpsRuleFor = null;
async function syncHttpsRule(active) {
  const domains = active ? settings.domains.filter((d) => !/^\d{1,3}(?:\.\d{1,3}){3}$/.test(d)) : [];
  const key = domains.join(' ');
  if (key === httpsRuleFor) return;
  httpsRuleFor = null;
  await chrome.declarativeNetRequest.updateSessionRules({
    removeRuleIds: [HTTPS_RULE_ID],
    addRules: domains.length
      ? [{
          id: HTTPS_RULE_ID,
          priority: 1,
          action: { type: 'upgradeScheme' },
          condition: { urlFilter: '|http://', requestDomains: domains, resourceTypes: ALL_RESOURCE_TYPES },
        }]
      : [],
  });
  httpsRuleFor = key;
}

chrome.storage.onChanged.addListener((changes, area) => {
  if (area !== 'local' || !('settings' in changes)) return;
  ready.then(() => {
    setSettings(normalizeSettings(changes.settings.newValue));
    applyProxy();
    refreshAllBadges();
    // New exits get checked straight away.
    if (settings.enabled && settings.exits.some((e) => !health.exits[exitKey(e)])) scheduleProbe(1500, true);
    updateRecheckAlarm();
  });
});

chrome.runtime.onInstalled.addListener(async ({ reason }) => {
  createMenus();
  await applyProxy();
  if (reason === 'install') chrome.runtime.openOptionsPage();
  else scheduleProbe(2000, true);
  updateRecheckAlarm();
});

chrome.runtime.onStartup.addListener(() => {
  applyProxy();
  // Give exits that start with Windows (wireproxy, Tor) a moment to come up.
  scheduleProbe(15000, true);
  ready.then(updateRecheckAlarm);
});

chrome.proxy.onProxyError.addListener((e) => {
  ready.then(() => {
    if (probeRoutes || Date.now() < probeQuietUntil) return; // our own checks hit a broken exit
    health.lastProxyError = { error: e.error, details: e.details, fatal: e.fatal, at: Date.now() };
    saveSoon();
    // Brave fell back to the next exit (or gave up). Find out which ones work.
    scheduleProbe(3000);
  });
});

/* ---------------------------------------------------------------- proxy passwords */

const AUTH_REJECTED = 'The proxy rejected the saved username/password';
const authTries = new Map();
const authRejected = new Set();

const bareHost = (host) => String(host || '').toLowerCase().replace(/^\[|\]$/g, '');

chrome.webRequest.onAuthRequired.addListener(
  (details, respond) => {
    // Only ever answer your own proxies' 407 challenges, never a website's password prompt.
    if (!details.isProxy || !details.challenger) {
      respond({});
      return;
    }
    ready.then(() => {
      const host = bareHost(details.challenger.host);
      const port = Number(details.challenger.port);
      const exit = settings.exits.find(
        (e) => SCHEMES[e.scheme].auth && e.username && bareHost(e.host) === host && e.port === port,
      );
      if (!settings.enabled || !exit) {
        respond({});
        return;
      }
      const tries = (authTries.get(details.requestId) || 0) + 1;
      authTries.set(details.requestId, tries);
      if (tries > 1) {
        // We already sent the saved password for this request and the proxy said no.
        // onErrorOccurred reports it (Brave's own error code for this is a vague tunnel failure).
        authRejected.add(details.requestId);
        respond({ cancel: true });
        return;
      }
      respond({ authCredentials: { username: exit.username, password: exit.password } });
    });
  },
  ALL_URLS,
  ['asyncBlocking'],
);

/* ---------------------------------------------------------------- per-tab notes */

function freshTab() {
  return { routed: {}, blocked: {}, stillBlocked: {}, refused: {}, errors: {} };
}

function tabState(tabId) {
  let t = tabs.get(tabId);
  if (!t) tabs.set(tabId, (t = freshTab()));
  return t;
}

function note(map, host, extra) {
  let entry = map[host];
  if (!entry) {
    if (Object.keys(map).length >= MAX_HOSTS_PER_TAB) return;
    entry = map[host] = { n: 0 };
  }
  entry.n += 1;
  if (extra) Object.assign(entry, extra);
}

// The reason phrase is chosen by the website, so keep it short and printable before showing it.
function blockedWhy(details) {
  if (details.statusCode === 451) return 'HTTP 451 (unavailable for legal reasons)';
  const reason = (details.statusLine || '').replace(/^\S+\s+\d{3}\s*/, '').slice(0, 200);
  if (!reason || !BLOCK_PHRASE.test(reason)) return null;
  const clean = reason.replace(/[^\x20-\x7E]+/g, ' ').trim();
  return `“${clean.length > 80 ? `${clean.slice(0, 79)}…` : clean}”`;
}

// A new page load in a tab starts a fresh set of notes.
chrome.webRequest.onBeforeRequest.addListener(
  (details) => {
    if (details.tabId < 0) return;
    ready.then(() => {
      tabs.set(details.tabId, freshTab());
      saveSoon();
      badgeSoon(details.tabId);
    });
  },
  { urls: ['<all_urls>'], types: ['main_frame'] },
);

// Brave doesn't tell extensions when it skips a broken exit, but the request is slow: a dead
// WireGuard tunnel makes it wait about 30 seconds first. A slow start means: check the exits.
const routedStarts = new Map(); // requestId -> when a detoured request started
chrome.webRequest.onBeforeRequest.addListener(
  (details) => {
    ready.then(() => {
      if (!isRouted(hostOf(details.url))) return;
      routedStarts.set(details.requestId, details.timeStamp);
      if (routedStarts.size > 500) routedStarts.delete(routedStarts.keys().next().value);
    });
  },
  ALL_URLS,
);

chrome.webRequest.onResponseStarted.addListener((details) => {
  const start = routedStarts.get(details.requestId);
  routedStarts.delete(details.requestId);
  if (start && !details.fromCache && details.timeStamp - start > SLOW_CONNECT_MS) ready.then(() => scheduleProbe(1000));
}, ALL_URLS);

chrome.webRequest.onCompleted.addListener((details) => {
  authTries.delete(details.requestId);
  authRejected.delete(details.requestId);
  routedStarts.delete(details.requestId);
  ready.then(() => {
    const host = hostOf(details.url);
    if (!host || isProbeHost(host)) return;
    const routed = isRouted(host);
    const why = blockedWhy(details);
    if (routed && !details.fromCache) health.lastOk = Date.now();
    if (details.tabId < 0 || (!routed && !why)) return;
    const t = tabState(details.tabId);
    if (routed) {
      if (!details.fromCache) note(t.routed, host);
      if (why) note(t.stillBlocked, host, { why });
      // Some sites turn away busy or well-known exits, Tor's especially (Imgur answers 429 or 403).
      else if (details.statusCode === 429 || details.statusCode === 403) note(t.refused, host, { status: details.statusCode });
      delete t.errors[host];
    } else {
      note(t.blocked, host, { why });
    }
    saveSoon();
    badgeSoon(details.tabId);
  });
}, ALL_URLS);

chrome.webRequest.onErrorOccurred.addListener((details) => {
  authTries.delete(details.requestId);
  routedStarts.delete(details.requestId);
  const rejected = authRejected.delete(details.requestId);
  const error = rejected ? AUTH_REJECTED : details.error;
  ready.then(() => {
    const host = hostOf(details.url);
    if (isProbeHost(host)) {
      // ERR_ABORTED is our own timeout; keep the more useful "timed out".
      if (error !== 'net::ERR_ABORTED') probeErrors.set(host, error);
      return;
    }
    if (IGNORED_ERRORS.has(details.error) && !rejected) return;
    if (!isRouted(host)) return;
    const key = routeKeyFor(findRule(host, rules));
    if (key !== ANY && !exitsFor(key).length && !settings.fallbackDirect) {
      // Not a broken exit: there's no exit in that country at all.
      if (details.tabId >= 0) {
        note(tabState(details.tabId).errors, host, { error: `no-exit:${key}` });
        badgeSoon(details.tabId);
      }
      saveSoon();
      return;
    }
    health.lastError = { error, at: Date.now() };
    if (details.tabId >= 0) {
      note(tabState(details.tabId).errors, host, { error });
      badgeSoon(details.tabId);
    }
    if (EXIT_ERRORS.test(error) || rejected) scheduleProbe(3000);
    saveSoon();
  });
}, ALL_URLS);

chrome.tabs.onRemoved.addListener((tabId) => {
  ready.then(() => {
    if (tabs.delete(tabId)) saveSoon();
  });
});

/* ---------------------------------------------------------------- toolbar badge */

const badgeTimers = new Map();
function badgeSoon(tabId) {
  if (tabId < 0 || badgeTimers.has(tabId)) return;
  badgeTimers.set(
    tabId,
    setTimeout(() => {
      badgeTimers.delete(tabId);
      renderBadge(tabId);
    }, 150),
  );
}

async function refreshAllBadges() {
  for (const tab of await chrome.tabs.query({})) badgeSoon(tab.id);
}

function plural(n, word) {
  return `${n} ${word}${n === 1 ? '' : 's'}`;
}

async function renderBadge(tabId) {
  const t = tabs.get(tabId);
  let text = '';
  let color = COLORS.ok;
  let title = 'Detour';
  if (!settings.enabled) {
    title = 'Detour is off';
  } else if (!isProxyConfigured(settings)) {
    text = '?';
    color = COLORS.warn;
    title = 'Detour: set up an exit';
  } else if (t) {
    const errors = Object.keys(t.errors).length;
    const still = Object.keys(t.stillBlocked).length;
    const pending = Object.keys(t.blocked).filter((h) => !findRule(h, rules)).length;
    const detoured = Object.values(t.routed).reduce((sum, e) => sum + e.n, 0);
    if (errors) {
      text = '!';
      color = COLORS.bad;
      title = 'Detour couldn’t get some of this page through your exits';
    } else if (still) {
      text = '!';
      color = COLORS.warn;
      title = 'Detoured, but still blocked. Check which country your exit is in.';
    } else if (pending) {
      text = String(pending);
      color = COLORS.warn;
      title = `${plural(pending, 'blocked site')} on this page. Click to detour.`;
    } else if (detoured) {
      text = detoured > 999 ? '999+' : String(detoured);
      title = `Detour sent ${plural(detoured, 'request')} on this page through your exits`;
    }
  }
  try {
    await chrome.action.setBadgeText({ tabId, text });
    if (text) {
      await chrome.action.setBadgeBackgroundColor({ tabId, color });
      await chrome.action.setBadgeTextColor({ tabId, color: '#FFFFFF' });
    }
    await chrome.action.setTitle({ tabId, title });
  } catch {
    // The tab closed in the meantime.
  }
}

/* ---------------------------------------------------------------- right-click menu */

function createMenus() {
  chrome.contextMenus.removeAll(() => {
    chrome.contextMenus.create({
      id: 'detour-site',
      title: 'Route this site through Detour',
      contexts: ['image', 'video', 'audio', 'link'],
    });
  });
}

chrome.contextMenus.onClicked.addListener(async (info, tab) => {
  const url = info.srcUrl || info.linkUrl || '';
  const host = isWebUrl(url) ? hostOf(url) : null;
  if (!host) return;
  const next = await changeSettings((s) => {
    if (!findRule(host, ruleSet(s.domains))) s.domains.push(siteDomain(host));
    s.enabled = true;
  });
  await ready;
  setSettings(next);
  if (!isProxyConfigured(next)) {
    chrome.runtime.openOptionsPage();
    return;
  }
  // Apply now rather than waiting for storage.onChanged, so the reload below is detoured.
  await applyProxy();
  // Media that already failed has to be fetched again; links will just work when clicked.
  if (info.srcUrl && tab?.id >= 0) chrome.tabs.reload(tab.id);
});

/* ---------------------------------------------------------------- checking exits */

async function trace(host, timeoutMs) {
  const ctl = new AbortController();
  const timer = setTimeout(() => ctl.abort(), timeoutMs);
  try {
    // No marker in the URL: to Cloudflare this is an ordinary trace request.
    const res = await fetch(`https://${host}/cdn-cgi/trace`, {
      cache: 'no-store',
      credentials: 'omit',
      redirect: 'error',
      signal: ctl.signal,
    });
    if (!res.ok) return { error: `HTTP ${res.status}` };
    const fields = Object.fromEntries(
      (await res.text())
        .slice(0, 4096)
        .split('\n')
        .map((line) => line.split('='))
        .filter((pair) => pair.length === 2),
    );
    if (!/^[0-9a-f.:]{3,45}$/i.test(fields.ip || '')) return { error: 'unexpected reply' };
    return { ip: fields.ip, loc: /^[A-Z0-9]{2}$/.test(fields.loc || '') ? fields.loc : null };
  } catch (err) {
    return { error: err.name === 'AbortError' ? 'timed out' : 'connection failed' };
  } finally {
    clearTimeout(timer);
  }
}

function classify(via, direct) {
  if (via.error) return { state: 'down', error: via.detail || via.error };
  const seen = { ip: via.ip, loc: via.loc };
  if (direct?.ip && (via.ip === direct.ip || direct.ips?.includes(via.ip))) return { state: 'not-detouring', ...seen };
  if (direct?.loc && via.loc && via.loc === direct.loc) return { state: 'same-country', ...seen };
  return { state: 'ok', ...seen };
}

const isNotRunning = (error) => /PROXY_CONNECTION_FAILED|CONNECTION_REFUSED/.test(error || '');

// Brave reports why a request failed a moment after fetch() gives up; wait briefly for it.
async function probeError(host) {
  for (let i = 0; i < 12 && !probeErrors.has(host); i++) await sleep(50);
  return probeErrors.get(host) || null;
}

// Asks Cloudflare which IP and country requests appear to come from through each exit (by
// routing one test host per exit through it for a few seconds). Checks you start also ask
// directly, to compare with your own IP and country. Background checks reuse the last answer
// instead, so Cloudflare doesn't see your own IP and your exits' IPs side by side every time.
let probeChain = Promise.resolve();
function runProbe(exits, { record, fresh }) {
  const job = probeChain.then(async () => {
    await ready;
    const hosts = PROBE_HOSTS.filter((h) => !isRouted(h));
    let directOk = health.direct;
    if (fresh) {
      // Asks by name (IPv6 if this PC has it) and by IPv4 address, so an exit that doesn't detour
      // is recognised by your IP whichever kind of connection it makes.
      const named = hosts.find((host) => !/^\d/.test(host));
      const v4 = hosts.find((host) => /^\d/.test(host));
      const answers = (await Promise.all([named, v4].filter(Boolean).map((host) => trace(host, DIRECT_TIMEOUT_MS)))).filter((a) => !a.error);
      directOk = answers.length ? { ip: answers[0].ip, loc: answers[0].loc, ips: [...new Set(answers.map((a) => a.ip))] } : null;
    }
    const results = [];
    try {
      for (let start = 0; start < exits.length && hosts.length; start += hosts.length) {
        const batch = exits.slice(start, start + hosts.length);
        probeErrors.clear();
        probeRoutes = Object.fromEntries(batch.map((exit, i) => [hosts[i], proxyToken(exit)]));
        await applyProxy();
        await sleep(250);
        results.push(
          ...(await Promise.all(
            batch.map(async (exit, i) => {
              const via = await trace(hosts[i], PROBE_TIMEOUT_MS);
              if (via.error) via.detail = await probeError(hosts[i]);
              return { exit, key: exitKey(exit), at: Date.now(), ...classify(via, directOk) };
            }),
          )),
        );
      }
    } finally {
      probeRoutes = null;
      probeQuietUntil = Date.now() + 3000;
      if (record) recordHealth(results, directOk);
      await applyProxy();
    }
    return { at: Date.now(), direct: directOk, results };
  });
  probeChain = job.catch(() => {});
  return job;
}

function recordHealth(results, direct, { prune = true } = {}) {
  for (const r of results) {
    health.exits[r.key] = { state: r.state, ip: r.ip || null, loc: r.loc || null, error: r.error || null, at: r.at };
  }
  if (prune) {
    const keep = new Set(settings.exits.map(exitKey));
    for (const key of Object.keys(health.exits)) if (!keep.has(key)) delete health.exits[key];
  }
  if (direct) health.direct = { ip: direct.ip, ips: direct.ips || [direct.ip], loc: direct.loc, at: direct.at || Date.now() };
  health.lastProbeAt = Date.now();
  saveSoon();
  updateRecheckAlarm();
  rememberCountries(results).catch((err) => console.warn('Detour: could not save exit countries', err));
}

// Saves where each exit came out, so that after a restart sites go to the right exits before
// the first check has finished.
async function rememberCountries(results) {
  const seen = new Map(results.filter((r) => isCountry(r.loc)).map((r) => [r.key, r.loc]));
  if (!settings.exits.some((e) => seen.has(exitKey(e)) && e.country !== seen.get(exitKey(e)))) return;
  setSettings(
    await changeSettings((s) => {
      for (const e of s.exits) if (seen.has(exitKey(e))) e.country = seen.get(exitKey(e));
    }),
  );
  await applyProxy();
}

function probeConfigured() {
  if (!settings.enabled || !isProxyConfigured(settings)) return Promise.resolve(null);
  return runProbe(settings.exits, { record: true, fresh: false });
}

// Checks soon after something suggests an exit broke, but no more than once every 30 seconds
// unless `force` (new exits, startup). Longer waits use an alarm, which survives Brave
// suspending this worker.
let probeTimer = 0;
function scheduleProbe(delay, force = false) {
  const wait = force ? delay : Math.max(delay, health.lastProbeAt + AUTO_PROBE_GAP_MS - Date.now());
  if (wait > 20000) {
    chrome.alarms.create(SOON_ALARM, { when: Date.now() + wait });
    return;
  }
  if (probeTimer && !force) return;
  clearTimeout(probeTimer);
  probeTimer = setTimeout(() => {
    probeTimer = 0;
    ready.then(() => probeConfigured()).catch((err) => console.warn('Detour: exit check failed', err));
  }, wait);
}

// Brave quietly moves on to the next exit when one fails and doesn't tell extensions, so with
// fallbacks Detour looks every few minutes. While an exit is down it looks more often, so the
// exit is used again soon after it recovers.
function updateRecheckAlarm() {
  const active = settings.enabled && isProxyConfigured(settings);
  const down = active && settings.exits.some((e) => exitState(e) === 'down');
  const period = down ? RECHECK_MINUTES : active && settings.exits.length > 1 ? ROUTINE_MINUTES : 0;
  if (!period) {
    chrome.alarms.clear(RECHECK_ALARM).catch(() => {});
    return;
  }
  chrome.alarms.get(RECHECK_ALARM).then((a) => {
    if (!a || a.periodInMinutes !== period) chrome.alarms.create(RECHECK_ALARM, { periodInMinutes: period });
  });
}

chrome.alarms.onAlarm.addListener((alarm) => {
  if (alarm.name !== RECHECK_ALARM && alarm.name !== SOON_ALARM) return;
  ready.then(() => probeConfigured()).catch(() => {});
});

async function runTest() {
  // Settings may have been saved a moment ago; don't wait for storage.onChanged to catch up.
  setSettings(await loadSettings());
  if (!isProxyConfigured(settings)) return { error: 'Set up an exit first.' };
  if (!settings.enabled) return { error: 'Detour is switched off.' };
  const probe = await runProbe(settings.exits, { record: true, fresh: true });
  lastTest = {
    at: probe.at,
    fallback: settings.fallbackDirect,
    direct: probe.direct,
    exits: probe.results.map((r) => ({ key: r.key, label: describeProxy(r.exit), state: r.state, ip: r.ip, loc: r.loc, error: r.error })),
  };
  saveSoon();
  return lastTest;
}

// A scan that's already running is shared: two settings tabs opened together (or a double
// click) would otherwise each scan, and the later one would undo changes made in between.
const scans = new Map(); // 'all' or 'tor' -> the scan in progress
function scanLocalExits(kind) {
  if (!scans.has(kind)) scans.set(kind, runScan(kind).finally(() => scans.delete(kind)));
  return scans.get(kind);
}

// Looks for proxies running on this computer (only ever 127.0.0.1): everywhere "Find exits on
// this PC" looks ('all'), or just Tor Browser and the Tor service ('tor'). A full scan puts the
// ones that answer at the top of your list, with Tor last because it's the slowest. Finding Tor
// adds it at the end and leaves everything else alone.
async function runScan(kind) {
  setSettings(await loadSettings());
  const ports = kind === 'tor' ? TOR_PORTS : SCAN_PORTS;
  const known = new Map(settings.exits.map((e) => [exitKey(e), e]));
  const candidates = ports.map((port) => {
    const exit = { scheme: 'socks5', host: '127.0.0.1', port, username: '', password: '', label: localExitLabel(port), country: '' };
    return known.get(exitKey(exit)) || exit;
  });
  const probe = await runProbe(candidates, { record: false, fresh: true });
  const found = probe.results
    .filter((r) => !(r.state === 'down' && isNotRunning(r.error)))
    .sort((a, b) => (a.loc === 'T1') - (b.loc === 'T1') || ports.indexOf(a.exit.port) - ports.indexOf(b.exit.port));
  if (found.length) {
    // Record first, so the settings change below doesn't trigger a second check.
    recordHealth(found, probe.direct, { prune: false });
    const next = await changeSettings((s) => {
      const scanned = (e) => isLocalExit(e) && ports.includes(e.port);
      const local = found.map((r) => ({
        ...r.exit,
        label: r.exit.label || (r.loc === 'T1' ? 'Tor' : ''),
        country: isCountry(r.loc) ? r.loc : r.exit.country,
      }));
      const others = s.exits.filter((e) => !scanned(e));
      s.exits = (kind === 'tor' ? [...others, ...local] : [...local, ...others]).slice(0, MAX_EXITS);
    });
    setSettings(next);
    await applyProxy();
  }
  return {
    at: probe.at,
    direct: probe.direct,
    found: found.map((r) => ({ key: r.key, label: describeProxy(r.exit), state: r.state, ip: r.ip, loc: r.loc, error: r.error })),
  };
}

/* ---------------------------------------------------------------- popup / options API */

async function statusFor(tabId) {
  const { levelOfControl } = await chrome.proxy.settings.get({ incognito: false });
  return {
    settings: {
      enabled: settings.enabled,
      domains: settings.domains,
      fallbackDirect: settings.fallbackDirect,
      defaultCountry: settings.defaultCountry,
      siteCountries: settings.siteCountries,
      // Passwords stay in the background worker.
      exits: settings.exits.map((e) => ({
        key: exitKey(e),
        scheme: e.scheme,
        host: e.host,
        port: e.port,
        label: e.label,
        country: exitCountry(e),
        hasAuth: Boolean(e.username),
        clearText: sendsPasswordInClear(e),
        showsSiteNames: showsSiteNames(e),
        local: isLocalExit(e),
      })),
    },
    configured: isProxyConfigured(settings),
    control: levelOfControl,
    order: settings.enabled ? orderedExits().map(exitKey) : [],
    // For each country in use (and the default), the exits it goes through, best first.
    routes: Object.fromEntries(
      [...new Set([settings.defaultCountry, ...settings.domains.map(routeKeyFor)])].map((key) => [key, exitsFor(key).map(exitKey)]),
    ),
    tab: tabs.get(tabId) || null,
    health,
    lastTest,
  };
}

chrome.runtime.onMessage.addListener((msg, sender, sendResponse) => {
  // Only Detour's own pages may ask (it has no content scripts, so web pages can't anyway).
  if (sender.id !== chrome.runtime.id || !String(sender.url || '').startsWith(chrome.runtime.getURL(''))) return false;
  const handlers = {
    status: () => statusFor(Number(msg.tabId)),
    test: () => runTest(),
    scan: () => scanLocalExits('all'),
    findTor: () => scanLocalExits('tor'),
    // A background-style check (no direct request), e.g. after restarting an exit.
    check: () => probeConfigured(),
  };
  const handler = handlers[msg?.type];
  if (!handler) return false;
  ready
    .then(handler)
    .then(sendResponse, (err) => sendResponse({ error: String(err?.message || err) }));
  return true;
});
