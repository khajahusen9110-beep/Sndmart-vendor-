-- Offer notifications to website customers (plan feature push_offers, Growth and up).
-- A customer who taps "Offers ki notification" on a shop's website follows that shop. The shop sends an offer from the app;
-- every follower gets it in the Sndmart notifications and as a phone notification where they turned those on
-- (the existing notifications pipeline sends the push). Limits: 1 send a day and 3 a week per shop, 2000 followers a send.
-- A follower can stop at any time on the website.
begin;

create table if not exists public.website_offer_followers (
  storefront_id uuid not null references public.vendor_storefronts(id) on delete cascade,
  customer_id uuid not null,
  created_at timestamptz not null default now(),
  primary key (storefront_id, customer_id)
);
create index if not exists website_offer_followers_customer_idx on public.website_offer_followers(customer_id);
alter table public.website_offer_followers enable row level security;
revoke all on public.website_offer_followers from anon, authenticated;

create table if not exists public.website_offer_sends (
  id uuid primary key default gen_random_uuid(),
  storefront_id uuid not null references public.vendor_storefronts(id) on delete cascade,
  title text not null,
  body text not null,
  sent_to integer not null default 0,
  created_at timestamptz not null default now()
);
create index if not exists website_offer_sends_storefront_idx on public.website_offer_sends(storefront_id, created_at desc);
alter table public.website_offer_sends enable row level security;
revoke all on public.website_offer_sends from anon, authenticated;

-- the customer follows or stops following a shop's offers; returns whether they follow now
create or replace function public.customer_follow_offers(p_storefront_id uuid, p_on boolean)
returns boolean language plpgsql security definer set search_path to '' as $$
begin
  if auth.uid() is null then raise exception 'Pehle login karein.'; end if;
  if not exists (select 1 from public.vendor_storefronts s where s.id = p_storefront_id and s.status = 'live') then raise exception 'Website nahi mili.'; end if;
  if p_on then insert into public.website_offer_followers(storefront_id, customer_id) values (p_storefront_id, auth.uid()) on conflict do nothing;
  else delete from public.website_offer_followers where storefront_id = p_storefront_id and customer_id = auth.uid(); end if;
  return p_on;
end $$;
revoke all on function public.customer_follow_offers(uuid, boolean) from public, anon, authenticated;
grant execute on function public.customer_follow_offers(uuid, boolean) to authenticated;

-- the website asks: may this shop send offers, and does this customer follow it?
create or replace function public.get_storefront_offer_follow(p_storefront_id uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare st public.vendor_storefronts;
begin
  select * into st from public.vendor_storefronts where id = p_storefront_id and status = 'live';
  if st.id is null or not public.website_has_feature(st, 'push_offers') then return jsonb_build_object('on', false); end if;
  return jsonb_build_object('on', true, 'following', auth.uid() is not null
    and exists (select 1 from public.website_offer_followers f where f.storefront_id = st.id and f.customer_id = auth.uid()));
end $$;
revoke all on function public.get_storefront_offer_follow(uuid) from public;
grant execute on function public.get_storefront_offer_follow(uuid) to anon, authenticated;

create or replace function public.vendor_get_offer_notifications()
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare vid uuid := public.current_vendor_id(); st public.vendor_storefronts;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  select * into st from public.vendor_storefronts where vendor_id = vid;
  if st.id is null then raise exception 'Pehle website banayein.'; end if;
  return jsonb_build_object('allowed', public.website_has_feature(st, 'push_offers'), 'plan_name', public.website_feature_tier_name('push_offers'),
    'followers', (select count(*) from public.website_offer_followers f where f.storefront_id = st.id),
    'sent_today', exists (select 1 from public.website_offer_sends x where x.storefront_id = st.id
                            and x.created_at >= date_trunc('day', now() at time zone 'Asia/Kolkata') at time zone 'Asia/Kolkata'),
    'sent_week', (select count(*) from public.website_offer_sends x where x.storefront_id = st.id and x.created_at > now() - interval '7 days'),
    'history', coalesce((select jsonb_agg(jsonb_build_object('title', x.title, 'body', x.body, 'sent_to', x.sent_to, 'at', x.created_at) order by x.created_at desc)
                           from (select * from public.website_offer_sends y where y.storefront_id = st.id order by y.created_at desc limit 10) x), '[]'::jsonb));
end $$;
revoke all on function public.vendor_get_offer_notifications() from public, anon, authenticated;
grant execute on function public.vendor_get_offer_notifications() to authenticated;

-- sends one offer to the followers; the text is the vendor's own (plain, short), the tap opens the website
create or replace function public.vendor_send_offer_notification(p_title text, p_body text)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare vid uuid := public.current_vendor_id(); st public.vendor_storefronts; v public.vendors; v_send uuid; v_n integer := 0; r record;
        v_title text := nullif(btrim(regexp_replace(coalesce(p_title, ''), '[<>]', '', 'g')), '');
        v_body text := nullif(btrim(regexp_replace(coalesce(p_body, ''), '[<>]', '', 'g')), '');
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  select * into st from public.vendor_storefronts where vendor_id = vid for update;
  if st.id is null then raise exception 'Pehle website banayein.'; end if;
  perform public.website_need_feature(st, 'push_offers');
  if st.status <> 'live' then raise exception 'Website live honi chahiye.'; end if;
  if v_title is null or length(v_title) > 50 then raise exception 'Heading 1 se 50 akshar.'; end if;
  if v_body is null or length(v_body) > 150 then raise exception 'Message 1 se 150 akshar.'; end if;
  if v_body ~* '(https?://|www\.)' then raise exception 'Message mein link na daalein; notification par tap karne se aapki website khulti hai.'; end if;
  if exists (select 1 from public.website_offer_sends x where x.storefront_id = st.id
               and x.created_at >= date_trunc('day', now() at time zone 'Asia/Kolkata') at time zone 'Asia/Kolkata') then
    raise exception 'Aaj ek notification bhej chuke hain. Kal phir bhej sakte hain.';
  end if;
  if (select count(*) from public.website_offer_sends x where x.storefront_id = st.id and x.created_at > now() - interval '7 days') >= 3 then
    raise exception 'Ek hafte mein 3 notification tak. Customers zyada notification se pareshaan hote hain.';
  end if;
  if not exists (select 1 from public.website_offer_followers w where w.storefront_id = st.id) then raise exception 'Abhi koi customer aapke offers follow nahi karta.'; end if;
  select * into v from public.vendors where id = vid;
  insert into public.website_offer_sends(storefront_id, title, body) values (st.id, v_title, v_body) returning id into v_send;
  for r in select x.customer_id from public.website_offer_followers x where x.storefront_id = st.id order by x.created_at limit 2000 loop
    perform public.create_user_notification(r.customer_id, 'customer', left(v.name || ': ' || v_title, 80), v_body,
      jsonb_build_object('type', 'website_offer', 'storefront_id', st.id, 'url', public.website_public_url(st), 'send_id', v_send));
    v_n := v_n + 1;
  end loop;
  update public.website_offer_sends set sent_to = v_n where id = v_send;
  return public.vendor_get_offer_notifications() || jsonb_build_object('sent_to', v_n);
end $$;
revoke all on function public.vendor_send_offer_notification(text, text) from public, anon, authenticated;
grant execute on function public.vendor_send_offer_notification(text, text) to authenticated;

commit;
