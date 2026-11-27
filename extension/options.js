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
import { HelperMissing, askHelper, toExit } from './lib/helper.js';
import { STATE_TONE, countryName, describeTest, exitStatusText, fillCountrySelect, h, isNotRunning, renderTest, timeAgo } from './ui.js';

const $ = (id) => document.getElementById(id);
const ask = (message) => chrome.runtime.sendMessage(message);

let settings = await loadSettings();
let status = null;
let helper = null; // the helper's last "hello" answer, or null if it isn't installed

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
      const notRunning = e.managed && helperNumber(e.port) && state === 'down' && isNotRunning(entry?.error);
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
          e.managed ? null : h('span', { class: 'exit-addr' }, describeProxy(e) + (e.hasAuth ? ' · with login' : '')),
          e.clearText ? h('span', { class: 'warn-text small' }, 'Its password is sent unencrypted (HTTP type).') : null,
          notRunning ? h('div', {}, h('button', { class: 'btn small', type: 'button', onclick: (ev) => restartExit(e, ev.target) }, 'Restart')) : null,
        ),
        h(
          'div',
          { class: 'exit-actions' },
          h('button', { class: 'icon-btn', type: 'button', title: 'Try this exit earlier', 'aria-label': `Move exit ${i + 1} up`, disabled: i === 0, onclick: () => moveExit(i, -1) }, '↑'),
          h('button', { class: 'icon-btn', type: 'button', title: 'Try this exit later', 'aria-label': `Move exit ${i + 1} down`, disabled: i === exits.length - 1, onclick: () => moveExit(i, 1) }, '↓'),
          h('button', { class: 'icon-btn remove', type: 'button', title: 'Remove this exit', 'aria-label': `Remove exit ${i + 1}`, onclick: () => removeExit(e, i) }, '×'),
        ),
      );
    }),
  );
  $('exit-empty').hidden = exits.length > 0;
  const full = exits.length >= MAX_EXITS;
  for (const id of ['add-toggle', 'add-open']) {
    $(id).disabled = full;
    $(id).title = full ? `Detour can use up to ${MAX_EXITS} exits` : '';
  }
}

function moveExit(i, dir) {
  return updateSettings((s) => {
    const j = i + dir;
    if (j < 0 || j >= s.exits.length) return;
    [s.exits[i], s.exits[j]] = [s.exits[j], s.exits[i]];
  });
}

// The helper's own number for the exit on this port, if the helper runs it.
function helperNumber(port) {
  return helper?.exits?.find((x) => x.port === port)?.n || null;
}

async function removeExit(e, i) {
  const n = e.managed ? helperNumber(e.port) : null;
  if (n) {
    const what = `Remove exit ${i + 1}${e.label ? ` (${e.label})` : ''}? Its connection stops and its WireGuard file is deleted from this PC.`;
    if (!window.confirm(what)) return;
    try {
      helper = { ...helper, exits: (await askHelper('remove', { n })).exits };
    } catch (err) {
      // Already gone from the PC is fine; anything else, keep the exit and say why.
      if (!/no exit/i.test(err.message)) {
        showStatus('bad', `Couldn’t remove it: ${err.message}`);
        return;
      }
    }
  }
  await updateSettings((s) => {
    s.exits = s.exits.filter((x) => exitKey(x) !== e.key);
  });
}

async function restartExit(e, button) {
  const n = helperNumber(e.port);
  if (!n) return;
  button.disabled = true;
  button.textContent = 'Restarting…';
  try {
    await askHelper('restart', { n });
    await ask({ type: 'check' });
  } catch (err) {
    showStatus('bad', `Couldn’t restart it: ${err.message}`);
  }
  await refreshStatus();
}

/* ---------------------------------------------------------------- add a proxy by hand */

for (const [value, { label }] of Object.entries(SCHEMES)) $('scheme').append(new Option(label, value));
$('scheme').value = 'https';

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
  $('add-toggle').setAttribute('aria-expanded', String(open));
  if (open) $('host').focus();
}

