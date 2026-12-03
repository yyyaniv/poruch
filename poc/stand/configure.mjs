import { randomBytes, createHmac, X509Certificate } from 'node:crypto';
import { mkdirSync, writeFileSync, readFileSync } from 'node:fs';

const { PORUCH_PUBLIC_WSS, PORUCH_TLS_CERT, PORUCH_TLS_KEY, PORUCH_TURN_URL,
  PORUCH_TURN_SECRET, PORUCH_RELAY_ONLY, PORUCH_BIND_HOST, PORUCH_PORT, PORUCH_PINNED_CERT } = process.env;
const url = new URL(PORUCH_PUBLIC_WSS ?? 'wss://localhost:8787/signal');
if (url.protocol !== 'wss:' || url.pathname !== '/signal' || url.search || url.hash || url.username || url.password) {
  throw new Error('PORUCH_PUBLIC_WSS must be wss://host:port/signal without credentials or query');
}
if (!PORUCH_TLS_CERT || !PORUCH_TLS_KEY) throw new Error('Set PORUCH_TLS_CERT and PORUCH_TLS_KEY to trusted certificate files');
if (Boolean(PORUCH_TURN_URL) !== Boolean(PORUCH_TURN_SECRET)) throw new Error('TURN URL and shared secret must be provided together');
if (PORUCH_TURN_URL && !/^turns?:/.test(PORUCH_TURN_URL)) throw new Error('TURN URL must use turn: or turns:');
if (PORUCH_RELAY_ONLY === '1' && !PORUCH_TURN_URL) throw new Error('relay-only requires TURN');
const expiresAt = Date.now() + 30 * 60 * 1000;
const trustedCertificate = PORUCH_PINNED_CERT ? new X509Certificate(readFileSync(PORUCH_PINNED_CERT)).raw.toString('base64') : undefined;
const credentials = Object.fromEntries(['recipient', 'helper'].map(role => [role, randomBytes(32).toString('hex')]));
mkdirSync('.local', { recursive: true, mode: 0o700 });
for (const role of ['recipient', 'helper']) {
  const username = `${Math.floor(expiresAt / 1000)}:${role}-${randomBytes(6).toString('hex')}`;
  const iceServers = PORUCH_TURN_URL ? [{ urls: [PORUCH_TURN_URL], username,
    credential: createHmac('sha1', PORUCH_TURN_SECRET).update(username).digest('base64') }] : [];
  writeFileSync(`.local/${role}.json`, JSON.stringify({ server: url.href, token: credentials[role], role,
    iceServers, relayOnly: PORUCH_RELAY_ONLY === '1', trustedCertificate }, null, 2), { mode: 0o600 });
}
writeFileSync('.local/server.json', JSON.stringify({ recipientToken: credentials.recipient, helperToken: credentials.helper,
  expiresAt, tlsCert: PORUCH_TLS_CERT, tlsKey: PORUCH_TLS_KEY, host: PORUCH_BIND_HOST ?? '127.0.0.1',
  port: Number(PORUCH_PORT ?? 8787) }, null, 2), { mode: 0o600 });
console.log('Created .local/{recipient,helper,server}.json for a 30-minute G0 session. Keep them private.');
