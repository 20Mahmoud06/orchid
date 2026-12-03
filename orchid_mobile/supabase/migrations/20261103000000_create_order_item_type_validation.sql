
-- =============================================================================
-- Phase 3: validate and explicitly convert create_order item types.
--
-- This migration follows 20261102000000, after the `flower` enum label has
-- committed. It preserves existing create_order business logic and changes
-- only the internal order_items classification/write path.
-- =============================================================================

DO $$
DECLARE
  v_function_oid oid;
  v_definition text;
  v_count integer;

  v_phase2 text :=
    'coalesce(nullif(v_product.type::text, ''''), ''flower'')';

  v_old_custom text :=
    $p$'item_type',\s*'ready_bouquet'$p$;

  v_new_custom text :=
    $p$'item_type', 'custom_bouquet'$p$;

  v_old_loop text :=
    $p$FOR\s+v_item\s+IN\s+SELECT\s+value\s+FROM\s+jsonb_array_elements\(v_rows\)\s+LOOP\s+INSERT\s+INTO\s+public\.order_items\s*\($p$;

  v_new_loop text := $p$
  FOR v_item IN SELECT value FROM jsonb_array_elements(v_rows)
  LOOP
    IF coalesce(v_item ->> 'item_type', '') NOT IN (
      'flower',
      'ready_bouquet',
      'custom_bouquet'
    ) THEN
      RAISE EXCEPTION 'validated order item has an invalid type'
        USING ERRCODE = '22023';
    END IF;

    INSERT INTO public.order_items ($p$;

  v_old_value text :=
    $p$v_item\s*->>\s*'item_type'\s*,(?=\s*nullif\(v_item\s*->>\s*'product_id')$p$;

  v_new_value text :=
    $p$(v_item ->> 'item_type')::public.cart_item_type,$p$;

BEGIN
  SELECT p.oid
  INTO v_function_oid
  FROM pg_proc p
  WHERE p.oid =
    'public.create_order(text,text,text,timestamptz,timestamptz,text,jsonb)'::regprocedure;

  IF v_function_oid IS NULL THEN
    RAISE EXCEPTION 'create_order function was not found';
  END IF;

  SELECT pg_get_functiondef(v_function_oid)
  INTO v_definition;

  -- Verify the Phase 2 fix before changing anything.
  v_count :=
    (length(v_definition) - length(replace(v_definition, v_phase2, '')))
    / length(v_phase2);

  IF v_count <> 1 THEN
    RAISE EXCEPTION
      'Expected exactly one Phase 2 product type expression, found %',
      v_count;
  END IF;

  -- Replace the custom bouquet classification exactly once.
  v_count := (
    SELECT count(*)
    FROM regexp_matches(v_definition, v_old_custom, 'g')
  );

  IF v_count = 1 THEN
    v_definition := regexp_replace(
      v_definition,
      v_old_custom,
      quote_literal('item_type') || ', ' || quote_literal('custom_bouquet'),
      'g'
    );
  ELSIF v_count = 0 THEN
    v_count := (
      SELECT count(*)
      FROM regexp_matches(v_definition, v_new_custom, 'g')
    );

    IF v_count <> 1 THEN
      RAISE EXCEPTION
        'Expected exactly one custom bouquet classification, found %',
        v_count;
    END IF;
  ELSE
    RAISE EXCEPTION
      'Expected exactly one old custom bouquet classification, found %',
      v_count;
  END IF;

  -- Replace the order_items insertion loop.
  v_count := (
    SELECT count(*)
    FROM regexp_matches(v_definition, v_old_loop, 'g')
  );

  IF v_count = 1 THEN
    v_definition := regexp_replace(
      v_definition,
      v_old_loop,
      v_new_loop,
      'g'
    );
  ELSIF v_count = 0 THEN
    IF position(v_new_loop IN v_definition) = 0 THEN
      RAISE EXCEPTION
        'Expected exactly one order_items insertion loop';
    END IF;
  ELSE
    RAISE EXCEPTION
      'Expected exactly one original order_items insertion loop, found %',
      v_count;
  END IF;

  -- Explicitly cast the item type JSON text to the database enum.
  v_count := (
    SELECT count(*)
    FROM regexp_matches(v_definition, v_old_value, 'g')
  );

  IF v_count = 1 THEN
    v_definition := regexp_replace(
      v_definition,
      v_old_value,
      v_new_value,
      'g'
    );
  ELSIF v_count = 0 THEN
    IF position(v_new_value IN v_definition) = 0 THEN
      RAISE EXCEPTION
        'Expected exactly one explicitly cast item type value';
    END IF;
  ELSE
    RAISE EXCEPTION
      'Expected exactly one original item type value, found %',
      v_count;
  END IF;

  -- Final checks before replacing the live function definition.
  IF position(v_phase2 IN v_definition) = 0
     OR position($p$'item_type', 'custom_bouquet'$p$ IN v_definition) = 0
     OR position(v_new_loop IN v_definition) = 0
     OR position(v_new_value IN v_definition) = 0 THEN
    RAISE EXCEPTION
      'Final create_order definition validation failed';
  END IF;

  EXECUTE v_definition;
END $$;
