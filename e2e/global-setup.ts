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
 * The compose Postgres's data lives in a named volume that survives this
 * run's container being recreated (`docker rm -f` in `startPostgresContainer`
 * removes the *container*, not the volume) — so a prior e2e run's rows are
 * still there. Deleting only rows scoped to `TENANT_ID` (this fixture's own,
 * fixed tenant) before re-seeding makes setup idempotent across repeated
 * local runs without touching any other data the shared volume might hold
 * (e.g. rows from ordinary `pnpm dev` usage against the same compose
 * Postgres). Order matters: `comments`/`posts` reference `social_accounts`
 * with no `on delete cascade`.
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

/**
 * Matches the seed-data shape `src/db/postgres-comment.repository.test.ts`
 * already uses (`tenant_id` on `social_accounts`, `platform = 'x'` posts
 * referencing it) — reused here rather than inventing a second seeding
 * convention. `platform_post_id` is `tweet-root-1`, the one root tweet
 * `src/platforms/adapters/x.adapter.ts`'s stub fixture recognizes; that
 * fixture is what `GET .../comments` actually syncs from, deterministically,
 * with no real network call.
 */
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

/**
 * `docker compose run` (not `up`) reuses the `postgres` service's image, env,
 * and `/docker-entrypoint-initdb.d` migration mount from `docker-compose.yml`
 * without publishing that file's committed `5432:5432` port — `-p` here
 * republishes onto `PG_HOST_PORT` instead, so this never contends with the
 * unrelated `payments-be-db-1` container already bound to host 5432 on this
 * machine, and never touches the committed compose file.
 */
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
 * Spawns the real `src/index.ts` bootstrap as its own OS process (not an
 * in-process import) — see `docs/e2e-testing.md` for why this, rather than
 * importing `main()`'s logic, was the chosen option: a spawned process
 * genuinely re-runs `loadEnv()` against real environment variables and boots
 * Fastify's real `listen()` path, which an in-process import would only
 * partially exercise (same Node process, same module cache as the test
 * runner). `PORT=0` binds an OS-assigned ephemeral port so parallel/repeated
 * runs never collide; Fastify's own startup log
 * (`node_modules/fastify/lib/server.js`'s `"Server listening at <address>"`)
 * is the only place that port is observable, so stdout is parsed for it.
 * `NODE_ENV=production` is set purely to get plain-JSON pino lines instead of
 * `pino-pretty`'s colorized text, so that parse is reliable.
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

  // No `/v2` here deliberately: an APIRequestContext with a `baseURL` that has
  // its own path resolves a leading-slash request URL per WHATWG URL rules
  // (`new URL('/x', 'http://h/v2')` => `http://h/x`, dropping `/v2`) — the
  // spec file's request paths carry the full `/v2/...` prefix instead.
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
