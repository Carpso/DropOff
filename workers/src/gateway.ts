// Unified server-side payment gateway selection. LENCO IS THE ONLY ACTIVE
// GATEWAY (owner directive 2026-12-03: "use lenco not lipila"). Every
// collection and disbursement goes through Lenco. There is NO Lipila primary
// and NO Lipila auth-fallback. Timeouts/5xx are ambiguous and never trigger a
// second provider, so a payment can never double-charge.
//
// Lipila is intentionally NOT deleted: `lipila.ts`, `lipilaCollect`,
// `lipilaDisburse`, `lipilaStatusDetail`, `lipilaDisburseStatusDetail`,
// `POST /webhooks/lipila`, `lipila_logs`, `LIPILA_*`, `/admin/lipila/diagnose`
// and historical `payments.gateway='lipila'` / `payouts.gateway='lipila'`
// reconciliation via `collectionStatus`/`transferStatus` all remain so
// historical rows still settle and the change is reversible. Nothing NEW is
// routed to Lipila.
import {
  lipilaStatusDetail, lipilaDisburseStatusDetail,
  lipilaApiKey, type Env,
} from './lipila';
import {
  lencoCollect, lencoTransfer, lencoCollectionStatus, lencoTransferStatus,
  lencoConfigured,
} from './lenco';

export type Gateway = 'lipila' | 'lenco';
export type GatewayPreference = Gateway | 'auto';

export interface GatewayInit {
  ok: boolean;
  gateway: Gateway;
  /** Our client reference — use this for status polling. */
  reference: string;
  /** Provider's own reference/identifier, for audit only. */
  providerReference?: string;
  raw?: string;
  status: number;
}

export interface GatewayStatus {
  status: 'pending' | 'success' | 'failed';
  reason?: string;
  fee?: number;
}

/** Lenco is the only active money-movement gateway. Any `requested` value
 *  (including a caller-supplied `'lipila'` or `'auto'`) and any `PAYMENT_GATEWAY`
 *  value is ignored for NEW payments — see header. `env` kept for signature
 *  compatibility. */
export function gatewayPreference(_env: Env, _requested?: unknown): GatewayPreference {
  return 'lenco';
}

export function gatewayConfigured(env: Env, gateway: Gateway): boolean {
  return gateway === 'lenco' ? lencoConfigured(env) : !!lipilaApiKey(env);
}

// Constructed GatewayInit for a Lenco result. (Lipila results are still read
// for historical reconciliation via `collectionStatus` / `transferStatus`, but
// no NEW Lipila result is produced.)
function fromLenco(init: Awaited<ReturnType<typeof lencoCollect>>, reference: string): GatewayInit {
  return {
    ok: init.ok,
    gateway: 'lenco',
    reference,
    providerReference: init.lencoReference,
    raw: init.raw,
    status: init.status,
  };
}

export async function collectWithGateway(
  env: Env,
  requested: GatewayPreference | undefined,
  phone: string,
  amount: number,
  reference: string,
  note: string,
  email?: string,
): Promise<GatewayInit> {
  // `requested`/`email` retained for signature compatibility; Lenco is the only
  // active collection gateway. `email` is not forwarded (Lenco momo does not
  // need it).
  void requested;
  void email;
  gatewayPreference(env, requested);
  return fromLenco(await lencoCollect(env, phone, amount, reference, note), reference);
}

export async function transferWithGateway(
  env: Env,
  requested: GatewayPreference | undefined,
  phone: string,
  amount: number,
  reference: string,
  note: string,
): Promise<GatewayInit> {
  void requested;
  gatewayPreference(env, requested);
  return fromLenco(await lencoTransfer(env, phone, amount, reference, note), reference);
}

export async function collectionStatus(env: Env, gateway: Gateway, reference: string): Promise<GatewayStatus> {
  return gateway === 'lenco' ? lencoCollectionStatus(env, reference) : lipilaStatusDetail(env, reference);
}

export async function transferStatus(env: Env, gateway: Gateway, reference: string): Promise<GatewayStatus> {
  return gateway === 'lenco' ? lencoTransferStatus(env, reference) : lipilaDisburseStatusDetail(env, reference);
}
