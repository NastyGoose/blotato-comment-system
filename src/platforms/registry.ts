import { UnsupportedOperationError } from '../domain/errors.js';
import type { Platform } from '../domain/types.js';
import type { PlatformAdapter } from './adapter.js';
import { createXAdapter } from './adapters/x.adapter.js';
import { createYoutubeAdapter } from './adapters/youtube.adapter.js';

type AdapterFactory = () => PlatformAdapter;

/**
 * Code-level map, not a dynamic/pluggable runtime registry — mirrors the
 * closed `Platform` union and the `CHECK`-constraint stance in
 * `docs/decisions/0001-platform-extensibility-mechanism.md`. Adding platform
 * #10 means: a new adapter file, one new entry here, widening the `Platform`
 * union, and widening the DB `CHECK` constraint in a migration — all four,
 * never just one. Only `x` and `youtube` are implemented in this take-home
 * (per TASK-4's scope of "1-2 concrete adapters"); the other 7 platforms in
 * the `Platform` union have no adapter yet and resolve to the same
 * `UnsupportedOperationError` an unregistered platform would.
 */
const adapterFactories: Partial<Record<Platform, AdapterFactory>> = {
  x: createXAdapter,
  youtube: createYoutubeAdapter,
};

/** Resolves a `Platform` to its adapter. Adding a platform = one new entry here. */
export function getPlatformAdapter(platform: Platform): PlatformAdapter {
  const createAdapter = adapterFactories[platform];
  if (!createAdapter) {
    throw new UnsupportedOperationError(
      `no adapter registered for platform "${platform}"`,
    );
  }
  return createAdapter();
}
