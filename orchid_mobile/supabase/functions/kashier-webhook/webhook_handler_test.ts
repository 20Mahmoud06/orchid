import { assertEquals, assertFalse } from "jsr:@std/assert@1";

// Ensure testing mode
Deno.env.set("DENO_TESTING", "1");
Deno.env.set("KASHIER_PAYMENT_API_KEY", "test_payment_api_key_123");
Deno.env.set("SUPABASE_URL", "https://example.supabase.co");
Deno.env.set("SUPABASE_SERVICE_ROLE_KEY", "service_role_test_key");

import {
  buildKashierSignaturePayload,
  computeKashierSignature,
  type KashierWebhookData,
} from "../_shared/kashier.ts";

const { handleKashierWebhook } = await import("./index.ts");

const TEST_API_KEY = "test_payment_api_key_123";

async function createSignedRequest(
  data: KashierWebhookData,
  signatureOverride?: string,
): Promise<Request> {
  const signature = signatureOverride !== undefined
    ? signatureOverride
    : await computeKashierSignature(
      buildKashierSignaturePayload(data),
      TEST_API_KEY,
    );

  const body = {
    event: "pay",
    data,
  };

  return new Request("https://example.supabase.co/functions/v1/kashier-webhook", {
    method: "POST",
    headers: {
      "Content-Type": "application/json",
      "x-kashier-signature": signature,
    },
    body: JSON.stringify(body),
  });
}

function createMockAdmin(rpcHandler: (args: Record<string, unknown>) => { data: unknown; error: unknown }) {
  const rpcCalls: Array<{ fn: string; args: Record<string, unknown> }> = [];
  return {
    rpcCalls,
    admin: {
      rpc: async (fn: string, args: Record<string, unknown>) => {
        rpcCalls.push({ fn, args });
        return rpcHandler(args);
      },
    },
  };
}

// -----------------------------------------------------------------------------
// Scenario 1: Valid signed Wallet SUCCESS webhook
// -----------------------------------------------------------------------------
Deno.test("1. Valid signed Wallet SUCCESS webhook: amount=640 EGP, unit=major -> settles automatically at 64000 cents", async () => {
  const data: KashierWebhookData = {
    transactionId: "TX_1001",
    merchantOrderId: "attempt-uuid-001",
    kashierOrderId: "kashier-ord-001",
    orderReference: "attempt-uuid-001",
    status: "SUCCESS",
    method: "wallet",
    amount: 640,
    currency: "EGP",
    signatureKeys: [
      "amount",
      "currency",
      "kashierOrderId",
      "merchantOrderId",
      "method",
      "orderReference",
      "status",
      "transactionId",
    ],
  };

  const { admin, rpcCalls } = createMockAdmin((args) => {
    assertEquals(args.p_amount_cents, 64000);
    assertEquals(args.p_currency, "EGP");
    assertEquals(args.p_status, "SUCCESS");
    assertEquals(args.p_method, "wallet");
    assertEquals(args.p_transaction_id, "TX_1001");
    assertEquals(args.p_merchant_order_id, "attempt-uuid-001");

    return {
      data: {
        result: "paid",
        state: "settled",
        ack_status: 200,
        duplicate: false,
        attempt_id: "attempt-uuid-001",
        order_id: "order-uuid-001",
      },
      error: null,
    };
  });

  const req = await createSignedRequest(data);
  const resp = await handleKashierWebhook(req, {
    paymentApiKey: TEST_API_KEY,
    admin,
    resolveAmountUnit: () => "major",
  });

  assertEquals(resp.status, 200);
  assertEquals(rpcCalls.length, 1);
  assertEquals(rpcCalls[0].args.p_amount_cents, 64000);
});

