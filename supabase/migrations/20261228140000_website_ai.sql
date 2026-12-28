-- Vendor websites, phase E: AI text writer and AI designer with monthly free uses and bought credits; more looks
begin;

-- how many AI uses a website gets each month, and the price of one extra use (Rs)
alter table public.website_channel_settings add column if not exists ai_free_uses integer not null default 5 check (ai_free_uses between 0 and 1000);
alter table public.website_channel_settings add column if not exists ai_plan_uses integer not null default 100 check (ai_plan_uses between 0 and 5000);
alter table public.website_channel_settings add column if not exists ai_credit_price numeric not null default 2 check (ai_credit_price between 0 and 100);

alter table public.vendor_storefronts add column if not exists ai_credits integer not null default 0 check (ai_credits >= 0);
-- the template customers see; template_id is the one of the draft
alter table public.vendor_storefronts add column if not exists published_template_id uuid references public.website_templates(id) on delete set null;
update public.vendor_storefronts set published_template_id = template_id where published_design is not null and published_template_id is null;

create table if not exists public.website_ai_uses (
  id uuid primary key default gen_random_uuid(),
  storefront_id uuid not null references public.vendor_storefronts(id) on delete cascade,
  kind text not null check (kind in ('write', 'design')),
  source text not null check (source in ('month', 'credits')),
  -- open: the AI is working; returned: it could not answer, the use was given back
  status text not null default 'open' check (status in ('open', 'done', 'returned')),
  created_at timestamptz not null default now()
);
create index if not exists website_ai_uses_storefront_idx on public.website_ai_uses(storefront_id, created_at desc);
alter table public.website_ai_uses enable row level security;
revoke all on public.website_ai_uses from anon, authenticated;

insert into public.api_guard_config(endpoint, enabled, per_subject_cooldown_seconds, per_subject_hourly, per_subject_daily, global_hourly, global_daily, est_cost_paise, blocked_message, note)
values ('website_ai', true, 3, 40, 150, 600, 4000, 20, 'Abhi bahut saare log AI use kar rahe hain. Thodi der baad dobara koshish karein.', 'AI writer and designer of vendor websites (Gemini). Subject = user id.')
on conflict (endpoint) do nothing;

CREATE OR REPLACE FUNCTION public.website_settings(p_city_id uuid)
 RETURNS website_channel_settings
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare s public.website_channel_settings;
begin
  select * into s from public.website_channel_settings where city_id = p_city_id;
  if s.city_id is null then
    s.city_id := p_city_id; s.base_km := 5; s.base_charge := 50; s.per_km_after := 10;
    s.wallet_floor := -300; s.wallet_alert_at := -200; s.commission_percent := 5;
    s.subscription_plan_enabled := false; s.subscription_price := 999;
    s.ai_free_uses := 5; s.ai_plan_uses := 100; s.ai_credit_price := 2;
  end if;
  return s;
end $function$;

