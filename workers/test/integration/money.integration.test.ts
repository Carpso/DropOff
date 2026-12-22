import { env } from 'cloudflare:test';
import { describe, expect, it } from 'vitest';

import {
  enqueuePayout,
  findAdminMoneyIdempotent,
  logAdminMoneyAction,
  settlePaymentSuccess,
} from '../../src/index';

// D1-backed integration tests for the money paths (Step 3 follow-up).
//
// These run in the REAL Workers runtime (workerd) against a real D1 database
// seeded with the real schema from workers/migrations/*.sql (setup-db.ts), so
// the idempotency guarantees below are exercised with actual SQL rather than
// mocked statements.
//
// Run with: npx vitest run --config vitest.integration.config.ts

/** Seed a pending wallet top-up payment and return its id. */
async function seedTopup(amount = 10, phone = '260971000001'): Promise<number> {
  const r = await env.DB.prepare(
    `INSERT INTO payments (phone, provider, amount_zmw, status, kind, credit_zmw, gateway, gateway_reference)
     VALUES (?1, 'mtn', ?2, 'pending', 'topup', ?2, 'lenco', ?3)`,
  ).bind(phone, amount, `ref-${crypto.randomUUID()}`).run();
  return Number(r.meta.last_row_id);
}

async function walletBalance(phone: string): Promise<number> {
  const row = await env.DB.prepare('SELECT balance_zmw AS b FROM wallets WHERE phone = ?1').bind(phone).first<{ b: number }>();
  return Number(row?.b ?? 0);
}

async function ledgerCount(phone: string): Promise<number> {
  const row = await env.DB.prepare('SELECT COUNT(*) AS n FROM wallet_ledger WHERE phone = ?1').bind(phone).first<{ n: number }>();
  return Number(row?.n ?? 0);
}

describe('D1 money integration', () => {
  it('duplicate webhook replay does not double-settle payment', async () => {
    const phone = '260971000001';
    const id = await seedTopup(10, phone);

    await settlePaymentSuccess(env, id, 'success');
    await settlePaymentSuccess(env, id, 'success'); // exact webhook replay

    expect(await walletBalance(phone)).toBe(10); // credited ONCE, not 20
    expect(await ledgerCount(phone)).toBe(1);
    const pay = await env.DB.prepare('SELECT status, settled FROM payments WHERE id = ?1').bind(id).first<{ status: string; settled: number }>();
    expect(pay?.status).toBe('success');
    expect(pay?.settled).toBe(1);
  });

  it('cron reconcile + webhook race settles once', async () => {
    const phone = '260971000002';
    const id = await seedTopup(25, phone);

    // The webhook and the minute-cron reconcile both see the payment as
    // success at the same time. The claim UPDATE ... WHERE settled = 0 must
    // let exactly one of them settle it.
    await Promise.all([
      settlePaymentSuccess(env, id, 'success'),
      settlePaymentSuccess(env, id, 'success'),
    ]);

    expect(await walletBalance(phone)).toBe(25);
    expect(await ledgerCount(phone)).toBe(1);
  });

  it('timeout retry uses stable business reference and does not double-charge', async () => {
    const phone = '260971000003';
    const paymentId = await seedTopup(5, phone);

    // First attempt times out at the provider; the retry runs the same
    // enqueue. The partial unique index (payment_id, kind) must return the
    // ORIGINAL payout (same reference) instead of queueing a second transfer.
    const first = await enqueuePayout(env, { kind: 'refund', paymentId, phone, amount: 5 });
    const retry = await enqueuePayout(env, { kind: 'refund', paymentId, phone, amount: 5 });

    expect(first.duplicate).toBe(false);
    expect(retry.duplicate).toBe(true);
    expect(retry.id).toBe(first.id);
    expect(retry.reference).toBe(first.reference);
    const row = await env.DB.prepare('SELECT COUNT(*) AS n FROM payouts WHERE payment_id = ?1 AND kind = ?2')
      .bind(paymentId, 'refund').first<{ n: number }>();
    expect(Number(row?.n)).toBe(1);
  });

  it('replayed admin money action with same idempotency key returns same audit/result', async () => {
    const result = { refunded: true, amount_zmw: 5 };
    const auditId = await logAdminMoneyAction(env, {
      action: 'refund',
      actorPhone: '260976847775',
      actorRole: 'superadmin',
      targetType: 'payment',
      targetId: 42,
      idempotencyKey: 'idem-integration-1',
      request: { idempotency_key: 'idem-integration-1' },
      result,
    });
    expect(auditId).toBeTruthy();

    const replay = await findAdminMoneyIdempotent(env, 'refund', 42, 'idem-integration-1');
    expect(replay?.audit_id).toBe(auditId);
    expect(replay?.refunded).toBe(true);
    expect(replay?.amount_zmw).toBe(5);
    expect(replay?.idempotent_replay).toBe(true);

    // A different key (or none) must never be answered from that audit row.
    expect(await findAdminMoneyIdempotent(env, 'refund', 42, 'idem-other')).toBeNull();
    expect(await findAdminMoneyIdempotent(env, 'refund', 42, null)).toBeNull();
  });
});
