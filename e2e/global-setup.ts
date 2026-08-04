import { execFileSync, spawn } from 'node:child_process';
import { writeFile } from 'node:fs/promises';
import { createRequire } from 'node:module';
import { Client } from 'pg';
import {
  type E2EState,
  PG_CONTAINER_NAME,
  PG_HOST_PORT,
  REPO_ROOT,
  STATE_FILE_PATH,
} from './shared.js';

const DATABASE_URL = `postgres://postgres:postgres@localhost:${PG_HOST_PORT}/blotato`;
const BLOTATO_API_KEY = 'e2e-test-key';
const TENANT_ID = '99999999-9999-9999-9999-999999999999';

/**
 * The named data volume survives container recreation, so prior e2e rows persist — scope deletes to
 * `TENANT_ID` for idempotent re-seeding. Order matters: no `on delete cascade` from comments/posts to
 * social_accounts.
 */
async function resetPriorE2EFixture(client: Client): Promise<void> {
  await client.query(
    `delete from comments where account_id in
       (select id from social_accounts where tenant_id = $1)`,
    [TENANT_ID],
  );
  await client.query(
    `delete from posts where account_id in
       (select id from social_accounts where tenant_id = $1)`,
    [TENANT_ID],
  );
  await client.query('delete from social_accounts where tenant_id = $1', [
    TENANT_ID,
  ]);
}

/** `platform_post_id` 'tweet-root-1' is the one root tweet x.adapter.ts's stub fixture recognizes — sync reads from it, no real network call. */
async function seedTenantAccountAndPost(client: Client): Promise<string> {
  await resetPriorE2EFixture(client);

  const accountResult = await client.query<{ id: string }>(
    `insert into social_accounts (tenant_id, platform, external_account_id)
     values ($1, 'x', 'e2e-ext-account-1') returning id`,
    [TENANT_ID],
  );
  const accountId = accountResult.rows[0]?.id;
  if (!accountId) throw new Error('e2e account seed failed');

  const postResult = await client.query<{ id: string }>(
    `insert into posts (account_id, platform, platform_post_id)
     values ($1, 'x', 'tweet-root-1') returning id`,
    [accountId],
  );
  const postId = postResult.rows[0]?.id;
  if (!postId) throw new Error('e2e post seed failed');

  return postId;
}

async function waitForPostgres(): Promise<void> {
  const deadline = Date.now() + 30_000;
  let lastError: unknown;
  while (Date.now() < deadline) {
    const client = new Client({ connectionString: DATABASE_URL });
    try {
      await client.connect();
      await client.end();
      return;
    } catch (error) {
      lastError = error;
      await client.end().catch(() => {});
      await new Promise((resolve) => setTimeout(resolve, 500));
    }
  }
  throw new Error(
    `Postgres on port ${PG_HOST_PORT} never became reachable: ${String(lastError)}`,
  );
}

/** `docker compose run` (not `up`) reuses the postgres service's config without publishing its committed 5432 port; `-p` republishes onto `PG_HOST_PORT` instead. */
function startPostgresContainer(): void {
  execFileSync('docker', ['rm', '-f', PG_CONTAINER_NAME], { stdio: 'ignore' });
  execFileSync(
    'docker',
    [
      'compose',
      'run',
      '--rm',
      '-d',
      '--name',
      PG_CONTAINER_NAME,
      '-p',
      `${PG_HOST_PORT}:5432`,
      'postgres',
    ],
    { cwd: REPO_ROOT, stdio: 'inherit' },
  );
}

/**
 * Spawns the real `src/index.ts` as its own OS process (not an in-process import) so it genuinely
 * re-runs `loadEnv()` and Fastify's real `listen()`. `PORT=0` binds an ephemeral port; its value is only
 * observable via Fastify's startup log line, parsed from stdout. `NODE_ENV=production` forces plain-JSON
 * pino output so that parse is reliable.
 */
const require = createRequire(import.meta.url);

async function startApp(databaseUrl: string): Promise<number> {
  const tsxCli = require.resolve('tsx/cli');
  const child = spawn(process.execPath, [tsxCli, 'src/index.ts'], {
    cwd: REPO_ROOT,
    env: {
      ...process.env,
      DATABASE_URL: databaseUrl,
      BLOTATO_API_KEY,
      TENANT_ID,
      PORT: '0',
      NODE_ENV: 'production',
      LOG_LEVEL: 'info',
    },
    stdio: ['ignore', 'pipe', 'pipe'],
  });
  child.unref();

  let stderrBuffer = '';
  child.stderr?.on('data', (chunk: Buffer) => {
    stderrBuffer += chunk.toString();
  });

  const port = await new Promise<number>((resolve, reject) => {
    const timeout = setTimeout(() => {
      reject(
        new Error(
          `e2e app did not report a listening port within 15s. stderr:\n${stderrBuffer}`,
        ),
      );
    }, 15_000);

    let stdoutBuffer = '';
    child.stdout?.on('data', (chunk: Buffer) => {
      stdoutBuffer += chunk.toString();
      const lines = stdoutBuffer.split('\n');
      stdoutBuffer = lines.pop() ?? '';
      for (const line of lines) {
        if (!line.trim()) continue;
        try {
          const parsed = JSON.parse(line) as { msg?: string };
          const match = parsed.msg?.match(/Server listening at .*:(\d+)/);
          if (match?.[1]) {
            clearTimeout(timeout);
            resolve(Number(match[1]));
          }
        } catch {
          // Non-JSON stdout noise (shouldn't happen with NODE_ENV=production); ignored.
        }
      }
    });

    child.once('exit', (code) => {
      clearTimeout(timeout);
      reject(
        new Error(
          `e2e app process exited early (code ${code}) before listening. stderr:\n${stderrBuffer}`,
        ),
      );
    });
  });

  if (typeof child.pid !== 'number') {
    throw new Error('e2e app process has no pid');
  }

  // No `/v2` here: APIRequestContext resolves a leading-slash path against baseURL per WHATWG URL rules,
  // dropping any path baseURL has — the spec carries the full `/v2/...` prefix instead.
  process.env.E2E_BASE_URL = `http://127.0.0.1:${port}`;
  process.env.E2E_API_KEY = BLOTATO_API_KEY;

  return child.pid;
}

export default async function globalSetup(): Promise<void> {
  startPostgresContainer();
  await waitForPostgres();

  const seedClient = new Client({ connectionString: DATABASE_URL });
  await seedClient.connect();
  let postId: string;
  try {
    postId = await seedTenantAccountAndPost(seedClient);
  } finally {
    await seedClient.end();
  }
  process.env.E2E_POST_ID = postId;

  const appPid = await startApp(DATABASE_URL);

  const state: E2EState = {
    appPid,
    pgContainerName: PG_CONTAINER_NAME,
    pgStartedByThisRun: true,
  };
  await writeFile(STATE_FILE_PATH, JSON.stringify(state, null, 2), 'utf8');
}
