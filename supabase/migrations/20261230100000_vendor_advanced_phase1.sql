-- Vendor advanced features, phase 1: four plans (Free, Growth, Pro, Enterprise), and the tools that bring a website more orders.
--   1. Plans: one table says what each plan holds and costs. Free = no paid plan. The Rs 999 plan of today is Growth.
--      Pro and Enterprise stay off sale until the super admin sets their price.
--   2. Flash sale: % off chosen items (or all) for a fixed time.
--   3. Buy X get Y: e.g. buy 2 get 1 free on chosen items.
--   4. Loyalty points: customers earn points on delivered website orders and spend them on the next order.
--   5. Referral: a customer shares a code; a new customer gets money off the first order, the sharer gets points.
--   6. Wishlist, product reviews and ratings, saved carts (customers who left without ordering).
-- Every discount here is the vendor's own (like the website coupons): it comes off the vendor's amount, commission is on what is left.
-- Needs the website migrations of 28-29 Dec. Safe to run twice. Undo: rollbacks/20261230100000_vendor_advanced_phase1_rollback.sql
begin;

-- ---------------------------------------------------------------- 1. plans
create table if not exists public.website_plan_tiers (
  tier text primary key check (tier in ('free', 'growth', 'pro', 'enterprise')),
  name text not null,
  blurb text,
  -- per month, Rs. Growth without a price uses the city's website plan price (Rs 999 today)
  monthly_price numeric(10, 2) check (monthly_price is null or monthly_price between 1 and 100000),
  on_sale boolean not null default false,
  sort integer not null default 0,
  features text[] not null default '{}',
  updated_at timestamptz not null default now(),
  updated_by uuid
);
comment on table public.website_plan_tiers is 'What each vendor website plan holds and costs. Only the super admin changes it.';
alter table public.website_plan_tiers enable row level security;
revoke all on public.website_plan_tiers from anon, authenticated;

-- the list of feature keys the apps know (the super admin may move a key from one plan to another)
create or replace function public.website_feature_list()
returns table(key text, label text, area text) language sql immutable set search_path to '' as $$
  values
    ('website', 'Apni website aur Sndmart subdomain', 'website'), ('templates', 'Designs, rang aur fonts', 'website'),
    ('ai_basic', 'AI designer aur writer (thode free uses)', 'ai'), ('products', 'Products, size aur stock', 'business'),
    ('orders', 'Orders, delivery aur pickup', 'business'), ('coupons', 'Coupons', 'marketing'),
    ('reviews', 'Customer reviews aur rating', 'customers'), ('wishlist', 'Wishlist', 'customers'),
    ('custom_domain', 'Apna domain', 'website'), ('hide_badge', '"Sndmart par bani" badge hatana', 'website'),
    ('zero_commission', 'Website orders par 0% commission', 'money'), ('ai_advanced', 'Zyada AI uses aur AI tools (product text, posts, tips)', 'ai'),
    ('ai_chatbot', 'AI customer ke sawalon ka jawab de', 'ai'),
    ('push_offers', 'Customers ko offer ki notification', 'marketing'), ('ai_photos', 'AI se photo ka background', 'ai'),
    ('whatsapp_campaigns', 'WhatsApp offer campaign', 'marketing'),
    ('flash_sale', 'Flash sale', 'marketing'), ('bundle_offers', 'Buy X get Y offers', 'marketing'),
    ('loyalty', 'Loyalty points', 'marketing'), ('referral', 'Referral program', 'marketing'),
    ('saved_carts', 'Chhoote hue carts', 'marketing'), ('marketing_analytics', 'Marketing report', 'reports'),
    ('gst_invoice', 'GST bill', 'business'), ('advanced_reports', 'Profit-loss aur detailed reports', 'reports'),
    ('staff_accounts', 'Staff accounts aur permissions', 'business'), ('automation', 'Automatic kaam (workflows)', 'growth'),
    ('export_data', 'Data export (Excel)', 'growth'), ('integrations', 'Doosre apps se jodna', 'growth'),
    ('api_access', 'API access', 'growth'), ('multi_branch', 'Kai branch ek account se', 'growth'), ('b2b_pricing', 'Wholesale aur B2B rate', 'business')
$$;
grant execute on function public.website_feature_list() to anon, authenticated, service_role;

insert into public.website_plan_tiers(tier, name, blurb, monthly_price, on_sale, sort, features) values
  ('free', 'Free', 'Website, AI se design, products aur orders', null, true, 0,
   array['website', 'templates', 'ai_basic', 'products', 'orders', 'coupons', 'reviews', 'wishlist']),
  ('growth', 'Growth', 'Zyada AI, marketing aur reports', null, true, 1,
   array['website', 'templates', 'ai_basic', 'products', 'orders', 'coupons', 'reviews', 'wishlist',
         'custom_domain', 'hide_badge', 'zero_commission', 'ai_advanced', 'ai_chatbot', 'push_offers', 'ai_photos', 'whatsapp_campaigns', 'flash_sale', 'bundle_offers', 'loyalty', 'referral', 'saved_carts', 'marketing_analytics']),
  ('pro', 'Pro', 'Automatic kaam, GST bill aur detailed reports', null, false, 2,
   array['website', 'templates', 'ai_basic', 'products', 'orders', 'coupons', 'reviews', 'wishlist',
         'custom_domain', 'hide_badge', 'zero_commission', 'ai_advanced', 'ai_chatbot', 'push_offers', 'ai_photos', 'whatsapp_campaigns', 'flash_sale', 'bundle_offers', 'loyalty', 'referral', 'saved_carts', 'marketing_analytics',
         'gst_invoice', 'advanced_reports', 'staff_accounts', 'automation', 'export_data', 'integrations']),
  ('enterprise', 'Enterprise', 'API, kai branch aur bade business ke tools', null, false, 3,
   array['website', 'templates', 'ai_basic', 'products', 'orders', 'coupons', 'reviews', 'wishlist',
         'custom_domain', 'hide_badge', 'zero_commission', 'ai_advanced', 'ai_chatbot', 'push_offers', 'ai_photos', 'whatsapp_campaigns', 'flash_sale', 'bundle_offers', 'loyalty', 'referral', 'saved_carts', 'marketing_analytics',
         'gst_invoice', 'advanced_reports', 'staff_accounts', 'automation', 'export_data', 'integrations', 'api_access', 'multi_branch', 'b2b_pricing'])
on conflict (tier) do nothing;

