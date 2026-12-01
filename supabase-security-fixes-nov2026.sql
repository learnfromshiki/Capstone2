-- =============================================================================
-- Security fixes found in the November 2026 pre-presentation scan.
-- Safe to run more than once. Run in Supabase -> SQL Editor.
-- =============================================================================

-- 1. Notification helpers --------------------------------------------------------
-- push_notification() and push_admin_notification() were callable by ANYONE,
-- signed in or not, through /rest/v1/rpc. A stranger could send any user (or
-- every admin) a fake notification with a phishing link. Only the database
-- triggers need them, and those run as the function owner, so revoking the
-- public grant changes nothing for the app.
revoke execute on function public.push_notification(uuid, text, text, text, text, text) from public, anon, authenticated;
revoke execute on function public.push_admin_notification(text, text, text, text) from public, anon, authenticated;

-- Trigger functions are never meant to be called through the API.
do $$
declare
  f record;
begin
  for f in
    select p.oid::regprocedure as sig
    from pg_proc p
    where p.pronamespace = 'public'::regnamespace
      and p.prorettype = 'trigger'::regtype
  loop
    execute format('revoke execute on function %s from public, anon, authenticated', f.sig);
  end loop;
end $$;

-- Only used inside the profile trigger (which runs as the owner).
revoke execute on function public.user_owns_shop(uuid) from public, anon, authenticated;

-- 2. seller_dashboard_stats ------------------------------------------------------
-- The view ran with its creator's rights, so anyone (even signed out) could read
-- every shop's sales and earnings. Make it respect the caller's row-level
-- security and keep it away from signed-out visitors.
alter view public.seller_dashboard_stats set (security_invoker = true);
revoke all on public.seller_dashboard_stats from anon;
revoke insert, update, delete, truncate, references, trigger on public.seller_dashboard_stats from authenticated;

-- 3. create_seller_earnings: pin search_path (Supabase linter warning) ----------
alter function public.create_seller_earnings() set search_path = public, pg_temp;

-- 4. Chat integrity ----------------------------------------------------------------
-- a) Participants could UPDATE any column of any message in their thread, so a
--    seller could rewrite what the buyer wrote (or the other way round). The
--    app only ever sets read_at.
revoke update on public.shop_messages from anon, authenticated;
grant update (read_at) on public.shop_messages to authenticated;

-- b) sender_role was taken from the browser, so a buyer could post a message
--    shown as coming from the shop ("the price is now P10"). Derive it from
--    who the sender really is in the conversation.
create or replace function public.enforce_message_sender_role()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_buyer uuid;
  v_seller_user uuid;
begin
  if auth.uid() is null then
    return new; -- service role / SQL editor
  end if;

  select c.buyer_id, s.user_id
  into v_buyer, v_seller_user
  from shop_conversations c
  left join shop_sellers s on s.id = c.seller_id
  where c.id = new.conversation_id;

  new.sender_id := auth.uid();

  if auth.uid() = v_buyer and auth.uid() is distinct from v_seller_user then
    new.sender_role := 'buyer';
  elsif auth.uid() = v_seller_user and auth.uid() is distinct from v_buyer then
    new.sender_role := 'seller';
  end if;

  new.read_at := null;
  return new;
end;
$$;

revoke execute on function public.enforce_message_sender_role() from public, anon, authenticated;

drop trigger if exists enforce_message_sender_role on public.shop_messages;
create trigger enforce_message_sender_role
  before insert on public.shop_messages
  for each row execute function public.enforce_message_sender_role();

-- c) Conversations are created and updated only through
--    get_or_create_conversation() / message_customer(), which check that the
--    shop is public and that the seller really sold to the customer. The direct
--    insert/update policies let a user bypass those checks (e.g. a shop could
--    open a thread with any user id, or rename the customer).
drop policy if exists conversations_insert_participant on public.shop_conversations;
drop policy if exists conversations_insert_buyer on public.shop_conversations;
drop policy if exists conversations_update_participants on public.shop_conversations;
revoke insert, update, delete on public.shop_conversations from anon, authenticated;
