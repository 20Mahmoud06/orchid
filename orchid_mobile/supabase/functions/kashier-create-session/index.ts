import { createClient, type SupabaseClient } from "jsr:@supabase/supabase-js@2";

// deno-lint-ignore no-explicit-any
type SupabaseAdmin = SupabaseClient<any, any, any>;

import {
  asInt,
  asString,
  assertHttpsUrl,
  assertKashierSessionUrl,
  corsHeaders,
  corsJson,
  isKashierSessionTerminalUnpaid,
  isUuid,
  kashierBaseUrl,
  kashierSessionAbandonPath,
  kashierSessionVerificationPath,
  optionalEnv,
  readKashierSessionSnapshot,
  requireEnv,
} from "../_shared/kashier.ts";

import {
  buildKashierReturnUrl,
  buildKashierSessionPayload,
  classifyKashierRejection,
  KashierRequestError,
  parseKashierError,
  pickDiagnosticHeaders,
  summarizeKashierRequest,
} from "./session_request.ts";

// Creates a Kashier payment session for the signed-in customer's wallet order,
// then persists the session id / hosted URL on the server-side attempt.
//
// Deploy with the normal JWT check (do NOT use --no-verify-jwt):
//   supabase functions deploy kashier-create-session
//
// Required function secrets (TEST credentials while sandboxing):
//   KASHIER_SECRET_KEY, KASHIER_PAYMENT_API_KEY, KASHIER_MERCHANT_ID,
//   KASHIER_REDIRECT_URL
//
// Optional:
//   KASHIER_BASE_URL (defaults to https://test-api.kashier.io)
//   KASHIER_SERVER_WEBHOOK (defaults to this project's kashier-webhook URL)
//
// The client only receives the hosted session URL. Neither the secret key nor
// the Payment API Key ever leaves this function.

interface OrderRow {
  id: string;
  order_code: string | null;
  user_id: string;
  status: string;
  payment_method: string | null;
  payment_status: string | null;
}

interface SessionResponse {
  _id?: unknown;
  sessionUrl?: unknown;
  status?: unknown;
  expireAt?: unknown;
  expiresAt?: unknown;
}

function mapRpcError(message: string): { status: number; error: string } {
  if (message.includes("payment outcome is unknown")) {
    return {
      status: 409,
      error:
        "A previous payment for this order is still awaiting confirmation. Check this order in your history before trying again.",
    };
  }
  if (message.includes("another payment provider is in progress")) {
    return {
      status: 409,
      error: "Another payment for this order is already in progress.",
    };
  }
  if (message.includes("order is not a wallet order")) {
    return {
      status: 409,
      error: "This order is not set up for wallet payment.",
    };
  }
  if (
    message.includes("order total is inconsistent") ||
    message.includes("order pricing is inconsistent") ||
    message.includes("order item") ||
    message.includes("custom bouquet") ||
    message.includes("order has no items")
  ) {
    return {
      status: 409,
      error: "This order's price could not be verified. Please place the order again.",
    };
  }
  if (message.includes("order is already paid")) {
    return { status: 409, error: "This order has already been paid." };
  }
  if (
    message.includes("order is not payable") ||
    message.includes("order is no longer payable")
  ) {
    return {
      status: 409,
      error: "This order can no longer be paid online.",
    };
  }
  if (message.includes("does not belong")) {
    return { status: 403, error: "This order is not available." };
  }
  if (
    message.includes("order not found") || message.includes("missing order")
  ) {
    return { status: 404, error: "This order is not available." };
  }
  return {
    status: 500,
    error: "Could not start the payment. Please try again.",
  };
}

function blockedMessage(reason: string | null, provider: string | null): string {
  if (reason === "payment_disputed") {
    return "A previous payment for this order is disputed and requires reconciliation. Please contact support.";
  }
  if (reason === "payment_outcome_unknown") {
    return "A previous payment for this order is still awaiting confirmation. Check this order in your history before trying again.";
  }
  if (reason === "attempt_starting") {
    return "A payment is already being started. Please wait a moment.";
  }
  if (reason === "existing_attempt_in_progress") {
    return provider === "paymob"
      ? "A previous Paymob payment for this order is still in progress."
      : "Another payment for this order is already in progress.";
  }
  if (reason === "provider_session_verification_required") {
    return "The previous wallet checkout is still open. Finish or close it before starting a new one.";
  }
  return "Another payment for this order is already in progress.";
}

