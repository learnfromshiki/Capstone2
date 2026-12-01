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

-- 5. Reviews: no forged shop replies or names -------------------------------------
-- The insert rule checked the rating and the purchase, but every other column
-- came from the browser. A buyer could post a review that already carried a
-- "Shop reply" the shop never wrote, pre-hide it, back-date it, or sign it as
-- someone else. Shop replies go through reply_to_review() and hiding through
-- moderate_review(), so a new review starts clean and is signed with the
-- buyer's own profile, exactly as the app already does.
create or replace function public.guard_new_review()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_name text;
  v_avatar text;
begin
  if auth.uid() is null or public.is_admin() then
    return new;
  end if;

  select coalesce(nullif(btrim(p.full_name), ''), nullif(split_part(coalesce(p.email, ''), '@', 1), ''), 'Customer'),
         p.avatar_url
  into v_name, v_avatar
  from profiles p
  where p.id = auth.uid();

  new.user_id := auth.uid();
  new.reviewer_name := coalesce(v_name, 'Customer');
  new.reviewer_avatar_url := v_avatar;
  new.seller_reply := null;
  new.seller_reply_at := null;
  new.is_hidden := false;
  new.created_at := now();
  return new;
end;
$$;

revoke execute on function public.guard_new_review() from public, anon, authenticated;

drop trigger if exists guard_new_review on public.shop_reviews;
create trigger guard_new_review
  before insert on public.shop_reviews
  for each row execute function public.guard_new_review();

-- 6. Email: skip reserved test domains ----------------------------------------------
-- Same as the send_app_email() in the email setup scripts, plus one check:
-- addresses on reserved domains (.test, .example, .invalid, .localhost) can
-- never receive mail, so they are skipped instead of bouncing through Brevo.
create or replace function public.send_app_email(p_to_email text, p_to_name text, p_subject text, p_html text)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_key text := public.app_secret('brevo_api_key');
  v_from_email text := coalesce(public.app_secret('mail_from_email'), '');
  v_from_name text := coalesce(public.app_secret('mail_from_name'), 'CONNECT-Daet.ph');
begin
  if coalesce(v_key, '') = '' or coalesce(v_from_email, '') = '' then
    return;
  end if;

  if coalesce(btrim(p_to_email), '') = '' then
    return;
  end if;

  if lower(btrim(p_to_email)) ~ '\.(test|example|invalid|localhost)$' then
    return;
  end if;

  if not exists (select 1 from pg_extension where extname = 'pg_net') then
    raise notice 'pg_net is not enabled, so no email was sent to %', p_to_email;
    return;
  end if;

  perform net.http_post(
    url := 'https://api.brevo.com/v3/smtp/email',
    headers := jsonb_build_object(
      'Content-Type', 'application/json',
      'accept', 'application/json',
      'api-key', v_key
    ),
    body := jsonb_build_object(
      'sender', jsonb_build_object('email', v_from_email, 'name', v_from_name),
      'to', jsonb_build_array(
        jsonb_build_object('email', p_to_email, 'name', coalesce(nullif(btrim(p_to_name), ''), p_to_email))
      ),
      'subject', p_subject,
      'htmlContent', p_html
    )
  );
exception
  when others then
    raise notice 'Could not send the email to %: %', p_to_email, sqlerrm;
end;
$$;

revoke execute on function public.send_app_email(text, text, text, text) from public, anon, authenticated;

-- 7. Notifications for deleted accounts ---------------------------------------------
-- Orders outlive the customer's account (user_id has no foreign key). Every
-- status change notifies the customer, and inserting a notification for a
-- deleted user broke shop_notifications' foreign key, which rolled back the
-- whole status update. Such an order could never be confirmed, shipped,
-- delivered or auto-confirmed. Skip recipients that no longer exist.
create or replace function public.push_notification(p_user_id uuid, p_audience text, p_kind text, p_title text, p_body text default null, p_link text default null)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  if p_user_id is null or coalesce(btrim(p_title), '') = '' then
    return;
  end if;

  if not exists (select 1 from auth.users where id = p_user_id) then
    return;
  end if;

  insert into shop_notifications (user_id, audience, kind, title, body, link)
  values (p_user_id, p_audience, p_kind, left(p_title, 160), left(p_body, 400), p_link);
end;
$$;

revoke execute on function public.push_notification(uuid, text, text, text, text, text) from public, anon, authenticated;

-- 8. Re-run after any later setup script ------------------------------------------
-- Trigger functions created by later scripts (e.g. guard_order_status_rules)
-- get the default public EXECUTE grant again. Run this block after any other
-- supabase-*.sql file; it is harmless to repeat.
do $$
declare f record;
begin
  for f in select p.oid::regprocedure as sig from pg_proc p
           where p.pronamespace = 'public'::regnamespace and p.prorettype = 'trigger'::regtype
  loop
    execute format('revoke execute on function %s from public, anon, authenticated', f.sig);
  end loop;
end $$;
