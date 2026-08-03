import { defineConfig } from '@playwright/test';

/**
 * API-testing mode only (`playwright.request`) — no `page`/browser context
 * anywhere in this config or `e2e/`. This project has no browser UI
 * (`docs/reuse-from-claude-kit.md` already skipped the kit's browser-driven
 * Playwright skills for that reason); this is the one Playwright use case
 * that fits: driving real HTTP requests at a real, port-bound server.
 *
 * A separate, slower tier from `pnpm test` on purpose — see
 * `docs/e2e-testing.md` for the full split rationale. `workers: 1` +
 * `mode: 'serial'` in the spec: the reply/dedupe scenarios build on the
 * comment id the list-comments scenario discovers via a real sync, so these
 * few scenarios are meant to run as one ordered story, not in parallel.
 */
export default defineConfig({
  testDir: './e2e',
  testMatch: '**/*.e2e-spec.ts',
  fullyParallel: false,
  workers: 1,
  retries: 0,
  timeout: 30_000,
  reporter: 'list',
  globalSetup: './e2e/global-setup.ts',
  globalTeardown: './e2e/global-teardown.ts',
});
