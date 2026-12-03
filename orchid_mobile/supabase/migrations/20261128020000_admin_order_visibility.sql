-- Forward-only migration: unverified online orders are not Admin orders.
--
-- Rule
-- ----
--   * COD (`payment_method = 'cash'`) stays visible to Admins, collected or not.
--   * Card / Wallet (`payment_method IN ('card', 'wallet')`) is visible to
--     Admins only when `public.is_order_fulfillment_eligible(id)` is true, i.e.
--     `payment_status = 'paid'`, a `succeeded` attempt exists and no
--     `created` / `pending` / `unknown` attempt is outstanding
--     (20261128000000_admin_fulfillment_eligibility.sql).
--   * Customers keep seeing their own orders in Order History, including unpaid,
--     pending and failed online orders, so Pay Now / retry still works.
--   * Nothing is deleted. `service_role`, the SQL editor and the payment
--     Edge Functions bypass RLS exactly as before, so a late Paymob/Kashier
--     callback still settles an order that is currently invisible to Admins.
--
-- Why RLS and not only the Flutter repository
-- -------------------------------------------
-- The Admin app already filters its lists, recent orders and details lookup and
-- `dashboard_order_buckets` excludes ineligible rows, but several Admin entry
-- points read `public.orders` directly through PostgREST: the orders list,
-- recent orders, order-code lookup, the Inspiration candidate feed
-- (`order_items` joined to `orders`), realtime change events, and any future
-- Admin query. Filtering some of them in Dart leaves the rest inconsistent, so
-- the visibility rule is enforced once, where every Admin read already goes:
-- the `admins read all orders` SELECT policy.
--
-- Effects of this policy
-- ----------------------
--   * Admin order lists, recent orders, order-code search/details, and
--     realtime order events only ever contain COD and verified paid orders.
--   * `order_items` follows automatically: the existing
--     "admins read all order items" policy is `EXISTS (... FROM public.orders
--     o WHERE o.id = order_id)`, and that subquery is itself subject to the
--     orders policies of the caller, so items of an invisible order are
--     invisible too. That is what removes unverified orders from the
--     Inspiration candidate feed.
--   * `dashboard_order_buckets` is SECURITY INVOKER (it runs as the Admin), so
--     its counts and revenue are now enforced twice: once by its own
--     `is_order_fulfillment_eligible` filter and once by this policy. No
--     ineligible order is counted.
--   * `admin_filter_fulfillment_order_ids` is SECURITY DEFINER and only returns
--     eligible ids, so it is unaffected.
--   * Admin UPDATEs are unchanged: the "admins update orders" policy still lets
--     an Admin cancel a COD order, and fulfillment transitions stay guarded by
--     the `enforce_admin_fulfillment_eligibility` trigger from
--     20261128000000. A hidden order is simply not reachable from the Admin UI.
--
-- Recursion safety
-- ----------------
-- `public.is_order_fulfillment_eligible(uuid)` is SECURITY DEFINER and reads
-- public.orders, and it is now also called from a public.orders policy. That is
-- safe only while the function owner reads orders without RLS: a table owner
-- (ROW LEVEL SECURITY not FORCEd) or a BYPASSRLS role. This is the same pattern
-- the project already relies on for `public.is_admin()` inside the "admins read
-- all profiles" policy. The guard below fails the migration loudly instead of
-- installing a policy that would raise "infinite recursion detected in policy
-- for relation orders" at query time if that invariant is ever broken (for
-- example if a future change re-assigns the function to a plain API role).

DO $$
DECLARE
  v_function oid := to_regprocedure(
    'public.is_order_fulfillment_eligible(uuid)'
  );
  v_function_owner oid;
  v_orders_owner oid;
  v_owner_bypasses_rls boolean;
BEGIN
  IF v_function IS NULL THEN
    RAISE EXCEPTION
      'is_order_fulfillment_eligible(uuid) is missing; run 20261128000000 first';
  END IF;

  SELECT p.proowner INTO v_function_owner
  FROM pg_proc p
  WHERE p.oid = v_function;

  SELECT c.relowner INTO v_orders_owner
  FROM pg_class c
  WHERE c.oid = 'public.orders'::regclass;

  SELECT coalesce(r.rolbypassrls, false) OR coalesce(r.rolsuper, false)
  INTO v_owner_bypasses_rls
  FROM pg_roles r
  WHERE r.oid = v_function_owner;

  IF v_function_owner <> v_orders_owner
     AND NOT coalesce(v_owner_bypasses_rls, false) THEN
    RAISE EXCEPTION
      'is_order_fulfillment_eligible(uuid) must bypass RLS to be used in an '
      'orders policy: its owner must own public.orders or hold BYPASSRLS';
  END IF;
END
$$;

-- Admins: COD always, online only when payment is verified.
-- Customers: unchanged own-order policy, no eligibility condition.
DROP POLICY IF EXISTS "admins read all orders" ON public.orders;
CREATE POLICY "admins read all orders"
  ON public.orders FOR SELECT
  TO authenticated
  USING (
    public.is_admin()
    AND public.is_order_fulfillment_eligible(id)
  );
