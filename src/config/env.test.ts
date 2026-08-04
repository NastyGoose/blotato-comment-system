import { describe, expect, it } from 'vitest';
import { loadEnv } from './env.js';

const validEnv = {
  DATABASE_URL: 'postgres://postgres:postgres@localhost:5432/blotato',
  BLOTATO_API_KEY: 'test-key',
  TENANT_ID: '00000000-0000-4000-8000-000000000000',
};

describe('loadEnv', () => {
  it('should load a valid environment', () => {
    const env = loadEnv(validEnv);
    expect(env).toEqual({
      port: 3000,
      databaseUrl: validEnv.DATABASE_URL,
      blotatoApiKey: validEnv.BLOTATO_API_KEY,
      tenantId: validEnv.TENANT_ID,
    });
  });

  it('should reject a non-UUID TENANT_ID', () => {
    expect(() => loadEnv({ ...validEnv, TENANT_ID: 'dev-tenant' })).toThrow(
      /TENANT_ID must be a valid UUID/,
    );
  });

  it('should accept an uppercase UUID (case-insensitive)', () => {
    const env = loadEnv({
      ...validEnv,
      TENANT_ID: '00000000-0000-4000-8000-000000000000'.toUpperCase(),
    });
    expect(env.tenantId).toBe(
      '00000000-0000-4000-8000-000000000000'.toUpperCase(),
    );
  });

  it('should throw when DATABASE_URL is missing', () => {
    const { DATABASE_URL, ...rest } = validEnv;
    expect(() => loadEnv(rest)).toThrow(
      'Missing required environment variable: DATABASE_URL',
    );
  });

  it('should throw when BLOTATO_API_KEY is missing', () => {
    const { BLOTATO_API_KEY, ...rest } = validEnv;
    expect(() => loadEnv(rest)).toThrow(
      'Missing required environment variable: BLOTATO_API_KEY',
    );
  });

  it('should throw when TENANT_ID is missing', () => {
    const { TENANT_ID, ...rest } = validEnv;
    expect(() => loadEnv(rest)).toThrow(
      'Missing required environment variable: TENANT_ID',
    );
  });

  it('should default PORT to 3000 when unset, and parse it when set', () => {
    expect(loadEnv(validEnv).port).toBe(3000);
    expect(loadEnv({ ...validEnv, PORT: '4321' }).port).toBe(4321);
  });
});
