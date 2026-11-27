// Small DOM and wording helpers shared by the popup and the options page.

export function h(tag, attrs = {}, ...children) {
  const el = document.createElement(tag);
  for (const [key, value] of Object.entries(attrs || {})) {
    if (value == null || value === false) continue;
    if (key.startsWith('on')) el.addEventListener(key.slice(2), value);
    else if (key === 'class') el.className = value;
    else el.setAttribute(key, value === true ? '' : value);
  }
  el.append(...children.flat().filter((c) => c != null && c !== false));
  return el;
}

const regionNames = (() => {
  try {
    return new Intl.DisplayNames(['en'], { type: 'region' });
  } catch {
    return null;
  }
})();

export function countryName(code) {
  if (!code) return 'an unknown country';
  if (code === '*') return 'any country';
  if (code === 'T1') return 'the Tor network';
  try {
    return regionNames?.of(code) || code;
  } catch {
    return code;
  }
}

// Where an exit comes out, for display. `exit.country` is the background's best knowledge
// (checked, or what it was made for); Tor exits show as the "T1" pseudo-country when checked.
export function exitPlace(exit, entry) {
  const tor = entry?.loc === 'T1';
  if (exit?.country) return countryName(exit.country) + (tor ? ' (Tor)' : '');
  if (entry?.loc) return countryName(entry.loc);
  return '';
}

// ISO 3166 country codes, for the country pickers.
const COUNTRY_CODES = `AD AE AF AG AI AL AM AO AQ AR AS AT AU AW AX AZ BA BB BD BE BF BG BH BI BJ BL BM BN BO BQ BR BS BT
  BV BW BY BZ CA CC CD CF CG CH CI CK CL CM CN CO CR CU CV CW CX CY CZ DE DJ DK DM DO DZ EC EE EG EH ER ES ET FI FJ FK FM
  FO FR GA GB GD GE GF GG GH GI GL GM GN GP GQ GR GS GT GU GW GY HK HM HN HR HT HU ID IE IL IM IN IO IQ IR IS IT JE JM JO
  JP KE KG KH KI KM KN KP KR KW KY KZ LA LB LC LI LK LR LS LT LU LV LY MA MC MD ME MF MG MH MK ML MM MN MO MP MQ MR MS MT
  MU MV MW MX MY MZ NA NC NE NF NG NI NL NO NP NR NU NZ OM PA PE PF PG PH PK PL PM PN PR PS PT PW PY QA RE RO RS RU RW SA
  SB SC SD SE SG SH SI SJ SK SL SM SN SO SR SS ST SV SX SY SZ TC TD TF TG TH TJ TK TL TM TN TO TR TT TV TW TZ UA UG UM US
  UY UZ VA VC VE VG VI VN VU WF WS YE YT ZA ZM ZW`.split(/\s+/);

let sortedCountries = null;
export function allCountries() {
  sortedCountries ||= COUNTRY_CODES.map((code) => ({ code, name: countryName(code) })).sort((a, b) => a.name.localeCompare(b.name));
  return sortedCountries;
}

// Fills a <select> with countries: `first` options at the top (value/label pairs), then the
// countries that already have exits, then all countries.
export function fillCountrySelect(select, { first = [], have = [], value }) {
  const haveSet = new Set(have);
  const options = [
    ...first.map(([v, label]) => new Option(label, v)),
    have.length
      ? h('optgroup', { label: 'Where you have exits' }, [...haveSet].map((code) => new Option(countryName(code), code)))
      : null,
    h('optgroup', { label: 'All countries' }, allCountries().filter((c) => !haveSet.has(c.code)).map((c) => new Option(c.name, c.code))),
  ];
  select.replaceChildren(...options.filter(Boolean));
  select.value = value;
}

export function timeAgo(at) {
  if (!at) return '';
  const s = Math.max(0, Math.round((Date.now() - at) / 1000));
  if (s < 60) return 'just now';
  const m = Math.round(s / 60);
  if (m < 60) return `${m} min ago`;
  const hrs = Math.round(m / 60);
  return `${hrs} hour${hrs === 1 ? '' : 's'} ago`;
}

export function shortError(err = '') {
  return String(err).replace(/^net::/, '');
}

export function isNotRunning(err = '') {
  return /PROXY_CONNECTION_FAILED|CONNECTION_REFUSED/.test(err);
}

// "no-exit:JP": the site is set to a country that has no exits.
const noExitCountry = (err) => /^no-exit:([A-Z]{2})$/.exec(String(err))?.[1] || null;

