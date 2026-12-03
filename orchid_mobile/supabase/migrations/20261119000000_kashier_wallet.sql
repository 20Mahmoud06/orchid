-- =============================================================================
-- Phase 1: Kashier wallet foundation and strict Paymob/Kashier isolation.
--
-- Forward-only migration. It follows 20261104000000_create_order_idempotency.sql
-- and does not edit any previously applied migration.
--
-- Scope
-- -----
-- * Card remains Paymob-only.
-- * New wallet attempts are Kashier-only.
-- * Historical Paymob wallet attempts remain readable, resumable and
--   settleable. They are never backfilled or rewritten.
-- * COD never enters the payment_attempts lifecycle.
--
-- Provider contract
-- -----------------
-- * payment_attempts.provider is the authoritative discriminator.
-- * New rows: (paymob, card) or (kashier, wallet).
-- * Existing (paymob, wallet) rows are legacy and may still receive status-only
--   updates. A trigger on INSERT and on UPDATE OF provider, method enforces the
--   rules without re-checking status-only updates.
--
-- Kashier contract status
-- -----------------------
-- Verified from the official Kashier documentation while authoring this file:
--   * Create session: POST /v3/payment/sessions on https://test-api.kashier.io
--     with `Authorization` (secret key) and `api-key` (Payment API Key).
--     Request `amount` is a decimal string in major units ("100.00").
--     Response contains `_id` and `sessionUrl`.
--   * Verify session: GET /v3/payment/sessions/:sessionId/payment with
--     `Authorization`; response envelope contains `data.status`,
--     `data.merchantOrderId` and `data.amount` as a string.
--   * Webhook: `{ event, data }`; branch on `data.status` (SUCCESS, FAILURE,
--     PENDING), never on `event`. Signature is HMAC-SHA256 over the
--     alphabetically sorted `data.signatureKeys`, URL-encoding only values.
--   * Webhook idempotency key: transactionId + status.
--
-- NOT verified in this phase:
--   * The unit of `data.amount` in a real webhook. The docs example uses
--     `11334`, while create/verify use major-unit strings. Settlement therefore
--     fails closed while the Edge Function passes a NULL normalised amount.
--     See KASHIER_WEBHOOK_AMOUNT_UNIT in _shared/kashier.ts.
--   * The exact webhook field that echoes the create-session `order` value. The
--     implementation assumes `data.merchantOrderId` and fails closed
--     (`unknown_attempt`, no settlement) if that assumption is wrong.
--   * Provider availability for the merchant (only Vodafone Cash is explicitly
--     documented; other wallet providers are unconfirmed).
--
-- Idempotent - safe to re-run in a disposable database or SQL editor.
-- =============================================================================


-- -----------------------------------------------------------------------------
-- 1) Provider expansion and Kashier identifiers
-- -----------------------------------------------------------------------------
-- Keep the default provider as paymob. Existing rows are not touched.
ALTER TABLE public.payment_attempts
  DROP CONSTRAINT IF EXISTS payment_attempts_provider_check;

ALTER TABLE public.payment_attempts
  ADD CONSTRAINT payment_attempts_provider_check
  CHECK (provider IN ('paymob', 'kashier'));

-- 20261030000000 already widened this to card/wallet. Re-assert it so this
-- migration is also correct on a database that only applied 20261028000000.
ALTER TABLE public.payment_attempts
  DROP CONSTRAINT IF EXISTS payment_attempts_method_check;

ALTER TABLE public.payment_attempts
  ADD CONSTRAINT payment_attempts_method_check
  CHECK (method IN ('card', 'wallet'));

ALTER TABLE public.payment_attempts
  ADD COLUMN IF NOT EXISTS kashier_session_id text,
  ADD COLUMN IF NOT EXISTS kashier_order_reference text,
  ADD COLUMN IF NOT EXISTS kashier_order_id text,
  ADD COLUMN IF NOT EXISTS kashier_transaction_id text;

-- The merchant order reference is the attempt UUID. It must never be reused by
-- a second attempt, otherwise a delayed Kashier webhook could settle the wrong
-- order. The session id is Kashier's capability identifier and is unique too.
CREATE UNIQUE INDEX IF NOT EXISTS payment_attempts_kashier_session_idx
  ON public.payment_attempts (kashier_session_id)
  WHERE kashier_session_id IS NOT NULL;

CREATE UNIQUE INDEX IF NOT EXISTS payment_attempts_kashier_order_ref_idx
  ON public.payment_attempts (kashier_order_reference)
  WHERE kashier_order_reference IS NOT NULL;

-- These are lookup indexes, not unique constraints: a duplicate successful
-- charge must still be recordable as a disputed attempt for support.
CREATE INDEX IF NOT EXISTS payment_attempts_kashier_order_id_idx
  ON public.payment_attempts (kashier_order_id)
  WHERE kashier_order_id IS NOT NULL;

CREATE INDEX IF NOT EXISTS payment_attempts_kashier_txn_idx
  ON public.payment_attempts (kashier_transaction_id)
  WHERE kashier_transaction_id IS NOT NULL;

-- The one-live-attempt-per-order index from 20261029000000 already spans every
-- provider and includes `unknown`. Do not replace it with a provider-scoped
-- index: an order may only have one chargeable attempt across Paymob/Kashier.
-- (Kept here as an explicit assertion for readers; no DDL is needed.)


-- -----------------------------------------------------------------------------
-- 2) Provider/method enforcement
-- -----------------------------------------------------------------------------
-- A CHECK constraint cannot be used: PostgreSQL re-evaluates CHECK constraints
-- on every UPDATE, which would reject status-only updates to historical
-- (paymob, wallet) rows. A trigger scoped to INSERT and UPDATE OF provider,
-- method gives the required behaviour.
CREATE OR REPLACE FUNCTION public.enforce_payment_attempt_provider_method()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  IF TG_OP = 'UPDATE' THEN
    -- Provider and method are immutable once the row exists. This prevents a
    -- caller from turning a Paymob attempt into Kashier (or vice versa) to
    -- bypass the combination rules.
    IF NEW.provider IS DISTINCT FROM OLD.provider
       OR NEW.method IS DISTINCT FROM OLD.method THEN
      RAISE EXCEPTION 'payment attempt provider and method are immutable'
        USING ERRCODE = '23514';
    END IF;

    RETURN NEW;
  END IF;

  IF NOT (
    (NEW.provider = 'paymob' AND NEW.method = 'card')
    OR (NEW.provider = 'kashier' AND NEW.method = 'wallet')
  ) THEN
    RAISE EXCEPTION 'unsupported payment provider/method combination'
      USING ERRCODE = '23514';
  END IF;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS payment_attempts_provider_method_insert
  ON public.payment_attempts;
CREATE TRIGGER payment_attempts_provider_method_insert
  BEFORE INSERT ON public.payment_attempts
  FOR EACH ROW
  EXECUTE FUNCTION public.enforce_payment_attempt_provider_method();

DROP TRIGGER IF EXISTS payment_attempts_provider_method_update
  ON public.payment_attempts;
CREATE TRIGGER payment_attempts_provider_method_update
  BEFORE UPDATE OF provider, method ON public.payment_attempts
  FOR EACH ROW
  EXECUTE FUNCTION public.enforce_payment_attempt_provider_method();


-- -----------------------------------------------------------------------------
-- 3) Kashier webhook event deduplication / audit (server only)
-- -----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.kashier_webhook_events (
  id bigint GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
  kashier_transaction_id text NOT NULL,
  kashier_status text NOT NULL,
  kashier_event text,
  merchant_order_id text,
  kashier_order_id text,
  attempt_id uuid
    REFERENCES public.payment_attempts (id) ON DELETE SET NULL,
  order_id uuid
    REFERENCES public.orders (id) ON DELETE SET NULL,
  method text,
  success boolean,
  pending boolean,
  -- Raw provider value is always stored. amount_cents is only populated once
  -- the Edge Function has a verified unit, so an unverified interpretation is
  -- never silently converted into a settlement amount.
  amount_raw text,
  amount_cents bigint,
  currency text,
  result text,
  payload jsonb,
  delivery_count integer NOT NULL DEFAULT 1,
  received_at timestamptz NOT NULL DEFAULT now(),
  last_received_at timestamptz,
  UNIQUE (kashier_transaction_id, kashier_status)
);

CREATE INDEX IF NOT EXISTS kashier_webhook_events_order_idx
  ON public.kashier_webhook_events (order_id, received_at DESC);

CREATE INDEX IF NOT EXISTS kashier_webhook_events_attempt_idx
  ON public.kashier_webhook_events (attempt_id, received_at DESC);

CREATE INDEX IF NOT EXISTS kashier_webhook_events_merchant_order_idx
  ON public.kashier_webhook_events (merchant_order_id, received_at DESC);

ALTER TABLE public.kashier_webhook_events ENABLE ROW LEVEL SECURITY;

-- No policies. Only the service role used by Edge Functions may read/write.
REVOKE ALL ON TABLE public.kashier_webhook_events
  FROM PUBLIC, anon, authenticated;
GRANT ALL ON TABLE public.kashier_webhook_events TO service_role;
GRANT USAGE, SELECT ON SEQUENCE public.kashier_webhook_events_id_seq
  TO service_role;


