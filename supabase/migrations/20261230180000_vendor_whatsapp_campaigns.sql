-- WhatsApp offer campaigns for a shop (plan feature whatsapp_campaigns, Growth and up), on Sndmart's own WhatsApp sender
-- (wa_outbox and the whatsapp-notify edge function). Off until both are set:
--   1. the WhatsApp template "vendor_offer" (a marketing template approved by Meta) is enabled in wa_notify_templates;
--      its 3 variables are the shop's name, the offer text and the website link;
--   2. the price of one message (website_channel_settings.wa_campaign_price, Rs) is above 0 for the shop's city.
-- Only the shop's own customers (a delivered order in the last 180 days) who said yes to WhatsApp offers
-- (wa_marketing_optin) and did not stop them (wa_optouts) get it. At most 1000 a send, 1 send in 3 days.
-- The shop pays messages x price from its Sndmart wallet before anything is queued.
begin;

alter table public.website_channel_settings add column if not exists wa_campaign_price numeric not null default 0 check (wa_campaign_price between 0 and 10);

insert into public.wa_notify_templates(key, template_name, lang, enabled, category, title)
values ('vendor_offer', 'sndmart_shop_offer', 'en', false, 'marketing', 'Shop offer campaign (vars: shop name, offer, website link)')
on conflict (key) do nothing;

create table if not exists public.website_wa_campaigns (
  id uuid primary key default gen_random_uuid(),
  storefront_id uuid not null references public.vendor_storefronts(id) on delete cascade,
  offer text not null,
  recipients integer not null,
  price numeric not null,
  amount numeric not null,
  created_by uuid,
  created_at timestamptz not null default now()
);
create index if not exists website_wa_campaigns_storefront_idx on public.website_wa_campaigns(storefront_id, created_at desc);
alter table public.website_wa_campaigns enable row level security;
revoke all on public.website_wa_campaigns from anon, authenticated;

-- the shop's customers who may get a WhatsApp offer: their WhatsApp numbers (91 and 10 digits)
create or replace function public.website_wa_audience(p_vendor_id uuid)
returns table(phone text) language sql stable security definer set search_path to '' as $$
  select distinct public.wa_digits(pr.phone)
    from public.orders o join public.profiles pr on pr.id = o.customer_id
   where o.vendor_id = p_vendor_id and o.status = 'delivered' and o.created_at > now() - interval '180 days'
     and public.wa_digits(pr.phone) ~ '^91[6-9][0-9]{9}$'
     and exists (select 1 from public.wa_marketing_optin m where public.wa_digits(m.phone) = public.wa_digits(pr.phone))
     and not exists (select 1 from public.wa_optouts x where public.wa_digits(x.phone) = public.wa_digits(pr.phone))
$$;
revoke all on function public.website_wa_audience(uuid) from public, anon, authenticated;

create or replace function public.vendor_get_whatsapp_campaigns()
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare vid uuid := public.current_vendor_id(); st public.vendor_storefronts; s public.website_channel_settings; v_ready boolean;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  select * into st from public.vendor_storefronts where vendor_id = vid;
  if st.id is null then raise exception 'Pehle website banayein.'; end if;
  s := public.website_settings((select v.city_id from public.vendors v where v.id = vid));
  v_ready := coalesce(s.wa_campaign_price, 0) > 0 and exists (select 1 from public.wa_notify_templates t where t.key = 'vendor_offer' and t.enabled);
  return jsonb_build_object('allowed', public.website_has_feature(st, 'whatsapp_campaigns'), 'plan_name', public.website_feature_tier_name('whatsapp_campaigns'),
    'ready', v_ready, 'price', s.wa_campaign_price,
    'audience', (select count(*) from public.website_wa_audience(vid)), 'wallet', round(public.vendor_wallet_available(vid), 2),
    'next_at', (select max(c.created_at) + interval '3 days' from public.website_wa_campaigns c where c.storefront_id = st.id having max(c.created_at) > now() - interval '3 days'),
    'history', coalesce((select jsonb_agg(jsonb_build_object('offer', c.offer, 'recipients', c.recipients, 'amount', c.amount, 'at', c.created_at) order by c.created_at desc)
                           from (select * from public.website_wa_campaigns x where x.storefront_id = st.id order by x.created_at desc limit 10) c), '[]'::jsonb));
end $$;
revoke all on function public.vendor_get_whatsapp_campaigns() from public, anon, authenticated;
grant execute on function public.vendor_get_whatsapp_campaigns() to authenticated;