for (const id of ['scheme', 'host', 'port', 'username', 'password']) $(id).addEventListener('input', syncForm);
$('add-toggle').addEventListener('click', () => showForm($('add-exit').hidden));
$('add-cancel').addEventListener('click', () => showForm(false));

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
  showForm(false);
});

$('fallback').addEventListener('change', (e) => {
  updateSettings((s) => {
    s.fallbackDirect = e.target.checked;
  });
});

/* ---------------------------------------------------------------- add exits (through the helper) */

const PROVIDERS = [
  {
    id: 'proton',
    name: 'Proton VPN',
    hint: 'free plan works',
    url: 'https://account.protonvpn.com/downloads#wireguard-configuration',
    steps: (where) => [
      'Sign in, then open Downloads › WireGuard configuration.',
      `Type any name, choose Windows, and pick a server in ${where} (the free plan lists its free servers). Click Create, then Download.`,
    ],
  },
  {
    id: 'mullvad',
    name: 'Mullvad',
    hint: 'account number',
    url: 'https://mullvad.net/en/account/wireguard-config?platform=windows',
    steps: (where) => ['Log in with your account number and click Generate key.', `Pick ${where}, a city and a server, then click Download file.`],
  },
  { id: 'nordvpn', name: 'NordVPN', hint: 'access token', url: 'https://my.nordaccount.com/dashboard/nordvpn/access-tokens/' },
  {
    id: 'surfshark',
    name: 'Surfshark',
    hint: 'WireGuard files',
    url: 'https://support.surfshark.com/hc/en-us/articles/6586553044498',
    steps: (where) => [
      'In your Surfshark account, open VPN › Manual setup › Desktop or mobile › WireGuard. (The guide that opens shows each step.)',
      `Create a key pair, then choose a location in ${where} and click Download next to a server.`,
    ],
  },
  {
    id: 'other',
    name: 'Another VPN',
    hint: 'any WireGuard file',
    steps: (where) => [`On your VPN’s website, download a WireGuard configuration (.conf) file for a server in ${where}. IVPN, Windscribe, AirVPN and many others offer them.`],
  },
  { id: 'tor', name: 'Tor', hint: 'free, no account' },
];

let provider = null;
let watch = null; // { provider, country, since, chain } while waiting for downloads

function addCountry() {
  return $('add-country').value;
}

function where(country) {
  return country === ANY ? 'a country where the site isn’t blocked' : countryName(country);
}

function renderAddCountry() {
  const value = $('add-country').value || (settings.defaultCountry !== ANY ? settings.defaultCountry : 'US');
  fillCountrySelect($('add-country'), { first: [[ANY, 'Anywhere (not your own country)']], have: exitCountries(), value });
}

function renderProviders() {
  $('providers').replaceChildren(
    ...PROVIDERS.map((p) =>
      h(
        'button',
        { class: 'preset', type: 'button', 'aria-pressed': String(provider?.id === p.id), onclick: () => chooseProvider(p) },
        h('b', {}, p.name),
        h('span', {}, p.hint),
      ),
    ),
  );
}

function chooseProvider(p) {
  provider = p;
  stopWatching();
  renderProviders();
  renderSteps();
}

