-- =============================================================================
-- Admin order visibility + fulfillment eligibility tests
--
-- Required execution form (ON_ERROR_STOP is what makes a failed assertion exit
-- non-zero instead of silently continuing to ROLLBACK):
--
--     psql -v ON_ERROR_STOP=1 -f orchid_mobile/supabase/tests/admin_order_visibility_test.sql
--
-- Prerequisites
-- -------------
-- * A disposable or staging database with every migration applied, including
--   20261128000000_admin_fulfillment_eligibility.sql and
--   20261128020000_admin_order_visibility.sql.
-- * The real Supabase `auth` schema, including on_auth_user_created ->
--   public.handle_new_user() (the profile row for each fixture user is created
--   by that path, exactly like signup).
-- * Connect as `postgres`: the script inserts auth.users fixtures, assigns the
--   admin role, and switches to `authenticated` for the request-level cases.
--
-- The script runs entirely inside one transaction and ends with ROLLBACK. It
-- creates two auth users, a handful of orders/attempts dated 2020-01-01 (a
-- window no other test uses), and helper functions; nothing survives.
--
-- What it proves
-- --------------
-- * COD orders are visible to an Admin and fulfillable with payment uncollected.
-- * Unpaid / failed / pending / unknown-blocked Card and Wallet orders are NOT
--   visible to an Admin, not counted by `dashboard_order_buckets`, and never
--   returned by `admin_filter_fulfillment_order_ids`.
-- * A verified paid Card order (Paymob `succeeded`) and paid Wallet order
--   (Kashier `succeeded`) are visible and fulfillable.
-- * A paid order with an unresolved (`unknown`) attempt is treated as
--   unverified: hidden, excluded from counts, and blocked from fulfillment.
-- * The fulfillment trigger refuses PREPARING / COMPLETED for every ineligible
--   order, and no refused update changes a row.
-- * A customer still sees their own unpaid / failed / pending online orders
--   (Order History + Pay Now), while the Admin rule hides them.
-- * Rows are only hidden, never deleted.
--
-- What it does NOT prove
-- ----------------------
-- * It does not drive PostgREST or the Flutter apps; it reproduces the role and
--   JWT claims PostgREST sets, so it proves the database refusal/visibility,
--   not the HTTP payload shape.
-- * It does not test Realtime delivery.
-- * It does not cover the Paymob/Kashier callback integrations beyond building
--   the settled attempt rows they would leave behind.
-- =============================================================================

BEGIN;

DROP FUNCTION IF EXISTS public.admin_visibility_test_assert_true(boolean, text);
DROP FUNCTION IF EXISTS public.admin_visibility_test_assert_ok(text, text);
DROP FUNCTION IF EXISTS public.admin_visibility_test_assert_denied(text, text, text);
DROP FUNCTION IF EXISTS public.admin_visibility_test_visible(text);
DROP FUNCTION IF EXISTS public.admin_visibility_test_attempt(text, text, text, text);
DROP FUNCTION IF EXISTS public.admin_visibility_test_order(text, text, text, text, numeric);
DROP TABLE IF EXISTS public.admin_visibility_test_ctx;
DROP TABLE IF EXISTS public.admin_visibility_test_env;

-- -----------------------------------------------------------------------------
-- Assertions
-- -----------------------------------------------------------------------------
CREATE FUNCTION public.admin_visibility_test_assert_true(
  p_condition boolean,
  p_label text
)
RETURNS void
LANGUAGE plpgsql
AS $$
BEGIN
  IF p_condition IS DISTINCT FROM true THEN
    RAISE EXCEPTION 'Admin visibility test failed: %', p_label;
  END IF;
END;
$$;

-- Runs p_sql and returns the affected row count, so "allowed and changed
-- exactly one row" can be asserted.
CREATE FUNCTION public.admin_visibility_test_assert_ok(
  p_sql text,
  p_label text
)
RETURNS integer
LANGUAGE plpgsql
AS $$
DECLARE
  v_rows integer;
BEGIN
  EXECUTE p_sql;
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  RETURN v_rows;
EXCEPTION WHEN OTHERS THEN
  RAISE EXCEPTION
    'Admin visibility test failed: % (unexpected error %: %)',
    p_label, SQLSTATE, SQLERRM;
END;
$$;