-- which paid plan a website has while its plan runs (today's Rs 999 plan = growth)
alter table public.vendor_storefronts add column if not exists plan_tier text not null default 'growth';
alter table public.vendor_storefronts drop constraint if exists vendor_storefronts_plan_tier_check;
alter table public.vendor_storefronts add constraint vendor_storefronts_plan_tier_check check (plan_tier in ('growth', 'pro', 'enterprise'));
alter table public.website_payments add column if not exists tier text not null default 'growth';
alter table public.website_payments drop constraint if exists website_payments_tier_check;
alter table public.website_payments add constraint website_payments_tier_check check (tier in ('growth', 'pro', 'enterprise'));

create or replace function public.website_tier(st public.vendor_storefronts)
returns text language sql stable security definer set search_path to '' as $$
  select case when st.id is null then 'free' when public.website_plan_active(st) then coalesce(st.plan_tier, 'growth') else 'free' end
$$;
revoke all on function public.website_tier(public.vendor_storefronts) from public, anon, authenticated;

create or replace function public.website_has_feature(st public.vendor_storefronts, p_key text)
returns boolean language sql stable security definer set search_path to '' as $$
  select coalesce((select p_key = any (t.features) from public.website_plan_tiers t where t.tier = public.website_tier(st)), false)
$$;
revoke all on function public.website_has_feature(public.vendor_storefronts, text) from public, anon, authenticated;

-- the lowest plan that holds a feature (for "this is in the Growth plan")
create or replace function public.website_feature_tier_name(p_key text)
returns text language sql stable security definer set search_path to '' as $$
  select t.name from public.website_plan_tiers t where p_key = any (t.features) order by t.sort limit 1
$$;
revoke all on function public.website_feature_tier_name(text) from public, anon, authenticated;

create or replace function public.website_need_feature(st public.vendor_storefronts, p_key text)
returns void language plpgsql stable security definer set search_path to '' as $$
begin
  if not public.website_has_feature(st, p_key) then
    raise exception 'Ye feature % plan mein hai. Website > Plan se plan lein.', coalesce(public.website_feature_tier_name(p_key), 'Growth');
  end if;
end $$;
revoke all on function public.website_need_feature(public.vendor_storefronts, text) from public, anon, authenticated;

-- the monthly price of a paid plan for this website, or null when it is not on sale here
create or replace function public.website_tier_price(st public.vendor_storefronts, p_tier text)
returns numeric language sql stable security definer set search_path to '' as $$
  select case when t.tier = 'growth' then case when s.subscription_plan_enabled and t.on_sale then coalesce(t.monthly_price, s.subscription_price) end
              when t.on_sale then t.monthly_price end
    from public.website_plan_tiers t
    cross join lateral (select * from public.website_settings((select v.city_id from public.vendors v where v.id = st.vendor_id))) s
   where t.tier = p_tier and t.tier <> 'free'
$$;
revoke all on function public.website_tier_price(public.vendor_storefronts, text) from public, anon, authenticated;

-- the price always comes from here, never from the app. The old 3-argument form stays for callers that know only Growth.
create or replace function public.website_payment_price(st public.vendor_storefronts, p_kind text, p_quantity integer, p_tier text)
returns integer language plpgsql stable security definer set search_path to '' as $$
declare v_price numeric;
begin
  if p_kind = 'plan' then
    if coalesce(st.free_access, false) then raise exception 'ALREADY_FREE'; end if;
    if p_tier is null or p_tier not in ('growth', 'pro', 'enterprise') then raise exception 'INVALID_REQUEST'; end if;
    v_price := public.website_tier_price(st, p_tier);
    if v_price is null or v_price <= 0 then raise exception 'PLAN_NOT_AVAILABLE'; end if;
    if p_quantity is null or p_quantity not in (1, 3, 6, 12) then raise exception 'INVALID_REQUEST'; end if;
    return round(v_price * 100)::integer * p_quantity;
  end if;
  return public.website_payment_price(st, p_kind, p_quantity);
end $$;
revoke all on function public.website_payment_price(public.vendor_storefronts, text, integer, text) from public, anon, authenticated;

drop function if exists public.website_payment_prepare(uuid, text, integer);
create or replace function public.website_payment_prepare(p_user_id uuid, p_kind text, p_quantity integer default null, p_tier text default 'growth')
returns jsonb language plpgsql security definer set search_path to '' as $$
declare st public.vendor_storefronts; pay public.website_payments; v_paise integer; v_tier text := coalesce(nullif(p_tier, ''), 'growth');
begin
  st := public.website_payment_storefront(p_user_id);
  perform 1 from public.vendor_storefronts where id = st.id for update;
  v_paise := public.website_payment_price(st, p_kind, p_quantity, v_tier);
  select * into pay from public.website_payments where storefront_id = st.id and kind = p_kind and method = 'razorpay' and status = 'created'
     and amount_paise = v_paise and coalesce(months, credits) = p_quantity and (p_kind <> 'plan' or tier = v_tier)
     and created_at > now() - interval '30 minutes' order by created_at desc limit 1;
  if pay.id is null then
    insert into public.website_payments(storefront_id, vendor_id, kind, months, credits, amount_paise, method, created_by, tier)
    values (st.id, st.vendor_id, p_kind, case when p_kind = 'plan' then p_quantity end, case when p_kind = 'ai_credits' then p_quantity end, v_paise, 'razorpay', p_user_id,
            case when p_kind = 'plan' then v_tier else 'growth' end) returning * into pay;
  end if;
  return jsonb_build_object('id', pay.id, 'amount_paise', pay.amount_paise, 'razorpay_order_id', pay.razorpay_order_id, 'status', pay.status);
end $$;
revoke all on function public.website_payment_prepare(uuid, text, integer, text) from public, anon, authenticated;
grant execute on function public.website_payment_prepare(uuid, text, integer, text) to service_role;

drop function if exists public.vendor_pay_website_from_wallet(text, integer);
create or replace function public.vendor_pay_website_from_wallet(p_kind text, p_quantity integer default null, p_tier text default 'growth')
returns jsonb language plpgsql security definer set search_path to '' as $$
declare st public.vendor_storefronts; pay public.website_payments; v_paise integer; v_amount numeric; v_tier text := coalesce(nullif(p_tier, ''), 'growth');
begin
  if auth.uid() is null then raise exception 'Please sign in again.'; end if;
  begin
    st := public.website_payment_storefront(auth.uid());
    v_paise := public.website_payment_price(st, p_kind, p_quantity, v_tier);
  exception when raise_exception then raise exception '%', public.website_payment_error(sqlerrm); end;
  perform 1 from public.vendors where id = st.vendor_id for update;
  if exists (select 1 from public.website_payments where storefront_id = st.id and kind = p_kind and method = 'wallet' and status = 'paid' and paid_at > now() - interval '20 seconds') then
    raise exception 'Ye payment abhi ho chuka hai.';
  end if;
  v_amount := v_paise / 100.0;
  if public.vendor_wallet_available(st.vendor_id) < v_amount then
    raise exception 'Wallet mein Rs % chahiye, abhi Rs % hai. UPI se payment karein.', trim_scale(round(v_amount, 2)), trim_scale(round(greatest(public.vendor_wallet_available(st.vendor_id), 0), 2));
  end if;
  insert into public.website_payments(storefront_id, vendor_id, kind, months, credits, amount_paise, method, status, paid_at, created_by, tier)
  values (st.id, st.vendor_id, p_kind, case when p_kind = 'plan' then p_quantity end, case when p_kind = 'ai_credits' then p_quantity end, v_paise, 'wallet', 'paid', now(), auth.uid(),
          case when p_kind = 'plan' then v_tier else 'growth' end) returning * into pay;
  if v_paise > 0 then
    insert into public.vendor_wallet_transactions(vendor_id, type, amount, description)
    values (st.vendor_id, 'website_fee', round(v_amount, 2),
            case when p_kind = 'plan' then format('Website %s plan, %s month(s): Rs %s', (select t.name from public.website_plan_tiers t where t.tier = v_tier), p_quantity, trim_scale(round(v_amount, 2)))
                 else format('Website AI credits, %s: Rs %s', p_quantity, trim_scale(round(v_amount, 2))) end);
  end if;
  perform public.website_payment_apply(pay.id);
  return public.vendor_get_website_plan();
end $$;
revoke all on function public.vendor_pay_website_from_wallet(text, integer, text) from public, anon, authenticated;
grant execute on function public.vendor_pay_website_from_wallet(text, integer, text) to authenticated, service_role;

-- gives what was paid for, exactly once. Changing plan while one runs: the days left are turned into days of the new plan
-- by their value (e.g. 10 days of a Rs 999 plan become 5 days of a Rs 1998 plan), then the months bought are added.
create or replace function public.website_payment_apply(p_id uuid)
returns void language plpgsql security definer set search_path to '' as $$
declare pay public.website_payments; st public.vendor_storefronts; v public.vendors; v_from timestamptz; v_to timestamptz;
        v_old_price numeric; v_new_price numeric; v_left interval; v_tier text;
begin
  select * into pay from public.website_payments where id = p_id;
  select * into st from public.vendor_storefronts where id = pay.storefront_id for update;
  if st.id is null then return; end if;
  select * into v from public.vendors where id = st.vendor_id;
  if pay.kind = 'plan' then
    v_tier := coalesce(pay.tier, 'growth');
    if public.website_plan_active(st) and not coalesce(st.free_access, false) and coalesce(st.plan_tier, 'growth') <> v_tier and st.plan_expires_at > now() then
      v_old_price := coalesce(public.website_tier_price(st, coalesce(st.plan_tier, 'growth')), (select t.monthly_price from public.website_plan_tiers t where t.tier = st.plan_tier));
      v_new_price := pay.amount_paise / 100.0 / greatest(pay.months, 1);
      v_left := st.plan_expires_at - now();
      if coalesce(v_old_price, 0) > 0 and v_new_price > 0 then v_left := v_left * (v_old_price / v_new_price); end if;
      v_from := now() + v_left;
    else
      v_from := greatest(now(), case when st.plan = 'subscription_999' then coalesce(st.plan_expires_at, now()) else now() end);
    end if;
    v_to := v_from + make_interval(months => pay.months);
    update public.vendor_storefronts set plan = 'subscription_999', plan_tier = v_tier, plan_expires_at = v_to, plan_reminder = null where id = st.id;
    update public.website_payments set period_start = v_from, period_end = v_to where id = pay.id;
    if v.user_id is not null then
      perform public.create_user_notification(v.user_id, 'vendor', 'Website plan chalu hai',
        format('Aapka %s plan %s tak chalu hai. Website orders par koi commission nahi lagega.', (select t.name from public.website_plan_tiers t where t.tier = v_tier),
               to_char(v_to at time zone 'Asia/Kolkata', 'DD Mon YYYY')),
        jsonb_build_object('type', 'website_plan', 'storefront_id', st.id, 'expires_at', v_to, 'tier', v_tier));
    end if;
  elsif pay.kind = 'ai_credits' then
    update public.vendor_storefronts set ai_credits = ai_credits + pay.credits where id = st.id;
    if v.user_id is not null then
      perform public.create_user_notification(v.user_id, 'vendor', format('%s AI credits mil gaye', pay.credits),
        'Website ke AI designer aur AI writer mein use karein. Ye credits khatam nahi hote jab tak aap use na karein.',
        jsonb_build_object('type', 'website_ai', 'storefront_id', st.id));
    end if;
  end if;
end $$;
revoke all on function public.website_payment_apply(uuid) from public, anon, authenticated;

create or replace function public.website_features(st public.vendor_storefronts)
returns jsonb language sql stable security definer set search_path to '' as $$
  select jsonb_build_object(
    'plan_active', public.website_plan_active(st), 'free_access', coalesce(st.free_access, false),
    'plan_expires_at', case when st.plan = 'subscription_999' then st.plan_expires_at end,
    'plan_ends_on', case when st.plan = 'subscription_999' then to_char(st.plan_expires_at at time zone 'Asia/Kolkata', 'YYYY-MM-DD') end,
    'plan_ended', st.plan = 'subscription_999' and not public.website_plan_active(st),
    'days_left', case when public.website_plan_active(st) and not st.free_access then ceil(extract(epoch from st.plan_expires_at - now()) / 86400)::int end,
    'commission_percent', public.website_effective_commission(st, (select v.city_id from public.vendors v where v.id = st.vendor_id)),
    'custom_domain', public.website_plan_active(st), 'hide_badge', public.website_plan_active(st),
    'tier', public.website_tier(st),
    'tier_name', (select t.name from public.website_plan_tiers t where t.tier = public.website_tier(st)),
    'keys', coalesce((select to_jsonb(t.features) from public.website_plan_tiers t where t.tier = public.website_tier(st)), '[]'::jsonb))
$$;
revoke all on function public.website_features(public.vendor_storefronts) from public, anon, authenticated;

-- the four plans, as the vendor app shows them
create or replace function public.website_tiers_json(st public.vendor_storefronts)
returns jsonb language sql stable security definer set search_path to '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('tier', t.tier, 'name', t.name, 'blurb', t.blurb, 'features', to_jsonb(t.features),
           'price', case when t.tier = 'free' then 0 else public.website_tier_price(st, t.tier) end,
           'on_sale', t.tier = 'free' or public.website_tier_price(st, t.tier) is not null,
           'current', t.tier = public.website_tier(st)) order by t.sort), '[]'::jsonb)
    from public.website_plan_tiers t
$$;
revoke all on function public.website_tiers_json(public.vendor_storefronts) from public, anon, authenticated;

create or replace function public.vendor_get_website_plan()
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare vid uuid := public.current_vendor_id(); st public.vendor_storefronts; s public.website_channel_settings; v_wallet numeric; v_month record;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  select * into st from public.vendor_storefronts where vendor_id = vid;
  s := public.website_settings((select v.city_id from public.vendors v where v.id = vid));
  v_wallet := public.vendor_wallet_available(vid);
  select count(*) as orders, coalesce(sum(o.subtotal), 0) as sales into v_month from public.orders o
   where o.vendor_id = vid and o.channel = 'website' and o.status = 'delivered' and o.created_at > now() - interval '30 days';
  return jsonb_build_object(
    'has_website', st.id is not null,
    'features', case when st.id is not null then public.website_features(st) end,
    'on_sale', s.subscription_plan_enabled and st.id is not null and not coalesce(st.free_access, false) and public.website_tier_price(st, 'growth') is not null,
    'price', coalesce(public.website_tier_price(st, 'growth'), s.subscription_price), 'commission_percent', s.commission_percent,
    'months', jsonb_build_array(1, 3, 6, 12),
    'tiers', case when st.id is not null then public.website_tiers_json(st) end,
    'feature_labels', (select jsonb_object_agg(f.key, f.label) from public.website_feature_list() f),
    'wallet_available', round(v_wallet, 2),
    'pending_payment_id', (select p.id from public.website_payments p where p.vendor_id = vid and p.method = 'razorpay' and p.status = 'created'
                              and p.razorpay_order_id is not null and p.created_at > now() - interval '2 days' order by p.created_at desc limit 1),
    'ai', case when st.id is not null then public.website_ai_left(st) end,
    'orders_30d', v_month.orders, 'sales_30d', v_month.sales,
    'commission_would_be_30d', round(v_month.sales * s.commission_percent / 100, 2),
    'payments', coalesce((select jsonb_agg(jsonb_build_object('id', p.id, 'kind', p.kind, 'months', p.months, 'credits', p.credits, 'amount', p.amount_paise / 100.0, 'tier', p.tier,
                                  'method', p.method, 'status', p.status, 'paid_at', p.paid_at, 'paid_on', to_char(p.paid_at at time zone 'Asia/Kolkata', 'YYYY-MM-DD'), 'period_end', p.period_end) order by p.paid_at desc)
        from (select * from public.website_payments x where x.vendor_id = vid and x.status in ('paid', 'refunded') order by x.paid_at desc limit 24) p), '[]'::jsonb));
end $$;
revoke all on function public.vendor_get_website_plan() from public, anon, authenticated;
grant execute on function public.vendor_get_website_plan() to authenticated;

