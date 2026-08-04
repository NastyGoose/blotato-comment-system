import path from 'node:path';
import { fileURLToPath } from 'node:url';

// Shared constants between global-setup/teardown/spec. Setup and teardown are separate module
// instances, so state travels via `STATE_FILE_PATH`, not an in-memory reference.

export const E2E_ROOT = fileURLToPath(new URL('.', import.meta.url));
export const REPO_ROOT = path.join(E2E_ROOT, '..');

/** High/uncommon port for this tier's disposable Postgres — avoids the 5432 conflict with an unrelated local container. */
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
