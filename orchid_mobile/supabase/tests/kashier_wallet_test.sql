-- =============================================================================
-- Kashier wallet / Paymob isolation tests (Phase 1)
--
-- Run against a disposable or staging database that already has every
-- migration applied. The script runs entirely inside one transaction and ends
-- with ROLLBACK, so it leaves no rows, attempts, or helper functions behind.
--
-- Run as the `postgres` role (for example `psql -f kashier_wallet_test.sql`),
-- not as `anon`/`authenticated`:
--   * the RPCs are granted only to service_role/postgres,
--   * the script temporarily disables one trigger to create a historical
--     (paymob, wallet) row exactly as it exists before this migration.
--
-- Prerequisites: at least one row in auth.users and one `ready_bouquet`
-- product with a positive price. The test reuses them; it never creates or
-- deletes real users or products.
--
-- What it proves
-- --------------
-- * New rows are only (paymob, card) or (kashier, wallet).
-- * provider/method are immutable; status-only updates to historical
--   (paymob, wallet) rows still work.
-- * Historical Paymob wallet attempts still resume, attach, and settle.
-- * Paymob and Kashier callbacks cannot correlate to the other provider.
-- * Kashier SUCCESS fails closed without a verified amount, with the wrong
--   method, without a method, on amount/currency mismatch, and on reused
--   events; a late verified replay can settle.
-- * Duplicate payments, canceled orders, pending -> success, failure, unknown
--   attempts, unhandled statuses, and merchant-reference mismatches are
--   recorded without double-paying.
-- * COD never creates a payment attempt.
-- =============================================================================

BEGIN;

DROP TABLE IF EXISTS public.kashier_test_ctx;
DROP TABLE IF EXISTS public.kashier_test_env;
DROP FUNCTION IF EXISTS public.kashier_test_assert_true(boolean, text);
DROP FUNCTION IF EXISTS public.kashier_test_assert_raises(text, text, text);
DROP FUNCTION IF EXISTS public.kashier_test_order(text, text);
DROP FUNCTION IF EXISTS public.kashier_test_kashier_attempt(text);

-- -----------------------------------------------------------------------------
-- Assertions
-- -----------------------------------------------------------------------------
CREATE FUNCTION public.kashier_test_assert_true(
  p_condition boolean,
  p_label text
)
RETURNS void
LANGUAGE plpgsql
AS $$
BEGIN
  IF p_condition IS DISTINCT FROM true THEN
    RAISE EXCEPTION 'Kashier test failed: %', p_label;
  END IF;
END;
$$;

CREATE FUNCTION public.kashier_test_assert_raises(
  p_sql text,
  p_expected text,
  p_label text
)
RETURNS void
LANGUAGE plpgsql
AS $$
BEGIN
  BEGIN
    EXECUTE p_sql;
  EXCEPTION WHEN OTHERS THEN
    IF p_expected IS NOT NULL
       AND position(p_expected IN SQLERRM) = 0 THEN
      RAISE EXCEPTION
        'Kashier test failed: % (expected "%", got "%")',
        p_label, p_expected, SQLERRM;
    END IF;
    RETURN;
  END;

  RAISE EXCEPTION 'Kashier test failed: % (expected an error)', p_label;
END;
$$;

-- -----------------------------------------------------------------------------
-- Fixtures
-- -----------------------------------------------------------------------------
CREATE TABLE public.kashier_test_env (
  user_id uuid NOT NULL,
  product_id uuid NOT NULL,
  price numeric NOT NULL
);

INSERT INTO public.kashier_test_env (user_id, product_id, price)
SELECT u.id, p.id, public.orchid_price_round(p.price)
FROM (
  SELECT id FROM auth.users ORDER BY id LIMIT 1
) u
CROSS JOIN (
  SELECT id, price
  FROM public.products
  WHERE type = 'ready_bouquet'
  ORDER BY id
  LIMIT 1
) p;

DO $$
DECLARE
  v_count integer;
BEGIN
  SELECT count(*) INTO v_count FROM public.kashier_test_env;

  IF v_count <> 1 THEN
    RAISE EXCEPTION
      'Kashier tests need at least one auth.users row and one ready_bouquet product';
  END IF;
END;
$$;

CREATE TABLE public.kashier_test_ctx (
  name text PRIMARY KEY,
  order_id uuid NOT NULL,
  attempt_id uuid,
  amount_cents bigint,
  order_ref text
);

CREATE FUNCTION public.kashier_test_order(
  p_name text,
  p_method text
)
RETURNS uuid
LANGUAGE plpgsql
AS $$
DECLARE
  v_env public.kashier_test_env%ROWTYPE;
  v_order uuid;
BEGIN
  SELECT * INTO v_env FROM public.kashier_test_env;

  INSERT INTO public.orders (
    order_code,
    status,
    user_id,
    delivery_address,
    delivery_date,
    order_time,
    delivery_fee,
    service_fee,
    total,
    payment_method,
    payment_status,
    created_at,
    updated_at
  )
  VALUES (
    'KASHIER-TEST-'
      || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 12)),
    'PENDING'::public.order_status,
    v_env.user_id,
    'Kashier test address',
    now() + interval '1 day',
    now() + interval '1 day',
    public.orchid_delivery_fee(),
    public.orchid_service_fee(),
    v_env.price
      + public.orchid_delivery_fee()
      + public.orchid_service_fee(),
    p_method,
    'unpaid',
    now(),
    now()
  )
  RETURNING id INTO v_order;

  INSERT INTO public.order_items (
    order_id,
    item_type,
    product_id,
    name_snapshot,
    price_snapshot,
    quantity
  )
  VALUES (
    v_order,
    'ready_bouquet'::public.cart_item_type,
    v_env.product_id,
    'Kashier test bouquet',
    v_env.price,
    1
  );

  INSERT INTO public.kashier_test_ctx (name, order_id)
  VALUES (p_name, v_order);

  RETURN v_order;
END;
$$;

-- Creates a wallet order, starts and attaches a Kashier session, and records
-- the fixture. Raises if the database unexpectedly blocks the attempt.
CREATE FUNCTION public.kashier_test_kashier_attempt(p_name text)
RETURNS uuid
LANGUAGE plpgsql
AS $$
DECLARE
  v_env public.kashier_test_env%ROWTYPE;
  v_ctx public.kashier_test_ctx%ROWTYPE;
  v_begin jsonb;
  v_attempt uuid;
  v_session text;
BEGIN
  SELECT * INTO v_env FROM public.kashier_test_env;
  SELECT * INTO v_ctx FROM public.kashier_test_ctx WHERE name = p_name;

  IF v_ctx.order_id IS NULL THEN
    PERFORM public.kashier_test_order(p_name, 'wallet');
    SELECT * INTO v_ctx FROM public.kashier_test_ctx WHERE name = p_name;
  END IF;

  IF v_ctx.order_id IS NULL THEN
    RAISE EXCEPTION 'unknown Kashier test fixture: %', p_name;
  END IF;

  v_begin := public.begin_kashier_attempt(v_ctx.order_id, v_env.user_id);

  IF coalesce((v_begin ->> 'blocked')::boolean, false) THEN
    RAISE EXCEPTION 'Kashier begin was blocked for %: %', p_name, v_begin;
  END IF;

  v_attempt := (v_begin ->> 'attempt_id')::uuid;
  v_session := 'sess-' || replace(gen_random_uuid()::text, '-', '');

  PERFORM public.attach_kashier_session(
    v_attempt,
    v_env.user_id,
    v_session,
    'https://test-api.kashier.io/payment/session/' || v_attempt::text
  );

  UPDATE public.kashier_test_ctx
  SET attempt_id = v_attempt,
      amount_cents = (v_begin ->> 'amount_cents')::bigint,
      order_ref = v_begin ->> 'kashier_order_reference'
  WHERE name = p_name;

  RETURN v_attempt;
END;
$$;

-- -----------------------------------------------------------------------------
-- 1) Provider/method rules and historical compatibility
-- -----------------------------------------------------------------------------
DO $$
DECLARE
  v_env public.kashier_test_env%ROWTYPE;
  v_order uuid;
  v_attempt uuid;
