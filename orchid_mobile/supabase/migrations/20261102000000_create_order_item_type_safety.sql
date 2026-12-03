-- =============================================================================
-- Phase 3: make create_order's internal item classifications representable.
--
-- `products.type` includes `flower`, but `order_items.item_type` is the
-- separate `cart_item_type` enum. Add the missing catalog value first. The
-- following migration updates create_order after this enum value is committed.
-- =============================================================================

ALTER TYPE public.cart_item_type ADD VALUE IF NOT EXISTS 'flower';
