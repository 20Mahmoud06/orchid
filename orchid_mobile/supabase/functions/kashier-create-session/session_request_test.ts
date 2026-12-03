import { assertEquals, assertFalse, assertThrows } from "jsr:@std/assert@1";

import {
  buildKashierReturnUrl,
  buildKashierSessionPayload,
  classifyKashierRejection,
  KASHIER_RETURN_ROUTE,
  KashierRequestError,
  parseKashierError,
  pickDiagnosticHeaders,
  redactKashierText,
  summarizeKashierRequest,
  type KashierSessionRequestInput,
} from "./session_request.ts";

const ORDER_ID = "6f1a2b3c-4d5e-4f60-8a9b-0c1d2e3f4a5b";
const ATTEMPT_ID = "11111111-2222-4333-8444-555555555555";

// Exact production value for KASHIER_REDIRECT_URL: the bare web origin. The
// return URL is built from it, so the secret itself stays query-free.
const ROOT_REDIRECT = "https://orchid-web-beta.vercel.app/";

function input(
  overrides: Partial<KashierSessionRequestInput> = {},
): KashierSessionRequestInput {
  return {
    amountCents: 64000,
    currency: "EGP",
    orderReference: ATTEMPT_ID,
    merchantId: "MID-1234-5678",
    merchantRedirect: ROOT_REDIRECT,
    description: `Orchid order ORD-1001`,
    customerEmail: "customer@example.com",
    customerReference: ORDER_ID,
    orderId: ORDER_ID,
    attemptId: ATTEMPT_ID,
    serverWebhook: "https://project.supabase.co/functions/v1/kashier-webhook",
    now: Date.parse("2026-11-29T11:40:00.000Z"),
    ...overrides,
  };
}

Deno.test("1. payload uses the documented Kashier session fields", () => {
  const payload = buildKashierSessionPayload(input());

  assertEquals(
    Object.keys(payload).sort(),
    [
      "allowedMethods",
      "amount",
      "currency",
      "customer",
      "defaultMethod",
      "description",
      "display",
      "expireAt",
      "maxFailureAttempts",
      "merchantId",
      "merchantRedirect",
      "metaData",
      "order",
      "paymentType",
      "serverWebhook",
      "type",
    ],
  );

  assertEquals(payload.amount, "640.00");
  assertEquals(payload.currency, "EGP");
  assertEquals(payload.maxFailureAttempts, 3);
  assertEquals(payload.type, "one-time");
  assertEquals(payload.display, "en");
  assertEquals(payload.allowedMethods, "wallet");
  assertEquals(payload.defaultMethod, "wallet");
  assertEquals(payload.order, ATTEMPT_ID);
  assertEquals(payload.expireAt, "2026-11-29T12:35:00.000Z");
  assertEquals(
    (payload.customer as Record<string, unknown>).email,
    "customer@example.com",
  );
  assertEquals(
    (payload.metaData as Record<string, unknown>).attempt_id,
    ATTEMPT_ID,
  );
  assertEquals(
    Object.keys(payload).some((key) =>
      /authorization|api-key|secret|token/i.test(key)
    ),
    false,
    "no credential field may be placed in the request body",
  );
});

Deno.test("2. merchantRedirect is sent raw with the order id as a query", () => {
  const merchantRedirect = buildKashierReturnUrl(ROOT_REDIRECT, ORDER_ID);
  const payload = buildKashierSessionPayload(input({ merchantRedirect }));
  const wire = String(payload.merchantRedirect);

  // No percent-encoding: Kashier answers `"merchantRedirect" must be a valid
  // URL` for the encoded form. No `#` either: the fragment form is rejected
  // the same way.
  assertEquals(
    wire,
    `https://orchid-web-beta.vercel.app/?order_id=${ORDER_ID}`,
  );
  assertFalse(wire.includes("%"));
  assertFalse(wire.includes("#"));

  const redirect = new URL(wire);
  assertEquals(redirect.protocol, "https:");
  assertEquals(redirect.hostname, "orchid-web-beta.vercel.app");
  assertEquals(redirect.pathname, "/");
  assertEquals(redirect.searchParams.get("order_id"), ORDER_ID);
  assertEquals(redirect.searchParams.getAll("order_id").length, 1);
  assertEquals(redirect.hash, "");
});

Deno.test("3. description is capped below Kashier's 120 character limit", () => {
  const payload = buildKashierSessionPayload(
    input({ description: "x".repeat(400) }),
  );
  const description = String(payload.description);

  assertEquals(description.length, 110);
  assertFalse(description.length >= 120);
});