// -----------------------------------------------------------------------------
// Scenario 2: Missing amount-unit configuration
// -----------------------------------------------------------------------------
Deno.test("2. Missing amount-unit configuration -> fail closed and quarantine (p_amount_cents is null)", async () => {
  const data: KashierWebhookData = {
    transactionId: "TX_1002",
    merchantOrderId: "attempt-uuid-002",
    status: "SUCCESS",
    method: "wallet",
    amount: 640,
    currency: "EGP",
    signatureKeys: ["amount", "currency", "merchantOrderId", "method", "status", "transactionId"],
  };

  const { admin, rpcCalls } = createMockAdmin((args) => {
    assertEquals(args.p_amount_cents, null);
    return {
      data: {
        result: "amount_unverified",
        state: "quarantined",
        ack_status: 200,
        duplicate: false,
      },
      error: null,
    };
  });

  const req = await createSignedRequest(data);
  const resp = await handleKashierWebhook(req, {
    paymentApiKey: TEST_API_KEY,
    admin,
    resolveAmountUnit: () => null, // missing configuration
  });

  assertEquals(resp.status, 200);
  assertEquals(rpcCalls.length, 1);
  assertEquals(rpcCalls[0].args.p_amount_cents, null);
});

// -----------------------------------------------------------------------------
// Scenario 3: Invalid amount-unit configuration
// -----------------------------------------------------------------------------
Deno.test("3. Invalid amount-unit configuration -> fail closed and quarantine", async () => {
  const data: KashierWebhookData = {
    transactionId: "TX_1003",
    merchantOrderId: "attempt-uuid-003",
    status: "SUCCESS",
    method: "wallet",
    amount: 640,
    currency: "EGP",
    signatureKeys: ["amount", "currency", "merchantOrderId", "method", "status", "transactionId"],
  };

  const { admin, rpcCalls } = createMockAdmin((args) => {
    assertEquals(args.p_amount_cents, null);
    return {
      data: {
        result: "amount_unverified",
        state: "quarantined",
        ack_status: 200,
        duplicate: false,
      },
      error: null,
    };
  });

  // Temporarily set invalid env var
  Deno.env.set("KASHIER_WEBHOOK_AMOUNT_UNIT", "cents_invalid");

  const req = await createSignedRequest(data);
  const resp = await handleKashierWebhook(req, {
    paymentApiKey: TEST_API_KEY,
    admin,
    // uses default resolveKashierWebhookAmountUnit which parses KASHIER_WEBHOOK_AMOUNT_UNIT
  });

  Deno.env.delete("KASHIER_WEBHOOK_AMOUNT_UNIT");

  assertEquals(resp.status, 200);
  assertEquals(rpcCalls.length, 1);
  assertEquals(rpcCalls[0].args.p_amount_cents, null);
});

// -----------------------------------------------------------------------------
// Scenario 4: Amount mismatch
// -----------------------------------------------------------------------------
Deno.test("4. Amount mismatch -> no settlement (review_required, result=amount_mismatch)", async () => {
  const data: KashierWebhookData = {
    transactionId: "TX_1004",
    merchantOrderId: "attempt-uuid-004",
    status: "SUCCESS",
    method: "wallet",
    amount: 500, // Attempt expects 640
    currency: "EGP",
    signatureKeys: ["amount", "currency", "merchantOrderId", "method", "status", "transactionId"],
  };

  const { admin, rpcCalls } = createMockAdmin((args) => {
    assertEquals(args.p_amount_cents, 50000);
    return {
      data: {
        result: "amount_mismatch",
        state: "review_required",
        ack_status: 200,
        duplicate: false,
        reason: "A successful payment amount or currency did not match the attempt",
      },
      error: null,
    };
  });

  const req = await createSignedRequest(data);
  const resp = await handleKashierWebhook(req, {
    paymentApiKey: TEST_API_KEY,
    admin,
    resolveAmountUnit: () => "major",
  });

  assertEquals(resp.status, 200);
  assertEquals(rpcCalls.length, 1);
});

