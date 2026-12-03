-- =============================================================================
-- Phase 1.2: Kashier payment safety hardening.
--
-- Forward-only migration. It follows 20261119000000_kashier_wallet.sql and does
-- not edit any previously applied migration.
--
-- What this migration fixes
-- -------------------------
-- A. Durable, append-only webhook delivery history and an operator replay RPC
--    that cannot overwrite the original payload.
-- B. `unknown` is immutable against ordinary PENDING, FAILURE, amount/currency
--    mismatch, and attach-session transitions. Only a fully verified SUCCESS
--    settlement or an explicit operator reconciliation can resolve it.
-- C. A transaction FAILURE no longer terminates the attempt. A local TTL no
--    longer releases the one-live lock. Only a documented terminal-unpaid
--    provider session status (FAILED / EXPIRED / ABANDONED / REJECTED), or an
--    operator reconciliation, can release it.
-- D. Database statement/lock timeouts below Kashier's 30-second webhook limit.
-- E. Orders cannot be deleted while a Kashier attempt may still represent a
--    real provider-side charge.
--
-- Provider contract used here
-- ---------------------------
-- Verified from the official Kashier OpenAPI contract available locally:
--   * GET  /v3/payment/sessions/{sessionId}/payment
--     Returns `{ message, data: { status, merchantOrderId, amount, currency } }`.
--     Session status is one of CREATED, OPENED, PENDING, ABANDONED, PAID,
--     FAILED, EXPIRED, AUTHORIZED, REFUNDED, PARTIALLY_REFUNDED,
--     REFUND_PENDING, VOIDED, REVERSED, REJECTED.
--   * PATCH /v3/payment/sessions/{sessionId}
--     Abandons a session. A 200 response contains the updated session document
--     with `status = ABANDONED`. It does not undo a payment that already
--     reached a final state.
--   * Create session `expireAt` is a required future ISO 8601 timestamp.
--   * `maxFailureAttempts` is the maximum number of payment attempts. A
--     transaction FAILURE is therefore NOT a session termination.
--
-- Still intentionally fail-closed
-- -------------------------------
-- The webhook amount unit remains unverified. SUCCESS events are quarantined
-- with `processing_state = 'quarantined'` and can be replayed only after an
-- operator supplies an explicit unit. `KASHIER_WEBHOOK_AMOUNT_UNIT` stays null.
-- =============================================================================


-- -----------------------------------------------------------------------------
-- 1) Attempt audit columns
-- -----------------------------------------------------------------------------
ALTER TABLE public.payment_attempts
  ADD COLUMN IF NOT EXISTS provider_expire_at timestamptz,
  ADD COLUMN IF NOT EXISTS kashier_session_status text,
  ADD COLUMN IF NOT EXISTS kashier_session_status_at timestamptz,
  ADD COLUMN IF NOT EXISTS kashier_session_status_source text,
  ADD COLUMN IF NOT EXISTS kashier_session_terminal_at timestamptz,
  ADD COLUMN IF NOT EXISTS kashier_session_terminal_status text,
  ADD COLUMN IF NOT EXISTS kashier_failure_count integer NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS last_kashier_failure_at timestamptz,
  ADD COLUMN IF NOT EXISTS reconciled_at timestamptz,
  ADD COLUMN IF NOT EXISTS reconciled_by text;

ALTER TABLE public.payment_attempts
  DROP CONSTRAINT IF EXISTS payment_attempts_kashier_failure_count_check;
ALTER TABLE public.payment_attempts
  ADD CONSTRAINT payment_attempts_kashier_failure_count_check
  CHECK (kashier_failure_count >= 0);

CREATE INDEX IF NOT EXISTS payment_attempts_kashier_unconfirmed_idx
  ON public.payment_attempts (order_id, created_at DESC)
  WHERE provider = 'kashier'
    AND status IN ('failed', 'expired', 'cancelled')
    AND kashier_session_id IS NOT NULL
    AND kashier_session_terminal_at IS NULL;

-- Keep the column-level grants from 20261028000000 intact: authenticated users
-- must never see the new provider-audit columns. service_role already has ALL.


-- -----------------------------------------------------------------------------
-- 2) Webhook event state and delivery audit
-- -----------------------------------------------------------------------------
ALTER TABLE public.kashier_webhook_events
  ADD COLUMN IF NOT EXISTS processing_state text NOT NULL DEFAULT 'received',
  ADD COLUMN IF NOT EXISTS quarantine_reason text,
  ADD COLUMN IF NOT EXISTS settled_at timestamptz,
  ADD COLUMN IF NOT EXISTS settled_transaction_id text,
  ADD COLUMN IF NOT EXISTS amount_unit text,
  ADD COLUMN IF NOT EXISTS amount_unit_verified_at timestamptz,
  ADD COLUMN IF NOT EXISTS amount_unit_verified_by text,
  ADD COLUMN IF NOT EXISTS replay_count integer NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS last_replayed_at timestamptz,
  ADD COLUMN IF NOT EXISTS last_replayed_by text,
  ADD COLUMN IF NOT EXISTS signature_verified boolean NOT NULL DEFAULT false;

ALTER TABLE public.kashier_webhook_events
  DROP CONSTRAINT IF EXISTS kashier_webhook_events_processing_state_check;
ALTER TABLE public.kashier_webhook_events
  ADD CONSTRAINT kashier_webhook_events_processing_state_check
  CHECK (
    processing_state IN (
      'received',
      'processed',
      'quarantined',
      'settled',
      'review_required',
      'rejected'
    )
  );

ALTER TABLE public.kashier_webhook_events
  DROP CONSTRAINT IF EXISTS kashier_webhook_events_amount_unit_check;
ALTER TABLE public.kashier_webhook_events
  ADD CONSTRAINT kashier_webhook_events_amount_unit_check
  CHECK (amount_unit IS NULL OR amount_unit IN ('major', 'minor'));

ALTER TABLE public.kashier_webhook_events
  DROP CONSTRAINT IF EXISTS kashier_webhook_events_replay_count_check;
ALTER TABLE public.kashier_webhook_events
  ADD CONSTRAINT kashier_webhook_events_replay_count_check
  CHECK (replay_count >= 0);

-- Phase 1 events could only be written by the Edge Function after signature
-- verification. Mark them verified so the replay RPC can operate on them.
UPDATE public.kashier_webhook_events
SET signature_verified = true
WHERE signature_verified = false;

-- Backfill a processing state for any Phase 1 event. This never changes the
-- original payload or amount fields.
UPDATE public.kashier_webhook_events
SET processing_state = CASE
      WHEN result = 'amount_unverified' THEN 'quarantined'
      WHEN result IN ('paid', 'already_succeeded') THEN 'settled'
      WHEN result IS NULL THEN 'received'
      WHEN result IN (
        'unknown_attempt',
        'merchant_order_mismatch',
        'method_mismatch',
        'amount_mismatch',
        'duplicate_payment',
        'paid_on_canceled_order',
        'unhandled_status'
      ) THEN 'review_required'
      ELSE 'processed'
    END,
    settled_at = CASE
      WHEN result IN ('paid', 'already_succeeded')
        THEN coalesce(settled_at, last_received_at, received_at)
      ELSE settled_at
    END,
    settled_transaction_id = CASE
      WHEN result IN ('paid', 'already_succeeded')
        THEN coalesce(settled_transaction_id, kashier_transaction_id)
      ELSE settled_transaction_id
    END
WHERE processing_state = 'received';

CREATE INDEX IF NOT EXISTS kashier_webhook_events_state_idx
  ON public.kashier_webhook_events (processing_state, received_at DESC);

CREATE INDEX IF NOT EXISTS kashier_webhook_events_txn_idx
  ON public.kashier_webhook_events (kashier_transaction_id, kashier_status);

-- Append-only delivery log. Every verified delivery gets a row. Duplicate
-- deliveries and replays add rows; no existing row is ever rewritten except for
-- its own processing outcome and HTTP acknowledgement.
CREATE TABLE IF NOT EXISTS public.kashier_webhook_deliveries (
  id bigint GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
  event_id bigint NOT NULL
    REFERENCES public.kashier_webhook_events (id) ON DELETE RESTRICT,
  delivery_number integer NOT NULL CHECK (delivery_number > 0),
  delivery_kind text NOT NULL DEFAULT 'webhook'
    CHECK (delivery_kind IN ('webhook', 'replay')),
  kashier_transaction_id text NOT NULL,
  kashier_status text NOT NULL,
  merchant_order_id text,
  kashier_order_id text,
  method text,
  raw_payload jsonb NOT NULL,
  payload_hash text NOT NULL,
  received_at timestamptz NOT NULL DEFAULT now(),
  signature_verified boolean NOT NULL,
  amount_raw text,
  amount_unit text,
  amount_cents bigint,
  currency text,
  processing_state text NOT NULL DEFAULT 'received'
    CHECK (
      processing_state IN (
        'received',
        'processed',
        'quarantined',
        'settled',
        'review_required',
        'rejected'
      )
    ),
  processing_result text,
  http_status integer,
  actor text,
  replay_of_delivery_id bigint
    REFERENCES public.kashier_webhook_deliveries (id) ON DELETE RESTRICT,
  notes text,
  UNIQUE (event_id, delivery_number),
  CHECK (amount_unit IS NULL OR amount_unit IN ('major', 'minor')),
  CHECK (amount_cents IS NULL OR amount_cents > 0)
);

