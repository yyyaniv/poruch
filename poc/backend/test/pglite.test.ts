import assert from 'node:assert/strict';
import { mkdtemp, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import { migrate } from '../src/db.ts';
import { PGliteDatabase } from '../src/pglite.ts';
import { Store } from '../src/store.ts';

test('PGlite persists enrollment and isolates concurrent work from a rolled back transaction', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'poruch-pglite-'));
  try {
    const db = new PGliteDatabase(directory);
    let enrollmentToken: string;
    try {
      await migrate(db);
      const store = new Store(db);
      const rollback = new Error('Rollback test');
      let read!: ReturnType<PGliteDatabase['query']>;
      let enrollment!: Promise<string>;
      await assert.rejects(db.transaction(async tx => {
        await tx.query('UPDATE mutation_lock SET revision=1 WHERE id=1');
        read = db.query('SELECT revision::integer AS revision FROM mutation_lock');
        enrollment = store.enrollment('helper', 'Юрій');
        throw rollback;
      }), rollback);
      assert.deepEqual((await read).rows, [{ revision: 0 }]);
      enrollmentToken = await enrollment;
    } finally {
      await db.close();
    }

    const reopened = new PGliteDatabase(directory);
    try {
      await migrate(reopened);
      const store = new Store(reopened);
      const enrolled = await store.enroll(enrollmentToken);
      assert.equal(enrolled.device.role, 'helper');
      assert.equal(enrolled.device.name, 'Юрій');
      assert.deepEqual(await store.authenticate(enrolled.token), enrolled.device);
    } finally {
      await reopened.close();
    }
  } finally {
    await rm(directory, { recursive: true, force: true });
  }
});
