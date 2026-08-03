/** Environment configuration, loaded once at process start. */
export interface Env {
  port: number;
  databaseUrl: string;
  blotatoApiKey: string;
  /**
   * The single tenant this deployment's `blotato-api-key` resolves to. There
   * is no multi-tenant lookup in this scope (see `docs/assumptions.md` "Auth
   * / tenancy") — real Blotato is assumed to resolve a tenant from the key
   * elsewhere; here one key maps to exactly one configured tenant.
   */
  tenantId: string;
}

/** Reads and validates required environment variables. */
export function loadEnv(source: NodeJS.ProcessEnv = process.env): Env {
  const databaseUrl = source.DATABASE_URL;
  const blotatoApiKey = source.BLOTATO_API_KEY;
  const tenantId = source.TENANT_ID;

  if (!databaseUrl) {
    throw new Error('Missing required environment variable: DATABASE_URL');
  }
  if (!blotatoApiKey) {
    throw new Error('Missing required environment variable: BLOTATO_API_KEY');
  }
  if (!tenantId) {
    throw new Error('Missing required environment variable: TENANT_ID');
  }

  return {
    port: source.PORT ? Number(source.PORT) : 3000,
    databaseUrl,
    blotatoApiKey,
    tenantId,
  };
}
