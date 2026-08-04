import { defineConfig } from '@playwright/test';

// API-testing mode only (`playwright.request`) — no browser `page` anywhere in this config or `e2e/`.
// `workers: 1`: reply/dedupe scenarios build on a comment id the list-comments scenario discovers via a
// real sync, so specs run as one ordered story, not in parallel.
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
