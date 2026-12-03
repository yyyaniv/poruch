import { mkdirSync, writeFileSync, chmodSync } from 'node:fs';
import { spawnSync } from 'node:child_process';
import { resolve } from 'node:path';
import { isIP } from 'node:net';

const host = process.argv[2];
if (!host || (!isIP(host) && !/^[a-zA-Z0-9][a-zA-Z0-9.-]{0,252}$/.test(host))) {
  throw new Error('Usage: node local.mjs <Mac LAN IPv4 or hostname>');
}
if (isIP(host) === 6) throw new Error('Use IPv4 or a hostname for this local stand');
mkdirSync('.local', { recursive: true, mode: 0o700 });
const config = `[req]\nprompt = no\ndistinguished_name = dn\nx509_extensions = ext\n[dn]\nCN = Poruch G0 Stand\n[ext]\nsubjectAltName = ${isIP(host) ? 'IP' : 'DNS'}:${host}\nbasicConstraints = critical,CA:FALSE\nkeyUsage = critical,digitalSignature,keyEncipherment\nextendedKeyUsage = serverAuth\n`;
writeFileSync('.local/tls.cnf', config, { mode: 0o600 });
const result = spawnSync('openssl', ['req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-days', '2',
  '-keyout', '.local/server.key', '-out', '.local/server.crt', '-config', '.local/tls.cnf'], { stdio: 'ignore' });
if (result.status !== 0) throw new Error('Could not create stand certificate');
chmodSync('.local/server.key', 0o600);
const generated = spawnSync(process.execPath, ['configure.mjs'], { stdio: 'inherit', env: { ...process.env,
  PORUCH_PUBLIC_WSS: `wss://${host}:8787/signal`, PORUCH_TLS_CERT: resolve('.local/server.crt'),
  PORUCH_TLS_KEY: resolve('.local/server.key'), PORUCH_PINNED_CERT: resolve('.local/server.crt'),
  PORUCH_BIND_HOST: host } });
if (generated.status !== 0) process.exit(generated.status ?? 1);
console.log('Local TLS uses an exact certificate pin; no system root certificate is installed. Different-network TURN verification remains required.');