Deno.test("4. amount is a major-unit decimal string, never minor units", () => {
  assertEquals(buildKashierSessionPayload(input()).amount, "640.00");
  assertEquals(
    buildKashierSessionPayload(input({ amountCents: 1 })).amount,
    "0.01",
  );
  assertEquals(
    buildKashierSessionPayload(input({ amountCents: 123456789 })).amount,
    "1234567.89",
  );
});

Deno.test("5. invalid fields are named instead of becoming an opaque 400", () => {
  const cases: Array<[Partial<KashierSessionRequestInput>, string]> = [
    [{ currency: "SAR" }, "currency"],
    [{ currency: "" }, "currency"],
    [{ amountCents: 0 }, "amount"],
    [{ amountCents: -5 }, "amount"],
    [{ amountCents: 10.5 }, "amount"],
    [{ orderReference: "  " }, "order"],
    [{ merchantId: "" }, "merchantId"],
    [{ merchantRedirect: "http://shop.example.com/pay" }, "merchantRedirect"],
    [{ merchantRedirect: "not a url" }, "merchantRedirect"],
    [{ serverWebhook: "ftp://shop.example.com/hook" }, "serverWebhook"],
    [{ customerEmail: "not-an-email" }, "customer.email"],
    [{ customerReference: "" }, "customer.reference"],
    [{ description: "" }, "description"],
  ];

  for (const [overrides, field] of cases) {
    const error = assertThrows(
      () => buildKashierSessionPayload(input(overrides)),
      KashierRequestError,
    );
    assertEquals(error.field, field, `expected field ${field}`);
  }
});

Deno.test("6. currency is normalised before it reaches Kashier", () => {
  assertEquals(
    buildKashierSessionPayload(input({ currency: " egp " })).currency,
    "EGP",
  );
});

Deno.test("7. schema-validation 400 names the offending property", () => {
  const diagnostics = parseKashierError(
    JSON.stringify({
      more_info: [{
        keyword: "required",
        dataPath: ".body",
        message: "should have required property 'amount'",
      }],
    }),
  );

  assertEquals(diagnostics.shape, "schema_validation");
  assertEquals(diagnostics.messages, [
    "required .body should have required property 'amount'",
  ]);
  assertEquals(diagnostics.keys, ["more_info"]);
});

Deno.test("8. field-validation 400 body is captured", () => {
  const diagnostics = parseKashierError(
    JSON.stringify({ message: "merchant ID is required" }),
  );

  assertEquals(diagnostics.shape, "field_validation");
  assertEquals(diagnostics.messages, ["merchant ID is required"]);
});

Deno.test("9. standard error envelope exposes cause and English message", () => {
  const diagnostics = parseKashierError(
    JSON.stringify({
      error: { cause: "The request object is invalid" },
      messages: { en: "Invalid merchant ID", ar: "Invalid merchant ID" },
      status: "FAILURE",
    }),
  );

  assertEquals(diagnostics.shape, "standard_envelope");
  assertEquals(diagnostics.messages, [
    "The request object is invalid",
    "Invalid merchant ID",
  ]);
});

Deno.test("10. duplicate-key 409 keeps its machine code", () => {
  const diagnostics = parseKashierError(
    JSON.stringify({
      status: 409,
      message: "Order reference already exists",
      code: "DUPLICATE_KEY_ERROR",
    }),
  );

  assertEquals(diagnostics.shape, "duplicate_key");
  assertEquals(diagnostics.code, "DUPLICATE_KEY_ERROR");
});

Deno.test("11. empty and non-JSON bodies never throw and never leak", () => {
  assertEquals(parseKashierError("").shape, "empty");
  assertEquals(parseKashierError("   ").shape, "empty");

  const html = parseKashierError(
    "<html>Blocked 1234567890123456 for customer@example.com</html>",
  );
  assertEquals(html.shape, "non_json");
  assertEquals(html.messages, []);
  assertEquals(html.rawSnippet, "<html>Blocked <number> for <email></html>");
});

Deno.test("12. diagnostics redact secrets, emails, ids and long numbers", () => {
  const secret = "sk_live_abcdef123456";
  const text = redactKashierText(
    `key=${secret} email=customer@example.com id=${ORDER_ID} phone=+201234567890 card=4111111111111111`,
    [secret],
  );

  assertFalse(text.includes(secret));
  assertFalse(text.includes("customer@example.com"));
  assertFalse(text.includes(ORDER_ID));
  assertFalse(text.includes("4111111111111111"));
  assertEquals(text.includes("<redacted>"), true);
  assertEquals(text.includes("<email>"), true);
  assertEquals(text.includes("<id>"), true);
  assertEquals(text.includes("<number>"), true);
});

