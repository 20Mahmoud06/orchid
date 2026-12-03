import {
  assertEquals,
  assertFalse,
  assertThrows,
} from "jsr:@std/assert@1";

import {
  assertKashierSessionUrl,
  buildKashierSignaturePayload,
  computeKashierSignature,
  formatKashierAmount,
  isKashierSessionMoneyMoved,
  isKashierSessionTerminalUnpaid,
  kashierSessionAbandonPath,
  kashierSessionVerificationPath,
  type KashierWebhookData,
  normalizeKashierAmountToCents,
  normalizeKashierSessionStatus,
  normalizeKashierStatus,
  readKashierSessionSnapshot,
  readKashierWebhookEvent,
  resolveKashierWebhookAmountUnit,
  KASHIER_WEBHOOK_AMOUNT_UNIT,
  verifyKashierSignature,
} from "./kashier.ts";

// Frozen vector copied from Kashier's official webhook guide
// (https://developers.kashier.io/docs/webhooks#step-4-verify-the-signature).
// The documented digest is
// 9610477b2255b2a8ef84fd89adfaa5f1305ff9c20324205851890f1ea03109f4
// for the illustrative Payment API Key "11111".
const signedData: KashierWebhookData = {
  amount: 1,
  channel: "online | e-commerce",
  currency: "EGP",
  kashierOrderId: "9ad06b17-755b-4e21-9774-aff3e2726ac9",
  merchantOrderId: "1653481557813",
  method: "card",
  orderReference: "TEST-ORD-38855",
  status: "SUCCESS",
  transactionId: "TX-249893963",
  transactionResponseCode: "00",
  signatureKeys: [
    "amount",
    "channel",
    "currency",
    "kashierOrderId",
    "merchantOrderId",
    "method",
    "orderReference",
    "status",
    "transactionId",
    "transactionResponseCode",
  ],
};

const signedPayload =
  "amount=1&channel=online%20%7C%20e-commerce&currency=EGP&kashierOrderId=9ad06b17-755b-4e21-9774-aff3e2726ac9&merchantOrderId=1653481557813&method=card&orderReference=TEST-ORD-38855&status=SUCCESS&transactionId=TX-249893963&transactionResponseCode=00";

const signedDigest =
  "9610477b2255b2a8ef84fd89adfaa5f1305ff9c20324205851890f1ea03109f4";

Deno.test("Kashier signature payload matches the documented canonical string", () => {
  assertEquals(buildKashierSignaturePayload(signedData), signedPayload);
});

Deno.test("Kashier signature payload sorts signatureKeys alphabetically", () => {
  const shuffled: KashierWebhookData = {
    ...signedData,
    signatureKeys: [
      "transactionResponseCode",
      "amount",
      "transactionId",
      "status",
      "channel",
      "orderReference",
      "currency",
      "method",
      "kashierOrderId",
      "merchantOrderId",
    ],
  };

  assertEquals(buildKashierSignaturePayload(shuffled), signedPayload);
});

Deno.test("Kashier signature payload uses the value from data, not the key", () => {
  const tampered: KashierWebhookData = {
    ...signedData,
    status: "FAILURE",
  };

  assertFalse(
    buildKashierSignaturePayload(tampered).includes("status=SUCCESS"),
  );
  assertEquals(
    buildKashierSignaturePayload(tampered).includes("status=FAILURE"),
    true,
  );
});

Deno.test("Kashier signature rejects a malformed signatureKeys array", () => {
  assertThrows(() => buildKashierSignaturePayload({}));
  assertThrows(() =>
    buildKashierSignaturePayload({ signatureKeys: "amount" as never })
  );
  assertThrows(() => buildKashierSignaturePayload({ signatureKeys: [] }));
  assertThrows(() =>
    buildKashierSignaturePayload({ signatureKeys: [""] })
  );
  assertThrows(() =>
    buildKashierSignaturePayload({ signatureKeys: ["amount", 1 as never] })
  );
  assertThrows(() =>
    buildKashierSignaturePayload({
      signatureKeys: ["amount", "amount"],
      amount: 1,
    })
  );
});

Deno.test("Kashier signature rejects a missing signed field", () => {
  assertThrows(() =>
    buildKashierSignaturePayload({
      amount: 1,
      signatureKeys: ["amount", "status"],
    })
  );
});

Deno.test("Kashier signature rejects non-scalar signed values", () => {
  assertThrows(() =>
    buildKashierSignaturePayload({
      amount: null,
      signatureKeys: ["amount"],
    })
  );
  assertThrows(() =>
    buildKashierSignaturePayload({
      amount: { value: 1 },
      signatureKeys: ["amount"],
    })
  );
});

