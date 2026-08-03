import path from 'node:path';
import { fileURLToPath } from 'node:url';

/**
 * Shared constants between `global-setup.ts`, `global-teardown.ts`, and the
 * spec file. Setup and teardown run as separate module instances within the
 * same `playwright test` invocation, so anything teardown needs (container
 * name, app pid) travels through `STATE_FILE_PATH`, not an in-memory
 * reference — see `global-setup.ts`'s closing comment for why.
 */

export const E2E_ROOT = fileURLToPath(new URL('.', import.meta.url));
export const REPO_ROOT = path.join(E2E_ROOT, '..');

/**
 * A high, uncommon port for this tier's disposable Postgres — chosen to
 * avoid the documented conflict on 5432 (an unrelated `payments-be-db-1`
 * container on this machine) without touching that container or
 * `docker-compose.yml`'s committed `5432:5432` mapping.
 */
export const PG_HOST_PORT = process.env.E2E_PG_PORT ?? '55432';

/** Distinct from the compose file's `container_name: blotato-postgres` so a stopped dev container never collides. */
export const PG_CONTAINER_NAME = 'blotato-postgres-e2e';

export const STATE_FILE_PATH = path.join(E2E_ROOT, '.e2e-state.json');

export interface E2EState {
  appPid: number;
  pgContainerName: string;
  /** Whether this run started the container itself (vs. found it already running) — decides teardown. */
  pgStartedByThisRun: boolean;
}

export function requireEnv(name: string): string {
  const value = process.env[name];
  if (!value) {
    throw new Error(
      `${name} is not set — global-setup.ts must run before this spec (are you running Playwright directly instead of "pnpm test:e2e"?)`,
    );
  }
  return value;
}
