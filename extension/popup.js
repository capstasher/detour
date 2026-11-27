import { ANY, describeProxy, findRule, hostOf, isWebUrl, ruleSet, siteCountry, siteDomain, updateSettings } from './lib/rules.js';
import { countryName, errorHint, errorLabel, exitPlace, fillCountrySelect, h, renderTest, shortError } from './ui.js';

const $ = (id) => document.getElementById(id);
const RECENT = 10 * 60 * 1000;

let tab = null;
let status = null;
let changedRules = false;

async function currentTab() {
  // popup.html?tab=123 shows another tab's notes (handy when the popup is opened as a page).
  const forced = Number(new URLSearchParams(location.search).get('tab'));
  if (forced) return chrome.tabs.get(forced).catch(() => null);
  const [active] = await chrome.tabs.query({ active: true, currentWindow: true });
  return active || null;
}

async function refresh() {
  status = await chrome.runtime.sendMessage({ type: 'status', tabId: tab?.id ?? -1 });
  if (!status || status.error) {
    $('alerts').replaceChildren(alertBox('bad', `Detour’s background worker didn’t answer${status?.error ? `: ${status.error}` : ''}.`));
    return;
  }
  render();
}

function alertBox(tone, text, action) {
  return h('div', { class: `alert ${tone}` }, h('span', { class: `dot ${tone}` }), h('p', {}, text, action ? h('br') : null, action));
}

function row(tone, name, note, end) {
  return h(
    'li',
    {},
    h('span', { class: `dot ${tone}` }),
    h('span', { class: 'text' }, h('span', { class: 'name', title: name }, name), note ? h('span', { class: 'note' }, note) : null),
    end,
  );
}

// The site this page belongs to on your list, if any.
function pageRule() {
  const pageHost = isWebUrl(tab?.url) ? hostOf(tab.url) : null;
  return pageHost ? findRule(pageHost, ruleSet(status.settings.domains)) : null;
}

// The country this page's detours go to (or, for a page that isn't detoured, the default).
function pageCountry() {
  const rule = pageRule();
  return rule ? siteCountry(status.settings, rule) : status.settings.defaultCountry;
}

function render() {
  const s = status.settings;
  $('enabled').checked = s.enabled;
  document.body.classList.toggle('off', !s.enabled);
  const look = s.enabled ? 'on' : 'off'; // same as the toolbar: greyed out and asleep when off
  $('logo').srcset = `icons/${look}-32.png 1x, icons/${look}-48.png 2x`;
  const sites = `${s.domains.length} site${s.domains.length === 1 ? '' : 's'}`;
  const countries = new Set(s.domains.map((d) => siteCountry(s, d)));
  const where = countries.size > 1 ? `${countries.size} countries` : exitSummary(countries.size ? [...countries][0] : s.defaultCountry);
  $('summary').textContent = !status.configured ? 'No exit set up yet' : s.enabled ? `${sites} → ${where}` : 'Off: everything connects directly';
  renderAlerts();
  renderPage();
  const recentTest = status.lastTest && Date.now() - status.lastTest.at < RECENT ? status.lastTest : null;
  renderTest($('test-result'), recentTest);
}

// Where a country's detours currently go: the first of its exits that Brave will try and that
// isn't known to be broken.
function activeExit(country) {
  const keys = status.routes[country] || [];
  const key = keys.find((k) => status.health.exits[k]?.state !== 'down') || keys[0];
  return { key, count: keys.length, exit: status.settings.exits.find((e) => e.key === key), entry: status.health.exits[key] };
}

function exitSummary(country) {
  const { exit, entry, count } = activeExit(country);
  if (!exit) return `no exit in ${countryName(country)}`;
  const where = (entry?.state === 'ok' && exitPlace(exit, entry)) || describeProxy(exit);
  const extra = count - 1;
  return extra > 0 ? `${where} (+${extra} fallback${extra === 1 ? '' : 's'})` : where;
}

