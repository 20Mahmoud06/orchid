-- Forward-only migration: close every remaining Admin read path to unverified
-- online orders.
--
-- Why this is needed on top of 20261128020000
-- -------------------------------------------
-- 20261128020000 recreated the Admin gate under the name
-- "admins read all orders":
--
--     DROP POLICY IF EXISTS "admins read all orders" ON public.orders;
--     CREATE POLICY "admins read all orders" ... USING (
--       public.is_admin() AND public.is_order_fulfillment_eligible(id)
--     );
--
-- That is correct only if "admins read all orders" is the *only* policy that
-- grants an Admin a read on public.orders. PostgreSQL combines permissive
-- policies for the same command with OR, so any additional permissive SELECT
-- policy on public.orders silently defeats the eligibility gate:
--
--     USING (is_admin())                       -- a drift policy
--  OR USING (is_admin() AND eligible(id))       -- the migration policy
--
-- An Admin read then returns unverified online orders again, while the
-- `enforce_admin_fulfillment_eligibility` trigger still refuses to fulfill
-- them - exactly the combination observed in production: the unpaid Card order
-- was listed and its Accept button was rejected with 42501.
--
-- public.orders was created directly in the dashboard, and this database
-- carries known schema drift (profiles, user_role, is_admin,
-- protect_profile_role are not created by any migration in this repository).
-- A hand-written Admin read policy with a different name is therefore expected
-- drift, and `DROP POLICY IF EXISTS "admins read all orders"` cannot remove it
-- because it matches on the exact name.
--
-- What this migration does
-- ------------------------
--   1. Re-asserts RLS on public.orders (no-op when already enabled).
--   2. Re-creates the canonical Admin gate, so its predicate is known exactly.
--   3. Drops every other permissive SELECT (or FOR ALL) policy on
--      public.orders - the drift policies that OR an unfiltered Admin/customer
--      read back in. Each dropped policy is reported with RAISE NOTICE so the
--      change is visible in the migration output.
--   4. Fails loudly if a policy other than the two canonical ones still exists,
--      or if the Admin gate does not apply the eligibility function.
--
-- What is deliberately preserved
-- ------------------------------
--   * "customers read own orders" (user_id = auth.uid()): Order History and
--     Pay Now keep working for unpaid, pending, failed and unknown online
--     orders. Their policy is not touched and not gated by eligibility.
--   * Row data is not read, written or deleted; only policies change.
--   * service_role and the SQL editor keep bypassing RLS, so late
--     Paymob/Kashier callbacks still settle an order that is invisible to
--     Admins, and Edge Functions are unaffected.
--   * The fulfillment trigger and is_order_fulfillment_eligible are untouched.
--
-- Prerequisites: 20261128000000 and 20261128020000 applied.
--
-- Run this in the SQL editor (the whole file in one go, it is idempotent) or
-- through the migration pipeline. Verify afterwards with:
--
--     select policyname, permissive, array_to_string(roles, ','), cmd, qual
--     from pg_policies
--     where schemaname = 'public' and tablename = 'orders'
--     order by policyname;
--
-- Exactly two SELECT rows must remain: "admins read all orders" (with
-- is_order_fulfillment_eligible in qual) and "customers read own orders".

ALTER TABLE public.orders ENABLE ROW LEVEL SECURITY;

-- 1) Canonical Admin gate: COD always, online only when payment is verified.
DROP POLICY IF EXISTS "admins read all orders" ON public.orders;
CREATE POLICY "admins read all orders"
  ON public.orders FOR SELECT
  TO authenticated
  USING (
    public.is_admin()
    AND public.is_order_fulfillment_eligible(id)
  );

-- 2) Remove any other permissive read policy that would OR the gate away.
DO $$
DECLARE
  v_policy record;
  v_dropped text[] := ARRAY[]::text[];
BEGIN
  FOR v_policy IN
    SELECT policyname, cmd
    FROM pg_policies
    WHERE schemaname = 'public'
      AND tablename = 'orders'
      AND cmd IN ('SELECT', 'ALL')
      AND policyname NOT IN (
        'admins read all orders',
        'customers read own orders'
      )
    ORDER BY policyname
  LOOP
    EXECUTE format('DROP POLICY %I ON public.orders', v_policy.policyname);
    v_dropped := v_dropped || v_policy.policyname;
    RAISE NOTICE
      'Dropped extra permissive % policy % on public.orders (bypassed the '
      'Admin eligibility gate)',
      v_policy.cmd,
      v_policy.policyname;
  END LOOP;

  IF coalesce(array_length(v_dropped, 1), 0) = 0 THEN
    RAISE NOTICE
      'No extra permissive read policies on public.orders; nothing to remove';
  ELSE
    RAISE NOTICE
      'Removed % policy/policies from public.orders: %',
      array_length(v_dropped, 1),
      array_to_string(v_dropped, ', ');
  END IF;
END
$$;

-- 3) The customer path must still exist untouched (Order History / Pay Now).
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1
    FROM pg_policies
    WHERE schemaname = 'public'
      AND tablename = 'orders'
      AND policyname = 'customers read own orders'
      AND cmd = 'SELECT'
      AND position('user_id' IN coalesce(qual, '')) > 0
  ) THEN
    RAISE EXCEPTION
      'customers read own orders is missing or unexpected; restore it before '
      'running this migration so Order History keeps working';
  END IF;
END
$$;

-- 4) Post-check: exactly one Admin gate, and it applies the eligibility rule.
DO $$
DECLARE
  v_admin_qual text;
  v_extra record;
BEGIN
  SELECT qual INTO v_admin_qual
  FROM pg_policies
  WHERE schemaname = 'public'
    AND tablename = 'orders'
    AND policyname = 'admins read all orders'
    AND cmd = 'SELECT';

  IF NOT FOUND THEN
    RAISE EXCEPTION 'the admins read all orders policy was not created';
  END IF;

  IF position('is_order_fulfillment_eligible' IN v_admin_qual) = 0 THEN
    RAISE EXCEPTION
      'the admins read all orders policy does not apply '
      'is_order_fulfillment_eligible: %',
      v_admin_qual;
  END IF;

  FOR v_extra IN
    SELECT policyname, cmd
    FROM pg_policies
    WHERE schemaname = 'public'
      AND tablename = 'orders'
      AND cmd IN ('SELECT', 'ALL')
      AND policyname NOT IN (
        'admins read all orders',
        'customers read own orders'
      )
  LOOP
    RAISE EXCEPTION
      'policy % (%) on public.orders still bypasses the Admin eligibility '
      'gate; remove it and re-run',
      v_extra.policyname,
      v_extra.cmd;
  END LOOP;
END
$$;
