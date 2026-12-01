-- ============================================================================
-- Remove delivery fees (2026-12-02)
-- ============================================================================
-- Delivery riders are out of scope for this system, so orders no longer carry
-- a delivery fee. place_order() still calls shipping_fee_for(); making it
-- return 0 keeps every order total equal to its items (minus any points)
-- without touching place_order() itself.
--
-- The shop_shipping_rates table is left in place (unused) so older scripts
-- that reference it still run. Past orders keep the shipping_fee they paid.
-- Safe to run more than once.
-- ============================================================================

create or replace function public.shipping_fee_for(
  p_province text,
  p_city text,
  p_subtotal numeric default 0
)
returns numeric
language sql
immutable
set search_path = public, pg_temp
as $$
  select 0::numeric;
$$;

-- Check:
--   select public.shipping_fee_for('Albay', null, 500);  -- 0