async function fetchKashierJson(
  url: string,
  init: RequestInit,
): Promise<{ status: number; body: unknown | null }> {
  const controller = new AbortController();
  const timeout = setTimeout(() => controller.abort(), 15_000);
  try {
    const response = await fetch(url, { ...init, signal: controller.signal });
    let body: unknown | null = null;
    try {
      body = await response.json();
    } catch (_) {
      body = null;
    }
    return { status: response.status, body };
  } finally {
    clearTimeout(timeout);
  }
}

async function recordProviderSession(
  admin: SupabaseAdmin,
  attemptId: string,
  providerStatus: string,
  source: string,
  snapshot?: {
    merchantOrderId: string | null;
    amount: string | null;
    currency: string | null;
  },
): Promise<Record<string, unknown> | null> {
  const { data, error } = await admin.rpc("record_kashier_session_status", {
    p_attempt_id: attemptId,
    p_provider_status: providerStatus,
    p_observed_at: new Date().toISOString(),
    p_expire_at: null,
    p_merchant_order_id: snapshot?.merchantOrderId ?? null,
    p_amount_raw: snapshot?.amount ?? null,
    p_currency: snapshot?.currency ?? null,
    p_source: source,
  });
  if (error) {
    console.error(
      "kashier-create-session: record_kashier_session_status failed",
      error.code,
    );
    return null;
  }
  return data !== null && typeof data === "object"
    ? data as Record<string, unknown>
    : null;
}

export interface VerifyOrAbandonKashierSessionDeps {
  fetchJson?: (
    url: string,
    init: RequestInit,
  ) => Promise<{ status: number; body: unknown | null }>;
  recordSession?: (
    admin: SupabaseAdmin,
    attemptId: string,
    providerStatus: string,
    source: string,
    snapshot?: {
      merchantOrderId: string | null;
      amount: string | null;
      currency: string | null;
    },
  ) => Promise<Record<string, unknown> | null>;
}

