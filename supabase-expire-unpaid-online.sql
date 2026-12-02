-- Cancel online (Xendit) orders whose payment page was never opened.
--
-- Placing an order and opening the Xendit payment page are two steps. If the
-- customer closes the tab (or loses connection) in between, the order stays
-- pending / unpaid with no payment link, and its stock stays reserved until
-- someone cancels it by hand. Orders that did get a link are already handled:
-- Xendit reports the link's expiry and xendit_session_expired() cancels them.
--
-- This gives those orders the same 24 hours a payment link gets
-- (SESSION_HOURS in src/lib/xendit.server.js), then cancels them the same way
-- an expired link does: payment marked failed, stock, voucher and points
-- returned, and the customer notified by the order-status trigger.
--
-- Safe to run more than once.

create or replace function public.cancel_unstarted_online_orders()
returns integer
language plpgsql
security definer
set search_path to 'public', 'pg_temp'
as $$
declare
  v_order uuid;
  v_cancelled integer := 0;
begin
  for v_order in
    select o.id
    from shop_orders o
    where o.payment_method = 'xendit'
      and o.payment_status = 'unpaid'
      and o.status = 'pending'
      and o.xendit_session_id is null
      and o.created_at < now() - interval '24 hours'
    order by o.id
    -- An order whose payment page is being opened right now is skipped and
    -- looked at again on the next run.
    for update skip locked
  loop
    update shop_orders
    set payment_status = 'failed',
        cancel_reason = coalesce(cancel_reason, 'The online payment was not started within 24 hours.'),
        updated_at = now()
    where id = v_order;

    perform public._cancel_order_internal(v_order);
    v_cancelled := v_cancelled + 1;
  end loop;

  return v_cancelled;
end;
$$;

-- Only the scheduled job runs this, never the website's users.
revoke all on function public.cancel_unstarted_online_orders() from public, anon, authenticated;

-- Every 15 minutes.
select cron.unschedule(jobid) from cron.job where jobname = 'cancel-unstarted-online-orders';
select cron.schedule(
  'cancel-unstarted-online-orders',
  '*/15 * * * *',
  'select public.cancel_unstarted_online_orders()'
);