CREATE OR REPLACE FUNCTION public.admin_save_website_settings(p_city_id uuid, p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare cur public.website_channel_settings; nxt public.website_channel_settings;
begin
  if p_city_id is null or not (public.is_super_admin() or public.is_city_admin_for(p_city_id)) then raise exception 'Not allowed'; end if;
  cur := public.website_settings(p_city_id);
  nxt := cur;
  nxt.base_km := coalesce((p->>'base_km')::numeric, cur.base_km);
  nxt.base_charge := coalesce((p->>'base_charge')::numeric, cur.base_charge);
  nxt.per_km_after := coalesce((p->>'per_km_after')::numeric, cur.per_km_after);
  nxt.wallet_floor := coalesce((p->>'wallet_floor')::numeric, cur.wallet_floor);
  nxt.wallet_alert_at := coalesce((p->>'wallet_alert_at')::numeric, cur.wallet_alert_at);
  nxt.commission_percent := coalesce((p->>'commission_percent')::numeric, cur.commission_percent);
  nxt.subscription_plan_enabled := coalesce((p->>'subscription_plan_enabled')::boolean, cur.subscription_plan_enabled);
  nxt.subscription_price := coalesce((p->>'subscription_price')::numeric, cur.subscription_price);
  nxt.ai_free_uses := coalesce((p->>'ai_free_uses')::integer, cur.ai_free_uses);
  nxt.ai_plan_uses := coalesce((p->>'ai_plan_uses')::integer, cur.ai_plan_uses);
  nxt.ai_credit_price := coalesce((p->>'ai_credit_price')::numeric, cur.ai_credit_price);
  if nxt.base_km < 0 or nxt.base_km > 50 then raise exception 'Base km 0 se 50 ke beech rakhein'; end if;
  if nxt.base_charge < 0 or nxt.base_charge > 1000 then raise exception 'Base charge 0 se 1000 ke beech rakhein'; end if;
  if nxt.per_km_after < 0 or nxt.per_km_after > 200 then raise exception 'Per km charge 0 se 200 ke beech rakhein'; end if;
  if nxt.commission_percent < 0 or nxt.commission_percent > 50 then raise exception 'Commission 0 se 50 pratishat ke beech rakhein'; end if;
  if nxt.wallet_floor > 0 or nxt.wallet_floor < -100000 then raise exception 'Wallet ki neeche ki limit 0 ya minus mein rakhein'; end if;
  if nxt.wallet_alert_at > 0 or nxt.wallet_alert_at < nxt.wallet_floor then raise exception 'Alert wallet limit aur 0 ke beech rakhein'; end if;
  if nxt.subscription_price < 0 or nxt.subscription_price > 100000 then raise exception 'Monthly plan ki keemat 0 se 100000 ke beech rakhein'; end if;
  if nxt.ai_free_uses not between 0 and 1000 or nxt.ai_plan_uses not between 0 and 5000 then raise exception 'AI uses 0 se 5000 ke beech rakhein'; end if;
  if nxt.ai_credit_price not between 0 and 100 then raise exception 'AI credit ki keemat 0 se 100 ke beech rakhein'; end if;
  insert into public.website_channel_settings as w(city_id, base_km, base_charge, per_km_after, wallet_floor, wallet_alert_at,
                                                   commission_percent, subscription_plan_enabled, subscription_price, ai_free_uses, ai_plan_uses, ai_credit_price, updated_at, updated_by)
  values (p_city_id, nxt.base_km, nxt.base_charge, nxt.per_km_after, nxt.wallet_floor, nxt.wallet_alert_at,
          nxt.commission_percent, nxt.subscription_plan_enabled, nxt.subscription_price, nxt.ai_free_uses, nxt.ai_plan_uses, nxt.ai_credit_price, now(), auth.uid())
  on conflict (city_id) do update set base_km = excluded.base_km, base_charge = excluded.base_charge, per_km_after = excluded.per_km_after,
     wallet_floor = excluded.wallet_floor, wallet_alert_at = excluded.wallet_alert_at, commission_percent = excluded.commission_percent,
     subscription_plan_enabled = excluded.subscription_plan_enabled, subscription_price = excluded.subscription_price,
     ai_free_uses = excluded.ai_free_uses, ai_plan_uses = excluded.ai_plan_uses, ai_credit_price = excluded.ai_credit_price,
     updated_at = now(), updated_by = auth.uid();
  return to_jsonb(public.website_settings(p_city_id));
end $function$;

-- what is left this month (calendar month in India), and the bought credits
create or replace function public.website_ai_left(st public.vendor_storefronts)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare s public.website_channel_settings; v_limit integer; v_used integer;
begin
  s := public.website_settings((select v.city_id from public.vendors v where v.id = st.vendor_id));
  v_limit := case when public.website_plan_active(st) then s.ai_plan_uses else s.ai_free_uses end;
  select count(*) into v_used from public.website_ai_uses u where u.storefront_id = st.id and u.source = 'month' and u.status <> 'returned'
     and u.created_at >= date_trunc('month', now() at time zone 'Asia/Kolkata') at time zone 'Asia/Kolkata';
  return jsonb_build_object('month_limit', v_limit, 'month_left', greatest(v_limit - v_used, 0), 'credits', st.ai_credits,
                            'left', greatest(v_limit - v_used, 0) + st.ai_credits, 'credit_price', s.ai_credit_price,
                            'packs', case when s.ai_credit_price > 0 then jsonb_build_array(25, 50, 100, 250) else '[]'::jsonb end);
end $$;
revoke all on function public.website_ai_left(vendor_storefronts) from public, anon, authenticated;

-- only the website-ai edge function: takes one use before the AI is asked (the month's uses first, then credits)
create or replace function public.website_ai_take(p_user_id uuid, p_kind text)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare st public.vendor_storefronts; v_back integer; v_left jsonb; v_source text; v_id uuid;
begin
  if p_kind not in ('write', 'design') then raise exception 'INVALID_REQUEST'; end if;
  st := public.website_payment_storefront(p_user_id);
  perform 1 from public.vendor_storefronts where id = st.id for update;
  -- a use whose answer never came (the function was stopped) goes back
  with lost as (update public.website_ai_uses set status = 'returned' where storefront_id = st.id and status = 'open' and created_at < now() - interval '10 minutes' returning source)
  select count(*) filter (where source = 'credits') into v_back from lost;
  update public.vendor_storefronts set ai_credits = ai_credits + v_back where id = st.id returning * into st;
  v_left := public.website_ai_left(st);
  v_source := case when (v_left->>'month_left')::integer > 0 then 'month' when st.ai_credits > 0 then 'credits' end;
  if v_source is null then return v_left || jsonb_build_object('ok', false); end if;
  if v_source = 'credits' then update public.vendor_storefronts set ai_credits = ai_credits - 1 where id = st.id; end if;
  insert into public.website_ai_uses(storefront_id, kind, source) values (st.id, p_kind, v_source) returning id into v_id;
  select * into st from public.vendor_storefronts where id = st.id;
  return public.website_ai_left(st) || jsonb_build_object('ok', true, 'use_id', v_id, 'from', v_source);
end $$;
revoke all on function public.website_ai_take(uuid, text) from public, anon, authenticated;
grant execute on function public.website_ai_take(uuid, text) to service_role;

-- the AI answered (done), or it could not: then the use goes back to where it came from. Only once.
create or replace function public.website_ai_finish(p_use_id uuid, p_ok boolean)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare u public.website_ai_uses; st public.vendor_storefronts;
begin
  select * into u from public.website_ai_uses where id = p_use_id;
  if u.id is null then return null; end if;
  perform 1 from public.vendor_storefronts where id = u.storefront_id for update;
  update public.website_ai_uses set status = case when p_ok then 'done' else 'returned' end where id = u.id and status = 'open';
  if found and not p_ok and u.source = 'credits' then update public.vendor_storefronts set ai_credits = ai_credits + 1 where id = u.storefront_id; end if;
  select * into st from public.vendor_storefronts where id = u.storefront_id;
  return public.website_ai_left(st);
end $$;
revoke all on function public.website_ai_finish(uuid, boolean) from public, anon, authenticated;
grant execute on function public.website_ai_finish(uuid, boolean) to service_role;

-- what the AI may know about the business: only things customers can see on the website anyway
create or replace function public.website_ai_facts(p_user_id uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare st public.vendor_storefronts; v public.vendors; v_kind text;
begin
  st := public.website_payment_storefront(p_user_id);
  select * into v from public.vendors where id = st.vendor_id;
  v_kind := coalesce(public.website_vendor_kind(v), 'hotel');
  return jsonb_build_object('name', v.name, 'kind', v_kind,
    'category', (select c.name from public.store_categories c where c.id = v.store_category_id),
    'address', left(v.address, 160), 'city', (select c.name from public.cities c where c.id = v.city_id),
    'tagline', st.tagline, 'about', st.about, 'announcement', st.announcement,
    'items', coalesce((select jsonb_agg(x.line) from (select p.name || coalesce(' (' || c.name || ')', '') as line from public.products p
                          left join public.categories c on c.id = p.category_id
                         where p.vendor_id = v.id and p.is_active and p.is_available order by p.is_featured desc nulls last, p.name limit 25) x), '[]'::jsonb),
    'all_veg', v_kind = 'hotel' and exists (select 1 from public.products p where p.vendor_id = v.id and p.is_active)
               and not exists (select 1 from public.products p where p.vendor_id = v.id and p.is_active and p.is_veg is not true),
    'delivery', st.delivery_enabled, 'pickup', st.pickup_enabled,
    'offers', public.website_public_offers(st.id),
    'has_gallery', jsonb_array_length(coalesce(st.draft_design, st.published_design, '{}'::jsonb)->'gallery') > 0,
    'design', public.storefront_design(st, true),
    'templates', (select jsonb_agg(jsonb_build_object('key', t.key, 'name', t.name, 'layout', t.layout, 'description', t.description, 'colors', t.defaults->'colors') order by t.sort_order, t.name)
                    from public.website_templates t where t.is_active and t.for_kind in ('all', v_kind) and public.website_template_open(t, st)));
end $$;
revoke all on function public.website_ai_facts(uuid) from public, anon, authenticated;
grant execute on function public.website_ai_facts(uuid) to service_role;

CREATE OR REPLACE FUNCTION public.website_payment_price(st vendor_storefronts, p_kind text, p_quantity integer)
 RETURNS integer
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare s public.website_channel_settings;
begin
  s := public.website_settings((select v.city_id from public.vendors v where v.id = st.vendor_id));
  if p_kind = 'plan' then
    if not s.subscription_plan_enabled then raise exception 'PLAN_NOT_AVAILABLE'; end if;
    if coalesce(st.free_access, false) then raise exception 'ALREADY_FREE'; end if;
    if p_quantity is null or p_quantity not in (1, 3, 6, 12) then raise exception 'INVALID_REQUEST'; end if;
    return round(s.subscription_price * 100)::integer * p_quantity;
  end if;
  if p_kind = 'ai_credits' then
    if coalesce(s.ai_credit_price, 0) <= 0 then raise exception 'CREDITS_NOT_AVAILABLE'; end if;
    if p_quantity is null or p_quantity not in (25, 50, 100, 250) then raise exception 'INVALID_REQUEST'; end if;
    return round(s.ai_credit_price * 100)::integer * p_quantity;
  end if;
  raise exception 'INVALID_REQUEST';
end $function$;

CREATE OR REPLACE FUNCTION public.website_payment_error(p_code text)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO ''
AS $function$
  select case p_code
    when 'NO_WEBSITE' then 'Pehle website ka naam chun kar website banayein.'
    when 'WEBSITE_SUSPENDED' then 'Aapki website abhi band hai. Support se baat karein.'
    when 'PLAN_NOT_AVAILABLE' then 'Ye plan aapke sheher mein abhi chalu nahi hai.'
    when 'CREDITS_NOT_AVAILABLE' then 'AI credits abhi nahi mil sakte.'
    when 'ALREADY_FREE' then 'Aapki website par ye plan pehle se free hai.'
    when 'INVALID_REQUEST' then 'Ye chunav sahi nahi hai. Dobara koshish karein.'
    else p_code end
$function$;

CREATE OR REPLACE FUNCTION public.website_payment_apply(p_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare pay public.website_payments; st public.vendor_storefronts; v public.vendors; v_from timestamptz; v_to timestamptz;
begin
  select * into pay from public.website_payments where id = p_id;
  select * into st from public.vendor_storefronts where id = pay.storefront_id for update;
  if st.id is null then return; end if;
  select * into v from public.vendors where id = st.vendor_id;
  if pay.kind = 'plan' then
    -- a renewal before the end is added after the days already paid for
    v_from := greatest(now(), case when st.plan = 'subscription_999' then coalesce(st.plan_expires_at, now()) else now() end);
    v_to := v_from + make_interval(months => pay.months);
    update public.vendor_storefronts set plan = 'subscription_999', plan_expires_at = v_to, plan_reminder = null where id = st.id;
    update public.website_payments set period_start = v_from, period_end = v_to where id = pay.id;
    if v.user_id is not null then
      perform public.create_user_notification(v.user_id, 'vendor', 'Website plan chalu hai',
        format('Aapka plan %s tak chalu hai. Website orders par koi commission nahi lagega.', to_char(v_to at time zone 'Asia/Kolkata', 'DD Mon YYYY')),
        jsonb_build_object('type', 'website_plan', 'storefront_id', st.id, 'expires_at', v_to));
    end if;
  elsif pay.kind = 'ai_credits' then
    update public.vendor_storefronts set ai_credits = ai_credits + pay.credits where id = st.id;
    if v.user_id is not null then
      perform public.create_user_notification(v.user_id, 'vendor', format('%s AI credits mil gaye', pay.credits),
        'Website ke AI designer aur AI writer mein use karein. Ye credits khatam nahi hote jab tak aap use na karein.',
        jsonb_build_object('type', 'website_ai', 'storefront_id', st.id));
    end if;
  end if;
end $function$;

CREATE OR REPLACE FUNCTION public.vendor_pay_website_from_wallet(p_kind text, p_quantity integer DEFAULT NULL::integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare st public.vendor_storefronts; pay public.website_payments; v_paise integer; v_amount numeric;
begin
  if auth.uid() is null then raise exception 'Please sign in again.'; end if;
  begin
    st := public.website_payment_storefront(auth.uid());
    v_paise := public.website_payment_price(st, p_kind, p_quantity);
  exception when raise_exception then raise exception '%', public.website_payment_error(sqlerrm); end;
  -- same lock as a withdrawal request, so the same money cannot be used twice
  perform 1 from public.vendors where id = st.vendor_id for update;
  -- a double tap does not pay twice
  if exists (select 1 from public.website_payments where storefront_id = st.id and kind = p_kind and method = 'wallet' and status = 'paid' and paid_at > now() - interval '20 seconds') then
    raise exception 'Ye payment abhi ho chuka hai.';
  end if;
  v_amount := v_paise / 100.0;
  if public.vendor_wallet_available(st.vendor_id) < v_amount then
    raise exception 'Wallet mein Rs % chahiye, abhi Rs % hai. UPI se payment karein.', trim_scale(round(v_amount, 2)), trim_scale(round(greatest(public.vendor_wallet_available(st.vendor_id), 0), 2));
  end if;
  insert into public.website_payments(storefront_id, vendor_id, kind, months, credits, amount_paise, method, status, paid_at, created_by)
  values (st.id, st.vendor_id, p_kind, case when p_kind = 'plan' then p_quantity end, case when p_kind = 'ai_credits' then p_quantity end, v_paise, 'wallet', 'paid', now(), auth.uid()) returning * into pay;
  if v_paise > 0 then
    insert into public.vendor_wallet_transactions(vendor_id, type, amount, description)
    values (st.vendor_id, 'website_fee', round(v_amount, 2), format(case when p_kind = 'plan' then 'Website plan, %s month(s): Rs %s' else 'Website AI credits, %s: Rs %s' end, p_quantity, trim_scale(round(v_amount, 2))));
  end if;
  perform public.website_payment_apply(pay.id);
  return public.vendor_get_website_plan();
end $function$;

CREATE OR REPLACE FUNCTION public.admin_refund_website_payment(p_id uuid, p_reason text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare pay public.website_payments; v_user uuid;
begin
  if not public.is_super_admin() then raise exception 'Not allowed'; end if;
  if length(trim(coalesce(p_reason, ''))) < 5 then raise exception 'Please write the reason (at least 5 letters)'; end if;
  select * into pay from public.website_payments where id = p_id for update;
  if pay.id is null then raise exception 'Payment not found'; end if;
  if pay.status <> 'paid' then raise exception 'Only a paid payment can be refunded'; end if;
  if pay.vendor_id is null then raise exception 'This vendor no longer exists'; end if;
  if pay.kind = 'ai_credits' then
    update public.vendor_storefronts set ai_credits = ai_credits - pay.credits where id = pay.storefront_id and ai_credits >= pay.credits;
    if not found then raise exception 'Some of these credits are already used, so this payment cannot be returned'; end if;
  end if;
  update public.website_payments set status = 'refunded', refunded_at = now(), note = left(trim(p_reason), 200) where id = pay.id;
  if pay.amount_paise > 0 then
    insert into public.vendor_wallet_transactions(vendor_id, type, amount, description)
    values (pay.vendor_id, 'adjustment', round(pay.amount_paise / 100.0, 2), format('Website payment returned: Rs %s. %s', trim_scale(round(pay.amount_paise / 100.0, 2)), left(trim(p_reason), 120)));
  end if;
  if pay.kind = 'plan' then
    update public.vendor_storefronts set plan_expires_at = plan_expires_at - (pay.period_end - pay.period_start) where id = pay.storefront_id and plan_expires_at is not null;
  end if;
  select user_id into v_user from public.vendors where id = pay.vendor_id;
  if v_user is not null then
    perform public.create_user_notification(v_user, 'vendor', 'Website payment wapas aaya',
      format('Rs %s aapke wallet mein aa gaya. Wajah: %s', trim_scale(round(pay.amount_paise / 100.0, 2)), left(trim(p_reason), 120)), jsonb_build_object('type', 'website_plan'));
  end if;
  return jsonb_build_object('ok', true, 'refunded', pay.amount_paise / 100.0);
end $function$;

-- the app reads dates as YYYY-MM-DD in Indian time
CREATE OR REPLACE FUNCTION public.website_features(st vendor_storefronts)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  select jsonb_build_object(
    'plan_active', public.website_plan_active(st), 'free_access', coalesce(st.free_access, false),
    'plan_expires_at', case when st.plan = 'subscription_999' then st.plan_expires_at end,
    'plan_ends_on', case when st.plan = 'subscription_999' then to_char(st.plan_expires_at at time zone 'Asia/Kolkata', 'YYYY-MM-DD') end,
    'plan_ended', st.plan = 'subscription_999' and not public.website_plan_active(st),
    'days_left', case when public.website_plan_active(st) and not st.free_access then ceil(extract(epoch from st.plan_expires_at - now()) / 86400)::int end,
    'commission_percent', public.website_effective_commission(st, (select v.city_id from public.vendors v where v.id = st.vendor_id)),
    'custom_domain', public.website_plan_active(st), 'hide_badge', public.website_plan_active(st))
$function$;

CREATE OR REPLACE FUNCTION public.vendor_get_website_plan()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
    'on_sale', s.subscription_plan_enabled and st.id is not null and not coalesce(st.free_access, false),
    'price', s.subscription_price, 'commission_percent', s.commission_percent,
    'months', jsonb_build_array(1, 3, 6, 12),
    'wallet_available', round(v_wallet, 2),
    -- a payment that was opened in the last 2 days and never confirmed: the app asks Razorpay once more
    'pending_payment_id', (select p.id from public.website_payments p where p.vendor_id = vid and p.method = 'razorpay' and p.status = 'created'
                              and p.razorpay_order_id is not null and p.created_at > now() - interval '2 days' order by p.created_at desc limit 1),
    'ai', case when st.id is not null then public.website_ai_left(st) end,
    'orders_30d', v_month.orders, 'sales_30d', v_month.sales,
    -- what the commission plan would have cost on the last 30 days of website sales
    'commission_would_be_30d', round(v_month.sales * s.commission_percent / 100, 2),
    'payments', coalesce((select jsonb_agg(jsonb_build_object('id', p.id, 'kind', p.kind, 'months', p.months, 'credits', p.credits, 'amount', p.amount_paise / 100.0,
                                  'method', p.method, 'status', p.status, 'paid_at', p.paid_at, 'paid_on', to_char(p.paid_at at time zone 'Asia/Kolkata', 'YYYY-MM-DD'), 'period_end', p.period_end) order by p.paid_at desc)
        from (select * from public.website_payments x where x.vendor_id = vid and x.status in ('paid', 'refunded') order by x.paid_at desc limit 24) p), '[]'::jsonb));
end $function$;

-- a template that needs the monthly plan is open while the plan (or free access) runs
create or replace function public.website_template_open(t public.website_templates, st public.vendor_storefronts)
returns boolean language sql stable security definer set search_path to '' as $$
  select t.requires_plan is null or t.requires_plan = 'commission_5' or public.website_plan_active(st)
$$;
revoke all on function public.website_template_open(website_templates, vendor_storefronts) from public, anon, authenticated;

CREATE OR REPLACE FUNCTION public.website_clean_design(p jsonb, p_base jsonb DEFAULT '{}'::jsonb, p_vendor_id uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  d jsonb := coalesce(p, '{}'::jsonb); b jsonb := coalesce(p_base, '{}'::jsonb); res jsonb := '{}'::jsonb;
  colors jsonb := '{}'::jsonb; k text; v text; hero jsonb := '{}'::jsonb; secs jsonb := '[]'::jsonb; s jsonb; t text;
  look jsonb := '{}'::jsonb; labels jsonb := '{}'::jsonb; opts jsonb := '{"header": ["bar", "centered", "brand"], "cards": ["border", "shadow", "flat"], "headings": ["normal", "uppercase", "underline"], "bands": ["plain", "soft", "strong"], "spacing": ["normal", "airy", "compact"], "hero_align": ["left", "center"], "hero_tone": ["dark", "brand", "light"], "photos": ["soft", "square", "round"], "motion": ["none", "fade", "rise"]}';
  seen text[] := '{}'; all_types text[] := array['announcement','hero','featured','menu','gallery','about','hours','contact','map'];
  feat uuid[] := '{}'; gal text[] := '{}'; x text;
begin
  foreach k in array array['primary','accent','background','text'] loop
    v := lower(trim(coalesce(d #>> array['colors', k], b #>> array['colors', k], '')));
    if v <> '' then
      if v !~ '^#[0-9a-f]{6}$' then raise exception 'Rang #RRGGBB format mein ho (jaise #E23744).'; end if;
      colors := colors || jsonb_build_object(k, v);
    end if;
  end loop;
  res := res || jsonb_build_object('colors', colors);
  v := coalesce(d->>'font', b->>'font', 'system');
  if v not in ('system', 'poppins', 'playfair', 'lora', 'montserrat', 'nunito') then raise exception 'Ye font nahi hai.'; end if;
  res := res || jsonb_build_object('font', v);
  v := coalesce(d->>'button_style', b->>'button_style', 'rounded');
  if v not in ('rounded', 'pill', 'square') then raise exception 'Button style rounded, pill ya square ho.'; end if;
  res := res || jsonb_build_object('button_style', v);
  v := coalesce(d->>'menu_style', b->>'menu_style', 'list');
  if v not in ('list', 'grid', 'compact') then raise exception 'Menu style list, grid ya compact ho.'; end if;
  res := res || jsonb_build_object('menu_style', v);
  res := res || jsonb_build_object('show_search', coalesce((d->>'show_search')::boolean, (b->>'show_search')::boolean, true),
                                   'show_veg_filter', coalesce((d->>'show_veg_filter')::boolean, (b->>'show_veg_filter')::boolean, true));
  v := coalesce(d #>> '{hero,style}', b #>> '{hero,style}', 'compact');
  if v not in ('banner', 'split', 'compact', 'none') then raise exception 'Banner style sahi nahi hai.'; end if;
  hero := jsonb_build_object('style', v);
  foreach k in array array['title','subtitle','button_text','image_url'] loop
    v := nullif(trim(coalesce(d #>> array['hero', k], b #>> array['hero', k], '')), '');
    if v is not null then
      if k = 'title' and length(v) > 60 then raise exception 'Banner ki heading 60 akshar tak ho.'; end if;
      if k = 'subtitle' and length(v) > 140 then raise exception 'Banner ki line 140 akshar tak ho.'; end if;
      if k = 'button_text' and length(v) > 24 then raise exception 'Button ka text 24 akshar tak ho.'; end if;
      if k = 'image_url' and not public.website_image_ok(v) then raise exception 'Banner photo app se upload karein.'; end if;
      hero := hero || jsonb_build_object(k, v);
    end if;
  end loop;
  res := res || jsonb_build_object('hero', hero);
  for s in select * from jsonb_array_elements(case when jsonb_typeof(d->'sections') = 'array' then d->'sections'
                                                    when jsonb_typeof(b->'sections') = 'array' then b->'sections' else '[]'::jsonb end) loop
    t := s->>'type';
    if t = any (all_types) and not (t = any (seen)) then
      secs := secs || jsonb_build_array(jsonb_build_object('type', t, 'visible', t = 'menu' or coalesce((s->>'visible')::boolean, true)));
      seen := seen || t;
    end if;
  end loop;
  foreach t in array all_types loop
    if not (t = any (seen)) then secs := secs || jsonb_build_array(jsonb_build_object('type', t, 'visible', t = 'menu')); end if;
  end loop;
  res := res || jsonb_build_object('sections', secs);
  -- the finer look: every choice comes from a fixed list; what was never chosen stays out and the website looks as before
  for k in select jsonb_object_keys(opts) loop
    v := coalesce(d #>> array['look', k], b #>> array['look', k]);
    if v is not null then
      if not (opts->k ? v) then raise exception 'Look mein ye chunav nahi hai: %', k; end if;
      look := look || jsonb_build_object(k, v);
    end if;
  end loop;
  if look <> '{}'::jsonb then res := res || jsonb_build_object('look', look); end if;
  foreach k in array array['featured','menu','gallery','about','hours','contact','map'] loop
    v := nullif(trim(regexp_replace(coalesce(d #>> array['labels', k], b #>> array['labels', k], ''), '[<>{}]', '', 'g')), '');
    if v is not null then
      if length(v) > 32 then raise exception 'Heading 32 akshar tak ho.'; end if;
      labels := labels || jsonb_build_object(k, v);
    end if;
  end loop;
  if labels <> '{}'::jsonb then res := res || jsonb_build_object('labels', labels); end if;
  -- specials and gallery that were not sent stay as they are
  if not d ? 'featured_product_ids' then d := d || jsonb_build_object('featured_product_ids', b->'featured_product_ids'); end if;
  if not d ? 'gallery' then d := d || jsonb_build_object('gallery', b->'gallery'); end if;
  if jsonb_typeof(d->'featured_product_ids') = 'array' then
    if jsonb_array_length(d->'featured_product_ids') > 8 then raise exception 'Khaas dishes 8 tak chun sakte hain.'; end if;
    for x in select * from jsonb_array_elements_text(d->'featured_product_ids') loop
      if p_vendor_id is not null and exists (select 1 from public.products p where p.id::text = x and p.vendor_id = p_vendor_id and p.is_active)
         and not (x::uuid = any (feat)) then
        feat := feat || x::uuid;
      end if;
    end loop;
  end if;
  res := res || jsonb_build_object('featured_product_ids', to_jsonb(feat));
  if jsonb_typeof(d->'gallery') = 'array' then
    if jsonb_array_length(d->'gallery') > 12 then raise exception 'Gallery mein 12 photo tak rakh sakte hain.'; end if;
    for x in select * from jsonb_array_elements_text(d->'gallery') loop
      if not public.website_image_ok(x) then raise exception 'Gallery ki photo app se upload karein.'; end if;
      if not (x = any (gal)) then gal := gal || x; end if;
    end loop;
  end if;
  res := res || jsonb_build_object('gallery', to_jsonb(gal));
  return res;
exception
  when invalid_text_representation then raise exception 'Design mein kuch value sahi format mein nahi hai.';
end $function$;

-- a template chosen for the draft no longer changes the live website before it is published
CREATE OR REPLACE FUNCTION public.storefront_design(st vendor_storefronts, p_draft boolean DEFAULT false)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare t public.website_templates := public.website_template_for(st); d jsonb;
begin
  if not p_draft and st.published_design is not null and st.published_template_id is not null then
    select * into t from public.website_templates where id = st.published_template_id;
  end if;
  d := case when p_draft then coalesce(st.draft_design, st.published_design) else st.published_design end;
  if d is null then
    d := public.website_clean_design(
           case when st.theme ? 'primary_color' then jsonb_build_object('colors', jsonb_build_object('primary', st.theme->>'primary_color')) else '{}'::jsonb end,
           coalesce(t.defaults, '{}'::jsonb), st.vendor_id);
  end if;
  return d || jsonb_build_object('layout', coalesce(t.layout, 'classic'), 'template', t.key);
end $function$;

CREATE OR REPLACE FUNCTION public.vendor_save_website_design(p_design jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare st public.vendor_storefronts := public.vendor_my_storefront_for_update(); t public.website_templates;
begin
  t := public.website_template_for(st);
  -- an AI design brings its template along
  if p_design ? 'template' and p_design->>'template' is distinct from t.key then
    select * into t from public.website_templates x where x.key = p_design->>'template' and x.is_active and public.website_template_open(x, st)
       and x.for_kind in ('all', coalesce(public.website_vendor_kind((select v from public.vendors v where v.id = st.vendor_id)), 'hotel'));
    if t.id is null then raise exception 'Ye template ab nahi hai.'; end if;
    update public.vendor_storefronts set template_id = t.id where id = st.id;
  end if;
  update public.vendor_storefronts set draft_design = public.website_clean_design(p_design, coalesce(draft_design, t.defaults), st.vendor_id)
   where id = st.id;
  return public.vendor_get_website_design();
end $function$;

CREATE OR REPLACE FUNCTION public.vendor_apply_website_template(p_template_key text, p_keep_content boolean DEFAULT true)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare st public.vendor_storefronts := public.vendor_my_storefront_for_update(); t public.website_templates; cur jsonb; d jsonb;
begin
  select * into t from public.website_templates where key = p_template_key and is_active;
  if t.id is null then raise exception 'Ye template ab nahi hai.'; end if;
  if t.for_kind <> 'all' and t.for_kind is distinct from public.website_vendor_kind((select v from public.vendors v where v.id = st.vendor_id)) then
    raise exception 'Ye template aapki category ke liye nahi hai.';
  end if;
  if not public.website_template_open(t, st) then raise exception 'Ye template Rs 999 wale plan ke saath milta hai.'; end if;
  cur := coalesce(st.draft_design, st.published_design, '{}'::jsonb);
  d := t.defaults;
  if p_keep_content then
    d := d || jsonb_build_object('featured_product_ids', coalesce(cur->'featured_product_ids', '[]'::jsonb), 'gallery', coalesce(cur->'gallery', '[]'::jsonb))
           || jsonb_build_object('hero', coalesce(t.defaults->'hero', '{}'::jsonb)
                                        || coalesce((select jsonb_object_agg(e.key, e.value) from jsonb_each(coalesce(cur->'hero', '{}'::jsonb)) e
                                                      where e.key in ('title', 'subtitle', 'button_text', 'image_url')), '{}'::jsonb));
  end if;
  update public.vendor_storefronts set template_id = t.id, draft_design = public.website_clean_design(d, t.defaults, st.vendor_id) where id = st.id;
  return public.vendor_get_website_design();
end $function$;

CREATE OR REPLACE FUNCTION public.vendor_list_website_templates()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare vid uuid := public.current_vendor_id(); st public.vendor_storefronts;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  select * into st from public.vendor_storefronts where vendor_id = vid;
  return coalesce((select jsonb_agg(jsonb_build_object('id', t.id, 'key', t.key, 'name', t.name, 'description', t.description, 'layout', t.layout,
                                                       'preview_image_url', t.preview_image_url, 'defaults', t.defaults,
                                                       'locked', case when st.id is null then t.requires_plan is not null else not public.website_template_open(t, st) end,
                                                       'selected', t.id = st.template_id, 'for_kind', t.for_kind)
                                     order by t.sort_order, t.name)
                     from public.website_templates t
                    where t.is_active and t.for_kind in ('all', coalesce(public.website_vendor_kind((select v from public.vendors v where v.id = vid)), 'hotel'))), '[]'::jsonb);
end $function$;

CREATE OR REPLACE FUNCTION public.vendor_publish_website_design()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare st public.vendor_storefronts := public.vendor_my_storefront_for_update(); d jsonb; nv int;
begin
  d := coalesce(st.draft_design, public.website_clean_design('{}'::jsonb, (public.website_template_for(st)).defaults, st.vendor_id));
  if st.template_id is null then
    update public.vendor_storefronts set template_id = (public.website_template_for(st)).id where id = st.id;
  end if;
  nv := st.design_version + 1;
  update public.vendor_storefronts set published_design = d, draft_design = d, published_at = now(), design_version = nv, published_template_id = template_id where id = st.id
   returning * into st;
  insert into public.website_design_versions(storefront_id, version, template_id, design, published_by) values (st.id, nv, st.template_id, d, auth.uid());
  delete from public.website_design_versions where storefront_id = st.id and version <= nv - 10;
  return public.vendor_get_website_design();
end $function$;

CREATE OR REPLACE FUNCTION public.vendor_discard_website_draft()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare st public.vendor_storefronts := public.vendor_my_storefront_for_update();
begin
  update public.vendor_storefronts set draft_design = published_design,
         template_id = case when published_design is not null then coalesce(published_template_id, template_id) else template_id end where id = st.id;
  return public.vendor_get_website_design();
end $function$;

commit;
