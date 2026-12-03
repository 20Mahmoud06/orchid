import { createClient } from "jsr:@supabase/supabase-js@2";

import {
  asInt,
  asString,
  KASHIER_WEBHOOK_AMOUNT_UNIT,
  normalizeKashierAmountToCents,
  readKashierWebhookEvent,
  requireEnv,
  resolveKashierWebhookAmountUnit,
  verifyKashierSignature,
} from "../_shared/kashier.ts";

// Kashier transaction webhook.
//
// This endpoint is called by Kashier's servers, not by the apps, so it is
// deployed WITHOUT Supabase JWT verification:
//
//   supabase functions deploy kashier-webhook --no-verify-jwt
//
// Security properties:
// * HMAC-SHA256 is verified with KASHIER_PAYMENT_API_KEY over the payload built
//   from the received `data.signatureKeys`, using a constant-time comparison.
//   `data.hash` is deliberately ignored: it is not a merchant-verifiable
//   signature.
// * The database function locks the attempt/order, records every verified
//   delivery in an append-only table, deduplicates on transactionId + status,
//   and is the only writer of trusted payment state.
// * Amounts/currency are checked against the server-side payment attempt.
// * The webhook amount unit is still unverified, so every SUCCESS is
//   quarantined instead of settled. The event and raw delivery are kept for a
//   service-role operator replay. See KASHIER_WEBHOOK_AMOUNT_UNIT.
// * Nothing sensitive or personally identifiable is logged.
//
// Kashier acknowledges HTTP 200 and HTTP 409 and retries any other status. A
// repeated transactionId + status returns 409. A genuinely transient
// correlation/database failure returns 503 so Kashier retries; a permanently
// uncorrelated event is stored for manual reconciliation and acknowledged with
// 200 (retrying it cannot change the outcome).

function ack(status: number, retryAfterSeconds?: number): Response {
  // Kashier discards the body and reads only the status code.
  const headers: Record<string, string> = {};
  if (retryAfterSeconds !== undefined) {
    headers["Retry-After"] = String(retryAfterSeconds);
  }
  return new Response(null, { status, headers });
}

export interface KashierWebhookDeps {
  paymentApiKey?: string;
  admin?: {
    rpc: (
      fn: string,
      args: Record<string, unknown>,
    ) => Promise<{ data: unknown; error: unknown }>;
  };
  resolveAmountUnit?: () => "major" | "minor" | null;
}

