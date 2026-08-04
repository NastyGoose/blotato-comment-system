import { UnsupportedOperationError } from '../domain/errors.js';
import type { Platform } from '../domain/types.js';
import type { PlatformAdapter } from './adapter.js';
import { createXAdapter } from './adapters/x.adapter.js';
import { createYoutubeAdapter } from './adapters/youtube.adapter.js';

type AdapterFactory = () => PlatformAdapter;

/**
 * Code-level map, not a dynamic registry (ADR 0001). Adding a platform needs a new adapter file, an entry
 * here, and widening both the `Platform` union and the DB `CHECK` constraint. Only `x`/`youtube` are
 * implemented; other platforms resolve to `UnsupportedOperationError`.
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