-- the payments list of the super admin shows which plan was bought
create or replace function public.admin_list_website_payments(p_city_id uuid default null, p_limit integer default 200)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  if not (public.is_super_admin() or (p_city_id is not null and public.is_city_admin_for(p_city_id))) then raise exception 'Not allowed'; end if;
  return coalesce((select jsonb_agg(r order by r.paid_at desc) from (
    select p.id, p.kind, p.months, p.credits, p.amount_paise / 100.0 as amount, p.method, p.status, p.paid_at, p.period_start, p.period_end, p.note,
           p.razorpay_payment_id, v.id as vendor_id, v.name as vendor_name, v.city_id, st.slug, p.tier
      from public.website_payments p left join public.vendors v on v.id = p.vendor_id left join public.vendor_storefronts st on st.id = p.storefront_id
     where p.status in ('paid', 'refunded') and (p_city_id is null or v.city_id = p_city_id)
     order by p.paid_at desc limit least(greatest(coalesce(p_limit, 200), 1), 1000)) r), '[]'::jsonb);
end $$;

-- super admin: plan names, prices and what each holds
create or replace function public.admin_list_plan_tiers()
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  if not public.is_super_admin() then raise exception 'Not allowed'; end if;
  return jsonb_build_object(
    'tiers', coalesce((select jsonb_agg(to_jsonb(t) - 'updated_by' order by t.sort) from public.website_plan_tiers t), '[]'::jsonb),
    'features', (select jsonb_agg(jsonb_build_object('key', f.key, 'label', f.label, 'area', f.area)) from public.website_feature_list() f),
    'websites', (select jsonb_object_agg(x.tier, x.n) from (select public.website_tier(s) as tier, count(*) as n from public.vendor_storefronts s group by 1) x));
end $$;
revoke all on function public.admin_list_plan_tiers() from public, anon, authenticated;
grant execute on function public.admin_list_plan_tiers() to authenticated;

create or replace function public.admin_save_plan_tier(p jsonb)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare v_tier text := p->>'tier'; v_features text[];
begin
  if not public.is_super_admin() then raise exception 'Not allowed'; end if;
  if not exists (select 1 from public.website_plan_tiers where tier = v_tier) then raise exception 'Plan nahi mila.'; end if;
  if p ? 'features' then
    select coalesce(array_agg(distinct x), '{}') into v_features from jsonb_array_elements_text(p->'features') x;
    if exists (select 1 from unnest(v_features) k where k not in (select f.key from public.website_feature_list() f)) then raise exception 'Unknown feature.'; end if;
    -- a website never loses its own page or its orders
    if not (v_features @> array['website', 'products', 'orders']) then raise exception 'Website, products aur orders har plan mein rehte hain.'; end if;
  end if;
  if v_tier = 'free' and coalesce((p->>'monthly_price')::numeric, 0) > 0 then raise exception 'Free plan ka price nahi hota.'; end if;
  if v_tier = 'free' and p ? 'features' and v_features && array['zero_commission', 'custom_domain', 'hide_badge'] then
    raise exception '0%% commission, apna domain aur badge hatana paid plan mein hi rehte hain.';
  end if;
  update public.website_plan_tiers set
    name = coalesce(nullif(btrim(p->>'name'), ''), name), blurb = case when p ? 'blurb' then nullif(btrim(p->>'blurb'), '') else blurb end,
    monthly_price = case when p ? 'monthly_price' then nullif((p->>'monthly_price')::numeric, 0) else monthly_price end,
    on_sale = case when v_tier = 'free' then true else coalesce((p->>'on_sale')::boolean, on_sale) end,
    features = coalesce(v_features, features), updated_at = now(), updated_by = auth.uid()
   where tier = v_tier;
  if v_tier in ('pro', 'enterprise') and (select t.on_sale and t.monthly_price is null from public.website_plan_tiers t where t.tier = v_tier) then
    raise exception 'Plan chalu karne se pehle uska price daalein.';
  end if;
  return public.admin_list_plan_tiers();
exception when invalid_text_representation or numeric_value_out_of_range then raise exception 'Price sahi daalein.';
  when check_violation then raise exception 'Price Rs 1 se Rs 100000 tak.';
end $$;
revoke all on function public.admin_save_plan_tier(jsonb) from public, anon, authenticated;
grant execute on function public.admin_save_plan_tier(jsonb) to authenticated;

-- super admin or the city admin: which paid plan a website's running plan is (the end date stays)
create or replace function public.admin_set_storefront_tier(p_storefront_id uuid, p_tier text)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare v_city uuid;
begin
  select v.city_id into v_city from public.vendor_storefronts s join public.vendors v on v.id = s.vendor_id where s.id = p_storefront_id;
  if v_city is null and not exists (select 1 from public.vendor_storefronts where id = p_storefront_id) then raise exception 'Website not found'; end if;
  if not (public.is_super_admin() or (v_city is not null and public.is_city_admin_for(v_city))) then raise exception 'Not allowed'; end if;
  if p_tier not in ('growth', 'pro', 'enterprise') then raise exception 'Invalid plan'; end if;
  perform set_config('sndmart.storefront_admin', 'true', true);
  update public.vendor_storefronts set plan_tier = p_tier where id = p_storefront_id;
  return jsonb_build_object('id', p_storefront_id, 'plan_tier', p_tier);
end $$;
revoke all on function public.admin_set_storefront_tier(uuid, text) from public, anon, authenticated;
grant execute on function public.admin_set_storefront_tier(uuid, text) to authenticated;

-- ---------------------------------------------------------------- 2-5. offers, points, referrals
create table if not exists public.website_marketing (
  storefront_id uuid primary key references public.vendor_storefronts(id) on delete cascade,
  loyalty_enabled boolean not null default false,
  -- points for every Rs 100 of a delivered order (after discounts, without the delivery fee)
  earn_per_100 numeric(5, 2) not null default 2 check (earn_per_100 between 0.5 and 50),
  -- Rs one point is worth when spent
  point_value numeric(5, 2) not null default 1 check (point_value between 0.1 and 10),
  -- at most this % of an order can be paid with points
  max_redeem_percent integer not null default 20 check (max_redeem_percent between 5 and 50),
  min_redeem_points integer not null default 50 check (min_redeem_points between 1 and 5000),
  referral_enabled boolean not null default false,
  referral_discount numeric(8, 2) not null default 50 check (referral_discount between 1 and 1000),
  referral_min_order numeric(8, 2) not null default 0 check (referral_min_order between 0 and 100000),
  referral_reward_points integer not null default 50 check (referral_reward_points between 0 and 5000),
  updated_at timestamptz not null default now()
);
comment on table public.website_marketing is 'A vendor website''s loyalty points and referral settings.';
alter table public.website_marketing enable row level security;
revoke all on public.website_marketing from anon, authenticated;

create table if not exists public.website_flash_sales (
  id uuid primary key default gen_random_uuid(),
  storefront_id uuid not null references public.vendor_storefronts(id) on delete cascade,
  title text not null check (char_length(title) between 2 and 40),
  percent numeric(5, 2) not null check (percent between 1 and 90),
  -- empty = every item of the website
  product_ids uuid[] not null default '{}',
  starts_at timestamptz not null default now(),
  ends_at timestamptz not null,
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  constraint website_flash_sales_window check (ends_at > starts_at and ends_at <= starts_at + interval '31 days')
);
create index if not exists website_flash_sales_storefront_idx on public.website_flash_sales(storefront_id, ends_at desc);
alter table public.website_flash_sales enable row level security;
revoke all on public.website_flash_sales from anon, authenticated;

create table if not exists public.website_bundle_offers (
  id uuid primary key default gen_random_uuid(),
  storefront_id uuid not null references public.vendor_storefronts(id) on delete cascade,
  title text not null check (char_length(title) between 2 and 40),
  buy_qty integer not null check (buy_qty between 1 and 10),
  get_qty integer not null check (get_qty between 1 and 10),
  product_ids uuid[] not null default '{}',
  starts_at timestamptz not null default now(),
  ends_at timestamptz,
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  constraint website_bundle_offers_window check (ends_at is null or ends_at > starts_at)
);
create index if not exists website_bundle_offers_storefront_idx on public.website_bundle_offers(storefront_id);
alter table public.website_bundle_offers enable row level security;
revoke all on public.website_bundle_offers from anon, authenticated;

create table if not exists public.website_loyalty_ledger (
  id uuid primary key default gen_random_uuid(),
  storefront_id uuid not null references public.vendor_storefronts(id) on delete cascade,
  customer_id uuid not null,
  order_id uuid references public.orders(id) on delete set null,
  -- earn and referral add points, redeem takes them (negative), refund gives back what an undone order took
  kind text not null check (kind in ('earn', 'redeem', 'refund', 'referral', 'adjust')),
  points integer not null check (points <> 0),
  note text,
  created_at timestamptz not null default now()
);
create unique index if not exists website_loyalty_once_per_order on public.website_loyalty_ledger(order_id, kind, customer_id) where order_id is not null;
create index if not exists website_loyalty_customer_idx on public.website_loyalty_ledger(storefront_id, customer_id, created_at desc);
alter table public.website_loyalty_ledger enable row level security;
revoke all on public.website_loyalty_ledger from anon, authenticated;

create table if not exists public.website_referral_codes (
  storefront_id uuid not null references public.vendor_storefronts(id) on delete cascade,
  customer_id uuid not null,
  code text not null check (code ~ '^[A-Z0-9]{6,10}$'),
  created_at timestamptz not null default now(),
  primary key (storefront_id, customer_id),
  unique (storefront_id, code)
);
alter table public.website_referral_codes enable row level security;
revoke all on public.website_referral_codes from anon, authenticated;

create table if not exists public.website_referral_uses (
  order_id uuid primary key references public.orders(id) on delete cascade,
  storefront_id uuid not null references public.vendor_storefronts(id) on delete cascade,
  referrer_id uuid not null,
  referee_id uuid not null,
  discount numeric(8, 2) not null,
  rewarded_at timestamptz,
  created_at timestamptz not null default now()
);
create unique index if not exists website_referral_once_per_new_customer on public.website_referral_uses(storefront_id, referee_id);
alter table public.website_referral_uses enable row level security;
revoke all on public.website_referral_uses from anon, authenticated;

create or replace function public.website_marketing_of(p_storefront_id uuid)
returns public.website_marketing language sql stable security definer set search_path to '' as $$
  select coalesce((select m from public.website_marketing m where m.storefront_id = p_storefront_id),
                  row(p_storefront_id, false, 2, 1, 20, 50, false, 50, 0, 50, now())::public.website_marketing)
$$;
revoke all on function public.website_marketing_of(uuid) from public, anon, authenticated;

create or replace function public.website_points_balance(p_storefront_id uuid, p_customer uuid)
returns integer language sql stable security definer set search_path to '' as $$
  select coalesce(sum(points), 0)::integer from public.website_loyalty_ledger where storefront_id = p_storefront_id and customer_id = p_customer
$$;
revoke all on function public.website_points_balance(uuid, uuid) from public, anon, authenticated;

-- flash sales and buy-X-get-Y offers that work right now (none when the plan does not hold them)
create or replace function public.website_live_flash_sales(st public.vendor_storefronts)
returns setof public.website_flash_sales language sql stable security definer set search_path to '' as $$
  select f.* from public.website_flash_sales f
   where f.storefront_id = st.id and f.is_active and f.starts_at <= now() and f.ends_at > now() and public.website_has_feature(st, 'flash_sale')
$$;
revoke all on function public.website_live_flash_sales(public.vendor_storefronts) from public, anon, authenticated;

create or replace function public.website_live_bundles(st public.vendor_storefronts)
returns setof public.website_bundle_offers language sql stable security definer set search_path to '' as $$
  select b.* from public.website_bundle_offers b
   where b.storefront_id = st.id and b.is_active and b.starts_at <= now() and (b.ends_at is null or b.ends_at > now()) and public.website_has_feature(st, 'bundle_offers')