// What the last checks say about a country's exits, most important first.
function exitAlerts(country) {
  const keys = status.routes[country] || [];
  const exits = status.settings.exits.filter((e) => keys.includes(e.key));
  if (!exits.length) {
    const rule = pageRule();
    const who = rule ? `${rule} is set to go through` : 'Sites go through';
    return [alertBox('warn', `${who} ${countryName(country)}, but none of your exits are there. Add one, or choose another country.`, settingsButton())];
  }
  const entries = exits.map((e) => status.health.exits[e.key]);
  if (entries.length && entries.every((x) => x?.state === 'down')) {
    const err = entries[0].error || '';
    const there = country === ANY ? '' : ` in ${countryName(country)}`;
    const what = exits.length > 1 ? `None of your exits${there} are working` : `Your exit${there} isn’t working`;
    return [alertBox('bad', `${what} (${errorLabel(err).toLowerCase()}). ${errorHint(err)}`, settingsButton())];
  }
  const alerts = [];
  const { key, entry, exit } = activeExit(country);
  // Exit numbers as in settings.
  const number = (k) => status.settings.exits.findIndex((e) => e.key === k) + 1;
  const n = number(key);
  const first = number(exits[0].key);
  const which = n > 1 ? `Exit ${n}` : 'Your exit';
  if (entries[0]?.state === 'down' && key !== exits[0].key) {
    const where = entry?.state === 'ok' ? ` (${exitPlace(exit, entry)})` : '';
    alerts.push(alertBox('warn', `Exit ${first} isn’t working (${errorLabel(entries[0].error).toLowerCase()}), so Detour is using exit ${n}${where}.`));
  }
  if (entry?.state === 'same-country') {
    alerts.push(alertBox('warn', `${which} is in ${countryName(entry.loc)}, the same country as you, so blocks there still apply. Use a VPN server somewhere else.`));
  } else if (entry?.state === 'not-detouring') {
    alerts.push(alertBox('warn', `${which} connects, but sites still see your own IP address, so it isn’t going through a VPN.`));
  }
  return alerts;
}

function settingsButton() {
  return h('button', { class: 'btn small', type: 'button', onclick: openSettings }, 'Open settings');
}

function renderAlerts() {
  const s = status.settings;
  const box = $('alerts');
  box.replaceChildren();
  if (!status.configured) {
    box.append(alertBox('warn', 'Set up an exit (a VPN connection, Tor or a proxy) to start detouring.', settingsButton()));
    return;
  }
  if (!s.enabled) return;
  if (status.control === 'controlled_by_other_extensions') {
    box.append(alertBox('bad', 'Another extension (often a VPN extension) controls Brave’s proxy settings, so Detour can’t route anything. Turn that extension off.'));
  } else if (status.control === 'not_controllable') {
    box.append(alertBox('bad', 'Brave’s proxy settings are locked by a policy on this computer.'));
  }
  const exitBoxes = exitAlerts(pageCountry());
  if (exitBoxes.length) {
    box.append(...exitBoxes);
    return;
  }
  const err = status.health?.lastError;
  if (err && err.at > (status.health.lastOk || 0) && Date.now() - err.at < RECENT) {
    box.append(alertBox('bad', `Some requests didn’t get through your exits (${shortError(err.error)}). ${errorHint(err.error)}`));
  }
}

