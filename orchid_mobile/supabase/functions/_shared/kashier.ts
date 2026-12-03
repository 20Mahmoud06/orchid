// Shared Kashier helpers used by session creation and the webhook.
//
// Verified from Kashier's official documentation:
// * Create session: POST /v3/payment/sessions; `Authorization` is the secret
//   key and `api-key` is the Payment API Key.
// * Webhook signature: HMAC-SHA256 over the alphabetically sorted
//   `data.signatureKeys`, URL-encoding only the values, compared with the
//   `x-kashier-signature` header. `data.hash` is NOT a merchant-verifiable
//   signature and is ignored.
// * Webhook outcome: branch on `data.status` (SUCCESS, FAILURE, PENDING), not
//   on the `event` name.
//
// Unresolved in Phase 1:
// * The unit of `data.amount` in a real webhook. The docs example (`11334`)
//   conflicts with the create/verify examples (`"100.00"`). Until a TEST
//   webhook is observed, KASHIER_WEBHOOK_AMOUNT_UNIT stays null and the webhook
//   passes a NULL amount to the database, which refuses to settle.
// * Whether `data.merchantOrderId` exactly echoes the create-session `order`
//   value. The database fails closed (`unknown_attempt`) if it does not.

import {
  asInt,
  asString,
  assertHttpsUrl,
  constantTimeEqual,
  corsHeaders,
  corsJson,
  isUuid,
  json,
  optionalEnv,
  requireEnv,
} from "./paymob.ts";

export {
  asInt,
  asString,
  assertHttpsUrl,
  corsHeaders,
  corsJson,
  isUuid,
  json,
  optionalEnv,
  requireEnv,
};

export const KASHIER_TEST_BASE_URL = "https://test-api.kashier.io";

export type KashierWebhookStatus = "SUCCESS" | "FAILURE" | "PENDING";
export type KashierAmountUnit = "major" | "minor";

/**
 * Documented payment-session statuses from the official Kashier OpenAPI
 * contract. A session starts CREATED, becomes OPENED/PENDING, and settles into
 * one of the final states. `FAILED` here is the SESSION status, not a single
 * transaction FAILURE.
 */
export const KASHIER_SESSION_STATUSES = [
  "CREATED",
  "OPENED",
  "PENDING",
  "ABANDONED",
  "PAID",
  "FAILED",
  "EXPIRED",
  "AUTHORIZED",
  "REFUNDED",
  "PARTIALLY_REFUNDED",
  "REFUND_PENDING",
  "VOIDED",
  "REVERSED",
  "REJECTED",
] as const;

export type KashierSessionStatus = (typeof KASHIER_SESSION_STATUSES)[number];

const KASHIER_SESSION_STATUS_SET = new Set<string>(KASHIER_SESSION_STATUSES);

/** Sessions in these states can no longer accept a payment. */
export const KASHIER_TERMINAL_UNPAID_SESSION_STATUSES = new Set<string>([
  "FAILED",
  "EXPIRED",
  "ABANDONED",
  "REJECTED",
]);

/**
 * These states mean money moved or was reserved. A session read alone is not
 * enough to settle; the attempt must be quarantined for reconciliation.
 */
export const KASHIER_MONEY_MOVED_SESSION_STATUSES = new Set<string>([
  "PAID",
  "AUTHORIZED",
  "REFUNDED",
  "PARTIALLY_REFUNDED",
  "REFUND_PENDING",
  "VOIDED",
  "REVERSED",
]);

export function normalizeKashierSessionStatus(
  value: unknown,
): KashierSessionStatus | null {
  const status = asString(value)?.toUpperCase();
  if (status && KASHIER_SESSION_STATUS_SET.has(status)) {
    return status as KashierSessionStatus;
  }
  return null;
}

export function isKashierSessionTerminalUnpaid(value: unknown): boolean {
  const status = asString(value)?.toUpperCase();
  return status !== undefined &&
    KASHIER_TERMINAL_UNPAID_SESSION_STATUSES.has(status);
}

export function isKashierSessionMoneyMoved(value: unknown): boolean {
  const status = asString(value)?.toUpperCase();
  return status !== undefined &&
    KASHIER_MONEY_MOVED_SESSION_STATUSES.has(status);
}

export interface KashierSessionSnapshot {
  status: string;
  merchantOrderId: string | null;
  amount: string | null;
  currency: string | null;
}

/**
 * Accepts either `{ data: { status, ... } }` (GET .../payment) or the direct
 * session document returned by create/abandon. Unknown status strings are kept
 * verbatim so the database can fail closed and record the contract change.
 */