$$;
revoke all on function public.website_live_bundles(public.vendor_storefronts) from public, anon, authenticated;

-- the offer discount of a cart. Per line the better of the flash sale and the buy-X-get-Y offer counts, never both.
-- p_lines: [{product_id, quantity, unit_price}]
create or replace function public.website_offer_discount(st public.vendor_storefronts, p_lines jsonb)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare l jsonb; v_pid uuid; v_qty numeric; v_unit numeric; v_flash numeric; v_flash_title text; v_free numeric; v_bundle_title text; v_total numeric := 0;
        v_out jsonb := '[]'::jsonb; f record; b record;
begin
  for l in select * from jsonb_array_elements(coalesce(p_lines, '[]'::jsonb)) loop
    v_pid := (l->>'product_id')::uuid; v_qty := coalesce((l->>'quantity')::numeric, 0); v_unit := coalesce((l->>'unit_price')::numeric, 0);
    v_flash := 0; v_flash_title := null; v_free := 0; v_bundle_title := null;
    for f in select * from public.website_live_flash_sales(st) x where cardinality(x.product_ids) = 0 or v_pid = any (x.product_ids) loop
      if round(v_qty * v_unit * f.percent / 100, 2) > v_flash then v_flash := round(v_qty * v_unit * f.percent / 100, 2); v_flash_title := f.title; end if;
    end loop;
    for b in select * from public.website_live_bundles(st) x where cardinality(x.product_ids) = 0 or v_pid = any (x.product_ids) loop
      if floor(v_qty / (b.buy_qty + b.get_qty)) * b.get_qty * v_unit > v_free then v_free := floor(v_qty / (b.buy_qty + b.get_qty)) * b.get_qty * v_unit; v_bundle_title := b.title; end if;
    end loop;
    if v_free > v_flash then
      v_total := v_total + v_free;
      v_out := v_out || jsonb_build_object('product_id', v_pid, 'kind', 'bundle', 'title', v_bundle_title, 'amount', v_free);
    elsif v_flash > 0 then
      v_total := v_total + v_flash;
      v_out := v_out || jsonb_build_object('product_id', v_pid, 'kind', 'flash', 'title', v_flash_title, 'amount', v_flash);
    end if;
  end loop;
  return jsonb_build_object('discount', round(v_total, 2), 'lines', v_out);
end $$;
revoke all on function public.website_offer_discount(public.vendor_storefronts, jsonb) from public, anon, authenticated;

create or replace function public.website_norm_code(p text)
returns text language sql immutable set search_path to '' as $$ select upper(regexp_replace(coalesce(p, ''), '[^A-Za-z0-9]', '', 'g')) $$;
grant execute on function public.website_norm_code(text) to anon, authenticated, service_role;

-- every discount of one website cart, in one place (the quote and the checkout use the same answer)
create or replace function public.website_cart_money(st public.vendor_storefronts, p_lines jsonb, p_customer uuid, p_coupon text, p_use_points boolean,
                                                     p_referral text, p_this_order uuid default null)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare m public.website_marketing := public.website_marketing_of(st.id); v_sub numeric; v_offer jsonb; v_offer_d numeric; v_left numeric;
        v_cp jsonb; v_cp_d numeric := 0; v_ref_code text := public.website_norm_code(p_referral); v_referrer uuid; v_ref_d numeric := 0; v_ref_problem text;
        v_bal integer := 0; v_pts integer := 0; v_pts_d numeric := 0; v_cap numeric; v_problem text; v_first boolean;
begin
  select coalesce(sum((x->>'quantity')::numeric * (x->>'unit_price')::numeric), 0) into v_sub from jsonb_array_elements(coalesce(p_lines, '[]'::jsonb)) x;
  v_offer := public.website_offer_discount(st, p_lines);
  v_offer_d := least((v_offer->>'discount')::numeric, greatest(v_sub - 1, 0));
  v_left := v_sub - v_offer_d;
  v_first := not exists (select 1 from public.orders o where o.customer_id = p_customer and o.vendor_id = st.vendor_id and o.id is distinct from p_this_order
                            and o.status not in ('cancelled', 'rejected'));
  if v_ref_code <> '' then
    if nullif(btrim(coalesce(p_coupon, '')), '') is not null then
      v_ref_problem := 'Ek order par coupon ya referral code, dono mein se ek hi chalta hai.';
    elsif not (m.referral_enabled and public.website_has_feature(st, 'referral')) then
      v_ref_problem := 'Is website par referral code abhi nahi chalta.';
    else
      select r.customer_id into v_referrer from public.website_referral_codes r where r.storefront_id = st.id and r.code = v_ref_code;
      if v_referrer is null then v_ref_problem := 'Ye referral code sahi nahi hai.';
      elsif v_referrer = p_customer then v_ref_problem := 'Apna khud ka referral code nahi chalta.';
      elsif not v_first or exists (select 1 from public.website_referral_uses u join public.orders o on o.id = u.order_id
                                     where u.storefront_id = st.id and u.referee_id = p_customer and u.order_id is distinct from p_this_order and o.status not in ('cancelled', 'rejected'))
        then v_ref_problem := 'Referral code sirf pehle order par chalta hai.';
      elsif v_left < m.referral_min_order then v_ref_problem := format('Referral code Rs %s ya usse zyada ke order par chalta hai.', trim_scale(m.referral_min_order));
      else v_ref_d := greatest(least(m.referral_discount, v_left - 1), 0);
      end if;
    end if;
  else
    v_cp := public.website_coupon_check(st, p_coupon, p_customer, v_left, p_this_order);
    v_cp_d := coalesce((v_cp->>'discount')::numeric, 0);
  end if;
  v_left := v_left - v_cp_d - v_ref_d;
  if m.loyalty_enabled and public.website_has_feature(st, 'loyalty') and p_customer is not null then
    v_bal := public.website_points_balance(st.id, p_customer);
    if coalesce(p_use_points, false) then
      if v_bal < m.min_redeem_points then
        v_problem := format('Points kam se kam %s hone chahiye (abhi %s hain).', m.min_redeem_points, v_bal);
      else
        v_cap := greatest(floor(least(v_left * m.max_redeem_percent / 100, v_left - 1) / m.point_value), 0);
        v_pts := least(v_bal, v_cap)::integer;
        v_pts_d := round(v_pts * m.point_value, 2);
      end if;
    end if;
  end if;
  return jsonb_build_object('subtotal', v_sub, 'offer_discount', v_offer_d, 'offers', v_offer->'lines',
    'coupon', case when v_cp is not null then v_cp - 'id' end, 'coupon_id', v_cp->>'id', 'coupon_discount', v_cp_d,
    'referral', case when v_ref_code <> '' then jsonb_build_object('code', v_ref_code, 'discount', v_ref_d, 'problem', v_ref_problem) end,
    'referrer_id', v_referrer, 'referral_discount', v_ref_d,
    'points', jsonb_build_object('enabled', m.loyalty_enabled and public.website_has_feature(st, 'loyalty'), 'balance', v_bal, 'used', v_pts, 'value', v_pts_d,
                                 'point_value', m.point_value, 'min', m.min_redeem_points, 'max_percent', m.max_redeem_percent,
                                 'will_earn', case when m.loyalty_enabled and public.website_has_feature(st, 'loyalty')
                                                   then floor((v_left - v_pts_d) / 100 * m.earn_per_100)::integer else 0 end),
    'points_used', v_pts, 'points_discount', v_pts_d,
    'discount', v_offer_d + v_cp_d + v_ref_d + v_pts_d,
    'problem', coalesce(case when v_cp->>'problem' is not null then v_cp->>'problem' end, v_ref_problem, v_problem));
end $$;
revoke all on function public.website_cart_money(public.vendor_storefronts, jsonb, uuid, text, boolean, text, uuid) from public, anon, authenticated;

drop function if exists public.get_website_quote(uuid, uuid, jsonb, text, text);
create or replace function public.get_website_quote(p_storefront_id uuid, p_address_id uuid, p_items jsonb, p_fulfilment text default 'delivery', p_coupon text default null,
                                                    p_use_points boolean default false, p_referral text default null)
returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
declare st public.vendor_storefronts; v public.vendors; a public.customer_addresses; sub numeric := 0; d numeric := 0; fee numeric; charge numeric; lines jsonb;
        v_pickup boolean := coalesce(p_fulfilment, 'delivery') = 'pickup'; money jsonb; disc numeric; reason text; v_lead int; v_missing text;
begin
  if auth.uid() is null then raise exception 'Authentication required'; end if;
  select * into st from public.vendor_storefronts where id = p_storefront_id;
  if st.id is null then raise exception 'Website not found'; end if;
  select * into v from public.vendors where id = st.vendor_id;
  select coalesce(jsonb_agg(to_jsonb(l)), '[]'::jsonb), coalesce(sum(l.quantity * l.unit_price), 0), coalesce(max(l.lead_hours), 0), min(l.missing)
    into lines, sub, v_lead, v_missing from public.website_cart_lines(st, p_items, false) l;
  if p_address_id is not null and not v_pickup then
    select * into a from public.customer_addresses where id = p_address_id and user_id = auth.uid();
    if a.id is not null and v.latitude is not null and a.lat is not null then d := public.fee_distance_km(a.lng, a.lat, v.longitude, v.latitude); end if;
  end if;
  fee := case when v_pickup then 0 else public.storefront_customer_delivery_fee(st, sub) end;
  charge := case when v_pickup then 0 else public.website_order_delivery_charge(v, d) end;
  money := public.website_cart_money(st, lines, auth.uid(), p_coupon, p_use_points, p_referral);
  disc := (money->>'discount')::numeric;
  reason := public.storefront_closed_reason(st, charge);
  return jsonb_build_object('lines', lines, 'subtotal', sub, 'delivery_fee', fee, 'discount', disc, 'coupon', money->'coupon', 'total', sub - disc + fee,
                            'offer_discount', money->'offer_discount', 'offers', money->'offers', 'points', money->'points', 'referral', money->'referral',
                            'fulfilment', case when v_pickup then 'pickup' else 'delivery' end, 'distance_km', d,
                            'problem', coalesce(public.storefront_fulfilment_problem(st, p_fulfilment), public.storefront_order_problem(st, null, sub, d), v_missing,
                                                case when money->'referral'->>'problem' is not null or (money->'points'->>'used')::int = 0 and coalesce(p_use_points, false) then money->>'problem' end),
                            'lead_hours', v_lead,
                            'min_order', st.min_order_amount, 'cash', st.accept_cash, 'upi', st.accept_upi,
                            'accepting_orders', reason is null,
                            'closed_reason', reason);
end $$;
revoke all on function public.get_website_quote(uuid, uuid, jsonb, text, text, boolean, text) from public, anon;
grant execute on function public.get_website_quote(uuid, uuid, jsonb, text, text, boolean, text) to authenticated, service_role;

drop function if exists public.checkout_website_order(uuid, uuid, public.payment_method, jsonb, text, text, text, timestamptz);
create or replace function public.checkout_website_order(p_storefront_id uuid, p_address_id uuid, p_payment_method public.payment_method, p_items jsonb, p_notes text default null,
                                                         p_fulfilment text default 'delivery', p_coupon text default null, p_scheduled_for timestamptz default null,
                                                         p_use_points boolean default false, p_referral text default null)