-- The statement must be refused by the fulfillment trigger: SQLSTATE 42501 and
-- the documented message. Any other error (RLS, constraint, syntax) fails the
-- test, and so does an allowed statement.
CREATE FUNCTION public.admin_visibility_test_assert_denied(
  p_sql text,
  p_expected text,
  p_label text
)
RETURNS void
LANGUAGE plpgsql
AS $$
DECLARE
  v_state text;
  v_message text;
BEGIN
  BEGIN
    EXECUTE p_sql;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_message = MESSAGE_TEXT;

    IF v_state = '42501' AND position(p_expected IN coalesce(v_message, '')) > 0 THEN
      RAISE NOTICE 'refused as expected (%): %', p_label, v_message;
      RETURN;
    END IF;

    RAISE EXCEPTION
      'Admin visibility test failed: % (unexpected error %: %)',
      p_label, v_state, v_message;
  END;

  RAISE EXCEPTION
    'Admin visibility test failed: % (the update was allowed)', p_label;
END;
$$;

-- Environment: the two fixture auth users.
CREATE TABLE public.admin_visibility_test_env (
  admin_id uuid NOT NULL,
  customer_id uuid NOT NULL
);

CREATE TABLE public.admin_visibility_test_ctx (
  name text PRIMARY KEY,
  order_id uuid NOT NULL
);

-- Creates a payable order dated in the isolated 2020 window.
CREATE FUNCTION public.admin_visibility_test_order(
  p_name text,
  p_method text,
  p_payment_status text,
  p_status text,
  p_amount numeric
)
RETURNS uuid
LANGUAGE plpgsql
AS $$
DECLARE
  v_env public.admin_visibility_test_env%ROWTYPE;
  v_id uuid;
BEGIN
  SELECT * INTO v_env FROM public.admin_visibility_test_env;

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
    'AVT-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 12)),
    p_status::public.order_status,
    v_env.customer_id,
    'Admin visibility test address',
    now() + interval '1 day',
    now() + interval '1 day',
    public.orchid_delivery_fee(),
    public.orchid_service_fee(),
    public.orchid_delivery_fee() + public.orchid_service_fee() + p_amount,
    p_method,
    p_payment_status,
    '2020-01-01 00:10:00+00',
    '2020-01-01 00:10:00+00'
  )
  RETURNING id INTO v_id;

  INSERT INTO public.admin_visibility_test_ctx (name, order_id)
  VALUES (p_name, v_id);

  RETURN v_id;
END;
$$;

-- Records a payment attempt for a fixture, using the provider/method pairs the
-- database accepts: (paymob, card) and (kashier, wallet).
CREATE FUNCTION public.admin_visibility_test_attempt(
  p_name text,
  p_provider text,
  p_method text,
  p_status text
)
RETURNS uuid
LANGUAGE plpgsql
AS $$
DECLARE
  v_env public.admin_visibility_test_env%ROWTYPE;
  v_ctx public.admin_visibility_test_ctx%ROWTYPE;
  v_id uuid;
BEGIN
  SELECT * INTO v_env FROM public.admin_visibility_test_env;
  SELECT * INTO v_ctx FROM public.admin_visibility_test_ctx WHERE name = p_name;

  IF v_ctx.order_id IS NULL THEN
    RAISE EXCEPTION 'unknown visibility test fixture: %', p_name;
  END IF;

  INSERT INTO public.payment_attempts (
    order_id, user_id, provider, method, status, amount_cents, currency
  )
  VALUES (
    v_ctx.order_id,
    v_env.customer_id,
    p_provider,
    p_method,
    p_status,
    greatest(round((
      SELECT total FROM public.orders WHERE id = v_ctx.order_id
    ) * 100)::bigint, 1),
    'EGP'
  )
  RETURNING id INTO v_id;

  RETURN v_id;
END;
$$;

-- True when `public.orders` exposes the fixture to the *calling* role. Runs as
-- the caller (SECURITY INVOKER), so Admin and customer RLS policies decide.
CREATE FUNCTION public.admin_visibility_test_visible(p_name text)
RETURNS boolean
LANGUAGE sql
STABLE
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.orders o
    JOIN public.admin_visibility_test_ctx c ON c.order_id = o.id
    WHERE c.name = p_name
  );
$$;

