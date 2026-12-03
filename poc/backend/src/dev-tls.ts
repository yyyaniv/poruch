import { execFileSync } from 'node:child_process';
import { createPrivateKey, X509Certificate } from 'node:crypto';
import { mkdtemp, readFile, rename, rm, symlink } from 'node:fs/promises';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';

export async function localTLS(local: string, host: string) {
  const certPath = join(local, 'server.crt');
  const keyPath = join(local, 'server.key');
  let existing: [Buffer, Buffer] | undefined;
  try {
    existing = await Promise.all([readFile(certPath), readFile(keyPath)]);
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code !== 'ENOENT') throw error;
  }
  if (existing) {
    const [cert, key] = existing;
    const certificate = new X509Certificate(cert);
    const now = Date.now();
    if (certificate.checkIP(host) && now >= Date.parse(certificate.validFrom) &&
        now < Date.parse(certificate.validTo) && certificate.checkPrivateKey(createPrivateKey(key))) {
      return { cert, key };
    }
  }

  const temp = await mkdtemp(join(local, '.tls-'));
  try {
    // G0 resolves its files relative to cwd. Its temporary tokens stay in this staging directory.
    const stand = new URL('../../stand/', import.meta.url);
    await symlink(fileURLToPath(new URL('configure.mjs', stand)), join(temp, 'configure.mjs'));
    try {
      execFileSync(process.execPath, [fileURLToPath(new URL('local.mjs', stand)), host], {
        cwd: temp,
        env: { PATH: process.env.PATH },
        stdio: 'ignore',
      });
    } catch {
      throw new Error('Не вдалося створити локальний TLS-сертифікат. Перевірте, чи доступний openssl і чи є скрипти в poc/stand.');
    }
    await rename(join(temp, '.local/server.key'), keyPath);
    await rename(join(temp, '.local/server.crt'), certPath);
    const [cert, key] = await Promise.all([readFile(certPath), readFile(keyPath)]);
    return { cert, key };
  } finally {
    await rm(temp, { recursive: true, force: true });
  }
}