CREATE INDEX IF NOT EXISTS kashier_webhook_deliveries_event_idx
  ON public.kashier_webhook_deliveries (event_id, delivery_number DESC);

CREATE INDEX IF NOT EXISTS kashier_webhook_deliveries_txn_idx
  ON public.kashier_webhook_deliveries
    (kashier_transaction_id, kashier_status, received_at DESC);

CREATE INDEX IF NOT EXISTS kashier_webhook_deliveries_state_idx
  ON public.kashier_webhook_deliveries
    (processing_state, received_at DESC);

ALTER TABLE public.kashier_webhook_deliveries ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.kashier_webhook_deliveries
  FROM PUBLIC, anon, authenticated;
GRANT ALL ON TABLE public.kashier_webhook_deliveries TO service_role;
GRANT USAGE, SELECT ON SEQUENCE public.kashier_webhook_deliveries_id_seq
  TO service_role;

-- Preserve the payload of every Phase 1 event as its first delivery. The old
-- event row may already have been overwritten by a duplicate; this is the best
-- remaining snapshot and future deliveries will be append-only.
INSERT INTO public.kashier_webhook_deliveries (
  event_id,
  delivery_number,
  delivery_kind,
  kashier_transaction_id,
  kashier_status,
  merchant_order_id,
  kashier_order_id,
  method,
  raw_payload,
  payload_hash,
  received_at,
  signature_verified,
  amount_raw,
  amount_unit,
  amount_cents,
  currency,
  processing_state,
  processing_result,
  http_status,
  notes
)
SELECT
  e.id,
  1,
  'webhook',
  e.kashier_transaction_id,
  e.kashier_status,
  e.merchant_order_id,
  e.kashier_order_id,
  e.method,
  coalesce(e.payload, '{}'::jsonb),
  md5(coalesce(e.payload, '{}'::jsonb)::text),
  e.received_at,
  true,
  e.amount_raw,
  e.amount_unit,
  e.amount_cents,
  e.currency,
  e.processing_state,
  e.result,
  CASE
    WHEN e.result IN ('paid', 'already_succeeded', 'pending', 'failed',
                      'transaction_failed_session_open', 'disputed') THEN 200
    WHEN e.result IN ('unknown_attempt', 'amount_unverified',
                      'merchant_order_mismatch', 'method_mismatch',
                      'amount_mismatch', 'duplicate_payment',
                      'paid_on_canceled_order', 'unhandled_status') THEN 200
    ELSE NULL
  END,
  'backfilled from kashier_webhook_events'
FROM public.kashier_webhook_events e
ON CONFLICT (event_id, delivery_number) DO NOTHING;


-- -----------------------------------------------------------------------------
-- 3) Amount-unit normalisation shared by callback and replay
-- -----------------------------------------------------------------------------
-- Returns NULL for an unsupported unit, malformed value, zero/negative amount,
-- or a value that cannot be represented safely as bigint cents. The caller must
-- treat NULL as "do not settle".
CREATE OR REPLACE FUNCTION public.kashier_normalize_amount_cents(
  p_amount_raw text,
  p_amount_unit text
)
RETURNS bigint
LANGUAGE plpgsql
IMMUTABLE
SET search_path = public, pg_temp
AS $$
DECLARE
  v_raw text := btrim(coalesce(p_amount_raw, ''));
  v_unit text := lower(btrim(coalesce(p_amount_unit, '')));
  v_numeric numeric;
BEGIN
  IF v_raw = '' OR v_unit NOT IN ('major', 'minor') THEN
    RETURN NULL;
  END IF;

  IF v_unit = 'minor' THEN
    IF v_raw !~ '^[0-9]+$' THEN
      RETURN NULL;
    END IF;
    v_numeric := v_raw::numeric;
  ELSE
    IF v_raw !~ '^[0-9]+(\.[0-9]{1,2})?$' THEN
      RETURN NULL;
    END IF;
    v_numeric := round(v_raw::numeric * 100);
  END IF;

  IF v_numeric <= 0 OR v_numeric > 9007199254740991 THEN
    RETURN NULL;
  END IF;

  RETURN v_numeric::bigint;
EXCEPTION
  WHEN OTHERS THEN
    RETURN NULL;
END;
$$;

REVOKE ALL ON FUNCTION public.kashier_normalize_amount_cents(text, text)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.kashier_normalize_amount_cents(text, text)
  TO service_role;


