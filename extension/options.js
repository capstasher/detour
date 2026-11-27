import {
  ANY,
  IMGUR_DOMAINS,
  LOCAL_EXIT_PORTS,
  MAX_EXITS,
  PROXY_PRESETS,
  SCHEMES,
  describeProxy,
  exitKey,
  isLoopbackHost,
  isValidProxyHost,
  loadSettings,
  normalizeDomain,
  normalizeExit,
  normalizeSettings,
  siteCountry,
  updateSettings,
} from './lib/rules.js';
import { STATE_TONE, countryName, describeTest, exitStatusText, fillCountrySelect, h, renderTest, timeAgo } from './ui.js';

const $ = (id) => document.getElementById(id);
const ask = (message) => chrome.runtime.sendMessage(message);

let settings = await loadSettings();
let status = null;

/* ---------------------------------------------------------------- on/off */

$('enabled').addEventListener('change', (e) => {
  updateSettings((s) => {
    s.enabled = e.target.checked;
  });
});

/* ---------------------------------------------------------------- exits */

// The countries your exits come out in (as far as Detour knows).
function exitCountries() {
  const exits = status?.settings.exits || settings.exits;
  return [...new Set(exits.map((e) => e.country).filter(Boolean))];
}

function renderExits() {
  const list = $('exit-list');
  const exits = status?.settings.exits || [];
  const health = status?.health.exits || {};
  // Each country's first exit that isn't down is the one in use.
  const inUse = new Set(Object.values(status?.routes || {}).map((keys) => keys.find((k) => health[k]?.state !== 'down')));
  list.replaceChildren(
    ...exits.map((e, i) => {
      const entry = health[e.key];
      const state = entry?.state || 'unknown';
      const tor = entry?.loc === 'T1';
      const place = e.country ? countryName(e.country) + (tor ? ' (Tor)' : '') : tor ? 'the Tor network' : '';
      const detail = state === 'ok' ? entry.ip : exitStatusText(entry);
      const checked = entry?.at ? `checked ${timeAgo(entry.at)}` : '';
      return h(
        'li',
        { class: 'exit' },
        h('span', { class: `dot ${STATE_TONE[state] || 'idle'}`, title: state }),
        h(
          'div',
          { class: 'exit-text' },
          h(
            'span',
            { class: 'exit-name' },
            `Exit ${i + 1}${place ? ` · ${place}` : ''}`,
            inUse.has(e.key) && settings.enabled ? h('span', { class: 'pill' }, 'in use') : null,
          ),
          h('span', { class: 'exit-status' }, [e.label, detail, checked].filter(Boolean).join(' · ')),
          h('span', { class: 'exit-addr' }, describeProxy(e) + (e.hasAuth ? ' · with login' : '')),
          e.clearText
            ? h('span', { class: 'warn-text small' }, 'Its password, and the names of the sites sent through it, travel unencrypted (HTTP type).')
            : e.showsSiteNames
              ? h('span', { class: 'warn-text small' }, `Not encrypted on the way to the proxy: your network can see the names of the sites sent through it (not what’s on them). Use HTTPS if it’s offered.`)
              : null,
        ),
        h(
          'div',
          { class: 'exit-actions' },
          h('button', { class: 'icon-btn', type: 'button', title: 'Try this exit earlier', 'aria-label': `Move exit ${i + 1} up`, disabled: i === 0, onclick: () => moveExit(i, -1) }, '↑'),
          h('button', { class: 'icon-btn', type: 'button', title: 'Try this exit later', 'aria-label': `Move exit ${i + 1} down`, disabled: i === exits.length - 1, onclick: () => moveExit(i, 1) }, '↓'),
          h('button', { class: 'icon-btn remove', type: 'button', title: 'Remove this exit', 'aria-label': `Remove exit ${i + 1}`, onclick: () => removeExit(e) }, '×'),
        ),
      );
    }),
  );
  $('exit-empty').hidden = exits.length > 0;
  const full = exits.length >= MAX_EXITS;
  $('add-open').disabled = full;
  $('add-open').title = full ? `Detour can use up to ${MAX_EXITS} exits` : '';
}

function moveExit(i, dir) {
  return updateSettings((s) => {
    const j = i + dir;
    if (j < 0 || j >= s.exits.length) return;
    [s.exits[i], s.exits[j]] = [s.exits[j], s.exits[i]];
  });
}

function removeExit(e) {
  return updateSettings((s) => {
    s.exits = s.exits.filter((x) => exitKey(x) !== e.key);
  });
}

/* ---------------------------------------------------------------- add exits */

const SOURCES = [
  { id: 'tor', name: 'Tor', hint: 'free, no account' },
  { id: 'proxy', name: 'A proxy', hint: 'from your VPN or a proxy service' },
  { id: 'local', name: 'On this computer', hint: 'SSH tunnel, wireproxy…' },
];
let source = null;