BEGIN
  SELECT * INTO v_env FROM public.kashier_test_env;

  v_order := public.kashier_test_order('rules_paymob_wallet', 'wallet');

  PERFORM public.kashier_test_assert_raises(
    format(
      'INSERT INTO public.payment_attempts '
        ' (order_id, user_id, provider, method, status, amount_cents, currency) '
        ' VALUES (%L, %L, ''paymob'', ''wallet'', ''created'', 10000, ''EGP'')',
      v_order, v_env.user_id
    ),
    'unsupported payment provider/method combination',
    'a new (paymob, wallet) row is rejected'
  );

  PERFORM public.kashier_test_assert_raises(
    format(
      'INSERT INTO public.payment_attempts '
        ' (order_id, user_id, provider, method, status, amount_cents, currency) '
        ' VALUES (%L, %L, ''kashier'', ''card'', ''created'', 10000, ''EGP'')',
      v_order, v_env.user_id
    ),
    'unsupported payment provider/method combination',
    'a new (kashier, card) row is rejected'
  );

  INSERT INTO public.payment_attempts (
    order_id, user_id, provider, method, status, amount_cents, currency
  )
  VALUES (
    v_order, v_env.user_id, 'kashier', 'wallet', 'created', 10000, 'EGP'
  )
  RETURNING id INTO v_attempt;

  PERFORM public.kashier_test_assert_raises(
    format(
      'UPDATE public.payment_attempts SET method = ''card'' WHERE id = %L',
      v_attempt
    ),
    'immutable',
    'method cannot change on an existing attempt'
  );

  UPDATE public.payment_attempts
  SET failure_reason = 'status-only update'
  WHERE id = v_attempt;

  PERFORM public.kashier_test_assert_true(
    (SELECT failure_reason FROM public.payment_attempts WHERE id = v_attempt)
      = 'status-only update',
    'status-only update still works'
  );

  -- Historical row: exactly the shape that existed before this migration.
  -- The insert trigger intentionally rejects this combination for new rows, so
  -- disable it only for the fixture.
  v_order := public.kashier_test_order('rules_historical', 'wallet');

  ALTER TABLE public.payment_attempts
    DISABLE TRIGGER payment_attempts_provider_method_insert;

  INSERT INTO public.payment_attempts (
    order_id,
    user_id,
    provider,
    method,
    status,
    amount_cents,
    currency,
    paymob_order_id,
    checkout_url,
    expires_at
  )
  VALUES (
    v_order,
    v_env.user_id,
    'paymob',
    'wallet',
    'pending',
    10000,
    'EGP',
    'hist-paymob-order-1',
    'https://accept.paymob.com/unifiedcheckout/?publicKey=test',
    now() + interval '30 minutes'
  )
  RETURNING id INTO v_attempt;

  ALTER TABLE public.payment_attempts
    ENABLE TRIGGER payment_attempts_provider_method_insert;

  UPDATE public.payment_attempts
  SET failure_reason = 'historical status-only update'
  WHERE id = v_attempt;

  PERFORM public.kashier_test_assert_true(
    (SELECT status FROM public.payment_attempts WHERE id = v_attempt)
      = 'pending',
    'a historical (paymob, wallet) row still accepts status-only updates'
  );

  PERFORM public.kashier_test_assert_raises(
    format(
      'UPDATE public.payment_attempts '
        ' SET provider = ''kashier'', method = ''wallet'' WHERE id = %L',
      v_attempt
    ),
    'immutable',
    'provider cannot change on a historical attempt'
  );

  UPDATE public.kashier_test_ctx
  SET attempt_id = v_attempt,
      amount_cents = 10000,
      order_ref = 'hist-paymob-order-1'
  WHERE name = 'rules_historical';
END;
$$;

-- -----------------------------------------------------------------------------
-- 2) Historical Paymob wallet: resume, cross-provider block, settle
-- -----------------------------------------------------------------------------
DO $$
DECLARE
  v_env public.kashier_test_env%ROWTYPE;
  v_ctx public.kashier_test_ctx%ROWTYPE;
  v_result jsonb;
  v_status text;
  v_payment_status text;
  v_payment_method text;
BEGIN
  SELECT * INTO v_env FROM public.kashier_test_env;
  SELECT * INTO v_ctx
  FROM public.kashier_test_ctx
  WHERE name = 'rules_historical';

  v_result := public.begin_paymob_attempt(v_ctx.order_id, v_env.user_id);

  PERFORM public.kashier_test_assert_true(
    coalesce((v_result ->> 'reused')::boolean, false),
    'historical Paymob wallet attempt is reused'
  );
  PERFORM public.kashier_test_assert_true(
    v_result ->> 'checkout_url'
      = 'https://accept.paymob.com/unifiedcheckout/?publicKey=test',
    'historical Paymob checkout URL is returned'
  );
  PERFORM public.kashier_test_assert_true(
    v_result ->> 'payment_method' = 'wallet',
    'historical wallet method is preserved'
  );

  v_result := public.begin_kashier_attempt(v_ctx.order_id, v_env.user_id);

  PERFORM public.kashier_test_assert_true(
    coalesce((v_result ->> 'blocked')::boolean, false),
    'Kashier is blocked while Paymob owns the order'
  );
  PERFORM public.kashier_test_assert_true(
    v_result ->> 'reason' = 'existing_attempt_in_progress',
    'Kashier block names the existing attempt'
  );
  PERFORM public.kashier_test_assert_true(
    v_result ->> 'provider' = 'paymob',
    'Kashier block names Paymob'
  );

  v_result := public.process_paymob_callback(
    'paymob-hist-txn-1',
    'hist-paymob-order-1',
    v_ctx.attempt_id::text,
    'TRANSACTION',
    true,
    false,
    10000,
    'EGP',
    '{}'::jsonb
  );

  PERFORM public.kashier_test_assert_true(
    v_result ->> 'result' = 'paid',
    'historical Paymob wallet callback still settles'
  );

  SELECT status INTO v_status
  FROM public.payment_attempts
  WHERE id = v_ctx.attempt_id;

  SELECT payment_status, payment_method
  INTO v_payment_status, v_payment_method
  FROM public.orders
  WHERE id = v_ctx.order_id;

  PERFORM public.kashier_test_assert_true(
    v_status = 'succeeded',
    'historical Paymob wallet attempt succeeded'
  );
  PERFORM public.kashier_test_assert_true(
    v_payment_status = 'paid',
    'historical Paymob wallet order is paid'
  );
  PERFORM public.kashier_test_assert_true(
    v_payment_method = 'wallet',
    'historical Paymob order keeps its wallet method'
  );
END;
$$;

-- -----------------------------------------------------------------------------
-- 3) Historical Paymob wallet: attach after the migration
-- -----------------------------------------------------------------------------
DO $$
DECLARE
  v_env public.kashier_test_env%ROWTYPE;
  v_order uuid;
  v_attempt uuid;
  v_result jsonb;
BEGIN
  SELECT * INTO v_env FROM public.kashier_test_env;
  v_order := public.kashier_test_order('historical_attach', 'wallet');

  ALTER TABLE public.payment_attempts
    DISABLE TRIGGER payment_attempts_provider_method_insert;

  INSERT INTO public.payment_attempts (
    order_id, user_id, provider, method, status, amount_cents, currency
  )
  VALUES (
    v_order, v_env.user_id, 'paymob', 'wallet', 'created', 10000, 'EGP'
  )
  RETURNING id INTO v_attempt;

  ALTER TABLE public.payment_attempts
    ENABLE TRIGGER payment_attempts_provider_method_insert;

  v_result := public.attach_paymob_intention(
    v_attempt,
    v_env.user_id,
    'hist-intention-2',
    'hist-paymob-order-2',
    'https://accept.paymob.com/unifiedcheckout/?publicKey=test2'
  );

  PERFORM public.kashier_test_assert_true(
    v_result ->> 'status' = 'pending',
    'a historical (paymob, wallet) row can still be attached'
  );
  PERFORM public.kashier_test_assert_true(
    v_result ->> 'checkout_url'
      = 'https://accept.paymob.com/unifiedcheckout/?publicKey=test2',
    'historical attach stores the checkout URL'
  );
END;
$$;

-- -----------------------------------------------------------------------------
-- 4) Kashier begin / attach / resume and order-method gates
-- -----------------------------------------------------------------------------
DO $$
DECLARE
  v_env public.kashier_test_env%ROWTYPE;
  v_order uuid;
  v_attempt uuid;
  v_result jsonb;
  v_expected_amount bigint;
  v_card_order uuid;
  v_cod_order uuid;
