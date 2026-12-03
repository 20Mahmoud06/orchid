// Kashier Payment Sessions request construction and diagnostics.
//
// Pure functions only: no network, no Supabase client, no secrets in output.
// The wire payload is unchanged from the previous inline object; this module
// makes every field explicit, validates the values we control before calling
// Kashier, and produces diagnostics that name the rejected field.
//
// Contract references (developers.kashier.io, CreatePaymentSessionRequest and
// "Error responses"): the ten required fields are expireAt, maxFailureAttempts,
// amount, currency, order, merchantId, merchantRedirect, type, display and
// customer; `currency` is one of EGP/USD/GBP/EUR; `description` must be shorter
// than 120 characters; `Authorization` carries the secret key and `api-key` the
// Payment API Key.
//
// merchantRedirect: Kashier's field description says `urlencode(...)`, but its
// OpenAPI request example, the docs cURL examples and the response echo all
// carry a plain absolute URL, and the live API answers `"merchantRedirect"
// must be a valid URL` for the percent-encoded value (an encoded string is not
// a URL at all). The raw absolute form is sent, and it must stay
// fragment-free: a `#` in the value is rejected too (the pre-fix attempt sent
// `...#/payment-result?order_id=...` and got the same 400). The order id
// therefore travels as a plain query value instead of a hash route segment;
// see buildKashierReturnUrl and orchid_web's PaymentReturnLink.
//
// Kashier answers a 400 in four different shapes, and NONE of them contains
// `code`/`errorCode`:
//   * schema validation      -> { more_info: [{ keyword, dataPath, message }] }
//   * field validation       -> { message: "..." }
//   * standard envelope      -> { error: { cause }, messages: { en, ar }, status }
//   * duplicate key (409)    -> { status: 409, message, code: "DUPLICATE_KEY_ERROR" }
// That is why the previous `code`/`errorCode`-only reader always logged "".

import { formatKashierAmount } from "../_shared/kashier.ts";

export const KASHIER_SESSION_CURRENCIES = ["EGP", "USD", "GBP", "EUR"] as const;

/** Kashier documents `description` as "must be less than 120 characters". */
export const KASHIER_DESCRIPTION_LIMIT = 110;

/** Session lifetime kept at 55 minutes, below the usual one-hour ceiling. */
export const KASHIER_SESSION_TTL_MS = 55 * 60 * 1000;

/**
 * In-app route the customer must land on after checkout. It cannot be part of
 * merchantRedirect (Kashier rejects the `#` fragment this Flutter Web route
 * needs), so the startup gate in orchid_web resolves it from the return query.
 */
export const KASHIER_RETURN_ROUTE = "/payment-result";

/** Query parameter carrying the Orchid order id on the return URL. */
export const KASHIER_ORDER_ID_PARAM = "order_id";

export class KashierRequestError extends Error {
  readonly field: string;

  constructor(field: string, message: string) {
    super(message);
    this.name = "KashierRequestError";
    this.field = field;
  }
}

export interface KashierSessionRequestInput {
  amountCents: number;
  currency: string;
  /** Unique merchant order reference; the payment attempt UUID. */
  orderReference: string;
  merchantId: string;
  merchantRedirect: string;
  description: string;
  customerEmail: string;
  customerReference: string;
  orderId: string;
  attemptId: string;
  serverWebhook: string;
  /** Injectable clock for tests. */
  now?: number;
}