export function readKashierSessionSnapshot(
  value: unknown,
): KashierSessionSnapshot {
  if (value === null || typeof value !== "object" || Array.isArray(value)) {
    throw new Error("invalid Kashier session response");
  }

  const envelope = value as Record<string, unknown>;
  const candidate = envelope.data;
  const session = candidate !== null && typeof candidate === "object" &&
      !Array.isArray(candidate)
    ? candidate as Record<string, unknown>
    : envelope;

  const status = asString(session.status)?.toUpperCase();
  if (!status) {
    throw new Error("missing Kashier session status");
  }

  return {
    status,
    merchantOrderId: asString(session.merchantOrderId) ?? null,
    amount: asString(session.amount) ?? null,
    currency: asString(session.currency) ?? null,
  };
}

export function kashierSessionVerificationPath(sessionId: string): string {
  if (!sessionId || !sessionId.trim()) {
    throw new Error("missing Kashier session id");
  }
  return `v3/payment/sessions/${encodeURIComponent(sessionId)}/payment`;
}

export function kashierSessionAbandonPath(sessionId: string): string {
  if (!sessionId || !sessionId.trim()) {
    throw new Error("missing Kashier session id");
  }
  return `v3/payment/sessions/${encodeURIComponent(sessionId)}`;
}

/**
 * Resolves the webhook amount unit from the environment.
 *
 * Accepts ONLY explicit "major" or "minor". Missing or invalid configuration
 * returns null (fail-closed), which causes SUCCESS callbacks to be quarantined
 * as amount_unverified rather than settling with an unverified unit.
 *
 * For the confirmed Kashier Wallet Sandbox contract (e.g. data.amount: 640 for 640.00 EGP),
 * KASHIER_WEBHOOK_AMOUNT_UNIT must be explicitly configured as "major" in Supabase secrets.
 */
export function resolveKashierWebhookAmountUnit(): KashierAmountUnit | null {
  const env = optionalEnv("KASHIER_WEBHOOK_AMOUNT_UNIT");
  if (env === "major" || env === "minor") {
    return env;
  }
  return null;
}

export const KASHIER_WEBHOOK_AMOUNT_UNIT: KashierAmountUnit | null =
  resolveKashierWebhookAmountUnit();

export interface KashierWebhookData {
  transactionId?: unknown;
  merchantOrderId?: unknown;
  kashierOrderId?: unknown;
  orderReference?: unknown;
  status?: unknown;
  method?: unknown;
  amount?: unknown;
  currency?: unknown;
  transactionResponseCode?: unknown;
  signatureKeys?: unknown;
  [key: string]: unknown;
}

export interface KashierWebhookEvent {
  event?: unknown;
  data: KashierWebhookData;
}

export function readKashierWebhookEvent(value: unknown): KashierWebhookEvent {
  if (value === null || typeof value !== "object" || Array.isArray(value)) {
    throw new Error("invalid webhook body");
  }

  const event = value as Record<string, unknown>;
  const data = event.data;
  if (data === null || typeof data !== "object" || Array.isArray(data)) {
    throw new Error("missing webhook data object");
  }

  return {
    event: event.event,
    data: data as KashierWebhookData,
  };
}

export function normalizeKashierStatus(
  value: unknown,
): KashierWebhookStatus | null {
  const status = asString(value)?.toUpperCase();
  if (status === "SUCCESS" || status === "FAILURE" || status === "PENDING") {
    return status;
  }
  return null;
}

