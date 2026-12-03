import { X509Certificate } from 'node:crypto';
import { once } from 'node:events';
import { mkdir, mkdtemp, rename, rm, rmdir, writeFile } from 'node:fs/promises';
import { isIPv4 } from 'node:net';
import { networkInterfaces } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { createApp } from './app.ts';
import { migrate } from './db.ts';
import { localTLS } from './dev-tls.ts';
import { PGliteDatabase } from './pglite.ts';
import { Store } from './store.ts';

const local = fileURLToPath(new URL('../.local/', import.meta.url));

async function writeEnrollments(store: Store, api: string, trustedCertificate: string, helper: string, recipient: string) {
  const temp = await mkdtemp(join(local, '.enrollment-'));
  try {
    const profiles = [
      { file: 'helper', role: 'helper', name: helper },
      { file: 'recipient', role: 'recipient', name: recipient },
      { file: 'bot', role: 'helper', name: 'Марія' },
    ];
    for (const { file, role, name } of profiles) {
      const enrollmentToken = await store.enrollment(role, name);
      const configuration = {
        api, enrollmentToken, role, trustedCertificate,
      };
      await writeFile(join(temp, `${file}-enrollment.json`), JSON.stringify(configuration, null, 2), { mode: 0o600 });
      if (role === 'recipient') {
        const payload = Buffer.from(JSON.stringify(configuration)).toString('base64url');
        await writeFile(join(temp, 'recipient-enrollment.url'), `poruch://enroll?d=${payload}\n`, { mode: 0o600 });
      }
    }
    for (const profile of profiles) {
      const file = `${profile.file}-enrollment.json`;
      await rename(join(temp, file), join(local, file));
    }
    await rename(join(temp, 'recipient-enrollment.url'), join(local, 'recipient-enrollment.url'));
  } finally {
    await rm(temp, { recursive: true, force: true });
  }
}

async function main() {
  const [host, ...args] = process.argv.slice(2);
  if (!host || !isIPv4(host) || (args.length > 0 &&
      (args.length !== 3 || args[0] !== '--enroll' || args.slice(1).some(name => !name.trim() || name.length > 80)))) {
    throw new Error('Запуск: npm run dev -- <IPv4 Mac> [--enroll "Ім’я помічника" "Ім’я отримувача"]');
  }
  if (!Object.values(networkInterfaces()).flat().some(address => address?.address === host)) {
    throw new Error('Задайте IPv4-адресу, призначену одному з мережевих інтерфейсів цього Mac.');
  }

  const shutdown = new AbortController();
  const stop = () => shutdown.abort();
  process.on('SIGINT', stop);
  process.on('SIGTERM', stop);
  try {
    await mkdir(local, { recursive: true, mode: 0o700 });
    const lock = join(local, 'dev.lock');
    try {
      await mkdir(lock, { mode: 0o700 });
    } catch (error) {
      if ((error as NodeJS.ErrnoException).code === 'EEXIST') {
        throw new Error('Локальна БД заблокована. Зупиніть попередній dev-процес або перевірте блокування за інструкцією в RUNBOOK.');
      }
      throw error;
    }

    try {
      const port = 8788;
      const api = `https://${host}:${port}`;
      const tls = await localTLS(local, host);
      const trustedCertificate = new X509Certificate(tls.cert).raw.toString('base64');
      const db = new PGliteDatabase(join(local, 'pgdata'));
      try {
        await migrate(db);
        const store = new Store(db);
        await store.endAfterRestart();
        const app = createApp(store, { publicURL: api, tls, trustedCertificate, relayOnly: false });
        try {
          await once(app.server.listen(port, host), 'listening');
          if (args.length) {
            await writeEnrollments(store, api, trustedCertificate, args[1], args[2]);
            console.log('Створено файли підключення помічника, отримувача й демо-помічниці та посилання для iPhone. Строк дії — 10 хвилин.');
          }
          console.log(`Backend «Поруч» готовий на ${api}`);
          if (!shutdown.signal.aborted) await once(shutdown.signal, 'abort');
        } finally {
          await app.close();
        }
      } finally {
        await db.close();
      }
    } finally {
      await rmdir(lock);
    }
  } finally {
    process.off('SIGINT', stop);
    process.off('SIGTERM', stop);
  }
}

main().catch(error => {
  console.error(error instanceof Error ? error.message : 'Помилка запуску локального backend.');
  process.exitCode = 1;
});