function renderSteps() {
  const box = $('provider-steps');
  if (!provider) {
    box.replaceChildren(h('p', { class: 'muted small' }, 'Choose where the exit comes from. You can add several, for fallbacks or for other countries.'));
    return;
  }
  const country = addCountry();
  if (provider.id === 'tor') {
    box.replaceChildren(
      h('p', { class: 'small' }, `Tor is free and needs no account. It sends your traffic through three volunteer-run relays, so it’s slower than a VPN, and some sites refuse it. ${country === ANY ? 'Detour’s Tor exit never leaves from your own country.' : `Detour’s Tor exit only leaves from ${countryName(country)}, which works best for countries with many Tor relays (such as the United States, Germany or the Netherlands).`}`),
      h('div', { class: 'actions-row' }, h('button', { class: 'btn primary', type: 'button', onclick: (e) => addTor(e.target) }, country === ANY ? 'Add a Tor exit' : `Add a Tor exit in ${countryName(country)}`)),
    );
    return;
  }
  if (provider.id === 'nordvpn') {
    const token = h('input', { id: 'nord-token', type: 'password', autocomplete: 'off', spellcheck: 'false', placeholder: 'Paste the token here' });
    const count = h('select', { id: 'nord-count' }, [1, 2, 3].map((n) => new Option(n === 1 ? '1 server' : `${n} servers`, String(n))));
    count.value = '2';
    box.replaceChildren(
      ...[
        h('ol', { class: 'steps' },
          h('li', {}, 'NordVPN has no WireGuard downloads, so Detour makes them from an access token. ', h('a', { href: provider.url, target: '_blank', rel: 'noopener noreferrer' }, 'Open your Nord Account'), ', generate a new access token (any expiry) and copy it.'),
          h('li', {}, 'Paste it here. Detour uses it once to get your WireGuard key and doesn’t keep it.'),
        ),
        h('div', { class: 'grid nord' }, h('label', { class: 'field' }, h('span', {}, 'Access token'), token), h('label', { class: 'field' }, h('span', {}, 'Fallbacks'), count)),
        country === ANY ? h('p', { class: 'warn-text small' }, 'Choose a country above for NordVPN servers.') : null,
        h('div', { class: 'actions-row' }, h('button', { class: 'btn primary', type: 'button', disabled: country === ANY, onclick: (e) => addNord(e.target) }, `Add NordVPN servers in ${where(country)}`)),
      ].filter(Boolean),
    );
    return;
  }
  const file = h('input', { type: 'file', accept: '.conf', multiple: true, hidden: true, onchange: (e) => addChosenFiles(e.target) });
  box.replaceChildren(
    h('ol', { class: 'steps' }, provider.steps(where(country)).map((s) => h('li', {}, s)), h('li', {}, 'Detour picks up each file you download. Download a few servers to get fallbacks.')),
    h(
      'div',
      { class: 'actions-row' },
      h('button', { class: 'btn primary', type: 'button', onclick: () => watchDownloads(true) }, provider.url ? `Open ${provider.name}` : 'Watch for downloads'),
      h('button', { class: 'btn', type: 'button', onclick: () => file.click() }, 'Choose a file…'),
      file,
    ),
    h('label', { class: 'check small' }, h('input', { id: 'delete-downloads', type: 'checkbox', checked: true }), h('span', {}, 'Delete each downloaded file once it’s added. It contains your VPN key, and Detour keeps its own copy.')),
  );
}

$('add-country').addEventListener('change', () => {
  if (watch) watch.country = addCountry();
  renderSteps();
});

function showStatus(tone, text, notes = []) {
  const box = $('add-status');
  const extra = notes.filter((n) => n.tone === 'warn').map((n) => h('li', {}, n.text));
  box.hidden = false;
  box.className = `add-status ${tone}`;
  box.replaceChildren(...[h('span', {}, text), extra.length ? h('ul', {}, extra) : null].filter(Boolean));
  if ($('add-panel').hidden) openAddPanel(true);
}

// Adds the exits the helper made to the list (it knows them by port), marked as the helper's.
async function adopt(reply, country) {
  const added = reply.added || [];
  helper = { ...helper, exits: reply.exits || helper?.exits || [] };
  if (!added.length) return added;
  await updateSettings((s) => {
    for (const x of added) {
      const exit = toExit({ ...x, country: x.country || (country !== ANY ? country : '') });
      const i = s.exits.findIndex((e) => exitKey(e) === exitKey(exit));
      if (i >= 0) s.exits[i] = { ...s.exits[i], ...exit };
      else s.exits.push(exit);
    }
    s.enabled = true;
  });
  return added;
}

function reportAdded(added, notes, extra = '') {
  if (!added.length) {
    const why = notes.filter((n) => n.tone === 'warn');
    showStatus('warn', why.length ? 'Nothing was added:' : 'Nothing was added.', why);
    return;
  }
  const names = added.map((x) => `exit ${settings.exits.findIndex((e) => e.port === x.port) + 1 || x.n}${x.label ? ` (${x.label})` : ''}`);
  showStatus('ok', `Added ${names.join(', ')}. Detour is checking where ${added.length === 1 ? 'it comes' : 'they come'} out.${extra}`, notes);
}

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

