import { env } from 'cloudflare:test';
import { beforeAll } from 'vitest';

// The schema lives in workers/migrations/*.sql (the same files applied to live
// D1). Vite bundles them as raw text so the integration tests run against the
// REAL schema instead of a hand-copied subset that could drift.
const migrationFiles = import.meta.glob('../../migrations/*.sql', {
  query: '?raw',
  import: 'default',
  eager: true,
}) as Record<string, string>;

/** Split a migration into single statements. Quote-aware so a ';' inside a
 *  SQL string literal never ends a statement, and full-line `--` comments are
 *  dropped (D1 exec treats a leading comment as an empty statement). The
 *  migrations contain no triggers/transactions/PRAGMAs, which is what makes
 *  this simple splitter safe. */
export function splitSql(sql: string): string[] {
  const out: string[] = [];
  let current = '';
  let inString = false;
  for (let i = 0; i < sql.length; i++) {
    const ch = sql[i];
    if (inString) {
      current += ch;
      if (ch === "'") {
        if (sql[i + 1] === "'") current += sql[++i]; // escaped ''
        else inString = false;
      }
      continue;
    }
    if (ch === "'") {
      inString = true;
      current += ch;
      continue;
    }
    if (ch === '-' && sql[i + 1] === '-') {
      const nl = sql.indexOf('\n', i);
      i = nl === -1 ? sql.length : nl; // skip comment, keep the newline
      current += '\n';
      continue;
    }
    if (ch === ';') {
      if (current.trim()) out.push(current.trim());
      current = '';
      continue;
    }
    current += ch;
  }
  if (current.trim()) out.push(current.trim());
  return out;
}

beforeAll(async () => {
  const names = Object.keys(migrationFiles).sort(); // 0001…0091 in numeric order
  for (const name of names) {
    const statements = splitSql(migrationFiles[name]);
    // Batch per migration (atomic, like a migration apply), chunked under
    // D1's per-batch statement cap.
    for (let i = 0; i < statements.length; i += 50) {
      const chunk = statements.slice(i, i + 50).map((s) => env.DB.prepare(s));
      await env.DB.batch(chunk);
    }
  }
});