-- -----------------------------------------------------------------------------
-- 4) Paymob RPC hardening
-- -----------------------------------------------------------------------------
-- Every Paymob lookup/mutation below is provider-scoped. Historical
-- (paymob, wallet) rows are still settled because no method filter is used in
-- the settlement path. Status-only updates do not fire the immutability
-- trigger.
CREATE OR REPLACE FUNCTION public.begin_paymob_attempt(
  p_order_id uuid,
  p_user_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_order public.orders%ROWTYPE;
  v_attempt public.payment_attempts%ROWTYPE;
  v_items_total numeric;
  v_amount_cents bigint;
BEGIN
  IF p_order_id IS NULL OR p_user_id IS NULL THEN
    RAISE EXCEPTION 'missing order or user'
      USING ERRCODE = '22023';
  END IF;

  -- Order first: the same order lock is used by attach/fail/unknown/webhook.
  SELECT * INTO v_order
  FROM public.orders
  WHERE id = p_order_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'order not found'
      USING ERRCODE = 'P0002';
  END IF;

  IF v_order.user_id <> p_user_id THEN
    RAISE EXCEPTION 'order does not belong to this user'
      USING ERRCODE = '42501';
  END IF;

  IF v_order.status <> 'PENDING'::public.order_status THEN
    RAISE EXCEPTION 'order is not payable'
      USING ERRCODE = '22023';
  END IF;

  -- Wallet is intentionally still accepted here: a historical Paymob wallet
  -- attempt must be reusable. New wallet attempts are rejected after the reuse
  -- block below.
  IF v_order.payment_method NOT IN ('card', 'wallet') THEN
    RAISE EXCEPTION 'order is not a card or wallet order'
      USING ERRCODE = '22023';
  END IF;

  IF v_order.payment_status IN ('paid', 'refund_pending', 'refunded')
     OR EXISTS (
       SELECT 1 FROM public.payment_attempts
       WHERE order_id = p_order_id AND status = 'succeeded'
     ) THEN
    RAISE EXCEPTION 'order is already paid'
      USING ERRCODE = '22023';
  END IF;

  -- Any provider's uncertain attempt blocks a new chargeable intention. This
  -- check only reads the other provider's row; it never mutates it.
  IF EXISTS (
    SELECT 1 FROM public.payment_attempts
    WHERE order_id = p_order_id AND status = 'unknown'
  ) THEN
    RAISE EXCEPTION 'payment outcome is unknown'
      USING ERRCODE = 'P0001';
  END IF;

  -- A `created` Paymob row older than two minutes means the Edge Function died
  -- (or the request was lost) without recording an outcome. Quarantine only
  -- Paymob rows; a Kashier row is never touched here.
  UPDATE public.payment_attempts
  SET status = 'unknown',
      unknown_since = now(),
      failure_reason = 'Payment initiation did not complete',
      updated_at = now()
  WHERE order_id = p_order_id
    AND provider = 'paymob'
    AND status = 'created'
    AND updated_at < now() - interval '2 minutes';

  IF FOUND THEN
    UPDATE public.orders
    SET payment_status = 'pending',
        updated_at = now()
    WHERE id = p_order_id
      AND payment_status NOT IN ('paid', 'refund_pending', 'refunded');

    RAISE EXCEPTION 'payment outcome is unknown'
      USING ERRCODE = 'P0001';
  END IF;

  -- Paymob documents that the checkout client secret expires in one hour.
  -- Keep a five-minute safety margin before allowing a fresh session.
  UPDATE public.payment_attempts
  SET status = 'expired',
      failure_reason = 'Paymob checkout session expired',
      updated_at = now(),
      completed_at = now()
  WHERE order_id = p_order_id
    AND provider = 'paymob'
    AND status = 'pending'
    AND coalesce(expires_at, updated_at + interval '55 minutes')
        < now() - interval '5 minutes';

  SELECT * INTO v_attempt
  FROM public.payment_attempts
  WHERE order_id = p_order_id
    AND provider = 'paymob'
    AND status IN ('created', 'pending')
  ORDER BY created_at DESC
  LIMIT 1
  FOR UPDATE;

  IF FOUND THEN
    IF v_attempt.checkout_url IS NOT NULL THEN
      UPDATE public.orders
      SET payment_status = 'pending',
          updated_at = now()
      WHERE id = p_order_id
        AND payment_status NOT IN ('paid', 'refund_pending', 'refunded');

      RETURN jsonb_build_object(
        'attempt_id', v_attempt.id,
        'order_id', v_attempt.order_id,
        'payment_method', coalesce(v_order.payment_method, v_attempt.method, 'card'),
        'amount_cents', v_attempt.amount_cents,
        'currency', v_attempt.currency,
        'status', v_attempt.status,
        'checkout_url', v_attempt.checkout_url,
        'reused', true
      );
    END IF;

    -- Still inside the two-minute initiation window.
    RAISE EXCEPTION 'payment is already starting'
      USING ERRCODE = 'P0001';
  END IF;

  -- A live attempt at another provider still owns the order. Refuse cleanly
  -- instead of colliding with payment_attempts_one_active_per_order.
  IF EXISTS (
    SELECT 1 FROM public.payment_attempts
    WHERE order_id = p_order_id
      AND provider <> 'paymob'
      AND status IN ('created', 'pending', 'unknown')
  ) THEN
    RAISE EXCEPTION 'another payment provider is in progress'
      USING ERRCODE = 'P0001';
  END IF;

  -- Phase 1: new Paymob wallet attempts are disabled. A historical wallet
  -- attempt with a checkout URL was already returned above.
  IF v_order.payment_method = 'wallet' THEN
    RAISE EXCEPTION 'new Paymob wallet attempts are disabled'
      USING ERRCODE = 'P0001';
  END IF;

  -- Recompute from the catalog, never from the client-authored order row.
  v_items_total := public.orchid_verify_order_pricing(p_order_id);

  IF v_order.delivery_fee IS DISTINCT FROM public.orchid_delivery_fee()
     OR v_order.service_fee IS DISTINCT FROM public.orchid_service_fee()
     OR v_items_total
        + public.orchid_delivery_fee()
        + public.orchid_service_fee()
        <> v_order.total THEN
    RAISE EXCEPTION 'order total is inconsistent'
      USING ERRCODE = '22023';
  END IF;

  v_amount_cents := round(v_order.total * 100)::bigint;
  IF v_amount_cents <= 0 THEN
    RAISE EXCEPTION 'order total is invalid'
      USING ERRCODE = '22023';
  END IF;

  INSERT INTO public.payment_attempts (
    order_id,
    user_id,
    provider,
    method,
    status,
    amount_cents,
    currency
  )
  VALUES (
    p_order_id,
    p_user_id,
    'paymob',
    'card',
    'created',
    v_amount_cents,
    'EGP'
  )
  RETURNING * INTO v_attempt;

  UPDATE public.orders
  SET payment_status = 'pending',
      updated_at = now()
  WHERE id = p_order_id
    AND payment_status NOT IN ('paid', 'refund_pending', 'refunded');

  RETURN jsonb_build_object(
    'attempt_id', v_attempt.id,
    'order_id', v_attempt.order_id,
    'payment_method', 'card',
    'amount_cents', v_attempt.amount_cents,
    'currency', v_attempt.currency,
    'status', v_attempt.status,
    'checkout_url', null,
    'reused', false
  );
END;
$$;

REVOKE ALL ON FUNCTION public.begin_paymob_attempt(uuid, uuid)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.begin_paymob_attempt(uuid, uuid)
  TO service_role;


-- Stores the Paymob intention identifiers. Historical Paymob wallet rows may
-- still be attached; Kashier rows are invisible to this function.
CREATE OR REPLACE FUNCTION public.attach_paymob_intention(
  p_attempt_id uuid,
  p_user_id uuid,
  p_intention_id text,
  p_paymob_order_id text,
  p_checkout_url text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_attempt public.payment_attempts%ROWTYPE;
  v_order public.orders%ROWTYPE;
BEGIN
  IF p_intention_id IS NULL OR btrim(p_intention_id) = ''
     OR p_checkout_url IS NULL OR btrim(p_checkout_url) = '' THEN
    RAISE EXCEPTION 'missing Paymob intention data'
      USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_attempt
  FROM public.payment_attempts
  WHERE id = p_attempt_id
    AND user_id = p_user_id
    AND provider = 'paymob';

  IF NOT FOUND THEN
    RAISE EXCEPTION 'payment attempt is not open'
      USING ERRCODE = 'P0001';
  END IF;

  -- Order first, then attempt, matching every other lifecycle function.
  SELECT * INTO v_order
  FROM public.orders
  WHERE id = v_attempt.order_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'payment attempt is not open'
      USING ERRCODE = 'P0001';
  END IF;

  SELECT * INTO v_attempt
  FROM public.payment_attempts
  WHERE id = p_attempt_id
    AND provider = 'paymob'
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'payment attempt is not open'
      USING ERRCODE = 'P0001';
  END IF;

  IF v_order.payment_status IN ('paid', 'refund_pending', 'refunded')
     OR v_order.status <> 'PENDING'::public.order_status
     OR v_order.payment_method NOT IN ('card', 'wallet') THEN
    UPDATE public.payment_attempts
    SET status = 'cancelled',
        failure_reason = 'Order is no longer payable',
        updated_at = now(),
        completed_at = now()
    WHERE id = p_attempt_id
      AND provider = 'paymob'
      AND status IN ('created', 'unknown');

    RAISE EXCEPTION 'order is no longer payable'
      USING ERRCODE = '22023';
  END IF;

  IF v_attempt.status NOT IN ('created', 'unknown') THEN
    RAISE EXCEPTION 'payment attempt is not open'
      USING ERRCODE = 'P0001';
  END IF;

  UPDATE public.payment_attempts
  SET status = 'pending',
      paymob_intention_id = p_intention_id,
      paymob_order_id = p_paymob_order_id,
      checkout_url = p_checkout_url,
      failure_reason = NULL,
      unknown_since = NULL,
      expires_at = now() + interval '55 minutes',
      updated_at = now()
  WHERE id = p_attempt_id
    AND provider = 'paymob'
  RETURNING * INTO v_attempt;

  UPDATE public.orders
  SET payment_status = 'pending',
      updated_at = now()
  WHERE id = v_attempt.order_id
    AND payment_status NOT IN ('paid', 'refund_pending', 'refunded');

  RETURN jsonb_build_object(
    'attempt_id', v_attempt.id,
    'order_id', v_attempt.order_id,
    'amount_cents', v_attempt.amount_cents,
    'currency', v_attempt.currency,
    'status', v_attempt.status,
    'checkout_url', v_attempt.checkout_url
  );
END;
$$;

REVOKE ALL ON FUNCTION public.attach_paymob_intention(
  uuid, uuid, text, text, text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.attach_paymob_intention(
  uuid, uuid, text, text, text
) TO service_role;


CREATE OR REPLACE FUNCTION public.fail_paymob_attempt(
  p_attempt_id uuid,
  p_user_id uuid,
  p_reason text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_attempt public.payment_attempts%ROWTYPE;
BEGIN
  SELECT * INTO v_attempt
  FROM public.payment_attempts
  WHERE id = p_attempt_id
    AND user_id = p_user_id
    AND provider = 'paymob';

  IF NOT FOUND THEN
    RETURN jsonb_build_object('updated', false);
  END IF;

  -- Order first, then attempt.
  PERFORM 1 FROM public.orders WHERE id = v_attempt.order_id FOR UPDATE;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('updated', false);
  END IF;

  UPDATE public.payment_attempts
  SET status = 'failed',
      failure_reason = left(
        coalesce(nullif(btrim(p_reason), ''), 'Payment could not be started'),
        500
      ),
      updated_at = now(),
      completed_at = now()
  WHERE id = p_attempt_id
    AND provider = 'paymob'
    AND status = 'created'
  RETURNING * INTO v_attempt;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('updated', false);
  END IF;

  UPDATE public.orders
  SET payment_status = 'failed',
      updated_at = now()
  WHERE id = v_attempt.order_id
    AND payment_status NOT IN ('paid', 'refund_pending', 'refunded')
    AND NOT EXISTS (
      SELECT 1 FROM public.payment_attempts
      WHERE order_id = v_attempt.order_id
        AND id <> v_attempt.id
        AND status IN ('created', 'pending', 'unknown', 'succeeded')
    );

  RETURN jsonb_build_object(
    'updated', true,
    'attempt_id', v_attempt.id,
    'order_id', v_attempt.order_id,
    'status', v_attempt.status
  );
END;
$$;

REVOKE ALL ON FUNCTION public.fail_paymob_attempt(uuid, uuid, text)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.fail_paymob_attempt(uuid, uuid, text)
  TO service_role;


CREATE OR REPLACE FUNCTION public.mark_paymob_attempt_unknown(
  p_attempt_id uuid,
  p_user_id uuid,
  p_reason text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_attempt public.payment_attempts%ROWTYPE;
BEGIN
  SELECT * INTO v_attempt
  FROM public.payment_attempts
  WHERE id = p_attempt_id
    AND user_id = p_user_id
    AND provider = 'paymob';

  IF NOT FOUND THEN
    RETURN jsonb_build_object('updated', false);
  END IF;

  PERFORM 1 FROM public.orders WHERE id = v_attempt.order_id FOR UPDATE;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('updated', false);
  END IF;

  UPDATE public.payment_attempts
  SET status = 'unknown',
      unknown_since = now(),
      failure_reason = left(
        coalesce(
          nullif(btrim(p_reason), ''),
          'Paymob did not confirm whether the payment started'
        ),
        500
      ),
      updated_at = now()
  WHERE id = p_attempt_id
    AND provider = 'paymob'
    AND status IN ('created', 'pending')
  RETURNING * INTO v_attempt;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('updated', false);
  END IF;

  UPDATE public.orders
  SET payment_status = 'pending',
      updated_at = now()
  WHERE id = v_attempt.order_id
    AND payment_status NOT IN ('paid', 'refund_pending', 'refunded');

  RETURN jsonb_build_object(
    'updated', true,
    'attempt_id', v_attempt.id,
    'order_id', v_attempt.order_id,
    'status', v_attempt.status
  );
END;
$$;

REVOKE ALL ON FUNCTION public.mark_paymob_attempt_unknown(uuid, uuid, text)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.mark_paymob_attempt_unknown(uuid, uuid, text)
  TO service_role;


CREATE OR REPLACE FUNCTION public.resolve_paymob_attempt(
  p_attempt_id uuid,
  p_outcome text,
  p_note text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_attempt public.payment_attempts%ROWTYPE;
  v_outcome text := lower(btrim(coalesce(p_outcome, '')));
BEGIN
  IF v_outcome NOT IN ('failed', 'expired') THEN
    RAISE EXCEPTION 'reconciliation outcome must be failed or expired'
      USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_attempt
  FROM public.payment_attempts
  WHERE id = p_attempt_id
    AND provider = 'paymob';

  IF NOT FOUND THEN
    RAISE EXCEPTION 'payment attempt not found'
      USING ERRCODE = 'P0002';
  END IF;

  PERFORM 1 FROM public.orders WHERE id = v_attempt.order_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'order not found'
      USING ERRCODE = 'P0002';
  END IF;

  UPDATE public.payment_attempts
  SET status = v_outcome,
      failure_reason = left(
        'Manually reconciled: '
          || coalesce(nullif(btrim(p_note), ''), 'no Paymob charge found'),
        500
      ),
      unknown_since = NULL,
      updated_at = now(),
      completed_at = now()
  WHERE id = p_attempt_id
    AND provider = 'paymob'
    AND status = 'unknown'
  RETURNING * INTO v_attempt;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'payment attempt is not awaiting reconciliation'
      USING ERRCODE = 'P0001';
  END IF;

  UPDATE public.orders
  SET payment_status = 'failed',
      updated_at = now()
  WHERE id = v_attempt.order_id
    AND payment_status NOT IN ('paid', 'refund_pending', 'refunded')
    AND NOT EXISTS (
      SELECT 1 FROM public.payment_attempts
      WHERE order_id = v_attempt.order_id
        AND id <> v_attempt.id
        AND status IN ('created', 'pending', 'unknown', 'succeeded')
    );

  RETURN jsonb_build_object(
    'updated', true,
    'attempt_id', v_attempt.id,
    'order_id', v_attempt.order_id,
    'status', v_attempt.status
  );
END;
$$;

REVOKE ALL ON FUNCTION public.resolve_paymob_attempt(uuid, text, text)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.resolve_paymob_attempt(uuid, text, text)
  TO service_role;


-- Replay-safe Paymob settlement. Both correlation paths are provider-scoped,
-- including the UUID fallback, so a Paymob callback can never settle a Kashier
-- attempt. No method filter is applied: historical (paymob, wallet) rows must
-- still settle.
CREATE OR REPLACE FUNCTION public.process_paymob_callback(
  p_transaction_id text,
  p_paymob_order_id text,
  p_merchant_order_id text,
  p_event_type text,
  p_success boolean,
  p_pending boolean,
  p_amount_cents bigint,
  p_currency text,
  p_payload jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_attempt public.payment_attempts%ROWTYPE;
  v_order public.orders%ROWTYPE;
  v_event_id bigint;
  v_delivery_count integer;
  v_attempt_id uuid;
  v_order_id uuid;
  v_result text;
  v_duplicate boolean;
BEGIN
  IF p_transaction_id IS NULL OR btrim(p_transaction_id) = '' THEN
    RAISE EXCEPTION 'missing Paymob transaction id'
      USING ERRCODE = '22023';
  END IF;

  -- Refuse a malformed callback instead of turning "no outcome" into a
  -- failure. The Edge Function also validates these fields.
  IF p_success IS NULL AND p_pending IS NULL THEN
    RAISE EXCEPTION 'missing Paymob transaction outcome'
      USING ERRCODE = '22023';
  END IF;

  -- Correlate by the Paymob order id stored at attach time. The merchant
  -- reference (our attempt id) is only a fallback for a callback that arrives
  -- before attach. Neither value is used as a trusted amount.
  IF p_paymob_order_id IS NOT NULL AND btrim(p_paymob_order_id) <> '' THEN
    SELECT id INTO v_attempt_id
    FROM public.payment_attempts
    WHERE paymob_order_id = p_paymob_order_id
      AND provider = 'paymob'
    ORDER BY created_at DESC
    LIMIT 1;
  END IF;

  IF v_attempt_id IS NULL
     AND p_merchant_order_id IS NOT NULL
     AND p_merchant_order_id ~*
       '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' THEN
    SELECT id INTO v_attempt_id
    FROM public.payment_attempts
    WHERE id = p_merchant_order_id::uuid
      AND provider = 'paymob'
      AND (
        paymob_order_id IS NULL
        OR p_paymob_order_id IS NULL
        OR paymob_order_id = p_paymob_order_id
      );
  END IF;

  -- Every delivery is recorded. A repeated transaction id updates the existing
  -- audit row and is processed again: a pending/unknown first delivery must be
  -- allowed to become terminal.
  INSERT INTO public.paymob_webhook_events (
    paymob_transaction_id,
    paymob_order_id,
    attempt_id,
    order_id,
    event_type,
    success,
    pending,
    amount_cents,
    currency,
    payload,
    delivery_count,
    last_received_at
  )
  VALUES (
    p_transaction_id,
    p_paymob_order_id,
    v_attempt_id,
    NULL,
    p_event_type,
    p_success,
    p_pending,
    p_amount_cents,
    p_currency,
    coalesce(p_payload, '{}'::jsonb),
    1,
    now()
  )
  ON CONFLICT (paymob_transaction_id) DO UPDATE
  SET paymob_order_id = coalesce(
        excluded.paymob_order_id,
        public.paymob_webhook_events.paymob_order_id
      ),
      attempt_id = coalesce(
        public.paymob_webhook_events.attempt_id,
        excluded.attempt_id
      ),
      order_id = coalesce(
        public.paymob_webhook_events.order_id,
        excluded.order_id
      ),
      event_type = excluded.event_type,
      success = excluded.success,
      pending = excluded.pending,
      amount_cents = excluded.amount_cents,
      currency = excluded.currency,
      payload = excluded.payload,
      delivery_count =
        public.paymob_webhook_events.delivery_count + 1,
      last_received_at = now(),
      result = NULL
  RETURNING id, delivery_count, attempt_id
  INTO v_event_id, v_delivery_count, v_attempt_id;

  v_duplicate := v_delivery_count > 1;

  IF v_attempt_id IS NULL THEN
    UPDATE public.paymob_webhook_events
    SET result = 'unknown_attempt'
    WHERE id = v_event_id;

    RETURN jsonb_build_object(
      'duplicate', v_duplicate,
      'result', 'unknown_attempt',
      'attempt_id', null,
      'order_id', null
    );
  END IF;

  SELECT order_id INTO v_order_id
  FROM public.payment_attempts
  WHERE id = v_attempt_id
    AND provider = 'paymob';

  IF v_order_id IS NULL THEN
    UPDATE public.paymob_webhook_events
    SET result = 'unknown_attempt'
    WHERE id = v_event_id;

    RETURN jsonb_build_object(
      'duplicate', v_duplicate,
      'result', 'unknown_attempt',
      'attempt_id', v_attempt_id,
      'order_id', null
    );
  END IF;

  -- Same lock order as every lifecycle function: order, then attempt.
  SELECT * INTO v_order
  FROM public.orders
  WHERE id = v_order_id
  FOR UPDATE;

  IF NOT FOUND THEN
    UPDATE public.paymob_webhook_events
    SET result = 'unknown_attempt'
    WHERE id = v_event_id;

    RETURN jsonb_build_object(
      'duplicate', v_duplicate,
      'result', 'unknown_attempt',
      'attempt_id', v_attempt_id,
      'order_id', null
    );
  END IF;

  SELECT * INTO v_attempt
  FROM public.payment_attempts
  WHERE id = v_attempt_id
    AND provider = 'paymob'
  FOR UPDATE;

  IF NOT FOUND OR v_attempt.order_id <> v_order.id THEN
    UPDATE public.paymob_webhook_events
    SET result = 'unknown_attempt'
    WHERE id = v_event_id;

    RETURN jsonb_build_object(
      'duplicate', v_duplicate,
      'result', 'unknown_attempt',
      'attempt_id', v_attempt_id,
      'order_id', v_order.id
    );
  END IF;

  UPDATE public.paymob_webhook_events
  SET order_id = v_order.id,
      attempt_id = v_attempt.id
  WHERE id = v_event_id;

  -- Pending callback: keep/reopen the attempt, but never downgrade a success.
  IF p_pending IS TRUE THEN
    IF v_attempt.status = 'succeeded' THEN
      v_result := 'already_succeeded';
    ELSIF v_attempt.status NOT IN ('created', 'pending', 'unknown') THEN
      -- A delayed pending delivery must not reopen a terminal attempt.
      v_result := 'already_' || v_attempt.status;
    ELSE
      UPDATE public.payment_attempts
      SET status = 'pending',
          paymob_order_id = coalesce(
            paymob_order_id,
            nullif(p_paymob_order_id, '')
          ),
          unknown_since = NULL,
          expires_at = coalesce(
            expires_at,
            now() + interval '55 minutes'
          ),
          failure_reason = NULL,
          updated_at = now()
      WHERE id = v_attempt_id
        AND provider = 'paymob';

      IF v_order.payment_status NOT IN ('paid', 'refund_pending', 'refunded')
         AND v_order.status = 'PENDING'::public.order_status THEN
        UPDATE public.orders
        SET payment_status = 'pending',
            updated_at = now()
        WHERE id = v_order.id;
      END IF;

      v_result := 'pending';
    END IF;

    UPDATE public.paymob_webhook_events
    SET result = v_result
    WHERE id = v_event_id;

    RETURN jsonb_build_object(
      'duplicate', v_duplicate,
      'result', v_result,
      'attempt_id', v_attempt_id,
      'order_id', v_order_id
    );
  END IF;

  -- A terminal callback must match the server-side amount/currency.
  IF p_amount_cents IS DISTINCT FROM v_attempt.amount_cents
     OR upper(coalesce(p_currency, '')) <> v_attempt.currency THEN
    IF v_attempt.status <> 'succeeded' THEN
      UPDATE public.payment_attempts
      SET status = 'disputed',
          failure_reason = 'Amount or currency mismatch in Paymob callback',
          unknown_since = NULL,
          updated_at = now(),
          completed_at = now()
      WHERE id = v_attempt_id
        AND provider = 'paymob';

      IF v_order.payment_status NOT IN ('paid', 'refund_pending', 'refunded')
         AND NOT EXISTS (
           SELECT 1 FROM public.payment_attempts
           WHERE order_id = v_order_id
             AND id <> v_attempt_id
             AND status IN ('created', 'pending', 'unknown', 'succeeded')
         ) THEN
        UPDATE public.orders
        SET payment_status = 'failed',
            updated_at = now()
        WHERE id = v_order_id;
      END IF;
    END IF;

    UPDATE public.paymob_webhook_events
    SET result = 'amount_mismatch'
    WHERE id = v_event_id;

    RETURN jsonb_build_object(
      'duplicate', v_duplicate,
      'result', 'amount_mismatch',
      'attempt_id', v_attempt_id,
      'order_id', v_order_id
    );
  END IF;

  -- Failure callback.
  IF p_success IS NOT TRUE THEN
    IF v_attempt.status = 'disputed' THEN
      v_result := 'disputed';
    ELSIF v_attempt.status = 'succeeded' THEN
      -- A verified success is terminal for this attempt. Repair a missing order
      -- flag if an older deployment left it inconsistent.
      UPDATE public.orders
      SET payment_status = CASE
            WHEN status = 'CANCELED'::public.order_status
              THEN 'refund_pending'
            ELSE 'paid'
          END,
          paid_at = coalesce(paid_at, now()),
          updated_at = now()
      WHERE id = v_order_id
        AND payment_status NOT IN ('paid', 'refund_pending', 'refunded');

      v_result := 'already_succeeded';
    ELSE
      UPDATE public.payment_attempts
      SET status = 'failed',
          failure_reason = 'Paymob reported a failed transaction',
          paymob_order_id = coalesce(
            paymob_order_id,
            nullif(p_paymob_order_id, '')
          ),
          unknown_since = NULL,
          updated_at = now(),
          completed_at = now()
      WHERE id = v_attempt_id
        AND provider = 'paymob';

      IF v_order.payment_status NOT IN ('paid', 'refund_pending', 'refunded')
         AND NOT EXISTS (
           SELECT 1 FROM public.payment_attempts
           WHERE order_id = v_order_id
             AND id <> v_attempt_id
             AND status IN ('created', 'pending', 'unknown', 'succeeded')
         ) THEN
        UPDATE public.orders
        SET payment_status = 'failed',
            updated_at = now()
        WHERE id = v_order_id;
      END IF;

      v_result := 'failed';
    END IF;

    UPDATE public.paymob_webhook_events
    SET result = v_result
    WHERE id = v_event_id;

    RETURN jsonb_build_object(
      'duplicate', v_duplicate,
      'result', v_result,
      'attempt_id', v_attempt_id,
      'order_id', v_order_id
    );
  END IF;

  -- Success callback. A repeated success for the same attempt is idempotent.
  IF v_attempt.status = 'succeeded' THEN
    UPDATE public.orders
    SET payment_status = CASE
          WHEN status = 'CANCELED'::public.order_status
            THEN 'refund_pending'
          ELSE 'paid'
        END,
        paid_at = coalesce(paid_at, now()),
        updated_at = now()
    WHERE id = v_order_id
      AND payment_status NOT IN ('paid', 'refund_pending', 'refunded');

    v_result := 'already_succeeded';
  ELSIF v_order.payment_status IN ('paid', 'refund_pending', 'refunded')
        OR EXISTS (
          SELECT 1 FROM public.payment_attempts
          WHERE order_id = v_order_id
            AND id <> v_attempt_id
            AND status = 'succeeded'
        ) THEN
    -- A second, real charge for an already-paid order. Record it for support;
    -- never mark the order paid twice and never silently discard the callback.
    UPDATE public.payment_attempts
    SET status = 'disputed',
        failure_reason = 'Duplicate payment for an already-paid order',
        paymob_order_id = coalesce(
          paymob_order_id,
          nullif(p_paymob_order_id, '')
        ),
        unknown_since = NULL,
        updated_at = now(),
        completed_at = now()
    WHERE id = v_attempt_id
      AND provider = 'paymob'
      AND status <> 'succeeded';

    v_result := 'duplicate_payment';
  ELSE
    UPDATE public.payment_attempts
    SET status = 'succeeded',
        failure_reason = NULL,
        paymob_order_id = coalesce(
          paymob_order_id,
          nullif(p_paymob_order_id, '')
        ),
        unknown_since = NULL,
        updated_at = now(),
        completed_at = now()
    WHERE id = v_attempt_id
      AND provider = 'paymob';

    -- Close every other live/quarantined *Paymob* attempt. A live Kashier
    -- attempt is deliberately left untouched; its own callback will record a
    -- duplicate/disputed outcome if it also succeeds.
    UPDATE public.payment_attempts
    SET status = 'expired',
        failure_reason = 'Another payment attempt succeeded',
        unknown_since = NULL,
        updated_at = now(),
        completed_at = now()
    WHERE order_id = v_order_id
      AND provider = 'paymob'
      AND id <> v_attempt_id
      AND status IN ('created', 'pending', 'unknown');

    IF v_order.status = 'CANCELED'::public.order_status THEN
      UPDATE public.orders
      SET payment_status = 'refund_pending',
          updated_at = now()
      WHERE id = v_order_id;

      v_result := 'paid_on_canceled_order';
    ELSE
      UPDATE public.orders
      SET payment_status = 'paid',
          paid_at = coalesce(paid_at, now()),
          payment_method = coalesce(v_order.payment_method, v_attempt.method, 'card'),
          updated_at = now()
      WHERE id = v_order_id;

      v_result := 'paid';
    END IF;
  END IF;

  UPDATE public.paymob_webhook_events
  SET result = v_result
  WHERE id = v_event_id;

  RETURN jsonb_build_object(
    'duplicate', v_duplicate,
    'result', v_result,
    'attempt_id', v_attempt_id,
    'order_id', v_order_id
  );
END;
$$;

REVOKE ALL ON FUNCTION public.process_paymob_callback(
  text, text, text, text, boolean, boolean, bigint, text, jsonb
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.process_paymob_callback(
  text, text, text, text, boolean, boolean, bigint, text, jsonb
) TO service_role;


-- -----------------------------------------------------------------------------
-- 5) Kashier lifecycle RPCs
-- -----------------------------------------------------------------------------
-- A blocked response is returned (instead of an exception) when another live or
-- unknown attempt owns the order, so the Edge Function can tell the customer
-- which provider/status is blocking without creating a Kashier attempt.
CREATE OR REPLACE FUNCTION public.begin_kashier_attempt(
  p_order_id uuid,
  p_user_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_order public.orders%ROWTYPE;
  v_attempt public.payment_attempts%ROWTYPE;
  v_block public.payment_attempts%ROWTYPE;
  v_items_total numeric;
  v_amount_cents bigint;
  v_new_attempt_id uuid := gen_random_uuid();
BEGIN
  IF p_order_id IS NULL OR p_user_id IS NULL THEN
    RAISE EXCEPTION 'missing order or user'
      USING ERRCODE = '22023';
  END IF;

  -- Same lock order as every Paymob function: order first.
  SELECT * INTO v_order
  FROM public.orders
  WHERE id = p_order_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'order not found'
      USING ERRCODE = 'P0002';
  END IF;

  IF v_order.user_id <> p_user_id THEN
    RAISE EXCEPTION 'order does not belong to this user'
      USING ERRCODE = '42501';
  END IF;

  IF v_order.status <> 'PENDING'::public.order_status THEN
    RAISE EXCEPTION 'order is not payable'
      USING ERRCODE = '22023';
  END IF;

  -- Kashier is wallet-only in this phase. `IS DISTINCT FROM` also rejects NULL.
  IF v_order.payment_method IS DISTINCT FROM 'wallet' THEN
    RAISE EXCEPTION 'order is not a wallet order'
      USING ERRCODE = '22023';
  END IF;

  IF v_order.payment_status IN ('paid', 'refund_pending', 'refunded')
     OR EXISTS (
       SELECT 1 FROM public.payment_attempts
       WHERE order_id = p_order_id AND status = 'succeeded'
     ) THEN
    RAISE EXCEPTION 'order is already paid'
      USING ERRCODE = '22023';
  END IF;

  -- Unknown and disputed attempts are never auto-expired. They may represent a real
  -- charge, so they must block a new Kashier session until reconciled.
  SELECT * INTO v_block
  FROM public.payment_attempts
  WHERE order_id = p_order_id
    AND status IN ('unknown', 'disputed')
  ORDER BY created_at DESC
  LIMIT 1;

  IF FOUND THEN
    RETURN jsonb_build_object(
      'blocked', true,
      'reason', CASE WHEN v_block.status = 'disputed' THEN 'payment_disputed' ELSE 'payment_outcome_unknown' END,
      'attempt_id', v_block.id,
      'order_id', p_order_id,
      'provider', v_block.provider,
      'method', v_block.method,
      'status', v_block.status,
      'message', CASE WHEN v_block.status = 'disputed' THEN 'A previous payment for this order is disputed and requires reconciliation.' ELSE 'A previous payment for this order is still awaiting confirmation.' END
    );
  END IF;

  -- A Kashier `created` row older than two minutes means the Edge Function died
  -- without recording the provider response. Quarantine deterministic candidate.
  SELECT * INTO v_block
  FROM public.payment_attempts
  WHERE order_id = p_order_id
    AND provider = 'kashier'
    AND status = 'created'
    AND updated_at < now() - interval '2 minutes'
  ORDER BY created_at DESC
  LIMIT 1
  FOR UPDATE;

  IF FOUND THEN
    UPDATE public.payment_attempts
    SET status = 'unknown',
        unknown_since = now(),
        failure_reason = 'Kashier initiation did not complete',
        updated_at = now()
    WHERE id = v_block.id
    RETURNING * INTO v_block;

    UPDATE public.orders
    SET payment_status = 'pending',
        updated_at = now()
    WHERE id = p_order_id
      AND payment_status NOT IN ('paid', 'refund_pending', 'refunded');

    RETURN jsonb_build_object(
      'blocked', true,
      'reason', 'payment_outcome_unknown',
      'attempt_id', v_block.id,
      'order_id', p_order_id,
      'provider', v_block.provider,
      'method', v_block.method,
      'status', v_block.status,
      'message', 'Kashier did not confirm whether the payment started.'
    );
  END IF;

  -- Local session TTL is an assumption, not a documented Kashier contract.
  -- Expiring it locally only releases the one-live index; a late verified
  -- success is still accepted by process_kashier_callback.
  UPDATE public.payment_attempts
  SET status = 'expired',
      failure_reason = 'Kashier checkout session expired',
      updated_at = now(),
      completed_at = now()
  WHERE order_id = p_order_id
    AND provider = 'kashier'
    AND status = 'pending'
    AND coalesce(expires_at, updated_at + interval '55 minutes')
        < now() - interval '5 minutes';

  SELECT * INTO v_attempt
  FROM public.payment_attempts
  WHERE order_id = p_order_id
    AND provider = 'kashier'
    AND status IN ('created', 'pending')
  ORDER BY created_at DESC
  LIMIT 1
  FOR UPDATE;

  IF FOUND THEN
    IF v_attempt.status = 'pending'
       AND v_attempt.checkout_url IS NOT NULL THEN
      UPDATE public.orders
      SET payment_status = 'pending',
          updated_at = now()
      WHERE id = p_order_id
        AND payment_status NOT IN ('paid', 'refund_pending', 'refunded');

      RETURN jsonb_build_object(
        'blocked', false,
        'reused', true,
        'provider', 'kashier',
        'method', 'wallet',
        'attempt_id', v_attempt.id,
        'order_id', v_attempt.order_id,
        'amount_cents', v_attempt.amount_cents,
        'currency', v_attempt.currency,
        'status', v_attempt.status,
        'checkout_url', v_attempt.checkout_url,
        'kashier_order_reference', v_attempt.kashier_order_reference
      );
    END IF;

    -- A `created` row is inside the initiation window. Do not create a second
    -- session; the first request may still be in flight.
    RETURN jsonb_build_object(
      'blocked', true,
      'reason', 'attempt_starting',
      'attempt_id', v_attempt.id,
      'order_id', p_order_id,
      'provider', v_attempt.provider,
      'method', v_attempt.method,
      'status', v_attempt.status,
      'message', 'A Kashier payment is already being started.'
    );
  END IF;

  -- A historical Paymob wallet attempt (or any other provider attempt) that is
  -- still live/unknown blocks a new Kashier attempt. Do not mutate it.
  SELECT * INTO v_block
  FROM public.payment_attempts
  WHERE order_id = p_order_id
    AND provider <> 'kashier'
    AND status IN ('created', 'pending', 'unknown')
  ORDER BY created_at DESC
  LIMIT 1;

  IF FOUND THEN
    RETURN jsonb_build_object(
      'blocked', true,
      'reason', 'existing_attempt_in_progress',
      'attempt_id', v_block.id,
      'order_id', p_order_id,
      'provider', v_block.provider,
      'method', v_block.method,
      'status', v_block.status,
      'message', 'Another payment attempt for this order is already in progress.'
    );
  END IF;

  -- Recompute from the catalog, never from the client-authored order row.
  v_items_total := public.orchid_verify_order_pricing(p_order_id);

  IF v_order.delivery_fee IS DISTINCT FROM public.orchid_delivery_fee()
     OR v_order.service_fee IS DISTINCT FROM public.orchid_service_fee()
     OR v_items_total
        + public.orchid_delivery_fee()
        + public.orchid_service_fee()
        <> v_order.total THEN
    RAISE EXCEPTION 'order total is inconsistent'
      USING ERRCODE = '22023';
  END IF;

  v_amount_cents := round(v_order.total * 100)::bigint;
  IF v_amount_cents <= 0 THEN
    RAISE EXCEPTION 'order total is invalid'
      USING ERRCODE = '22023';
  END IF;

  INSERT INTO public.payment_attempts (
    id,
    order_id,
    user_id,
    provider,
    method,
    status,
    amount_cents,
    currency,
    kashier_order_reference
  )
  VALUES (
    v_new_attempt_id,
    p_order_id,
    p_user_id,
    'kashier',
    'wallet',
    'created',
    v_amount_cents,
    'EGP',
    v_new_attempt_id::text
  )
  RETURNING * INTO v_attempt;

  UPDATE public.orders
  SET payment_status = 'pending',
      updated_at = now()
  WHERE id = p_order_id
    AND payment_status NOT IN ('paid', 'refund_pending', 'refunded');

  RETURN jsonb_build_object(
    'blocked', false,
    'reused', false,
    'provider', 'kashier',
    'method', 'wallet',
    'attempt_id', v_attempt.id,
    'order_id', v_attempt.order_id,
    'amount_cents', v_attempt.amount_cents,
    'currency', v_attempt.currency,
    'status', v_attempt.status,
    'checkout_url', null,
    'kashier_order_reference', v_attempt.kashier_order_reference
  );
END;
$$;

REVOKE ALL ON FUNCTION public.begin_kashier_attempt(uuid, uuid)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.begin_kashier_attempt(uuid, uuid)
  TO service_role;


CREATE OR REPLACE FUNCTION public.attach_kashier_session(
  p_attempt_id uuid,
  p_user_id uuid,
  p_session_id text,
  p_session_url text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_attempt public.payment_attempts%ROWTYPE;
  v_order public.orders%ROWTYPE;
BEGIN
  IF p_session_id IS NULL OR btrim(p_session_id) = ''
     OR p_session_url IS NULL OR btrim(p_session_url) = '' THEN
    RAISE EXCEPTION 'missing Kashier session data'
      USING ERRCODE = '22023';
  END IF;

  IF p_session_url !~* '^https://' THEN
    RAISE EXCEPTION 'Kashier session URL must use https'
      USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_attempt
  FROM public.payment_attempts
  WHERE id = p_attempt_id
    AND user_id = p_user_id
    AND provider = 'kashier';

  IF NOT FOUND THEN
    RAISE EXCEPTION 'payment attempt is not open'
      USING ERRCODE = 'P0001';
  END IF;

  -- Order first, then attempt.
  SELECT * INTO v_order
  FROM public.orders
  WHERE id = v_attempt.order_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'payment attempt is not open'
      USING ERRCODE = 'P0001';
  END IF;

  SELECT * INTO v_attempt
  FROM public.payment_attempts
  WHERE id = p_attempt_id
    AND provider = 'kashier'
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'payment attempt is not open'
      USING ERRCODE = 'P0001';
  END IF;

  IF v_order.payment_status IN ('paid', 'refund_pending', 'refunded')
     OR v_order.status <> 'PENDING'::public.order_status
     OR v_order.payment_method IS DISTINCT FROM 'wallet' THEN
    UPDATE public.payment_attempts
    SET status = 'cancelled',
        failure_reason = 'Order is no longer payable',
        updated_at = now(),
        completed_at = now()
    WHERE id = p_attempt_id
      AND provider = 'kashier'
      AND status = 'created';

    RAISE EXCEPTION 'order is no longer payable'
      USING ERRCODE = '22023';
  END IF;

  IF v_attempt.status = 'unknown' THEN
    RAISE EXCEPTION 'cannot attach a session to an attempt in unknown state'
      USING ERRCODE = '22023';
  END IF;

  IF v_attempt.status <> 'created' THEN
    RAISE EXCEPTION 'payment attempt is not open'
      USING ERRCODE = 'P0001';
  END IF;

  IF v_attempt.kashier_session_id IS NOT NULL
     AND v_attempt.kashier_session_id <> p_session_id THEN
    RAISE EXCEPTION 'payment attempt already has a Kashier session'
      USING ERRCODE = 'P0001';
  END IF;

  UPDATE public.payment_attempts
  SET status = 'pending',
      kashier_session_id = p_session_id,
      checkout_url = p_session_url,
      failure_reason = NULL,
      unknown_since = NULL,
      expires_at = now() + interval '55 minutes',
      updated_at = now()
  WHERE id = p_attempt_id
    AND provider = 'kashier'
    AND status = 'created'
  RETURNING * INTO v_attempt;

  UPDATE public.orders
  SET payment_status = 'pending',
      updated_at = now()
  WHERE id = v_attempt.order_id
    AND payment_status NOT IN ('paid', 'refund_pending', 'refunded');

  RETURN jsonb_build_object(
    'attempt_id', v_attempt.id,
    'order_id', v_attempt.order_id,
    'provider', 'kashier',
    'method', 'wallet',
    'amount_cents', v_attempt.amount_cents,
    'currency', v_attempt.currency,
    'status', v_attempt.status,
    'checkout_url', v_attempt.checkout_url,
    'kashier_order_reference', v_attempt.kashier_order_reference
  );
END;
$$;

REVOKE ALL ON FUNCTION public.attach_kashier_session(
  uuid, uuid, text, text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.attach_kashier_session(
  uuid, uuid, text, text
) TO service_role;


CREATE OR REPLACE FUNCTION public.fail_kashier_attempt(
  p_attempt_id uuid,
  p_user_id uuid,
  p_reason text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_attempt public.payment_attempts%ROWTYPE;
BEGIN
  SELECT * INTO v_attempt
  FROM public.payment_attempts
  WHERE id = p_attempt_id
    AND user_id = p_user_id
    AND provider = 'kashier';

  IF NOT FOUND THEN
    RETURN jsonb_build_object('updated', false);
  END IF;

  PERFORM 1 FROM public.orders WHERE id = v_attempt.order_id FOR UPDATE;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('updated', false);
  END IF;

  UPDATE public.payment_attempts
  SET status = 'failed',
      failure_reason = left(
        coalesce(nullif(btrim(p_reason), ''), 'Kashier payment could not be started'),
        500
      ),
      updated_at = now(),
      completed_at = now()
  WHERE id = p_attempt_id
    AND provider = 'kashier'
    AND status = 'created'
  RETURNING * INTO v_attempt;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('updated', false);
  END IF;

  UPDATE public.orders
  SET payment_status = 'failed',
      updated_at = now()
  WHERE id = v_attempt.order_id
    AND payment_status NOT IN ('paid', 'refund_pending', 'refunded')
    AND NOT EXISTS (
      SELECT 1 FROM public.payment_attempts
      WHERE order_id = v_attempt.order_id
        AND id <> v_attempt.id
        AND status IN ('created', 'pending', 'unknown', 'succeeded')
    );

  RETURN jsonb_build_object(
    'updated', true,
    'attempt_id', v_attempt.id,
    'order_id', v_attempt.order_id,
    'status', v_attempt.status
  );
END;
$$;

REVOKE ALL ON FUNCTION public.fail_kashier_attempt(uuid, uuid, text)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.fail_kashier_attempt(uuid, uuid, text)
  TO service_role;


CREATE OR REPLACE FUNCTION public.mark_kashier_attempt_unknown(
  p_attempt_id uuid,
  p_user_id uuid,
  p_reason text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_attempt public.payment_attempts%ROWTYPE;
BEGIN
  SELECT * INTO v_attempt
  FROM public.payment_attempts
  WHERE id = p_attempt_id
    AND user_id = p_user_id
    AND provider = 'kashier';

  IF NOT FOUND THEN
    RETURN jsonb_build_object('updated', false);
  END IF;

  PERFORM 1 FROM public.orders WHERE id = v_attempt.order_id FOR UPDATE;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('updated', false);
  END IF;

  UPDATE public.payment_attempts
  SET status = 'unknown',
      unknown_since = now(),
      failure_reason = left(
        coalesce(
          nullif(btrim(p_reason), ''),
          'Kashier did not confirm whether the payment started'
        ),
        500
      ),
      updated_at = now()
  WHERE id = p_attempt_id
    AND provider = 'kashier'
    AND status IN ('created', 'pending')
  RETURNING * INTO v_attempt;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('updated', false);
  END IF;

  UPDATE public.orders
  SET payment_status = 'pending',
      updated_at = now()
  WHERE id = v_attempt.order_id
    AND payment_status NOT IN ('paid', 'refund_pending', 'refunded');

  RETURN jsonb_build_object(
    'updated', true,
    'attempt_id', v_attempt.id,
    'order_id', v_attempt.order_id,
    'status', v_attempt.status
  );
END;
$$;

REVOKE ALL ON FUNCTION public.mark_kashier_attempt_unknown(uuid, uuid, text)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.mark_kashier_attempt_unknown(uuid, uuid, text)
  TO service_role;


CREATE OR REPLACE FUNCTION public.resolve_kashier_attempt(
  p_attempt_id uuid,
  p_outcome text,
  p_note text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_attempt public.payment_attempts%ROWTYPE;
  v_outcome text := lower(btrim(coalesce(p_outcome, '')));
BEGIN
  IF v_outcome NOT IN ('failed', 'expired') THEN
    RAISE EXCEPTION 'reconciliation outcome must be failed or expired'
      USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_attempt
  FROM public.payment_attempts
  WHERE id = p_attempt_id
    AND provider = 'kashier';

  IF NOT FOUND THEN
    RAISE EXCEPTION 'payment attempt not found'
      USING ERRCODE = 'P0002';
  END IF;

  PERFORM 1 FROM public.orders WHERE id = v_attempt.order_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'order not found'
      USING ERRCODE = 'P0002';
  END IF;

  UPDATE public.payment_attempts
  SET status = v_outcome,
      failure_reason = left(
        'Manually reconciled: '
          || coalesce(nullif(btrim(p_note), ''), 'no Kashier charge found'),
        500
      ),
      unknown_since = NULL,
      updated_at = now(),
      completed_at = now()
  WHERE id = p_attempt_id
    AND provider = 'kashier'
    AND status = 'unknown'
  RETURNING * INTO v_attempt;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'payment attempt is not awaiting reconciliation'
      USING ERRCODE = 'P0001';
  END IF;

  UPDATE public.orders
  SET payment_status = 'failed',
      updated_at = now()
  WHERE id = v_attempt.order_id
    AND payment_status NOT IN ('paid', 'refund_pending', 'refunded')
    AND NOT EXISTS (
      SELECT 1 FROM public.payment_attempts
      WHERE order_id = v_attempt.order_id
        AND id <> v_attempt.id
        AND status IN ('created', 'pending', 'unknown', 'succeeded')
    );

  RETURN jsonb_build_object(
    'updated', true,
    'attempt_id', v_attempt.id,
    'order_id', v_attempt.order_id,
    'status', v_attempt.status
  );
END;
$$;

REVOKE ALL ON FUNCTION public.resolve_kashier_attempt(uuid, text, text)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.resolve_kashier_attempt(uuid, text, text)
  TO service_role;


-- Replay-safe Kashier settlement.
--
-- Fail-closed rules:
-- * Correlation is provider-scoped. A Paymob UUID is never considered.
-- * A SUCCESS callback is only settled when the Edge Function supplied a
--   normalised amount (p_amount_cents) and the method is `wallet`.
-- * Unknown statuses are recorded but never mutate the attempt or order.
-- * A second success for an already-paid order becomes `disputed`, never a
--   second `paid_at`.
CREATE OR REPLACE FUNCTION public.process_kashier_callback(
  p_transaction_id text,
  p_merchant_order_id text,
  p_kashier_order_id text,
  p_status text,
  p_method text,
  p_amount_cents bigint,
  p_amount_raw text,
  p_currency text,
  p_event_type text,
  p_payload jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_attempt public.payment_attempts%ROWTYPE;
  v_order public.orders%ROWTYPE;
  v_event_id bigint;
  v_delivery_count integer;
  v_attempt_id uuid;
  v_order_id uuid;
  v_result text;
  v_duplicate boolean;
  v_status text := upper(btrim(coalesce(p_status, '')));
  v_method text := lower(btrim(coalesce(p_method, '')));
BEGIN
  IF p_transaction_id IS NULL OR btrim(p_transaction_id) = '' THEN
    RAISE EXCEPTION 'missing Kashier transaction id'
      USING ERRCODE = '22023';
  END IF;

  IF v_status = '' THEN
    RAISE EXCEPTION 'missing Kashier transaction status'
      USING ERRCODE = '22023';
  END IF;

  -- The merchant order reference is the stable attempt UUID set by
  -- begin_kashier_attempt. Correlate on it first, then on Kashier's order id,
  -- and finally on the UUID itself. Every path is provider-scoped.
  IF p_merchant_order_id IS NOT NULL AND btrim(p_merchant_order_id) <> '' THEN
    SELECT id INTO v_attempt_id
    FROM public.payment_attempts
    WHERE provider = 'kashier'
      AND kashier_order_reference = p_merchant_order_id
    ORDER BY created_at DESC
    LIMIT 1;
  END IF;

  IF v_attempt_id IS NULL
     AND p_kashier_order_id IS NOT NULL
     AND btrim(p_kashier_order_id) <> '' THEN
    SELECT id INTO v_attempt_id
    FROM public.payment_attempts
    WHERE provider = 'kashier'
      AND kashier_order_id = p_kashier_order_id
    ORDER BY created_at DESC
    LIMIT 1;
  END IF;

  IF v_attempt_id IS NULL
     AND p_merchant_order_id IS NOT NULL
     AND p_merchant_order_id ~*
       '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' THEN
    SELECT id INTO v_attempt_id
    FROM public.payment_attempts
    WHERE id = p_merchant_order_id::uuid
      AND provider = 'kashier';
  END IF;

  INSERT INTO public.kashier_webhook_events (
    kashier_transaction_id,
    kashier_status,
    kashier_event,
    merchant_order_id,
    kashier_order_id,
    attempt_id,
    method,
    success,
    pending,
    amount_raw,
    amount_cents,
    currency,
    payload,
    delivery_count,
    last_received_at
  )
  VALUES (
    left(p_transaction_id, 200),
    left(v_status, 50),
    left(p_event_type, 100),
    left(p_merchant_order_id, 200),
    left(p_kashier_order_id, 200),
    v_attempt_id,
    left(v_method, 50),
    v_status = 'SUCCESS',
    v_status = 'PENDING',
    left(p_amount_raw, 50),
    p_amount_cents,
    left(p_currency, 10),
    coalesce(p_payload, '{}'::jsonb),
    1,
    now()
  )
  ON CONFLICT (kashier_transaction_id, kashier_status) DO UPDATE
  SET kashier_event = excluded.kashier_event,
      merchant_order_id = coalesce(
        excluded.merchant_order_id,
        public.kashier_webhook_events.merchant_order_id
      ),
      kashier_order_id = coalesce(
        excluded.kashier_order_id,
        public.kashier_webhook_events.kashier_order_id
      ),
      attempt_id = coalesce(
        public.kashier_webhook_events.attempt_id,
        excluded.attempt_id
      ),
      method = excluded.method,
      success = excluded.success,
      pending = excluded.pending,
      amount_raw = excluded.amount_raw,
      amount_cents = excluded.amount_cents,
      currency = excluded.currency,
      payload = excluded.payload,
      delivery_count =
        public.kashier_webhook_events.delivery_count + 1,
      last_received_at = now(),
      result = NULL
  RETURNING id, delivery_count, attempt_id
  INTO v_event_id, v_delivery_count, v_attempt_id;

  v_duplicate := v_delivery_count > 1;

  IF v_attempt_id IS NULL THEN
    UPDATE public.kashier_webhook_events
    SET result = 'unknown_attempt'
    WHERE id = v_event_id;

    RETURN jsonb_build_object(
      'duplicate', v_duplicate,
      'result', 'unknown_attempt',
      'attempt_id', null,
      'order_id', null
    );
  END IF;

  SELECT order_id INTO v_order_id
  FROM public.payment_attempts
  WHERE id = v_attempt_id
    AND provider = 'kashier';

  IF v_order_id IS NULL THEN
    UPDATE public.kashier_webhook_events
    SET result = 'unknown_attempt'
    WHERE id = v_event_id;

    RETURN jsonb_build_object(
      'duplicate', v_duplicate,
      'result', 'unknown_attempt',
      'attempt_id', v_attempt_id,
      'order_id', null
    );
  END IF;

  -- Same lock order as every lifecycle function: order, then attempt.
  SELECT * INTO v_order
  FROM public.orders
  WHERE id = v_order_id
  FOR UPDATE;

  IF NOT FOUND THEN
    UPDATE public.kashier_webhook_events
    SET result = 'unknown_attempt'
    WHERE id = v_event_id;

    RETURN jsonb_build_object(
      'duplicate', v_duplicate,
      'result', 'unknown_attempt',
      'attempt_id', v_attempt_id,
      'order_id', null
    );
  END IF;

  SELECT * INTO v_attempt
  FROM public.payment_attempts
  WHERE id = v_attempt_id
    AND provider = 'kashier'
  FOR UPDATE;

  IF NOT FOUND OR v_attempt.order_id <> v_order.id THEN
    UPDATE public.kashier_webhook_events
    SET result = 'unknown_attempt'
    WHERE id = v_event_id;

    RETURN jsonb_build_object(
      'duplicate', v_duplicate,
      'result', 'unknown_attempt',
      'attempt_id', v_attempt_id,
      'order_id', v_order.id
    );
  END IF;

  -- Correlation through Kashier Order ID or UUID identifies candidate attempt.
  -- Before proceeding or settling, require a non-empty merchant reference that
  -- exactly matches the stored kashier_order_reference.
  IF p_merchant_order_id IS NULL OR btrim(p_merchant_order_id) = '' THEN
    UPDATE public.kashier_webhook_events
    SET result = 'merchant_order_missing',
        order_id = v_order.id,
        attempt_id = v_attempt.id
    WHERE id = v_event_id;

    RETURN jsonb_build_object(
      'duplicate', v_duplicate,
      'result', 'merchant_order_missing',
      'attempt_id', v_attempt_id,
      'order_id', v_order_id
    );
  END IF;

  IF v_attempt.kashier_order_reference IS NULL
     OR btrim(p_merchant_order_id) <> v_attempt.kashier_order_reference THEN
    UPDATE public.kashier_webhook_events
    SET result = 'merchant_order_mismatch',
        order_id = v_order.id,
        attempt_id = v_attempt.id
    WHERE id = v_event_id;

    RETURN jsonb_build_object(
      'duplicate', v_duplicate,
      'result', 'merchant_order_mismatch',
      'attempt_id', v_attempt_id,
      'order_id', v_order_id
    );
  END IF;

  UPDATE public.kashier_webhook_events
  SET order_id = v_order.id,
      attempt_id = v_attempt.id
  WHERE id = v_event_id;

  -- Store the provider identifiers only after the event was linked to the
  -- correct Kashier attempt. Never overwrite an already-recorded non-empty
  -- transaction id.
  UPDATE public.payment_attempts
  SET kashier_order_id = coalesce(
        kashier_order_id,
        nullif(left(p_kashier_order_id, 200), '')
      ),
      kashier_transaction_id = CASE
        WHEN kashier_transaction_id IS NULL AND v_status = 'SUCCESS'
          THEN nullif(left(p_transaction_id, 200), '')
        ELSE kashier_transaction_id
      END
  WHERE id = v_attempt_id
    AND provider = 'kashier';

  SELECT * INTO v_attempt
  FROM public.payment_attempts
  WHERE id = v_attempt_id
    AND provider = 'kashier';

  -- Pending callback: keep/reopen the attempt, but never downgrade a success.
  IF v_status = 'PENDING' THEN
    IF v_attempt.status = 'succeeded' THEN
      v_result := 'already_succeeded';
    ELSIF v_attempt.status NOT IN ('created', 'pending', 'unknown') THEN
      v_result := 'already_' || v_attempt.status;
    ELSE
      UPDATE public.payment_attempts
      SET status = 'pending',
          unknown_since = NULL,
          expires_at = coalesce(
            expires_at,
            now() + interval '55 minutes'
          ),
          failure_reason = NULL,
          updated_at = now()
      WHERE id = v_attempt_id
        AND provider = 'kashier';

      IF v_order.payment_status NOT IN ('paid', 'refund_pending', 'refunded')
         AND v_order.status = 'PENDING'::public.order_status THEN
        UPDATE public.orders
        SET payment_status = 'pending',
            updated_at = now()
        WHERE id = v_order.id;
      END IF;

      v_result := 'pending';
    END IF;

    UPDATE public.kashier_webhook_events
    SET result = v_result
    WHERE id = v_event_id;

    RETURN jsonb_build_object(
      'duplicate', v_duplicate,
      'result', v_result,
      'attempt_id', v_attempt_id,
      'order_id', v_order_id
    );
  END IF;

  -- Failure callback. No amount validation: a failed attempt never settles.
  IF v_status = 'FAILURE' THEN
    IF v_attempt.status = 'disputed' THEN
      v_result := 'disputed';
    ELSIF v_attempt.status = 'succeeded' THEN
      UPDATE public.orders
      SET payment_status = CASE
            WHEN status = 'CANCELED'::public.order_status
              THEN 'refund_pending'
            ELSE 'paid'
          END,
          paid_at = coalesce(paid_at, now()),
          updated_at = now()
      WHERE id = v_order_id
        AND payment_status NOT IN ('paid', 'refund_pending', 'refunded');

      v_result := 'already_succeeded';
    ELSIF v_attempt.status = 'unknown' THEN
      v_result := 'unknown_preserved';
    ELSIF EXISTS (
      SELECT 1 FROM public.kashier_webhook_events
      WHERE attempt_id = v_attempt.id AND success = true
    ) OR (v_attempt.kashier_transaction_id IS NOT NULL AND v_attempt.kashier_transaction_id <> left(p_transaction_id, 200)) THEN
      v_result := 'unknown_preserved';
    ELSE
      UPDATE public.payment_attempts
      SET status = 'failed',
          failure_reason = 'Kashier reported a failed transaction',
          unknown_since = NULL,
          updated_at = now(),
          completed_at = now()
      WHERE id = v_attempt_id
        AND provider = 'kashier';

      IF v_order.payment_status NOT IN ('paid', 'refund_pending', 'refunded')
         AND NOT EXISTS (
           SELECT 1 FROM public.payment_attempts
           WHERE order_id = v_order_id
             AND id <> v_attempt_id
             AND status IN ('created', 'pending', 'unknown', 'succeeded', 'disputed')
         ) THEN
        UPDATE public.orders
        SET payment_status = 'failed',
            updated_at = now()
        WHERE id = v_order_id;
      END IF;

      v_result := 'failed';
    END IF;

    UPDATE public.kashier_webhook_events
    SET result = v_result
    WHERE id = v_event_id;

    RETURN jsonb_build_object(
      'duplicate', v_duplicate,
      'result', v_result,
      'attempt_id', v_attempt_id,
      'order_id', v_order_id
    );
  END IF;

  -- Any other status is a contract change. Record it and do not settle.
  IF v_status <> 'SUCCESS' THEN
    UPDATE public.kashier_webhook_events
    SET result = 'unhandled_status'
    WHERE id = v_event_id;

    RETURN jsonb_build_object(
      'duplicate', v_duplicate,
      'result', 'unhandled_status',
      'attempt_id', v_attempt_id,
      'order_id', v_order_id
    );
  END IF;

  -- SUCCESS. A repeated success for the same attempt is idempotent. A different
  -- successful transaction id on the same merchant order reference is a second
  -- real charge: record it as duplicate_payment without touching the settled
  -- attempt or paying the order twice.
  IF v_attempt.kashier_transaction_id IS NOT NULL
     AND v_attempt.kashier_transaction_id <> left(p_transaction_id, 200) THEN
    v_result := 'duplicate_payment';

    UPDATE public.kashier_webhook_events
    SET result = v_result
    WHERE id = v_event_id;

    RETURN jsonb_build_object(
      'duplicate', v_duplicate,
      'result', v_result,
      'attempt_id', v_attempt_id,
      'order_id', v_order_id
    );
  END IF;

  IF v_attempt.status = 'succeeded' THEN
    UPDATE public.orders
    SET payment_status = CASE
          WHEN status = 'CANCELED'::public.order_status
            THEN 'refund_pending'
          ELSE 'paid'
        END,
        paid_at = coalesce(paid_at, now()),
        updated_at = now()
    WHERE id = v_order_id
      AND payment_status NOT IN ('paid', 'refund_pending', 'refunded');

    v_result := 'already_succeeded';

    UPDATE public.kashier_webhook_events
    SET result = v_result
    WHERE id = v_event_id;

    RETURN jsonb_build_object(
      'duplicate', v_duplicate,
      'result', v_result,
      'attempt_id', v_attempt_id,
      'order_id', v_order_id
    );
  END IF;

  -- A wallet attempt may only be settled by a wallet payment. In Kashier test
  -- mode the hosted checkout can offer card even when allowedMethods=wallet,
  -- so this gate is required for sandbox safety as well. Quarantine the
  -- attempt as unknown (not merely disputed) so a second chargeable session
  -- cannot be opened while a real non-wallet charge exists.
  IF v_method IS DISTINCT FROM 'wallet' THEN
    UPDATE public.payment_attempts
    SET status = 'unknown',
        failure_reason = 'Kashier returned a successful non-wallet payment',
        unknown_since = coalesce(unknown_since, now()),
        updated_at = now(),
        completed_at = NULL
    WHERE id = v_attempt_id
      AND provider = 'kashier'
      AND status NOT IN ('succeeded', 'disputed');

    UPDATE public.orders
    SET payment_status = 'pending',
        updated_at = now()
    WHERE id = v_order_id
      AND payment_status NOT IN ('paid', 'refund_pending', 'refunded');

    UPDATE public.kashier_webhook_events
    SET result = 'method_mismatch'
    WHERE id = v_event_id;

    RETURN jsonb_build_object(
      'duplicate', v_duplicate,
      'result', 'method_mismatch',
      'attempt_id', v_attempt_id,
      'order_id', v_order_id
    );
  END IF;

  -- Amount unit is unresolved in Phase 1. A NULL normalised amount is never
  -- treated as a settlement. Quarantine the attempt so no second session can be
  -- opened while a real success exists; the event can be replayed after the
  -- unit is verified.
  IF p_amount_cents IS NULL THEN
    UPDATE public.payment_attempts
    SET status = 'unknown',
        failure_reason = 'Kashier success received before the amount unit was verified',
        unknown_since = coalesce(unknown_since, now()),
        updated_at = now(),
        completed_at = NULL
    WHERE id = v_attempt_id
      AND provider = 'kashier'
      AND status NOT IN ('succeeded', 'disputed');

    UPDATE public.orders
    SET payment_status = 'pending',
        updated_at = now()
    WHERE id = v_order_id
      AND payment_status NOT IN ('paid', 'refund_pending', 'refunded');

    UPDATE public.kashier_webhook_events
    SET result = 'amount_unverified'
    WHERE id = v_event_id;

    RETURN jsonb_build_object(
      'duplicate', v_duplicate,
      'result', 'amount_unverified',
      'attempt_id', v_attempt_id,
      'order_id', v_order_id
    );
  END IF;

  IF p_amount_cents <= 0
     OR p_amount_cents IS DISTINCT FROM v_attempt.amount_cents
     OR upper(coalesce(p_currency, '')) <> v_attempt.currency THEN
    UPDATE public.payment_attempts
    SET status = 'disputed',
        failure_reason = 'Amount or currency mismatch in Kashier callback',
        unknown_since = NULL,
        updated_at = now(),
        completed_at = now()
    WHERE id = v_attempt_id
      AND provider = 'kashier'
      AND status <> 'succeeded';

    UPDATE public.orders
    SET payment_status = 'pending',
        updated_at = now()
    WHERE id = v_order_id
      AND payment_status NOT IN ('paid', 'refund_pending', 'refunded');

    UPDATE public.kashier_webhook_events
    SET result = 'amount_mismatch'
    WHERE id = v_event_id;

    RETURN jsonb_build_object(
      'duplicate', v_duplicate,
      'result', 'amount_mismatch',
      'attempt_id', v_attempt_id,
      'order_id', v_order_id
    );
  END IF;

  IF v_order.payment_status IN ('paid', 'refund_pending', 'refunded')
     OR EXISTS (
       SELECT 1 FROM public.payment_attempts
       WHERE order_id = v_order_id
         AND id <> v_attempt_id
         AND status = 'succeeded'
     ) THEN
    -- A second, real charge for an already-paid order. Record it for support;
    -- never mark the order paid twice.
    UPDATE public.payment_attempts
    SET status = 'disputed',
        failure_reason = 'Duplicate payment for an already-paid order',
        kashier_transaction_id = left(p_transaction_id, 200),
        unknown_since = NULL,
        updated_at = now(),
        completed_at = now()
    WHERE id = v_attempt_id
      AND provider = 'kashier'
      AND status <> 'succeeded';

    v_result := 'duplicate_payment';
  ELSE
    UPDATE public.payment_attempts
    SET status = 'succeeded',
        failure_reason = NULL,
        kashier_transaction_id = left(p_transaction_id, 200),
        unknown_since = NULL,
        updated_at = now(),
        completed_at = now()
    WHERE id = v_attempt_id
      AND provider = 'kashier';

    -- Close every other live/quarantined *Kashier* attempt. A live Paymob
    -- attempt is deliberately left untouched; its own callback will record a
    -- duplicate/disputed outcome if it also succeeds.
    UPDATE public.payment_attempts
    SET status = 'expired',
        failure_reason = 'Another payment attempt succeeded',
        unknown_since = NULL,
        updated_at = now(),
        completed_at = now()
    WHERE order_id = v_order_id
      AND provider = 'kashier'
      AND id <> v_attempt_id
      AND status IN ('created', 'pending', 'unknown');

    IF v_order.status = 'CANCELED'::public.order_status THEN
      UPDATE public.orders
      SET payment_status = 'refund_pending',
          updated_at = now()
      WHERE id = v_order_id;

      v_result := 'paid_on_canceled_order';
    ELSE
      UPDATE public.orders
      SET payment_status = 'paid',
          paid_at = coalesce(paid_at, now()),
          payment_method = 'wallet',
          updated_at = now()
      WHERE id = v_order_id;

      v_result := 'paid';
    END IF;
  END IF;

  UPDATE public.kashier_webhook_events
  SET result = v_result
  WHERE id = v_event_id;

  RETURN jsonb_build_object(
    'duplicate', v_duplicate,
    'result', v_result,
    'attempt_id', v_attempt_id,
    'order_id', v_order_id
  );
END;
$$;

REVOKE ALL ON FUNCTION public.process_kashier_callback(
  text, text, text, text, text, bigint, text, text, text, jsonb
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.process_kashier_callback(
  text, text, text, text, text, bigint, text, text, text, jsonb
) TO service_role;


-- -----------------------------------------------------------------------------
-- 6) Re-assert the server-only grant
-- -----------------------------------------------------------------------------
-- service_role is server-only and already has table-level access from
-- 20261028000000_paymob_payments.sql. Re-assert it so this migration remains
-- correct if that grant was removed. anon/authenticated keep only their
-- column-level SELECT grant and never see checkout_url or the new Kashier
-- identifier columns.
GRANT ALL ON TABLE public.payment_attempts TO service_role;