const link = (href, text) => h('a', { href, target: '_blank', rel: 'noopener noreferrer' }, text);

function renderSources() {
  $('sources').replaceChildren(
    ...SOURCES.map((s) =>
      h(
        'button',
        { id: `source-${s.id}`, class: 'preset', type: 'button', 'aria-pressed': String(source === s.id), onclick: () => chooseSource(s.id) },
        h('b', {}, s.name),
        h('span', {}, s.hint),
      ),
    ),
  );
}

function chooseSource(id) {
  source = id;
  renderSources();
  renderSourceSteps();
  showForm(id === 'proxy');
  $('add-status').hidden = true;
}

function renderSourceSteps() {
  const box = $('source-steps');
  if (source === 'tor') {
    box.replaceChildren(
      h(
        'ol',
        { class: 'steps' },
        h('li', {}, 'Open ', link('https://www.torproject.org/download/', 'Tor Browser'), ' (download it first if you need to) and click Connect.'),
        h('li', {}, 'Keep it open while you browse; minimised is fine. Detour sends detoured sites through its connection.'),
      ),
      h('p', { class: 'muted small' }, 'Tor is slower than a VPN, some sites refuse it, and it can’t pick a country, so it’s used for sites set to Any country. The Tor service (port 9050) works too.'),
      h('div', { class: 'actions-row' }, h('button', { id: 'find-tor', class: 'btn primary', type: 'button', onclick: (e) => findTor(e.target) }, 'Find Tor')),
    );
  } else if (source === 'proxy') {
    box.replaceChildren(
      h('p', { class: 'small' }, 'Some VPNs and proxy services give you a proxy address and port, with a username and password. Choose HTTPS if they offer it, so the password and the sites you visit stay encrypted on the way.'),
    );
  } else if (source === 'local') {
    box.replaceChildren(
      h('p', { class: 'small' }, 'Detour can use a proxy that runs on this computer, such as:'),
      h(
        'ul',
        { class: 'steps' },
        h('li', {}, 'an SSH tunnel to your own server: ', h('code', {}, 'ssh -D 1080 you@server')),
        h('li', {}, link('https://github.com/windtf/wireproxy', 'wireproxy'), ' with a WireGuard file from your VPN (Proton VPN’s free plan works), its SOCKS5 proxy on ', h('code', {}, `127.0.0.1:${LOCAL_EXIT_PORTS[0]}`), ` (${LOCAL_EXIT_PORTS[1]} and up for more)`),
        h('li', {}, 'the Tor service (port 9050) or Tor Browser (port 9150)'),
      ),
      h('div', { class: 'actions-row' }, h('button', { class: 'btn primary', type: 'button', onclick: () => scan() }, 'Find exits on this PC')),
    );
  } else {
    box.replaceChildren(h('p', { class: 'muted small' }, 'Choose where the exit comes from. You can add several, for fallbacks or for other countries.'));
  }
}

// A note under the add-exits choices. `face` adds Ukai-tan (happy or worried); `extra` adds
// more lines or buttons.
function showStatus(tone, text, { face = null, extra = [] } = {}) {
  const box = $('add-status');
  box.hidden = false;
  box.className = `add-status ${tone}${face ? ' with-face' : ''}`;
  const body = h('div', { class: 'status-body' }, h('span', {}, text), ...extra);
  box.replaceChildren(...[face ? h('img', { src: `art/${face}.png`, width: 40, height: 40, alt: '' }) : null, body].filter(Boolean));
  if ($('add-panel').hidden) openAddPanel(true);
}

async function findTor(button) {
  showStatus('busy', 'Looking for Tor on this computer…');
  const result = await busy(button, 'Looking…', () => ask({ type: 'findTor' }));
  if (!result || result.error) {
    showStatus('bad', `Couldn’t look for Tor: ${result?.error || 'no answer'}`);
    return;
  }
  const tor = (result.found || [])[0];
  if (!tor) {
    showStatus('warn', 'Tor isn’t running. Open Tor Browser, click Connect, wait until it says it’s connected, then click Find Tor again.', { face: 'worried' });
    return;
  }
  const extra = [];
  if (settings.defaultCountry !== ANY) {
    extra.push(h('span', { class: 'small' }, `Tor can’t pick a country, so it’s only used for sites set to Any country, and sites go through ${countryName(settings.defaultCountry)} by default.`));
    extra.push(
      h('button', {
        class: 'btn small',
        type: 'button',
        onclick: async (e) => {
          e.target.disabled = true;
          await updateSettings((s) => {
            s.defaultCountry = ANY;
          });
          e.target.textContent = 'Done: sites can use any country';
        },
      }, 'Let sites use any country'),
    );
  }
  const working = tor.state === 'ok';
  showStatus(working ? 'ok' : 'warn', working ? 'Found Tor and added it as an exit.' : 'Found Tor, but it isn’t connected yet. Detour checks it again in a few minutes.', { face: working ? 'happy' : null, extra });
  await refreshStatus();
}