-- The helpers run as `authenticated` in the request-level sections.
GRANT SELECT ON public.admin_visibility_test_ctx TO authenticated;
GRANT SELECT ON public.admin_visibility_test_env TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_visibility_test_assert_true(boolean, text)
  TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_visibility_test_assert_ok(text, text)
  TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_visibility_test_assert_denied(text, text, text)
  TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_visibility_test_visible(text)
  TO authenticated;

-- -----------------------------------------------------------------------------
-- Fixtures: one admin and one customer, created through the real signup path
-- -----------------------------------------------------------------------------
DO $$
BEGIN
  INSERT INTO auth.users (
    instance_id, id, aud, role, email, encrypted_password,
    email_confirmed_at, raw_app_meta_data, raw_user_meta_data,
    created_at, updated_at,
    confirmation_token, email_change, email_change_token_new, recovery_token
  ) VALUES
    (
      '00000000-0000-0000-0000-000000000000',
      '5b1f0a2c-0000-4000-8000-0000000000a1',
      'authenticated', 'authenticated',
      'admin-visibility-admin@example.invalid', '',
      now(),
      '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb,
      now(), now(), '', '', '', ''
    ),
    (
      '00000000-0000-0000-0000-000000000000',
      '5b1f0a2c-0000-4000-8000-0000000000c1',
      'authenticated', 'authenticated',
      'admin-visibility-customer@example.invalid', '',
      now(),
      '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb,
      now(), now(), '', '', '', ''
    );
EXCEPTION
  WHEN insufficient_privilege THEN
    RAISE EXCEPTION
      'Admin visibility tests must run as postgres: inserting auth.users was denied (%)',
      SQLERRM;
END;
$$;

INSERT INTO public.admin_visibility_test_env (admin_id, customer_id)
VALUES (
  '5b1f0a2c-0000-4000-8000-0000000000a1',
  '5b1f0a2c-0000-4000-8000-0000000000c1'
);

-- The admin role is assigned the way the project assigns it: a trusted SQL
-- session, not an API request (authenticated has no UPDATE on profiles.role).
UPDATE public.profiles
SET role = 'admin'
WHERE id = '5b1f0a2c-0000-4000-8000-0000000000a1';

SELECT public.admin_visibility_test_assert_true(
  (SELECT count(*) FROM public.profiles
    WHERE id = '5b1f0a2c-0000-4000-8000-0000000000a1'
      AND role::text = 'admin') = 1,
  'the admin fixture holds the admin role'
);

-- COD: visible and eligible, collected or not.
SELECT public.admin_visibility_test_order('cod_pending', 'cash', 'unpaid', 'PENDING', 100);
SELECT public.admin_visibility_test_order('cod_completed', 'cash', 'unpaid', 'COMPLETED', 200);

-- Card: no verified payment.
SELECT public.admin_visibility_test_order('card_unpaid', 'card', 'unpaid', 'PENDING', 300);
SELECT public.admin_visibility_test_order('card_failed', 'card', 'failed', 'PENDING', 400);
SELECT public.admin_visibility_test_order('card_pending', 'card', 'pending', 'PENDING', 450);

-- Card: settled and verified (Paymob succeeded).
SELECT public.admin_visibility_test_order('card_paid', 'card', 'paid', 'PENDING', 500);
SELECT public.admin_visibility_test_attempt('card_paid', 'paymob', 'card', 'succeeded');

-- Card: paid but a second charge is unresolved, so not verified.
SELECT public.admin_visibility_test_order('card_paid_unknown', 'card', 'paid', 'PENDING', 600);
SELECT public.admin_visibility_test_attempt('card_paid_unknown', 'paymob', 'card', 'succeeded');
SELECT public.admin_visibility_test_attempt('card_paid_unknown', 'paymob', 'card', 'unknown');

-- Wallet: no verified payment.
SELECT public.admin_visibility_test_order('wallet_unpaid', 'wallet', 'unpaid', 'PENDING', 700);

-- Wallet: settled and verified (Kashier succeeded).
SELECT public.admin_visibility_test_order('wallet_paid', 'wallet', 'paid', 'PENDING', 800);
SELECT public.admin_visibility_test_attempt('wallet_paid', 'kashier', 'wallet', 'succeeded');