BEGIN
  SELECT * INTO v_env FROM public.kashier_test_env;

  v_order := public.kashier_test_order('kashier_happy', 'wallet');
  SELECT round(total * 100)::bigint INTO v_expected_amount
  FROM public.orders
  WHERE id = v_order;

  v_result := public.begin_kashier_attempt(v_order, v_env.user_id);

  PERFORM public.kashier_test_assert_true(
    NOT coalesce((v_result ->> 'blocked')::boolean, false),
    'Kashier begin succeeds for a wallet order'
  );
  PERFORM public.kashier_test_assert_true(
    v_result ->> 'provider' = 'kashier',
    'Kashier begin records provider kashier'
  );
  PERFORM public.kashier_test_assert_true(
    v_result ->> 'method' = 'wallet',
    'Kashier begin records method wallet'
  );
  PERFORM public.kashier_test_assert_true(
    v_result ->> 'status' = 'created',
    'Kashier begin starts in created'
  );
  PERFORM public.kashier_test_assert_true(
    (v_result ->> 'amount_cents')::bigint = v_expected_amount,
    'Kashier amount comes from the server-side order total'
  );

  v_attempt := (v_result ->> 'attempt_id')::uuid;

  UPDATE public.kashier_test_ctx
  SET attempt_id = v_attempt,
      amount_cents = v_expected_amount,
      order_ref = v_result ->> 'kashier_order_reference'
  WHERE name = 'kashier_happy';

  v_result := public.begin_kashier_attempt(v_order, v_env.user_id);

  PERFORM public.kashier_test_assert_true(
    coalesce((v_result ->> 'blocked')::boolean, false),
    'a second Kashier begin is blocked'
  );
  PERFORM public.kashier_test_assert_true(
    v_result ->> 'reason' = 'attempt_starting',
    'a second begin reports attempt_starting'
  );

  PERFORM public.kashier_test_assert_raises(
    format(
      'SELECT public.attach_kashier_session(%L, %L, ''sess-bad'', '
        ' ''http://test-api.kashier.io/payment/session/bad'')',
      v_attempt, v_env.user_id
    ),
    'must use https',
    'a non-https session URL is rejected'
  );

  v_result := public.attach_kashier_session(
    v_attempt,
    v_env.user_id,
    'sess-happy',
    'https://test-api.kashier.io/payment/session/sess-happy'
  );

  PERFORM public.kashier_test_assert_true(
    v_result ->> 'status' = 'pending',
    'attach moves the attempt to pending'
  );
  PERFORM public.kashier_test_assert_true(
    v_result ->> 'checkout_url'
      = 'https://test-api.kashier.io/payment/session/sess-happy',
    'attach stores the hosted checkout URL'
  );

  v_result := public.begin_kashier_attempt(v_order, v_env.user_id);

  PERFORM public.kashier_test_assert_true(
    NOT coalesce((v_result ->> 'blocked')::boolean, false),
    'resume is not blocked'
  );
  PERFORM public.kashier_test_assert_true(
    coalesce((v_result ->> 'reused')::boolean, false),
    'resume reuses the attached session'
  );
  PERFORM public.kashier_test_assert_true(
    v_result ->> 'checkout_url'
      = 'https://test-api.kashier.io/payment/session/sess-happy',
    'resume returns the same checkout URL'
  );

  PERFORM public.kashier_test_assert_raises(
    format(
      'SELECT public.begin_paymob_attempt(%L, %L)',
      v_order, v_env.user_id
    ),
    'another payment provider is in progress',
    'Paymob is blocked while Kashier owns the order'
  );

  PERFORM public.kashier_test_assert_raises(
    format(
      'SELECT public.begin_paymob_attempt(%L, %L)',
      public.kashier_test_order('gate_paymob_wallet', 'wallet'),
      v_env.user_id
    ),
    'new Paymob wallet attempts are disabled',
    'a fresh wallet order cannot start a Paymob attempt'
  );

  v_card_order := public.kashier_test_order('gate_card', 'card');

  PERFORM public.kashier_test_assert_raises(
    format(
      'SELECT public.begin_kashier_attempt(%L, %L)',
      v_card_order, v_env.user_id
    ),
    'order is not a wallet order',
    'Kashier rejects a card order'
  );

  v_cod_order := public.kashier_test_order('gate_cod', 'cod');

  PERFORM public.kashier_test_assert_raises(
    format(
      'SELECT public.begin_kashier_attempt(%L, %L)',
      v_cod_order, v_env.user_id
    ),
    'order is not a wallet order',
    'Kashier rejects a COD order'
  );

  PERFORM public.kashier_test_assert_raises(
    format(
      'SELECT public.begin_paymob_attempt(%L, %L)',
      v_cod_order, v_env.user_id
    ),
    'order is not a card or wallet order',
    'Paymob rejects a COD order'
  );

  PERFORM public.kashier_test_assert_true(
    (SELECT count(*) FROM public.payment_attempts WHERE order_id = v_cod_order)
      = 0,
    'COD never creates a payment attempt'
  );

  PERFORM public.kashier_test_assert_raises(
    format(
      'SELECT public.begin_kashier_attempt(%L, %L)',
      v_order, gen_random_uuid()
    ),
    'does not belong',
    'Kashier verifies order ownership'
  );
END;
$$;

-- -----------------------------------------------------------------------------
-- 5) Paymob card path is unchanged
-- -----------------------------------------------------------------------------
DO $$
DECLARE
  v_env public.kashier_test_env%ROWTYPE;
  v_order uuid;
  v_attempt uuid;
  v_result jsonb;
  v_amount bigint;
  v_status text;
  v_payment_status text;
  v_payment_method text;
BEGIN
  SELECT * INTO v_env FROM public.kashier_test_env;
  v_order := public.kashier_test_order('paymob_card', 'card');

  SELECT round(total * 100)::bigint INTO v_amount
  FROM public.orders
  WHERE id = v_order;

  v_result := public.begin_paymob_attempt(v_order, v_env.user_id);

  PERFORM public.kashier_test_assert_true(
    v_result ->> 'payment_method' = 'card',
    'Paymob card attempt is created as card'
  );
  PERFORM public.kashier_test_assert_true(
    v_result ->> 'status' = 'created',
    'Paymob card attempt starts created'
  );

  v_attempt := (v_result ->> 'attempt_id')::uuid;

  v_result := public.attach_paymob_intention(
    v_attempt,
    v_env.user_id,
    'intent-card-1',
    'paymob-order-card-1',
    'https://accept.paymob.com/unifiedcheckout/?publicKey=card'
  );

  PERFORM public.kashier_test_assert_true(
    v_result ->> 'status' = 'pending',
    'Paymob card attach still works'
  );

  v_result := public.process_paymob_callback(
    'paymob-card-txn-1',
    'paymob-order-card-1',
    v_attempt::text,
    'TRANSACTION',
    true,
    false,
    v_amount,
    'EGP',
    '{}'::jsonb
  );

  PERFORM public.kashier_test_assert_true(
    v_result ->> 'result' = 'paid',
    'Paymob card callback still settles'
  );

  SELECT status INTO v_status
  FROM public.payment_attempts
  WHERE id = v_attempt;

  SELECT payment_status, payment_method
  INTO v_payment_status, v_payment_method
  FROM public.orders
  WHERE id = v_order;

  PERFORM public.kashier_test_assert_true(
    v_status = 'succeeded',
    'Paymob card attempt succeeded'
  );
  PERFORM public.kashier_test_assert_true(
    v_payment_status = 'paid',
    'Paymob card order is paid'
  );
  PERFORM public.kashier_test_assert_true(
    v_payment_method = 'card',
    'Paymob card order keeps its card method'
  );
END;
$$;

-- -----------------------------------------------------------------------------
-- 6) Kashier callbacks: fail-closed gates and settlement
-- -----------------------------------------------------------------------------
DO $$
DECLARE
  v_env public.kashier_test_env%ROWTYPE;
  v_ctx public.kashier_test_ctx%ROWTYPE;
  v_result jsonb;
  v_status text;
  v_payment_status text;
  v_paid_at timestamptz;
  v_paid_at_after timestamptz;
  v_second_attempt uuid;
  v_second_ref text;
  v_paymob_attempt uuid;
  v_paymob_order uuid;
  v_paymob_begin jsonb;
