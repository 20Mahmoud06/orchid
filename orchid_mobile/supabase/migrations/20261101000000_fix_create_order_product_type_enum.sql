-- Repairs the live create_order enum/text comparison without changing any
-- other checkout or payment behavior.
--
-- products.type is public.product_type. In the current function body,
-- nullif(v_product.type, '') makes PostgreSQL coerce '' to product_type and
-- raises 22P02 before nullif can run. Converting the enum to text first keeps
-- the existing fallback behavior while avoiding that invalid enum coercion.
--
-- The remote migration ledger contains an intentionally absent historical
-- 20261031000000 migration. This later, forward-only migration does not alter
-- migration history and operates on the actual deployed function definition.
DO $$
DECLARE
  v_function constant regprocedure :=
    'public.create_order(text,text,text,timestamptz,timestamptz,text,jsonb)'::regprocedure;
  v_definition text;
  v_before constant text :=
    'coalesce(nullif(v_product.type, ''''), ''flower'')';
  v_after constant text :=
    'coalesce(nullif(v_product.type::text, ''''), ''flower'')';
BEGIN
  SELECT pg_get_functiondef(v_function)
  INTO v_definition;

  IF v_definition IS NULL THEN
    RAISE EXCEPTION 'public.create_order has the expected signature but no definition';
  END IF;

  -- Apply exactly the confirmed repair. If it is already present, this is a
  -- harmless no-op; any unexpected function body fails closed for review.
  IF position(v_before IN v_definition) > 0 THEN
    IF length(v_definition) - length(replace(v_definition, v_before, ''))
       <> length(v_before) THEN
      RAISE EXCEPTION 'create_order contains multiple product_type repair targets';
    END IF;
    v_definition := replace(v_definition, v_before, v_after);
  ELSIF position(v_after IN v_definition) = 0 THEN
    RAISE EXCEPTION 'create_order does not contain the expected product_type expression';
  ELSE
    RETURN;
  END IF;

  -- pg_get_functiondef returns CREATE OR REPLACE FUNCTION with the existing
  -- signature, return type, SECURITY DEFINER setting, search path, and full
  -- body. CREATE OR REPLACE preserves the function owner and grants.
  EXECUTE v_definition;
END;
$$;
