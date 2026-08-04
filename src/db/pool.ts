import { Pool } from 'pg';

/** Thin query layer over `pg` — no ORM, so migrations stay portable Postgres SQL. */
export function createPool(connectionString: string): Pool {
  return new Pool({ connectionString });
}
