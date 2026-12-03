import { randomUUID, X509Certificate } from 'node:crypto';
import { readFile, rename, rm, writeFile } from 'node:fs/promises';
import { request } from 'node:https';
import { isIPv4 } from 'node:net';
import { checkServerIdentity } from 'node:tls';
import type { Device } from './store.ts';

const enrollmentFile = new URL('../.local/bot-enrollment.json', import.meta.url);
const deviceFile = new URL('../.local/bot-device.json', import.meta.url);
const tokenPattern = /^[a-f0-9]{64}$/;
const usage = 'npm --prefix poc/backend run bot -- join <запрошення> | accept | decline | end | status';

type Enrollment = { api: string; enrollmentToken: string; trustedCertificate: string };
type Snapshot = {
  device: Device;
  families: {
    recipient: { name: string };
    pendingConfirmation: boolean;
    helpers: { id: string; name: string }[];
    requests: { id: string; state: string; declinedBy: string[] }[];
    sessions: { id: string; helper_id: string }[];
  }[];
};

class HTTPError extends Error {
  constructor(public status: number) {
    super(`Backend повернув HTTP ${status}.`);
  }
}

function inviteToken(input: string) {
  const link = URL.canParse(input) ? new URL(input) : null;
  const token = link?.protocol === 'poruch:' && link.hostname === 'invite'
    ? link.searchParams.get('token') ?? '' : input;
  if (!tokenPattern.test(token)) throw new Error('Потрібен токен або посилання із запрошення помічника.');
  return token;
}

function localAPI(config: Enrollment) {
  const base = new URL(config.api);
  if (base.protocol !== 'https:' || !isIPv4(base.hostname) || base.port !== '8788' ||
      base.username || base.password) throw new Error('Потрібна адреса локального dev-backend.');
  const certificate = new X509Certificate(Buffer.from(config.trustedCertificate, 'base64'));

  return <T>(path: string, token?: string, body?: object) => new Promise<T>((resolve, reject) => {
    const payload = body === undefined ? undefined : JSON.stringify(body);
    const headers: Record<string, string> = {};
    if (token) headers.Authorization = `Bearer ${token}`;
    if (payload !== undefined) {
      headers['Content-Type'] = 'application/json';
      headers['Content-Length'] = String(Buffer.byteLength(payload));
    }
    const req = request(new URL(path, base), {
      method: payload === undefined ? 'GET' : 'POST',
      headers,
      ca: certificate.toString(),
      checkServerIdentity(host, peer) {
        if (!certificate.raw.equals(peer.raw)) return new Error('Невідомий сертифікат dev-backend.');
        return checkServerIdentity(host, peer);
      },
      signal: AbortSignal.timeout(5000),
    }, res => {
      let data = '';
      res.setEncoding('utf8');
      res.on('data', chunk => { data += chunk; });
      res.on('error', reject);
      res.on('end', () => {
        const status = res.statusCode ?? 500;
        if (status < 200 || status >= 300) return reject(new HTTPError(status));
        try { resolve(JSON.parse(data) as T); }
        catch { reject(new Error('Backend повернув некоректну відповідь.')); }
      });
    });
    req.on('error', () => reject(new Error('Не вдалося підключитися до dev-backend. Перевірте запуск, адресу та TLS-сертифікат.')));
    req.end(payload);
  });
}

async function readDeviceToken(): Promise<string | undefined> {
  try {
    const { token } = JSON.parse(await readFile(deviceFile, 'utf8')) as { token: string };
    if (typeof token !== 'string' || !tokenPattern.test(token)) throw new Error('Некоректний токен демо-помічниці.');
    return token;
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code !== 'ENOENT') throw error;
  }
}

async function saveDeviceToken(token: string) {
  const tempFile = new URL(`.bot-device-${randomUUID()}.json`, deviceFile);
  try {
    await writeFile(tempFile, JSON.stringify({ token }), { mode: 0o600, flag: 'wx' });
    await rename(tempFile, deviceFile);
  } finally {
    await rm(tempFile, { force: true });
  }
}

