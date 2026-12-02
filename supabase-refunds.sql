-- ============================================================================
-- CONNECT-Daet - refunds the customer can see and trust (2026-12-02)
-- ============================================================================
-- Run AFTER supabase-return-shipping.sql. Safe to run more than once.
--
-- Before this, "refunded" was a single click ("I sent the refund") with no
-- record of how much, where to, or any reference, and a cash order had no way
-- for the customer to say where the money should go. Now:
--
--   * shop_refunds records every refund: amount, method, destination,
--     reference / Xendit refund id, status (pending / succeeded / failed).
--     At most one pending-or-succeeded refund per order (no double refunds).
--   * Orders paid online are refunded through Xendit's Refunds API by the
--     admin (server route /api/xendit/refund). The order only becomes
--     "refunded" when Xendit confirms it (response or refund.succeeded
--     webhook); a failure is recorded and can be retried.
--   * Cash orders: the customer gives a GCash / bank account (or chooses to
--     collect cash at the shop). The shop / admin records the transfer
--     reference; GCash and bank refunds need one.
--   * The refund amount is what the customer actually paid for that order
--     (shop_orders.total_amount, after vouchers and reward points). Points
--     spent on the order are given back and points earned are taken back
--     (_revoke_order_points), as before.
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 1. Where the customer wants the money (cash orders)
-- ----------------------------------------------------------------------------
alter table shop_return_requests add column if not exists refund_method text;
alter table shop_return_requests add column if not exists refund_account_name text;
alter table shop_return_requests add column if not exists refund_account_number text;

alter table shop_return_requests drop constraint if exists shop_return_requests_refund_method_check;
alter table shop_return_requests add constraint shop_return_requests_refund_method_check
  check (refund_method is null or refund_method in ('original', 'gcash', 'bank', 'cash'));

-- ----------------------------------------------------------------------------
-- 2. The refunds themselves
-- ----------------------------------------------------------------------------
create table if not exists shop_refunds (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null references shop_orders(id) on delete cascade,
  request_id uuid references shop_return_requests(id) on delete set null,
  user_id uuid,
  seller_id uuid references shop_sellers(id) on delete set null,
  amount numeric(12, 2) not null check (amount > 0),
  method text not null check (method in ('xendit', 'gcash', 'bank', 'cash')),
  destination text,
  status text not null default 'pending' check (status in ('pending', 'succeeded', 'failed')),
  reference_id text not null unique,
  provider_refund_id text unique,
  reference text,
  note text,
  failure_reason text,
  created_by uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  completed_at timestamptz
);

-- One live refund per order: a second click, a retried request or a webhook
-- arriving twice can never refund the same order again.
create unique index if not exists shop_refunds_one_live_per_order
  on shop_refunds (order_id) where status in ('pending', 'succeeded');
create index if not exists shop_refunds_user_idx on shop_refunds (user_id, created_at desc);
create index if not exists shop_refunds_seller_idx on shop_refunds (seller_id, created_at desc);

alter table shop_refunds enable row level security;

drop policy if exists "Refunds are visible to the people involved" on shop_refunds;
create policy "Refunds are visible to the people involved"
  on shop_refunds for select
  using (
    user_id = (select auth.uid())
    or (select public.is_admin())
    or (seller_id is not null and seller_id = (select public.current_seller_id()))
  );
-- No insert / update / delete policies: only the functions below write here.

revoke all on shop_refunds from anon;
revoke insert, update, delete, truncate, references, trigger on shop_refunds from authenticated;
grant select on shop_refunds to authenticated;

-- ----------------------------------------------------------------------------
-- 3. Helpers
-- ----------------------------------------------------------------------------

-- Is this order waiting for its refund? (Same rules as before, in one place.)
-- A return that needs the item back is ready only once the shop confirms it
-- received the item, for the admin too. p_is_admin is kept for callers.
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

-- Everything that happens once the money is confirmed back with the customer.
create or replace function public._finalize_order_refund(p_order_id uuid, p_refund_id uuid)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_order record;
  v_refund record;
  v_how text;