-- p_expected: the number of customers the vendor saw and said yes to; a different number stops the send
create or replace function public.vendor_send_whatsapp_campaign(p_offer text, p_expected integer)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare vid uuid := public.current_vendor_id(); st public.vendor_storefronts; v public.vendors; s public.website_channel_settings;
        v_offer text := nullif(btrim(regexp_replace(regexp_replace(coalesce(p_offer, ''), '[<>*_~]', '', 'g'), '\s+', ' ', 'g')), '');
        v_n integer; v_amount numeric; v_id uuid; v_url text;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  select * into st from public.vendor_storefronts where vendor_id = vid for update;
  if st.id is null then raise exception 'Pehle website banayein.'; end if;
  perform public.website_need_feature(st, 'whatsapp_campaigns');
  if st.status <> 'live' then raise exception 'Website live honi chahiye.'; end if;
  select * into v from public.vendors where id = vid;
  s := public.website_settings(v.city_id);
  if coalesce(s.wa_campaign_price, 0) <= 0 or not exists (select 1 from public.wa_notify_templates t where t.key = 'vendor_offer' and t.enabled) then
    raise exception 'WhatsApp campaign abhi chalu nahi hua hai.';
  end if;
  if v_offer is null or length(v_offer) > 120 then raise exception 'Offer 1 se 120 akshar.'; end if;
  if v_offer ~* '(https?://|www\.|\.com|\.in\b)' then raise exception 'Offer mein link na daalein; message mein aapki website ka link apne aap jaata hai.'; end if;
  if exists (select 1 from public.website_wa_campaigns c where c.storefront_id = st.id and c.created_at > now() - interval '3 days') then
    raise exception 'Har 3 din mein ek campaign. Customers zyada message se block kar dete hain.';
  end if;
  select count(*) into v_n from public.website_wa_audience(vid);
  v_n := least(v_n, 1000);
  if v_n = 0 then raise exception 'Abhi koi customer WhatsApp offer ke liye haan nahi bola hai.'; end if;
  if v_n is distinct from p_expected then raise exception 'Customers ki ginti badal gayi (ab %). Dobara dekh kar bhejein.', v_n; end if;
  v_amount := round(v_n * s.wa_campaign_price, 2);
  perform 1 from public.vendors where id = vid for update;
  if public.vendor_wallet_available(vid) < v_amount then
    raise exception 'Wallet mein Rs % chahiye, abhi Rs % hai.', trim_scale(v_amount), trim_scale(round(greatest(public.vendor_wallet_available(vid), 0), 2));
  end if;
  v_url := public.website_public_url(st);
  insert into public.website_wa_campaigns(storefront_id, offer, recipients, price, amount, created_by) values (st.id, v_offer, v_n, s.wa_campaign_price, v_amount, auth.uid()) returning id into v_id;
  insert into public.vendor_wallet_transactions(vendor_id, type, amount, description)
  values (vid, 'website_fee', v_amount, format('WhatsApp offer campaign, %s messages x Rs %s', v_n, trim_scale(s.wa_campaign_price)));
  insert into public.wa_outbox(kind, phone, template_key, params, status)
  select 'template', a.phone, 'vendor_offer', jsonb_build_array(left(v.name, 60), v_offer, v_url), 'pending'
    from (select phone from public.website_wa_audience(vid) order by phone limit 1000) a;
  begin
    perform net.http_post(url := 'https://zennmoughfhennwgecgo.supabase.co/functions/v1/whatsapp-notify', headers := public.internal_push_headers(), body := '{}'::jsonb);
  exception when others then null;
  end;
  return public.vendor_get_whatsapp_campaigns() || jsonb_build_object('sent_to', v_n, 'amount', v_amount);
end $$;
revoke all on function public.vendor_send_whatsapp_campaign(text, integer) from public, anon, authenticated;
grant execute on function public.vendor_send_whatsapp_campaign(text, integer) to authenticated;

-- the City Admin or super admin sets the helper's daily answers and the WhatsApp message price for a city
create or replace function public.admin_get_website_extras(p_city_id uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare s public.website_channel_settings;
begin
  if p_city_id is null or not (public.is_super_admin() or public.is_city_admin_for(p_city_id)) then raise exception 'Not allowed'; end if;
  s := public.website_settings(p_city_id);
  return jsonb_build_object('ai_chat_daily', coalesce(s.ai_chat_daily, 50), 'wa_campaign_price', coalesce(s.wa_campaign_price, 0),
    'wa_template_ready', exists (select 1 from public.wa_notify_templates t where t.key = 'vendor_offer' and t.enabled));
end $$;
revoke all on function public.admin_get_website_extras(uuid) from public, anon, authenticated;
grant execute on function public.admin_get_website_extras(uuid) to authenticated;

create or replace function public.admin_save_website_extras(p_city_id uuid, p_ai_chat_daily integer, p_wa_campaign_price numeric)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare s public.website_channel_settings;
begin
  if p_city_id is null or not (public.is_super_admin() or public.is_city_admin_for(p_city_id)) then raise exception 'Not allowed'; end if;
  if p_ai_chat_daily is null or p_ai_chat_daily not between 0 and 5000 then raise exception 'AI helper: 0 se 5000 jawab roz'; end if;
  if p_wa_campaign_price is null or p_wa_campaign_price not between 0 and 10 then raise exception 'WhatsApp message ki keemat 0 se 10 rupaye'; end if;
  -- a city with no row yet gets one with the usual rules first
  if not exists (select 1 from public.website_channel_settings x where x.city_id = p_city_id) then
    s := public.website_settings(p_city_id);
    s.ai_chat_daily := 50; s.wa_campaign_price := 0; s.updated_at := now(); s.updated_by := auth.uid();
    insert into public.website_channel_settings select (s).* on conflict (city_id) do nothing;
  end if;
  update public.website_channel_settings set ai_chat_daily = p_ai_chat_daily, wa_campaign_price = round(p_wa_campaign_price, 2), updated_at = now(), updated_by = auth.uid()
   where city_id = p_city_id;
  return public.admin_get_website_extras(p_city_id);
end $$;
revoke all on function public.admin_save_website_extras(uuid, integer, numeric) from public, anon, authenticated;
grant execute on function public.admin_save_website_extras(uuid, integer, numeric) to authenticated;

commit;
