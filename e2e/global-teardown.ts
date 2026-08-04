import { execFileSync } from 'node:child_process';
import { readFile, rm } from 'node:fs/promises';
import { type E2EState, REPO_ROOT, STATE_FILE_PATH } from './shared.js';

/**
 * Tears down the spawned app process and the (`--rm`) Postgres container this run started;
 * `pgStartedByThisRun` is a field, not a bare call, for a future run mode that reuses an
 * already-running instance.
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