begin
  select id, user_id, status, payment_status, total_amount, seller_id
  into v_order from shop_orders where id = p_order_id for update;
  if not found or v_order.payment_status = 'refunded' then
    return;
  end if;
  select * into v_refund from shop_refunds where id = p_refund_id;

  perform set_config('app.trusted_order_update', 'true', true);
  update shop_orders set payment_status = 'refunded', updated_at = now() where id = p_order_id;
  perform set_config('app.trusted_order_update', 'false', true);

  update shop_return_requests
  set status = 'refunded', updated_at = now(), resolved_at = now()
  where order_id = p_order_id and status in ('approved', 'returning', 'received');

  update shop_seller_earnings set status = 'cancelled' where order_id = p_order_id and status <> 'cancelled';
  if v_order.status = 'delivered' then
    perform public._revoke_order_points(v_order.user_id, p_order_id);
  end if;

  v_how := case v_refund.method
    when 'xendit' then ' to your original online payment method'
    when 'gcash' then ' to your GCash'
    when 'bank' then ' to your bank account'
    when 'cash' then ' in cash'
    else '' end;

  perform public.push_notification(
    v_order.user_id, 'customer', 'order', 'Refund sent',
    'PHP ' || to_char(coalesce(v_refund.amount, v_order.total_amount), 'FM999,999,990.00') || ' for order '
      || public._return_order_number(p_order_id) || ' was refunded' || v_how || '.'
      || coalesce(' Reference: ' || coalesce(v_refund.provider_refund_id, v_refund.reference), ''),
    '/shop/buyer?tab=returns&order=' || p_order_id);

  perform public.push_notification(
    public._return_seller_user(v_order.seller_id), 'seller', 'order', 'Order refunded',
    'Order ' || public._return_order_number(p_order_id) || ' was refunded (PHP '
      || to_char(coalesce(v_refund.amount, v_order.total_amount), 'FM999,999,990.00') || ').',
    '/shop/seller/dashboard?tab=orders&order=' || p_order_id);
end;
$$;

revoke all on function public._order_refund_ready(uuid, boolean) from public, anon, authenticated;
revoke all on function public._finalize_order_refund(uuid, uuid) from public, anon, authenticated;

-- ----------------------------------------------------------------------------
-- 4. The customer says where a cash-order refund should go
-- ----------------------------------------------------------------------------
create or replace function public.set_refund_destination(
  p_request_id uuid,
  p_method text,
  p_account_name text default null,
  p_account_number text default null
)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_request record;
  v_method text := lower(btrim(coalesce(p_method, '')));
  v_name text := nullif(left(btrim(coalesce(p_account_name, '')), 120), '');
  v_number text := nullif(left(regexp_replace(btrim(coalesce(p_account_number, '')), '\s+', ' ', 'g'), 60), '');
  v_online boolean;
begin
  if auth.uid() is null then
    raise exception 'Please sign in again.' using errcode = '28000';
  end if;
  select * into v_request from shop_return_requests where id = p_request_id for update;
  if not found or v_request.user_id is distinct from auth.uid() then
    raise exception 'Request not found.' using errcode = 'P0002';
  end if;
  if v_request.status in ('refunded', 'declined', 'withdrawn') then
    raise exception 'This request is closed.' using errcode = 'P0001';
  end if;
  if exists (select 1 from shop_refunds where order_id = v_request.order_id and status in ('pending', 'succeeded')) then
    raise exception 'The refund is already being sent.' using errcode = 'P0001';
  end if;

  select payment_method = 'xendit' into v_online from shop_orders where id = v_request.order_id;
  if coalesce(v_online, false) then
    raise exception 'This order was paid online, so the refund goes back to the same payment method.' using errcode = 'P0001';
  end if;

  if v_method not in ('gcash', 'bank', 'cash') then
    raise exception 'Choose GCash, bank transfer, or cash at the shop.' using errcode = '22023';
  end if;
  if v_method = 'gcash' then
    if v_name is null then
      raise exception 'Please type the name on the GCash account.' using errcode = '22023';
    end if;
    v_number := regexp_replace(coalesce(v_number, ''), '\D', '', 'g');
    if v_number !~ '^09\d{9}$' then
      raise exception 'Please type the 11-digit GCash number, e.g. 09171234567.' using errcode = '22023';
    end if;
  elsif v_method = 'bank' then
    if v_name is null or v_number is null then
      raise exception 'Please type the bank, the account name and the account number.' using errcode = '22023';
    end if;
  else
    v_name := null;
    v_number := null;
  end if;

  update shop_return_requests
  set refund_method = v_method, refund_account_name = v_name, refund_account_number = v_number, updated_at = now()
  where id = p_request_id;
end;
$$;

-- ----------------------------------------------------------------------------
-- 5. A refund made by hand (cash orders; or an online refund the admin
--    already sent from the Xendit dashboard), with its proof
-- ----------------------------------------------------------------------------
drop function if exists public.mark_order_refunded(uuid, text);

create or replace function public.mark_order_refunded(
  p_order_id uuid,
  p_note text default null,
  p_reference text default null
)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_order record;
  v_request record;
  v_note text := nullif(left(btrim(coalesce(p_note, '')), 500), '');
  v_reference text := nullif(left(btrim(coalesce(p_reference, '')), 120), '');
  v_is_admin boolean := public.is_admin();
  v_method text;
  v_destination text;
  v_refund_id uuid;
