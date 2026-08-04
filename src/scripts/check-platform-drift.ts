import { readFile } from 'node:fs/promises';
import { fileURLToPath } from 'node:url';
import { PLATFORMS } from '../domain/types.js';

/**
 * Closes the TS-vs-SQL drift gap ADR 0001 self-flagged: `PLATFORMS` (src/domain/types.ts) and the three
 * `CHECK (platform in (...))` lists in migrations/0001_init.sql are a cross-language duplication a
 * TS-side construct alone can't remove (a migration can't import from `src/`). Wired into `pnpm lint`
 * rather than a vitest test, so it doesn't perturb the vitest test count.
 */

const migrationPath = fileURLToPath(
  new URL('../../migrations/0001_init.sql', import.meta.url),
);

function extractCheckLists(sql: string): string[][] {
  const matches = sql.matchAll(/platform in \(([\s\S]*?)\)/g);
  return [...matches].map(([, body]) =>
    [...(body ?? '').matchAll(/'([a-z0-9_]+)'/g)].map((m) => m[1] as string),
  );
}

async function main(): Promise<void> {
  const sql = await readFile(migrationPath, 'utf8');
  const lists = extractCheckLists(sql);
  const expected = [...PLATFORMS];
  const errors: string[] = [];

  if (lists.length !== 3) {
    errors.push(
      `expected 3 "platform in (...)" CHECK lists in ${migrationPath}, found ${lists.length}`,
    );
  }

  lists.forEach((list, index) => {
    if (JSON.stringify(list) !== JSON.stringify(expected)) {
      errors.push(
        `CHECK list #${index + 1} [${list.join(', ')}] does not match PLATFORMS [${expected.join(', ')}]`,
      );
    }
  });

  if (errors.length > 0) {
    console.error('platform drift check failed:');
    for (const error of errors) {
      console.error(`  - ${error}`);
    }
    process.exit(1);
  }

  console.log(
    `platform drift check passed: all ${lists.length} SQL CHECK lists match PLATFORMS (${expected.length} platforms).`,
  );
}

main().catch((error: unknown) => {
  console.error(error);
  process.exit(1);
});