-- Historical drift shape: a COMPLETED, unpaid card order that must never be
-- counted as an operational Admin order or as revenue.
SELECT public.admin_visibility_test_order(
  'card_completed_unpaid', 'card', 'unpaid', 'COMPLETED', 900
);

-- -----------------------------------------------------------------------------
-- 1) The policy itself: Admin SELECT applies the eligibility rule
-- -----------------------------------------------------------------------------
SELECT public.admin_visibility_test_assert_true(
  EXISTS (
    SELECT 1
    FROM pg_policies
    WHERE schemaname = 'public'
      AND tablename = 'orders'
      AND policyname = 'admins read all orders'
      AND position('is_order_fulfillment_eligible' IN coalesce(qual, '')) > 0
  ),
  'the admins read all orders policy is gated by is_order_fulfillment_eligible'
);

-- Eligibility (authoritative function), read as the owner.
SELECT public.admin_visibility_test_assert_true(
  public.is_order_fulfillment_eligible(
    (SELECT order_id FROM public.admin_visibility_test_ctx WHERE name = 'cod_pending')
  ),
  'COD is eligible with payment uncollected'
);
SELECT public.admin_visibility_test_assert_true(
  public.is_order_fulfillment_eligible(
    (SELECT order_id FROM public.admin_visibility_test_ctx WHERE name = 'card_paid')
  ),
  'a verified paid card order is eligible'
);
SELECT public.admin_visibility_test_assert_true(
  NOT public.is_order_fulfillment_eligible(
    (SELECT order_id FROM public.admin_visibility_test_ctx WHERE name = 'card_paid_unknown')
  ),
  'a paid order with an unresolved attempt is not eligible'
);
SELECT public.admin_visibility_test_assert_true(
  NOT public.is_order_fulfillment_eligible(
    (SELECT order_id FROM public.admin_visibility_test_ctx WHERE name = 'card_unpaid')
  ),
  'an unpaid card order is not eligible'
);

-- -----------------------------------------------------------------------------
-- 2) Admin session: visibility, counts, filter RPC, fulfillment
-- -----------------------------------------------------------------------------
SELECT set_config(
  'request.jwt.claim.sub', '5b1f0a2c-0000-4000-8000-0000000000a1', true
);
SELECT set_config('request.jwt.claim.role', 'authenticated', true);
SELECT set_config(
  'request.jwt.claims',
  '{"sub":"5b1f0a2c-0000-4000-8000-0000000000a1","role":"authenticated"}',
  true
);

SET LOCAL ROLE authenticated;

SELECT public.admin_visibility_test_assert_true(
  public.admin_visibility_test_visible('cod_pending')
  AND public.admin_visibility_test_visible('cod_completed'),
  'an Admin sees COD orders with payment uncollected'
);

SELECT public.admin_visibility_test_assert_true(
  NOT public.admin_visibility_test_visible('card_unpaid')
  AND NOT public.admin_visibility_test_visible('card_failed')
  AND NOT public.admin_visibility_test_visible('card_pending')
  AND NOT public.admin_visibility_test_visible('wallet_unpaid')
  AND NOT public.admin_visibility_test_visible('card_paid_unknown')
  AND NOT public.admin_visibility_test_visible('card_completed_unpaid'),
  'an Admin does not see unpaid, failed, pending, unknown-blocked or unpaid-completed online orders'
);

SELECT public.admin_visibility_test_assert_true(
  public.admin_visibility_test_visible('card_paid')
  AND public.admin_visibility_test_visible('wallet_paid'),
  'an Admin sees verified paid card and wallet orders'
);

-- Dashboard counts and revenue: exactly the eligible fixtures in the window.
SELECT public.admin_visibility_test_assert_true(
  (
    SELECT coalesce(sum(b.total_orders), 0) = 4
       AND coalesce(sum(b.completed_orders), 0) = 1
       AND coalesce(sum(b.pending_orders), 0) = 3
       AND coalesce(sum(b.revenue), 0) = (
         SELECT o.total
         FROM public.orders o
         JOIN public.admin_visibility_test_ctx c ON c.order_id = o.id
         WHERE c.name = 'cod_completed'
       )
    FROM public.dashboard_order_buckets(
      '2020-01-01 00:00:00+00'::timestamptz,
      '2020-01-01 01:00:00+00'::timestamptz,
      'hour'
    ) b
  ),
  'dashboard buckets count only COD and verified paid orders, and revenue excludes unverified ones'
);

