-- Forward-only migration: allow an authenticated customer to safely change
-- `orders.payment_method` for their own eligible unpaid PENDING order when
-- no active, unknown, disputed, or succeeded payment attempt exists.

CREATE OR REPLACE FUNCTION public.enforce_customer_order_update()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  -- Service role / SQL editor: auth.uid() is null and RLS is bypassed.
  IF auth.uid() IS NULL THEN
    RETURN NEW;
  END IF;

  -- Admins keep full update access.
  IF public.is_admin() THEN
    RETURN NEW;
  END IF;

  -- Narrowly scoped internal bypass used only by `change_order_payment_method`
  -- after locking the order and verifying ownership + terminal-unpaid state.
  IF current_setting('orchid.allow_payment_method_update', true) = 'true'
     AND (to_jsonb(NEW) - 'payment_method' - 'payment_status' - 'updated_at')
         IS NOT DISTINCT FROM
         (to_jsonb(OLD) - 'payment_method' - 'payment_status' - 'updated_at')
     AND NEW.payment_method IN ('card', 'wallet', 'cash')
     AND (
       NEW.payment_status IS NOT DISTINCT FROM OLD.payment_status
       OR (
         NEW.payment_method = 'cash'
         AND NEW.payment_status = 'unpaid'
         AND OLD.payment_status IN ('unpaid', 'failed')
       )
     ) THEN
    RETURN NEW;
  END IF;

  -- A customer may still cancel an order after a late card success. Reflect
  -- that in payment state so support sees the refund obligation; this is the
  -- only trusted field the trigger writes on the customer's behalf.
  IF OLD.payment_status = 'paid'
     AND NEW.status = 'CANCELED'::public.order_status THEN
    NEW.payment_status := 'refund_pending';
  END IF;

  IF (to_jsonb(NEW) - 'status' - 'updated_at' - 'payment_status')
     IS DISTINCT FROM
     (to_jsonb(OLD) - 'status' - 'updated_at' - 'payment_status') THEN
    RAISE EXCEPTION 'customers may only cancel their own orders'
      USING ERRCODE = '42501';
  END IF;

  IF NEW.status IS DISTINCT FROM 'CANCELED'::public.order_status THEN
    RAISE EXCEPTION 'customers may only cancel their own orders'
      USING ERRCODE = '42501';
  END IF;

  IF NEW.payment_status IS DISTINCT FROM OLD.payment_status
     AND NOT (
       OLD.payment_status = 'paid'
       AND NEW.status = 'CANCELED'::public.order_status
       AND NEW.payment_status = 'refund_pending'
     ) THEN
    RAISE EXCEPTION 'customers cannot change payment state'
      USING ERRCODE = '42501';
  END IF;

  RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION public.change_order_payment_method(
  p_order_id uuid,
  p_payment_method text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
SET statement_timeout = '10s'
SET lock_timeout = '5s'
AS $$
DECLARE
  v_user_id uuid := auth.uid();
  v_order public.orders%ROWTYPE;
  v_method text := lower(trim(coalesce(p_payment_method, '')));
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'authentication required'
      USING ERRCODE = '42501';
  END IF;

  IF p_order_id IS NULL OR v_method NOT IN ('card', 'wallet', 'cash') THEN
    RAISE EXCEPTION 'invalid order or payment method'
      USING ERRCODE = '22023';
  END IF;

  -- Lock the order row first to prevent concurrent method switches or
  -- payment attempt creation.
  SELECT * INTO v_order
  FROM public.orders
  WHERE id = p_order_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'order not found'
      USING ERRCODE = 'P0002';
  END IF;

  IF v_order.user_id <> v_user_id THEN
    RAISE EXCEPTION 'order does not belong to this user'
      USING ERRCODE = '42501';
  END IF;

  IF v_order.status <> 'PENDING'::public.order_status THEN
    RAISE EXCEPTION 'order is not eligible for payment'
      USING ERRCODE = '22023';
  END IF;

  -- Fail closed: explicitly allow only 'unpaid' and 'failed' payment statuses,
  -- rejecting NULL and any unexpected/active/settled status.
  IF coalesce(v_order.payment_status, '') NOT IN ('unpaid', 'failed') THEN
    RAISE EXCEPTION 'order payment status does not permit switching methods'
      USING ERRCODE = '22023';
  END IF;

  -- Require every existing payment attempt (if any) to be definitively
  -- terminal and unpaid. Active ('created', 'pending'), unresolved ('unknown'),
  -- 'disputed', and 'succeeded' attempts all block switching.
  IF EXISTS (
    SELECT 1
    FROM public.payment_attempts
    WHERE order_id = p_order_id
      AND status NOT IN ('failed', 'expired', 'cancelled')
  ) THEN
    RAISE EXCEPTION 'cannot change payment method while an active or unresolved payment attempt exists'
      USING ERRCODE = '22023';
  END IF;

  PERFORM set_config('orchid.allow_payment_method_update', 'true', true);
  BEGIN
    UPDATE public.orders
    SET payment_method = v_method,
        payment_status = CASE
          WHEN v_method = 'cash' THEN 'unpaid'
          ELSE v_order.payment_status
        END,
        updated_at = now()
    WHERE id = p_order_id;
  EXCEPTION WHEN OTHERS THEN
    PERFORM set_config('orchid.allow_payment_method_update', '', true);
    RAISE;
  END;
  PERFORM set_config('orchid.allow_payment_method_update', '', true);

  RETURN jsonb_build_object(
    'order_id', v_order.id,
    'order_code', v_order.order_code,
    'payment_method', v_method,
    'payment_status', CASE
      WHEN v_method = 'cash' THEN 'unpaid'
      ELSE v_order.payment_status
    END
  );
END;
$$;

REVOKE ALL ON FUNCTION public.change_order_payment_method(uuid, text)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.change_order_payment_method(uuid, text)
  TO authenticated;

-- -----------------------------------------------------------------------------
-- Callback settlement guards: reject late verified success callbacks when the
-- customer has already switched `orders.payment_method` away from the
-- attempt's provider/method. Preserves audit trail and marks attempt disputed.
-- -----------------------------------------------------------------------------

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

      IF coalesce(v_order.payment_method, '') = 'card'
         AND v_order.payment_status NOT IN ('paid', 'refund_pending', 'refunded')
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

      IF coalesce(v_order.payment_method, '') = 'card'
         AND v_order.payment_status NOT IN ('paid', 'refund_pending', 'refunded')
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
  ELSIF coalesce(v_order.payment_method, '') <> 'card' THEN
    -- Paymob can settle only when the order's current payment method is 'card'
    -- (historical Paymob wallet attempts must not settle a Kashier wallet order).
    -- Quarantine without marking the order paid.
    UPDATE public.payment_attempts
    SET status = 'disputed',
        failure_reason = 'Payment method changed before late Paymob success callback',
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

    v_result := 'payment_method_changed';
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

  IF coalesce(v_order.payment_method, '') <> 'wallet' THEN
    -- Customer switched payment method (e.g. to cash or card) before this
    -- late Kashier success arrived. Quarantine without marking the order paid.
    UPDATE public.payment_attempts
    SET status = 'disputed',
        failure_reason = 'Payment method changed before late Kashier success callback',
        kashier_transaction_id = left(p_transaction_id, 200),
        unknown_since = NULL,
        updated_at = now(),
        completed_at = now()
    WHERE id = v_attempt.id
      AND provider = 'kashier'
      AND status <> 'succeeded';

    RETURN jsonb_build_object(
      'result', 'payment_method_changed',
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
