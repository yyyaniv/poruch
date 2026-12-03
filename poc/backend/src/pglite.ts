import { PGlite } from '@electric-sql/pglite';
import type { Database, Query } from './db.ts';

// PostgreSQL's simple query path accepts batches such as the migration files.
async function query(client: Pick<PGlite, 'query' | 'exec'>, sql: string, params: any[] = []) {
  if (params.length) return client.query(sql, params);
  return (await client.exec(sql)).at(-1) ?? { rows: [] };
}

export class PGliteDatabase implements Database {
  private readonly client: PGlite;

  constructor(dataDir?: string) {
    this.client = new PGlite(dataDir);
  }

  query(sql: string, params?: any[]): ReturnType<Query['query']> {
    return query(this.client, sql, params);
  }

  transaction<T>(fn: (q: Query) => Promise<T>): Promise<T> {
    // PGlite queues other queries while the transaction callback owns the connection.
    return this.client.transaction(tx => fn({ query: (sql, params) => query(tx, sql, params) }));
  }

  close() {
    return this.client.close();
  }
}