export async function handleKashierWebhook(
  req: Request,
  deps?: KashierWebhookDeps,
): Promise<Response> {
  if (req.method === "OPTIONS") {
    return new Response("ok", { status: 200 });
  }
  if (req.method !== "POST") {
    return ack(405);
  }

  let paymentApiKey: string;
  let supabaseUrl: string | undefined;
  let serviceKey: string | undefined;
  try {
    paymentApiKey = deps?.paymentApiKey ?? requireEnv("KASHIER_PAYMENT_API_KEY");
    if (!deps?.admin) {
      supabaseUrl = requireEnv("SUPABASE_URL");
      serviceKey = requireEnv("SUPABASE_SERVICE_ROLE_KEY");
    }
  } catch (error) {
    console.error(
      "kashier-webhook: configuration error",
      error instanceof Error ? error.message : "unknown",
    );
    return ack(503, 120);
  }

  let body: unknown;
  try {
    body = await req.json();
  } catch (_) {
    return ack(400);
  }

  let event: ReturnType<typeof readKashierWebhookEvent>;
  try {
    event = readKashierWebhookEvent(body);
  } catch (_) {
    return ack(400);
  }

  const data = event.data;

  let validSignature = false;
  try {
    validSignature = await verifyKashierSignature(
      data,
      req.headers.get("x-kashier-signature") ?? "",
      paymentApiKey,
    );
  } catch (error) {
    // Malformed signatureKeys or a missing signed field is never a valid
    // signature. Do not log the payload.
    console.error(
      "kashier-webhook: signature verification error",
      error instanceof Error ? error.message : "unknown",
    );
    return ack(401);
  }

  if (!validSignature) {
    console.error("kashier-webhook: invalid signature");
    return ack(401);
  }

  const transactionId = asString(data.transactionId);
  if (!transactionId) {
    return ack(400);
  }

  const rawStatus = asString(data.status);
  if (!rawStatus) {
    return ack(400);
  }

  // Pass any non-empty status through. process_kashier_callback records an
  // unhandled status instead of guessing an outcome.
  const status = rawStatus.toUpperCase();
  const eventType = asString(event.event);
  const merchantOrderId = asString(data.merchantOrderId);
  const kashierOrderId = asString(data.kashierOrderId);
  const method = asString(data.method)?.toLowerCase() ?? null;
  const currency = asString(data.currency);
  const amountRaw = asString(data.amount);

  // Resolves the configured amount unit (fail-closed if missing or invalid).
  // If resolution returns null, the database treats amount as unverified
  // and quarantines the attempt fail-closed.
  const unitResolver = deps?.resolveAmountUnit ?? resolveKashierWebhookAmountUnit;
  const amountCents = normalizeKashierAmountToCents(
    data.amount,
    unitResolver(),
  );

  const admin = deps?.admin ??
    createClient(supabaseUrl!, serviceKey!, {
      auth: { autoRefreshToken: false, persistSession: false },
    });

  const { data: rpcData, error } = await admin.rpc(
    "process_kashier_callback",
    {
      p_transaction_id: transactionId,
      p_merchant_order_id: merchantOrderId,
      p_kashier_order_id: kashierOrderId,
      p_status: status,
      p_method: method,
      p_amount_cents: amountCents,
      p_amount_raw: amountRaw,
      p_currency: currency,
      p_event_type: eventType,
      p_payload: body,
    },
  );

  if (error) {
    // Return a retryable non-2xx so Kashier retries. The whole SQL function is
    // atomic, so a retry can safely process the same event. Durable history is
    // created only when the transaction commits; a retry recreates it.
    console.error(
      "kashier-webhook: process_kashier_callback failed",
      JSON.stringify({
        code: (error as any).code ?? "unknown",
        message: (error as any).message ?? "unknown",
        txn: transactionId,
        status,
      }),
    );
    return ack(503, 120);
  }

  const result = rpcData !== null && typeof rpcData === "object"
    ? asString((rpcData as Record<string, unknown>).result) ?? "unknown"
    : "unknown";
  const duplicate = rpcData !== null && typeof rpcData === "object" &&
    (rpcData as Record<string, unknown>).duplicate === true;
  const attemptId = rpcData !== null && typeof rpcData === "object"
    ? asString((rpcData as Record<string, unknown>).attempt_id)
    : null;
  const orderId = rpcData !== null && typeof rpcData === "object"
    ? asString((rpcData as Record<string, unknown>).order_id)
    : null;
  const eventId = rpcData !== null && typeof rpcData === "object"
    ? asInt((rpcData as Record<string, unknown>).event_id)
    : null;
  const deliveryId = rpcData !== null && typeof rpcData === "object"
    ? asInt((rpcData as Record<string, unknown>).delivery_id)
    : null;
  const deliveryNumber = rpcData !== null && typeof rpcData === "object"
    ? asInt((rpcData as Record<string, unknown>).delivery_number)
    : null;
  const ackStatus = rpcData !== null && typeof rpcData === "object"
    ? asInt((rpcData as Record<string, unknown>).ack_status)
    : null;
  const retryable = rpcData !== null && typeof rpcData === "object" &&
    (rpcData as Record<string, unknown>).retryable === true;
  const reason = rpcData !== null && typeof rpcData === "object"
    ? asString((rpcData as Record<string, unknown>).reason)
    : null;

  // Transaction id is safe to log; card data and customer details are not.
  const logRecord = {
    txn: transactionId,
    status,
    result,
    duplicate,
    attempt: attemptId ?? "none",
    order: orderId ?? "none",
    event_id: eventId ?? "none",
    delivery_id: deliveryId ?? "none",
    delivery_number: deliveryNumber ?? "none",
    reason: reason ?? "none",
  };

  if (retryable) {
    console.warn(
      "kashier-webhook: transient failure; Kashier should retry",
      JSON.stringify(logRecord),
    );
  } else if (
    result === "amount_unverified" ||
    result.startsWith("uncorrelated_") ||
    result === "merchant_order_mismatch" ||
    result === "method_mismatch" ||
    result === "amount_mismatch" ||
    result === "duplicate_payment" ||
    result === "paid_on_canceled_order" ||
    result === "unhandled_status" ||
    result === "unknown_preserved" ||
    result === "disputed"
  ) {
    console.error(
      "kashier-webhook: operator action required",
      JSON.stringify(logRecord),
    );
  } else {
    console.log("kashier-webhook: processed", JSON.stringify(logRecord));
  }

  if (retryable || ackStatus === 503) {
    return ack(503, 120);
  }

  // 409 tells Kashier this transactionId + status was already received.
  if (ackStatus === 409 || (ackStatus === null && duplicate)) {
    return ack(409);
  }

  return ack(200);
}

if (!Deno.env.get("DENO_TESTING")) {
  Deno.serve((req: Request) => handleKashierWebhook(req));
}