-- -----------------------------------------------------------------------------
-- 4) Event result/state helper
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.kashier_apply_event_result(
  p_event_id bigint,
  p_result text,
  p_processing_state text,
  p_quarantine_reason text,
  p_transaction_id text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
SET statement_timeout = '20s'
SET lock_timeout = '5s'
AS $$
BEGIN
  IF p_processing_state NOT IN (
    'received', 'processed', 'quarantined', 'settled', 'review_required',
    'rejected'
  ) THEN
    RAISE EXCEPTION 'invalid Kashier event processing state'
      USING ERRCODE = '22023';
  END IF;

  UPDATE public.kashier_webhook_events
  SET result = CASE
        WHEN processing_state = 'settled' THEN result
        ELSE left(p_result, 100)
      END,
      processing_state = CASE
        WHEN processing_state = 'settled' THEN processing_state
        ELSE p_processing_state
      END,
      quarantine_reason = CASE
        WHEN processing_state = 'settled' THEN quarantine_reason
        ELSE left(p_quarantine_reason, 500)
      END,
      settled_at = CASE
        WHEN p_processing_state = 'settled'
          THEN coalesce(settled_at, now())
        ELSE settled_at
      END,
      settled_transaction_id = CASE
        WHEN p_processing_state = 'settled'
          THEN coalesce(settled_transaction_id, left(p_transaction_id, 200))
        ELSE settled_transaction_id
      END
  WHERE id = p_event_id;
END;
$$;

REVOKE ALL ON FUNCTION public.kashier_apply_event_result(
  bigint, text, text, text, text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.kashier_apply_event_result(
  bigint, text, text, text, text
) TO service_role;


-- -----------------------------------------------------------------------------
-- 5) Shared verified-SUCCESS settlement
-- -----------------------------------------------------------------------------
-- This is the single settlement implementation used by both the webhook and
-- replay. Callers must have already verified the signature and the amount unit.
-- The function never settles twice and never pays an order twice.
CREATE OR REPLACE FUNCTION public.kashier_settle_success_core(
  p_attempt_id uuid,
  p_transaction_id text,
  p_amount_cents bigint,
  p_currency text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
SET statement_timeout = '20s'
SET lock_timeout = '5s'
AS $$
DECLARE
  v_order public.orders%ROWTYPE;
  v_attempt public.payment_attempts%ROWTYPE;
  v_order_id uuid;
  v_result text;
BEGIN
  IF p_attempt_id IS NULL OR p_transaction_id IS NULL
     OR btrim(p_transaction_id) = '' THEN
    RAISE EXCEPTION 'missing Kashier settlement identity'
      USING ERRCODE = '22023';
  END IF;

  IF p_amount_cents IS NULL OR p_amount_cents <= 0 THEN
    RAISE EXCEPTION 'invalid Kashier settlement amount'
      USING ERRCODE = '22023';
  END IF;

  SELECT order_id INTO v_order_id
  FROM public.payment_attempts
  WHERE id = p_attempt_id
    AND provider = 'kashier';

  IF v_order_id IS NULL THEN
    RETURN jsonb_build_object(
      'result', 'unknown_attempt',
      'attempt_id', null,
      'order_id', null
    );
  END IF;

  -- Same lock order as every lifecycle function: order, then attempt.
  SELECT * INTO v_order
  FROM public.orders
  WHERE id = v_order_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RETURN jsonb_build_object(
      'result', 'unknown_attempt',
      'attempt_id', p_attempt_id,
      'order_id', null
    );
  END IF;

  SELECT * INTO v_attempt
  FROM public.payment_attempts
  WHERE id = p_attempt_id
    AND provider = 'kashier'
  FOR UPDATE;

  IF NOT FOUND OR v_attempt.order_id <> v_order.id THEN
    RETURN jsonb_build_object(
      'result', 'unknown_attempt',
      'attempt_id', p_attempt_id,
      'order_id', v_order.id
    );
  END IF;

  IF upper(coalesce(p_currency, '')) <> v_attempt.currency THEN
    RETURN jsonb_build_object(
      'result', 'amount_mismatch',
      'attempt_id', v_attempt.id,
      'order_id', v_order.id
    );
  END IF;

  IF p_amount_cents IS DISTINCT FROM v_attempt.amount_cents THEN
    RETURN jsonb_build_object(
      'result', 'amount_mismatch',
      'attempt_id', v_attempt.id,
      'order_id', v_order.id
    );
  END IF;

  -- A repeated success for the same attempt is idempotent. A different
  -- successful transaction on the same attempt is a second real charge.
  -- Never overwrite an already recorded transaction ID or settle a different ID.
  IF v_attempt.kashier_transaction_id IS NOT NULL
     AND v_attempt.kashier_transaction_id <> left(p_transaction_id, 200) THEN
    RETURN jsonb_build_object(
      'result', 'duplicate_payment',
      'attempt_id', v_attempt.id,
      'order_id', v_order.id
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
    WHERE id = v_order.id
      AND payment_status NOT IN ('paid', 'refund_pending', 'refunded');

    v_result := 'already_succeeded';

    RETURN jsonb_build_object(
      'result', v_result,
      'attempt_id', v_attempt.id,
      'order_id', v_order.id
    );
  END IF;

  IF v_attempt.status = 'disputed' THEN
    RETURN jsonb_build_object(
      'result', 'disputed',
      'attempt_id', v_attempt.id,
      'order_id', v_order.id
    );
  END IF;

  IF v_order.payment_status IN ('paid', 'refund_pending', 'refunded')
     OR EXISTS (
       SELECT 1
       FROM public.payment_attempts
       WHERE order_id = v_order.id
         AND id <> v_attempt.id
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
    WHERE id = v_attempt.id
      AND provider = 'kashier'
      AND status <> 'succeeded';

    RETURN jsonb_build_object(
      'result', 'duplicate_payment',
      'attempt_id', v_attempt.id,
      'order_id', v_order.id
    );
  END IF;

  UPDATE public.payment_attempts
  SET status = 'succeeded',
      failure_reason = NULL,
      kashier_transaction_id = left(p_transaction_id, 200),
      unknown_since = NULL,
      updated_at = now(),
      completed_at = now()
  WHERE id = v_attempt.id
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
  WHERE order_id = v_order.id
    AND provider = 'kashier'
    AND id <> v_attempt.id
    AND status IN ('created', 'pending', 'unknown');

  IF v_order.status = 'CANCELED'::public.order_status THEN
    UPDATE public.orders
    SET payment_status = 'refund_pending',
        updated_at = now()
    WHERE id = v_order.id;

    v_result := 'paid_on_canceled_order';
  ELSE
    UPDATE public.orders
    SET payment_status = 'paid',
        paid_at = coalesce(paid_at, now()),
        payment_method = 'wallet',
        updated_at = now()
    WHERE id = v_order.id;

    v_result := 'paid';
  END IF;

  RETURN jsonb_build_object(
    'result', v_result,
    'attempt_id', v_attempt.id,
    'order_id', v_order.id
  );
END;
$$;

REVOKE ALL ON FUNCTION public.kashier_settle_success_core(
  uuid, text, bigint, text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.kashier_settle_success_core(
  uuid, text, bigint, text
) TO service_role;


-- -----------------------------------------------------------------------------
-- 6) Provider session observation
-- -----------------------------------------------------------------------------
-- Called by the Edge Function after it has called the documented provider
-- verification and/or abandon endpoint. The database only releases the
-- one-live lock for the documented terminal-unpaid statuses. An `unknown`
-- attempt is never auto-resolved here.
CREATE OR REPLACE FUNCTION public.record_kashier_session_status(
  p_attempt_id uuid,
  p_provider_status text,
  p_observed_at timestamptz,
  p_expire_at timestamptz,
  p_merchant_order_id text,
  p_amount_raw text,
  p_currency text,
  p_source text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
SET statement_timeout = '20s'
SET lock_timeout = '5s'
AS $$
DECLARE
  v_order public.orders%ROWTYPE;
  v_attempt public.payment_attempts%ROWTYPE;
  v_status text := upper(btrim(coalesce(p_provider_status, '')));
  v_source text := left(btrim(coalesce(p_source, 'provider_verification')), 100);
  v_outcome text;
  v_released boolean := false;
  v_terminal_status text;
  v_new_status text;
BEGIN
  IF p_attempt_id IS NULL OR v_status = '' THEN
    RAISE EXCEPTION 'missing Kashier session observation'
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

  SELECT * INTO v_order
  FROM public.orders
  WHERE id = v_attempt.order_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'order not found'
      USING ERRCODE = 'P0002';
  END IF;

  SELECT * INTO v_attempt
  FROM public.payment_attempts
  WHERE id = p_attempt_id
    AND provider = 'kashier'
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'payment attempt not found'
      USING ERRCODE = 'P0002';
  END IF;

  -- Always store the observation for audit. This does not change the attempt
  -- status unless the provider status is a documented terminal-unpaid state and
  -- the attempt is still created/pending.
  UPDATE public.payment_attempts
  SET kashier_session_status = left(v_status, 50),
      kashier_session_status_at = coalesce(p_observed_at, now()),
      kashier_session_status_source = v_source,
      provider_expire_at = coalesce(p_expire_at, provider_expire_at),
      updated_at = now()
  WHERE id = v_attempt.id
    AND provider = 'kashier';

  IF v_attempt.status IN ('succeeded', 'disputed') THEN
    RETURN jsonb_build_object(
      'updated', true,
      'released', false,
      'outcome', 'already_terminal',
      'attempt_id', v_attempt.id,
      'order_id', v_attempt.order_id,
      'attempt_status', v_attempt.status
    );
  END IF;

  IF v_attempt.status = 'unknown' THEN
    RETURN jsonb_build_object(
      'updated', true,
      'released', false,
      'outcome', 'unknown_preserved',
      'attempt_id', v_attempt.id,
      'order_id', v_attempt.order_id,
      'attempt_status', v_attempt.status
    );
  END IF;

  -- Documented terminal-unpaid session states. A transaction FAILURE is not in
  -- this list: it is an attempt outcome, not a session outcome.
  IF v_status IN ('FAILED', 'EXPIRED', 'ABANDONED', 'REJECTED') THEN
    v_terminal_status := v_status;
    v_new_status := CASE
      WHEN v_status IN ('FAILED', 'REJECTED') THEN 'failed'
      ELSE 'expired'
    END;

    UPDATE public.payment_attempts
    SET status = v_new_status,
        failure_reason = left(
          'Kashier session confirmed ' || v_status || ' by ' || v_source,
          500
        ),
        unknown_since = NULL,
        kashier_session_terminal_at = now(),
        kashier_session_terminal_status = v_terminal_status,
        updated_at = now(),
        completed_at = now()
    WHERE id = v_attempt.id
      AND provider = 'kashier'
      AND status IN ('created', 'pending');

    IF NOT FOUND THEN
      RETURN jsonb_build_object(
        'updated', false,
        'released', false,
        'outcome', 'not_open',
        'attempt_id', v_attempt.id,
        'order_id', v_attempt.order_id,
        'attempt_status', v_attempt.status
      );
    END IF;

    UPDATE public.orders
    SET payment_status = 'failed',
        updated_at = now()
    WHERE id = v_attempt.order_id
      AND payment_status NOT IN ('paid', 'refund_pending', 'refunded')
      AND NOT EXISTS (
        SELECT 1
        FROM public.payment_attempts
        WHERE order_id = v_attempt.order_id
          AND id <> v_attempt.id
          AND status IN ('created', 'pending', 'unknown', 'succeeded')
      );

    RETURN jsonb_build_object(
      'updated', true,
      'released', true,
      'outcome', 'released_terminal_unpaid',
      'attempt_id', v_attempt.id,
      'order_id', v_attempt.order_id,
      'attempt_status', v_new_status,
      'provider_status', v_status
    );
  END IF;

  -- These statuses mean money moved or was reserved. Do not settle from a
  -- session read: a verified webhook or an explicit operator is still required.
  IF v_status IN (
    'PAID', 'AUTHORIZED', 'REFUNDED', 'PARTIALLY_REFUNDED',
    'REFUND_PENDING', 'VOIDED', 'REVERSED'
  ) THEN
    v_outcome := 'provider_money_moved';

    IF v_attempt.status IN ('created', 'pending') THEN
      UPDATE public.payment_attempts
      SET status = 'unknown',
          failure_reason = left(
            'Kashier session reported ' || v_status
              || '; reconciliation is required',
            500
          ),
          unknown_since = coalesce(unknown_since, now()),
          updated_at = now(),
          completed_at = NULL
      WHERE id = v_attempt.id
        AND provider = 'kashier'
        AND status IN ('created', 'pending');

      UPDATE public.orders
      SET payment_status = 'pending',
          updated_at = now()
      WHERE id = v_attempt.order_id
        AND payment_status NOT IN ('paid', 'refund_pending', 'refunded');
    END IF;

    RETURN jsonb_build_object(
      'updated', true,
      'released', false,
      'outcome', v_outcome,
      'attempt_id', v_attempt.id,
      'order_id', v_attempt.order_id,
      'attempt_status', 'unknown',
      'provider_status', v_status
    );
  END IF;

  -- CREATED / OPENED / PENDING are not terminal. Keep the lock and let the Edge
  -- Function attempt a documented abandon, then observe the result.
  IF v_status IN ('CREATED', 'OPENED', 'PENDING') THEN
    RETURN jsonb_build_object(
      'updated', true,
      'released', false,
      'outcome', 'still_open',
      'attempt_id', v_attempt.id,
      'order_id', v_attempt.order_id,
      'attempt_status', v_attempt.status,
      'provider_status', v_status
    );
  END IF;

  -- Unrecognised, NOT_FOUND, UNREACHABLE, AMBIGUOUS: fail closed.
  IF v_attempt.status IN ('created', 'pending') THEN
    UPDATE public.payment_attempts
    SET status = 'unknown',
        failure_reason = left(
          'Kashier session could not be verified (' || v_status || ')',
          500
        ),
        unknown_since = coalesce(unknown_since, now()),
        updated_at = now(),
        completed_at = NULL
    WHERE id = v_attempt.id
      AND provider = 'kashier'
      AND status IN ('created', 'pending');

    UPDATE public.orders
    SET payment_status = 'pending',
        updated_at = now()
    WHERE id = v_attempt.order_id
      AND payment_status NOT IN ('paid', 'refund_pending', 'refunded');
  END IF;

  RETURN jsonb_build_object(
    'updated', true,
    'released', false,
    'outcome', 'quarantined',
    'attempt_id', v_attempt.id,
    'order_id', v_attempt.order_id,
    'attempt_status', 'unknown',
    'provider_status', v_status
  );
END;
$$;

REVOKE ALL ON FUNCTION public.record_kashier_session_status(
  uuid, text, timestamptz, timestamptz, text, text, text, text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.record_kashier_session_status(
  uuid, text, timestamptz, timestamptz, text, text, text, text
) TO service_role;


-- -----------------------------------------------------------------------------
-- 7) begin_kashier_attempt: never release a lock on a local TTL
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.begin_kashier_attempt(
  p_order_id uuid,
  p_user_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
SET statement_timeout = '20s'
SET lock_timeout = '5s'
AS $$
DECLARE
  v_order public.orders%ROWTYPE;
  v_attempt public.payment_attempts%ROWTYPE;
  v_block public.payment_attempts%ROWTYPE;
  v_items_total numeric;
  v_amount_cents bigint;
  v_new_attempt_id uuid := gen_random_uuid();
  v_provider_expire_at timestamptz;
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

  -- Unknown and disputed attempts are never auto-expired and never downgraded.
  -- They may represent a real charge, so they must block a new session until
  -- an operator reconciles them or a fully verified SUCCESS settles them.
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
      'session_id', v_block.kashier_session_id,
      'provider_expire_at', v_block.provider_expire_at,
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
      'session_id', v_block.kashier_session_id,
      'provider_expire_at', v_block.provider_expire_at,
      'message', 'Kashier did not confirm whether the payment started.'
    );
  END IF;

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
      v_provider_expire_at := v_attempt.provider_expire_at;

      -- A local TTL is an assumption, not a provider contract. Reuse the
      -- existing session while the provider expiry is still in the future. If
      -- the local window has passed, ask the Edge Function to verify or abandon
      -- the provider session instead of releasing the lock.
      IF v_provider_expire_at IS NOT NULL
         AND v_provider_expire_at > now() THEN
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
          'kashier_order_reference', v_attempt.kashier_order_reference,
          'session_id', v_attempt.kashier_session_id,
          'provider_expire_at', v_attempt.provider_expire_at
        );
      END IF;

      -- Legacy rows attached before provider_expire_at was stored: keep the old
      -- 55-minute conservative window, but only while it is still in the future.
      IF v_provider_expire_at IS NULL
         AND coalesce(
               v_attempt.expires_at,
               v_attempt.updated_at + interval '55 minutes'
             ) > now() THEN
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
          'kashier_order_reference', v_attempt.kashier_order_reference,
          'session_id', v_attempt.kashier_session_id,
          'provider_expire_at', v_attempt.provider_expire_at
        );
      END IF;

      RETURN jsonb_build_object(
        'blocked', true,
        'reason', 'provider_session_verification_required',
        'attempt_id', v_attempt.id,
        'order_id', p_order_id,
        'provider', v_attempt.provider,
        'method', v_attempt.method,
        'status', v_attempt.status,
        'session_id', v_attempt.kashier_session_id,
        'provider_expire_at', v_attempt.provider_expire_at,
        'message', 'The previous Kashier session must be verified before a new one can start.'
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
      'session_id', v_attempt.kashier_session_id,
      'provider_expire_at', v_attempt.provider_expire_at,
      'message', 'A Kashier payment is already being started.'
    );
  END IF;

  -- Legacy Phase 1 rows may have been marked failed/expired/cancelled by a
  -- transaction FAILURE or a local TTL without provider confirmation. They are
  -- not in the one-live index, but they must still block a new session until the
  -- provider session is confirmed terminal or abandoned.
  SELECT * INTO v_block
  FROM public.payment_attempts
  WHERE order_id = p_order_id
    AND provider = 'kashier'
    AND status IN ('failed', 'expired', 'cancelled')
    AND kashier_session_id IS NOT NULL
    AND kashier_session_terminal_at IS NULL
    AND reconciled_at IS NULL
  ORDER BY created_at DESC
  LIMIT 1;

  IF FOUND THEN
    RETURN jsonb_build_object(
      'blocked', true,
      'reason', 'provider_session_verification_required',
      'attempt_id', v_block.id,
      'order_id', p_order_id,
      'provider', v_block.provider,
      'method', v_block.method,
      'status', v_block.status,
      'session_id', v_block.kashier_session_id,
      'provider_expire_at', v_block.provider_expire_at,
      'message', 'A previous Kashier session has not been confirmed terminal.'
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
      'session_id', null,
      'provider_expire_at', null,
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
    'kashier_order_reference', v_attempt.kashier_order_reference,
    'session_id', null,
    'provider_expire_at', null
  );
END;
$$;

REVOKE ALL ON FUNCTION public.begin_kashier_attempt(uuid, uuid)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.begin_kashier_attempt(uuid, uuid)
  TO service_role;


-- -----------------------------------------------------------------------------
-- 8) attach_kashier_session: immutable unknown + exact provider expireAt
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.attach_kashier_session_internal(
  p_attempt_id uuid,
  p_user_id uuid,
  p_session_id text,
  p_session_url text,
  p_provider_expire_at timestamptz
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
SET statement_timeout = '20s'
SET lock_timeout = '5s'
AS $$
DECLARE
  v_attempt public.payment_attempts%ROWTYPE;
  v_order public.orders%ROWTYPE;
  v_expire_at timestamptz := coalesce(
    p_provider_expire_at,
    now() + interval '55 minutes'
  );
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

  IF v_expire_at <= now() THEN
    RAISE EXCEPTION 'Kashier session expiry must be in the future'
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

  -- Unknown is immutable. Attaching a session must never downgrade it.
  IF v_attempt.status = 'unknown' THEN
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
      provider_expire_at = v_expire_at,
      expires_at = v_expire_at,
      updated_at = now()
  WHERE id = p_attempt_id
    AND provider = 'kashier'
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
    'kashier_order_reference', v_attempt.kashier_order_reference,
    'session_id', v_attempt.kashier_session_id,
    'provider_expire_at', v_attempt.provider_expire_at
  );
END;
$$;

REVOKE ALL ON FUNCTION public.attach_kashier_session_internal(
  uuid, uuid, text, text, timestamptz
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.attach_kashier_session_internal(
  uuid, uuid, text, text, timestamptz
) TO service_role;

-- Backwards-compatible 4-argument wrapper used by any already-deployed caller.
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
BEGIN
  RETURN public.attach_kashier_session_internal(
    p_attempt_id,
    p_user_id,
    p_session_id,
    p_session_url,
    null
  );
END;
$$;

REVOKE ALL ON FUNCTION public.attach_kashier_session(
  uuid, uuid, text, text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.attach_kashier_session(
  uuid, uuid, text, text
) TO service_role;

CREATE OR REPLACE FUNCTION public.attach_kashier_session_v2(
  p_attempt_id uuid,
  p_user_id uuid,
  p_session_id text,
  p_session_url text,
  p_provider_expire_at timestamptz
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  RETURN public.attach_kashier_session_internal(
    p_attempt_id,
    p_user_id,
    p_session_id,
    p_session_url,
    p_provider_expire_at
  );
END;
$$;

REVOKE ALL ON FUNCTION public.attach_kashier_session_v2(
  uuid, uuid, text, text, timestamptz
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.attach_kashier_session_v2(
  uuid, uuid, text, text, timestamptz
) TO service_role;


-- -----------------------------------------------------------------------------
-- 9) Explicit operator reconciliation with audit
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.resolve_kashier_attempt(
  p_attempt_id uuid,
  p_outcome text,
  p_note text,
  p_actor text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
SET statement_timeout = '20s'
SET lock_timeout = '5s'
AS $$
DECLARE
  v_attempt public.payment_attempts%ROWTYPE;
  v_outcome text := lower(btrim(coalesce(p_outcome, '')));
  v_note text := btrim(coalesce(p_note, ''));
  v_actor text := left(btrim(coalesce(p_actor, '')), 200);
BEGIN
  IF v_outcome NOT IN ('failed', 'expired') THEN
    RAISE EXCEPTION 'reconciliation outcome must be failed or expired'
      USING ERRCODE = '22023';
  END IF;

  IF v_actor = '' THEN
    RAISE EXCEPTION 'reconciliation actor is required'
      USING ERRCODE = '22023';
  END IF;

  IF v_note = '' THEN
    RAISE EXCEPTION 'reconciliation evidence note is required'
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
      failure_reason = left('Manually reconciled: ' || v_note, 500),
      unknown_since = NULL,
      reconciled_at = now(),
      reconciled_by = v_actor,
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
    'status', v_attempt.status,
    'reconciled_by', v_attempt.reconciled_by,
    'reconciled_at', v_attempt.reconciled_at
  );
END;
$$;

REVOKE ALL ON FUNCTION public.resolve_kashier_attempt(
  uuid, text, text, text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.resolve_kashier_attempt(
  uuid, text, text, text
) TO service_role;

-- Backwards-compatible 3-argument wrapper. The actor is recorded explicitly as
-- `service_role`; new operational tooling should use the 4-argument form.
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
BEGIN
  RETURN public.resolve_kashier_attempt(
    p_attempt_id,
    p_outcome,
    p_note,
    'service_role'
  );
END;
$$;

REVOKE ALL ON FUNCTION public.resolve_kashier_attempt(uuid, text, text)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.resolve_kashier_attempt(uuid, text, text)
  TO service_role;


-- -----------------------------------------------------------------------------
-- 10) process_kashier_callback: append-only deliveries, immutable unknown
-- -----------------------------------------------------------------------------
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
SET statement_timeout = '20s'
SET lock_timeout = '5s'
AS $$
DECLARE
  v_order public.orders%ROWTYPE;
  v_attempt public.payment_attempts%ROWTYPE;
  v_event_id bigint;
  v_delivery_id bigint;
  v_delivery_number integer;
  v_attempt_id uuid;
  v_order_id uuid;
  v_result text;
  v_state text;
  v_reason text;
  v_ack integer;
  v_duplicate boolean;
  v_transient boolean := false;
  v_cross_provider boolean := false;
  v_core jsonb;
  v_status text := upper(btrim(coalesce(p_status, '')));
  v_method text := lower(btrim(coalesce(p_method, '')));
  v_payload jsonb := coalesce(p_payload, '{}'::jsonb);
  v_hash text;
  v_currency text := upper(btrim(coalesce(p_currency, '')));
BEGIN
  IF p_transaction_id IS NULL OR btrim(p_transaction_id) = '' THEN
    RAISE EXCEPTION 'missing Kashier transaction id'
      USING ERRCODE = '22023';
  END IF;

  IF v_status = '' THEN
    RAISE EXCEPTION 'missing Kashier transaction status'
      USING ERRCODE = '22023';
  END IF;

  v_hash := md5(v_payload::text);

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

    -- A UUID that exists under another provider is permanently uncorrelated,
    -- not a transient race with a not-yet-created Kashier attempt.
    IF v_attempt_id IS NULL THEN
      SELECT true INTO v_cross_provider
      FROM public.payment_attempts
      WHERE id = p_merchant_order_id::uuid;
    END IF;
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
    last_received_at,
    signature_verified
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
    left(v_currency, 10),
    v_payload,
    1,
    now(),
    true
  )
  ON CONFLICT (kashier_transaction_id, kashier_status) DO UPDATE
  SET kashier_event = coalesce(
        excluded.kashier_event,
        public.kashier_webhook_events.kashier_event
      ),
      merchant_order_id = coalesce(
        public.kashier_webhook_events.merchant_order_id,
        excluded.merchant_order_id
      ),
      kashier_order_id = coalesce(
        public.kashier_webhook_events.kashier_order_id,
        excluded.kashier_order_id
      ),
      attempt_id = coalesce(
        public.kashier_webhook_events.attempt_id,
        excluded.attempt_id
      ),
      method = coalesce(
        excluded.method,
        public.kashier_webhook_events.method
      ),
      success = excluded.success,
      pending = excluded.pending,
      -- The original payload and amount are never overwritten. A value missing
      -- from the first delivery may be filled once by a later delivery; the
      -- per-delivery table keeps every exact snapshot.
      amount_raw = coalesce(
        public.kashier_webhook_events.amount_raw,
        excluded.amount_raw
      ),
      amount_cents = coalesce(
        public.kashier_webhook_events.amount_cents,
        excluded.amount_cents
      ),
      currency = coalesce(
        public.kashier_webhook_events.currency,
        excluded.currency
      ),
      payload = public.kashier_webhook_events.payload,
      delivery_count = public.kashier_webhook_events.delivery_count + 1,
      last_received_at = now(),
      signature_verified = true
  RETURNING id, delivery_count, attempt_id
  INTO v_event_id, v_delivery_number, v_attempt_id;

  v_duplicate := v_delivery_number > 1;

  INSERT INTO public.kashier_webhook_deliveries (
    event_id,
    delivery_number,
    delivery_kind,
    kashier_transaction_id,
    kashier_status,
    merchant_order_id,
    kashier_order_id,
    method,
    raw_payload,
    payload_hash,
    received_at,
    signature_verified,
    amount_raw,
    amount_cents,
    currency,
    processing_state,
    processing_result,
    http_status
  )
  VALUES (
    v_event_id,
    v_delivery_number,
    'webhook',
    left(p_transaction_id, 200),
    left(v_status, 50),
    left(p_merchant_order_id, 200),
    left(p_kashier_order_id, 200),
    left(v_method, 50),
    v_payload,
    v_hash,
    now(),
    true,
    left(p_amount_raw, 50),
    p_amount_cents,
    left(v_currency, 10),
    'received',
    'received',
    NULL
  )
  RETURNING id INTO v_delivery_id;

  -- ---------------------------------------------------------------------------
  -- Correlation failed
  -- ---------------------------------------------------------------------------
  IF v_attempt_id IS NULL THEN
    IF v_cross_provider THEN
      v_result := 'uncorrelated_cross_provider';
      v_state := 'review_required';
      v_reason := 'The merchant reference belongs to another payment provider';
      v_ack := 200;
    ELSIF (p_merchant_order_id IS NULL OR btrim(p_merchant_order_id) = '')
          AND (p_kashier_order_id IS NULL OR btrim(p_kashier_order_id) = '') THEN
      v_result := 'uncorrelated_no_reference';
      v_state := 'review_required';
      v_reason := 'No usable Kashier correlation reference was supplied';
      v_ack := 200;
    ELSE
      -- A plausible reference that does not exist yet may be a race with the
      -- create-session request. Kashier retries a non-2xx response. Keep the
      -- event and every delivery; after the retry budget, park it for review.
      IF v_delivery_number <= 10 THEN
        v_result := 'correlation_pending';
        v_state := 'received';
        v_reason := 'Awaiting the matching Kashier attempt row';
        v_ack := 503;
        v_transient := true;
      ELSE
        v_result := 'uncorrelated_retry_exhausted';
        v_state := 'review_required';
        v_reason := 'No matching Kashier attempt after the retry budget';
        v_ack := 200;
      END IF;
    END IF;

    PERFORM public.kashier_apply_event_result(
      v_event_id, v_result, v_state, v_reason, p_transaction_id
    );

    UPDATE public.kashier_webhook_deliveries
    SET processing_state = v_state,
        processing_result = v_result,
        http_status = v_ack,
        notes = v_reason
    WHERE id = v_delivery_id;

    RETURN jsonb_build_object(
      'duplicate', v_duplicate,
      'result', v_result,
      'attempt_id', null,
      'order_id', null,
      'event_id', v_event_id,
      'delivery_id', v_delivery_id,
      'delivery_number', v_delivery_number,
      'ack_status', v_ack,
      'retryable', v_transient,
      'reason', v_reason
    );
  END IF;

  SELECT order_id INTO v_order_id
  FROM public.payment_attempts
  WHERE id = v_attempt_id
    AND provider = 'kashier';

  IF v_order_id IS NULL THEN
    v_result := 'uncorrelated_cross_provider';
    v_state := 'review_required';
    v_reason := 'The correlated attempt is not a Kashier attempt';
    v_ack := 200;

    PERFORM public.kashier_apply_event_result(
      v_event_id, v_result, v_state, v_reason, p_transaction_id
    );

    UPDATE public.kashier_webhook_deliveries
    SET processing_state = v_state,
        processing_result = v_result,
        http_status = v_ack,
        notes = v_reason
    WHERE id = v_delivery_id;

    RETURN jsonb_build_object(
      'duplicate', v_duplicate,
      'result', v_result,
      'attempt_id', v_attempt_id,
      'order_id', null,
      'event_id', v_event_id,
      'delivery_id', v_delivery_id,
      'delivery_number', v_delivery_number,
      'ack_status', v_ack,
      'retryable', false,
      'reason', v_reason
    );
  END IF;

  -- Same lock order as every lifecycle function: order, then attempt.
  SELECT * INTO v_order
  FROM public.orders
  WHERE id = v_order_id
  FOR UPDATE;

  IF NOT FOUND THEN
    v_result := 'uncorrelated_missing_order';
    v_state := 'review_required';
    v_reason := 'The correlated order no longer exists';
    v_ack := 200;

    PERFORM public.kashier_apply_event_result(
      v_event_id, v_result, v_state, v_reason, p_transaction_id
    );

    UPDATE public.kashier_webhook_deliveries
    SET processing_state = v_state,
        processing_result = v_result,
        http_status = v_ack,
        notes = v_reason
    WHERE id = v_delivery_id;

    RETURN jsonb_build_object(
      'duplicate', v_duplicate,
      'result', v_result,
      'attempt_id', v_attempt_id,
      'order_id', null,
      'event_id', v_event_id,
      'delivery_id', v_delivery_id,
      'delivery_number', v_delivery_number,
      'ack_status', v_ack,
      'retryable', false,
      'reason', v_reason
    );
  END IF;

  SELECT * INTO v_attempt
  FROM public.payment_attempts
  WHERE id = v_attempt_id
    AND provider = 'kashier'
  FOR UPDATE;

  IF NOT FOUND OR v_attempt.order_id <> v_order.id THEN
    v_result := 'uncorrelated_attempt_mismatch';
    v_state := 'review_required';
    v_reason := 'The correlated attempt does not belong to the correlated order';
    v_ack := 200;

    PERFORM public.kashier_apply_event_result(
      v_event_id, v_result, v_state, v_reason, p_transaction_id
    );

    UPDATE public.kashier_webhook_deliveries
    SET processing_state = v_state,
        processing_result = v_result,
        http_status = v_ack,
        notes = v_reason
    WHERE id = v_delivery_id;

    RETURN jsonb_build_object(
      'duplicate', v_duplicate,
      'result', v_result,
      'attempt_id', v_attempt_id,
      'order_id', v_order.id,
      'event_id', v_event_id,
      'delivery_id', v_delivery_id,
      'delivery_number', v_delivery_number,
      'ack_status', v_ack,
      'retryable', false,
      'reason', v_reason
    );
  END IF;

  -- Correlation through Kashier Order ID or UUID identifies candidate attempt.
  -- Before proceeding or settling, require a non-empty merchant reference that
  -- exactly matches the stored kashier_order_reference.
  IF p_merchant_order_id IS NULL OR btrim(p_merchant_order_id) = '' THEN
    v_result := 'merchant_order_missing';
    v_state := 'review_required';
    v_reason := 'The callback is missing the merchant order reference';
    v_ack := 200;

    UPDATE public.kashier_webhook_events
    SET order_id = v_order.id,
        attempt_id = v_attempt.id
    WHERE id = v_event_id;

    PERFORM public.kashier_apply_event_result(
      v_event_id, v_result, v_state, v_reason, p_transaction_id
    );

    UPDATE public.kashier_webhook_deliveries
    SET processing_state = v_state,
        processing_result = v_result,
        http_status = v_ack,
        notes = v_reason
    WHERE id = v_delivery_id;

    RETURN jsonb_build_object(
      'duplicate', v_duplicate,
      'result', v_result,
      'attempt_id', v_attempt_id,
      'order_id', v_order_id,
      'event_id', v_event_id,
      'delivery_id', v_delivery_id,
      'delivery_number', v_delivery_number,
      'ack_status', v_ack,
      'retryable', false,
      'reason', v_reason
    );
  END IF;

  IF v_attempt.kashier_order_reference IS NULL
     OR btrim(p_merchant_order_id) <> v_attempt.kashier_order_reference THEN
    v_result := 'merchant_order_mismatch';
    v_state := 'review_required';
    v_reason := 'The merchant order reference contradicts the stored reference';
    v_ack := 200;

    UPDATE public.kashier_webhook_events
    SET order_id = v_order.id,
        attempt_id = v_attempt.id
    WHERE id = v_event_id;

    PERFORM public.kashier_apply_event_result(
      v_event_id, v_result, v_state, v_reason, p_transaction_id
    );

    UPDATE public.kashier_webhook_deliveries
    SET processing_state = v_state,
        processing_result = v_result,
        http_status = v_ack,
        notes = v_reason
    WHERE id = v_delivery_id;

    RETURN jsonb_build_object(
      'duplicate', v_duplicate,
      'result', v_result,
      'attempt_id', v_attempt_id,
      'order_id', v_order_id,
      'event_id', v_event_id,
      'delivery_id', v_delivery_id,
      'delivery_number', v_delivery_number,
      'ack_status', v_ack,
      'retryable', false,
      'reason', v_reason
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

  -- ---------------------------------------------------------------------------
  -- PENDING
  -- ---------------------------------------------------------------------------
  IF v_status = 'PENDING' THEN
    IF v_attempt.status = 'succeeded' THEN
      v_result := 'already_succeeded';
      v_state := 'processed';
    ELSIF v_attempt.status = 'unknown' THEN
      v_result := 'unknown_preserved';
      v_state := 'review_required';
      v_reason := 'A PENDING callback cannot downgrade an unknown attempt';
    ELSIF v_attempt.status = 'disputed' THEN
      v_result := 'disputed';
      v_state := 'processed';
    ELSIF v_attempt.status IN ('created', 'pending') THEN
      UPDATE public.payment_attempts
      SET status = 'pending',
          failure_reason = NULL,
          unknown_since = NULL,
          expires_at = coalesce(
            expires_at,
            provider_expire_at,
            now() + interval '55 minutes'
          ),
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
      v_state := 'processed';
    ELSE
      v_result := 'already_' || v_attempt.status;
      v_state := 'processed';
    END IF;
  -- ---------------------------------------------------------------------------
  -- FAILURE: a transaction outcome, not a session termination
  -- ---------------------------------------------------------------------------
  ELSIF v_status = 'FAILURE' THEN
    IF v_attempt.status = 'unknown' THEN
      v_result := 'unknown_preserved';
      v_state := 'review_required';
      v_reason := 'A FAILURE callback cannot downgrade an unknown attempt';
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
      v_state := 'processed';
    ELSIF v_attempt.status = 'disputed' THEN
      v_result := 'disputed';
      v_state := 'processed';
    ELSIF EXISTS (
      SELECT 1 FROM public.kashier_webhook_events
      WHERE attempt_id = v_attempt.id AND success = true
    ) OR (v_attempt.kashier_transaction_id IS NOT NULL AND v_attempt.kashier_transaction_id <> left(p_transaction_id, 200)) THEN
      v_result := 'unknown_preserved';
      v_state := 'review_required';
      v_reason := 'A FAILURE callback cannot downgrade an attempt with prior SUCCESS evidence';
    ELSIF v_attempt.status IN ('created', 'pending') THEN
      UPDATE public.payment_attempts
      SET kashier_failure_count = kashier_failure_count + 1,
          last_kashier_failure_at = now(),
          failure_reason = 'Kashier transaction failed; the session may still accept another attempt',
          updated_at = now()
      WHERE id = v_attempt_id
        AND provider = 'kashier';

      v_result := 'transaction_failed_session_open';
      v_state := 'processed';
    ELSE
      v_result := 'already_' || v_attempt.status;
      v_state := 'processed';
    END IF;
  -- ---------------------------------------------------------------------------
  -- Unhandled status: record the contract change, never settle
  -- ---------------------------------------------------------------------------
  ELSIF v_status <> 'SUCCESS' THEN
    IF v_attempt.status = 'unknown' THEN
      v_result := 'unknown_preserved';
      v_state := 'review_required';
      v_reason := 'An unhandled status cannot downgrade an unknown attempt';
    ELSE
      v_result := 'unhandled_status';
      v_state := 'review_required';
      v_reason := 'Kashier returned a status outside the documented contract';
    END IF;
  -- ---------------------------------------------------------------------------
  -- SUCCESS
  -- ---------------------------------------------------------------------------
  ELSE
    -- Identity check: if this attempt already recorded a different transaction ID,
    -- do not settle automatically and do not overwrite the original ID.
    IF v_attempt.kashier_transaction_id IS NOT NULL
       AND v_attempt.kashier_transaction_id <> left(p_transaction_id, 200) THEN
      v_result := 'duplicate_payment';
      v_state := 'review_required';
      v_reason := 'A second successful transaction exists for this attempt';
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
      v_state := 'settled';
    ELSIF v_attempt.status = 'disputed' THEN
      v_result := 'disputed';
      v_state := 'review_required';
      v_reason := 'A disputed attempt requires operator reconciliation';
    ELSIF v_method IS DISTINCT FROM 'wallet' THEN
      IF v_attempt.status IN ('created', 'pending') THEN
        UPDATE public.payment_attempts
        SET status = 'unknown',
            failure_reason = 'Kashier returned a successful non-wallet payment',
            unknown_since = coalesce(unknown_since, now()),
            updated_at = now(),
            completed_at = NULL
        WHERE id = v_attempt_id
          AND provider = 'kashier'
          AND status IN ('created', 'pending');

        UPDATE public.orders
        SET payment_status = 'pending',
            updated_at = now()
        WHERE id = v_order_id
          AND payment_status NOT IN ('paid', 'refund_pending', 'refunded');
      END IF;

      v_result := 'method_mismatch';
      v_state := 'review_required';
      v_reason := 'A successful payment did not use the wallet method';
    ELSIF p_amount_cents IS NULL THEN
      IF v_attempt.status IN ('created', 'pending') THEN
        UPDATE public.payment_attempts
        SET status = 'unknown',
            failure_reason = 'Kashier success received before the amount unit was verified',
            unknown_since = coalesce(unknown_since, now()),
            updated_at = now(),
            completed_at = NULL
        WHERE id = v_attempt_id
          AND provider = 'kashier'
          AND status IN ('created', 'pending');

        UPDATE public.orders
        SET payment_status = 'pending',
            updated_at = now()
        WHERE id = v_order_id
          AND payment_status NOT IN ('paid', 'refund_pending', 'refunded');
      END IF;

      v_result := 'amount_unverified';
      v_state := 'quarantined';
      v_reason := 'The webhook amount unit is not verified; operator replay is required';
    ELSIF p_amount_cents <= 0
          OR p_amount_cents IS DISTINCT FROM v_attempt.amount_cents
          OR v_currency <> v_attempt.currency THEN
      IF v_attempt.status IN ('created', 'pending') THEN
        UPDATE public.payment_attempts
        SET status = 'unknown',
            failure_reason = 'Amount or currency mismatch in Kashier callback',
            unknown_since = coalesce(unknown_since, now()),
            updated_at = now(),
            completed_at = NULL
        WHERE id = v_attempt_id
          AND provider = 'kashier'
          AND status IN ('created', 'pending');

        UPDATE public.orders
        SET payment_status = 'pending',
            updated_at = now()
        WHERE id = v_order_id
          AND payment_status NOT IN ('paid', 'refund_pending', 'refunded');
      END IF;

      v_result := 'amount_mismatch';
      v_state := 'review_required';
      v_reason := 'A successful payment amount or currency did not match the attempt';
    ELSE
      v_core := public.kashier_settle_success_core(
        v_attempt.id,
        p_transaction_id,
        p_amount_cents,
        v_currency
      );

      v_result := v_core ->> 'result';

      IF v_result IN ('paid', 'already_succeeded') THEN
        v_state := 'settled';
      ELSIF v_result = 'paid_on_canceled_order' THEN
        v_state := 'review_required';
        v_reason := 'The order was canceled after a successful payment; refund is required';
      ELSIF v_result = 'duplicate_payment' THEN
        v_state := 'review_required';
        v_reason := 'A duplicate real charge was recorded for an already-paid order';
      ELSE
        v_state := 'review_required';
        v_reason := 'The verified success could not be settled safely';
      END IF;
    END IF;
  END IF;

  -- Transient correlation returns 503; every other outcome is acknowledged.
  IF v_transient THEN
    v_ack := 503;
  ELSIF v_duplicate THEN
    v_ack := 409;
  ELSE
    v_ack := 200;
  END IF;

  PERFORM public.kashier_apply_event_result(
    v_event_id, v_result, v_state, v_reason, p_transaction_id
  );

  UPDATE public.kashier_webhook_deliveries
  SET processing_state = v_state,
      processing_result = v_result,
      http_status = v_ack,
      notes = v_reason
  WHERE id = v_delivery_id;

  RETURN jsonb_build_object(
    'duplicate', v_duplicate,
    'result', v_result,
    'attempt_id', v_attempt_id,
    'order_id', v_order_id,
    'event_id', v_event_id,
    'delivery_id', v_delivery_id,
    'delivery_number', v_delivery_number,
    'ack_status', v_ack,
    'retryable', v_transient,
    'reason', v_reason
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
-- 11) Operator replay RPC
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.replay_kashier_webhook_event(
  p_event_id bigint,
  p_amount_unit text,
  p_actor text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
SET statement_timeout = '20s'
SET lock_timeout = '5s'
AS $$
DECLARE
  v_event public.kashier_webhook_events%ROWTYPE;
  v_source public.kashier_webhook_deliveries%ROWTYPE;
  v_attempt public.payment_attempts%ROWTYPE;
  v_order public.orders%ROWTYPE;
  v_unit text := lower(btrim(coalesce(p_amount_unit, '')));
  v_actor text := left(btrim(coalesce(p_actor, '')), 200);
  v_amount_cents bigint;
  v_delivery_number integer;
  v_delivery_id bigint;
  v_core jsonb;
  v_result text;
  v_state text;
  v_reason text;
  v_replay_ok boolean := false;
BEGIN
  IF p_event_id IS NULL THEN
    RAISE EXCEPTION 'event id is required'
      USING ERRCODE = '22023';
  END IF;

  IF v_unit NOT IN ('major', 'minor') THEN
    RAISE EXCEPTION 'amount unit must be major or minor'
      USING ERRCODE = '22023';
  END IF;

  IF v_actor = '' THEN
    RAISE EXCEPTION 'replay actor is required'
      USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_event
  FROM public.kashier_webhook_events
  WHERE id = p_event_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'webhook event not found'
      USING ERRCODE = 'P0002';
  END IF;

  IF v_event.signature_verified IS DISTINCT FROM true THEN
    RAISE EXCEPTION 'webhook event signature is not verified'
      USING ERRCODE = '22023';
  END IF;

  IF v_event.processing_state <> 'quarantined'
     OR v_event.result IS DISTINCT FROM 'amount_unverified' THEN
    RAISE EXCEPTION 'webhook event is not eligible for amount replay'
      USING ERRCODE = '22023';
  END IF;

  IF v_event.attempt_id IS NULL OR v_event.order_id IS NULL THEN
    RAISE EXCEPTION 'webhook event is not correlated to an attempt'
      USING ERRCODE = '22023';
  END IF;

  -- Preserve the exact raw payload/amount snapshot selected for replay.
  SELECT * INTO v_source
  FROM public.kashier_webhook_deliveries
  WHERE event_id = v_event.id
  ORDER BY
    (kashier_status = 'SUCCESS' AND amount_raw IS NOT NULL) DESC,
    delivery_number DESC
  LIMIT 1;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'webhook event has no preserved delivery'
      USING ERRCODE = 'P0002';
  END IF;

  SELECT coalesce(max(delivery_number), 0) + 1
  INTO v_delivery_number
  FROM public.kashier_webhook_deliveries
  WHERE event_id = v_event.id;

  v_amount_cents := public.kashier_normalize_amount_cents(
    v_source.amount_raw,
    v_unit
  );

  INSERT INTO public.kashier_webhook_deliveries (
    event_id,
    delivery_number,
    delivery_kind,
    kashier_transaction_id,
    kashier_status,
    merchant_order_id,
    kashier_order_id,
    method,
    raw_payload,
    payload_hash,
    received_at,
    signature_verified,
    amount_raw,
    amount_unit,
    amount_cents,
    currency,
    processing_state,
    processing_result,
    http_status,
    actor,
    replay_of_delivery_id
  )
  VALUES (
    v_event.id,
    v_delivery_number,
    'replay',
    v_event.kashier_transaction_id,
    v_event.kashier_status,
    v_source.merchant_order_id,
    v_source.kashier_order_id,
    v_source.method,
    v_source.raw_payload,
    v_source.payload_hash,
    now(),
    true,
    v_source.amount_raw,
    v_unit,
    v_amount_cents,
    coalesce(v_source.currency, v_event.currency),
    'received',
    'replay_started',
    NULL,
    v_actor,
    v_source.id
  )
  RETURNING id INTO v_delivery_id;

  -- Invalid amount: keep the event quarantined and audit the replay attempt.
  IF v_amount_cents IS NULL THEN
    v_state := 'quarantined';
    v_result := 'replay_invalid_amount';
    v_reason := 'The preserved raw amount is not valid for the supplied unit';

    UPDATE public.kashier_webhook_events
    SET replay_count = replay_count + 1,
        last_replayed_at = now(),
        last_replayed_by = v_actor,
        quarantine_reason = v_reason
    WHERE id = v_event.id;

    UPDATE public.kashier_webhook_deliveries
    SET processing_state = v_state,
        processing_result = v_result,
        notes = v_reason
    WHERE id = v_delivery_id;

    RETURN jsonb_build_object(
      'replayed', false,
      'settled', false,
      'result', v_result,
      'event_id', v_event.id,
      'delivery_id', v_delivery_id,
      'attempt_id', v_event.attempt_id,
      'order_id', v_event.order_id,
      'amount_unit', v_unit,
      'amount_cents', null,
      'actor', v_actor,
      'reason', v_reason
    );
  END IF;

  SELECT * INTO v_order
  FROM public.orders
  WHERE id = v_event.order_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'order not found'
      USING ERRCODE = 'P0002';
  END IF;

  SELECT * INTO v_attempt
  FROM public.payment_attempts
  WHERE id = v_event.attempt_id
    AND provider = 'kashier'
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'payment attempt not found'
      USING ERRCODE = 'P0002';
  END IF;

  IF v_attempt.order_id <> v_order.id THEN
    RAISE EXCEPTION 'event attempt and order do not match'
      USING ERRCODE = '22023';
  END IF;

  IF lower(coalesce(v_source.method, v_event.method, ''))
     IS DISTINCT FROM 'wallet' THEN
    v_state := 'review_required';
    v_result := 'replay_not_wallet';
    v_reason := 'The preserved event is not a wallet payment';

    UPDATE public.kashier_webhook_events
    SET replay_count = replay_count + 1,
        last_replayed_at = now(),
        last_replayed_by = v_actor,
        quarantine_reason = v_reason
    WHERE id = v_event.id;

    UPDATE public.kashier_webhook_deliveries
    SET processing_state = v_state,
        processing_result = v_result,
        notes = v_reason
    WHERE id = v_delivery_id;

    RETURN jsonb_build_object(
      'replayed', false,
      'settled', false,
      'result', v_result,
      'event_id', v_event.id,
      'delivery_id', v_delivery_id,
      'attempt_id', v_attempt.id,
      'order_id', v_order.id,
      'amount_unit', v_unit,
      'amount_cents', v_amount_cents,
      'actor', v_actor,
      'reason', v_reason
    );
  END IF;

  IF upper(coalesce(v_source.currency, v_event.currency, ''))
     <> v_attempt.currency THEN
    v_state := 'review_required';
    v_result := 'replay_currency_mismatch';
    v_reason := 'The preserved currency does not match the payment attempt';

    UPDATE public.kashier_webhook_events
    SET replay_count = replay_count + 1,
        last_replayed_at = now(),
        last_replayed_by = v_actor,
        quarantine_reason = v_reason
    WHERE id = v_event.id;

    UPDATE public.kashier_webhook_deliveries
    SET processing_state = v_state,
        processing_result = v_result,
        notes = v_reason
    WHERE id = v_delivery_id;

    RETURN jsonb_build_object(
      'replayed', false,
      'settled', false,
      'result', v_result,
      'event_id', v_event.id,
      'delivery_id', v_delivery_id,
      'attempt_id', v_attempt.id,
      'order_id', v_order.id,
      'amount_unit', v_unit,
      'amount_cents', v_amount_cents,
      'actor', v_actor,
      'reason', v_reason
    );
  END IF;

  v_core := public.kashier_settle_success_core(
    v_attempt.id,
    v_event.kashier_transaction_id,
    v_amount_cents,
    upper(coalesce(v_source.currency, v_event.currency, ''))
  );

  v_result := v_core ->> 'result';

  IF v_result IN ('paid', 'already_succeeded') THEN
    v_state := 'settled';
    v_reason := 'Replay settled the quarantined success';
    v_replay_ok := true;
  ELSIF v_result = 'paid_on_canceled_order' THEN
    v_state := 'settled';
    v_reason := 'Replay captured a payment on a canceled order; refund is pending';
    v_replay_ok := true;
  ELSIF v_result = 'duplicate_payment' THEN
    v_state := 'review_required';
    v_reason := 'Replay detected a duplicate real charge';
  ELSIF v_result = 'amount_mismatch' THEN
    v_state := 'quarantined';
    v_reason := 'The preserved amount does not match the payment attempt';
  ELSIF v_result = 'disputed' THEN
    v_state := 'review_required';
    v_reason := 'The attempt is disputed and requires operator reconciliation';
  ELSE
    v_state := 'review_required';
    v_reason := 'Replay could not settle the event safely';
  END IF;

  UPDATE public.kashier_webhook_events
  SET replay_count = replay_count + 1,
      last_replayed_at = now(),
      last_replayed_by = v_actor,
      amount_unit = v_unit,
      amount_unit_verified_at = coalesce(amount_unit_verified_at, now()),
      amount_unit_verified_by = coalesce(amount_unit_verified_by, v_actor),
      processing_state = v_state,
      result = v_result,
      quarantine_reason = v_reason,
      settled_at = CASE
        WHEN v_state = 'settled' THEN coalesce(settled_at, now())
        ELSE settled_at
      END,
      settled_transaction_id = CASE
        WHEN v_state = 'settled'
          THEN coalesce(settled_transaction_id, v_event.kashier_transaction_id)
        ELSE settled_transaction_id
      END
  WHERE id = v_event.id;

  UPDATE public.kashier_webhook_deliveries
  SET processing_state = v_state,
      processing_result = v_result,
      http_status = NULL,
      notes = v_reason
  WHERE id = v_delivery_id;

  RETURN jsonb_build_object(
    'replayed', true,
    'settled', v_replay_ok,
    'result', v_result,
    'event_id', v_event.id,
    'delivery_id', v_delivery_id,
    'attempt_id', v_attempt.id,
    'order_id', v_order.id,
    'amount_unit', v_unit,
    'amount_cents', v_amount_cents,
    'actor', v_actor,
    'reason', v_reason
  );
END;
$$;

REVOKE ALL ON FUNCTION public.replay_kashier_webhook_event(
  bigint, text, text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.replay_kashier_webhook_event(
  bigint, text, text
) TO service_role;


-- -----------------------------------------------------------------------------
-- 12) Order deletion protection
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.enforce_customer_order_delete()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  -- A Kashier attempt that may still represent a real provider-side charge is
  -- protected from every caller, including the service role and admins. The
  -- evidence can only be removed after the provider session is confirmed
  -- terminal-unpaid (or the attempt never obtained a provider session).
  IF EXISTS (
    SELECT 1
    FROM public.payment_attempts a
    WHERE a.order_id = OLD.id
      AND a.provider = 'kashier'
      AND (
        a.status IN ('created', 'pending', 'unknown', 'succeeded', 'disputed')
        OR (
          a.status IN ('failed', 'expired', 'cancelled')
          AND a.kashier_session_id IS NOT NULL
          AND a.kashier_session_terminal_at IS NULL
        )
      )
  ) THEN
    RAISE EXCEPTION
      'orders with a Kashier payment that may still be chargeable cannot be deleted'
      USING ERRCODE = '42501';
  END IF;

  -- Preserve the existing Paymob/customer behaviour below this point.
  IF auth.uid() IS NULL OR public.is_admin() THEN
    RETURN OLD;
  END IF;

  IF OLD.payment_status IN ('paid', 'pending', 'refund_pending')
     OR EXISTS (
       SELECT 1
       FROM public.payment_attempts
       WHERE order_id = OLD.id
         AND status IN ('created', 'pending', 'succeeded')
     ) THEN
    RAISE EXCEPTION 'orders with a payment in progress cannot be deleted'
      USING ERRCODE = '42501';
  END IF;

  RETURN OLD;
END;
$$;

DROP TRIGGER IF EXISTS enforce_customer_order_delete ON public.orders;
CREATE TRIGGER enforce_customer_order_delete
  BEFORE DELETE ON public.orders
  FOR EACH ROW
  EXECUTE FUNCTION public.enforce_customer_order_delete();


-- -----------------------------------------------------------------------------
-- 13) Re-assert server-only grants
-- -----------------------------------------------------------------------------
GRANT ALL ON TABLE public.payment_attempts TO service_role;
GRANT ALL ON TABLE public.kashier_webhook_events TO service_role;
GRANT ALL ON TABLE public.kashier_webhook_deliveries TO service_role;


-- -----------------------------------------------------------------------------
-- 14) fail_kashier_attempt: never release a session that may still be payable
-- -----------------------------------------------------------------------------
-- Phase 1 already limited this RPC to `created` rows. Keep that restriction and
-- additionally refuse to fail a `created` row that already has a session id.
CREATE OR REPLACE FUNCTION public.fail_kashier_attempt(
  p_attempt_id uuid,
  p_user_id uuid,
  p_reason text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
SET statement_timeout = '20s'
SET lock_timeout = '5s'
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
    AND kashier_session_id IS NULL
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