begin
  if auth.uid() is null then
    raise exception 'Please sign in again.' using errcode = '28000';
  end if;
  select id, user_id, seller_id, status, payment_method, payment_status, total_amount
  into v_order from shop_orders where id = p_order_id for update;
  if not found or (not v_is_admin and not public.seller_owns_order(p_order_id)) then
    raise exception 'Order not found.' using errcode = 'P0002';
  end if;
  if v_order.payment_status = 'refunded' then
    return;
  end if;
  if v_order.payment_method = 'xendit' and not v_is_admin then
    raise exception 'Online payments are refunded by the CONNECT-Daet admin.' using errcode = '42501';
  end if;

  if not public._order_refund_ready(p_order_id, v_is_admin) then
    if exists (select 1 from shop_return_requests where order_id = p_order_id and status in ('approved', 'returning')) then
      raise exception 'Confirm that the returned item arrived before refunding.' using errcode = 'P0001';
    end if;
    raise exception 'There is no payment to refund on this order, or the return is not approved yet.' using errcode = 'P0001';
  end if;

  if exists (select 1 from shop_refunds where order_id = p_order_id and status = 'pending') then
    raise exception 'A refund for this order is already being processed. Wait for it to finish or fail.' using errcode = 'P0001';
  end if;

  select * into v_request from shop_return_requests
  where order_id = p_order_id and status in ('approved', 'returning', 'received')
  order by created_at desc limit 1;

  if v_order.payment_method = 'xendit' then
    v_method := 'xendit';
    v_destination := 'Original online payment';
    if v_reference is null then
      raise exception 'Type the Xendit refund ID (rfd-...) from the Xendit dashboard, or use "Refund via Xendit".' using errcode = '22023';
    end if;
  else
    v_method := coalesce(v_request.refund_method, '');
    if v_method not in ('gcash', 'bank', 'cash') then
      raise exception 'The customer has not said where to receive the refund yet. They choose it on their order.' using errcode = 'P0001';
    end if;
    v_destination := case v_method
      when 'gcash' then 'GCash ' || v_request.refund_account_number || ' (' || v_request.refund_account_name || ')'
      when 'bank' then v_request.refund_account_name || ' · ' || v_request.refund_account_number
      else 'Cash at the shop' end;
    if v_method in ('gcash', 'bank') and v_reference is null then
      raise exception 'Type the reference number of the transfer, so the customer can check it.' using errcode = '22023';
    end if;
  end if;

  insert into shop_refunds (order_id, request_id, user_id, seller_id, amount, method, destination, status,
                            reference_id, reference, note, created_by, completed_at)
  values (p_order_id, v_request.id, v_order.user_id, v_order.seller_id, v_order.total_amount, v_method,
          v_destination, 'succeeded', 'manual-' || p_order_id || '-' || to_char(now(), 'YYYYMMDDHH24MISSMS'),
          v_reference, v_note, auth.uid(), now())
  returning id into v_refund_id;

  if v_note is not null then
    update shop_return_requests set response_note = coalesce(response_note || ' ', '') || v_note
    where id = v_request.id;
  end if;

  perform public._finalize_order_refund(p_order_id, v_refund_id);
end;
$$;

-- ----------------------------------------------------------------------------
-- 6. Xendit refunds (called only by the server with the service role key)
-- ----------------------------------------------------------------------------

