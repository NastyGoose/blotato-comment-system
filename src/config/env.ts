/** Environment configuration, loaded once at process start. */
export interface Env {
  port: number;
  databaseUrl: string;
  blotatoApiKey: string;
  /** The single tenant this deployment's api key resolves to — no multi-tenant lookup in scope (assumptions "Auth / tenancy"). */
  tenantId: string;
}

const UUID_PATTERN =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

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
  // social_accounts.tenant_id is a uuid column — a non-UUID value here doesn't fail until the
  // first real query, as an unmapped 500 on every request. Fail loudly at boot instead.
  if (!UUID_PATTERN.test(tenantId)) {
    throw new Error(
      `TENANT_ID must be a valid UUID (matching social_accounts.tenant_id's column type), got: "${tenantId}"`,
    );
  }

  return {
    port: source.PORT ? Number(source.PORT) : 3000,
    databaseUrl,
    blotatoApiKey,
    tenantId,
  };
}
