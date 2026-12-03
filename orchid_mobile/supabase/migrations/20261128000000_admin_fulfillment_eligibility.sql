-- Forward-only migration: enforce Admin fulfillment eligibility at the
-- database level and exclude ineligible online orders from dashboard metrics.
--
-- Eligibility rule:
--   * COD (`payment_method = 'cash'`): eligible under existing COD rules.
--   * Online (`payment_method IN ('card', 'wallet')`): eligible ONLY when
--     `orders.payment_status = 'paid'`, at least one `succeeded` attempt exists,
--     and NO unresolved (`created`, `pending`, `unknown`) attempt exists.
--
-- `failed` / `expired` / `cancelled` attempts are released retries and never
-- block. A `disputed` attempt is NOT a blocker once the order itself is settled:
-- the settlement lifecycle records `disputed` for a *sibling* charge (duplicate
-- payment for an already-paid order, or an automatically released retry whose
-- amount/currency did not match) while the order keeps its `succeeded` attempt
-- and `payment_status = 'paid'`. Those need refund review, not fulfillment
-- blocking; an unresolved charge is already caught by `payment_status = 'paid'`
-- plus the `created` / `pending` / `unknown` exclusions.
--
-- The functions below are SECURITY DEFINER: the applying role must own (or have
-- full access to) public.orders and public.payment_attempts so it can read past
-- RLS, as with the existing payment functions in this project.

CREATE OR REPLACE FUNCTION public.is_order_fulfillment_eligible(
  p_order_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.orders o
    WHERE o.id = p_order_id
      -- Authorization: the lookup is a SECURITY DEFINER read that bypasses the
      -- orders RLS, so it must not answer for a caller that RLS would not let
      -- read that order. Admins and the order owner keep their answer; the
      -- trigger, the Admin RPC and service-role/SQL-editor callers keep working.
      AND (
        public.is_admin()
        OR o.user_id = auth.uid()
        OR (auth.uid() IS NULL AND coalesce(auth.role(), '') <> 'anon')
      )
      AND (
        o.payment_method = 'cash'
        OR (
          o.payment_method IN ('card', 'wallet')
          AND o.payment_status = 'paid'
          AND EXISTS (
            SELECT 1
            FROM public.payment_attempts pa
            WHERE pa.order_id = o.id
              AND pa.status = 'succeeded'
          )
          AND NOT EXISTS (
            SELECT 1
            FROM public.payment_attempts pa
            WHERE pa.order_id = o.id
              AND pa.status IN ('created', 'pending', 'unknown')
          )
        )
      )
  );
$$;

-- `authenticated` keeps EXECUTE because `dashboard_order_buckets` is SECURITY
-- INVOKER and therefore runs the call as the caller. The function itself only
-- answers for the caller's own order, the Admin path, or service role, so this
-- grant does not expose another customer's eligibility.
REVOKE ALL ON FUNCTION public.is_order_fulfillment_eligible(uuid)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.is_order_fulfillment_eligible(uuid)
  TO authenticated, service_role;

-- Batch helper for the Admin app to filter order IDs using the authoritative
-- payment_attempts check without exposing payment_attempts rows directly.
CREATE OR REPLACE FUNCTION public.admin_filter_fulfillment_order_ids(
  p_order_ids uuid[]
)
RETURNS SETOF uuid
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
  SELECT id
  FROM unnest(coalesce(p_order_ids, '{}'::uuid[])) AS id
  WHERE public.is_admin()
    AND public.is_order_fulfillment_eligible(id);
$$;

REVOKE ALL ON FUNCTION public.admin_filter_fulfillment_order_ids(uuid[])
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.admin_filter_fulfillment_order_ids(uuid[])
  TO authenticated;

-- Database-level guard: prevent any authenticated user (including admins) from
-- transitioning an ineligible order to PREPARING or COMPLETED, while leaving
-- service-role/SQL-editor operations (auth.uid() IS NULL) and CANCELED untouched.
CREATE OR REPLACE FUNCTION public.enforce_admin_fulfillment_eligibility()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  IF auth.uid() IS NULL THEN
    RETURN NEW;
  END IF;

  IF NEW.status IN (
    'PREPARING'::public.order_status,
    'COMPLETED'::public.order_status
  ) AND NEW.status IS DISTINCT FROM OLD.status THEN
    IF NOT public.is_order_fulfillment_eligible(NEW.id) THEN
      RAISE EXCEPTION 'cannot fulfill an order whose online payment is not settled and verified'
        USING ERRCODE = '42501';
    END IF;
  END IF;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS enforce_admin_fulfillment_eligibility ON public.orders;
CREATE TRIGGER enforce_admin_fulfillment_eligibility
  BEFORE UPDATE ON public.orders
  FOR EACH ROW
  EXECUTE FUNCTION public.enforce_admin_fulfillment_eligibility();

-- Exclude ineligible online orders from dashboard counts and revenue while
-- preserving COD orders and paid online orders.
CREATE OR REPLACE FUNCTION public.dashboard_order_buckets(
  p_start timestamptz DEFAULT NULL,
  p_end timestamptz DEFAULT NULL,
  p_bucket text DEFAULT 'day'
)
RETURNS TABLE (
  bucket_start timestamp,
  total_orders bigint,
  completed_orders bigint,
  pending_orders bigint,
  preparing_orders bigint,
  canceled_orders bigint,
  revenue numeric
)
LANGUAGE sql
STABLE
SECURITY INVOKER
SET search_path = public, pg_temp
AS $$
  SELECT
    date_trunc(
      CASE p_bucket
        WHEN 'hour' THEN 'hour'
        WHEN 'month' THEN 'month'
        ELSE 'day'
      END,
      o.created_at AT TIME ZONE 'Africa/Cairo'
    ) AS bucket_start,
    count(*) AS total_orders,
    count(*) FILTER (WHERE o.status = 'COMPLETED') AS completed_orders,
    count(*) FILTER (WHERE o.status = 'PENDING') AS pending_orders,
    count(*) FILTER (WHERE o.status = 'PREPARING') AS preparing_orders,
    count(*) FILTER (WHERE o.status = 'CANCELED') AS canceled_orders,
    coalesce(
      sum(o.total) FILTER (WHERE o.status = 'COMPLETED'),
      0::numeric
    ) AS revenue
  FROM public.orders o
  WHERE (p_start IS NULL OR o.created_at >= p_start)
    AND (p_end IS NULL OR o.created_at < p_end)
    AND public.is_order_fulfillment_eligible(o.id)
  GROUP BY 1
  ORDER BY 1;
$$;

REVOKE ALL ON FUNCTION
  public.dashboard_order_buckets(timestamptz, timestamptz, text)
FROM PUBLIC;

GRANT EXECUTE ON FUNCTION
  public.dashboard_order_buckets(timestamptz, timestamptz, text)
TO authenticated;