Deno.test("Kashier HMAC-SHA256 reproduces the frozen official digest", async () => {
  assertEquals(
    await computeKashierSignature(signedPayload, "11111"),
    signedDigest,
  );
});

Deno.test("Kashier signature verification accepts the frozen vector", async () => {
  assertEquals(
    await verifyKashierSignature(signedData, signedDigest, "11111"),
    true,
  );

  // Hex comparison is case-insensitive per the official guide.
  assertEquals(
    await verifyKashierSignature(
      signedData,
      signedDigest.toUpperCase(),
      "11111",
    ),
    true,
  );
});

Deno.test("Kashier signature verification rejects tampering and an empty header", async () => {
  assertEquals(
    await verifyKashierSignature(
      { ...signedData, status: "FAILURE" },
      signedDigest,
      "11111",
    ),
    false,
  );

  assertEquals(await verifyKashierSignature(signedData, "", "11111"), false);
  assertEquals(
    await verifyKashierSignature(signedData, "   ", "11111"),
    false,
  );
});

Deno.test("Kashier signature verification is keyed by the Payment API Key", async () => {
  assertEquals(
    await verifyKashierSignature(signedData, signedDigest, "22222"),
    false,
  );
});

Deno.test("Kashier webhook parser accepts an Event object", () => {
  const parsed = readKashierWebhookEvent({
    event: "pay",
    data: signedData,
  });

  assertEquals(parsed.event, "pay");
  assertEquals(parsed.data.transactionId, "TX-249893963");
  assertEquals(parsed.data.signatureKeys, signedData.signatureKeys);
});

Deno.test("Kashier webhook parser rejects malformed bodies", () => {
  assertThrows(() => readKashierWebhookEvent(null));
  assertThrows(() => readKashierWebhookEvent([]));
  assertThrows(() => readKashierWebhookEvent("{}"));
  assertThrows(() => readKashierWebhookEvent({ event: "pay" }));
  assertThrows(() =>
    readKashierWebhookEvent({ event: "pay", data: null })
  );
  assertThrows(() =>
    readKashierWebhookEvent({ event: "pay", data: [] })
  );
});

Deno.test("Kashier status normalization only accepts the documented outcomes", () => {
  assertEquals(normalizeKashierStatus("SUCCESS"), "SUCCESS");
  assertEquals(normalizeKashierStatus("failure"), "FAILURE");
  assertEquals(normalizeKashierStatus(" Pending "), "PENDING");
  assertEquals(normalizeKashierStatus("APPROVED"), null);
  assertEquals(normalizeKashierStatus(""), null);
  assertEquals(normalizeKashierStatus(null), null);
  assertEquals(normalizeKashierStatus(1), null);
});

Deno.test("Kashier amount formatting never loses cents", () => {
  assertEquals(formatKashierAmount(14000), "140.00");
  assertEquals(formatKashierAmount(100), "1.00");
  assertEquals(formatKashierAmount(1), "0.01");
  assertEquals(formatKashierAmount(123456789), "1234567.89");

  assertThrows(() => formatKashierAmount(0));
  assertThrows(() => formatKashierAmount(-100));
  assertThrows(() => formatKashierAmount(1.5));
  assertThrows(() => formatKashierAmount(Number.NaN));
  assertThrows(() => formatKashierAmount(Number.MAX_SAFE_INTEGER + 2));
});

Deno.test("Kashier amount conversion fails closed without a verified unit", () => {
  assertEquals(normalizeKashierAmountToCents("11334", null), null);
  assertEquals(normalizeKashierAmountToCents("100.00", null), null);
  assertEquals(normalizeKashierAmountToCents(11334, null), null);
});

Deno.test("Kashier amount conversion handles minor units only when verified", () => {
  assertEquals(normalizeKashierAmountToCents("11334", "minor"), 11334);
  assertEquals(normalizeKashierAmountToCents(11334, "minor"), 11334);
  assertEquals(normalizeKashierAmountToCents("0", "minor"), null);
  assertEquals(normalizeKashierAmountToCents("1.5", "minor"), null);
  assertEquals(normalizeKashierAmountToCents("-1", "minor"), null);
  assertEquals(normalizeKashierAmountToCents("", "minor"), null);
  assertEquals(normalizeKashierAmountToCents(null, "minor"), null);
});

Deno.test("Kashier amount conversion handles major units only when verified", () => {
  assertEquals(normalizeKashierAmountToCents("100.00", "major"), 10000);
  assertEquals(normalizeKashierAmountToCents("100", "major"), 10000);
  assertEquals(normalizeKashierAmountToCents("100.5", "major"), 10050);
  assertEquals(normalizeKashierAmountToCents(100, "major"), 10000);
  assertEquals(normalizeKashierAmountToCents("0.00", "major"), null);
  assertEquals(normalizeKashierAmountToCents("100.555", "major"), null);
  assertEquals(normalizeKashierAmountToCents("1,00", "major"), null);
  assertEquals(normalizeKashierAmountToCents("abc", "major"), null);
});

