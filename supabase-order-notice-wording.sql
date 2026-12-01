-- ============================================================================
-- CONNECT-Daet - order status notifications say who did it (2026-12-02)
-- ============================================================================
-- Found in the system audit: when a customer tapped "Order Received", they got
-- "Your order was delivered - <shop> updated your order", although the shop
-- cannot mark an order delivered. Now:
--   * nobody is notified about their own action (a customer confirming
--     receipt or cancelling, a shop cancelling);
--   * an order received automatically after shipping says so;
--   * a cancellation by the shop or the admin says who cancelled it and why.
-- Safe to run more than once.
-- ============================================================================

create or replace function public.notify_order_status()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_label text;
  v_shop_name text;
  v_shop_user uuid;
  v_actor uuid := auth.uid();
  v_pickup boolean := new.fulfillment_method = 'pickup';
  v_body text;
begin
  if new.status is not distinct from old.status then
    return new;
  end if;

  select nullif(btrim(s.business_name), ''), s.user_id into v_shop_name, v_shop_user
  from shop_sellers s where s.id = new.seller_id;
  v_shop_name := coalesce(v_shop_name, 'The shop');

  v_label := case new.status
    when 'confirmed'  then 'has been confirmed'
    when 'processing' then 'is being prepared'
    when 'shipped'    then case when v_pickup then 'is ready for pickup' else 'is on the way' end
    when 'delivered'  then case when v_pickup then 'was picked up' else 'was delivered' end
    when 'cancelled'  then 'was cancelled'
    else 'was updated'
  end;

  v_body := case
    when new.status = 'shipped' and v_pickup then v_shop_name || ' has your order ready. Tap Order Received after you pick it up.'
    when new.status = 'shipped' then v_shop_name || ' has shipped your order. Tap Order Received once it arrives.'
    when new.status = 'delivered' and v_actor is null then
      'It was marked received automatically because it was shipped a while ago. If something is wrong, you can ask for a return within 7 days.'
    when new.status = 'delivered' then 'Your order is complete.'
    when new.status = 'cancelled' and v_actor is not null and public.is_admin() then
      'CONNECT-Daet cancelled your order.' || coalesce(' Reason: ' || nullif(btrim(new.cancel_reason), ''), '')
    when new.status = 'cancelled' then
      v_shop_name || ' cancelled your order.' || coalesce(' Reason: ' || nullif(btrim(new.cancel_reason), ''), '')
    else v_shop_name || ' updated your order.'
  end;

  -- The customer is not told about what they did themselves.
  if v_actor is distinct from new.user_id then
    perform public.push_notification(
      new.user_id, 'customer', 'order', 'Your order ' || v_label, v_body,
      '/shop/buyer?tab=orders&order=' || new.id::text);
  end if;

  -- Nor is the shop told about its own cancellation.
  if new.status in ('delivered', 'cancelled') and v_actor is distinct from v_shop_user then
    perform public.push_notification(
      v_shop_user, 'seller', 'order',
      'An order was ' || new.status,
      coalesce(nullif(btrim(new.customer_name), ''), 'A customer') || '''s order is now ' || new.status
        || case when new.status = 'delivered' and v_actor is null then ' (received automatically).'
                when new.status = 'cancelled' and v_actor = new.user_id then ' (cancelled by the customer).'
                else '.' end,
      '/shop/seller/dashboard?tab=orders&order=' || new.id::text);
  end if;

  return new;
end;
$$;