-- The excluded completed order really would change revenue if it were counted.
SELECT public.admin_visibility_test_assert_true(
  (SELECT total > 0
     FROM public.orders
     JOIN public.admin_visibility_test_ctx c ON c.order_id = orders.id
    WHERE c.name = 'card_completed_unpaid'),
  'the excluded COMPLETED card order has a positive total'
);

-- Batch eligibility RPC used by the Admin app.
SELECT public.admin_visibility_test_assert_true(
  (
    SELECT count(*) = 4
      AND array_agg(f.order_id ORDER BY f.order_id) = (
        SELECT array_agg(o.id ORDER BY o.id)
        FROM public.orders o
        JOIN public.admin_visibility_test_ctx c ON c.order_id = o.id
        WHERE c.name IN ('cod_pending', 'cod_completed', 'card_paid', 'wallet_paid')
      )
    FROM public.admin_filter_fulfillment_order_ids(
      ARRAY(SELECT order_id FROM public.admin_visibility_test_ctx)
    ) AS f(order_id)
  ),
  'admin_filter_fulfillment_order_ids returns exactly the eligible fixtures'
);

-- ---- Fulfillment: allowed for COD and verified online payments ---------------
SELECT public.admin_visibility_test_assert_true(
  public.admin_visibility_test_assert_ok(
    format(
      'UPDATE public.orders SET status = ''PREPARING''::public.order_status WHERE id = %L',
      (SELECT order_id FROM public.admin_visibility_test_ctx WHERE name = 'cod_pending')
    ),
    'COD accept'
  ) = 1,
  'an Admin can accept a COD order with payment uncollected'
);

SELECT public.admin_visibility_test_assert_true(
  public.admin_visibility_test_assert_ok(
    format(
      'UPDATE public.orders SET status = ''COMPLETED''::public.order_status WHERE id = %L',
      (SELECT order_id FROM public.admin_visibility_test_ctx WHERE name = 'cod_pending')
    ),
    'COD complete'
  ) = 1,
  'an Admin can complete a COD order'
);

SELECT public.admin_visibility_test_assert_true(
  public.admin_visibility_test_assert_ok(
    format(
      'UPDATE public.orders SET status = ''PREPARING''::public.order_status WHERE id = %L',
      (SELECT order_id FROM public.admin_visibility_test_ctx WHERE name = 'card_paid')
    ),
    'paid card accept'
  ) = 1,
  'an Admin can accept a verified paid card order'
);

SELECT public.admin_visibility_test_assert_true(
  public.admin_visibility_test_assert_ok(
    format(
      'UPDATE public.orders SET status = ''PREPARING''::public.order_status WHERE id = %L',
      (SELECT order_id FROM public.admin_visibility_test_ctx WHERE name = 'wallet_paid')
    ),
    'paid wallet accept'
  ) = 1,
  'an Admin can accept a verified paid wallet order'
);

-- ---- Fulfillment: refused for unverified online orders ----------------------
SELECT public.admin_visibility_test_assert_denied(
  format(
    'UPDATE public.orders SET status = ''PREPARING''::public.order_status WHERE id = %L',
    (SELECT order_id FROM public.admin_visibility_test_ctx WHERE name = 'card_unpaid')
  ),
  'cannot fulfill an order whose online payment is not settled and verified',
  'unpaid card cannot be accepted'
);

SELECT public.admin_visibility_test_assert_denied(
  format(
    'UPDATE public.orders SET status = ''PREPARING''::public.order_status WHERE id = %L',
    (SELECT order_id FROM public.admin_visibility_test_ctx WHERE name = 'card_failed')
  ),
  'cannot fulfill an order whose online payment is not settled and verified',
  'failed card cannot be accepted'
);

SELECT public.admin_visibility_test_assert_denied(
  format(
    'UPDATE public.orders SET status = ''PREPARING''::public.order_status WHERE id = %L',
    (SELECT order_id FROM public.admin_visibility_test_ctx WHERE name = 'card_pending')
  ),
  'cannot fulfill an order whose online payment is not settled and verified',
  'pending card cannot be accepted'
);

