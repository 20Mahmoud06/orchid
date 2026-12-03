-- -----------------------------------------------------------------------------
-- Kashier Attachment Race Condition & Session Record Remediation
-- -----------------------------------------------------------------------------
-- Forward-only migration to fix the race condition where an order becomes
-- non-payable (e.g. canceled by customer or settled by another transaction)
-- while the provider session is being created at Kashier.
--
-- Previously: attach_kashier_session_internal raised an exception on the
-- non-payable branch, which caused PostgreSQL to rollback the transaction,
-- losing the provider session ID and leaving the attempt in 'created' status.
--
-- Fix: Persist the provider session details (kashier_session_id, checkout_url,
-- provider_expire_at) and mark the attempt as 'unknown' (quarantined) so the
-- audit trail is permanently preserved. The Edge Function can then safely
-- attempt abandonment and verification without losing the session ID.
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

  -- Unknown is immutable. Attaching a session must never downgrade it.
  IF v_attempt.status = 'unknown' THEN
    RAISE EXCEPTION 'payment attempt is not open'
      USING ERRCODE = 'P0001';
  END IF;

  -- If the order is no longer payable, we MUST NOT raise an exception that rolls
  -- back the database transaction. We permanently record the session ID and
  -- checkout URL on the attempt with status 'unknown' (quarantined) so the audit
  -- trail is never lost and late webhooks can be reconciled.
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
      provider_expire_at = p_provider_expire_at,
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