async function helperCall(work) {
  try {
    return await work();
  } catch (err) {
    if (err instanceof HelperMissing) {
      helper = null;
      renderHelper();
    } else {
      showStatus('bad', err.message, err.notes || []);
    }
    return null;
  }
}

// Picks up the WireGuard files you download from your VPN's page while this page is open.
async function watchDownloads(open) {
  // Ask first, while the click still counts as one (the browser requires that).
  const granted = await chrome.permissions.request({ permissions: ['downloads'] });
  if (!granted) {
    showStatus('warn', 'Without access to your downloads, Detour can’t pick up the file by itself. Download it, then use Choose a file.');
    return;
  }
  if (!watch) chrome.downloads.onChanged.addListener(onDownload);
  watch = { provider: provider.id, country: addCountry(), since: Date.now(), chain: Promise.resolve() };
  if (open && provider.url) chrome.tabs.create({ url: provider.url });
  showStatus('busy', 'Waiting for your download. Come back here afterwards, or download a few servers first.', []);
  $('add-status').append(h('button', { class: 'btn small ghost', type: 'button', onclick: () => { stopWatching(); $('add-status').hidden = true; } }, 'Stop waiting'));
}

function stopWatching() {
  if (watch) chrome.downloads?.onChanged.removeListener(onDownload);
  watch = null;
}

function onDownload(delta) {
  if (!watch || delta.state?.current !== 'complete') return;
  const w = watch;
  w.chain = w.chain.then(() => importDownload(delta.id, w)).catch((err) => showStatus('bad', err.message, err.notes || []));
}

async function importDownload(id, w) {
  const [item] = await chrome.downloads.search({ id });
  const path = item?.filename || '';
  if (!/\.(conf|zip)$/i.test(path) || Date.parse(item.startTime) < w.since - 2000) return;
  const name = path.split(/[\\/]/).pop();
  showStatus('busy', `Adding ${name}…`);
  const reply = await helperCall(() => askHelper('add-file', { path, provider: w.provider, country: w.country === ANY ? '' : w.country }));
  if (!reply) return;
  const added = await adopt(reply, w.country);
  let extra = '';
  if (added.length && $('delete-downloads')?.checked !== false) {
    await chrome.downloads.removeFile(id).catch(() => {});
    await chrome.downloads.erase({ id }).catch(() => {});
    extra = ' The downloaded file was deleted.';
  }
  reportAdded(added, reply.notes || [], extra);
  if (added.length && watch === w) {
    showStatus('ok', $('add-status').firstChild.textContent + ' Download more servers for fallbacks, or click Stop waiting.', reply.notes || []);
    $('add-status').append(h('button', { class: 'btn small ghost', type: 'button', onclick: () => { stopWatching(); $('add-status').hidden = true; } }, 'Stop waiting'));
  }
  // Bring this page back to the front.
  const me = await chrome.tabs.getCurrent();
  if (me) {
    chrome.tabs.update(me.id, { active: true });
    chrome.windows.update(me.windowId, { focused: true });
  }
}

async function addChosenFiles(input) {
  const files = [...input.files];
  input.value = '';
  const country = addCountry();
  for (const file of files) {
    if (!/\.conf$/i.test(file.name) || file.size > 64 * 1024) {
      showStatus('warn', `${file.name} isn’t a WireGuard .conf file. (For a .zip, unzip it first, or use the download button.)`);
      continue;
    }
    showStatus('busy', `Adding ${file.name}…`);
    const text = await file.text();
    const reply = await helperCall(() => askHelper('add-text', { name: file.name.replace(/\.conf$/i, ''), text, provider: provider.id, country: country === ANY ? '' : country }));
    if (!reply) return;
    reportAdded(await adopt(reply, country), reply.notes || []);
  }
}

async function addNord(button) {
  const token = $('nord-token').value.trim();
  const country = addCountry();
  if (!token) {
    showStatus('warn', 'Paste an access token from your Nord Account first.');
    return;
  }
  showStatus('busy', `Asking NordVPN for servers in ${countryName(country)}…`);
  const reply = await busy(button, 'Adding…', () => helperCall(() => askHelper('add-nord', { token, country, count: Number($('nord-count').value) })));
  $('nord-token').value = '';
  if (reply) reportAdded(await adopt(reply, country), reply.notes || [], ' They all use your account’s key, so add Tor too for a fallback that doesn’t depend on it.');
}

