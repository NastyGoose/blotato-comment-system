import { describe, expect, it } from 'vitest';
import { UnsupportedOperationError } from '../domain/errors.js';
import { getPlatformAdapter } from './registry.js';

describe('getPlatformAdapter', () => {
  it('should resolve the x adapter for platform "x"', () => {
    const adapter = getPlatformAdapter('x');
    expect(adapter.platform).toBe('x');
  });

  it('should resolve the youtube adapter for platform "youtube"', () => {
    const adapter = getPlatformAdapter('youtube');
    expect(adapter.platform).toBe('youtube');
  });

  it('should return a fresh adapter instance on each call', () => {
    const first = getPlatformAdapter('x');
    const second = getPlatformAdapter('x');
    expect(first).not.toBe(second);
  });

  it('should throw UnsupportedOperationError for a platform with no registered adapter', () => {
    expect(() => getPlatformAdapter('instagram')).toThrow(
      UnsupportedOperationError,
    );
    expect(() => getPlatformAdapter('instagram')).toThrow(/instagram/);
  });
});