function openAddPanel(open) {
  $('add-panel').hidden = !open;
  $('add-open').setAttribute('aria-expanded', String(open));
}

$('add-open').addEventListener('click', () => openAddPanel($('add-panel').hidden));

/* ---------------------------------------------------------------- a proxy, by hand */

for (const [value, { label }] of Object.entries(SCHEMES)) $('scheme').append(new Option(label, value));

for (const preset of PROXY_PRESETS) {
  $('presets').append(
    h(
      'button',
      { class: 'preset', type: 'button', onclick: () => fillForm({ ...preset.proxy, username: '', password: '' }) },
      h('b', {}, preset.label),
      h('span', {}, preset.hint),
    ),
  );
}

function readForm() {
  return {
    scheme: $('scheme').value,
    host: $('host').value.trim().toLowerCase(),
    port: Number($('port').value),
    username: $('username').value.trim(),
    password: $('password').value,
  };
}

function fillForm(p) {
  $('scheme').value = p.scheme;
  $('host').value = p.host;
  $('port').value = p.port ?? '';
  $('username').value = p.username || '';
  $('password').value = p.password || '';
  syncForm();
}

function syncForm() {
  const p = readForm();
  const auth = SCHEMES[p.scheme].auth;
  $('auth-row').hidden = !auth;
  $('socks-note').hidden = auth;
  $('clear-warning').hidden = !(p.scheme === 'http' && p.username && p.host && !isLoopbackHost(p.host));
  $('names-warning').hidden = !$('clear-warning').hidden || p.scheme === 'https' || !p.host || isLoopbackHost(p.host);
  $('exit-error').hidden = true;
}

function problemWith(p) {
  if (!isValidProxyHost(p.host)) return 'Enter the proxy’s host name or IP address (IPv6 in [brackets]).';
  if (!(Number.isInteger(p.port) && p.port > 0 && p.port < 65536)) return 'The port must be a number from 1 to 65535.';
  if (settings.exits.length >= MAX_EXITS) return `Detour can use up to ${MAX_EXITS} exits. Remove one first.`;
  const exit = normalizeExit(p);
  if (settings.exits.some((e) => exitKey(e) === exitKey(exit))) return 'That exit is already in the list.';
  return null;
}

function showForm(open) {
  $('add-exit').hidden = !open;
  if (open) $('host').focus();
}

for (const id of ['scheme', 'host', 'port', 'username', 'password']) $(id).addEventListener('input', syncForm);
$('add-cancel').addEventListener('click', () => chooseSource(null));

$('add-exit').addEventListener('submit', async (e) => {
  e.preventDefault();
  const p = readForm();
  const problem = problemWith(p);
  if (problem) {
    $('exit-error').textContent = problem;
    $('exit-error').hidden = false;
    return;
  }
  await updateSettings((s) => {
    s.exits.push(normalizeExit(p));
    s.enabled = true;
  });
  fillForm({ scheme: 'https', host: '', port: '', username: '', password: '' });
  showStatus('ok', `Added ${describeProxy(p)}. Detour is checking where it comes out.`, { face: 'happy' });
});

$('fallback').addEventListener('change', (e) => {
  updateSettings((s) => {
    s.fallbackDirect = e.target.checked;
  });
});

/* ---------------------------------------------------------------- checks */

async function busy(button, label, work) {
  const text = button.textContent;
  button.disabled = true;
  button.textContent = label;
  try {
    return await work();
  } finally {
    button.disabled = false;
    button.textContent = text;
  }
}

async function scan() {
  $('scan-result').hidden = false;
  $('scan-result').textContent = 'Looking for Tor, SSH tunnels and other proxies on this computer…';
  const result = await busy($('scan'), 'Looking…', () => ask({ type: 'scan' }));
  if (!result || result.error) {
    $('scan-result').textContent = `Couldn’t look for exits: ${result?.error || 'no answer'}`;
    return;
  }
  const found = result.found || [];
  if (!found.length) {
    $('scan-result').textContent = 'No proxies found on this computer. Open Tor Browser, start your SSH tunnel or wireproxy, or click Add exits.';
  } else {
    const places = found.map((r) => (r.state === 'ok' ? countryName(r.loc) : 'not working yet'));
    $('scan-result').textContent = `Found ${found.length} exit${found.length === 1 ? '' : 's'}: ${places.join(', ')}.`;
  }
  await refreshStatus();
}