async function addTor(button) {
  const country = addCountry();
  showStatus('busy', 'Setting up Tor (the first time, Detour downloads it, about 15 MB)…');
  const reply = await busy(button, 'Adding…', () => helperCall(() => askHelper('add-tor', { country: country === ANY ? '' : country })));
  if (!reply) return;
  const added = await adopt(reply, country);
  reportAdded(added, reply.notes || [], ' Tor takes up to a minute to connect, so it may show as not working until then.');
  // Look again while Tor connects.
  if (added.length) for (const wait of [20000, 45000, 75000]) setTimeout(() => ask({ type: 'check' }).then(refreshStatus), wait);
}

function openAddPanel(open) {
  $('add-panel').hidden = !open;
  $('add-open').setAttribute('aria-expanded', String(open));
  if (open) {
    renderAddCountry();
    renderSteps();
  } else {
    stopWatching();
  }
}

$('add-open').addEventListener('click', () => {
  openAddPanel($('add-panel').hidden);
  if (!$('add-panel').hidden && !helper) checkHelper();
});
$('helper-retry').addEventListener('click', (e) => busy(e.target, 'Checking…', checkHelper));

function renderHelper() {
  $('helper-missing').hidden = Boolean(helper);
  $('add-flow').hidden = !helper;
  renderExits();
}

// Asks the helper what it runs, and lists any exits it has that aren't listed yet (made with
// Detour setup, say), so they're used without a scan.
async function checkHelper() {
  try {
    helper = await askHelper('hello');
  } catch (err) {
    helper = null;
    if (!(err instanceof HelperMissing)) showStatus('bad', err.message);
  }
  renderHelper();
  if (!helper) return;
  const theirs = helper.exits || [];
  const local = (port) => (e) => e.scheme === 'socks5' && isLoopbackHost(e.host) && e.port === port;
  const stale = theirs.some((x) => {
    const e = settings.exits.find(local(x.port));
    return !e || !e.managed || (!e.label && x.label) || (!e.country && x.country);
  });
  if (!stale) return;
  await updateSettings((s) => {
    for (const x of theirs) {
      const i = s.exits.findIndex(local(x.port));
      const exit = toExit(x);
      if (i < 0) s.exits.push(exit);
      else s.exits[i] = { ...s.exits[i], managed: true, label: s.exits[i].label || exit.label, country: s.exits[i].country || exit.country };
    }
  });
}

/* ---------------------------------------------------------------- checks */

async function scan() {
  $('scan-result').hidden = false;
  $('scan-result').textContent = `Looking for exits on this PC (ports ${LOCAL_EXIT_PORTS[0]}–${LOCAL_EXIT_PORTS.at(-1)})…`;
  const result = await busy($('scan'), 'Looking…', () => ask({ type: 'scan' }));
  if (!result || result.error) {
    $('scan-result').textContent = `Couldn’t look for exits: ${result?.error || 'no answer'}`;
    return;
  }
  const found = result.found || [];
  if (!found.length) {
    $('scan-result').textContent = 'No exits found on this PC. Use Add exits, or add a proxy by hand.';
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
  if (!$('add-panel').hidden) renderAddCountry();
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
renderProviders();
renderAll();
await refreshStatus();
renderTest($('test-result'), status?.lastTest);
await checkHelper();

const anyChecked = settings.exits.some((e) => status?.health.exits[exitKey(e)]);
const anyWorking = settings.exits.some((e) => status?.health.exits[exitKey(e)]?.state === 'ok');
$('guide').open = !anyWorking;
if (!settings.exits.length && helper) {
  // Nothing set up yet: start with adding an exit.
  openAddPanel(true);
} else if (!helper && !anyChecked && !status?.lastTest) {
  // No helper (another OS, or exits made by hand): look for exits on this PC.
  scan();
} else if (describeTest(status?.lastTest)?.tone === 'ok') {
  $('guide').open = false;
}