export function errorHint(err = '') {
  if (noExitCountry(err)) return `Add an exit in ${countryName(noExitCountry(err))} in Detour’s settings, or choose another country for this site.`;
  if (isNotRunning(err)) return 'Nothing answered at that address. If it’s Tor, check Tor Browser is open and connected; if it’s a proxy on this computer, check it’s running.';
  if (/SOCKS_CONNECTION/.test(err)) return 'The exit is running but can’t get out. Its VPN server may be down, or the WireGuard file was revoked or has expired.';
  if (/TUNNEL_CONNECTION_FAILED/.test(err)) return 'The proxy refused the connection. Check the type, port and login.';
  if (/PROXY_AUTH|username\/password/.test(err)) return 'The proxy needs a valid username and password.';
  if (/PROXY_CERTIFICATE/.test(err)) return 'The proxy’s HTTPS certificate wasn’t accepted. Try the HTTP type.';
  if (/TIMED_OUT|timed out/.test(err)) return 'The exit took too long to answer. Tor can be slow for a minute after it starts.';
  return '';
}

// Short version for list rows (the alert or hint above them carries the explanation).
export function errorLabel(err = '') {
  if (noExitCountry(err)) return `No exit in ${countryName(noExitCountry(err))}`;
  if (isNotRunning(err)) return 'Not running';
  if (/SOCKS_CONNECTION/.test(err)) return 'Can’t get through its VPN';
  if (/TUNNEL_CONNECTION_FAILED/.test(err)) return 'Refused the connection';
  if (/PROXY_AUTH|username\/password/.test(err)) return 'Login failed';
  if (/PROXY_CERTIFICATE/.test(err)) return 'Certificate rejected';
  if (/TIMED_OUT|timed out/.test(err)) return 'Timed out';
  return `Failed (${shortError(err)})`;
}

export const STATE_TONE = { ok: 'ok', 'same-country': 'warn', 'not-detouring': 'warn', down: 'bad', unknown: 'idle' };

// One line about an exit's last check.
export function exitStatusText(entry) {
  if (!entry) return 'Not checked yet';
  if (entry.state === 'ok') return `${countryName(entry.loc)}${entry.ip ? ` · ${entry.ip}` : ''}`;
  if (entry.state === 'same-country') return `In ${countryName(entry.loc)}, the same country as you`;
  if (entry.state === 'not-detouring') return 'Connects, but sites still see your own IP';
  if (entry.state === 'down') return errorLabel(entry.error);
  return 'Not checked yet';
}

export function describeTest(result) {
  if (!result) return null;
  if (result.error) return { tone: 'bad', title: result.error, detail: '' };
  if (!Array.isArray(result.exits) || !result.exits.length) return null;
  const elsewhere = result.direct?.loc ? ` · everything else: ${countryName(result.direct.loc)}` : '';
  const many = result.exits.length > 1;
  const working = result.exits.find((e) => e.state === 'ok');
  if (working) {
    const n = result.exits.indexOf(working) + 1;
    const down = result.exits.filter((e) => e.state === 'down').length;
    return {
      tone: 'ok',
      title: `Working. Detoured sites see you in ${countryName(working.loc)}.`,
      detail: `${many ? `Exit ${n} · ` : ''}IP ${working.ip}${elsewhere}${down ? ` · ${down} of ${result.exits.length} exits not working` : ''}`,
    };
  }
  const first = result.exits.find((e) => e.state !== 'down');
  if (first?.state === 'not-detouring') {
    return {
      tone: 'warn',
      title: 'Not actually detouring',
      detail: result.fallback
        ? `Requests still came from your own IP (${first.ip}). Your exits are probably down, so Brave connected directly.`
        : `Requests still came from your own IP (${first.ip}). That exit isn’t sending traffic through a VPN.`,
    };
  }
  if (first?.state === 'same-country') {
    return {
      tone: 'warn',
      title: `Your exit is in ${countryName(first.loc)}, like you`,
      detail: 'Blocks in your country still apply, so pick a VPN server somewhere else.',
    };
  }
  const err = result.exits[0].error || '';
  return {
    tone: 'bad',
    title: many ? 'None of your exits are working' : 'Couldn’t connect through your exit',
    detail: [shortError(err), errorHint(err)].filter(Boolean).join(' · '),
  };
}

export function renderTest(container, result) {
  const d = describeTest(result);
  container.hidden = !d;
  if (!d) return;
  container.className = `test-result ${d.tone}`;
  const lines =
    result.exits?.length > 1
      ? h(
          'ul',
          { class: 'exit-results' },
          result.exits.map((e, i) =>
            h('li', {}, h('span', { class: `dot ${STATE_TONE[e.state] || 'idle'}` }), h('span', {}, `Exit ${i + 1}: ${exitStatusText(e)}`)),
          ),
        )
      : null;
  // (replaceChildren would show a null as the text "null", hence the filter.)
  container.replaceChildren(...[h('strong', {}, d.title), d.detail ? h('span', {}, d.detail) : null, lines].filter(Boolean));
}