Deno.test("13. request summary identifies fields without exposing data", () => {
  const payload = buildKashierSessionPayload(input());
  const summary = summarizeKashierRequest(payload);
  const serialized = JSON.stringify(summary);

  assertEquals(summary.amount, "640.00");
  assertEquals(summary.currency, "EGP");
  assertEquals(summary.allowedMethods, "wallet");
  assertEquals(summary.defaultMethod, "wallet");
  assertEquals(summary.descriptionLength, "Orchid order ORD-1001".length);
  assertEquals(summary.merchantRedirect, {
    encoded: false,
    host: "orchid-web-beta.vercel.app",
    path: "/",
    hasQuery: false,
    hasFragment: false,
    hashPath: "",
    hashHasOrderId: false,
  });
  assertEquals(summary.merchantId, "MID-***");
  assertEquals(summary.order, "11111111***");
  assertEquals(summary.metaDataKeys, ["attempt_id", "order_id"]);

  assertFalse(serialized.includes("customer@example.com"));
  assertFalse(serialized.includes(ATTEMPT_ID));
  assertFalse(serialized.includes("MID-1234-5678"));
  assertFalse(serialized.includes(ORDER_ID));
});

Deno.test("14. only non-sensitive response headers are logged", () => {
  const headers = new Headers({
    "content-type": "application/json",
    "x-request-id": "req_123",
    "set-cookie": "session=abc",
    authorization: "secret",
    "x-kashier-signature": "sig",
  });

  assertEquals(pickDiagnosticHeaders(headers), {
    "content-type": "application/json",
    "x-request-id": "req_123",
  });
});

Deno.test("16. return URL carries the order id as a query on the web origin", () => {
  const url = buildKashierReturnUrl(
    "https://orchid-web-beta.vercel.app/",
    ORDER_ID,
  );

  assertEquals(
    url,
    `https://orchid-web-beta.vercel.app/?order_id=${ORDER_ID}`,
  );
  assertFalse(url.includes("#"));
  assertFalse(url.includes("%"));

  const parsed = new URL(url);
  assertEquals(parsed.origin, "https://orchid-web-beta.vercel.app");
  assertEquals(parsed.pathname, "/");
  assertEquals(parsed.searchParams.get("order_id"), ORDER_ID);

  // The customer still lands on the in-app result screen; the gate resolves
  // this same route name from the query above.
  assertEquals(KASHIER_RETURN_ROUTE, "/payment-result");
});

Deno.test("17. return URL drops any fragment and replaces a stale order id", () => {
  const url = buildKashierReturnUrl(
    "https://orchid-web-beta.vercel.app/?source=kashier&order_id=stale#/payment-result?order_id=stale",
    ORDER_ID,
  );
  const parsed = new URL(url);

  assertEquals(parsed.hash, "");
  assertFalse(url.includes("#"));
  assertEquals(parsed.searchParams.get("source"), "kashier");
  assertEquals(parsed.searchParams.getAll("order_id"), [ORDER_ID]);
});

Deno.test("18. payload carries the built return URL and no fragment", () => {
  const merchantRedirect = buildKashierReturnUrl(
    "https://orchid-web-beta.vercel.app/",
    ORDER_ID,
  );
  const payload = buildKashierSessionPayload(
    input({ merchantRedirect }),
  );

  assertEquals(payload.merchantRedirect, merchantRedirect);
  assertEquals(
    summarizeKashierRequest(payload).merchantRedirect,
    {
      encoded: false,
      host: "orchid-web-beta.vercel.app",
      path: "/",
      hasQuery: true,
      hasFragment: false,
      hashPath: "",
      hashHasOrderId: false,
    },
  );
});

Deno.test("19. an unusable redirect configuration names the field", () => {
  const insecure = assertThrows(
    () => buildKashierReturnUrl("http://orchid-web-beta.vercel.app/", ORDER_ID),
    KashierRequestError,
  );
  assertEquals(insecure.field, "KASHIER_REDIRECT_URL");

  const missingId = assertThrows(
    () => buildKashierReturnUrl("https://orchid-web-beta.vercel.app/", "  "),
    KashierRequestError,
  );
  assertEquals(missingId.field, "order_id");

  const unsafeId = assertThrows(
    () =>
      buildKashierReturnUrl(
        "https://orchid-web-beta.vercel.app/",
        "abc/../def?x=1#y",
      ),
    KashierRequestError,
  );
  assertEquals(unsafeId.field, "order_id");
});

Deno.test("20. only a clean 4xx is treated as a definite rejection", () => {
  for (const status of [400, 401, 403, 404, 422]) {
    assertEquals(classifyKashierRejection(status), "definitely_rejected");
  }
  for (const status of [408, 409, 425, 429, 500, 502, 503]) {
    assertEquals(classifyKashierRejection(status), "uncertain");
  }
});
