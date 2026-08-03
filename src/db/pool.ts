import { Pool, type QueryResult, type QueryResultRow } from 'pg';

/** Thin query layer over `pg` — no ORM, so migrations stay portable Postgres SQL. */
export function createPool(connectionString: string): Pool {
  return new Pool({ connectionString });
}

export function query<T extends QueryResultRow>(
  pool: Pool,
  text: string,
  params?: unknown[],
): Promise<QueryResult<T>> {
  return pool.query<T>(text, params);
}