Deno.test("Kashier session URL must be an https URL", () => {
  assertEquals(
    assertKashierSessionUrl(
      "https://test-api.kashier.io/payment/session/abc",
    ),
    "https://test-api.kashier.io/payment/session/abc",
  );
  assertEquals(
    assertKashierSessionUrl(
      "https://checkout.kashier.io/pay?token=xyz",
    ),
    "https://checkout.kashier.io/pay?token=xyz",
  );
  assertEquals(
    assertKashierSessionUrl(
      "https://test-checkout.kashier.io/pay?token=xyz",
    ),
    "https://test-checkout.kashier.io/pay?token=xyz",
  );

  assertThrows(() =>
    assertKashierSessionUrl("http://test-api.kashier.io/payment/session/abc")
  );
  assertThrows(() => assertKashierSessionUrl(""));
  assertThrows(() => assertKashierSessionUrl(null));
  assertThrows(() => assertKashierSessionUrl("not a url"));
  assertThrows(() => assertKashierSessionUrl("javascript:alert(1)"));
  assertThrows(() =>
    assertKashierSessionUrl("https://user:pass@checkout.kashier.io/pay")
  );
  assertThrows(() =>
    assertKashierSessionUrl("https://checkout.kashier.io:8080/pay")
  );
  assertThrows(() =>
    assertKashierSessionUrl("https://192.168.1.1/pay")
  );
  assertThrows(() =>
    assertKashierSessionUrl("https://checkout.kashier.io.attacker.com/pay")
  );
  assertThrows(() =>
    assertKashierSessionUrl("https://evil-kashier.io/pay")
  );
});

Deno.test("normalizeKashierSessionStatus recognizes documented statuses", () => {
  assertEquals(normalizeKashierSessionStatus("PAID"), "PAID");
  assertEquals(normalizeKashierSessionStatus("expired"), "EXPIRED");
  assertEquals(normalizeKashierSessionStatus("abandoned"), "ABANDONED");
  assertEquals(normalizeKashierSessionStatus("FAILED"), "FAILED");
  assertEquals(normalizeKashierSessionStatus("REJECTED"), "REJECTED");
  assertEquals(normalizeKashierSessionStatus("pending"), "PENDING");
  assertEquals(normalizeKashierSessionStatus("CREATED"), "CREATED");
  assertEquals(normalizeKashierSessionStatus("UNKNOWN_STATUS"), null);
  assertEquals(normalizeKashierSessionStatus(""), null);
  assertEquals(normalizeKashierSessionStatus(null), null);
});

Deno.test("isKashierSessionTerminalUnpaid accurately identifies terminal unpaid states", () => {
  assertEquals(isKashierSessionTerminalUnpaid("FAILED"), true);
  assertEquals(isKashierSessionTerminalUnpaid("EXPIRED"), true);
  assertEquals(isKashierSessionTerminalUnpaid("ABANDONED"), true);
  assertEquals(isKashierSessionTerminalUnpaid("REJECTED"), true);
  assertEquals(isKashierSessionTerminalUnpaid("failed"), true);
  assertEquals(isKashierSessionTerminalUnpaid("PAID"), false);
  assertEquals(isKashierSessionTerminalUnpaid("PENDING"), false);
  assertEquals(isKashierSessionTerminalUnpaid("CREATED"), false);
  assertEquals(isKashierSessionTerminalUnpaid(null), false);
});

Deno.test("isKashierSessionMoneyMoved accurately identifies money moved states", () => {
  assertEquals(isKashierSessionMoneyMoved("PAID"), true);
  assertEquals(isKashierSessionMoneyMoved("paid"), true);
  assertEquals(isKashierSessionMoneyMoved("AUTHORIZED"), true);
  assertEquals(isKashierSessionMoneyMoved("REFUNDED"), true);
  assertEquals(isKashierSessionMoneyMoved("PARTIALLY_REFUNDED"), true);
  assertEquals(isKashierSessionMoneyMoved("REFUND_PENDING"), true);
  assertEquals(isKashierSessionMoneyMoved("VOIDED"), true);
  assertEquals(isKashierSessionMoneyMoved("REVERSED"), true);
  assertEquals(isKashierSessionMoneyMoved("FAILED"), false);
  assertEquals(isKashierSessionMoneyMoved("EXPIRED"), false);
  assertEquals(isKashierSessionMoneyMoved("PENDING"), false);
  assertEquals(isKashierSessionMoneyMoved("CREATED"), false);
  assertEquals(isKashierSessionMoneyMoved(null), false);
});

