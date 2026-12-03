-- -----------------------------------------------------------------------------
-- Kashier Attachment: Protect Settled and Terminal Payment States
-- -----------------------------------------------------------------------------
-- Forward-only migration to ensure attach_kashier_session_internal can NEVER
-- overwrite or downgrade an attempt that is already 'succeeded', 'disputed',
-- 'failed', 'expired', 'cancelled', or 'unknown'.
--
-- Core Invariant:
-- A successfully settled payment must NEVER be downgraded to 'unknown', 'pending',
-- 'failed', 'expired', or 'cancelled'. Authoritative transaction, session,
-- and settlement evidence must remain intact.
--
-- Only attempts in 'created' status may be:
--   1) attached as 'pending' (when order is payable), or
--   2) quarantined as 'unknown' with session details saved (when order is non-payable).
--
-- Attempts in 'pending' status with the matching session ID return idempotently.
-- Attempts in 'pending' status with a differing session ID are rejected.
-- Attempts in 'unknown' state raise 'cannot attach a session to an attempt in unknown state'.
-- Attempts in terminal states ('succeeded', 'disputed', 'failed', 'expired', 'cancelled')
-- raise 'payment attempt is not open'.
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

  -- Lock order first, then attempt, preserving strict locking order.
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

  -- 1) Unknown is immutable. Attaching a session must never downgrade it.
  IF v_attempt.status = 'unknown' THEN
    RAISE EXCEPTION 'cannot attach a session to an attempt in unknown state'
      USING ERRCODE = 'P0001';
  END IF;

  -- 2) Terminal states ('succeeded', 'disputed', 'failed', 'expired', 'cancelled')
  -- must NEVER be downgraded or mutated by late session attachment.
  IF v_attempt.status IN ('succeeded', 'disputed', 'failed', 'expired', 'cancelled') THEN
    RAISE EXCEPTION 'payment attempt is not open'
      USING ERRCODE = 'P0001';
  END IF;

  -- 3) Pending status:
  -- If the session ID matches, return existing attached session idempotently.
  -- If the session ID differs, reject.
  IF v_attempt.status = 'pending' THEN
    IF v_attempt.kashier_session_id = p_session_id THEN
      RETURN jsonb_build_object(
        'attached', true,
        'order_payable', (
          v_order.status = 'PENDING'::public.order_status
          AND v_order.payment_method = 'wallet'
          AND v_order.payment_status NOT IN ('paid', 'refund_pending', 'refunded')
        ),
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
    ELSE
      RAISE EXCEPTION 'payment attempt already has a Kashier session'
        USING ERRCODE = 'P0001';
    END IF;
  END IF;

  -- 4) Any status other than 'created' cannot have a session attached.
  IF v_attempt.status <> 'created' THEN
    RAISE EXCEPTION 'payment attempt is not open'
      USING ERRCODE = 'P0001';
  END IF;

  -- 5) At this point, attempt is strictly in 'created' status.
  -- If the order is no longer payable, persist session data and quarantine to 'unknown'
  -- without rolling back the transaction.
  IF v_order.payment_status IN ('paid', 'refund_pending', 'refunded')
     OR v_order.status <> 'PENDING'::public.order_status
     OR v_order.payment_method IS DISTINCT FROM 'wallet' THEN
    UPDATE public.payment_attempts
    SET status = 'unknown',
        kashier_session_id = p_session_id,
        checkout_url = p_session_url,
        provider_expire_at = p_provider_expire_at,
        expires_at = v_expire_at,
        unknown_since = coalesce(unknown_since, now()),
        failure_reason = 'Order is no longer payable before session attachment; provider session recorded',
        updated_at = now()
    WHERE id = p_attempt_id
      AND provider = 'kashier'
      AND status = 'created'
    RETURNING * INTO v_attempt;

    RETURN jsonb_build_object(
      'attached', false,
      'order_payable', false,
      'attempt_id', v_attempt.id,
      'order_id', v_attempt.order_id,
      'provider', 'kashier',
      'session_id', v_attempt.kashier_session_id,
      'status', v_attempt.status,
      'reason', 'order_not_payable'
    );
  END IF;

  -- 6) Order is payable and attempt is in 'created' status. Attach session and transition to 'pending'.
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
      provider_expire_at = p_provider_expire_at,
      expires_at = v_expire_at,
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
    'attached', true,
    'order_payable', true,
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

-- Re-point wrappers to the updated internal function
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
SET statement_timeout = '20s'
SET lock_timeout = '5s'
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
SET statement_timeout = '20s'
SET lock_timeout = '5s'
AS $$
BEGIN
  RETURN public.attach_kashier_session_internal(
    p_attempt_id,
    p_user_id,
    p_session_id,
    p_session_url,
    NULL
  );
END;
$$;

REVOKE ALL ON FUNCTION public.attach_kashier_session(
  uuid, uuid, text, text
) FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION public.attach_kashier_session(
  uuid, uuid, text, text
) TO service_role;