function renderPage() {
  const list = $('page-list');
  const pageHost = isWebUrl(tab?.url) ? hostOf(tab.url) : null;
  $('page-host').textContent = pageHost || '';
  $('page-host').title = pageHost || '';
  list.replaceChildren();
  $('site-row').hidden = !pageHost;
  if (!pageHost) {
    list.append(h('li', { class: 'empty' }, 'Open a website to see what Detour does there.'));
    return;
  }

  const s = status.settings;
  const rules = ruleSet(s.domains);
  const t = { routed: {}, blocked: {}, stillBlocked: {}, refused: {}, errors: {}, ...status.tab };

  for (const [host, e] of Object.entries(t.errors)) {
    const label = errorLabel(e.error);
    list.append(row('bad', host, `Didn’t load: ${label.charAt(0).toLowerCase()}${label.slice(1)}`));
  }
  for (const host of Object.keys(t.stillBlocked)) {
    list.append(row('warn', host, 'Went through your exit but is still blocked. Is the exit in your own country?'));
  }
  for (const [host, e] of Object.entries(t.refused)) {
    if (t.errors[host] || t.stillBlocked[host]) continue;
    list.append(row('warn', host, `Turned your exit away (HTTP ${e.status}). Sites do this to busy shared exits such as Tor and free VPN servers; another exit may work.`));
  }
  for (const [host, e] of Object.entries(t.blocked)) {
    if (findRule(host, rules)) {
      list.append(row('ok', host, 'Added. Reload the page to load it through Detour.'));
    } else {
      const domain = siteDomain(host);
      const button = h('button', { class: 'btn small primary', type: 'button', title: `Detour ${domain}`, onclick: () => addDomain(domain) }, 'Detour');
      list.append(row('warn', host, `Looks geo-blocked: ${e.why}`, button));
    }
  }
  for (const [host, e] of Object.entries(t.routed)) {
    if (t.errors[host] || t.stillBlocked[host] || t.refused[host]) continue;
    list.append(row('ok', host, null, h('span', { class: 'count' }, `${e.n} detoured`)));
  }
  if (!list.children.length) {
    list.append(h('li', { class: 'empty' }, s.enabled ? 'Nothing on this page needed a detour.' : 'Detour is off.'));
  }

  const matched = findRule(pageHost, rules);
  $('site-domain').textContent = matched || siteDomain(pageHost);
  $('site-toggle').checked = Boolean(matched);
  $('site-country-row').hidden = !matched;
  if (matched && document.activeElement !== $('site-country')) {
    const have = [...new Set(s.exits.map((e) => e.country).filter(Boolean))];
    fillCountrySelect($('site-country'), {
      first: [['', `Default (${countryName(s.defaultCountry)})`], [ANY, 'Any country']],
      have,
      value: s.siteCountries[matched] || '',
    });
  }
  $('reload').hidden = !changedRules;
}

async function addDomain(domain) {
  changedRules = true;
  await updateSettings((s) => {
    if (!s.domains.includes(domain)) s.domains.push(domain);
    s.enabled = true;
  });
}

async function removeDomain(domain) {
  changedRules = true;
  await updateSettings((s) => {
    s.domains = s.domains.filter((d) => d !== domain);
    delete s.siteCountries[domain];
  });
}

$('site-country').addEventListener('change', (e) => {
  const domain = $('site-domain').textContent;
  changedRules = true;
  updateSettings((s) => {
    if (e.target.value) s.siteCountries[domain] = e.target.value;
    else delete s.siteCountries[domain];
  });
});

function openSettings() {
  chrome.runtime.openOptionsPage();
  window.close();
}

$('enabled').addEventListener('change', (e) => {
  updateSettings((s) => {
    s.enabled = e.target.checked;
  });
});

$('site-toggle').addEventListener('change', (e) => {
  const domain = $('site-domain').textContent;
  if (e.target.checked) addDomain(domain);
  else removeDomain(domain);
});

$('reload').addEventListener('click', () => {
  if (tab) chrome.tabs.reload(tab.id);
  window.close();
});

$('settings').addEventListener('click', openSettings);

$('test').addEventListener('click', async () => {
  const button = $('test');
  button.disabled = true;
  button.textContent = 'Testing…';
  try {
    renderTest($('test-result'), await chrome.runtime.sendMessage({ type: 'test' }));
  } finally {
    button.disabled = false;
    button.textContent = 'Test connection';
  }
});

let refreshTimer = 0;
chrome.storage.onChanged.addListener((changes, area) => {
  if (area !== 'local' || !changes.settings) return;
  clearTimeout(refreshTimer);
  refreshTimer = setTimeout(refresh, 50);
});

tab = await currentTab();
await refresh();