BEGIN
  SELECT * INTO v_env FROM public.kashier_test_env;

  -- 6a. A SUCCESS without a verified amount is quarantined, then a replay with
  -- a verified amount settles.
  PERFORM public.kashier_test_kashier_attempt('cb_unverified');
  SELECT * INTO v_ctx
  FROM public.kashier_test_ctx
  WHERE name = 'cb_unverified';

  v_result := public.process_kashier_callback(
    'ktx-unverified',
    v_ctx.order_ref,
    null,
    'SUCCESS',
    'wallet',
    null,
    '11334',
    'EGP',
    'pay',
    '{}'::jsonb
  );

  PERFORM public.kashier_test_assert_true(
    v_result ->> 'result' = 'amount_unverified',
    'an unverified SUCCESS amount is not settled'
  );

  SELECT status INTO v_status
  FROM public.payment_attempts
  WHERE id = v_ctx.attempt_id;
  SELECT payment_status INTO v_payment_status
  FROM public.orders
  WHERE id = v_ctx.order_id;

  PERFORM public.kashier_test_assert_true(
    v_status = 'unknown',
    'an unverified SUCCESS quarantines the attempt'
  );
  PERFORM public.kashier_test_assert_true(
    v_payment_status = 'pending',
    'an unverified SUCCESS does not pay the order'
  );

  v_result := public.process_kashier_callback(
    'ktx-unverified',
    v_ctx.order_ref,
    null,
    'SUCCESS',
    'wallet',
    v_ctx.amount_cents,
    '11334',
    'EGP',
    'pay',
    '{}'::jsonb
  );

  PERFORM public.kashier_test_assert_true(
    v_result ->> 'result' = 'paid',
    'a verified replay settles the quarantined attempt'
  );
  PERFORM public.kashier_test_assert_true(
    coalesce((v_result ->> 'duplicate')::boolean, false),
    'the verified replay is recorded as a duplicate delivery'
  );

  -- 6b. A successful non-wallet payment is quarantined.
  PERFORM public.kashier_test_kashier_attempt('cb_method');
  SELECT * INTO v_ctx FROM public.kashier_test_ctx WHERE name = 'cb_method';

  v_result := public.process_kashier_callback(
    'ktx-method',
    v_ctx.order_ref,
    null,
    'SUCCESS',
    'card',
    v_ctx.amount_cents,
    '100.00',
    'EGP',
    'pay',
    '{}'::jsonb
  );

  PERFORM public.kashier_test_assert_true(
    v_result ->> 'result' = 'method_mismatch',
    'a non-wallet SUCCESS is not settled'
  );
  PERFORM public.kashier_test_assert_true(
    (SELECT status FROM public.payment_attempts WHERE id = v_ctx.attempt_id)
      = 'unknown',
    'a non-wallet SUCCESS quarantines the attempt'
  );

  -- 6c. A SUCCESS with no method is quarantined (NULL is not wallet).
  PERFORM public.kashier_test_kashier_attempt('cb_null_method');
  SELECT * INTO v_ctx
  FROM public.kashier_test_ctx
  WHERE name = 'cb_null_method';

  v_result := public.process_kashier_callback(
    'ktx-null-method',
    v_ctx.order_ref,
    null,
    'SUCCESS',
    null,
    v_ctx.amount_cents,
    '100.00',
    'EGP',
    'pay',
    '{}'::jsonb
  );

  PERFORM public.kashier_test_assert_true(
    v_result ->> 'result' = 'method_mismatch',
    'a SUCCESS without a method is not settled'
  );

  -- 6d. Amount mismatch.
  PERFORM public.kashier_test_kashier_attempt('cb_amount');
  SELECT * INTO v_ctx FROM public.kashier_test_ctx WHERE name = 'cb_amount';

  v_result := public.process_kashier_callback(
    'ktx-amount',
    v_ctx.order_ref,
    null,
    'SUCCESS',
    'wallet',
    v_ctx.amount_cents - 1,
    '99.99',
    'EGP',
    'pay',
    '{}'::jsonb
  );

  PERFORM public.kashier_test_assert_true(
    v_result ->> 'result' = 'amount_mismatch',
    'an amount mismatch is not settled'
  );
  PERFORM public.kashier_test_assert_true(
    (SELECT status FROM public.payment_attempts WHERE id = v_ctx.attempt_id)
      = 'disputed',
    'an amount mismatch marks the attempt disputed'
  );
  PERFORM public.kashier_test_assert_true(
    (SELECT payment_status FROM public.orders WHERE id = v_ctx.order_id)
      = 'failed',
    'an amount mismatch fails the order'
  );

  -- 6e. Currency mismatch.
  PERFORM public.kashier_test_kashier_attempt('cb_currency');
  SELECT * INTO v_ctx
  FROM public.kashier_test_ctx
  WHERE name = 'cb_currency';

  v_result := public.process_kashier_callback(
    'ktx-currency',
    v_ctx.order_ref,
    null,
    'SUCCESS',
    'wallet',
    v_ctx.amount_cents,
    '100.00',
    'USD',
    'pay',
    '{}'::jsonb
  );

  PERFORM public.kashier_test_assert_true(
    v_result ->> 'result' = 'amount_mismatch',
    'a currency mismatch is not settled'
  );

  -- 6f. Failure.
  PERFORM public.kashier_test_kashier_attempt('cb_failure');
  SELECT * INTO v_ctx FROM public.kashier_test_ctx WHERE name = 'cb_failure';

  v_result := public.process_kashier_callback(
    'ktx-failure',
    v_ctx.order_ref,
    null,
    'FAILURE',
    'wallet',
    null,
    null,
    'EGP',
    'pay',
    '{}'::jsonb
  );

  PERFORM public.kashier_test_assert_true(
    v_result ->> 'result' = 'failed',
    'a FAILURE marks the attempt failed'
  );
  PERFORM public.kashier_test_assert_true(
    (SELECT status FROM public.payment_attempts WHERE id = v_ctx.attempt_id)
      = 'failed',
    'attempt status is failed'
  );
  PERFORM public.kashier_test_assert_true(
    (SELECT payment_status FROM public.orders WHERE id = v_ctx.order_id)
      = 'failed',
    'order payment status is failed'
  );

  -- 6g. PENDING then SUCCESS, with an idempotent replay.
  PERFORM public.kashier_test_kashier_attempt('cb_pending');
  SELECT * INTO v_ctx FROM public.kashier_test_ctx WHERE name = 'cb_pending';

  v_result := public.process_kashier_callback(
    'ktx-pending',
    v_ctx.order_ref,
    null,
    'PENDING',
    'wallet',
    null,
    null,
    'EGP',
    'pay',
    '{}'::jsonb
  );

  PERFORM public.kashier_test_assert_true(
    v_result ->> 'result' = 'pending',
    'a PENDING callback is recorded'
  );
  PERFORM public.kashier_test_assert_true(
    (SELECT status FROM public.payment_attempts WHERE id = v_ctx.attempt_id)
      = 'pending',
    'a PENDING callback keeps the attempt live'
  );

  v_result := public.process_kashier_callback(
    'ktx-pending',
    v_ctx.order_ref,
    null,
    'SUCCESS',
    'wallet',
    v_ctx.amount_cents,
    '100.00',
    'EGP',
    'pay',
    '{}'::jsonb
  );

  PERFORM public.kashier_test_assert_true(
    v_result ->> 'result' = 'paid',
    'a SUCCESS after PENDING settles'
  );
  PERFORM public.kashier_test_assert_true(
    NOT coalesce((v_result ->> 'duplicate')::boolean, false),
    'a different status is a new delivery'
  );

  SELECT paid_at INTO v_paid_at
  FROM public.orders
  WHERE id = v_ctx.order_id;

  v_result := public.process_kashier_callback(
    'ktx-pending',
    v_ctx.order_ref,
    null,
    'SUCCESS',
    'wallet',
    v_ctx.amount_cents,
    '100.00',
    'EGP',
    'pay',
    '{}'::jsonb
  );

  PERFORM public.kashier_test_assert_true(
    v_result ->> 'result' = 'already_succeeded',
    'a repeated SUCCESS is idempotent'
  );
  PERFORM public.kashier_test_assert_true(
    coalesce((v_result ->> 'duplicate')::boolean, false),
    'a repeated SUCCESS is flagged as a duplicate delivery'
  );

  SELECT paid_at INTO v_paid_at_after
  FROM public.orders
  WHERE id = v_ctx.order_id;

  PERFORM public.kashier_test_assert_true(
    v_paid_at_after IS NOT DISTINCT FROM v_paid_at,
    'a repeated SUCCESS does not rewrite paid_at'
  );

  -- 6h. A second real charge on an already-paid order is disputed.
  PERFORM public.kashier_test_kashier_attempt('cb_duplicate');
  SELECT * INTO v_ctx
  FROM public.kashier_test_ctx
  WHERE name = 'cb_duplicate';

  v_result := public.process_kashier_callback(
    'ktx-duplicate-1',
    v_ctx.order_ref,
    null,
    'SUCCESS',
    'wallet',
    v_ctx.amount_cents,
    '100.00',
    'EGP',
    'pay',
    '{}'::jsonb
  );

  PERFORM public.kashier_test_assert_true(
    v_result ->> 'result' = 'paid',
    'the first payment settles'
  );

  SELECT paid_at INTO v_paid_at
  FROM public.orders
  WHERE id = v_ctx.order_id;

  v_second_ref := gen_random_uuid()::text;

  INSERT INTO public.payment_attempts (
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
    v_ctx.order_id,
    v_env.user_id,
    'kashier',
    'wallet',
    'created',
    v_ctx.amount_cents,
    'EGP',
    v_second_ref
  )
  RETURNING id INTO v_second_attempt;

  v_result := public.process_kashier_callback(
    'ktx-duplicate-2',
    v_second_ref,
    null,
    'SUCCESS',
    'wallet',
    v_ctx.amount_cents,
    '100.00',
    'EGP',
    'pay',
    '{}'::jsonb
  );

  PERFORM public.kashier_test_assert_true(
    v_result ->> 'result' = 'duplicate_payment',
    'a second real charge is recorded as a duplicate payment'
  );
  PERFORM public.kashier_test_assert_true(
    (SELECT status FROM public.payment_attempts WHERE id = v_second_attempt)
      = 'disputed',
    'the second charge is disputed'
  );

  SELECT paid_at INTO v_paid_at_after
  FROM public.orders
  WHERE id = v_ctx.order_id;

  PERFORM public.kashier_test_assert_true(
    v_paid_at_after IS NOT DISTINCT FROM v_paid_at,
    'the second charge does not rewrite paid_at'
  );

  -- 6i. A success on a canceled order becomes a refund obligation.
  PERFORM public.kashier_test_kashier_attempt('cb_canceled');
  SELECT * INTO v_ctx
  FROM public.kashier_test_ctx
  WHERE name = 'cb_canceled';

  UPDATE public.orders
  SET status = 'CANCELED'::public.order_status,
      updated_at = now()
  WHERE id = v_ctx.order_id;

  v_result := public.process_kashier_callback(
    'ktx-canceled',
    v_ctx.order_ref,
    null,
    'SUCCESS',
    'wallet',
    v_ctx.amount_cents,
    '100.00',
    'EGP',
    'pay',
    '{}'::jsonb
  );

  PERFORM public.kashier_test_assert_true(
    v_result ->> 'result' = 'paid_on_canceled_order',
    'a success on a canceled order is recorded'
  );
  PERFORM public.kashier_test_assert_true(
    (SELECT payment_status FROM public.orders WHERE id = v_ctx.order_id)
      = 'refund_pending',
    'a canceled paid order needs a refund'
  );

  -- 6j. An uncorrelated event is recorded, never settled.
  v_result := public.process_kashier_callback(
    'ktx-unknown',
    gen_random_uuid()::text,
    null,
    'SUCCESS',
    'wallet',
    10000,
    '100.00',
    'EGP',
    'pay',
    '{}'::jsonb
  );

  PERFORM public.kashier_test_assert_true(
    v_result ->> 'result' = 'unknown_attempt',
    'an uncorrelated event is recorded as unknown_attempt'
  );
  PERFORM public.kashier_test_assert_true(
    (SELECT result FROM public.kashier_webhook_events
     WHERE kashier_transaction_id = 'ktx-unknown'
       AND kashier_status = 'SUCCESS')
      = 'unknown_attempt',
    'the unknown event result is stored for support'
  );

  -- 6k. An unhandled status never settles.
  PERFORM public.kashier_test_kashier_attempt('cb_unhandled');
  SELECT * INTO v_ctx
  FROM public.kashier_test_ctx
  WHERE name = 'cb_unhandled';

  v_result := public.process_kashier_callback(
    'ktx-unhandled',
    v_ctx.order_ref,
    null,
    'APPROVED',
    'wallet',
    null,
    null,
    'EGP',
    'pay',
    '{}'::jsonb
  );

  PERFORM public.kashier_test_assert_true(
    v_result ->> 'result' = 'unhandled_status',
    'an unknown status is recorded without settling'
  );
  PERFORM public.kashier_test_assert_true(
    (SELECT status FROM public.payment_attempts WHERE id = v_ctx.attempt_id)
      = 'pending',
    'an unknown status leaves the attempt unchanged'
  );

  -- 6l. A merchant reference that contradicts the stored one is refused.
  PERFORM public.kashier_test_kashier_attempt('cb_mismatch');
  SELECT * INTO v_ctx FROM public.kashier_test_ctx WHERE name = 'cb_mismatch';

  UPDATE public.payment_attempts
  SET kashier_order_id = 'kashier-order-mismatch'
  WHERE id = v_ctx.attempt_id;

  v_result := public.process_kashier_callback(
    'ktx-mismatch',
    'wrong-merchant-reference',
    'kashier-order-mismatch',
    'SUCCESS',
    'wallet',
    v_ctx.amount_cents,
    '100.00',
    'EGP',
    'pay',
    '{}'::jsonb
  );

  PERFORM public.kashier_test_assert_true(
    v_result ->> 'result' = 'merchant_order_mismatch',
    'a contradictory merchant reference is refused'
  );

  -- 6m. Kashier cannot correlate to a live Paymob attempt.
  v_paymob_order := public.kashier_test_order('cb_cross_paymob', 'card');
  v_paymob_begin := public.begin_paymob_attempt(
    v_paymob_order, v_env.user_id
  );
  v_paymob_attempt := (v_paymob_begin ->> 'attempt_id')::uuid;

  v_result := public.process_kashier_callback(
    'ktx-cross-provider',
    v_paymob_attempt::text,
    null,
    'SUCCESS',
    'wallet',
    (v_paymob_begin ->> 'amount_cents')::bigint,
    '100.00',
    'EGP',
    'pay',
    '{}'::jsonb
  );

  PERFORM public.kashier_test_assert_true(
    v_result ->> 'result' = 'unknown_attempt',
    'a Kashier callback cannot settle a Paymob attempt'
  );
  PERFORM public.kashier_test_assert_true(
    (SELECT status FROM public.payment_attempts WHERE id = v_paymob_attempt)
      = 'created',
    'the Paymob attempt is untouched'
  );