export async function verifyOrAbandonKashierSession(
  admin: SupabaseAdmin,
  attemptId: string,
  sessionId: string,
  secretKey: string,
  baseUrl: string,
  deps?: VerifyOrAbandonKashierSessionDeps,
): Promise<{ released: boolean; outcome: string }> {
  const fetchJson = deps?.fetchJson ?? fetchKashierJson;
  const recordSession = deps?.recordSession ?? recordProviderSession;
  const verifyUrl = new URL(
    kashierSessionVerificationPath(sessionId),
    `${baseUrl}/`,
  );

  let verified: { status: number; body: unknown | null };
  try {
    verified = await fetchJson(verifyUrl.toString(), {
      method: "GET",
      headers: {
        Authorization: secretKey,
        Accept: "application/json",
      },
    });
  } catch (error) {
    console.error(
      "kashier-create-session: session verify failed",
      error instanceof Error ? error.name : "unknown",
    );
    await recordSession(admin, attemptId, "UNREACHABLE", "verify");
    return { released: false, outcome: "verify_unreachable" };
  }

  if (verified.status === 404) {
    const recorded = await recordSession(
      admin,
      attemptId,
      "NOT_FOUND",
      "verify",
    );
    return {
      released: recorded?.released === true,
      outcome: asString(recorded?.outcome) ?? "not_found",
    };
  }

  if (verified.status < 200 || verified.status >= 300 || verified.body === null) {
    await recordSession(
      admin,
      attemptId,
      "AMBIGUOUS",
      `verify_http_${verified.status}`,
    );
    return { released: false, outcome: "verify_ambiguous" };
  }

  let snapshot: ReturnType<typeof readKashierSessionSnapshot>;
  try {
    snapshot = readKashierSessionSnapshot(verified.body);
  } catch (_) {
    await recordSession(admin, attemptId, "AMBIGUOUS", "verify_parse");
    return { released: false, outcome: "verify_ambiguous" };
  }

  let first: Record<string, unknown> | null = null;
  try {
    first = await recordSession(
      admin,
      attemptId,
      snapshot.status,
      "verify",
      snapshot,
    );
  } catch (error) {
    console.error(
      "kashier-create-session: first session record threw",
      error instanceof Error ? error.name : "unknown",
    );
    return { released: false, outcome: "abandon_blocked" };
  }

  if (first?.released === true) {
    return { released: true, outcome: asString(first.outcome) ?? "released" };
  }
  if (first?.outcome !== "still_open") {
    return {
      released: false,
      outcome: asString(first?.outcome) ?? "abandon_blocked",
    };
  }

  if (!["CREATED", "OPENED", "PENDING"].includes(snapshot.status)) {
    return { released: false, outcome: "not_open" };
  }

  // Documented abandon: PATCH /v3/payment/sessions/{sessionId}, empty body.
  // A 200 body is not proof that money did not move; re-read afterwards.
  const abandonUrl = new URL(kashierSessionAbandonPath(sessionId), `${baseUrl}/`);
  try {
    const abandoned = await fetchJson(abandonUrl.toString(), {
      method: "PATCH",
      headers: {
        "Content-Type": "application/json",
        Accept: "application/json",
      },
      body: JSON.stringify({}),
    });
    if (abandoned.status < 200 || abandoned.status >= 300) {
      await recordSession(
        admin,
        attemptId,
        "AMBIGUOUS",
        `abandon_http_${abandoned.status}`,
      );
      return { released: false, outcome: "abandon_ambiguous" };
    }
  } catch (error) {
    console.error(
      "kashier-create-session: session abandon failed",
      error instanceof Error ? error.name : "unknown",
    );
    await recordSession(admin, attemptId, "UNREACHABLE", "abandon");
    return { released: false, outcome: "abandon_unreachable" };
  }

  let afterAbandon: { status: number; body: unknown | null };
  try {
    afterAbandon = await fetchJson(verifyUrl.toString(), {
      method: "GET",
      headers: {
        Authorization: secretKey,
        Accept: "application/json",
      },
    });
  } catch (error) {
    console.error(
      "kashier-create-session: post-abandon verify failed",
      error instanceof Error ? error.name : "unknown",
    );
    await recordSession(
      admin,
      attemptId,
      "UNREACHABLE",
      "abandon_verify",
    );
    return { released: false, outcome: "abandon_verify_unreachable" };
  }

  if (
    afterAbandon.status < 200 || afterAbandon.status >= 300 ||
    afterAbandon.body === null
  ) {
    await recordSession(
      admin,
      attemptId,
      "AMBIGUOUS",
      `abandon_verify_http_${afterAbandon.status}`,
    );
    return { released: false, outcome: "abandon_verify_ambiguous" };
  }

  let abandonedSnapshot: ReturnType<typeof readKashierSessionSnapshot>;
  try {
    abandonedSnapshot = readKashierSessionSnapshot(afterAbandon.body);
  } catch (_) {
    await recordSession(
      admin,
      attemptId,
      "AMBIGUOUS",
      "abandon_verify_parse",
    );
    return { released: false, outcome: "abandon_verify_ambiguous" };
  }

  let second: Record<string, unknown> | null = null;
  try {
    second = await recordSession(
      admin,
      attemptId,
      abandonedSnapshot.status,
      "abandon_verify",
      abandonedSnapshot,
    );
  } catch (error) {
    console.error(
      "kashier-create-session: second session record threw",
      error instanceof Error ? error.name : "unknown",
    );
    return { released: false, outcome: "abandon_verify_blocked" };
  }
  return {
    released: second?.released === true &&
      isKashierSessionTerminalUnpaid(abandonedSnapshot.status),
    outcome: asString(second?.outcome) ?? "blocked",
  };
}

