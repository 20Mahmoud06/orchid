-- Fix an enum coercion bug in the deployed create_order function.
--
-- `products.type` is the PostgreSQL `product_type` enum. The previous body
-- compared it with the text literal '', causing PostgreSQL to cast '' to that
-- enum before nullif/coalesce could run. Every catalog checkout therefore
-- failed with 22P02. Cast the enum to text before text cleanup/comparison.
--
-- This forward migration patches the currently deployed function definition;
-- it does not alter product data, enum labels, orders, or payment tables.
DO $$
DECLARE
  v_definition text;
BEGIN
  SELECT pg_get_functiondef(
    'public.create_order(text, text, text, timestamptz, timestamptz, text, jsonb)'::regprocedure
  )
  INTO v_definition;

  IF v_definition IS NULL THEN
    RAISE EXCEPTION 'public.create_order function is missing';
  END IF;

  v_definition := replace(
    v_definition,
    'coalesce(nullif(v_product.type, ''''), ''flower'')',
    'coalesce(nullif(v_product.type::text, ''''), ''flower'')'
  );
  v_definition := replace(
    v_definition,
    'coalesce(v_product.type, ''flower'') <> ''flower''',
    'coalesce(v_product.type::text, ''flower'') <> ''flower'''
  );

  EXECUTE v_definition;
END;
$$;