END;
$$;

-- -----------------------------------------------------------------------------
-- 7) Phase 1.2 Safety Hardening: Replay, Unknown, Session Lifecycle, Deletion
-- -----------------------------------------------------------------------------
DO $$
DECLARE
  v_env public.kashier_test_env%ROWTYPE;
  v_ctx public.kashier_test_ctx%ROWTYPE;
  v_result jsonb;
  v_event_id bigint;
  v_attempt_id uuid;
  v_order_id uuid;
  v_begin jsonb;
  v_session_res jsonb;
  v_del_count integer;
  v_status text;
  v_processing_state text;
  v_replay_res jsonb;
BEGIN
  SELECT * INTO v_env FROM public.kashier_test_env;

  -- 7a. Replay RPC: Quarantined SUCCESS -> Replay with verified unit -> Settles
  PERFORM public.kashier_test_kashier_attempt('p12_replay_ok');
  SELECT * INTO v_ctx FROM public.kashier_test_ctx WHERE name = 'p12_replay_ok';

  v_result := public.process_kashier_callback(
    'ktx-p12-replay-1',
    v_ctx.order_ref,
    null,
    'SUCCESS',
    'wallet',
    null,
    '100.00',
    'EGP',
    'pay',
    '{"sample":"payload"}'::jsonb
  );

  PERFORM public.kashier_test_assert_true(
    v_result ->> 'result' = 'amount_unverified',
    'p12: SUCCESS without unit is quarantined'
  );

  SELECT id, processing_state INTO v_event_id, v_processing_state
  FROM public.kashier_webhook_events
  WHERE kashier_transaction_id = 'ktx-p12-replay-1';

  PERFORM public.kashier_test_assert_true(
    v_processing_state = 'quarantined',
    'p12: event is in quarantined state'
  );

  -- Delivery count is 1
  SELECT count(*) INTO v_del_count
  FROM public.kashier_webhook_deliveries
  WHERE event_id = v_event_id;

  PERFORM public.kashier_test_assert_true(
    v_del_count = 1,
    'p12: initial delivery is stored'
  );

  -- Replay with invalid unit raises exception
  PERFORM public.kashier_test_assert_raises(
    format('SELECT public.replay_kashier_webhook_event(%s, %L, %L)', v_event_id, 'invalid_unit', 'test_actor'),
    'amount unit must be major or minor',
    'p12: invalid amount unit is rejected'
  );

  -- Successful replay with 'major'
  v_replay_res := public.replay_kashier_webhook_event(
    v_event_id,
    'major',
    'audit_operator'
  );

  PERFORM public.kashier_test_assert_true(
    (v_replay_res ->> 'settled')::boolean = true,
    'p12: valid replay settles the quarantined payment'
  );

  SELECT status INTO v_status
  FROM public.payment_attempts
  WHERE id = v_ctx.attempt_id;

  PERFORM public.kashier_test_assert_true(
    v_status = 'succeeded',
    'p12: payment attempt is now succeeded'
  );

  SELECT payment_status INTO v_status
  FROM public.orders
  WHERE id = v_ctx.order_id;

  PERFORM public.kashier_test_assert_true(
    v_status = 'paid',
    'p12: order payment_status is now paid'
  );

  SELECT processing_state INTO v_processing_state
  FROM public.kashier_webhook_events
  WHERE id = v_event_id;

  PERFORM public.kashier_test_assert_true(
    v_processing_state = 'settled',
    'p12: event processing_state is now settled'
  );

  -- Delivery count is now 2 (original incoming + replay)
  SELECT count(*) INTO v_del_count
  FROM public.kashier_webhook_deliveries
  WHERE event_id = v_event_id;

  PERFORM public.kashier_test_assert_true(
    v_del_count = 2,
    'p12: replay appends an audited delivery row'
  );

  -- Replay twice is rejected (never double settle)
  PERFORM public.kashier_test_assert_raises(
    format('SELECT public.replay_kashier_webhook_event(%s, %L, %L)', v_event_id, 'major', 'audit_operator'),
    'webhook event is not eligible for amount replay',
    'p12: double replay is prevented'
  );

  -- 7b. Replay RPC: Non-wallet preserved event is rejected from replay
  PERFORM public.kashier_test_kashier_attempt('p12_replay_card');
  SELECT * INTO v_ctx FROM public.kashier_test_ctx WHERE name = 'p12_replay_card';

  v_result := public.process_kashier_callback(
    'ktx-p12-replay-card',
    v_ctx.order_ref,
    null,
    'SUCCESS',
    'card',
    null,
    '100.00',
    'EGP',
    'pay',
    '{}'::jsonb
  );

  SELECT id INTO v_event_id
  FROM public.kashier_webhook_events
  WHERE kashier_transaction_id = 'ktx-p12-replay-card';

  -- Force event to quarantined/amount_unverified to test replay method guard
  UPDATE public.kashier_webhook_events
  SET processing_state = 'quarantined', result = 'amount_unverified'
  WHERE id = v_event_id;

  v_replay_res := public.replay_kashier_webhook_event(v_event_id, 'major', 'audit_operator');

  PERFORM public.kashier_test_assert_true(
    v_replay_res ->> 'result' = 'replay_not_wallet',
    'p12: non-wallet replay is refused'
  );

  -- 7c. Immutable Unknown Invariants: PENDING/FAILURE cannot downgrade UNKNOWN
  PERFORM public.kashier_test_kashier_attempt('p12_unknown');
  SELECT * INTO v_ctx FROM public.kashier_test_ctx WHERE name = 'p12_unknown';

  UPDATE public.payment_attempts
  SET status = 'unknown', unknown_since = now()
  WHERE id = v_ctx.attempt_id;

  -- PENDING callback on unknown attempt
  v_result := public.process_kashier_callback(
    'ktx-p12-unk-pend',
    v_ctx.order_ref,
    null,
    'PENDING',
    'wallet',
    null,
    null,
    'EGP',
    'pay',
    '{}'::jsonb
  );

  PERFORM public.kashier_test_assert_true(
    v_result ->> 'result' = 'unknown_preserved',
    'p12: PENDING cannot downgrade unknown attempt'
  );

  -- FAILURE callback on unknown attempt
  v_result := public.process_kashier_callback(
    'ktx-p12-unk-fail',
    v_ctx.order_ref,
    null,
    'FAILURE',
    'wallet',
    null,
    null,
    'EGP',
    'pay',
    '{}'::jsonb
  );

  PERFORM public.kashier_test_assert_true(
    v_result ->> 'result' = 'unknown_preserved',
    'p12: FAILURE cannot downgrade unknown attempt'
  );

  -- attach_kashier_session on unknown attempt raises exception
  PERFORM public.kashier_test_assert_raises(
    format('SELECT public.attach_kashier_session(%L, %L, %L, %L)', v_ctx.attempt_id, v_env.user_id, 'sess-test', 'https://test-api.kashier.io/pay'),
    'cannot attach a session to an attempt in unknown state',
    'p12: attach cannot downgrade unknown attempt'
  );

  -- begin_kashier_attempt is blocked while unknown attempt exists
  v_begin := public.begin_kashier_attempt(v_ctx.order_id, v_env.user_id);

  PERFORM public.kashier_test_assert_true(
    (v_begin ->> 'blocked')::boolean = true
      AND v_begin ->> 'reason' = 'payment_outcome_unknown',
    'p12: unknown attempt blocks new session creation'
  );

  -- resolve_kashier_attempt resolves unknown attempt with operator audit
  v_result := public.resolve_kashier_attempt(
    v_ctx.attempt_id,
    'failed',
    'verified bank void',
    'manual_ops_agent'
  );

  PERFORM public.kashier_test_assert_true(
    (v_result ->> 'updated')::boolean = true,
    'p12: explicit operator reconciliation resolves unknown'
  );

  SELECT status INTO v_status
  FROM public.payment_attempts
  WHERE id = v_ctx.attempt_id;

  PERFORM public.kashier_test_assert_true(
    v_status = 'failed',
    'p12: resolved attempt status is failed'
  );

  -- 7d. Provider session observation: Terminal status releases lock
  PERFORM public.kashier_test_kashier_attempt('p12_session_term');
  SELECT * INTO v_ctx FROM public.kashier_test_ctx WHERE name = 'p12_session_term';

  v_session_res := public.record_kashier_session_status(
    v_ctx.attempt_id,
    'EXPIRED',
    now(),
    null,
    v_ctx.order_ref,
    '100.00',
    'EGP',
    'verify_poll'
  );

  PERFORM public.kashier_test_assert_true(
    (v_session_res ->> 'released')::boolean = true,
    'p12: confirmed EXPIRED session releases the one-live lock'
  );

  -- Provider session observation: Money moved preserves lock as unknown
  PERFORM public.kashier_test_kashier_attempt('p12_session_money');
  SELECT * INTO v_ctx FROM public.kashier_test_ctx WHERE name = 'p12_session_money';

  v_session_res := public.record_kashier_session_status(
    v_ctx.attempt_id,
    'PAID',
    now(),
    null,
    v_ctx.order_ref,
    '100.00',
    'EGP',
    'verify_poll'
  );

  PERFORM public.kashier_test_assert_true(
    (v_session_res ->> 'released')::boolean = false
      AND v_session_res ->> 'outcome' = 'provider_money_moved',
    'p12: PAID session observation quarantines as unknown and does not release lock'
  );

  -- 7e. Order deletion protection
  PERFORM public.kashier_test_kashier_attempt('p12_order_del');
  SELECT * INTO v_ctx FROM public.kashier_test_ctx WHERE name = 'p12_order_del';

  -- Deletion of order with pending Kashier attempt is rejected
  PERFORM public.kashier_test_assert_raises(
    format('DELETE FROM public.orders WHERE id = %L', v_ctx.order_id),
    'orders with a Kashier payment that may still be chargeable cannot be deleted',
    'p12: order deletion blocked with active Kashier attempt'
  );

  -- Deletion of order with non-terminal failed Kashier attempt is rejected
  UPDATE public.payment_attempts
  SET status = 'failed', kashier_session_terminal_at = NULL
  WHERE id = v_ctx.attempt_id;

  PERFORM public.kashier_test_assert_raises(
    format('DELETE FROM public.orders WHERE id = %L', v_ctx.order_id),
    'orders with a Kashier payment that may still be chargeable cannot be deleted',
    'p12: order deletion blocked with unconfirmed terminal session'
  );

  -- When session is confirmed terminal, deletion succeeds
  UPDATE public.payment_attempts
  SET kashier_session_terminal_at = now()
  WHERE id = v_ctx.attempt_id;

  DELETE FROM public.orders WHERE id = v_ctx.order_id;
  PERFORM public.kashier_test_assert_true(
    NOT EXISTS (SELECT 1 FROM public.orders WHERE id = v_ctx.order_id),
    'p12: order deletion permitted after verified terminal session'
  );

  -- 7f. Targeted Fix: Missing and Empty Merchant Reference Cannot Settle
  PERFORM public.kashier_test_kashier_attempt('p12_merchant_ref');
  SELECT * INTO v_ctx FROM public.kashier_test_ctx WHERE name = 'p12_merchant_ref';

  -- Correlate by kashier_order_id, but omit p_merchant_order_id entirely (NULL)
  UPDATE public.payment_attempts
  SET kashier_order_id = 'kashier-ord-test-missing'
  WHERE id = v_ctx.attempt_id;

  v_result := public.process_kashier_callback(
    'ktx-p12-ref-missing',
    null,
    'kashier-ord-test-missing',
    'SUCCESS',
    'wallet',
    v_ctx.amount_cents,
    '100.00',
    'EGP',
    'pay',
    '{}'::jsonb
  );

  PERFORM public.kashier_test_assert_true(
    v_result ->> 'result' = 'merchant_order_missing',
    'p12: missing merchant order id returns merchant_order_missing and does not settle'
  );

  SELECT status INTO v_status FROM public.payment_attempts WHERE id = v_ctx.attempt_id;
  PERFORM public.kashier_test_assert_true(
    v_status = 'pending',
    'p12: attempt status is not settled when merchant order id is missing'
  );

  -- Empty string merchant reference
  v_result := public.process_kashier_callback(
    'ktx-p12-ref-empty',
    '   ',
    'kashier-ord-test-missing',
    'SUCCESS',
    'wallet',
    v_ctx.amount_cents,
    '100.00',
    'EGP',
    'pay',
    '{}'::jsonb
  );

  PERFORM public.kashier_test_assert_true(
    v_result ->> 'result' = 'merchant_order_missing',
    'p12: empty merchant order id returns merchant_order_missing'
  );

  -- 7g. Targeted Fix: Transaction Identity Protection across Multiple Transactions
  PERFORM public.kashier_test_kashier_attempt('p12_txn_identity');
  SELECT * INTO v_ctx FROM public.kashier_test_ctx WHERE name = 'p12_txn_identity';

  -- First SUCCESS arrives with TXN-ALPHA (quarantined due to NULL cents)
  v_result := public.process_kashier_callback(
    'TXN-ALPHA',
    v_ctx.order_ref,
    null,
    'SUCCESS',
    'wallet',
    null,
    '100.00',
    'EGP',
    'pay',
    '{}'::jsonb
  );

  PERFORM public.kashier_test_assert_true(
    v_result ->> 'result' = 'amount_unverified',
    'p12: first transaction quarantined'
  );

  -- Second SUCCESS arrives with DIFFERENT transaction ID (TXN-BETA)
  v_result := public.process_kashier_callback(
    'TXN-BETA',
    v_ctx.order_ref,
    null,
    'SUCCESS',
    'wallet',
    v_ctx.amount_cents,
    '100.00',
    'EGP',
    'pay',
    '{}'::jsonb
  );

  PERFORM public.kashier_test_assert_true(
    v_result ->> 'result' = 'duplicate_payment',
    'p12: conflicting transaction ID returns duplicate_payment without settling'
  );

  SELECT kashier_transaction_id INTO v_status
  FROM public.payment_attempts
  WHERE id = v_ctx.attempt_id;

  PERFORM public.kashier_test_assert_true(
    v_status = 'TXN-ALPHA',
    'p12: original transaction ID TXN-ALPHA is preserved and not overwritten'
  );

  -- 7h. Targeted Fix: Amount Mismatch Keeps Order Status Pending (Never Failed)
  PERFORM public.kashier_test_kashier_attempt('p12_amt_mismatch');
  SELECT * INTO v_ctx FROM public.kashier_test_ctx WHERE name = 'p12_amt_mismatch';

  v_result := public.process_kashier_callback(
    'TXN-AMT-FAIL',
    v_ctx.order_ref,
    null,
    'SUCCESS',
    'wallet',
    v_ctx.amount_cents + 5000, -- Mismatched amount
    '150.00',
    'EGP',
    'pay',
    '{}'::jsonb
  );

  PERFORM public.kashier_test_assert_true(
    v_result ->> 'result' = 'amount_mismatch',
    'p12: amount mismatch recorded'
  );

  SELECT payment_status INTO v_status
  FROM public.orders
  WHERE id = v_ctx.order_id;

  PERFORM public.kashier_test_assert_true(
    v_status = 'pending',
    'p12: order payment_status remains pending (NOT failed) after amount mismatch'
  );

  -- begin_kashier_attempt blocks on disputed attempt
  v_begin := public.begin_kashier_attempt(v_ctx.order_id, v_env.user_id);
  PERFORM public.kashier_test_assert_true(
    (v_begin ->> 'blocked')::boolean = true,
    'p12: begin_kashier_attempt blocks new attempt when previous attempt is disputed/unknown'
  );

  -- 7i. Targeted Fix: FAILURE after Quarantined SUCCESS Cannot Downgrade Attempt
  PERFORM public.kashier_test_kashier_attempt('p12_fail_after_success');
  SELECT * INTO v_ctx FROM public.kashier_test_ctx WHERE name = 'p12_fail_after_success';

  -- Quarantined SUCCESS
  PERFORM public.process_kashier_callback(
    'TXN-INIT-SUCC',
    v_ctx.order_ref,
    null,
    'SUCCESS',
    'wallet',
    null,
    '100.00',
    'EGP',
    'pay',
    '{}'::jsonb
  );

  -- Subsequent FAILURE callback for the same order
  v_result := public.process_kashier_callback(
    'TXN-INIT-SUCC',
    v_ctx.order_ref,
    null,
    'FAILURE',
    'wallet',
    null,
    null,
    'EGP',
    'pay',
    '{}'::jsonb
  );

  PERFORM public.kashier_test_assert_true(
    v_result ->> 'result' = 'unknown_preserved',
    'p12: FAILURE after SUCCESS preserves unknown quarantine and does not downgrade to failed'
  );

  SELECT status INTO v_status
  FROM public.payment_attempts
  WHERE id = v_ctx.attempt_id;

  PERFORM public.kashier_test_assert_true(
    v_status = 'unknown',
    'p12: attempt status remains unknown'
  );

