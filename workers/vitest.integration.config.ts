import { defineWorkersConfig } from '@cloudflare/vitest-pool-workers/config';

// D1-backed integration tests: the real Worker runtime (workerd) with the real
// wrangler.toml bindings, so the money paths run against actual D1 SQL.
// Run with: npx vitest run --config vitest.integration.config.ts
export default defineWorkersConfig({
  test: {
    include: ['test/integration/**/*.test.ts'],
    setupFiles: ['test/integration/setup-db.ts'],
    // Every test file starts from an empty D1 and applies migrations itself.
    isolatedStorage: true,
    poolOptions: {
      workers: {
        singleWorker: true,
        // Test-only config: the production wrangler.toml declares bindings
        // (Workers AI, send_email) that cannot start in a local test runtime.
        wrangler: { configPath: './wrangler.test.toml' },
      },
    },
  },
});
