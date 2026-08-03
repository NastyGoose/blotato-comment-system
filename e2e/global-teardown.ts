import { execFileSync } from 'node:child_process';
import { readFile, rm } from 'node:fs/promises';
import { type E2EState, REPO_ROOT, STATE_FILE_PATH } from './shared.js';

/**
 * Tears down both the spawned app process and the disposable Postgres
 * container this run started (`pgStartedByThisRun` — always `true` today,
 * kept as a field rather than a bare stop-always call in case a future run
 * mode reuses an already-running instance). The container was started
 * `--rm`, so stopping it is enough for Docker to remove it; nothing here
 * touches the persistent dev `blotato-postgres` service or the unrelated
 * `payments-be-db-1` container.
 */
export default async function globalTeardown(): Promise<void> {
  let state: E2EState;
  try {
    const raw = await readFile(STATE_FILE_PATH, 'utf8');
    state = JSON.parse(raw) as E2EState;
  } catch {
    // global-setup never got far enough to write state — nothing to tear down.
    return;
  }

  try {
    process.kill(state.appPid, 'SIGTERM');
  } catch {
    // Already exited (e.g. crashed mid-run) — fine, nothing left to kill.
  }

  if (state.pgStartedByThisRun) {
    try {
      execFileSync('docker', ['stop', state.pgContainerName], {
        cwd: REPO_ROOT,
        stdio: 'ignore',
      });
    } catch {
      // Already stopped/removed — fine.
    }
  }

  await rm(STATE_FILE_PATH, { force: true });
}