function showStatus({ device, families }: Snapshot) {
  if (!families.length) console.log(`${device.name} · Сімейне коло ще не підключено.`);
  for (const family of families) {
    const session = family.sessions[0];
    const pending = family.requests.find(request => request.state === 'pending');
    let status = 'Немає активного звернення.';
    if (family.pendingConfirmation) status = 'Очікуємо підтвердження на iPhone.';
    else if (session) {
      const helper = family.helpers.find(person => person.id === session.helper_id)?.name ?? 'Інший помічник';
      status = `${helper} уже допомагає.`;
    } else if (pending) {
      status = pending.declinedBy.includes(device.id) ? 'Ви відхилили поточне звернення.' : 'Є нове звернення.';
    } else if (family.requests[0]?.state === 'declined') status = 'Усі помічники відхилили звернення.';
    console.log(`${device.name} · ${family.recipient.name} · ${status}`);
  }
}

async function main() {
  const [command, input, ...extra] = process.argv.slice(2);
  if (command === '--help' && input === undefined) return console.log(usage);
  if (!['join', 'accept', 'decline', 'end', 'status'].includes(command) ||
      (command === 'join') !== Boolean(input) || extra.length) throw new Error(usage);

  const invitation = command === 'join' ? inviteToken(input.trim()) : undefined;
  const contents = await readFile(enrollmentFile, 'utf8').catch(error => {
    if (error.code === 'ENOENT') throw new Error('Запустіть dev-backend з прапорцем --enroll для підключення Марії.');
    throw error;
  });
  const config = JSON.parse(contents) as Enrollment;
  const api = localAPI(config);
  let token = await readDeviceToken();

  if (invitation) {
    if (token) {
      try { await api('/snapshot', token); }
      catch (error) {
        if (!(error instanceof HTTPError) || error.status !== 401) throw error;
        token = undefined;
      }
    }
    if (!token) {
      const enrolled = await api<{ token: string }>('/enroll', undefined, { token: config.enrollmentToken }).catch(error => {
        if (error instanceof HTTPError && error.status === 403) {
          throw new Error('Файл підключення Марії прострочений або вже використаний. Перезапустіть dev-backend з --enroll.');
        }
        throw error;
      });
      token = enrolled.token;
      await saveDeviceToken(token);
    }
    await api('/invites/claim', token, { token: invitation });
    console.log('Марія прийняла запрошення. Підтвердьте її в меню «Мої помічники та запрошення» на iPhone.');
    return;
  }

  if (!token) throw new Error('Спочатку підключіть Марію командою bot -- join.');
  const snapshot = await api<Snapshot>('/snapshot', token);
  if (command === 'status') return showStatus(snapshot);
  const families = snapshot.families.filter(family => !family.pendingConfirmation);
  if (!families.length) throw new Error('Марія ще не має підтвердженого сімейного кола.');
  if (command === 'end') {
    const sessions = families.flatMap(family => family.sessions).filter(session => session.helper_id === snapshot.device.id);
    if (!sessions.length) throw new Error('У Марії немає активного сеансу.');
    if (sessions.length > 1) throw new Error('У Марії кілька активних сеансів. Завершіть потрібний сеанс на iPhone.');
    await api(`/sessions/${sessions[0].id}/end`, token, {});
    return console.log('Марія завершила сеанс.');
  }
  const pending = families.flatMap(family => family.requests).filter(request => request.state === 'pending' &&
    !request.declinedBy.includes(snapshot.device.id));
  if (!pending.length) throw new Error('Для Марії немає доступного звернення.');
  if (pending.length > 1) throw new Error('Доступно кілька звернень. Для демо залиште одне активне звернення.');
  await api(`/requests/${pending[0].id}/${command}`, token, {});
  console.log(command === 'accept' ? 'Марія прийняла звернення.' : 'Марія відхилила звернення.');
}

main().catch(error => {
  let message = error instanceof Error ? error.message : 'Помилка демо-помічниці.';
  if (error instanceof HTTPError && error.status === 401) message = 'Токен Марії не чинний. Підключіть її з новим запрошенням.';
  if (error instanceof HTTPError && error.status === 409) message = 'Запрошення або звернення вже недоступне. Перевірте стан командою bot -- status.';
  console.error(message);
  process.exitCode = 1;
});