SELECT public.admin_visibility_test_assert_denied(
  format(
    'UPDATE public.orders SET status = ''PREPARING''::public.order_status WHERE id = %L',
    (SELECT order_id FROM public.admin_visibility_test_ctx WHERE name = 'wallet_unpaid')
  ),
  'cannot fulfill an order whose online payment is not settled and verified',
  'unpaid wallet cannot be accepted'
);

SELECT public.admin_visibility_test_assert_denied(
  format(
    'UPDATE public.orders SET status = ''PREPARING''::public.order_status WHERE id = %L',
    (SELECT order_id FROM public.admin_visibility_test_ctx WHERE name = 'card_paid_unknown')
  ),
  'cannot fulfill an order whose online payment is not settled and verified',
  'a paid card with an unresolved attempt cannot be accepted'
);

SELECT public.admin_visibility_test_assert_denied(
  format(
    'UPDATE public.orders SET status = ''PREPARING''::public.order_status WHERE id = %L',
    (SELECT order_id FROM public.admin_visibility_test_ctx WHERE name = 'card_completed_unpaid')
  ),
  'cannot fulfill an order whose online payment is not settled and verified',
  'an unpaid completed card order cannot be reopened'
);

RESET ROLE;

-- -----------------------------------------------------------------------------
-- 3) Customer session: Order History and Pay Now keep seeing unverified orders
-- -----------------------------------------------------------------------------
SELECT set_config(
  'request.jwt.claim.sub', '5b1f0a2c-0000-4000-8000-0000000000c1', true
);
SELECT set_config(
  'request.jwt.claims',
  '{"sub":"5b1f0a2c-0000-4000-8000-0000000000c1","role":"authenticated"}',
  true
);

SET LOCAL ROLE authenticated;

SELECT public.admin_visibility_test_assert_true(
  public.admin_visibility_test_visible('card_unpaid')
  AND public.admin_visibility_test_visible('card_failed')
  AND public.admin_visibility_test_visible('card_pending')
  AND public.admin_visibility_test_visible('wallet_unpaid'),
  'the customer still sees their own unpaid, failed and pending online orders'
);

SELECT public.admin_visibility_test_assert_true(
  public.admin_visibility_test_visible('card_paid')
  AND public.admin_visibility_test_visible('wallet_paid')
  AND public.admin_visibility_test_visible('cod_pending'),
  'the customer still sees their own paid and COD orders'
);

-- Customers keep their own-order eligibility answer (used by Pay Now resume).
SELECT public.admin_visibility_test_assert_true(
  NOT public.is_order_fulfillment_eligible(
    (SELECT order_id FROM public.admin_visibility_test_ctx WHERE name = 'card_unpaid')
  ),
  'the customer gets the same negative eligibility answer for their unpaid order'
);

RESET ROLE;

-- -----------------------------------------------------------------------------
-- 4) Post-conditions (as owner): only hidden, never deleted or rewritten
-- -----------------------------------------------------------------------------
SELECT public.admin_visibility_test_assert_true(
  (SELECT count(*) FROM public.orders o
     JOIN public.admin_visibility_test_ctx c ON c.order_id = o.id) = 10,
  'all ten fixture orders still exist'
);

SELECT public.admin_visibility_test_assert_true(
  (SELECT status = 'PENDING'::public.order_status
     FROM public.orders
    WHERE id = (SELECT order_id FROM public.admin_visibility_test_ctx
                 WHERE name = 'card_unpaid'))
  AND (SELECT status = 'PENDING'::public.order_status
     FROM public.orders
    WHERE id = (SELECT order_id FROM public.admin_visibility_test_ctx
                 WHERE name = 'card_paid_unknown'))
  AND (SELECT status = 'COMPLETED'::public.order_status
     FROM public.orders
    WHERE id = (SELECT order_id FROM public.admin_visibility_test_ctx
                 WHERE name = 'card_completed_unpaid')),
  'refused fulfillment attempts left every order status unchanged'
);

SELECT public.admin_visibility_test_assert_true(
  (SELECT payment_status = 'unpaid'
     FROM public.orders
    WHERE id = (SELECT order_id FROM public.admin_visibility_test_ctx
                 WHERE name = 'card_unpaid')),
  'the customer-facing payment state was not rewritten'
);

ROLLBACK;