const EMAIL_RE = /[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}/g;
const UUID_RE =
  /[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/gi;
const NUMBER_RE = /\+?\d[\d\s-]{5,}\d/g;

function requireHttpsUrl(value: string, field: string): string {
  let parsed: URL;
  try {
    parsed = new URL(value);
  } catch (_) {
    throw new KashierRequestError(field, "must be an absolute URL");
  }
  if (parsed.protocol !== "https:") {
    throw new KashierRequestError(field, "must use https");
  }
  if (!parsed.hostname) {
    throw new KashierRequestError(field, "must include a host");
  }
  if (parsed.username || parsed.password) {
    throw new KashierRequestError(field, "must not embed credentials");
  }
  return value;
}

/**
 * Builds the URL Kashier sends the customer's browser back to: the plain web
 * origin with the Orchid order id as a query value, and never a fragment.
 *
 * Example: ("https://orchid-web-beta.vercel.app/", order) ->
 *   "https://orchid-web-beta.vercel.app/?order_id=<order>"
 *
 * Any fragment in the configured redirect is dropped (Kashier rejects it), and
 * any pre-existing query parameters are kept so the operator can pin extras
 * such as a campaign tag.
 */
export function buildKashierReturnUrl(
  redirectUrl: string,
  orderId: string,
): string {
  const base = requireHttpsUrl(redirectUrl, "KASHIER_REDIRECT_URL");
  const id = orderId?.trim() ?? "";
  if (!id) {
    throw new KashierRequestError("order_id", "must not be empty");
  }
  if (!/^[A-Za-z0-9_-]{1,64}$/.test(id)) {
    throw new KashierRequestError("order_id", "must be a safe identifier");
  }

  const redirect = new URL(base);
  redirect.hash = "";
  redirect.searchParams.set(KASHIER_ORDER_ID_PARAM, id);
  return redirect.toString();
}

/**
 * Builds the exact JSON body sent to POST /v3/payment/sessions.
 *
 * Throws KashierRequestError with the offending field name, so a locally
 * invalid value is reported as that field instead of surfacing later as an
 * opaque Kashier 400.
 */
export function buildKashierSessionPayload(
  input: KashierSessionRequestInput,
): Record<string, unknown> {
  const currency = input.currency?.trim().toUpperCase() ?? "";
  if (!(KASHIER_SESSION_CURRENCIES as readonly string[]).includes(currency)) {
    throw new KashierRequestError(
      "currency",
      `must be one of ${KASHIER_SESSION_CURRENCIES.join(", ")}`,
    );
  }

  const order = input.orderReference?.trim() ?? "";
  if (!order) {
    throw new KashierRequestError("order", "must not be empty");
  }
  if (order.length > 100) {
    throw new KashierRequestError("order", "is too long");
  }

  const merchantId = input.merchantId?.trim() ?? "";
  if (!merchantId) {
    throw new KashierRequestError("merchantId", "must not be empty");
  }

  // Send the raw absolute URL. Kashier rejects the percent-encoded form with
  // `"merchantRedirect" must be a valid URL`; the `urlencode` note belongs to
  // the query-string Hosted Page flow, not this JSON body.
  const merchantRedirect = requireHttpsUrl(
    input.merchantRedirect,
    "merchantRedirect",
  );
  const serverWebhook = requireHttpsUrl(input.serverWebhook, "serverWebhook");

  const email = input.customerEmail?.trim() ?? "";
  if (!/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(email)) {
    throw new KashierRequestError("customer.email", "is not a valid email");
  }

  const customerReference = input.customerReference?.trim() ?? "";
  if (!customerReference) {
    throw new KashierRequestError(
      "customer.reference",
      "must not be empty",
    );
  }

  let amount: string;
  try {
    amount = formatKashierAmount(input.amountCents);
  } catch (_) {
    throw new KashierRequestError(
      "amount",
      "must be a positive whole number of cents",
    );
  }

  const description = (input.description?.trim() ?? "").slice(
    0,
    KASHIER_DESCRIPTION_LIMIT,
  );
  if (!description) {
    throw new KashierRequestError("description", "must not be empty");
  }

  const expireAt = new Date(
    (input.now ?? Date.now()) + KASHIER_SESSION_TTL_MS,
  ).toISOString();

  return {
    expireAt,
    maxFailureAttempts: 3,
    paymentType: "credit",
    amount,
    currency,
    order,
    merchantId,
    merchantRedirect,
    display: "en",
    type: "one-time",
    allowedMethods: "wallet",
    defaultMethod: "wallet",
    description,
    customer: {
      email,
      reference: customerReference,
    },
    metaData: {
      order_id: input.orderId,
      attempt_id: input.attemptId,
    },
    serverWebhook,
  };
}

function maskMerchantId(value: string): string {
  const trimmed = value.trim();
  if (trimmed.length <= 6) return "***";
  return `${trimmed.slice(0, 4)}***`;
}

function maskOrderReference(value: string): string {
  const trimmed = value.trim();
  return trimmed.length <= 8 ? "***" : `${trimmed.slice(0, 8)}***`;
}

function describeUrl(value: unknown): Record<string, unknown> {
  const raw = String(value ?? "");

  let parsed: URL | null = null;
  let encoded = false;
  try {
    parsed = new URL(raw);
  } catch (_) {
    try {
      parsed = new URL(decodeURIComponent(raw));
      encoded = true;
    } catch (_) {
      parsed = null;
    }
  }
  if (!parsed) return { invalid: true };

  const [, hashQuery = ""] = parsed.hash.split("?");
  return {
    encoded,
    host: parsed.hostname,
    path: parsed.pathname,
    hasQuery: parsed.search.length > 1,
    hasFragment: parsed.hash.length > 1,
    hashPath: parsed.hash.split("?")[0],
    hashHasOrderId: new URLSearchParams(hashQuery).has("order_id"),
  };
}

/**
 * Sanitized request summary: enough to identify which field a 400 refers to,
 * with no credentials, no customer email, no full order reference and no
 * redirect query values.
 */
export function summarizeKashierRequest(
  payload: Record<string, unknown>,
): Record<string, unknown> {
  const customer = (payload.customer ?? {}) as Record<string, unknown>;
  const metaData = (payload.metaData ?? {}) as Record<string, unknown>;
  const redirect = describeUrl(payload.merchantRedirect);
  const webhook = describeUrl(payload.serverWebhook);
  const fields = Object.keys(payload).sort();

  return {
    fields,
    amount: payload.amount,
    currency: payload.currency,
    order: maskOrderReference(String(payload.order ?? "")),
    merchantId: maskMerchantId(String(payload.merchantId ?? "")),
    paymentType: payload.paymentType,
    type: payload.type,
    display: payload.display,
    allowedMethods: payload.allowedMethods,
    defaultMethod: payload.defaultMethod,
    descriptionLength: String(payload.description ?? "").length,
    expireAt: payload.expireAt,
    merchantRedirect: redirect,
    serverWebhook: webhook,
    customer: {
      emailValid: /^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(
        String(customer.email ?? ""),
      ),
      referencePresent: Boolean(
        typeof customer.reference === "string" && customer.reference.length,
      ),
    },
    metaDataKeys: Object.keys(metaData).sort(),
  };
}

export type KashierErrorShape =
  | "schema_validation"
  | "field_validation"
  | "standard_envelope"
  | "duplicate_key"
  | "non_json"
  | "empty"
  | "unrecognized";

export interface KashierErrorDiagnostics {
  shape: KashierErrorShape;
  messages: string[];
  code: string | null;
  /** Redacted snippet for non-JSON bodies (WAF/proxy pages). */
  rawSnippet: string | null;
  /** Top-level keys only; never values. */
  keys: string[];
}

/** Removes secrets, emails, ids and long digit runs from diagnostic text. */
export function redactKashierText(
  value: string,
  secrets: string[] = [],
): string {
  let out = value.slice(0, 400);
  for (const secret of secrets) {
    if (typeof secret === "string" && secret.length >= 6) {
      out = out.split(secret).join("<redacted>");
    }
  }
  return out
    .replace(EMAIL_RE, "<email>")
    .replace(UUID_RE, "<id>")
    .replace(NUMBER_RE, "<number>")
    .slice(0, 300);
}

function pushMessage(messages: string[], value: unknown, secrets: string[]) {
  if (typeof value !== "string") return;
  const text = redactKashierText(value, secrets).trim();
  if (text && messages.length < 6 && !messages.includes(text)) {
    messages.push(text);
  }
}

/**
 * Parses every documented Kashier error shape into a stable diagnostic.
 * Never returns credentials or customer data; text is redacted and truncated.
 */
export function parseKashierError(
  bodyText: string,
  secrets: string[] = [],
): KashierErrorDiagnostics {
  const result: KashierErrorDiagnostics = {
    shape: "unrecognized",
    messages: [],
    code: null,
    rawSnippet: null,
    keys: [],
  };

  if (!bodyText || !bodyText.trim()) {
    result.shape = "empty";
    return result;
  }

  let parsed: unknown;
  try {
    parsed = JSON.parse(bodyText);
  } catch (_) {
    result.shape = "non_json";
    result.rawSnippet = redactKashierText(bodyText, secrets);
    return result;
  }

  if (parsed === null || typeof parsed !== "object" || Array.isArray(parsed)) {
    result.shape = "non_json";
    result.rawSnippet = redactKashierText(bodyText, secrets);
    return result;
  }

  const record = parsed as Record<string, unknown>;
  result.keys = Object.keys(record).sort();

  if (typeof record.code === "string") {
    result.code = redactKashierText(record.code, secrets).slice(0, 60);
  }

  if (Array.isArray(record.more_info)) {
    result.shape = "schema_validation";
    for (const entry of record.more_info) {
      if (entry !== null && typeof entry === "object") {
        const info = entry as Record<string, unknown>;
        pushMessage(
          result.messages,
          [info.keyword, info.dataPath, info.message]
            .filter((part) => typeof part === "string" && part)
            .join(" "),
          secrets,
        );
      } else {
        pushMessage(result.messages, entry, secrets);
      }
    }
    if (result.code === "DUPLICATE_KEY_ERROR") {
      result.shape = "duplicate_key";
    }
    return result;
  }

  const errorValue = record.error;
  if (errorValue !== null && typeof errorValue === "object") {
    const cause = (errorValue as Record<string, unknown>).cause;
    pushMessage(result.messages, cause, secrets);
  } else {
    pushMessage(result.messages, errorValue, secrets);
  }

  const messages = record.messages;
  if (messages !== null && typeof messages === "object") {
    pushMessage(
      result.messages,
      (messages as Record<string, unknown>).en,
      secrets,
    );
    pushMessage(
      result.messages,
      (messages as Record<string, unknown>).ar,
      secrets,
    );
  }

  pushMessage(result.messages, record.message, secrets);

  if (result.code === "DUPLICATE_KEY_ERROR") {
    result.shape = "duplicate_key";
  } else if (messages !== null && typeof messages === "object") {
    result.shape = "standard_envelope";
  } else if (typeof record.message === "string") {
    result.shape = "field_validation";
  } else if (typeof errorValue === "string") {
    result.shape = "field_validation";
  } else if (result.messages.length > 0) {
    result.shape = "standard_envelope";
  }

  return result;
}

/**
 * Only non-sensitive response headers are kept for diagnostics. Credential,
 * signature and cookie headers are never read.
 */
export function pickDiagnosticHeaders(
  headers: Headers,
): Record<string, string> {
  const allowed = [
    "content-type",
    "x-request-id",
    "request-id",
    "x-kashier-request-id",
    "cf-ray",
    "date",
    "server",
  ];
  const out: Record<string, string> = {};
  for (const name of allowed) {
    const value = headers.get(name);
    if (value) out[name] = value.slice(0, 120);
  }
  return out;
}

export type KashierRejectionKind = "definitely_rejected" | "uncertain";

/**
 * A Kashier 4xx validation/auth rejection proves no session was created, so the
 * attempt may be failed locally. 408/409/425/429 and 5xx stay ambiguous.
 */
export function classifyKashierRejection(
  status: number,
): KashierRejectionKind {
  const definitelyRejected = status >= 400 &&
    status < 500 &&
    status !== 408 &&
    status !== 409 &&
    status !== 425 &&
    status !== 429;
  return definitelyRejected ? "definitely_rejected" : "uncertain";
}
