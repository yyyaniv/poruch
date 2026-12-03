import https from 'node:https';
import { readFileSync } from 'node:fs';
import { attachStand } from './relay.mjs';

const config = JSON.parse(readFileSync(process.env.PORUCH_STAND_CONFIG ?? '.local/server.json', 'utf8'));
if (!config.tlsCert || !config.tlsKey || !config.host || !config.port || config.expiresAt <= Date.now()) {
  throw new Error('Valid TLS configuration and unexpired session required; run npm run configure');
}
const server = https.createServer({ cert: readFileSync(config.tlsCert), key: readFileSync(config.tlsKey), minVersion: 'TLSv1.2' }, (_, response) => {
  response.writeHead(404, { 'Cache-Control': 'no-store' }).end();
});
const stand = attachStand(server, config);
server.listen(config.port, config.host, () => console.log('G0 signaling listening; role tokens and SDP are not logged.'));
for (const signal of ['SIGINT', 'SIGTERM']) process.on(signal, () => { stand.close(); server.close(); });
