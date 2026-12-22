import { defineConfig } from 'vitest/config';

// Unit suite (npm test). D1-backed integration tests live in
// test/integration/** and need the Workers runtime, so they run separately:
//   npx vitest run --config vitest.integration.config.ts
export default defineConfig({
  test: {
    exclude: ['node_modules/**', 'dist/**', 'test/integration/**'],
  },
});
