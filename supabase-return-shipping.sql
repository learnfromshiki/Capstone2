-- ============================================================================
-- CONNECT-Daet - returning the product (2026-12-02)
-- ============================================================================
-- Run AFTER supabase-returns-reviews.sql (and its later fixes). Safe to run
-- more than once.
--
-- Before this, an approved return only said "message the shop about sending
-- it back": nothing tracked the item actually going back. Now a return is:
--
--   requested  - the customer asked; the shop (or admin) answers
--   approved   - the shop agreed. Either
--                  * return_item = true:  the customer sends the item back
--                    to return_address, or
--                  * return_item = false: refund without sending it back
--   returning  - the customer marked the item as sent back (with a tracking
--                number or note)
--   received   - the shop confirmed it arrived (and may put it back in stock)
--   refunded   - the money went back (mark_order_refunded)
--   declined   - the shop said no (the customer may ask the admin to review
--                it once: disputed)
--   disputed   - waiting for the CONNECT-Daet admin to decide
--   withdrawn  - the customer cancelled their own request
--
-- A cancel & refund (paid, not shipped yet) keeps its old path:
-- requested -> approved -> refunded, or declined / withdrawn.
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 1. New columns and statuses
-- ----------------------------------------------------------------------------
alter table shop_return_requests add column if not exists return_item boolean;
alter table shop_return_requests add column if not exists return_address text;
alter table shop_return_requests add column if not exists approved_at timestamptz;
alter table shop_return_requests add column if not exists shipped_back_at timestamptz;
alter table shop_return_requests add column if not exists return_tracking text;
alter table shop_return_requests add column if not exists received_at timestamptz;
alter table shop_return_requests add column if not exists restocked boolean not null default false;
alter table shop_return_requests add column if not exists escalated boolean not null default false;
alter table shop_return_requests add column if not exists dispute_reason text;
alter table shop_return_requests add column if not exists disputed_at timestamptz;
alter table shop_return_requests add column if not exists admin_note text;

-- Requests approved before this script had no way to send the item back, so
-- they were refund-only; record that so they keep working as before.
update shop_return_requests
set return_item = false, approved_at = coalesce(approved_at, updated_at)
where status in ('approved', 'refunded') and return_item is null;

alter table shop_return_requests drop constraint if exists shop_return_requests_status_check;
alter table shop_return_requests add constraint shop_return_requests_status_check
  check (status in ('requested', 'approved', 'returning', 'received', 'refunded',
                    'declined', 'disputed', 'withdrawn'));

create index if not exists shop_return_requests_order_idx on shop_return_requests (order_id, created_at desc);
create index if not exists shop_return_requests_seller_status_idx on shop_return_requests (seller_id, status);

-- ----------------------------------------------------------------------------
-- Small helpers
-- ----------------------------------------------------------------------------
create or replace function public._return_order_number(p_order_id uuid)
returns text
language sql
immutable
set search_path = public, pg_temp
as $$
  select '#' || upper(left(p_order_id::text, 8));
$$;

create or replace function public._return_shop_name(p_seller_id uuid)
returns text
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select coalesce(
    (select nullif(btrim(business_name), '') from shop_sellers where id = p_seller_id),
    'The shop');
$$;

create or replace function public._return_seller_user(p_seller_id uuid)
returns uuid
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select user_id from shop_sellers where id = p_seller_id;
$$;

revoke all on function public._return_order_number(uuid) from public, anon, authenticated;
revoke all on function public._return_shop_name(uuid) from public, anon, authenticated;
revoke all on function public._return_seller_user(uuid) from public, anon, authenticated;

-- ----------------------------------------------------------------------------
-- 2. request_return(): an open request now includes every in-progress step,
--    and a request the admin already ruled on cannot be filed again.
-- ----------------------------------------------------------------------------
create or replace function public.request_return(
  p_order_id uuid,
  p_reason text,
  p_details text default null,
  p_photos jsonb default '[]'::jsonb
)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_user uuid := auth.uid();
  v_order record;
  v_kind text;
  v_reason text := left(btrim(coalesce(p_reason, '')), 200);
  v_details text := nullif(left(btrim(coalesce(p_details, '')), 1000), '');
  v_photos jsonb := coalesce(p_photos, '[]'::jsonb);
  v_id uuid;