$('scan').addEventListener('click', scan);

$('test').addEventListener('click', async () => {
  const result = await busy($('test'), 'Testing…', () => ask({ type: 'test' }));
  renderTest($('test-result'), result);
  await refreshStatus();
});

/* ---------------------------------------------------------------- sites */

function renderDefaultCountry() {
  fillCountrySelect($('default-country'), {
    first: [[ANY, 'Any country (whichever exit works)']],
    have: exitCountries(),
    value: settings.defaultCountry,
  });
}

$('default-country').addEventListener('change', (e) => {
  updateSettings((s) => {
    s.defaultCountry = e.target.value;
  });
});

function renderDomains() {
  const have = exitCountries();
  const list = $('domain-list');
  list.replaceChildren(
    ...settings.domains.map((domain) => {
      const select = h('select', { class: 'site-country', 'aria-label': `Country for ${domain}` });
      fillCountrySelect(select, {
        first: [['', `Default (${countryName(settings.defaultCountry)})`], [ANY, 'Any country']],
        have,
        value: settings.siteCountries[domain] || '',
      });
      select.addEventListener('change', () => setSiteCountry(domain, select.value));
      const country = siteCountry(settings, domain);
      const missing = country !== ANY && settings.exits.length > 0 && !have.includes(country);
      return h(
        'li',
        {},
        h('div', { class: 'site' }, h('span', { class: 'domain' }, domain), missing ? h('span', { class: 'warn-text small' }, `No exit in ${countryName(country)} yet`) : null),
        select,
        h('button', { class: 'icon-btn remove', type: 'button', title: `Stop detouring ${domain}`, 'aria-label': `Remove ${domain}`, onclick: () => removeDomain(domain) }, '×'),
      );
    }),
  );
  $('domain-empty').hidden = settings.domains.length > 0;
  $('add-imgur').hidden = IMGUR_DOMAINS.every((d) => settings.domains.includes(d));
}

function setSiteCountry(domain, country) {
  return updateSettings((s) => {
    if (country) s.siteCountries[domain] = country;
    else delete s.siteCountries[domain];
  });
}

function addDomains(domains) {
  return updateSettings((s) => {
    for (const d of domains) if (!s.domains.includes(d)) s.domains.push(d);
  });
}

function removeDomain(domain) {
  return updateSettings((s) => {
    s.domains = s.domains.filter((d) => d !== domain);
    delete s.siteCountries[domain];
  });
}

$('add-form').addEventListener('submit', async (e) => {
  e.preventDefault();
  const parts = $('add-input').value.split(/[\s,]+/).filter(Boolean);
  if (!parts.length) return;
  const good = [];
  const bad = [];
  for (const part of parts) {
    const domain = normalizeDomain(part);
    if (domain) good.push(domain);
    else bad.push(part);
  }
  $('add-error').hidden = !bad.length;
  $('add-error').textContent = bad.length ? `That doesn’t look like a single site: ${bad.join(', ')}` : '';
  if (good.length) await addDomains(good);
  $('add-input').value = bad.join(' ');
  $('add-input').focus();
});

$('add-imgur').addEventListener('click', () => addDomains(IMGUR_DOMAINS));

/* ---------------------------------------------------------------- keep in sync */

async function refreshStatus() {
  status = await ask({ type: 'status', tabId: -1 });
  if (!status || status.error) return;
  renderExits();
  // Countries may have changed (a check found where an exit comes out).
  renderDomains();
  renderDefaultCountry();
}

function renderAll() {
  $('enabled').checked = settings.enabled;
  $('fallback').checked = settings.fallbackDirect;
  renderDomains();
  renderDefaultCountry();
}

let refreshTimer = 0;
function refreshSoon() {
  clearTimeout(refreshTimer);
  refreshTimer = setTimeout(refreshStatus, 100);
}

chrome.storage.onChanged.addListener((changes, area) => {
  if (area === 'local' && changes.settings) {
    settings = normalizeSettings(changes.settings.newValue);
    renderAll();
    refreshSoon();
  } else if (area === 'session' && changes.state) {
    refreshSoon(); // exit checks finished in the background
  }
});

fillForm({ scheme: 'https', host: '', port: '', username: '', password: '' });
renderSources();
renderSourceSteps();
renderAll();
await refreshStatus();
renderTest($('test-result'), status?.lastTest);

const anyWorking = settings.exits.some((e) => status?.health.exits[exitKey(e)]?.state === 'ok');
$('guide').open = !anyWorking;
// Nothing set up yet: start with adding an exit.
if (!settings.exits.length) openAddPanel(true);
else if (describeTest(status?.lastTest)?.tone === 'ok') $('guide').open = false;