if (!Deno.env.get("DENO_TESTING")) {
  Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }
  if (req.method !== "POST") {
    return corsJson({ error: "method not allowed" }, 405);
  }

  const authHeader = req.headers.get("Authorization") ?? "";
  const token = authHeader.startsWith("Bearer ")
    ? authHeader.slice("Bearer ".length)
    : "";
  if (!token) {
    return corsJson({ error: "Please sign in to complete payment." }, 401);
  }

  const supabaseUrl = Deno.env.get("SUPABASE_URL") ?? "";
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
  if (!supabaseUrl || !serviceKey) {
    console.error("kashier-create-session: missing Supabase environment");
    return corsJson({ error: "Wallet payments are not configured yet." }, 503);
  }

  const admin = createClient(supabaseUrl, serviceKey, {
    auth: { autoRefreshToken: false, persistSession: false },
  });

  const {
    data: { user },
    error: userError,
  } = await admin.auth.getUser(token);
  if (userError || !user) {
    return corsJson(
      { error: "Please sign in again to complete payment." },
      401,
    );
  }

  let body: unknown;
  try {
    body = await req.json();
  } catch (_) {
    return corsJson({ error: "A valid request body is required." }, 400);
  }

  const orderId = body !== null && typeof body === "object"
    ? (body as Record<string, unknown>).order_id
    : undefined;
  if (!isUuid(orderId)) {
    return corsJson({ error: "A valid order id is required." }, 400);
  }

  // --------------------------------------------------------------------------
  // Configuration (fail closed; never reveal which secret is missing)
  // --------------------------------------------------------------------------
  let secretKey: string;
  let paymentApiKey: string;
  let merchantId: string;
  let redirectUrl: string;
  let baseUrl: string;
  let webhookUrl: string;
  try {
    secretKey = requireEnv("KASHIER_SECRET_KEY");
    paymentApiKey = requireEnv("KASHIER_PAYMENT_API_KEY");
    merchantId = requireEnv("KASHIER_MERCHANT_ID");
    redirectUrl = requireEnv("KASHIER_REDIRECT_URL");
    assertHttpsUrl(redirectUrl, "KASHIER_REDIRECT_URL");
    baseUrl = kashierBaseUrl();
    webhookUrl = optionalEnv("KASHIER_SERVER_WEBHOOK") ??
      `${supabaseUrl}/functions/v1/kashier-webhook`;
    assertHttpsUrl(webhookUrl, "KASHIER_SERVER_WEBHOOK");
  } catch (error) {
    console.error(
      "kashier-create-session: configuration error",
      error instanceof Error ? error.message : "unknown",
    );
    return corsJson({ error: "Wallet payments are not configured yet." }, 503);
  }

  // --------------------------------------------------------------------------
  // Atomic server-side eligibility check + attempt claim
  // --------------------------------------------------------------------------
  const { data: attemptData, error: attemptError } = await admin.rpc(
    "begin_kashier_attempt",
    { p_order_id: orderId, p_user_id: user.id },
  );
  if (attemptError) {
    const mapped = mapRpcError(attemptError.message ?? "");
    if (mapped.status >= 500) {
      console.error(
        "kashier-create-session: begin_kashier_attempt failed",
        attemptError.code,
        attemptError.message,
      );
    }
    return corsJson({ error: mapped.error }, mapped.status);
  }

  let attempt = attemptData as Record<string, unknown> | null;
  if (
    attempt?.blocked === true &&
    attempt?.reason === "provider_session_verification_required" &&
    asString(attempt.session_id) &&
    asString(attempt.attempt_id)
  ) {
    const prevAttemptId = asString(attempt.attempt_id)!;
    const prevSessionId = asString(attempt.session_id)!;
    const { released, outcome } = await verifyOrAbandonKashierSession(
      admin,
      prevAttemptId,
      prevSessionId,
      secretKey,
      baseUrl,
    );

    if (released) {
      const { data: retryData, error: retryError } = await admin.rpc(
        "begin_kashier_attempt",
        { p_order_id: orderId, p_user_id: user.id },
      );
      if (retryError) {
        const mapped = mapRpcError(retryError.message ?? "");
        if (mapped.status >= 500) {
          console.error(
            "kashier-create-session: begin_kashier_attempt retry failed",
            retryError.code,
            retryError.message,
          );
        }
        return corsJson({ error: mapped.error }, mapped.status);
      }
      attempt = retryData as Record<string, unknown> | null;
    } else if (outcome === "provider_money_moved") {
      return corsJson(
        {
          error:
            "A previous payment for this order was received and is awaiting confirmation. Please check your order history.",
          provider: "kashier",
          status: "unknown",
          reason: "payment_outcome_unknown",
        },
        409,
      );
    }
  }

  if (attempt?.blocked === true) {
    const provider = asString(attempt.provider);
    const status = asString(attempt.status);
    const reason = asString(attempt.reason);
    return corsJson(
      {
        error: blockedMessage(reason, provider),
        provider,
        status,
        reason,
      },
      409,
    );
  }

  const attemptId = asString(attempt?.attempt_id);
  const amountCents = asInt(attempt?.amount_cents);
  const currency = asString(attempt?.currency) ?? "EGP";
  const existingCheckoutUrl = asString(attempt?.checkout_url);
  const orderReference = asString(attempt?.kashier_order_reference) ??
    attemptId;
  const provider = asString(attempt?.provider);

  if (
    !attemptId || amountCents === null || amountCents <= 0 ||
    !orderReference || provider !== "kashier"
  ) {
    console.error("kashier-create-session: invalid attempt payload");
    return corsJson(
      { error: "Could not start the payment. Please try again." },
      500,
    );
  }

  if (existingCheckoutUrl) {
    return corsJson(
      {
        attempt_id: attemptId,
        order_id: orderId,
        checkout_url: existingCheckoutUrl,
        amount_cents: amountCents,
        currency,
        provider: "kashier",
        status: "pending",
        reused: true,
      },
      200,
    );
  }

  // Use ONLY for a definite local validation failure or a Kashier 4xx
  // rejection. A timeout, 409 duplicate reference, 5xx, parse error or lost
  // response means Kashier may have created a session.
  const failAttempt = async (reason: string) => {
    const { error } = await admin.rpc("fail_kashier_attempt", {
      p_attempt_id: attemptId,
      p_user_id: user.id,
      p_reason: reason,
    });
    if (error) {
      console.error(
        "kashier-create-session: fail_kashier_attempt failed",
        error.code,
      );
    }
  };

  const markAttemptUnknown = async (reason: string) => {
    const { error } = await admin.rpc("mark_kashier_attempt_unknown", {
      p_attempt_id: attemptId,
      p_user_id: user.id,
      p_reason: reason,
    });
    if (error) {
      console.error(
        "kashier-create-session: mark_kashier_attempt_unknown failed",
        error.code,
      );
    }
  };

  // --------------------------------------------------------------------------
  // Re-check the authoritative order. Amounts still come from the RPC only.
  // --------------------------------------------------------------------------
  const { data: orderData, error: orderError } = await admin
    .from("orders")
    .select(
      "id, order_code, user_id, status, payment_method, payment_status",
    )
    .eq("id", orderId)
    .maybeSingle();

  if (orderError || !orderData) {
    console.error(
      "kashier-create-session: order lookup failed",
      orderError?.code ?? "not_found",
    );
    await failAttempt("Order lookup failed");
    return corsJson({ error: "This order is not available." }, 404);
  }

  const order = orderData as OrderRow;
  if (order.user_id !== user.id) {
    await failAttempt("Order ownership changed");
    return corsJson({ error: "This order is not available." }, 403);
  }
  if (order.payment_method !== "wallet") {
    await failAttempt("Order is no longer a wallet order");
    return corsJson(
      { error: "This order is not set up for wallet payment." },
      409,
    );
  }
  if (
    order.status !== "PENDING" ||
    order.payment_status === "paid" ||
    order.payment_status === "refund_pending" ||
    order.payment_status === "refunded"
  ) {
    await failAttempt("Order is no longer payable");
    return corsJson(
      { error: "This order can no longer be paid online." },
      409,
    );
  }

  const email = user.email?.trim();
  if (!email) {
    await failAttempt("Customer has no email for Kashier customer data");
    return corsJson(
      { error: "Add an email address to your account before paying." },
      400,
    );
  }

  const description = `Orchid order ${order.order_code ?? order.id}`.slice(
    0,
    110,
  );

  // Raw absolute return URL with the order id as a query value. Kashier
  // rejects any `#` fragment (that was the original `"merchantRedirect" must
  // be a valid URL` 400), so the id cannot ride in the Flutter Web hash route;
  // orchid_web's startup gate forwards it to `#/payment-result` instead.
  let merchantRedirect: string;
  try {
    merchantRedirect = buildKashierReturnUrl(redirectUrl, orderId);
  } catch (error) {
    console.error(
      "kashier-create-session: invalid redirect configuration",
      JSON.stringify({
        field: error instanceof KashierRequestError
          ? error.field
          : "KASHIER_REDIRECT_URL",
        reason: error instanceof Error ? error.message : "unknown",
      }),
    );
    await failAttempt("Invalid Kashier redirect URL");
    return corsJson(
      { error: "Kashier could not start the payment. Please try again." },
      502,
    );
  }

  // `order` is the stable attempt UUID. It is unique per merchant and must not
  // be reused: Kashier rejects a duplicate order reference.
  let sessionPayload: Record<string, unknown>;
  try {
    sessionPayload = buildKashierSessionPayload({
      amountCents,
      currency,
      orderReference,
      merchantId,
      merchantRedirect,
      description,
      customerEmail: email,
      customerReference: user.id,
      orderId,
      attemptId,
      serverWebhook: webhookUrl,
    });
  } catch (error) {
    if (error instanceof KashierRequestError) {
      // A locally invalid field can never succeed at Kashier. Name the field
      // (never the value) so configuration problems surface immediately.
      console.error(
        "kashier-create-session: invalid session request field",
        JSON.stringify({ field: error.field, reason: error.message }),
      );
      await failAttempt(`Invalid Kashier session request (${error.field})`);
      return corsJson(
        { error: "Kashier could not start the payment. Please try again." },
        502,
      );
    }
    console.error("kashier-create-session: session request build failed");
    await failAttempt("Could not build the Kashier session request");
    return corsJson(
      { error: "Kashier could not start the payment. Please try again." },
      502,
    );
  }

  // Sanitized summary of the exact body about to be sent. No credentials, no
  // customer email, no full order reference, no redirect query values.
  console.log(
    "kashier-create-session: sending session request",
    JSON.stringify({
      endpoint: new URL(baseUrl).hostname,
      request: summarizeKashierRequest(sessionPayload),
    }),
  );

  // --------------------------------------------------------------------------
  // Kashier Payment Sessions API
  // --------------------------------------------------------------------------
  const sessionUrl = new URL("v3/payment/sessions", `${baseUrl}/`);

  let kashierResponse: Response;
  try {
    const controller = new AbortController();
    const timeout = setTimeout(() => controller.abort(), 20_000);
    try {
      kashierResponse = await fetch(sessionUrl, {
        method: "POST",
        headers: {
          Authorization: secretKey,
          "api-key": paymentApiKey,
          "Content-Type": "application/json",
          Accept: "application/json",
        },
        body: JSON.stringify(sessionPayload),
        signal: controller.signal,
      });
    } finally {
      clearTimeout(timeout);
    }
  } catch (error) {
    console.error(
      "kashier-create-session: Kashier request failed",
      error instanceof Error ? error.name : "unknown",
    );
    await markAttemptUnknown("Could not confirm the Kashier response");
    return corsJson(
      {
        error:
          "We could not confirm whether Kashier started the payment. Check this order in your history before trying again.",
      },
      502,
    );
  }

  if (!kashierResponse.ok) {
    const status = kashierResponse.status;
    const bodyText = await kashierResponse.text().catch(() => "");

    // Kashier's 400 shapes carry the field-level reason under `more_info`,
    // `message`, `error.cause` or `messages.en` — never under `code`. Parse all
    // of them and redact secrets, emails, ids and long digit runs.
    const diagnostics = parseKashierError(bodyText, [
      secretKey,
      paymentApiKey,
    ]);

    console.error(
      "kashier-create-session: Kashier rejected the session",
      JSON.stringify({
        status,
        responseHeaders: pickDiagnosticHeaders(kashierResponse.headers),
        errorShape: diagnostics.shape,
        errorCode: diagnostics.code,
        errorKeys: diagnostics.keys,
        messages: diagnostics.messages,
        rawSnippet: diagnostics.rawSnippet,
      }),
    );

    // 409 is ambiguous: it can mean the order reference already has a session
    // at Kashier. 408/425/429 and 5xx are also ambiguous. Only a clean 4xx
    // validation/auth rejection proves that no session was created.
    const rejection = classifyKashierRejection(status);

    if (rejection === "definitely_rejected") {
      await failAttempt(`Kashier rejected the session (${status})`);
      return corsJson(
        { error: "Kashier could not start the payment. Please try again." },
        502,
      );
    }

    await markAttemptUnknown(`Kashier response was uncertain (${status})`);
    return corsJson(
      {
        error:
          "We could not confirm whether Kashier started the payment. Check this order in your history before trying again.",
      },
      502,
    );
  }

  let session: SessionResponse;
  try {
    session = (await kashierResponse.json()) as SessionResponse;
  } catch (_) {
    await markAttemptUnknown("Kashier returned an unreadable response");
    return corsJson(
      {
        error:
          "We could not confirm whether Kashier started the payment. Check this order in your history before trying again.",
      },
      502,
    );
  }

  const sessionId = asString(session._id);
  let hostedCheckoutUrl: string;
  try {
    hostedCheckoutUrl = assertKashierSessionUrl(session.sessionUrl);
    if (!sessionId) throw new Error("missing Kashier session id");
  } catch (_) {
    console.error("kashier-create-session: incomplete Kashier response");
    await markAttemptUnknown("Kashier returned an incomplete response");
    return corsJson(
      {
        error:
          "We could not confirm whether Kashier started the payment. Check this order in your history before trying again.",
      },
      502,
    );
  }

  const rawExpireAt = asString(session.expireAt) ?? asString(session.expiresAt);
  let providerExpireAt: string | null = null;
  if (rawExpireAt) {
    const parsed = Date.parse(rawExpireAt);
    if (!Number.isNaN(parsed)) {
      providerExpireAt = new Date(parsed).toISOString();
    }
  }

  // Use attach_kashier_session_v2 to record exact provider expiry where supported,
  // falling back to attach_kashier_session for backwards compatibility.
  let { data: attached, error: attachError } = await admin.rpc(
    "attach_kashier_session_v2",
    {
      p_attempt_id: attemptId,
      p_user_id: user.id,
      p_session_id: sessionId,
      p_session_url: hostedCheckoutUrl,
      p_provider_expire_at: providerExpireAt,
    },
  );

  if (attachError?.code === "PGRST202") {
    const fallback = await admin.rpc("attach_kashier_session", {
      p_attempt_id: attemptId,
      p_user_id: user.id,
      p_session_id: sessionId,
      p_session_url: hostedCheckoutUrl,
    });
    attached = fallback.data;
    attachError = fallback.error;
  }

  if (attachError || !attached) {
    if (attachError?.message?.includes("order is no longer payable")) {
      await markAttemptUnknown("Order is no longer payable before session attach");
      await verifyOrAbandonKashierSession(
        admin,
        attemptId,
        sessionId,
        secretKey,
        baseUrl,
      );
      return corsJson(
        { error: "This order can no longer be paid online." },
        409,
      );
    }
    if (attachError?.message?.includes("payment attempt is not open")) {
      console.warn(
        "kashier-create-session: attempt is no longer open during attach",
        `attempt=${attemptId}`,
      );
      await verifyOrAbandonKashierSession(
        admin,
        attemptId,
        sessionId,
        secretKey,
        baseUrl,
      );
      return corsJson(
        { error: "This order can no longer be paid online." },
        409,
      );
    }
    console.error(
      "kashier-create-session: attach_kashier_session failed",
      attachError?.code ?? "empty",
    );
    // The session exists at Kashier even though it could not be persisted
    // locally, so this is uncertain, not a safe failure.
    await markAttemptUnknown("Could not save the Kashier checkout");
    return corsJson(
      {
        error:
          "We could not confirm whether Kashier started the payment. Check this order in your history before trying again.",
      },
      500,
    );
  }

  const attachedRecord = attached as Record<string, unknown>;
  if (
    attachedRecord.order_payable === false ||
    attachedRecord.attached === false
  ) {
    console.warn(
      "kashier-create-session: order not payable during attach, session persisted and attempting abandon",
      `attempt=${attemptId}`,
      `session=${sessionId}`,
    );
    await verifyOrAbandonKashierSession(
      admin,
      attemptId,
      sessionId,
      secretKey,
      baseUrl,
    );
    return corsJson(
      { error: "This order can no longer be paid online." },
      409,
    );
  }

  console.log(
    "kashier-create-session: ready",
    `attempt=${attemptId}`,
    `order=${orderId}`,
  );

  // Minimal checkout data. No secret key, Payment API Key, raw Kashier
  // response, customer email or provider payload is returned.
  return corsJson(
    {
      attempt_id: attemptId,
      order_id: orderId,
      checkout_url: hostedCheckoutUrl,
      amount_cents: amountCents,
      currency,
      provider: "kashier",
      status: "pending",
      reused: false,
    },
    200,
  );
  });
}
