// Detour: talks to Detour's Windows helper (setup/detour-helper.ps1) through native messaging.
// Browsers can't run VPN connections, so the helper does that on the PC: it adds WireGuard and
// Tor exits, starts them and removes them. Install Detour.cmd registers it for this extension.

export const HELPER = 'com.detour.helper';

export class HelperMissing extends Error {}

// Sends one request and returns the reply. Throws HelperMissing if the helper isn't installed,
// or an Error with the helper's own message (and any `notes`) if the request failed.
export async function askHelper(cmd, args = {}) {
  let reply;
  try {
    reply = await chrome.runtime.sendNativeMessage(HELPER, { cmd, ...args });
  } catch (err) {
    const message = String(err?.message || err);
    if (/not found|forbidden/i.test(message)) throw new HelperMissing(message);
    throw new Error(`Detour’s helper stopped unexpectedly (${message}).`);
  }
  if (!reply || typeof reply !== 'object') throw new Error('Detour’s helper didn’t answer.');
  if (!reply.ok) {
    const err = new Error(String(reply.error || 'Something went wrong.'));
    err.notes = Array.isArray(reply.notes) ? reply.notes : [];
    throw err;
  }
  return reply;
}

// The extension's version of an exit the helper runs.
export function toExit(e) {
  return {
    scheme: 'socks5',
    host: '127.0.0.1',
    port: e.port,
    username: '',
    password: '',
    label: e.label || '',
    country: e.country || '',
    managed: true,
  };
}
