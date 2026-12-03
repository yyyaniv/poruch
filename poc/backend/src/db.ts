import { Pool } from 'pg';
import { readFile } from 'node:fs/promises';
export interface Query { query(sql: string, params?: any[]): Promise<{ rows: any[] }> }
export interface Database extends Query { transaction<T>(fn: (q: Query) => Promise<T>): Promise<T>; close(): Promise<void> }
export class Postgres implements Database {
  private pool: Pool;
  constructor(connectionString: string) { this.pool = new Pool({ connectionString, max: 5 }); }
  async query(sql: string, params: any[] = []) { return this.pool.query(sql, params); }
  async transaction<T>(fn: (q: Query) => Promise<T>): Promise<T> {
    const client = await this.pool.connect();
    try { await client.query('BEGIN'); const result = await fn(client); await client.query('COMMIT'); return result; }
    catch (error) { await client.query('ROLLBACK'); throw error; } finally { client.release(); }
  }
  async close() { await this.pool.end(); }
}
export async function migrate(db: Query) {
  await db.query(await readFile(new URL('../migrations/001_initial.sql', import.meta.url), 'utf8'));
  await db.query(await readFile(new URL('../migrations/002_declines.sql', import.meta.url), 'utf8'));
  await db.query(await readFile(new URL('../migrations/003_declined_request_state.sql', import.meta.url), 'utf8'));
}
