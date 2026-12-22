import type { Env } from '../../src/lipila';

// Typed bindings for `cloudflare:test`: the integration tests see the same Env
// (DB, R2, vars) the deployed Worker gets from wrangler.toml.
declare module 'cloudflare:test' {
  interface ProvidedEnv extends Env {}
}

// Vite's glob import (available at test-bundle time via the workers pool).
// Declared here instead of pulling in `vite/client`, whose web typings would
// clash with @cloudflare/workers-types.
declare global {
  interface ImportMeta {
    glob: (pattern: string, options?: { query?: string; import?: string; eager?: boolean }) => Record<string, unknown>;
  }
}