// -----------------------------------------------------------------------------
// Scenario 5: Currency mismatch
// -----------------------------------------------------------------------------
Deno.test("5. Currency mismatch -> no settlement (review_required, currency mismatch)", async () => {
  const data: KashierWebhookData = {
    transactionId: "TX_1005",
    merchantOrderId: "attempt-uuid-005",
    status: "SUCCESS",
    method: "wallet",
    amount: 640,
    currency: "USD", // Attempt expects EGP
    signatureKeys: ["amount", "currency", "merchantOrderId", "method", "status", "transactionId"],
  };

  const { admin, rpcCalls } = createMockAdmin((args) => {
    assertEquals(args.p_currency, "USD");
    return {
      data: {
        result: "amount_mismatch",
        state: "review_required",
        ack_status: 200,
        duplicate: false,
        reason: "A successful payment amount or currency did not match the attempt",
      },
      error: null,
    };
  });

  const req = await createSignedRequest(data);
  const resp = await handleKashierWebhook(req, {
    paymentApiKey: TEST_API_KEY,
    admin,
    resolveAmountUnit: () => "major",
  });

  assertEquals(resp.status, 200);
  assertEquals(rpcCalls.length, 1);
  assertEquals(rpcCalls[0].args.p_currency, "USD");
});

// -----------------------------------------------------------------------------
// Scenario 6: Duplicate delivery
// -----------------------------------------------------------------------------
Deno.test("6. Duplicate delivery -> idempotent behavior (returns 409 ack)", async () => {
  const data: KashierWebhookData = {
    transactionId: "TX_1006",
    merchantOrderId: "attempt-uuid-006",
    status: "SUCCESS",
    method: "wallet",
    amount: 640,
    currency: "EGP",
    signatureKeys: ["amount", "currency", "merchantOrderId", "method", "status", "transactionId"],
  };

  const { admin, rpcCalls } = createMockAdmin(() => {
    return {
      data: {
        result: "duplicate_delivery",
        state: "settled",
        ack_status: 409,
        duplicate: true,
      },
      error: null,
    };
  });

  const req = await createSignedRequest(data);
  const resp = await handleKashierWebhook(req, {
    paymentApiKey: TEST_API_KEY,
    admin,
    resolveAmountUnit: () => "major",
  });

  // Kashier acknowledges 409 for duplicate delivery
  assertEquals(resp.status, 409);
  assertEquals(rpcCalls.length, 1);
});

// -----------------------------------------------------------------------------
// Scenario 7: Invalid signature
// -----------------------------------------------------------------------------
Deno.test("7. Invalid signature -> no settlement (returns 401, no database RPC call)", async () => {
  const data: KashierWebhookData = {
    transactionId: "TX_1007",
    merchantOrderId: "attempt-uuid-007",
    status: "SUCCESS",
    method: "wallet",
    amount: 640,
    currency: "EGP",
    signatureKeys: ["amount", "currency", "merchantOrderId", "method", "status", "transactionId"],
  };

  const { admin, rpcCalls } = createMockAdmin(() => {
    throw new Error("RPC should never be called when signature is invalid");
  });

  const req = await createSignedRequest(data, "invalid_forged_signature_digest");
  const resp = await handleKashierWebhook(req, {
    paymentApiKey: TEST_API_KEY,
    admin,
    resolveAmountUnit: () => "major",
  });

  assertEquals(resp.status, 401);
  assertEquals(rpcCalls.length, 0);
});

// -----------------------------------------------------------------------------
// Scenario 8: Already settled event
// -----------------------------------------------------------------------------
Deno.test("8. Already settled event -> no duplicate charge or duplicate settlement", async () => {
  const data: KashierWebhookData = {
    transactionId: "TX_1008",
    merchantOrderId: "attempt-uuid-008",
    status: "SUCCESS",
    method: "wallet",
    amount: 640,
    currency: "EGP",
    signatureKeys: ["amount", "currency", "merchantOrderId", "method", "status", "transactionId"],
  };

  const { admin, rpcCalls } = createMockAdmin(() => {
    return {
      data: {
        result: "already_succeeded",
        state: "settled",
        ack_status: 200,
        duplicate: false,
        attempt_id: "attempt-uuid-008",
        order_id: "order-uuid-008",
      },
      error: null,
    };
  });

  const req = await createSignedRequest(data);
  const resp = await handleKashierWebhook(req, {
    paymentApiKey: TEST_API_KEY,
    admin,
    resolveAmountUnit: () => "major",
  });

  assertEquals(resp.status, 200);
  assertEquals(rpcCalls.length, 1);
});