-- Start one: checks the admin, the order and that no refund is live, and
-- records a pending refund whose reference_id goes to Xendit.
create or replace function public.xendit_refund_begin(p_order_id uuid, p_admin_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_order record;
  v_request_id uuid;
  v_reference text;
  v_id uuid;
begin
  if not exists (select 1 from profiles where id = p_admin_id and user_type = 'admin') then
    raise exception 'Only the CONNECT-Daet admin can send online refunds.' using errcode = '42501';
  end if;

  select id, user_id, seller_id, status, payment_method, payment_status, payment_reference, total_amount
  into v_order from shop_orders where id = p_order_id for update;
  if not found then
    raise exception 'Order not found.' using errcode = 'P0002';
  end if;
  if v_order.payment_method <> 'xendit' or v_order.payment_status not in ('paid') then
    raise exception 'This order has no online payment to refund.' using errcode = 'P0001';
  end if;
  if coalesce(v_order.payment_reference, '') !~ '^py-' then
    raise exception 'The Xendit payment ID for this order is missing, so refund it from the Xendit dashboard and record it by hand.' using errcode = 'P0001';
  end if;
  if not public._order_refund_ready(p_order_id, true) then
    raise exception 'This order is not waiting for a refund.' using errcode = 'P0001';
  end if;
  -- A request that never got an answer from Xendit (no refund id, no
  -- webhook) for an hour is released so it can be tried again.
  update shop_refunds
  set status = 'failed', failure_reason = 'No answer from Xendit within an hour.', updated_at = now()
  where order_id = p_order_id and status = 'pending' and provider_refund_id is null
    and created_at < now() - interval '1 hour';
  if exists (select 1 from shop_refunds where order_id = p_order_id and status in ('pending', 'succeeded')) then
    raise exception 'A refund for this order is already being processed or done.' using errcode = 'P0001';
  end if;

  select id into v_request_id from shop_return_requests
  where order_id = p_order_id and status in ('approved', 'returning', 'received')
  order by created_at desc limit 1;

  v_reference := 'refund-' || p_order_id || '-' || (select count(*) + 1 from shop_refunds where order_id = p_order_id);

  insert into shop_refunds (order_id, request_id, user_id, seller_id, amount, method, destination, status,
                            reference_id, created_by)
  values (p_order_id, v_request_id, v_order.user_id, v_order.seller_id, v_order.total_amount, 'xendit',
          'Original online payment', 'pending', v_reference, p_admin_id)
  returning id into v_id;

  return jsonb_build_object(
    'refund_row_id', v_id,
    'reference_id', v_reference,
    'payment_id', v_order.payment_reference,
    'amount', v_order.total_amount);
end;
$$;

-- Record what Xendit said. Idempotent: the same answer (or a webhook that
-- arrives after the API response) changes nothing the second time, and a
-- late or out-of-order event never undoes a success.
create or replace function public.xendit_refund_update(
  p_reference_id text,
  p_provider_refund_id text,
  p_status text,
  p_failure text default null
)
returns text
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_refund record;
  v_status text := upper(coalesce(p_status, ''));
begin
  select * into v_refund from shop_refunds where reference_id = p_reference_id for update;
  if not found then
    return 'unknown';
  end if;
  if v_refund.status = 'succeeded' then
    return 'succeeded';
  end if;

  if v_status = 'SUCCEEDED' then
    -- A refund reported failed, retried, and then reported succeeded after
    -- all: never record two live refunds; ask the admin to check Xendit.
    if exists (select 1 from shop_refunds
               where order_id = v_refund.order_id and id <> v_refund.id and status in ('pending', 'succeeded')) then
      update shop_refunds
      set failure_reason = 'Xendit later reported this refund as SUCCEEDED while another refund exists. Check the Xendit dashboard.',
          provider_refund_id = coalesce(p_provider_refund_id, provider_refund_id), updated_at = now()
      where id = v_refund.id;
      perform public.push_admin_notification(
        'refund', 'Check a refund in Xendit',
        'Order ' || public._return_order_number(v_refund.order_id)
          || ' may have been refunded twice. Compare the refunds in the Xendit dashboard.',
        '/shop/admin?tab=orders&order=' || v_refund.order_id);
      return 'conflict';
    end if;
    update shop_refunds
    set status = 'succeeded', provider_refund_id = coalesce(p_provider_refund_id, provider_refund_id),
        failure_reason = null, completed_at = now(), updated_at = now()
    where id = v_refund.id;
    perform public._finalize_order_refund(v_refund.order_id, v_refund.id);
    return 'succeeded';
  elsif v_status = 'FAILED' then
    if v_refund.status = 'failed' then
      return 'failed';
    end if;
    update shop_refunds
    set status = 'failed', provider_refund_id = coalesce(p_provider_refund_id, provider_refund_id),
        failure_reason = left(coalesce(nullif(p_failure, ''), 'Xendit could not send the refund.'), 300),
        updated_at = now()
    where id = v_refund.id;
    perform public.push_admin_notification(
      'refund', 'Refund failed',
      'The Xendit refund for order ' || public._return_order_number(v_refund.order_id) || ' failed: '
        || coalesce(nullif(p_failure, ''), 'no reason given') || '. You can try again or refund it another way.',
      '/shop/admin?tab=orders&order=' || v_refund.order_id);
    return 'failed';
  else
    update shop_refunds
    set provider_refund_id = coalesce(p_provider_refund_id, provider_refund_id), updated_at = now()
    where id = v_refund.id;
    return 'pending';
  end if;
end;
$$;

-- Only the service role (the server) may call the Xendit ones.
revoke all on function public.xendit_refund_begin(uuid, uuid) from public, anon, authenticated;
revoke all on function public.xendit_refund_update(text, text, text, text) from public, anon, authenticated;
grant execute on function public.xendit_refund_begin(uuid, uuid) to service_role;
grant execute on function public.xendit_refund_update(text, text, text, text) to service_role;

revoke all on function public.set_refund_destination(uuid, text, text, text) from public, anon;
revoke all on function public.mark_order_refunded(uuid, text, text) from public, anon;
grant execute on function public.set_refund_destination(uuid, text, text, text) to authenticated;
grant execute on function public.mark_order_refunded(uuid, text, text) to authenticated;