returns public.orders language plpgsql security definer set search_path to 'public' as $$
declare
  o public.orders; st public.vendor_storefronts; v public.vendors; a public.customer_addresses; me public.profiles; l record;
  v_sub numeric := 0; v_fee numeric; v_charge numeric; v_commission numeric; v_distance numeric := 0; v_reason text; v_sig text; v_dup uuid;
  v_cod_limit numeric; v_pickup boolean := coalesce(p_fulfilment, 'delivery') = 'pickup'; v_money jsonb; v_disc numeric := 0; v_lead int := 0; v_lines jsonb := '[]'::jsonb;
begin
  if public.is_maintenance_mode() then raise exception 'Service is temporarily unavailable for maintenance. Please try again shortly.'; end if;
  if auth.uid() is null then raise exception 'Authentication required'; end if;
  if p_payment_method not in ('cash', 'upi') then raise exception 'Please choose UPI or Cash on Delivery.'; end if;
  if not public.check_rate_limit(auth.uid()::text, 'checkout', 8, 120) then
    raise exception 'Too many checkout attempts — please wait a moment and try again';
  end if;
  select * into me from public.profiles where id = auth.uid() and is_active = true;
  if me.id is null or not public.has_app_role('customer'::public.app_role) then raise exception 'Customer access required'; end if;
  select * into st from public.vendor_storefronts where id = p_storefront_id for share;
  if st.id is null then raise exception 'Website not found'; end if;
  select * into v from public.vendors where id = st.vendor_id;
  v_reason := public.storefront_fulfilment_problem(st, p_fulfilment);
  if v_reason is not null then raise exception '%', v_reason; end if;
  if not v_pickup then
    select * into a from public.customer_addresses where id = p_address_id and user_id = auth.uid();
    if a.id is null then raise exception 'Please choose a delivery address'; end if;
    if a.city_id is not null and a.city_id <> v.city_id then raise exception 'This website does not deliver to the selected address'; end if;
  end if;
  select string_agg(distinct (x->>'product_id'), ',' order by (x->>'product_id')) into v_sig from jsonb_array_elements(p_items) x;
  if v_sig is not null then
    select o2.id into v_dup from public.orders o2
     where o2.customer_id = auth.uid() and o2.vendor_id = v.id and o2.created_at > now() - interval '60 seconds'
       and o2.status not in ('cancelled', 'rejected')
       and (select string_agg(distinct oi.product_id::text, ',' order by oi.product_id::text) from public.order_items oi where oi.order_id = o2.id) = v_sig
     order by o2.created_at desc limit 1;
    if v_dup is not null then raise exception 'Yeh order abhi-abhi place ho chuka hai. Dobara order karne se pehle "My Orders" me check karein.'; end if;
  end if;
  if p_payment_method = 'cash' and not public.customer_cod_allowed(auth.uid()) then
    raise exception 'Cash on Delivery is not available on your account due to repeated cancelled orders. Please pay online with UPI.';
  end if;
  if v.latitude is not null and a.lat is not null then v_distance := public.fee_distance_km(a.lng, a.lat, v.longitude, v.latitude); end if;
  v_charge := case when v_pickup then 0 else public.website_order_delivery_charge(v, v_distance) end;
  v_reason := public.storefront_closed_reason(st, v_charge);
  if v_reason is not null then raise exception '%', v_reason; end if;
  perform public.advance_hold_begin(p_payment_method::text);
  insert into public.orders(customer_id, vendor_id, address_id, city_id, city_name_snapshot, payment_method, payment_status, subtotal, discount_amount,
                            delivery_fee, handling_fee, platform_fee, total_amount, commission_amount, vendor_amount, notes, placed_at,
                            channel, storefront_id, brand, delivery_distance_km, fulfilment)
  values (auth.uid(), v.id, a.id, v.city_id, (select name from public.cities where id = v.city_id), p_payment_method, 'pending', 0, 0,
          0, 0, 0, 0, 0, 0, p_notes, now(), 'website', st.id, 'sndmart', v_distance, case when v_pickup then 'pickup' else 'delivery' end)
  returning * into o;
  for l in select * from public.website_cart_lines(st, p_items) loop
    insert into public.order_items(order_id, product_id, variant_id, product_name, variant_label, quantity, unit_price, total_price, vendor_id, custom_note, custom_photo_path)
    values (o.id, l.product_id, l.variant_id, l.product_name, l.variant_label, l.quantity, l.unit_price, l.quantity * l.unit_price, v.id, l.custom_note, l.custom_photo_path);
    v_sub := v_sub + l.quantity * l.unit_price; v_lead := greatest(v_lead, l.lead_hours);
    v_lines := v_lines || jsonb_build_object('product_id', l.product_id, 'variant_id', l.variant_id, 'quantity', l.quantity, 'unit_price', l.unit_price);
  end loop;
  v_reason := public.website_schedule_problem(st, v_lead, p_scheduled_for);
  if v_reason is not null then raise exception '%', v_reason; end if;
  if not v_pickup then perform public.assert_delivery_allowed(v.city_id, v_distance, v_sub); end if;
  v_reason := public.storefront_order_problem(st, p_payment_method::text, v_sub, v_distance);
  if v_reason is not null then raise exception '%', v_reason; end if;
  v_fee := case when v_pickup then 0 else public.storefront_customer_delivery_fee(st, v_sub) end;
  -- one customer's points and first-order referral are taken by one checkout at a time
  perform pg_advisory_xact_lock(hashtext('website_money:' || st.id::text || ':' || auth.uid()::text));
  if nullif(btrim(coalesce(p_coupon, '')), '') is not null then
    perform 1 from public.website_coupons c where c.storefront_id = st.id and c.code = upper(regexp_replace(p_coupon, '\s', '', 'g')) for update;
  end if;
  v_money := public.website_cart_money(st, v_lines, auth.uid(), p_coupon, p_use_points, p_referral, o.id);
  if v_money->>'problem' is not null then raise exception '%', v_money->>'problem'; end if;
  if coalesce(p_use_points, false) and (v_money->>'points_used')::int = 0 then raise exception 'Is order par points use nahi ho sakte.'; end if;
  v_disc := (v_money->>'discount')::numeric;
  v_commission := round((v_sub - v_disc) * public.website_effective_commission(st, v.city_id) / 100, 2);
  if p_payment_method = 'cash' and public.website_vendor_kind(v) = 'shop' then
    v_cod_limit := least(coalesce((select cc.cod_limit from public.city_store_categories cc where cc.city_id = v.city_id and cc.category_id = public.website_category_id(v)), 1000000000),
                         coalesce(v.store_cod_limit, 1000000000));
    if v_sub - v_disc + v_fee > v_cod_limit then
      raise exception 'Cash on delivery is available only for orders up to Rs % here. Please pay with UPI.', trim_scale(v_cod_limit);
    end if;
  end if;
  perform set_config('sndmart.internal_checkout', 'true', true);
  update public.orders set subtotal = v_sub, discount_amount = v_disc, delivery_fee = v_fee, total_amount = v_sub - v_disc + v_fee, commission_amount = v_commission,
                           vendor_amount = v_sub - v_disc - v_commission + v_fee, vendor_delivery_charge = v_charge, updated_at = now(),
                           delivery_type = case when p_scheduled_for is null then delivery_type else 'scheduled' end,
                           scheduled_for = p_scheduled_for, scheduled_until = p_scheduled_for + interval '1 hour',
                           prepare_from = case when p_scheduled_for is not null then greatest(now(), p_scheduled_for - make_interval(hours => greatest(v_lead, 1))) end,
                           delivery_option_snapshot = case when p_scheduled_for is null then delivery_option_snapshot
                             else jsonb_build_object('type', 'scheduled', 'scheduled_for', p_scheduled_for, 'scheduled_until', p_scheduled_for + interval '1 hour') end
   where id = o.id returning * into o;
  if (v_money->>'coupon_discount')::numeric > 0 then
    insert into public.website_coupon_uses(order_id, coupon_id, customer_id, discount) values (o.id, (v_money->>'coupon_id')::uuid, auth.uid(), (v_money->>'coupon_discount')::numeric);
  end if;
  if (v_money->>'referral_discount')::numeric > 0 then
    insert into public.website_referral_uses(order_id, storefront_id, referrer_id, referee_id, discount)
    values (o.id, st.id, (v_money->>'referrer_id')::uuid, auth.uid(), (v_money->>'referral_discount')::numeric);
  end if;
  if (v_money->>'points_used')::int > 0 then
    insert into public.website_loyalty_ledger(storefront_id, customer_id, order_id, kind, points, note)
    values (st.id, auth.uid(), o.id, 'redeem', -(v_money->>'points_used')::int, format('Rs %s off', trim_scale((v_money->>'points_discount')::numeric)));
  end if;
  insert into public.website_order_discounts(order_id, offer_discount, coupon_discount, referral_discount, points_discount, details)
  values (o.id, (v_money->>'offer_discount')::numeric, (v_money->>'coupon_discount')::numeric, (v_money->>'referral_discount')::numeric,
          (v_money->>'points_discount')::numeric, jsonb_build_object('offers', v_money->'offers', 'points_used', (v_money->>'points_used')::int));
  delete from public.website_saved_carts where storefront_id = st.id and customer_id = auth.uid();
  o := public.apply_cod_advance(o.id);
  perform public.notify_vendor_website_order(o.id);
  return o;
end $$;
revoke all on function public.checkout_website_order(uuid, uuid, public.payment_method, jsonb, text, text, text, timestamptz, boolean, text) from public, anon;
grant execute on function public.checkout_website_order(uuid, uuid, public.payment_method, jsonb, text, text, text, timestamptz, boolean, text) to authenticated, service_role;