function encodeKashierSignatureValue(value: unknown): string {
  if (value === null || value === undefined) {
    throw new Error("missing signature value");
  }
  if (typeof value === "object") {
    throw new Error("object is not a scalar signature value");
  }

  // RFC 3986 encoding. encodeURIComponent leaves !'()* unescaped, while
  // Kashier's PHP example uses PHP_QUERY_RFC3986 and its JS example uses
  // query-string's strict encoder. Both percent-encode those five characters.
  return encodeURIComponent(String(value)).replace(
    /[!'()*]/g,
    (char) => `%${char.charCodeAt(0).toString(16).toUpperCase()}`,
  );
}

/**
 * Builds the exact canonical string Kashier signs. Exported for unit tests.
 * Throws on a malformed signatureKeys array or a missing signed field.
 */
export function buildKashierSignaturePayload(
  data: KashierWebhookData,
): string {
  const rawKeys = data.signatureKeys;
  if (!Array.isArray(rawKeys) || rawKeys.length === 0) {
    throw new Error("missing signatureKeys");
  }

  const keys: string[] = [];
  for (const key of rawKeys) {
    if (typeof key !== "string" || key.length === 0) {
      throw new Error("invalid signature key");
    }
    keys.push(key);
  }

  if (new Set(keys).size !== keys.length) {
    throw new Error("duplicate signature key");
  }

  return [...keys].sort().map((key) => {
    if (!(key in data)) {
      throw new Error(`missing signed field: ${key}`);
    }
    return `${key}=${encodeKashierSignatureValue(data[key])}`;
  }).join("&");
}

export async function computeKashierSignature(
  payload: string,
  paymentApiKey: string,
): Promise<string> {
  const encoder = new TextEncoder();
  const key = await crypto.subtle.importKey(
    "raw",
    encoder.encode(paymentApiKey),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const signature = await crypto.subtle.sign(
    "HMAC",
    key,
    encoder.encode(payload),
  );
  return Array.from(new Uint8Array(signature))
    .map((byte) => byte.toString(16).padStart(2, "0"))
    .join("");
}

export async function verifyKashierSignature(
  data: KashierWebhookData,
  receivedSignature: string,
  paymentApiKey: string,
): Promise<boolean> {
  if (!receivedSignature.trim()) return false;
  const expected = await computeKashierSignature(
    buildKashierSignaturePayload(data),
    paymentApiKey,
  );
  return constantTimeEqual(expected, receivedSignature);
}

/** EGP cents -> Kashier's major-unit decimal string ("14000" -> "140.00"). */
export function formatKashierAmount(amountCents: number): string {
  if (!Number.isSafeInteger(amountCents) || amountCents <= 0) {
    throw new Error("invalid amount");
  }
  const whole = Math.floor(amountCents / 100);
  const fraction = amountCents % 100;
  return `${whole}.${fraction.toString().padStart(2, "0")}`;
}

/**
 * Converts a provider amount to cents only when the caller supplies a verified
 * unit. A null unit always returns null, even for an otherwise valid amount.
 */
export function normalizeKashierAmountToCents(
  value: unknown,
  unit: KashierAmountUnit | null,
): number | null {
  if (unit === null) return null;

  const raw = asString(value);
  if (!raw) return null;

  if (unit === "minor") {
    if (!/^\d+$/.test(raw)) return null;
    const cents = Number(raw);
    return Number.isSafeInteger(cents) && cents > 0 ? cents : null;
  }

  if (!/^\d+(\.\d{1,2})?$/.test(raw)) return null;
  const [whole, fraction = ""] = raw.split(".");
  const cents = Number(whole) * 100 +
    Number((fraction + "00").slice(0, 2));
  return Number.isSafeInteger(cents) && cents > 0 ? cents : null;
}

export const ALLOWED_KASHIER_HOSTS = new Set<string>([
  "checkout.kashier.io",
  "test-checkout.kashier.io",
  "test-api.kashier.io",
  "api.kashier.io",
]);

export function assertKashierSessionUrl(value: unknown): string {
  const raw = asString(value);
  if (!raw) throw new Error("missing Kashier session URL");

  let parsed: URL;
  try {
    parsed = new URL(raw);
  } catch (_) {
    throw new Error("Kashier session URL is not a valid URL");
  }

  if (parsed.protocol !== "https:") {
    throw new Error("Kashier session URL must use https");
  }

  if (parsed.username || parsed.password) {
    throw new Error(
      "Kashier session URL must not contain embedded credentials",
    );
  }

  if (parsed.port && parsed.port !== "443") {
    throw new Error("Kashier session URL must use default https port");
  }

  const hostname = parsed.hostname.toLowerCase();

  // Reject IP literals (IPv4 and IPv6)
  if (
    /^(\d{1,3}\.){3}\d{1,3}$/.test(hostname) ||
    hostname.startsWith("[") ||
    hostname.endsWith("]")
  ) {
    throw new Error("Kashier session URL must not use an IP address");
  }

  // Must strictly be an allowed Kashier host or valid subdomain of kashier.io
  const isAllowedHost = ALLOWED_KASHIER_HOSTS.has(hostname) ||
    hostname === "kashier.io" ||
    (hostname.endsWith(".kashier.io") && !hostname.includes("..") &&
      !hostname.startsWith("."));

  if (!isAllowedHost) {
    throw new Error(
      `Kashier session URL host is not an allowed Kashier host: ${hostname}`,
    );
  }

  return raw;
}

export function kashierBaseUrl(): string {
  const raw = optionalEnv("KASHIER_BASE_URL") ?? KASHIER_TEST_BASE_URL;
  assertHttpsUrl(raw, "KASHIER_BASE_URL");
  return raw.endsWith("/") ? raw.slice(0, -1) : raw;
}
