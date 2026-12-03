import { assertEquals, assertFalse } from "jsr:@std/assert@1";

// Ensure environment variables are set before importing index.ts
Deno.env.set("DENO_TESTING", "1");
Deno.env.set("KASHIER_SECRET_KEY", "mock_sk");
Deno.env.set("KASHIER_PAYMENT_API_KEY", "mock_pk");
Deno.env.set("KASHIER_MERCHANT_ID", "mock_mid");
Deno.env.set("KASHIER_REDIRECT_URL", "https://example.com/redirect");

const { verifyOrAbandonKashierSession } = await import("./index.ts");

interface MockCall {
  method: string;
  url: string;
}

function createHarness() {
  const httpCalls: MockCall[] = [];
  const rpcCalls: Array<{ providerStatus: string; source: string }> = [];

  let getResponses: Array<{ status: number; body: unknown }> = [];
  let patchResponses: Array<{ status: number; body: unknown }> = [];
  let rpcResponses: Array<Record<string, unknown> | null | Error> = [];

  const fetchJson = async (url: string, init: RequestInit) => {
    httpCalls.push({ method: init.method ?? "GET", url });
    if (init.method === "PATCH") {
      const resp = patchResponses.shift() ?? { status: 200, body: {} };
      return resp;
    }
    const resp = getResponses.shift() ?? {
      status: 200,
      body: { status: "OPENED", _id: "sess_1" },
    };
    return resp;
  };

  const recordSession = async (
    _admin: any,
    _attemptId: string,
    providerStatus: string,
    source: string,
    _snapshot?: any,
  ) => {
    rpcCalls.push({ providerStatus, source });
    const resp = rpcResponses.shift();
    if (resp instanceof Error) {
      throw resp;
    }
    return resp ?? null;
  };

  const run = (overrides?: {
    getResponses?: Array<{ status: number; body: unknown }>;
    patchResponses?: Array<{ status: number; body: unknown }>;
    rpcResponses?: Array<Record<string, unknown> | null | Error>;
  }) => {
    getResponses = overrides?.getResponses ?? [
      { status: 200, body: { status: "OPENED", _id: "sess_1" } },
      { status: 200, body: { status: "ABANDONED", _id: "sess_1" } },
    ];
    patchResponses = overrides?.patchResponses ?? [{ status: 200, body: {} }];
    rpcResponses = overrides?.rpcResponses ?? [];

    return verifyOrAbandonKashierSession(
      {} as any,
      "att_1",
      "sess_1",
      "mock_sk",
      "https://test-api.kashier.io",
      { fetchJson, recordSession },
    );
  };

  return { httpCalls, rpcCalls, run };
}

Deno.test("1. still_open -> PATCH is allowed, followed by second GET", async () => {
  const harness = createHarness();
  const result = await harness.run({
    rpcResponses: [
      { outcome: "still_open", released: false },
      { outcome: "released_terminal_unpaid", released: true },
    ],
  });

  assertEquals(harness.httpCalls.map((c) => c.method), ["GET", "PATCH", "GET"]);
  assertEquals(result.released, true);
  assertEquals(result.outcome, "released_terminal_unpaid");
});

Deno.test("2. already_terminal -> no PATCH", async () => {
  const harness = createHarness();
  const result = await harness.run({
    rpcResponses: [
      { outcome: "already_terminal", released: false },
    ],
  });

  assertEquals(harness.httpCalls.map((c) => c.method), ["GET"]);
  assertFalse(result.released);
  assertEquals(result.outcome, "already_terminal");
});

Deno.test("3. provider_money_moved -> no PATCH", async () => {
  const harness = createHarness();
  const result = await harness.run({
    rpcResponses: [
      { outcome: "provider_money_moved", released: false },
    ],
  });

  assertEquals(harness.httpCalls.map((c) => c.method), ["GET"]);
  assertFalse(result.released);
  assertEquals(result.outcome, "provider_money_moved");
});

Deno.test("4. unknown_preserved -> no PATCH", async () => {
  const harness = createHarness();
  const result = await harness.run({
    rpcResponses: [
      { outcome: "unknown_preserved", released: false },
    ],
  });

  assertEquals(harness.httpCalls.map((c) => c.method), ["GET"]);
  assertFalse(result.released);
  assertEquals(result.outcome, "unknown_preserved");
});

Deno.test("5. RPC returns null -> no PATCH", async () => {
  const harness = createHarness();
  const result = await harness.run({
    rpcResponses: [null],
  });

  assertEquals(harness.httpCalls.map((c) => c.method), ["GET"]);
  assertFalse(result.released);
  assertEquals(result.outcome, "abandon_blocked");
});

Deno.test("6. RPC throws/fails -> no PATCH", async () => {
  const harness = createHarness();
  const result = await harness.run({
    rpcResponses: [new Error("RPC failed")],
  });

  assertEquals(harness.httpCalls.map((c) => c.method), ["GET"]);
  assertFalse(result.released);
  assertEquals(result.outcome, "abandon_blocked");
});

Deno.test("7. Unexpected or missing outcome -> no PATCH", async () => {
  const harness1 = createHarness();
  const res1 = await harness1.run({
    rpcResponses: [{ outcome: "unrecognized_state", released: false }],
  });
  assertEquals(harness1.httpCalls.map((c) => c.method), ["GET"]);
  assertFalse(res1.released);
  assertEquals(res1.outcome, "unrecognized_state");

  const harness2 = createHarness();
  const res2 = await harness2.run({
    rpcResponses: [{ released: false }],
  });
  assertEquals(harness2.httpCalls.map((c) => c.method), ["GET"]);
  assertFalse(res2.released);
  assertEquals(res2.outcome, "abandon_blocked");
});

Deno.test("8. Post-abandon verification reports PAID -> attempt is not released", async () => {
  const harness = createHarness();
  const result = await harness.run({
    getResponses: [
      { status: 200, body: { status: "OPENED", _id: "sess_1" } },
      { status: 200, body: { status: "PAID", _id: "sess_1" } },
    ],
    rpcResponses: [
      { outcome: "still_open", released: false },
      { outcome: "provider_money_moved", released: false },
    ],
  });

  assertEquals(harness.httpCalls.map((c) => c.method), ["GET", "PATCH", "GET"]);
  assertFalse(result.released);
  assertEquals(result.outcome, "provider_money_moved");
});

Deno.test("9. Post-abandon verification reports ABANDONED and DB confirms release -> released is true", async () => {
  const harness = createHarness();
  const result = await harness.run({
    getResponses: [
      { status: 200, body: { status: "OPENED", _id: "sess_1" } },
      { status: 200, body: { status: "ABANDONED", _id: "sess_1" } },
    ],
    rpcResponses: [
      { outcome: "still_open", released: false },
      { outcome: "released_terminal_unpaid", released: true },
    ],
  });

  assertEquals(harness.httpCalls.map((c) => c.method), ["GET", "PATCH", "GET"]);
  assertEquals(result.released, true);
  assertEquals(result.outcome, "released_terminal_unpaid");
});

Deno.test("10. Post-abandon verification fails -> attempt is not released", async () => {
  const harness = createHarness();
  const result = await harness.run({
    getResponses: [
      { status: 200, body: { status: "OPENED", _id: "sess_1" } },
      { status: 500, body: null },
    ],
    rpcResponses: [
      { outcome: "still_open", released: false },
      { outcome: "quarantined", released: false },
    ],
  });

  assertEquals(harness.httpCalls.map((c) => c.method), ["GET", "PATCH", "GET"]);
  assertFalse(result.released);
  assertEquals(result.outcome, "abandon_verify_ambiguous");
});
