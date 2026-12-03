
-- =============================================================================
-- Phase 3: make client retries of create_order safe.
--
-- The existing seven-argument create_order remains unchanged.
-- The eight-argument overload binds each idempotency key to its original
-- request payload and returns the stored response only for identical retries.
-- =============================================================================

CREATE TABLE IF NOT EXISTS public.checkout_submission_idempotency (
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  idempotency_key uuid NOT NULL,
  request_payload jsonb NOT NULL,
  response jsonb NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (user_id, idempotency_key)
);

-- Compatibility for a table created from an earlier version of this migration.
ALTER TABLE public.checkout_submission_idempotency
  ADD COLUMN IF NOT EXISTS request_payload jsonb
  NOT NULL DEFAULT '{}'::jsonb;

REVOKE ALL ON TABLE public.checkout_submission_idempotency
  FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.create_order(
  p_message text,
  p_notes text,
  p_delivery_address text,
  p_delivery_date timestamptz,
  p_order_time timestamptz,
  p_payment_method text,
  p_items jsonb,
  p_idempotency_key uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_user_id uuid := auth.uid();
  v_response jsonb;
  v_request_payload jsonb;
  v_existing_payload jsonb;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'authentication required'
      USING ERRCODE = '42501';
  END IF;

  IF p_idempotency_key IS NULL THEN
    RAISE EXCEPTION 'idempotency key is required'
      USING ERRCODE = '22023';
  END IF;

  -- Bind the key to every input that can affect order creation.
  v_request_payload := jsonb_build_object(
    'p_message', p_message,
    'p_notes', p_notes,
    'p_delivery_address', p_delivery_address,
    'p_delivery_date', p_delivery_date,
    'p_order_time', p_order_time,
    'p_payment_method', p_payment_method,
    'p_items', p_items
  );

  INSERT INTO public.checkout_submission_idempotency (
    user_id,
    idempotency_key,
    request_payload,
    response
  )
  VALUES (
    v_user_id,
    p_idempotency_key,
    v_request_payload,
    '{}'::jsonb
  )
  ON CONFLICT (user_id, idempotency_key) DO NOTHING
  RETURNING response INTO v_response;

  IF FOUND THEN
    v_response := public.create_order(
      p_message,
      p_notes,
      p_delivery_address,
      p_delivery_date,
      p_order_time,
      p_payment_method,
      p_items
    );

    UPDATE public.checkout_submission_idempotency
    SET response = v_response
    WHERE user_id = v_user_id
      AND idempotency_key = p_idempotency_key;

    RETURN v_response;
  END IF;

  SELECT request_payload, response
  INTO v_existing_payload, v_response
  FROM public.checkout_submission_idempotency
  WHERE user_id = v_user_id
    AND idempotency_key = p_idempotency_key;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'checkout submission record was not found'
      USING ERRCODE = 'P0001';
  END IF;

  -- Never return an old order response for a different request.
  IF v_existing_payload IS DISTINCT FROM v_request_payload THEN
    RAISE EXCEPTION 'idempotency key was already used with a different request'
      USING ERRCODE = '22023';
  END IF;

  IF v_response = '{}'::jsonb THEN
    RAISE EXCEPTION 'checkout submission is still being processed'
      USING ERRCODE = 'P0001';
  END IF;

  RETURN v_response;
END;
$$;

REVOKE ALL ON FUNCTION public.create_order(
  text, text, text, timestamptz, timestamptz, text, jsonb, uuid
) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.create_order(
  text, text, text, timestamptz, timestamptz, text, jsonb, uuid
) TO authenticated;