END;
$$;

-- -----------------------------------------------------------------------------
-- 8) Late Session Attachment & Terminal State Regression Tests (Phase 1.3)
-- -----------------------------------------------------------------------------
DO $$
DECLARE
  v_env public.kashier_test_env%ROWTYPE;
  v_ctx public.kashier_test_ctx%ROWTYPE;
  v_begin jsonb;
  v_result jsonb;
  v_attempt uuid;
  v_status text;
  v_order_status text;
  v_session text;
  v_url text;
  v_att_pre public.payment_attempts%ROWTYPE;
  v_att_post public.payment_attempts%ROWTYPE;
BEGIN
  SELECT * INTO v_env FROM public.kashier_test_env LIMIT 1;

  -- 8a. Test 1: Late attachment after successful settlement cannot downgrade attempt
  PERFORM public.kashier_test_kashier_attempt('p13_settled_late_attach');
  SELECT * INTO v_ctx FROM public.kashier_test_ctx WHERE name = 'p13_settled_late_attach';

  -- Settle successfully via kashier_settle_success_core
  v_result := public.kashier_settle_success_core(
    v_ctx.attempt_id,
    'TXN-SETTLED-LATE',
    v_ctx.amount_cents,
    'EGP'
  );
  PERFORM public.kashier_test_assert_true(
    v_result ->> 'result' IN ('paid', 'already_succeeded'),
    'p13: attempt settled as succeeded'
  );

  -- Capture pre-attachment state
  SELECT * INTO v_att_pre
  FROM public.payment_attempts
  WHERE id = v_ctx.attempt_id;
  PERFORM public.kashier_test_assert_true(
    v_att_pre.status = 'succeeded',
    'p13: pre-attach status is succeeded'
  );

  -- Delayed attachment request arrives after settlement
  PERFORM public.kashier_test_assert_raises(
    format('SELECT public.attach_kashier_session_v2(%L, %L, %L, %L, %L)',
      v_ctx.attempt_id, v_env.user_id, 'sess-late-1', 'https://test-checkout.kashier.io/late', now() + interval '30 minutes'),
    'payment attempt is not open',
    'p13: late attachment after success is rejected'
  );

  -- Verify attempt and order remain in authoritative settled state
  SELECT * INTO v_att_post
  FROM public.payment_attempts
  WHERE id = v_ctx.attempt_id;

  PERFORM public.kashier_test_assert_true(
    v_att_post.status = 'succeeded',
    'p13: attempt remains succeeded, not downgraded to unknown'
  );
  PERFORM public.kashier_test_assert_true(
    v_att_post.kashier_transaction_id = 'TXN-SETTLED-LATE',
    'p13: transaction ID is preserved'
  );
  PERFORM public.kashier_test_assert_true(
    v_att_post.kashier_session_id = v_att_pre.kashier_session_id,
    'p13: session ID is not overwritten by late request'
  );
  PERFORM public.kashier_test_assert_true(
    v_att_post.completed_at IS NOT NULL AND v_att_post.completed_at = v_att_pre.completed_at,
    'p13: settlement timestamp preserved'
  );

  SELECT payment_status INTO v_status
  FROM public.orders
  WHERE id = v_ctx.order_id;

  PERFORM public.kashier_test_assert_true(
    v_status = 'paid',
    'p13: order remains paid'
  );

  -- 8b. Test 2: Late attachment after disputed settlement cannot mutate attempt
  PERFORM public.kashier_test_kashier_attempt('p13_disputed_late_attach');
  SELECT * INTO v_ctx FROM public.kashier_test_ctx WHERE name = 'p13_disputed_late_attach';

  -- Cause dispute via amount mismatch
  PERFORM public.process_kashier_callback(
    'TXN-DISP-LATE',
    v_ctx.order_ref,
    null,
    'SUCCESS',
    'wallet',
    v_ctx.amount_cents + 1000,
    '150.00',
    'EGP',
    'pay',
    '{}'::jsonb
  );

  SELECT status INTO v_status
  FROM public.payment_attempts
  WHERE id = v_ctx.attempt_id;
  PERFORM public.kashier_test_assert_true(
    v_status = 'disputed',
    'p13: attempt is disputed'
  );

  -- Delayed attachment request
  PERFORM public.kashier_test_assert_raises(
    format('SELECT public.attach_kashier_session_v2(%L, %L, %L, %L, %L)',
      v_ctx.attempt_id, v_env.user_id, 'sess-late-disp', 'https://test-checkout.kashier.io/late-disp', now() + interval '30 minutes'),
    'payment attempt is not open',
    'p13: late attachment on disputed attempt is rejected'
  );

  SELECT status INTO v_status
  FROM public.payment_attempts
  WHERE id = v_ctx.attempt_id;
  PERFORM public.kashier_test_assert_true(
    v_status = 'disputed',
    'p13: disputed attempt remains disputed and not converted to unknown'
  );

  -- 8c. Test 3: Unknown attempt rejects attachment and remains quarantined
  PERFORM public.kashier_test_kashier_attempt('p13_unknown_protect');
  SELECT * INTO v_ctx FROM public.kashier_test_ctx WHERE name = 'p13_unknown_protect';

  -- Transition to unknown via uncertain callback
  PERFORM public.process_kashier_callback(
    'TXN-UNK-LATE',
    v_ctx.order_ref,
    null,
    'UNKNOWN_STATUS',
    'wallet',
    v_ctx.amount_cents,
    '100.00',
    'EGP',
    'pay',
    '{}'::jsonb
  );

  SELECT status INTO v_status
  FROM public.payment_attempts
  WHERE id = v_ctx.attempt_id;
  PERFORM public.kashier_test_assert_true(
    v_status = 'unknown',
    'p13: attempt is quarantined as unknown'
  );

  PERFORM public.kashier_test_assert_raises(
    format('SELECT public.attach_kashier_session(%L, %L, %L, %L)',
      v_ctx.attempt_id, v_env.user_id, 'sess-unk', 'https://test-checkout.kashier.io/pay'),
    'cannot attach a session to an attempt in unknown state',
    'p13: cannot attach session to attempt in unknown state'
  );

  SELECT status INTO v_status
  FROM public.payment_attempts
  WHERE id = v_ctx.attempt_id;
  PERFORM public.kashier_test_assert_true(
    v_status = 'unknown',
    'p13: attempt remains quarantined as unknown'
  );

  -- 8d. Test 4: Non-payable order with a mutable created attempt is safely quarantined
  PERFORM public.kashier_test_order('p13_non_payable_created', 'wallet');
  SELECT * INTO v_ctx FROM public.kashier_test_ctx WHERE name = 'p13_non_payable_created';

  -- Begin attempt (leaves attempt in 'created' status)
  v_begin := public.begin_kashier_attempt(v_ctx.order_id, v_env.user_id);
  v_attempt := (v_begin ->> 'attempt_id')::uuid;

  -- Customer cancels order before session is attached
  UPDATE public.orders
  SET status = 'CANCELED'::public.order_status,
      updated_at = now()
  WHERE id = v_ctx.order_id;

  -- Attach session to the 'created' attempt on the now-canceled order
  v_result := public.attach_kashier_session_v2(
    v_attempt,
    v_env.user_id,
    'sess-race-canceled',
    'https://test-checkout.kashier.io/pay-canceled',
    now() + interval '45 minutes'
  );

  PERFORM public.kashier_test_assert_true(
    (v_result ->> 'attached')::boolean = false
      AND (v_result ->> 'order_payable')::boolean = false
      AND v_result ->> 'status' = 'unknown'
      AND v_result ->> 'reason' = 'order_not_payable',
    'p13: created attempt on non-payable order returns attached=false and status=unknown'
  );

  SELECT status, kashier_session_id, checkout_url INTO v_status, v_session, v_url
  FROM public.payment_attempts
  WHERE id = v_attempt;

  PERFORM public.kashier_test_assert_true(
    v_status = 'unknown' AND v_session = 'sess-race-canceled' AND v_url = 'https://test-checkout.kashier.io/pay-canceled',
    'p13: created attempt safely quarantined with provider session details preserved'
  );

  -- 8e. Test 5: Pending attachment on valid created attempt succeeds normally
  PERFORM public.kashier_test_order('p13_pending_attach_normal', 'wallet');
  SELECT * INTO v_ctx FROM public.kashier_test_ctx WHERE name = 'p13_pending_attach_normal';

  v_begin := public.begin_kashier_attempt(v_ctx.order_id, v_env.user_id);
  v_attempt := (v_begin ->> 'attempt_id')::uuid;

  v_result := public.attach_kashier_session_v2(
    v_attempt,
    v_env.user_id,
    'sess-normal-pending',
    'https://test-checkout.kashier.io/normal-pending',
    now() + interval '50 minutes'
  );

  PERFORM public.kashier_test_assert_true(
    (v_result ->> 'attached')::boolean = true
      AND (v_result ->> 'order_payable')::boolean = true
      AND v_result ->> 'status' = 'pending'
      AND v_result ->> 'session_id' = 'sess-normal-pending',
    'p13: normal attachment returns attached=true, pending status'
  );

  SELECT status, payment_status INTO v_status, v_order_status
  FROM public.payment_attempts a
  JOIN public.orders o ON o.id = a.order_id
  WHERE a.id = v_attempt;

  PERFORM public.kashier_test_assert_true(
    v_status = 'pending' AND v_order_status = 'pending',
    'p13: attempt and order both transitioned to pending'
  );

  -- 8f. Test 6: Repeated and conflicting attachment requests
  -- Repeated attachment of the SAME session on pending attempt is idempotent
  v_result := public.attach_kashier_session_v2(
    v_attempt,
    v_env.user_id,
    'sess-normal-pending',
    'https://test-checkout.kashier.io/normal-pending',
    now() + interval '50 minutes'
  );
  PERFORM public.kashier_test_assert_true(
    (v_result ->> 'attached')::boolean = true AND v_result ->> 'status' = 'pending',
    'p13: repeated attachment of same session is idempotent'
  );

  -- Attachment with a DIFFERENT session ID on pending attempt is rejected
  PERFORM public.kashier_test_assert_raises(
    format('SELECT public.attach_kashier_session_v2(%L, %L, %L, %L, %L)',
      v_attempt, v_env.user_id, 'sess-conflict', 'https://test-checkout.kashier.io/conflict', now() + interval '50 minutes'),
    'payment attempt already has a Kashier session',
    'p13: attachment with differing session ID on pending attempt is rejected'
  );

  -- 8g. Test 7: Canceled order with late successful payment follows refund_pending; late attachment cannot downgrade
  PERFORM public.kashier_test_kashier_attempt('p13_canceled_then_paid');
  SELECT * INTO v_ctx FROM public.kashier_test_ctx WHERE name = 'p13_canceled_then_paid';

  -- Customer cancels order while payment was in-flight
  UPDATE public.orders
  SET status = 'CANCELED'::public.order_status,
      updated_at = now()
  WHERE id = v_ctx.order_id;

  -- Webhook arrives and settles successfully
  v_result := public.kashier_settle_success_core(
    v_ctx.attempt_id,
    'TXN-CANCELED-SUCC',
    v_ctx.amount_cents,
    'EGP'
  );

  SELECT payment_status INTO v_status
  FROM public.orders
  WHERE id = v_ctx.order_id;

  PERFORM public.kashier_test_assert_true(
    v_status = 'refund_pending',
    'p13: canceled order with successful payment enters refund_pending'
  );

  -- Delayed session attachment request arriving afterward
  PERFORM public.kashier_test_assert_raises(
    format('SELECT public.attach_kashier_session_v2(%L, %L, %L, %L, %L)',
      v_ctx.attempt_id, v_env.user_id, 'sess-late-canceled-succ', 'https://test-checkout.kashier.io/pay', now() + interval '30 minutes'),
    'payment attempt is not open',
    'p13: late attachment after refund_pending success is rejected'
  );

  SELECT status INTO v_status
  FROM public.payment_attempts
  WHERE id = v_ctx.attempt_id;
  PERFORM public.kashier_test_assert_true(
    v_status = 'succeeded',
    'p13: attempt remains succeeded'
  );

  SELECT payment_status INTO v_status
  FROM public.orders
  WHERE id = v_ctx.order_id;
  PERFORM public.kashier_test_assert_true(
    v_status = 'refund_pending',
    'p13: order remains refund_pending'
  );

  -- 8h. Test 8: Other provider isolation (Paymob attempt cannot be attached via Kashier RPC)
  PERFORM public.kashier_test_order('p13_paymob_card_iso', 'card');
  SELECT * INTO v_ctx FROM public.kashier_test_ctx WHERE name = 'p13_paymob_card_iso';

  -- Create Paymob attempt directly
  INSERT INTO public.payment_attempts (
    id, order_id, user_id, provider, method, status, amount_cents, currency
  ) VALUES (
    gen_random_uuid(), v_ctx.order_id, v_env.user_id, 'paymob', 'card', 'created', v_ctx.amount_cents, 'EGP'
  ) RETURNING id INTO v_attempt;

  PERFORM public.kashier_test_assert_raises(
    format('SELECT public.attach_kashier_session(%L, %L, %L, %L)',
      v_attempt, v_env.user_id, 'sess-paymob-leak', 'https://test-checkout.kashier.io/leak'),
    'payment attempt is not open',
    'p13: Paymob attempt cannot be modified by Kashier attachment RPC'
  );

  SELECT status, provider INTO v_status, v_session
  FROM public.payment_attempts
  WHERE id = v_attempt;

  PERFORM public.kashier_test_assert_true(
    v_status = 'created' AND v_session = 'paymob',
    'p13: Paymob attempt completely untouched'
  );

  -- 8i. Test 9: record_kashier_session_status on succeeded attempt returns already_terminal
  PERFORM public.kashier_test_kashier_attempt('p13_session_status_succeeded');
  SELECT * INTO v_ctx FROM public.kashier_test_ctx WHERE name = 'p13_session_status_succeeded';

  v_result := public.kashier_settle_success_core(
    v_ctx.attempt_id,
    'TXN-TERM-SUCC-1',
    v_ctx.amount_cents,
    'EGP'
  );
  PERFORM public.kashier_test_assert_true(
    v_result ->> 'result' IN ('paid', 'already_succeeded'),
    'p13: attempt settled as succeeded'
  );

  -- Provider verification observation arrives reporting OPENED
  v_result := public.record_kashier_session_status(
    v_ctx.attempt_id,
    'OPENED',
    now(),
    null,
    v_ctx.order_ref,
    '100.00',
    'EGP',
    'verify_poll'
  );

  PERFORM public.kashier_test_assert_true(
    (v_result ->> 'outcome') = 'already_terminal'
      AND (v_result ->> 'released')::boolean = false
      AND (v_result ->> 'attempt_status') = 'succeeded',
    'p13: record_kashier_session_status on succeeded attempt returns already_terminal and released=false'
  );

  SELECT * INTO v_att_post
  FROM public.payment_attempts
  WHERE id = v_ctx.attempt_id;

  PERFORM public.kashier_test_assert_true(
    v_att_post.status = 'succeeded'
      AND v_att_post.kashier_transaction_id = 'TXN-TERM-SUCC-1',
    'p13: succeeded attempt status and transaction ID preserved'
  );

  SELECT payment_status INTO v_status
  FROM public.orders
  WHERE id = v_ctx.order_id;

  PERFORM public.kashier_test_assert_true(
    v_status = 'paid',
    'p13: order remains paid'
  );

  -- 8j. Test 10: record_kashier_session_status on disputed attempt returns already_terminal
  PERFORM public.kashier_test_kashier_attempt('p13_session_status_disputed');
  SELECT * INTO v_ctx FROM public.kashier_test_ctx WHERE name = 'p13_session_status_disputed';

  -- Dispute attempt via amount mismatch callback
  PERFORM public.process_kashier_callback(
    'TXN-TERM-DISP-1',
    v_ctx.order_ref,
    null,
    'SUCCESS',
    'wallet',
    v_ctx.amount_cents + 2000,
    '120.00',
    'EGP',
    'pay',
    '{}'::jsonb
  );

  SELECT status INTO v_status
  FROM public.payment_attempts
  WHERE id = v_ctx.attempt_id;
  PERFORM public.kashier_test_assert_true(
    v_status = 'disputed',
    'p13: attempt is disputed'
  );

  -- Provider verification observation arrives reporting ABANDONED
  v_result := public.record_kashier_session_status(
    v_ctx.attempt_id,
    'ABANDONED',
    now(),
    null,
    v_ctx.order_ref,
    '120.00',
    'EGP',
    'verify_poll'
  );

  PERFORM public.kashier_test_assert_true(
    (v_result ->> 'outcome') = 'already_terminal'
      AND (v_result ->> 'released')::boolean = false
      AND (v_result ->> 'attempt_status') = 'disputed',
    'p13: record_kashier_session_status on disputed attempt returns already_terminal and released=false'
  );

  SELECT status INTO v_status
  FROM public.payment_attempts
  WHERE id = v_ctx.attempt_id;

  PERFORM public.kashier_test_assert_true(
    v_status = 'disputed',
    'p13: disputed attempt status preserved'
  );

END;
$$;

ROLLBACK;