Deno.test("readKashierSessionSnapshot reads direct and data-wrapped responses", () => {
  const direct = {
    status: "paid",
    merchantOrderId: "ord-123",
    amount: "100.00",
    currency: "EGP",
  };
  const snapshot1 = readKashierSessionSnapshot(direct);
  assertEquals(snapshot1.status, "PAID");
  assertEquals(snapshot1.merchantOrderId, "ord-123");
  assertEquals(snapshot1.amount, "100.00");
  assertEquals(snapshot1.currency, "EGP");

  const wrapped = {
    data: {
      status: "expired",
      merchantOrderId: "ord-456",
      amount: "250.50",
      currency: "EGP",
    },
  };
  const snapshot2 = readKashierSessionSnapshot(wrapped);
  assertEquals(snapshot2.status, "EXPIRED");
  assertEquals(snapshot2.merchantOrderId, "ord-456");
  assertEquals(snapshot2.amount, "250.50");
  assertEquals(snapshot2.currency, "EGP");

  assertThrows(() => readKashierSessionSnapshot(null));
  assertThrows(() => readKashierSessionSnapshot([]));
  assertThrows(() => readKashierSessionSnapshot({}));
});

Deno.test("kashierSessionVerificationPath and kashierSessionAbandonPath construct safe paths", () => {
  assertEquals(
    kashierSessionVerificationPath("sess_123"),
    "v3/payment/sessions/sess_123/payment",
  );
  assertEquals(
    kashierSessionVerificationPath("sess/special@1"),
    "v3/payment/sessions/sess%2Fspecial%401/payment",
  );
  assertThrows(() => kashierSessionVerificationPath(""));
  assertThrows(() => kashierSessionVerificationPath("   "));

  assertEquals(
    kashierSessionAbandonPath("sess_123"),
    "v3/payment/sessions/sess_123",
  );
  assertEquals(
    kashierSessionAbandonPath("sess/special@1"),
    "v3/payment/sessions/sess%2Fspecial%401",
  );
  assertThrows(() => kashierSessionAbandonPath(""));
  assertThrows(() => kashierSessionAbandonPath("   "));
});

Deno.test("resolveKashierWebhookAmountUnit fails closed for missing and invalid values", () => {
  const orig = Deno.env.get("KASHIER_WEBHOOK_AMOUNT_UNIT");
  try {
    // Missing env var must return null (fail-closed)
    Deno.env.delete("KASHIER_WEBHOOK_AMOUNT_UNIT");
    assertEquals(resolveKashierWebhookAmountUnit(), null);

    // Invalid env var must return null (fail-closed, never guess)
    Deno.env.set("KASHIER_WEBHOOK_AMOUNT_UNIT", "invalid_value");
    assertEquals(resolveKashierWebhookAmountUnit(), null);

    Deno.env.set("KASHIER_WEBHOOK_AMOUNT_UNIT", "cents");
    assertEquals(resolveKashierWebhookAmountUnit(), null);

    Deno.env.set("KASHIER_WEBHOOK_AMOUNT_UNIT", "");
    assertEquals(resolveKashierWebhookAmountUnit(), null);

    // Explicit valid configurations
    Deno.env.set("KASHIER_WEBHOOK_AMOUNT_UNIT", "major");
    assertEquals(resolveKashierWebhookAmountUnit(), "major");

    Deno.env.set("KASHIER_WEBHOOK_AMOUNT_UNIT", "minor");
    assertEquals(resolveKashierWebhookAmountUnit(), "minor");
  } finally {
    if (orig !== undefined) {
      Deno.env.set("KASHIER_WEBHOOK_AMOUNT_UNIT", orig);
    } else {
      Deno.env.delete("KASHIER_WEBHOOK_AMOUNT_UNIT");
    }
  }
});

Deno.test("normalizeKashierAmountToCents normalizes real sandbox wallet amounts to cents", () => {
  // Real transaction: data.amount: 640 for 640.00 EGP order -> 64000 cents
  assertEquals(normalizeKashierAmountToCents("640", "major"), 64000);
  assertEquals(normalizeKashierAmountToCents(640, "major"), 64000);
  assertEquals(normalizeKashierAmountToCents("640.00", "major"), 64000);
  assertEquals(normalizeKashierAmountToCents("640.50", "major"), 64050);

  // Missing or invalid amount returns null (fail-closed)
  assertEquals(normalizeKashierAmountToCents(null, "major"), null);
  assertEquals(normalizeKashierAmountToCents("", "major"), null);
  assertEquals(normalizeKashierAmountToCents("0", "major"), null);
  assertEquals(normalizeKashierAmountToCents("-640", "major"), null);
  assertEquals(normalizeKashierAmountToCents("abc", "major"), null);
});