-- what each website order's discount is made of (for the vendor's report and the order page)
create table if not exists public.website_order_discounts (
  order_id uuid primary key references public.orders(id) on delete cascade,
  offer_discount numeric(10, 2) not null default 0,
  coupon_discount numeric(10, 2) not null default 0,
  referral_discount numeric(10, 2) not null default 0,
  points_discount numeric(10, 2) not null default 0,
  details jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
alter table public.website_order_discounts enable row level security;
revoke all on public.website_order_discounts from anon, authenticated;

-- delivered: points are earned and the referrer is rewarded. Cancelled or rejected: points that were spent come back.
create or replace function public.trg_website_loyalty()
returns trigger language plpgsql security definer set search_path to '' as $$
declare st public.vendor_storefronts; m public.website_marketing; r public.website_referral_uses; v_pts integer; v_spent integer;
begin
  if new.storefront_id is null or new.status is not distinct from old.status then return new; end if;
  select * into st from public.vendor_storefronts where id = new.storefront_id;
  if st.id is null then return new; end if;
  if new.status = 'delivered' then
    m := public.website_marketing_of(st.id);
    if m.loyalty_enabled and public.website_has_feature(st, 'loyalty') then
      v_pts := floor(greatest(new.subtotal - new.discount_amount, 0) / 100 * m.earn_per_100)::integer;
      if v_pts > 0 then
        insert into public.website_loyalty_ledger(storefront_id, customer_id, order_id, kind, points, note)
        values (st.id, new.customer_id, new.id, 'earn', v_pts, 'Order delivered') on conflict do nothing;
      end if;
    end if;
    select * into r from public.website_referral_uses where order_id = new.id and rewarded_at is null for update;
    if r.order_id is not null then
      if m.referral_reward_points > 0 then
        insert into public.website_loyalty_ledger(storefront_id, customer_id, order_id, kind, points, note)
        values (st.id, r.referrer_id, new.id, 'referral', m.referral_reward_points, 'Aapke code se naya customer aaya') on conflict do nothing;
      end if;
      update public.website_referral_uses set rewarded_at = now() where order_id = r.order_id;
    end if;
  elsif new.status in ('cancelled', 'rejected') and old.status not in ('cancelled', 'rejected') then
    select -sum(points)::integer into v_spent from public.website_loyalty_ledger where order_id = new.id and kind = 'redeem';
    if coalesce(v_spent, 0) > 0 then
      insert into public.website_loyalty_ledger(storefront_id, customer_id, order_id, kind, points, note)
      values (st.id, new.customer_id, new.id, 'refund', v_spent, 'Order cancel hua, points wapas') on conflict do nothing;
    end if;
  end if;
  return new;
end $$;
revoke all on function public.trg_website_loyalty() from public, anon, authenticated;
drop trigger if exists trg_website_loyalty on public.orders;
create trigger trg_website_loyalty after update of status on public.orders for each row when (new.channel = 'website') execute function public.trg_website_loyalty();

-- ---------------------------------------------------------------- 6. wishlist, reviews, saved carts
create table if not exists public.website_wishlist (
  customer_id uuid not null,
  storefront_id uuid not null references public.vendor_storefronts(id) on delete cascade,
  product_id uuid not null references public.products(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (customer_id, product_id)
);
create index if not exists website_wishlist_storefront_idx on public.website_wishlist(storefront_id);
alter table public.website_wishlist enable row level security;
revoke all on public.website_wishlist from anon, authenticated;

create table if not exists public.website_reviews (
  id uuid primary key default gen_random_uuid(),
  storefront_id uuid not null references public.vendor_storefronts(id) on delete cascade,
  order_id uuid not null references public.orders(id) on delete cascade,
  -- null = a review of the shop as a whole
  product_id uuid references public.products(id) on delete set null,
  customer_id uuid not null,
  rating integer not null check (rating between 1 and 5),
  comment text check (char_length(comment) <= 500),
  vendor_reply text check (char_length(vendor_reply) <= 500),
  replied_at timestamptz,
  -- only the super admin or the city admin hides a review (abuse, phone numbers ...)
  hidden boolean not null default false,
  hidden_reason text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create unique index if not exists website_reviews_one_per_item on public.website_reviews(order_id, coalesce(product_id, '00000000-0000-0000-0000-000000000000'::uuid));
create index if not exists website_reviews_storefront_idx on public.website_reviews(storefront_id, created_at desc);
create index if not exists website_reviews_product_idx on public.website_reviews(product_id) where not hidden;
alter table public.website_reviews enable row level security;
revoke all on public.website_reviews from anon, authenticated;

create table if not exists public.website_saved_carts (
  storefront_id uuid not null references public.vendor_storefronts(id) on delete cascade,
  customer_id uuid not null,
  items jsonb not null,
  item_count integer not null default 0,
  cart_value numeric(10, 2) not null default 0,
  updated_at timestamptz not null default now(),
  primary key (storefront_id, customer_id)
);
alter table public.website_saved_carts enable row level security;
revoke all on public.website_saved_carts from anon, authenticated;

-- a short public name for a review: first name only
create or replace function public.website_public_name(p_customer uuid)
returns text language sql stable security definer set search_path to '' as $$
  select coalesce(nullif(split_part(btrim(p.full_name), ' ', 1), ''), 'Customer') from public.profiles p where p.id = p_customer
$$;
revoke all on function public.website_public_name(uuid) from public, anon, authenticated;

-- ---------------------------------------------------------------- public: what the website shows
create or replace function public.get_storefront_extras(p_storefront_id uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare st public.vendor_storefronts; m public.website_marketing;
begin
  select * into st from public.vendor_storefronts where id = p_storefront_id and status in ('live', 'paused', 'draft');
  if st.id is null then return null; end if;
  m := public.website_marketing_of(st.id);
  return jsonb_build_object(
    'flash_sales', coalesce((select jsonb_agg(jsonb_build_object('id', f.id, 'title', f.title, 'percent', f.percent, 'product_ids', to_jsonb(f.product_ids), 'ends_at', f.ends_at) order by f.ends_at)
                               from public.website_live_flash_sales(st) f), '[]'::jsonb),
    'bundles', coalesce((select jsonb_agg(jsonb_build_object('id', b.id, 'title', b.title, 'buy', b.buy_qty, 'get', b.get_qty, 'product_ids', to_jsonb(b.product_ids), 'ends_at', b.ends_at))
                           from public.website_live_bundles(st) b), '[]'::jsonb),
    'ratings', coalesce((select jsonb_object_agg(x.product_id, jsonb_build_object('avg', x.avg, 'count', x.n))
                           from (select r.product_id, round(avg(r.rating), 1) as avg, count(*) as n from public.website_reviews r
                                  where r.storefront_id = st.id and not r.hidden and r.product_id is not null group by r.product_id) x), '{}'::jsonb),
    'store_rating', (select jsonb_build_object('avg', round(avg(r.rating), 1), 'count', count(*)) from public.website_reviews r where r.storefront_id = st.id and not r.hidden having count(*) > 0),
    'reviews', coalesce((select jsonb_agg(jsonb_build_object('id', r.id, 'name', public.website_public_name(r.customer_id), 'rating', r.rating, 'comment', r.comment, 'product_id', r.product_id,
                                                             'reply', r.vendor_reply, 'on', to_char(r.created_at at time zone 'Asia/Kolkata', 'YYYY-MM-DD')) order by r.created_at desc)
                           from (select * from public.website_reviews x where x.storefront_id = st.id and not x.hidden and (x.comment is not null or x.rating >= 4) order by x.created_at desc limit 20) r), '[]'::jsonb),
    'loyalty', case when m.loyalty_enabled and public.website_has_feature(st, 'loyalty') then
                 jsonb_build_object('earn_per_100', m.earn_per_100, 'point_value', m.point_value, 'max_percent', m.max_redeem_percent, 'min', m.min_redeem_points) end,
    'referral', case when m.referral_enabled and public.website_has_feature(st, 'referral') then
                  jsonb_build_object('discount', m.referral_discount, 'min_order', m.referral_min_order, 'reward_points', m.referral_reward_points) end);
end $$;
revoke all on function public.get_storefront_extras(uuid) from public;
grant execute on function public.get_storefront_extras(uuid) to anon, authenticated, service_role;

-- reviews of one product (product page)
create or replace function public.get_storefront_product_reviews(p_storefront_id uuid, p_product_id uuid)
returns jsonb language sql stable security definer set search_path to '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', r.id, 'name', public.website_public_name(r.customer_id), 'rating', r.rating, 'comment', r.comment,
                                               'reply', r.vendor_reply, 'on', to_char(r.created_at at time zone 'Asia/Kolkata', 'YYYY-MM-DD')) order by r.created_at desc), '[]'::jsonb)
    from (select * from public.website_reviews x where x.storefront_id = p_storefront_id and x.product_id = p_product_id and not x.hidden order by x.created_at desc limit 50) r
$$;
revoke all on function public.get_storefront_product_reviews(uuid, uuid) from public;
grant execute on function public.get_storefront_product_reviews(uuid, uuid) to anon, authenticated, service_role;

-- ---------------------------------------------------------------- customer
create or replace function public.website_customer_storefront(p_storefront_id uuid)
returns public.vendor_storefronts language plpgsql stable security definer set search_path to '' as $$
declare st public.vendor_storefronts;
begin
  if auth.uid() is null then raise exception 'Please sign in.'; end if;
  select * into st from public.vendor_storefronts where id = p_storefront_id and status in ('live', 'paused');
  if st.id is null then raise exception 'Website not found'; end if;
  return st;
end $$;
revoke all on function public.website_customer_storefront(uuid) from public, anon, authenticated;

-- points, the customer's own referral code, wishlist and what can be reviewed
create or replace function public.customer_website_account(p_storefront_id uuid)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare st public.vendor_storefronts := public.website_customer_storefront(p_storefront_id); m public.website_marketing := public.website_marketing_of(st.id);
        v_code text; v_try int := 0; v_ref boolean;
begin
  v_ref := m.referral_enabled and public.website_has_feature(st, 'referral');
  if v_ref then
    -- only a customer who has ordered here gets a code to share
    if exists (select 1 from public.orders o where o.customer_id = auth.uid() and o.vendor_id = st.vendor_id and o.status = 'delivered') then
      select code into v_code from public.website_referral_codes where storefront_id = st.id and customer_id = auth.uid();
      while v_code is null and v_try < 5 loop
        v_try := v_try + 1;
        begin
          insert into public.website_referral_codes(storefront_id, customer_id, code)
          values (st.id, auth.uid(), upper(left(regexp_replace(coalesce(public.website_public_name(auth.uid()), 'C'), '[^A-Za-z]', '', 'g'), 4)) || lpad((floor(random() * 10000))::int::text, 4, '0'))
          returning code into v_code;
        exception when unique_violation or check_violation then
          begin
            insert into public.website_referral_codes(storefront_id, customer_id, code)
            values (st.id, auth.uid(), upper(substr(md5(random()::text), 1, 8))) returning code into v_code;
          exception when unique_violation then v_code := null; end;
        end;
      end loop;
    end if;
  end if;
  return jsonb_build_object(
    'points', case when m.loyalty_enabled and public.website_has_feature(st, 'loyalty') then jsonb_build_object(
        'balance', public.website_points_balance(st.id, auth.uid()), 'point_value', m.point_value, 'min', m.min_redeem_points, 'earn_per_100', m.earn_per_100,
        'history', coalesce((select jsonb_agg(jsonb_build_object('kind', l.kind, 'points', l.points, 'note', l.note, 'on', to_char(l.created_at at time zone 'Asia/Kolkata', 'YYYY-MM-DD')) order by l.created_at desc)
                               from (select * from public.website_loyalty_ledger x where x.storefront_id = st.id and x.customer_id = auth.uid() order by x.created_at desc limit 20) l), '[]'::jsonb)) end,
    'referral', case when v_ref then jsonb_build_object('code', v_code, 'discount', m.referral_discount, 'reward_points', m.referral_reward_points,
        'joined', (select count(*) from public.website_referral_uses u where u.storefront_id = st.id and u.referrer_id = auth.uid() and u.rewarded_at is not null)) end,
    'wishlist', coalesce((select jsonb_agg(w.product_id order by w.created_at desc) from public.website_wishlist w where w.storefront_id = st.id and w.customer_id = auth.uid()), '[]'::jsonb),
    'to_review', coalesce((select jsonb_agg(jsonb_build_object('order_id', o.id, 'on', to_char(o.created_at at time zone 'Asia/Kolkata', 'YYYY-MM-DD'),
                                   'items', (select jsonb_agg(distinct jsonb_build_object('product_id', oi.product_id, 'name', oi.product_name)) from public.order_items oi where oi.order_id = o.id and oi.product_id is not null),
                                   'reviewed', (select coalesce(jsonb_agg(coalesce(r.product_id::text, 'shop')), '[]'::jsonb) from public.website_reviews r where r.order_id = o.id)) order by o.created_at desc)
                             from (select * from public.orders x where x.customer_id = auth.uid() and x.storefront_id = st.id and x.status = 'delivered'
                                      and x.created_at > now() - interval '30 days' order by x.created_at desc limit 10) o), '[]'::jsonb));
end $$;
revoke all on function public.customer_website_account(uuid) from public, anon;
grant execute on function public.customer_website_account(uuid) to authenticated;

create or replace function public.customer_toggle_wishlist(p_storefront_id uuid, p_product_id uuid)
returns boolean language plpgsql security definer set search_path to '' as $$
declare st public.vendor_storefronts := public.website_customer_storefront(p_storefront_id);
begin
  if not exists (select 1 from public.products p where p.id = p_product_id and p.vendor_id = st.vendor_id) then raise exception 'Item not found'; end if;
  delete from public.website_wishlist where customer_id = auth.uid() and product_id = p_product_id;
  if found then return false; end if;
  if (select count(*) from public.website_wishlist where customer_id = auth.uid() and storefront_id = st.id) >= 200 then raise exception 'Wishlist bhar gayi hai.'; end if;
  insert into public.website_wishlist(customer_id, storefront_id, product_id) values (auth.uid(), st.id, p_product_id);
  return true;
end $$;
revoke all on function public.customer_toggle_wishlist(uuid, uuid) from public, anon;
grant execute on function public.customer_toggle_wishlist(uuid, uuid) to authenticated;

-- one review per item (or for the shop) of a delivered order, in the 30 days after it; it can be changed
create or replace function public.customer_save_review(p_order_id uuid, p_product_id uuid, p_rating integer, p_comment text default null)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare o public.orders; v_comment text := nullif(btrim(coalesce(p_comment, '')), ''); r public.website_reviews;
begin
  if auth.uid() is null then raise exception 'Please sign in.'; end if;
  select * into o from public.orders where id = p_order_id and customer_id = auth.uid();
  if o.id is null or o.storefront_id is null then raise exception 'Order not found'; end if;
  if o.status <> 'delivered' then raise exception 'Order deliver hone ke baad review de sakte hain.'; end if;
  if o.created_at < now() - interval '30 days' then raise exception 'Review order ke 30 din tak de sakte hain.'; end if;
  if p_product_id is not null and not exists (select 1 from public.order_items oi where oi.order_id = o.id and oi.product_id = p_product_id) then
    raise exception 'Ye item is order mein nahi tha.';
  end if;
  if p_rating is null or p_rating not between 1 and 5 then raise exception 'Rating 1 se 5 star.'; end if;
  if char_length(coalesce(v_comment, '')) > 500 then raise exception 'Review 500 akshar tak.'; end if;
  if not public.check_rate_limit(auth.uid()::text, 'website_review', 20, 3600) then raise exception 'Thodi der baad koshish karein.'; end if;
  insert into public.website_reviews(storefront_id, order_id, product_id, customer_id, rating, comment)
  values (o.storefront_id, o.id, p_product_id, auth.uid(), p_rating, v_comment)
  on conflict (order_id, coalesce(product_id, '00000000-0000-0000-0000-000000000000'::uuid)) do update set rating = excluded.rating, comment = excluded.comment, updated_at = now()
  returning * into r;
  return jsonb_build_object('id', r.id, 'rating', r.rating, 'comment', r.comment);
end $$;
revoke all on function public.customer_save_review(uuid, uuid, integer, text) from public, anon;
grant execute on function public.customer_save_review(uuid, uuid, integer, text) to authenticated;

-- the website keeps a copy of a signed-in customer's cart, so the shop can see what was left behind
create or replace function public.customer_save_website_cart(p_storefront_id uuid, p_items jsonb)
returns void language plpgsql security definer set search_path to '' as $$
declare st public.vendor_storefronts := public.website_customer_storefront(p_storefront_id); v_n integer; v_value numeric;
begin
  if jsonb_typeof(p_items) is distinct from 'array' or jsonb_array_length(p_items) = 0 then
    delete from public.website_saved_carts where storefront_id = st.id and customer_id = auth.uid(); return;
  end if;
  if jsonb_array_length(p_items) > 60 or pg_column_size(p_items) > 20000 then raise exception 'Cart is too big'; end if;
  if not public.check_rate_limit(auth.uid()::text, 'website_cart_save', 60, 600) then return; end if;
  -- only real items of this shop, with the website price of today
  select count(*), coalesce(sum(q.qty * coalesce(public.website_unit_price(st, p, null::public.product_variants), p.price)), 0) into v_n, v_value
    from (select (x->>'product_id')::uuid as pid, least(greatest(coalesce((x->>'quantity')::numeric, 1), 1), 50) as qty from jsonb_array_elements(p_items) x
           where (x->>'product_id') ~ '^[0-9a-f-]{36}$') q
    join public.products p on p.id = q.pid and p.vendor_id = st.vendor_id;
  if v_n = 0 then return; end if;
  insert into public.website_saved_carts(storefront_id, customer_id, items, item_count, cart_value, updated_at)
  values (st.id, auth.uid(), (select jsonb_agg(jsonb_build_object('product_id', x->>'product_id', 'variant_id', x->>'variant_id', 'quantity', x->'quantity'))
                                from jsonb_array_elements(p_items) x where (x->>'product_id') ~ '^[0-9a-f-]{36}$'), v_n, v_value, now())
  on conflict (storefront_id, customer_id) do update set items = excluded.items, item_count = excluded.item_count, cart_value = excluded.cart_value, updated_at = now();
exception when invalid_text_representation then raise exception 'Invalid cart';
end $$;
revoke all on function public.customer_save_website_cart(uuid, jsonb) from public, anon;
grant execute on function public.customer_save_website_cart(uuid, jsonb) to authenticated;

create or replace function public.customer_get_website_cart(p_storefront_id uuid)
returns jsonb language sql stable security definer set search_path to '' as $$
  select c.items from public.website_saved_carts c where c.storefront_id = p_storefront_id and c.customer_id = auth.uid()
$$;
revoke all on function public.customer_get_website_cart(uuid) from public, anon;
grant execute on function public.customer_get_website_cart(uuid) to authenticated;

-- ---------------------------------------------------------------- vendor
create or replace function public.vendor_get_marketing()
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare vid uuid := public.current_vendor_id(); st public.vendor_storefronts; m public.website_marketing;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  select * into st from public.vendor_storefronts where vendor_id = vid;
  if st.id is null then raise exception 'Pehle website banayein.'; end if;
  m := public.website_marketing_of(st.id);
  return jsonb_build_object(
    'tier', public.website_tier(st),
    'allowed', jsonb_build_object('flash_sale', public.website_has_feature(st, 'flash_sale'), 'bundle_offers', public.website_has_feature(st, 'bundle_offers'),
                                  'loyalty', public.website_has_feature(st, 'loyalty'), 'referral', public.website_has_feature(st, 'referral'),
                                  'saved_carts', public.website_has_feature(st, 'saved_carts'), 'marketing_analytics', public.website_has_feature(st, 'marketing_analytics')),
    'needs_plan', coalesce(public.website_feature_tier_name('flash_sale'), 'Growth'),
    'settings', to_jsonb(m) - 'storefront_id' - 'updated_at',
    'flash_sales', coalesce((select jsonb_agg(jsonb_build_object('id', f.id, 'title', f.title, 'percent', f.percent, 'product_ids', to_jsonb(f.product_ids),
                                'starts_at', f.starts_at, 'ends_at', f.ends_at, 'is_active', f.is_active, 'live', f.is_active and f.starts_at <= now() and f.ends_at > now(), 'ended', f.ends_at <= now()) order by f.ends_at desc)
                               from (select * from public.website_flash_sales x where x.storefront_id = st.id order by x.ends_at desc limit 30) f), '[]'::jsonb),
    'bundles', coalesce((select jsonb_agg(jsonb_build_object('id', b.id, 'title', b.title, 'buy', b.buy_qty, 'get', b.get_qty, 'product_ids', to_jsonb(b.product_ids),
                            'ends_at', b.ends_at, 'is_active', b.is_active, 'ended', b.ends_at is not null and b.ends_at <= now()) order by b.created_at desc)
                           from public.website_bundle_offers b where b.storefront_id = st.id), '[]'::jsonb),
    'products', coalesce((select jsonb_agg(jsonb_build_object('id', p.id, 'name', p.name) order by p.name) from public.products p where p.vendor_id = vid and p.is_active), '[]'::jsonb),
    'stats', jsonb_build_object(
      'points_out', (select coalesce(sum(points), 0) from public.website_loyalty_ledger where storefront_id = st.id),
      'members', (select count(distinct customer_id) from public.website_loyalty_ledger where storefront_id = st.id),
      'referred', (select count(*) from public.website_referral_uses u where u.storefront_id = st.id and u.rewarded_at is not null),
      'discounts_30d', (select jsonb_build_object('offers', coalesce(sum(d.offer_discount), 0), 'coupons', coalesce(sum(d.coupon_discount), 0),
                                                  'referral', coalesce(sum(d.referral_discount), 0), 'points', coalesce(sum(d.points_discount), 0), 'orders', count(*))
                          from public.website_order_discounts d join public.orders o on o.id = d.order_id
                         where o.storefront_id = st.id and o.status = 'delivered' and o.created_at > now() - interval '30 days'
                           and d.offer_discount + d.coupon_discount + d.referral_discount + d.points_discount > 0)));
end $$;
revoke all on function public.vendor_get_marketing() from public, anon, authenticated;
grant execute on function public.vendor_get_marketing() to authenticated;

create or replace function public.vendor_save_marketing_settings(p jsonb)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare st public.vendor_storefronts := public.vendor_my_storefront_for_update(); m public.website_marketing := public.website_marketing_of(st.id);
begin
  if coalesce((p->>'loyalty_enabled')::boolean, false) and not m.loyalty_enabled then perform public.website_need_feature(st, 'loyalty'); end if;
  if coalesce((p->>'referral_enabled')::boolean, false) and not m.referral_enabled then perform public.website_need_feature(st, 'referral'); end if;
  insert into public.website_marketing(storefront_id) values (st.id) on conflict do nothing;
  update public.website_marketing set
    loyalty_enabled = coalesce((p->>'loyalty_enabled')::boolean, loyalty_enabled), earn_per_100 = coalesce((p->>'earn_per_100')::numeric, earn_per_100),
    point_value = coalesce((p->>'point_value')::numeric, point_value), max_redeem_percent = coalesce((p->>'max_redeem_percent')::integer, max_redeem_percent),
    min_redeem_points = coalesce((p->>'min_redeem_points')::integer, min_redeem_points),
    referral_enabled = coalesce((p->>'referral_enabled')::boolean, referral_enabled), referral_discount = coalesce((p->>'referral_discount')::numeric, referral_discount),
    referral_min_order = coalesce((p->>'referral_min_order')::numeric, referral_min_order), referral_reward_points = coalesce((p->>'referral_reward_points')::integer, referral_reward_points),
    updated_at = now()
   where storefront_id = st.id;
  return public.vendor_get_marketing();
exception
  when check_violation then raise exception 'Check karein: Rs 100 par 0.5 se 50 points, 1 point Rs 0.1 se Rs 10, order ka 5 se 50%% points se, referral chhoot Rs 1 se Rs 1000.';
  when invalid_text_representation or numeric_value_out_of_range then raise exception 'Number sahi daalein.';
end $$;
revoke all on function public.vendor_save_marketing_settings(jsonb) from public, anon, authenticated;
grant execute on function public.vendor_save_marketing_settings(jsonb) to authenticated;

-- only items of this vendor
create or replace function public.website_own_products(p_vendor uuid, p_ids jsonb)
returns uuid[] language plpgsql stable security definer set search_path to '' as $$
declare v_ids uuid[];
begin
  if p_ids is null or jsonb_typeof(p_ids) <> 'array' then return '{}'; end if;
  select coalesce(array_agg(distinct p.id), '{}') into v_ids from jsonb_array_elements_text(p_ids) x join public.products p on p.id = x::uuid and p.vendor_id = p_vendor;
  if cardinality(v_ids) <> (select count(distinct x) from jsonb_array_elements_text(p_ids) x) then raise exception 'Kuch items aapke nahi hain.'; end if;
  return v_ids;
exception when invalid_text_representation then raise exception 'Items sahi chunein.';
end $$;
revoke all on function public.website_own_products(uuid, jsonb) from public, anon, authenticated;

create or replace function public.vendor_save_flash_sale(p jsonb)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare st public.vendor_storefronts := public.vendor_my_storefront_for_update(); f public.website_flash_sales; v_start timestamptz; v_end timestamptz;
begin
  if nullif(p->>'id', '') is not null then
    select * into f from public.website_flash_sales where id = (p->>'id')::uuid and storefront_id = st.id;
    if f.id is null then raise exception 'Sale nahi mili.'; end if;
    if coalesce((p->>'is_active')::boolean, false) and not f.is_active then perform public.website_need_feature(st, 'flash_sale'); end if;
    update public.website_flash_sales set
      title = coalesce(nullif(btrim(p->>'title'), ''), title), percent = coalesce((p->>'percent')::numeric, percent),
      product_ids = case when p ? 'product_ids' then public.website_own_products(st.vendor_id, p->'product_ids') else product_ids end,
      is_active = coalesce((p->>'is_active')::boolean, is_active)
     where id = f.id;
  else
    perform public.website_need_feature(st, 'flash_sale');
    if (select count(*) from public.website_flash_sales where storefront_id = st.id and ends_at > now()) >= 10 then raise exception '10 sale tak ek saath chala sakte hain.'; end if;
    v_start := coalesce(nullif(p->>'starts_at', '')::timestamptz, now());
    v_end := coalesce(nullif(p->>'ends_at', '')::timestamptz, v_start + make_interval(hours => coalesce(nullif(p->>'hours', '')::integer, 24)));
    if v_end <= now() then raise exception 'Sale ka khatam hone ka samay aage ka ho.'; end if;
    insert into public.website_flash_sales(storefront_id, title, percent, product_ids, starts_at, ends_at)
    values (st.id, coalesce(nullif(btrim(p->>'title'), ''), 'Flash sale'), (p->>'percent')::numeric, public.website_own_products(st.vendor_id, p->'product_ids'), v_start, v_end);
  end if;
  return public.vendor_get_marketing();
exception
  when check_violation or not_null_violation then raise exception 'Check karein: naam 2 se 40 akshar, chhoot 1 se 90%%, sale 31 din tak.';
  when invalid_text_representation or invalid_datetime_format or numeric_value_out_of_range then raise exception 'Number ya samay sahi daalein.';
end $$;
revoke all on function public.vendor_save_flash_sale(jsonb) from public, anon, authenticated;
grant execute on function public.vendor_save_flash_sale(jsonb) to authenticated;

create or replace function public.vendor_save_bundle_offer(p jsonb)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare st public.vendor_storefronts := public.vendor_my_storefront_for_update(); b public.website_bundle_offers; v_end timestamptz;
begin
  if nullif(p->>'ends_on', '') is not null then v_end := ((p->>'ends_on')::date + 1)::timestamp at time zone 'Asia/Kolkata'; end if;
  if nullif(p->>'id', '') is not null then
    select * into b from public.website_bundle_offers where id = (p->>'id')::uuid and storefront_id = st.id;
    if b.id is null then raise exception 'Offer nahi mila.'; end if;
    if coalesce((p->>'is_active')::boolean, false) and not b.is_active then perform public.website_need_feature(st, 'bundle_offers'); end if;
    update public.website_bundle_offers set
      title = coalesce(nullif(btrim(p->>'title'), ''), title), buy_qty = coalesce((p->>'buy')::integer, buy_qty), get_qty = coalesce((p->>'get')::integer, get_qty),
      product_ids = case when p ? 'product_ids' then public.website_own_products(st.vendor_id, p->'product_ids') else product_ids end,
      ends_at = case when p ? 'ends_on' then v_end else ends_at end, is_active = coalesce((p->>'is_active')::boolean, is_active)
     where id = b.id;
  else
    perform public.website_need_feature(st, 'bundle_offers');
    if (select count(*) from public.website_bundle_offers where storefront_id = st.id) >= 20 then raise exception '20 offer tak bana sakte hain. Purane hatayein.'; end if;
    insert into public.website_bundle_offers(storefront_id, title, buy_qty, get_qty, product_ids, ends_at)
    values (st.id, coalesce(nullif(btrim(p->>'title'), ''), format('Buy %s get %s free', p->>'buy', p->>'get')), (p->>'buy')::integer, (p->>'get')::integer,
            public.website_own_products(st.vendor_id, p->'product_ids'), v_end);
  end if;
  return public.vendor_get_marketing();
exception
  when check_violation or not_null_violation then raise exception 'Check karein: naam 2 se 40 akshar, kharidein 1 se 10, free 1 se 10.';
  when invalid_text_representation or invalid_datetime_format or numeric_value_out_of_range then raise exception 'Number ya tareekh sahi daalein.';
end $$;
revoke all on function public.vendor_save_bundle_offer(jsonb) from public, anon, authenticated;
grant execute on function public.vendor_save_bundle_offer(jsonb) to authenticated;

create or replace function public.vendor_delete_offer(p_kind text, p_id uuid)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare st public.vendor_storefronts := public.vendor_my_storefront_for_update();
begin
  if p_kind = 'flash' then delete from public.website_flash_sales where id = p_id and storefront_id = st.id;
  elsif p_kind = 'bundle' then delete from public.website_bundle_offers where id = p_id and storefront_id = st.id;
  else raise exception 'Invalid offer'; end if;
  return public.vendor_get_marketing();
end $$;
revoke all on function public.vendor_delete_offer(text, uuid) from public, anon, authenticated;
grant execute on function public.vendor_delete_offer(text, uuid) to authenticated;

create or replace function public.vendor_list_website_reviews()
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare vid uuid := public.current_vendor_id(); st public.vendor_storefronts;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  select * into st from public.vendor_storefronts where vendor_id = vid;
  if st.id is null then return jsonb_build_object('reviews', '[]'::jsonb); end if;
  return jsonb_build_object(
    'summary', (select jsonb_build_object('avg', round(avg(r.rating), 1), 'count', count(*), 'stars', jsonb_build_array(
                   count(*) filter (where rating = 5), count(*) filter (where rating = 4), count(*) filter (where rating = 3), count(*) filter (where rating = 2), count(*) filter (where rating = 1)))
                 from public.website_reviews r where r.storefront_id = st.id and not r.hidden),
    'reviews', coalesce((select jsonb_agg(jsonb_build_object('id', r.id, 'name', public.website_public_name(r.customer_id), 'rating', r.rating, 'comment', r.comment,
                            'product', (select p.name from public.products p where p.id = r.product_id), 'reply', r.vendor_reply, 'hidden', r.hidden,
                            'order_no', (select o.order_number from public.orders o where o.id = r.order_id),
                            'on', to_char(r.created_at at time zone 'Asia/Kolkata', 'YYYY-MM-DD')) order by r.created_at desc)
                           from (select * from public.website_reviews x where x.storefront_id = st.id order by x.created_at desc limit 200) r), '[]'::jsonb));
end $$;
revoke all on function public.vendor_list_website_reviews() from public, anon, authenticated;
grant execute on function public.vendor_list_website_reviews() to authenticated;

create or replace function public.vendor_reply_website_review(p_id uuid, p_reply text)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare st public.vendor_storefronts := public.vendor_my_storefront_for_update(); v_reply text := nullif(btrim(coalesce(p_reply, '')), '');
begin
  if char_length(coalesce(v_reply, '')) > 500 then raise exception 'Jawab 500 akshar tak.'; end if;
  update public.website_reviews set vendor_reply = v_reply, replied_at = case when v_reply is null then null else now() end where id = p_id and storefront_id = st.id;
  if not found then raise exception 'Review nahi mila.'; end if;
  return public.vendor_list_website_reviews();
end $$;
revoke all on function public.vendor_reply_website_review(uuid, text) from public, anon, authenticated;
grant execute on function public.vendor_reply_website_review(uuid, text) to authenticated;

-- carts that customers left in the last 14 days without ordering: what was in them, never the customer's number
create or replace function public.vendor_list_saved_carts()
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare vid uuid := public.current_vendor_id(); st public.vendor_storefronts;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  select * into st from public.vendor_storefronts where vendor_id = vid;
  if st.id is null then return '{}'::jsonb; end if;
  perform public.website_need_feature(st, 'saved_carts');
  return jsonb_build_object(
    'count', (select count(*) from public.website_saved_carts c where c.storefront_id = st.id and c.updated_at between now() - interval '14 days' and now() - interval '1 hour'),
    'value', (select coalesce(sum(c.cart_value), 0) from public.website_saved_carts c where c.storefront_id = st.id and c.updated_at between now() - interval '14 days' and now() - interval '1 hour'),
    'top_items', coalesce((select jsonb_agg(jsonb_build_object('name', x.name, 'carts', x.n) order by x.n desc) from (
        select p.name, count(*) as n from public.website_saved_carts c cross join lateral jsonb_array_elements(c.items) i
          join public.products p on p.id = (i->>'product_id')::uuid
         where c.storefront_id = st.id and c.updated_at between now() - interval '14 days' and now() - interval '1 hour'
         group by p.name order by count(*) desc limit 10) x), '[]'::jsonb),
    'carts', coalesce((select jsonb_agg(jsonb_build_object('name', public.website_public_name(c.customer_id), 'items', c.item_count, 'value', c.cart_value,
                         'on', to_char(c.updated_at at time zone 'Asia/Kolkata', 'YYYY-MM-DD HH24:MI')) order by c.updated_at desc)
                       from (select * from public.website_saved_carts x where x.storefront_id = st.id and x.updated_at between now() - interval '14 days' and now() - interval '1 hour'
                              order by x.updated_at desc limit 50) c), '[]'::jsonb));
end $$;
revoke all on function public.vendor_list_saved_carts() from public, anon, authenticated;
grant execute on function public.vendor_list_saved_carts() to authenticated;

-- super admin or the city admin hides a review that breaks the rules
create or replace function public.admin_hide_website_review(p_id uuid, p_hidden boolean, p_reason text default null)
returns void language plpgsql security definer set search_path to '' as $$
declare v_city uuid;
begin
  select v.city_id into v_city from public.website_reviews r join public.vendor_storefronts s on s.id = r.storefront_id join public.vendors v on v.id = s.vendor_id where r.id = p_id;
  if not (public.is_super_admin() or (v_city is not null and public.is_city_admin_for(v_city))) then raise exception 'Not allowed'; end if;
  update public.website_reviews set hidden = p_hidden, hidden_reason = case when p_hidden then nullif(btrim(coalesce(p_reason, '')), '') end where id = p_id;
end $$;
revoke all on function public.admin_hide_website_review(uuid, boolean, text) from public, anon, authenticated;
grant execute on function public.admin_hide_website_review(uuid, boolean, text) to authenticated;

-- carts left more than 30 days ago are not kept
create or replace function public.website_saved_carts_sweep()
returns integer language sql security definer set search_path to '' as $$
  with d as (delete from public.website_saved_carts where updated_at < now() - interval '30 days' returning 1) select count(*)::integer from d
$$;
revoke all on function public.website_saved_carts_sweep() from public, anon, authenticated;

commit;