begin
  if v_user is null then
    raise exception 'Please sign in again.' using errcode = '28000';
  end if;
  if v_reason = '' then
    raise exception 'Please choose a reason.' using errcode = '22023';
  end if;
  if jsonb_typeof(v_photos) <> 'array' or jsonb_array_length(v_photos) > 5
     or exists (select 1 from jsonb_array_elements(v_photos) p
                where jsonb_typeof(p) <> 'string' or length(p #>> '{}') > 500
                   or (p #>> '{}') !~ '^https://[^\s"<>]+$') then
    raise exception 'Attach up to 5 photos.' using errcode = '22023';
  end if;

  select id, user_id, seller_id, status, payment_status, delivered_at, customer_name
  into v_order from shop_orders where id = p_order_id for update;
  if not found or v_order.user_id is distinct from v_user then
    raise exception 'Order not found.' using errcode = 'P0002';
  end if;

  if v_order.payment_status = 'refunded' then
    raise exception 'This order was already refunded.' using errcode = 'P0001';
  end if;

  if v_order.status = 'delivered' then
    if v_order.delivered_at is not null and v_order.delivered_at < now() - interval '7 days' then
      raise exception 'Returns can be requested within 7 days of delivery. Please message the shop.' using errcode = 'P0001';
    end if;
    v_kind := 'return';
  elsif v_order.payment_status = 'paid' and v_order.status in ('pending', 'confirmed', 'processing') then
    v_kind := 'cancel_refund';
  else
    raise exception 'This order cannot be returned or refunded online. Please message the shop.' using errcode = 'P0001';
  end if;

  if exists (select 1 from shop_return_requests
             where order_id = p_order_id
               and status in ('requested', 'approved', 'returning', 'received', 'disputed', 'refunded')) then
    raise exception 'You already have an open request for this order.' using errcode = 'P0001';
  end if;
  if exists (select 1 from shop_return_requests where order_id = p_order_id and kind = v_kind and escalated) then
    raise exception 'The CONNECT-Daet admin already decided on a request for this order. Please message the shop.' using errcode = 'P0001';
  end if;

  insert into shop_return_requests (order_id, user_id, seller_id, kind, reason, details, photos)
  values (p_order_id, v_user, v_order.seller_id, v_kind, v_reason, v_details, v_photos)
  returning id into v_id;

  perform public.push_notification(
    public._return_seller_user(v_order.seller_id), 'seller', 'order',
    case v_kind when 'return' then 'Return requested' else 'Cancel & refund requested' end,
    coalesce(nullif(btrim(v_order.customer_name), ''), 'A customer') || ': ' || v_reason,
    '/shop/seller/dashboard?tab=orders&order=' || p_order_id);
  perform public.push_admin_notification(
    'refund',
    case v_kind when 'return' then 'Return requested' else 'Cancel & refund requested' end,
    'Order ' || upper(left(p_order_id::text, 8)) || ': ' || v_reason,
    '/shop/admin?tab=orders&order=' || p_order_id);
  return v_id;
end;
$$;

-- ----------------------------------------------------------------------------
-- 3. respond_return(): the shop (or admin) answers a request, and the admin
--    decides a disputed one. For a return the answer says whether the item
--    must come back first, and where to.
-- ----------------------------------------------------------------------------
drop function if exists public.respond_return(uuid, boolean, text);

create or replace function public.respond_return(
  p_request_id uuid,
  p_approve boolean,
  p_note text default null,
  p_return_item boolean default true,
  p_return_address text default null
)
returns text
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_request record;
  v_order record;
  v_status text;
  v_note text := nullif(left(btrim(coalesce(p_note, '')), 500), '');
  v_is_admin boolean := public.is_admin();
  v_return_item boolean;
  v_address text;
  v_shop text;
  v_number text;
  v_title text;
  v_body text;
begin
  if auth.uid() is null then
    raise exception 'Please sign in again.' using errcode = '28000';
  end if;

  select * into v_request from shop_return_requests where id = p_request_id for update;
  if not found or (not v_is_admin and not public.seller_owns_order(v_request.order_id)) then
    raise exception 'Request not found.' using errcode = 'P0002';
  end if;

  if v_request.status = 'disputed' then
    if not v_is_admin then
      raise exception 'The customer asked the CONNECT-Daet admin to review this. The admin will decide.' using errcode = '42501';
    end if;
  elsif v_request.status <> 'requested' then
    raise exception 'This request was already answered.' using errcode = 'P0001';
  end if;

  if not p_approve and v_note is null then
    raise exception 'Please tell the customer why the request is declined.' using errcode = '22023';
  end if;

  v_shop := public._return_shop_name(v_request.seller_id);
  v_number := public._return_order_number(v_request.order_id);

  if p_approve and v_request.kind = 'return' then
    v_return_item := coalesce(p_return_item, true);
    if v_return_item then
      v_address := nullif(left(btrim(coalesce(p_return_address, '')), 300), '');
      if v_address is null then
        select nullif(btrim(address), '') into v_address from shop_sellers where id = v_request.seller_id;
      end if;
      if v_address is null then
        raise exception 'Please type the address where the customer should send the item back.' using errcode = '22023';
      end if;
    end if;
  end if;

  v_status := case when p_approve then 'approved' else 'declined' end;

  update shop_return_requests
  set status = v_status,
      response_note = case when v_request.status = 'disputed' then response_note else v_note end,
      admin_note = case when v_request.status = 'disputed' then v_note else admin_note end,
      return_item = case when p_approve and kind = 'return' then v_return_item else return_item end,
      return_address = case when p_approve and v_return_item then v_address else return_address end,
      approved_at = case when p_approve then now() else approved_at end,
      updated_at = now(),
      resolved_at = case when p_approve then null else now() end
  where id = p_request_id;

  if p_approve and v_request.kind = 'cancel_refund' then
    select status into v_order from shop_orders where id = v_request.order_id for update;
    if v_order.status <> 'cancelled' then
      perform set_config('app.trusted_order_update', 'true', true);
      update shop_orders set cancel_reason = 'Refund approved: ' || v_request.reason where id = v_request.order_id;
      perform set_config('app.trusted_order_update', 'false', true);
      perform public._cancel_order_internal(v_request.order_id);
    end if;
  end if;

  -- Who said it, for the customer's notification
  if v_request.status = 'disputed' then
    v_shop := 'The CONNECT-Daet admin';
  end if;

  if not p_approve and v_request.kind = 'cancel_refund' then
    v_title := 'Cancel & refund request declined';
    v_body := v_shop || ' declined your request to cancel and refund order ' || v_number
           || '. The order goes ahead and no refund will be made. Reason: ' || v_note;
  elsif not p_approve then
    v_title := 'Return request declined';
    v_body := v_shop || ' declined your return request for order ' || v_number
           || ', so no refund will be made. Reason: ' || v_note;
  elsif v_request.kind = 'cancel_refund' then
    v_title := 'Refund approved';
    v_body := v_shop || ' approved your request: order ' || v_number
           || ' is cancelled and your money will be returned.' || coalesce(' Note: ' || v_note, '');
  elsif v_return_item then
    v_title := 'Return approved: send the item back';
    v_body := v_shop || ' approved your return for order ' || v_number
           || '. Please send the item back to: ' || v_address
           || '. Then tap "I sent it back" on the order.' || coalesce(' Note: ' || v_note, '');
  else
    v_title := 'Return approved';
    v_body := v_shop || ' approved a refund for order ' || v_number
           || '. You do not need to send the item back.' || coalesce(' Note: ' || v_note, '');
  end if;

  perform public.push_notification(
    v_request.user_id, 'customer', 'order', v_title, v_body,
    '/shop/buyer?tab=orders&order=' || v_request.order_id);

  -- The shop hears the admin's decision on a dispute too.
  if v_request.status = 'disputed' then
    perform public.push_notification(
      public._return_seller_user(v_request.seller_id), 'seller', 'order',
      case when p_approve then 'Admin approved a return' else 'Admin upheld your decision' end,
      'Order ' || v_number || ': ' ||
        case when p_approve
             then case when v_return_item then 'the customer will send the item back to you.'
                       else 'refunded without sending the item back.' end
             else 'the return stays declined.' end
        || coalesce(' Note: ' || v_note, ''),
      '/shop/seller/dashboard?tab=orders&order=' || v_request.order_id);
  end if;

  -- Online payments are refunded by the admin: say when one is ready.
  if p_approve and (v_request.kind = 'cancel_refund' or not v_return_item)
     and exists (select 1 from shop_orders where id = v_request.order_id and payment_method = 'xendit') then
    perform public.push_admin_notification(
      'refund', 'Refund to send',
      'Order ' || v_number || ' was approved for a refund. It was paid online, so please send the refund.',
      '/shop/admin?tab=orders&order=' || v_request.order_id);
  end if;

  return v_status;
end;
$$;

-- ----------------------------------------------------------------------------
-- 4. The customer marks the item as sent back
-- ----------------------------------------------------------------------------
create or replace function public.mark_return_shipped(p_request_id uuid, p_tracking text default null)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_request record;
  v_tracking text := nullif(left(btrim(coalesce(p_tracking, '')), 300), '');
begin
  if auth.uid() is null then
    raise exception 'Please sign in again.' using errcode = '28000';
  end if;
  select * into v_request from shop_return_requests where id = p_request_id for update;
  if not found or v_request.user_id is distinct from auth.uid() then
    raise exception 'Request not found.' using errcode = 'P0002';
  end if;
  if v_request.status <> 'approved' or v_request.kind <> 'return' or not coalesce(v_request.return_item, false) then
    raise exception 'This return is not waiting for the item to be sent back.' using errcode = 'P0001';
  end if;

  update shop_return_requests
  set status = 'returning', shipped_back_at = now(), return_tracking = v_tracking, updated_at = now()
  where id = p_request_id;

  perform public.push_notification(
    public._return_seller_user(v_request.seller_id), 'seller', 'order',
    'Returned item on its way',
    'The customer sent back the item for order ' || public._return_order_number(v_request.order_id)
      || '.' || coalesce(' Tracking / note: ' || v_tracking, '')
      || ' Confirm when it arrives so the refund can be sent.',
    '/shop/seller/dashboard?tab=orders&order=' || v_request.order_id);
end;
$$;

-- ----------------------------------------------------------------------------
-- 5. The shop confirms the item arrived, and may put it back on sale
-- ----------------------------------------------------------------------------
create or replace function public.confirm_return_received(p_request_id uuid, p_restock boolean default true)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_request record;
  v_online boolean;
  v_number text;
begin
  if auth.uid() is null then
    raise exception 'Please sign in again.' using errcode = '28000';
  end if;
  select * into v_request from shop_return_requests where id = p_request_id for update;
  if not found or (not public.is_admin() and not public.seller_owns_order(v_request.order_id)) then
    raise exception 'Request not found.' using errcode = 'P0002';
  end if;
  -- The customer may forget to tap "I sent it back"; the shop can still
  -- confirm a parcel that has arrived.
  if v_request.kind <> 'return' or not coalesce(v_request.return_item, false)
     or v_request.status not in ('approved', 'returning') then
    raise exception 'This return is not waiting for the item.' using errcode = 'P0001';
  end if;

  if coalesce(p_restock, false) then
    perform 1 from shop_products p
    where p.id in (select product_id from shop_order_items where order_id = v_request.order_id)
    order by p.id for update;

    update shop_products p
    set stock = coalesce(p.stock, 0) + i.quantity, updated_at = now()
    from (
      select product_id, sum(quantity)::integer as quantity
      from shop_order_items where order_id = v_request.order_id and product_id is not null
      group by product_id
    ) i
    where p.id = i.product_id;
  end if;

  update shop_return_requests
  set status = 'received', received_at = now(), restocked = coalesce(p_restock, false), updated_at = now()
  where id = p_request_id;

  v_number := public._return_order_number(v_request.order_id);
  select payment_method = 'xendit' into v_online from shop_orders where id = v_request.order_id;

  perform public.push_notification(
    v_request.user_id, 'customer', 'order', 'Your returned item arrived',
    public._return_shop_name(v_request.seller_id) || ' received the item you sent back for order ' || v_number
      || '. Your refund is being processed.',
    '/shop/buyer?tab=orders&order=' || v_request.order_id);

  if coalesce(v_online, false) then
    perform public.push_admin_notification(
      'refund', 'Refund to send',
      'The shop received the returned item for order ' || v_number
        || '. It was paid online, so please send the refund.',
      '/shop/admin?tab=orders&order=' || v_request.order_id);
  end if;
end;
$$;

-- ----------------------------------------------------------------------------
-- 6. The customer withdraws their own request (before the item is sent back)
-- ----------------------------------------------------------------------------
create or replace function public.withdraw_return(p_request_id uuid)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_request record;
begin
  if auth.uid() is null then
    raise exception 'Please sign in again.' using errcode = '28000';
  end if;
  select * into v_request from shop_return_requests where id = p_request_id for update;
  if not found or v_request.user_id is distinct from auth.uid() then
    raise exception 'Request not found.' using errcode = 'P0002';
  end if;
  -- An approved cancel & refund has already cancelled the order, so it can
  -- no longer be taken back.
  if not (v_request.status in ('requested', 'disputed')
          or (v_request.status = 'approved' and v_request.kind = 'return')) then
    raise exception 'This request can no longer be withdrawn.' using errcode = 'P0001';
  end if;

  update shop_return_requests
  set status = 'withdrawn', resolved_at = now(), updated_at = now()
  where id = p_request_id;

  perform public.push_notification(
    public._return_seller_user(v_request.seller_id), 'seller', 'order',
    'Request withdrawn',
    'The customer withdrew their ' ||
      case v_request.kind when 'return' then 'return' else 'cancel & refund' end ||
      ' request for order ' || public._return_order_number(v_request.order_id) || '.',
    '/shop/seller/dashboard?tab=orders&order=' || v_request.order_id);
end;
$$;

-- ----------------------------------------------------------------------------
-- 7. The customer asks the admin to review a declined return (once)
-- ----------------------------------------------------------------------------
create or replace function public.escalate_return(p_request_id uuid, p_reason text)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_request record;
  v_reason text := nullif(left(btrim(coalesce(p_reason, '')), 1000), '');
  v_number text;
begin
  if auth.uid() is null then
    raise exception 'Please sign in again.' using errcode = '28000';
  end if;
  if v_reason is null then
    raise exception 'Please tell the admin why you disagree.' using errcode = '22023';
  end if;
  select * into v_request from shop_return_requests where id = p_request_id for update;
  if not found or v_request.user_id is distinct from auth.uid() then
    raise exception 'Request not found.' using errcode = 'P0002';
  end if;
  if v_request.kind <> 'return' or v_request.status <> 'declined' then
    raise exception 'Only a declined return can be sent to the admin.' using errcode = 'P0001';
  end if;
  if v_request.escalated then
    raise exception 'The admin already reviewed this request.' using errcode = 'P0001';
  end if;
  if v_request.resolved_at is not null and v_request.resolved_at < now() - interval '7 days' then
    raise exception 'A declined return can be sent to the admin within 7 days.' using errcode = 'P0001';
  end if;

  update shop_return_requests
  set status = 'disputed', escalated = true, dispute_reason = v_reason, disputed_at = now(),
      resolved_at = null, updated_at = now()
  where id = p_request_id;

  v_number := public._return_order_number(v_request.order_id);
  perform public.push_admin_notification(
    'refund', 'Return dispute to review',
    'Order ' || v_number || ': the customer disagrees with the shop''s decision. ' || v_reason,
    '/shop/admin?tab=orders&order=' || v_request.order_id);
  perform public.push_notification(
    public._return_seller_user(v_request.seller_id), 'seller', 'order',
    'Return sent to the admin',
    'The customer asked the CONNECT-Daet admin to review your decision on order ' || v_number || '.',
    '/shop/seller/dashboard?tab=orders&order=' || v_request.order_id);
end;
$$;

-- ----------------------------------------------------------------------------
-- 8. The shop closes a return the customer never sent back (after 7 days)
-- ----------------------------------------------------------------------------
create or replace function public.close_unreturned_return(p_request_id uuid)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_request record;
begin
  if auth.uid() is null then
    raise exception 'Please sign in again.' using errcode = '28000';
  end if;
  select * into v_request from shop_return_requests where id = p_request_id for update;
  if not found or (not public.is_admin() and not public.seller_owns_order(v_request.order_id)) then
    raise exception 'Request not found.' using errcode = 'P0002';
  end if;
  if v_request.status <> 'approved' or v_request.kind <> 'return' or not coalesce(v_request.return_item, false) then
    raise exception 'This return is not waiting for the item.' using errcode = 'P0001';
  end if;
  if coalesce(v_request.approved_at, v_request.updated_at) > now() - interval '7 days' and not public.is_admin() then
    raise exception 'The customer has 7 days from approval to send the item back.' using errcode = 'P0001';
  end if;

  update shop_return_requests
  set status = 'declined', response_note = 'The item was not sent back within 7 days.',
      resolved_at = now(), updated_at = now()
  where id = p_request_id;

  perform public.push_notification(
    v_request.user_id, 'customer', 'order', 'Return closed',
    'Your return for order ' || public._return_order_number(v_request.order_id)
      || ' was closed because the item was not sent back within 7 days.',
    '/shop/buyer?tab=orders&order=' || v_request.order_id);
end;
$$;

-- ----------------------------------------------------------------------------
-- 9. mark_order_refunded(): a return that needs the item back is refunded
--    only once the shop has it (the admin may override, e.g. a lost parcel).
-- ----------------------------------------------------------------------------
create or replace function public.mark_order_refunded(p_order_id uuid, p_note text default null)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_order record;
  v_note text := nullif(left(btrim(coalesce(p_note, '')), 500), '');
  v_is_admin boolean := public.is_admin();
  v_ready boolean;
begin
  if auth.uid() is null then
    raise exception 'Please sign in again.' using errcode = '28000';
  end if;
  select id, user_id, status, payment_method, payment_status, total_amount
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

  v_ready := (v_order.status = 'cancelled' and coalesce(v_order.payment_status, '') = 'paid')
    or exists (
      select 1 from shop_return_requests r
      where r.order_id = p_order_id
        and (r.status = 'received'
             or (r.status = 'approved' and (r.kind = 'cancel_refund' or not coalesce(r.return_item, false)))
             or (v_is_admin and r.status in ('approved', 'returning'))));

  if not v_ready then
    if exists (select 1 from shop_return_requests where order_id = p_order_id and status in ('approved', 'returning')) then
      raise exception 'Confirm that the returned item arrived before refunding.' using errcode = 'P0001';
    end if;
    raise exception 'There is no payment to refund on this order, or the return is not approved yet.' using errcode = 'P0001';
  end if;

  perform set_config('app.trusted_order_update', 'true', true);
  update shop_orders set payment_status = 'refunded', updated_at = now() where id = p_order_id;
  perform set_config('app.trusted_order_update', 'false', true);

  update shop_return_requests
  set status = 'refunded', updated_at = now(), resolved_at = now(),
      response_note = coalesce(v_note, response_note)
  where order_id = p_order_id and status in ('approved', 'returning', 'received');

  update shop_seller_earnings set status = 'cancelled' where order_id = p_order_id and status <> 'cancelled';
  if v_order.status = 'delivered' then
    perform public._revoke_order_points(v_order.user_id, p_order_id);
  end if;

  perform public.push_notification(
    v_order.user_id, 'customer', 'order', 'Refund sent',
    'PHP ' || to_char(v_order.total_amount, 'FM999,999,990.00') || ' for order ' ||
      upper(left(p_order_id::text, 8)) || ' was refunded.' || coalesce(' ' || v_note, ''),
    '/shop/buyer?tab=orders&order=' || p_order_id);
end;
$$;

-- ----------------------------------------------------------------------------
-- 10. Who may call what
-- ----------------------------------------------------------------------------
revoke all on function public.request_return(uuid, text, text, jsonb) from public, anon;
revoke all on function public.respond_return(uuid, boolean, text, boolean, text) from public, anon;
revoke all on function public.mark_return_shipped(uuid, text) from public, anon;
revoke all on function public.confirm_return_received(uuid, boolean) from public, anon;
revoke all on function public.withdraw_return(uuid) from public, anon;
revoke all on function public.escalate_return(uuid, text) from public, anon;
revoke all on function public.close_unreturned_return(uuid) from public, anon;
revoke all on function public.mark_order_refunded(uuid, text) from public, anon;

grant execute on function public.request_return(uuid, text, text, jsonb) to authenticated;
grant execute on function public.respond_return(uuid, boolean, text, boolean, text) to authenticated;
grant execute on function public.mark_return_shipped(uuid, text) to authenticated;
grant execute on function public.confirm_return_received(uuid, boolean) to authenticated;
grant execute on function public.withdraw_return(uuid) to authenticated;
grant execute on function public.escalate_return(uuid, text) to authenticated;
grant execute on function public.close_unreturned_return(uuid) to authenticated;
grant execute on function public.mark_order_refunded(uuid, text) to authenticated;

-- ----------------------------------------------------------------------------
-- 11. Badges: returns waiting on the shop, and on the admin
-- ----------------------------------------------------------------------------
create or replace function public.nav_badge_counts(p_audience text)
returns jsonb
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_user uuid := auth.uid();
  v_audience text := lower(coalesce(p_audience, ''));
  v_seller uuid;
  v_unread_notifications integer;
begin
  if v_user is null then
    return '{}'::jsonb;
  end if;

  select count(*)::integer into v_unread_notifications
  from shop_notifications
  where user_id = v_user and read_at is null
    and (v_audience = '' or audience = v_audience);

  if v_audience = 'admin' then
    if not public.is_admin() then
      return '{}'::jsonb;
    end if;

    return jsonb_build_object(
      'notifications', v_unread_notifications,
      'pending_sellers', (
        select count(*) from shop_sellers
        where coalesce(is_approved, false) = false
          and coalesce(is_rejected, false) = false
      ),
      'orders_to_handle', (
        select count(*) from shop_orders where status in ('pending', 'confirmed', 'processing')
      ),
      'orders_pending', (select count(*) from shop_orders where status = 'pending'),
      'out_of_stock', (
        select count(*) from shop_products where available and coalesce(stock, 0) <= 0
      ),
      'suspended_customers', (select count(*) from profiles where coalesce(is_suspended, false)),
      -- Disputes to decide, and online-paid refunds ready to send
      'returns_to_handle', (
        select count(*) from shop_return_requests r
        join shop_orders o on o.id = r.order_id
        where r.status = 'disputed'
           or (o.payment_method = 'xendit' and coalesce(o.payment_status, '') <> 'refunded'
               and (r.status = 'received'
                    or (r.status = 'approved' and (r.kind = 'cancel_refund' or not coalesce(r.return_item, false)))))
      )
    );
  end if;

  if v_audience = 'seller' then
    select id into v_seller from shop_sellers where user_id = v_user;
    if v_seller is null then
      return jsonb_build_object('notifications', v_unread_notifications);
    end if;

    return jsonb_build_object(
      'notifications', v_unread_notifications,
      'orders_new', (
        select count(*) from shop_orders where seller_id = v_seller and status = 'pending'
      ),
      'orders_to_ship', (
        select count(*) from shop_orders where seller_id = v_seller and status in ('confirmed', 'processing')
      ),
      'messages', (
        select count(*)
        from shop_messages m
        join shop_conversations c on c.id = m.conversation_id
        where c.seller_id = v_seller
          and m.sender_role <> 'seller'
          and m.read_at is null
      ),
      'out_of_stock', (
        select count(*) from shop_products
        where seller_id = v_seller and available and coalesce(stock, 0) <= 0
      ),
      'new_reviews', (
        select count(*) from shop_notifications
        where user_id = v_user and audience = 'seller' and kind = 'review' and read_at is null
      ),
      -- Requests to answer, and returned parcels to confirm
      'returns_to_handle', (
        select count(*) from shop_return_requests
        where seller_id = v_seller and status in ('requested', 'returning')
      )
    );
  end if;

  return jsonb_build_object(
    'notifications', v_unread_notifications,
    'messages', (
      select count(*)
      from shop_messages m
      join shop_conversations c on c.id = m.conversation_id
      where c.buyer_id = v_user
        and m.sender_role <> 'buyer'
        and m.read_at is null
    ),
    'order_updates', (
      select count(*) from shop_notifications
      where user_id = v_user and audience = 'customer' and kind = 'order' and read_at is null
    ),
    'orders_to_receive', (
      select count(*) from shop_orders
      where user_id = v_user and status in ('confirmed', 'processing', 'shipped')
    ),
    'to_review', (
      select count(distinct i.product_id)
      from shop_orders o
      join shop_order_items i on i.order_id = o.id
      where o.user_id = v_user
        and o.status = 'delivered'
        and i.product_id is not null
        and not exists (
          select 1 from shop_reviews r where r.product_id = i.product_id and r.user_id = v_user
        )
    ),
    -- Approved returns waiting for the customer to send the item back
    'returns_to_send', (
      select count(*) from shop_return_requests
      where user_id = v_user and status = 'approved' and kind = 'return' and coalesce(return_item, false)
    )
  );
end;
$$;

-- Checks (run by hand):
--   select status, count(*) from shop_return_requests group by 1;
--   select public.nav_badge_counts('seller');
