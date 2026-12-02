-- Run once in the Supabase SQL editor.
-- A return that needs the item back can be refunded only after the shop
-- confirms it received the item. Before this, the admin could refund while
-- the item was still approved / on its way back. Covers both the manual
-- refund (mark_order_refunded) and the Xendit refund (xendit_refund_begin),
-- which both call this helper. Same definition as in supabase-refunds.sql.

create or replace function public._order_refund_ready(p_order_id uuid, p_is_admin boolean)
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select coalesce((
    select (o.status = 'cancelled' and coalesce(o.payment_status, '') = 'paid')
      or exists (
        select 1 from shop_return_requests r
        where r.order_id = o.id
          and (r.status = 'received'
               or (r.status = 'approved' and (r.kind = 'cancel_refund' or not coalesce(r.return_item, false)))))
    from shop_orders o
    where o.id = p_order_id and coalesce(o.payment_status, '') <> 'refunded'
  ), false);
$$;

revoke all on function public._order_refund_ready(uuid, boolean) from public, anon, authenticated;
