-- Offers and auto pay for the vendor website plans (Growth, Pro, Enterprise). The Free plan has nothing to pay.
--   1. The super admin gives a plan a strike price, and offers with a price, a start and an end time.
--   2. The server alone decides what a shop pays: website_plan_quote. The app only shows it.
--   3. Auto pay (Razorpay Subscriptions, UPI or card): the bank pays every 1, 3, 6 or 12 months, the plan goes on by itself.
-- App orders, commissions and riders are not touched. Rollback: rollbacks/20261231180000_plan_offers_autopay_rollback.sql
begin;

-- ---------------------------------------------------------------- 1. tables
alter table public.website_plan_tiers add column if not exists strike_price numeric(10,2) check (strike_price is null or strike_price between 1 and 100000);

create table if not exists public.website_plan_offers (
  id uuid primary key default gen_random_uuid(),
  tier text not null references public.website_plan_tiers(tier) check (tier <> 'free'),
  label text not null default 'Special offer' check (length(btrim(label)) between 2 and 30),
  price numeric(10,2) not null check (price between 1 and 100000),           -- per month
  starts_at timestamptz not null default now(),
  ends_at timestamptz check (ends_at > starts_at),                             -- null = until it is stopped
  offer_months integer check (offer_months between 1 and 12),                  -- how many months one shop gets at this price; null = no limit, also every auto pay
  new_only boolean not null default false,                                     -- only shops that never paid for a plan
  stopped_at timestamptz,
  created_by uuid, created_at timestamptz not null default now(), updated_at timestamptz not null default now()
);
create index if not exists website_plan_offers_tier_idx on public.website_plan_offers(tier, created_at desc);

create table if not exists public.website_autopays (
  id uuid primary key default gen_random_uuid(),
  storefront_id uuid references public.vendor_storefronts(id) on delete set null,
  vendor_id uuid references public.vendors(id) on delete set null,
  tier text not null check (tier in ('growth', 'pro', 'enterprise')),
  months integer not null check (months in (1, 3, 6, 12)),
  amount_paise integer not null check (amount_paise between 100 and 1500000),  -- every time; UPI takes at most Rs 15000 without a PIN
  offer_id uuid references public.website_plan_offers(id) on delete set null,
  razorpay_plan_id text, razorpay_subscription_id text unique, pay_url text,
  status text not null default 'created' check (status in ('created', 'authenticated', 'active', 'pending', 'paused', 'halted', 'cancelled', 'completed', 'expired')),
  start_at timestamptz,                                                        -- first payment; null = at once
  next_charge_at timestamptz, paid_count integer not null default 0, last_paid_at timestamptz,
  cancel_wanted boolean not null default false, cancel_tried_at timestamptz, checked_at timestamptz,
  end_reason text check (end_reason in ('you', 'bank_app', 'failed', 'plan_changed', 'refunded', 'admin', 'finished')),
  created_by uuid, created_at timestamptz not null default now(), approved_at timestamptz, ended_at timestamptz, updated_at timestamptz not null default now()
);
create index if not exists website_autopays_storefront_idx on public.website_autopays(storefront_id, created_at desc);
-- one running auto pay per website
create unique index if not exists website_autopays_one_live on public.website_autopays(storefront_id) where status in ('authenticated', 'active', 'pending', 'paused') and not cancel_wanted;

-- Razorpay needs a "plan" for every amount and period; it is made once and used again
create table if not exists public.website_razorpay_plans (
  tier text not null, months integer not null, amount_paise integer not null, razorpay_plan_id text not null, created_at timestamptz not null default now(),
  primary key (tier, months, amount_paise)
);

alter table public.website_plan_offers enable row level security;
alter table public.website_autopays enable row level security;
alter table public.website_razorpay_plans enable row level security;
revoke all on public.website_plan_offers, public.website_autopays, public.website_razorpay_plans from anon, authenticated;
grant select on public.website_plan_offers, public.website_autopays, public.website_razorpay_plans to service_role;

alter table public.website_payments
  add column if not exists offer_id uuid references public.website_plan_offers(id) on delete set null,
  add column if not exists offer_months integer check (offer_months between 1 and 12),
  add column if not exists autopay_id uuid references public.website_autopays(id) on delete set null;
alter table public.website_payments drop constraint if exists website_payments_method_check;
alter table public.website_payments add constraint website_payments_method_check check (method in ('razorpay', 'wallet', 'admin', 'autopay'));
create index if not exists website_payments_offer_idx on public.website_payments(offer_id, vendor_id) where offer_id is not null;

insert into public.app_settings(key, value) values ('website_autopay', 'false'::jsonb) on conflict (key) do nothing;

-- ---------------------------------------------------------------- 2. the price
create or replace function public.website_autopay_on() returns boolean language sql stable security definer set search_path to '' as $$
  select coalesce((select value = 'true'::jsonb from public.app_settings where key = 'website_autopay'), false)
$$;

create or replace function public.website_live_autopay(p_storefront uuid) returns public.website_autopays language sql stable security definer set search_path to '' as $$
  select a.* from public.website_autopays a where a.storefront_id = p_storefront and a.status in ('authenticated', 'active', 'pending', 'paused') and not a.cancel_wanted
$$;

-- What [p_months] of a plan cost this shop now, and what auto pay takes later. Everything in paise.
--   regular_paise  without an offer
--   paise          now: the months left in the offer at its price, the others at the regular price
--   renew_paise    every time by auto pay: the offer price only when the offer has no month limit
create or replace function public.website_plan_quote(st public.vendor_storefronts, p_tier text, p_months integer,
  out regular_paise integer, out paise integer, out offer_id uuid, out offer_months integer, out months_left integer, out renew_paise integer)
language plpgsql stable security definer set search_path to '' as $$
declare v_price integer := round(public.website_tier_price(st, p_tier) * 100)::integer; o public.website_plan_offers; v_offer integer;
begin
  if v_price is null or v_price <= 0 or p_months is null then return; end if;
  regular_paise := v_price * p_months; paise := regular_paise; renew_paise := regular_paise;
  select x.* into o from public.website_plan_offers x
   where x.tier = p_tier and x.stopped_at is null and x.starts_at <= now() and (x.ends_at is null or x.ends_at > now()) and round(x.price * 100) < v_price
     and (not x.new_only or not exists (select 1 from public.website_payments p where p.vendor_id = st.vendor_id and p.kind = 'plan' and p.status = 'paid' and p.amount_paise > 0 and p.offer_id is distinct from x.id))
   order by x.created_at desc limit 1;
  if o.id is null then return; end if;
  v_offer := round(o.price * 100)::integer;
  if o.offer_months is null then
    offer_id := o.id; offer_months := p_months; paise := v_offer * p_months; renew_paise := paise;
    return;
  end if;
  months_left := greatest(o.offer_months - coalesce((select sum(p.offer_months) from public.website_payments p where p.vendor_id = st.vendor_id and p.offer_id = o.id and p.status = 'paid'), 0), 0)::integer;
  if months_left = 0 then months_left := null; return; end if;
  offer_id := o.id; offer_months := least(p_months, months_left);
  paise := v_offer * offer_months + v_price * (p_months - offer_months);
end $$;

drop function if exists public.website_payment_terms(public.vendor_storefronts, text, integer, text);
create function public.website_payment_terms(st public.vendor_storefronts, p_kind text, p_quantity integer, p_tier text,
  out kind text, out units integer, out paise integer, out offer_id uuid, out offer_months integer)
language plpgsql stable security definer set search_path to '' as $$
declare s public.website_channel_settings := public.website_settings_of(st); q record; v_packs jsonb;
begin
  if p_kind = 'plan' then
    if coalesce(st.free_access, false) then raise exception 'ALREADY_FREE'; end if;
    if p_tier is null or p_tier not in ('growth', 'pro', 'enterprise') then raise exception 'INVALID_REQUEST'; end if;
    if p_quantity is null or p_quantity not in (1, 3, 6, 12) then raise exception 'INVALID_REQUEST'; end if;
    select * into q from public.website_plan_quote(st, p_tier, p_quantity);
    if q.paise is null then raise exception 'PLAN_NOT_AVAILABLE'; end if;
    -- the bank pays this plan already: nobody pays twice by mistake
    if (public.website_live_autopay(st.id)).tier = p_tier then raise exception 'AUTOPAY_ON'; end if;
    kind := 'plan'; units := p_quantity; paise := q.paise; offer_id := q.offer_id; offer_months := q.offer_months;
    return;
  end if;
  if p_kind not in ('ai_credits', 'ai_amount', 'wa_credits', 'wa_amount') or p_kind is null or p_quantity is null then raise exception 'INVALID_REQUEST'; end if;
  kind := left(p_kind, 2) || '_credits';
  if kind = 'wa_credits' then
    if not public.website_has_feature(st, 'whatsapp_campaigns') then raise exception 'WA_NEEDS_PLAN'; end if;
    if not public.website_wa_ready() then raise exception 'WA_NOT_READY'; end if;
  end if;
  v_packs := case when kind = 'ai_credits' then s.ai_packs else s.wa_packs end;
  if p_kind in ('ai_amount', 'wa_amount') then
    if p_quantity not between 50 and 10000 then raise exception 'AMOUNT_LIMIT'; end if;
    units := public.website_credits_for_amount(v_packs, p_quantity); paise := p_quantity * 100;
  else
    select (x->>'n')::integer, round((x->>'price')::numeric * 100)::integer into units, paise from jsonb_array_elements(v_packs) x where (x->>'n')::integer = p_quantity;
    if units is null then raise exception 'INVALID_REQUEST'; end if;
  end if;
end $$;

create or replace function public.website_payment_error(p_code text) returns text language sql immutable set search_path to '' as $$
  select case p_code
    when 'NO_WEBSITE' then 'Create your website first: choose its name.'
    when 'WEBSITE_SUSPENDED' then 'Your website is stopped now. Please contact support.'
    when 'PLAN_NOT_AVAILABLE' then 'This plan is not available in your city yet.'
    when 'CREDITS_NOT_AVAILABLE' then 'AI credits are not available now.'
    when 'ALREADY_FREE' then 'Your website already has this plan for free.'
    when 'AMOUNT_LIMIT' then 'A recharge can be Rs 50 to Rs 10000.'
    when 'WA_NEEDS_PLAN' then 'WhatsApp offers are in the Growth plan. Get the plan first.'
    when 'WA_NOT_READY' then 'WhatsApp offers have not started yet. You can recharge as soon as they start.'
    when 'INVALID_REQUEST' then 'This choice is not correct. Please try again.'
    when 'PRICE_CHANGED' then 'The price has just changed. Please look at it again.'
    when 'AUTOPAY_ON' then 'Auto pay is on for this plan, so your bank pays it. Turn auto pay off first to pay yourself.'
    when 'AUTOPAY_OFF' then 'Auto pay has not started yet. Please pay by UPI for now.'
    when 'AUTOPAY_LIMIT' then 'Auto pay can take at most Rs 15000 at a time. Choose fewer months.'
    else p_code end
$$;

-- p_expect_paise = the amount the shop saw; when an offer ended in between, nobody pays another amount without knowing
drop function if exists public.website_payment_prepare(uuid, text, integer, text);
create or replace function public.website_payment_prepare(p_user_id uuid, p_kind text, p_quantity integer default null, p_tier text default 'growth', p_expect_paise integer default null)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare st public.vendor_storefronts; pay public.website_payments; d record; v_tier text := coalesce(nullif(p_tier, ''), 'growth');
begin
  st := public.website_payment_storefront(p_user_id);
  perform 1 from public.vendor_storefronts where id = st.id for update;
  select * into d from public.website_payment_terms(st, p_kind, p_quantity, v_tier);
  if p_expect_paise is not null and p_expect_paise <> d.paise then raise exception 'PRICE_CHANGED'; end if;
  if d.kind <> 'plan' then v_tier := 'growth'; end if;
  -- the same choice again opens the same Razorpay order; with an offer always, so nobody collects many cheap orders
  select * into pay from public.website_payments p where p.storefront_id = st.id and p.kind = d.kind and p.method = 'razorpay' and p.status = 'created'
     and p.amount_paise = d.paise and coalesce(p.months, p.credits) = d.units and p.tier = v_tier and p.offer_id is not distinct from d.offer_id
     and (d.offer_id is not null or p.created_at > now() - interval '30 minutes') order by p.created_at desc limit 1;
  if pay.id is null then
    insert into public.website_payments(storefront_id, vendor_id, kind, months, credits, amount_paise, method, created_by, tier, offer_id, offer_months)
    values (st.id, st.vendor_id, d.kind, case when d.kind = 'plan' then d.units end, case when d.kind <> 'plan' then d.units end, d.paise, 'razorpay', p_user_id, v_tier, d.offer_id, d.offer_months) returning * into pay;
  end if;
  return jsonb_build_object('id', pay.id, 'amount_paise', pay.amount_paise, 'razorpay_order_id', pay.razorpay_order_id, 'status', pay.status, 'credits', pay.credits);
end $$;

drop function if exists public.vendor_pay_website_from_wallet(text, integer, text);
create or replace function public.vendor_pay_website_from_wallet(p_kind text, p_quantity integer default null, p_tier text default 'growth', p_expect_paise integer default null)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare st public.vendor_storefronts; pay public.website_payments; d record; v_amount numeric; v_tier text := coalesce(nullif(p_tier, ''), 'growth');
begin
  if auth.uid() is null then raise exception 'Please sign in again.'; end if;
  begin
    st := public.website_payment_storefront(auth.uid());
    perform 1 from public.vendors where id = st.vendor_id for update;   -- two taps at once: the second one sees the first
    select * into d from public.website_payment_terms(st, p_kind, p_quantity, v_tier);
    if p_expect_paise is not null and p_expect_paise <> d.paise then raise exception 'PRICE_CHANGED'; end if;
  exception when raise_exception then raise exception '%', public.website_payment_error(sqlerrm); end;
  if d.kind <> 'plan' then v_tier := 'growth'; end if;
  if exists (select 1 from public.website_payments p where p.storefront_id = st.id and p.kind = d.kind and p.method = 'wallet' and p.status = 'paid' and p.paid_at > now() - interval '20 seconds') then
    raise exception 'This payment was made just now.';
  end if;
  v_amount := d.paise / 100.0;
  if public.vendor_wallet_available(st.vendor_id) < v_amount then
    raise exception 'You need Rs % in the wallet, it has Rs % now. Please pay by UPI.', trim_scale(round(v_amount, 2)), trim_scale(round(greatest(public.vendor_wallet_available(st.vendor_id), 0), 2));
  end if;
  insert into public.website_payments(storefront_id, vendor_id, kind, months, credits, amount_paise, method, status, paid_at, created_by, tier, offer_id, offer_months)
  values (st.id, st.vendor_id, d.kind, case when d.kind = 'plan' then d.units end, case when d.kind <> 'plan' then d.units end, d.paise, 'wallet', 'paid', now(), auth.uid(), v_tier, d.offer_id, d.offer_months) returning * into pay;
  insert into public.vendor_wallet_transactions(vendor_id, type, amount, description)
  values (st.vendor_id, 'website_fee', round(v_amount, 2),
          case d.kind when 'plan' then format('Website %s plan, %s month(s): Rs %s', (select t.name from public.website_plan_tiers t where t.tier = v_tier), d.units, trim_scale(round(v_amount, 2)))
                      when 'wa_credits' then format('WhatsApp messages, %s: Rs %s', d.units, trim_scale(round(v_amount, 2)))
                      else format('Website AI credits, %s: Rs %s', d.units, trim_scale(round(v_amount, 2))) end);
  perform public.website_payment_apply(pay.id);
  return public.vendor_get_website_plan();
end $$;

-- ---------------------------------------------------------------- 3. the plan stays on while the bank pays
-- UPI auto pay takes the money during the day and tries again for three days: the website must not lose its plan (own domain, lower fee) meanwhile.
create or replace function public.website_plan_active(st public.vendor_storefronts) returns boolean language sql stable set search_path to '' as $$
  select coalesce(st.free_access, false)
      or (coalesce(st.plan, '') = 'subscription_999'
          and case when st.plan_expires_at > now() then true
                   when st.plan_expires_at > now() - interval '4 days' then exists (
                     select 1 from public.website_autopays a where a.storefront_id = st.id and a.tier = st.plan_tier and a.status in ('authenticated', 'active', 'pending') and not a.cancel_wanted)
                   else false end)
$$;

create or replace function public.website_features(st public.vendor_storefronts) returns jsonb language sql stable security definer set search_path to '' as $$
  select jsonb_build_object(
    'plan_active', public.website_plan_active(st), 'free_access', coalesce(st.free_access, false),
    'plan_expires_at', case when st.plan = 'subscription_999' then st.plan_expires_at end,
    'plan_ends_on', case when st.plan = 'subscription_999' then to_char(st.plan_expires_at at time zone 'Asia/Kolkata', 'YYYY-MM-DD') end,
    'plan_ended', st.plan = 'subscription_999' and not public.website_plan_active(st),
    'days_left', case when public.website_plan_active(st) and not st.free_access then greatest(ceil(extract(epoch from st.plan_expires_at - now()) / 86400)::int, 0) end,
    'commission_percent', public.website_effective_commission(st, (select v.city_id from public.vendors v where v.id = st.vendor_id)),
    'payment_fee_percent', (public.website_settings_of(st)).online_fee_percent,
    'custom_domain', public.website_plan_active(st), 'hide_badge', public.website_plan_active(st),
    'tier', public.website_tier(st),
    'tier_name', (select t.name from public.website_plan_tiers t where t.tier = public.website_tier(st)),
    'keys', coalesce((select to_jsonb(t.features) from public.website_plan_tiers t where t.tier = public.website_tier(st)), '[]'::jsonb))
$$;

create or replace function public.website_payment_apply(p_id uuid) returns void language plpgsql security definer set search_path to '' as $$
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
      -- the days left are worth what was paid for them (never more than the price of today), and buy days of the new plan at its regular price:
      -- an offer on one plan never makes cheap days expensive on another one
      v_old_price := coalesce(public.website_tier_price(st, coalesce(st.plan_tier, 'growth')), (select t.monthly_price from public.website_plan_tiers t where t.tier = st.plan_tier));
      v_old_price := least(v_old_price, (select sum(p.amount_paise) / 100.0 / sum(p.months) from public.website_payments p
         where p.storefront_id = st.id and p.kind = 'plan' and p.status = 'paid' and p.amount_paise > 0 and p.tier = coalesce(st.plan_tier, 'growth') and p.period_end > now()));
      v_new_price := greatest(pay.amount_paise / 100.0 / greatest(pay.months, 1), public.website_tier_price(st, v_tier));
      v_left := st.plan_expires_at - now();
      if coalesce(v_old_price, 0) > 0 and v_new_price > 0 then v_left := v_left * (v_old_price / v_new_price); end if;
      v_from := now() + v_left;
    elsif st.plan = 'subscription_999' and st.plan_expires_at <= now() and coalesce(st.plan_tier, 'growth') = v_tier and public.website_plan_active(st) and not coalesce(st.free_access, false) then
      v_from := st.plan_expires_at;   -- auto pay came some hours after the end: no free days, no lost days
    else
      v_from := greatest(now(), case when st.plan = 'subscription_999' then coalesce(st.plan_expires_at, now()) else now() end);
    end if;
    v_to := v_from + make_interval(months => pay.months);
    update public.vendor_storefronts set plan = 'subscription_999', plan_tier = v_tier, plan_expires_at = v_to, plan_reminder = null where id = st.id;
    update public.website_payments set period_start = v_from, period_end = v_to where id = pay.id;
    -- another plan now: the auto pay of the old plan ends
    update public.website_autopays a set cancel_wanted = true, end_reason = 'plan_changed', updated_at = now()
     where a.storefront_id = st.id and a.tier <> v_tier and a.status in ('authenticated', 'active', 'pending', 'paused') and not a.cancel_wanted;
    if v.user_id is not null then
      perform public.create_user_notification(v.user_id, 'vendor', case when pay.method = 'autopay' then format('Rs %s paid by auto pay', trim_scale(round(pay.amount_paise / 100.0, 2))) else 'Your website plan is on' end,
        format('Your %s plan is on until %s. The fee on website orders is now %s%%.', (select t.name from public.website_plan_tiers t where t.tier = v_tier),
               to_char(v_to at time zone 'Asia/Kolkata', 'DD Mon YYYY'), trim_scale(public.website_effective_commission((select x from public.vendor_storefronts x where x.id = st.id), v.city_id))),
        jsonb_build_object('type', 'website_plan', 'storefront_id', st.id, 'expires_at', v_to, 'tier', v_tier));
    end if;
  elsif pay.kind = 'ai_credits' then
    update public.vendor_storefronts set ai_credits = ai_credits + pay.credits where id = st.id;
    if v.user_id is not null then
      perform public.create_user_notification(v.user_id, 'vendor', format('%s AI credits added', pay.credits),
        'Use them in the AI designer and AI writer of your website. These credits never expire.',
        jsonb_build_object('type', 'website_ai', 'storefront_id', st.id));
    end if;
  elsif pay.kind = 'wa_credits' then
    update public.vendor_storefronts set wa_credits = wa_credits + pay.credits where id = st.id;
    if v.user_id is not null then
      perform public.create_user_notification(v.user_id, 'vendor', format('%s WhatsApp messages added', pay.credits),
        'Send WhatsApp offers to your customers from Website > Offers. These messages never expire.',
        jsonb_build_object('type', 'website_wa', 'storefront_id', st.id));
    end if;
  end if;
end $$;

-- ---------------------------------------------------------------- 4. auto pay (all of it only for the server function website-payment and razorpay-webhook)
-- What a shop needs to turn auto pay on:
--   pay_first  a first-months offer: pay it as a normal payment, then ask again (auto pay takes the regular price later)
--   start      the bank pays now and then every p_months
--   approve    this plan is paid already: nothing to pay today, the bank pays when it ends
create or replace function public.website_autopay_prepare(p_user_id uuid, p_tier text, p_months integer, p_pay_now boolean default true, p_expect_paise integer default null)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare st public.vendor_storefronts; q record; a public.website_autopays; v_start timestamptz; v_name text;
begin
  if not public.website_autopay_on() then raise exception 'AUTOPAY_OFF'; end if;
  st := public.website_payment_storefront(p_user_id);
  select * into st from public.vendor_storefronts where id = st.id for update;
  if st.free_access then raise exception 'ALREADY_FREE'; end if;
  if p_tier is null or p_tier not in ('growth', 'pro', 'enterprise') or p_months is null or p_months not in (1, 3, 6, 12) then raise exception 'INVALID_REQUEST'; end if;
  select * into q from public.website_plan_quote(st, p_tier, p_months);
  if q.paise is null then raise exception 'PLAN_NOT_AVAILABLE'; end if;
  if q.renew_paise > 1500000 then raise exception 'AUTOPAY_LIMIT'; end if;
  if (public.website_live_autopay(st.id)).tier = p_tier then raise exception 'AUTOPAY_ON'; end if;
  if st.plan = 'subscription_999' and st.plan_tier = p_tier and st.plan_expires_at > now() + interval '1 hour' then v_start := st.plan_expires_at; end if;
  if q.paise <> q.renew_paise and (p_pay_now or v_start is null) then
    if p_expect_paise is not null and p_expect_paise <> q.paise then raise exception 'PRICE_CHANGED'; end if;
    return jsonb_build_object('mode', 'pay_first', 'amount_paise', q.paise, 'renew_paise', q.renew_paise);
  end if;
  if p_expect_paise is not null and p_expect_paise <> q.renew_paise then raise exception 'PRICE_CHANGED'; end if;
  select t.name into v_name from public.website_plan_tiers t where t.tier = p_tier;
  select * into a from public.website_autopays x where x.storefront_id = st.id and x.status = 'created' and not x.cancel_wanted and x.tier = p_tier and x.months = p_months
     and x.amount_paise = q.renew_paise and x.start_at is not distinct from v_start and x.created_at > now() - interval '30 minutes' order by x.created_at desc limit 1;
  if a.id is null then
    insert into public.website_autopays(storefront_id, vendor_id, tier, months, amount_paise, offer_id, start_at, next_charge_at, created_by, razorpay_plan_id)
    values (st.id, st.vendor_id, p_tier, p_months, q.renew_paise, case when q.renew_paise < q.regular_paise then q.offer_id end, v_start, coalesce(v_start, now()), p_user_id,
            (select r.razorpay_plan_id from public.website_razorpay_plans r where r.tier = p_tier and r.months = p_months and r.amount_paise = q.renew_paise)) returning * into a;
  end if;
  return jsonb_build_object('mode', case when v_start is null then 'start' else 'approve' end, 'id', a.id, 'tier', a.tier, 'name', v_name, 'months', a.months, 'amount_paise', a.amount_paise,
    'start_at', extract(epoch from a.start_at)::bigint, 'total_count', 120 / a.months, 'razorpay_plan_id', a.razorpay_plan_id, 'razorpay_subscription_id', a.razorpay_subscription_id, 'pay_url', a.pay_url);
end $$;

create or replace function public.website_autopay_set_plan(p_id uuid, p_plan_id text) returns text language plpgsql security definer set search_path to '' as $$
declare a public.website_autopays; v text;
begin
  select * into a from public.website_autopays where id = p_id;
  if a.id is null then return null; end if;
  insert into public.website_razorpay_plans(tier, months, amount_paise, razorpay_plan_id) values (a.tier, a.months, a.amount_paise, p_plan_id) on conflict do nothing;
  select razorpay_plan_id into v from public.website_razorpay_plans where tier = a.tier and months = a.months and amount_paise = a.amount_paise;
  update public.website_autopays set razorpay_plan_id = v where id = p_id;
  return v;
end $$;

-- two taps at once: the first subscription wins and both screens open it
create or replace function public.website_autopay_set_subscription(p_id uuid, p_subscription_id text, p_pay_url text default null) returns jsonb language plpgsql security definer set search_path to '' as $$
begin
  update public.website_autopays set razorpay_subscription_id = p_subscription_id, pay_url = p_pay_url, updated_at = now() where id = p_id and razorpay_subscription_id is null and status = 'created';
  return (select jsonb_build_object('razorpay_subscription_id', a.razorpay_subscription_id, 'pay_url', a.pay_url) from public.website_autopays a where a.id = p_id);
end $$;

create or replace function public.website_autopay_get(p_user_id uuid, p_id uuid) returns jsonb language sql stable security definer set search_path to '' as $$
  select jsonb_build_object('id', a.id, 'amount_paise', a.amount_paise, 'razorpay_subscription_id', a.razorpay_subscription_id, 'status', a.status, 'start_at', extract(epoch from a.start_at)::bigint, 'paid_count', a.paid_count)
    from public.website_autopays a join public.vendors v on v.id = a.vendor_id where a.id = p_id and v.user_id = p_user_id
$$;

-- the shop said yes: this auto pay counts now, an older one of the same website ends
create or replace function public.website_autopay_accept(a public.website_autopays) returns void language plpgsql security definer set search_path to '' as $$
begin
  if a.approved_at is not null or a.cancel_wanted then return; end if;
  perform 1 from public.vendor_storefronts where id = a.storefront_id for update;
  update public.website_autopays x set cancel_wanted = true, end_reason = 'plan_changed', updated_at = now()
   where x.storefront_id = a.storefront_id and x.id <> a.id and x.status in ('authenticated', 'active', 'pending', 'paused') and not x.cancel_wanted;
  update public.website_autopays set approved_at = now(), status = case when status = 'created' then 'authenticated' else status end, updated_at = now() where id = a.id;
  if a.start_at is not null then
    perform public.create_user_notification(v.user_id, 'vendor', 'Auto pay is on',
      format('Your bank pays Rs %s for the %s plan on %s. You can turn auto pay off at any time in Website > Plan.', trim_scale(round(a.amount_paise / 100.0, 2)),
             (select t.name from public.website_plan_tiers t where t.tier = a.tier), to_char(a.start_at at time zone 'Asia/Kolkata', 'DD Mon YYYY')),
      jsonb_build_object('type', 'website_plan', 'storefront_id', a.storefront_id)) from public.vendors v where v.id = a.vendor_id and v.user_id is not null;
  end if;
end $$;

-- Razorpay took the money. Safe to run many times; the money always becomes time on a plan.
create or replace function public.website_autopay_charged(p_subscription_id text, p_payment_id text, p_amount_paise integer, p_charge_at bigint default null)
returns text language plpgsql security definer set search_path to '' as $$
declare a public.website_autopays; st public.vendor_storefronts; v_pay uuid; v_price numeric; v_to timestamptz; v_plan text;
begin
  if coalesce(p_subscription_id, '') = '' or coalesce(p_payment_id, '') = '' then return 'not_found'; end if;
  select * into a from public.website_autopays where razorpay_subscription_id = p_subscription_id for update;
  if a.id is null then return 'not_found'; end if;
  if exists (select 1 from public.website_payments where razorpay_payment_id = p_payment_id) then return 'already_paid'; end if;
  if p_amount_paise is distinct from a.amount_paise then return 'amount_mismatch'; end if;
  perform public.website_autopay_accept(a);
  insert into public.website_payments(storefront_id, vendor_id, kind, months, amount_paise, method, status, paid_at, tier, razorpay_payment_id, autopay_id, offer_id, offer_months, note)
  values (a.storefront_id, a.vendor_id, 'plan', a.months, a.amount_paise, 'autopay', 'paid', now(), a.tier, p_payment_id, a.id, a.offer_id, case when a.offer_id is not null then a.months end,
          case when a.storefront_id is null then 'The website is deleted: give this money back' end) returning id into v_pay;
  update public.website_autopays set paid_count = paid_count + 1, last_paid_at = now(), checked_at = now(), updated_at = now(),
         status = case when status in ('created', 'authenticated', 'pending', 'paused') then 'active' else status end,
         next_charge_at = coalesce(to_timestamp(p_charge_at), now() + make_interval(months => a.months)) where id = a.id;
  if a.storefront_id is null then return 'no_website'; end if;
  select * into st from public.vendor_storefronts where id = a.storefront_id for update;
  -- taken for a plan the shop has left (the bank was faster than the stop): the money becomes days of the plan it has now
  if a.cancel_wanted and st.plan = 'subscription_999' and st.plan_expires_at > now() and st.plan_tier <> a.tier then
    v_price := coalesce(public.website_tier_price(st, st.plan_tier), (select t.monthly_price from public.website_plan_tiers t where t.tier = st.plan_tier));
    v_to := st.plan_expires_at + interval '30 days' * (a.amount_paise / 100.0 / v_price);
    select t.name into v_plan from public.website_plan_tiers t where t.tier = st.plan_tier;
    update public.vendor_storefronts set plan_expires_at = v_to, plan_reminder = null where id = st.id;
    update public.website_payments set tier = st.plan_tier, period_start = st.plan_expires_at, period_end = v_to, note = 'Late auto pay of the old plan, added to ' || v_plan where id = v_pay;
    perform public.create_user_notification(v.user_id, 'vendor', format('Rs %s added to your %s plan', trim_scale(round(a.amount_paise / 100.0, 2)), v_plan),
      format('Your bank paid once more for the old plan. We turned it into days: your %s plan is on until %s.', v_plan, to_char(v_to at time zone 'Asia/Kolkata', 'DD Mon YYYY')),
      jsonb_build_object('type', 'website_plan', 'storefront_id', st.id)) from public.vendors v where v.id = a.vendor_id and v.user_id is not null;
    return 'paid';
  end if;
  perform public.website_payment_apply(v_pay);
  return 'paid';
end $$;

-- every other news of Razorpay: authenticated, activated, resumed, pending, halted, paused, cancelled, completed, expired
create or replace function public.website_autopay_event(p_subscription_id text, p_event text, p_charge_at bigint default null) returns text language plpgsql security definer set search_path to '' as $$
declare a public.website_autopays; v_user uuid; v_name text; v_rs text; v_ends text; v_title text; v_body text;
begin
  select * into a from public.website_autopays where razorpay_subscription_id = p_subscription_id for update;
  if a.id is null then return 'not_found'; end if;
  update public.website_autopays set checked_at = now() where id = a.id;
  if a.status in ('cancelled', 'completed', 'expired') then return 'ended'; end if;
  select v.user_id into v_user from public.vendors v where v.id = a.vendor_id;
  select t.name into v_name from public.website_plan_tiers t where t.tier = a.tier;
  v_rs := 'Rs ' || trim_scale(round(a.amount_paise / 100.0, 2));
  select to_char(s.plan_expires_at at time zone 'Asia/Kolkata', 'DD Mon') into v_ends from public.vendor_storefronts s where s.id = a.storefront_id;
  if p_event in ('authenticated', 'activated', 'active', 'resumed') then
    perform public.website_autopay_accept(a);
    update public.website_autopays set status = case when p_event = 'authenticated' and status not in ('created', 'paused') then status when p_event = 'authenticated' then 'authenticated' else 'active' end,
           next_charge_at = coalesce(to_timestamp(p_charge_at), next_charge_at), updated_at = now() where id = a.id and status <> 'halted';
  elsif p_event = 'pending' then
    if a.status not in ('pending', 'halted') and not a.cancel_wanted then
      update public.website_autopays set status = 'pending', updated_at = now() where id = a.id;
      v_title := 'Auto pay did not work today'; v_body := format('Your bank could not pay %s for the %s plan. It tries again in the next days: please keep enough money in your account.', v_rs, v_name);
    end if;
  elsif p_event = 'halted' then
    update public.website_autopays set status = 'halted', cancel_wanted = true, end_reason = coalesce(end_reason, 'failed'), ended_at = now(), updated_at = now() where id = a.id and status <> 'halted';
    if a.status <> 'halted' and not a.cancel_wanted then
      v_title := 'Auto pay stopped'; v_body := format('Your bank could not pay %s for the %s plan after many tries. Pay the plan yourself in Website > Plan to keep it.', v_rs, v_name);
    end if;
  elsif p_event = 'paused' then
    update public.website_autopays set status = 'paused', updated_at = now() where id = a.id and status not in ('created', 'halted');
  elsif p_event in ('cancelled', 'completed', 'expired') then
    update public.website_autopays set status = p_event, ended_at = coalesce(ended_at, now()), updated_at = now(), cancel_wanted = false,
           end_reason = coalesce(end_reason, case when p_event = 'cancelled' and approved_at is not null then 'bank_app' when p_event = 'completed' then 'finished' end) where id = a.id;
    if a.approved_at is not null and not a.cancel_wanted and a.status <> 'halted' then
      v_title := 'Auto pay is off'; v_body := format('Auto pay for your %s plan has ended. The plan stays on until %s, then pay it yourself or turn auto pay on again.', v_name, coalesce(v_ends, 'its last day'));
    end if;
  else
    return 'unknown_event';
  end if;
  if v_title is not null and v_user is not null then
    perform public.create_user_notification(v_user, 'vendor', v_title, v_body, jsonb_build_object('type', 'website_plan', 'storefront_id', a.storefront_id));
  end if;
  return 'ok';
end $$;

-- the shop turns auto pay off: it counts at once, Razorpay is told by the server function (and again by the timer if that fails)
create or replace function public.website_autopay_stop(p_user_id uuid) returns jsonb language plpgsql security definer set search_path to '' as $$
declare a public.website_autopays;
begin
  update public.website_autopays x set cancel_wanted = true, end_reason = 'you', updated_at = now()
    from public.vendors v where v.user_id = p_user_id and x.vendor_id = v.id and x.status in ('authenticated', 'active', 'pending', 'paused') and not x.cancel_wanted returning x.* into a;
  return case when a.id is not null then jsonb_build_object('id', a.id, 'razorpay_subscription_id', a.razorpay_subscription_id) end;
end $$;

-- work for the timer: stop what must not take money any more, and ask Razorpay about payments nobody told us of
create or replace function public.website_autopay_work() returns jsonb language sql stable security definer set search_path to '' as $$
  select jsonb_build_object(
    'cancel', coalesce((select jsonb_agg(x.razorpay_subscription_id) from (
        select a.razorpay_subscription_id from public.website_autopays a left join public.vendor_storefronts st on st.id = a.storefront_id left join public.vendors v on v.id = a.vendor_id
         where a.razorpay_subscription_id is not null and a.status in ('authenticated', 'active', 'pending', 'paused', 'halted')
           and (a.cancel_wanted or st.id is null or v.id is null or not v.is_active or st.free_access or st.status = 'suspended'
                or (st.plan <> 'subscription_999' and (a.start_at is not null or a.paid_count > 0)))
           and (a.cancel_tried_at is null or a.cancel_tried_at < now() - interval '9 minutes')
         order by a.cancel_tried_at nulls first limit 20) x), '[]'::jsonb),
    'check', coalesce((select jsonb_agg(x.razorpay_subscription_id) from (
        select a.razorpay_subscription_id from public.website_autopays a
         where a.razorpay_subscription_id is not null and not a.cancel_wanted
           and ((a.status = 'created' and a.created_at between now() - interval '2 days' and now() - interval '10 minutes' and (a.checked_at is null or a.checked_at < now() - interval '2 hours'))
             or (a.status in ('authenticated', 'active', 'pending') and a.next_charge_at < now() - interval '3 hours' and (a.checked_at is null or a.checked_at < now() - interval '3 hours')))
         order by a.checked_at nulls first limit 20) x), '[]'::jsonb))
$$;
create or replace function public.website_autopay_tried(p_subscription_id text) returns void language sql security definer set search_path to '' as $$
  update public.website_autopays set cancel_tried_at = now(), cancel_wanted = true, end_reason = coalesce(end_reason, 'admin') where razorpay_subscription_id = p_subscription_id and status not in ('cancelled', 'completed', 'expired')
$$;
create or replace function public.website_autopay_sweep() returns boolean language plpgsql security definer set search_path to '' as $$
declare w jsonb;
begin
  if not exists (select 1 from public.website_autopays where status in ('created', 'authenticated', 'active', 'pending', 'paused', 'halted')) then return false; end if;
  w := public.website_autopay_work();
  if jsonb_array_length(w->'cancel') = 0 and jsonb_array_length(w->'check') = 0 then return false; end if;
  perform net.http_post(url := 'https://zennmoughfhennwgecgo.supabase.co/functions/v1/website-payment', headers := public.internal_push_headers(), body := '{"action":"sweep"}'::jsonb);
  return true;
end $$;
select cron.unschedule(jobid) from cron.job where jobname = 'website-autopay-sweep';
select cron.schedule('website-autopay-sweep', '6-59/10 * * * *', 'select public.website_autopay_sweep()');

-- the reminder three days before: with auto pay the bank pays, so it says that
create or replace function public.website_plan_reminders() returns integer language plpgsql security definer set search_path to '' as $$
declare r record; v_key text; n integer := 0; a public.website_autopays;
begin
  for r in select s.id, s.plan_expires_at, s.plan_reminder, v.user_id, v.city_id, s.plan_expires_at > now() as before
             from public.vendor_storefronts s join public.vendors v on v.id = s.vendor_id
            where s.plan = 'subscription_999' and not s.free_access and s.status <> 'suspended' and v.user_id is not null
              and s.plan_expires_at between now() - interval '7 days' and now() + interval '3 days' loop
    a := public.website_live_autopay(r.id);
    if a.status in ('authenticated', 'active', 'pending') then
      -- after the last day the plan has four more days while the bank tries; the auto pay messages say what happens
      continue when not r.before;
      v_key := 'auto ' || r.plan_expires_at::date;
      continue when r.plan_reminder is not distinct from v_key;
      perform public.create_user_notification(r.user_id, 'vendor', 'Auto pay takes your plan soon',
        format('Your bank pays Rs %s on %s. Please keep enough money in your account.', trim_scale(round(a.amount_paise / 100.0, 2)), to_char(coalesce(a.next_charge_at, r.plan_expires_at) at time zone 'Asia/Kolkata', 'DD Mon')),
        jsonb_build_object('type', 'website_plan', 'storefront_id', r.id, 'expires_at', r.plan_expires_at));
      update public.vendor_storefronts set plan_reminder = v_key where id = r.id;
      n := n + 1;
      continue;
    end if;
    v_key := case when r.before then 'soon ' else 'ended ' end || r.plan_expires_at::date;
    continue when r.plan_reminder is not distinct from v_key;
    perform public.create_user_notification(r.user_id, 'vendor',
      case when r.before then 'Your website plan ends soon' else 'Your website plan has ended' end,
      case when r.before then format('Your plan ends on %s. Renew now: the days left are added.', to_char(r.plan_expires_at at time zone 'Asia/Kolkata', 'DD Mon'))
           else format('The website is still on, but every order now has a %s%% fee and your own domain does not open. Renew the plan.', trim_scale((public.website_settings(r.city_id)).commission_percent)) end,
      jsonb_build_object('type', 'website_plan', 'storefront_id', r.id, 'expires_at', r.plan_expires_at));
    update public.vendor_storefronts set plan_reminder = v_key where id = r.id;
    n := n + 1;
  end loop;
  return n;
end $$;

-- ---------------------------------------------------------------- 5. what the vendor app shows
create or replace function public.website_tiers_json(st public.vendor_storefronts) returns jsonb language sql stable security definer set search_path to '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('tier', t.tier, 'name', t.name, 'blurb', t.blurb, 'features', to_jsonb(t.features),
           'price', case when t.tier = 'free' then 0 else p.price end,
           'commission_percent', case when t.tier = 'free' then s.commission_percent else least(coalesce(t.commission_percent, 0), s.commission_percent) end,
         'ai_credits', case t.tier when 'free' then s.ai_free_uses when 'growth' then s.ai_plan_uses else s.ai_pro_uses end,
         'welcome_credits', case when t.tier = 'free' then s.ai_welcome_credits else 0 end,
         'on_sale', t.tier = 'free' or p.price is not null,
         'current', t.tier = public.website_tier(st),
         -- crossed out next to the price per month: the regular price during an offer, or the strike price of the admin
         'strike_price', case when o.id is not null then greatest(t.strike_price, p.price) when t.strike_price > p.price then t.strike_price end,
         'offer', case when o.id is not null then jsonb_build_object('id', o.id, 'label', o.label, 'price', o.price, 'ends_at', o.ends_at, 'months_left', q1.months_left, 'new_only', o.new_only,
                    'off_percent', floor((1 - o.price / greatest(t.strike_price, p.price)) * 100)::integer) end,
         'quotes', case when p.price is not null then (select jsonb_agg(jsonb_build_object('months', m, 'amount', q.paise / 100.0, 'regular', q.regular_paise / 100.0, 'renew', q.renew_paise / 100.0,
                    'offer_months', q.offer_months, 'autopay', q.renew_paise <= 1500000) order by m) from unnest(array[1, 3, 6, 12]) m cross join lateral public.website_plan_quote(st, t.tier, m) q) end)
         order by t.sort), '[]'::jsonb)
    from public.website_plan_tiers t cross join lateral (select * from public.website_settings_of(st)) s
    cross join lateral (select case when t.tier <> 'free' then public.website_tier_price(st, t.tier) end as price) p
    left join lateral public.website_plan_quote(st, t.tier, 1) q1 on t.tier <> 'free'
    left join public.website_plan_offers o on o.id = q1.offer_id
$$;

create or replace function public.vendor_get_website_plan() returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare vid uuid := public.current_vendor_id(); st public.vendor_storefronts; s public.website_channel_settings; v_wallet numeric; v_month record; a public.website_autopays; f public.website_autopays;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  select * into st from public.vendor_storefronts where vendor_id = vid;
  s := public.website_settings((select v.city_id from public.vendors v where v.id = vid));
  v_wallet := public.vendor_wallet_available(vid);
  a := public.website_live_autopay(st.id);
  -- the last one the bank could not pay: said until the shop pays again
  select x.* into f from public.website_autopays x where a.id is null and x.storefront_id = st.id and x.end_reason = 'failed' and x.ended_at > now() - interval '30 days'
     and not exists (select 1 from public.website_payments p where p.storefront_id = st.id and p.kind = 'plan' and p.status = 'paid' and p.paid_at > x.ended_at) order by x.ended_at desc limit 1;
  select count(*) as orders, coalesce(sum(o.subtotal), 0) as sales into v_month from public.orders o
   where o.vendor_id = vid and o.channel = 'website' and o.status = 'delivered' and o.created_at > now() - interval '30 days';
  return jsonb_build_object(
    'has_website', st.id is not null,
    'features', case when st.id is not null then public.website_features(st) end,
    'on_sale', s.subscription_plan_enabled and st.id is not null and not coalesce(st.free_access, false) and public.website_tier_price(st, 'growth') is not null,
    'price', coalesce(public.website_tier_price(st, 'growth'), s.subscription_price), 'commission_percent', s.commission_percent,
    'months', jsonb_build_array(1, 3, 6, 12),
    'tiers', case when st.id is not null then public.website_tiers_json(st) end,
    'server_time', now(),
    'autopay_available', public.website_autopay_on() and st.id is not null and not coalesce(st.free_access, false),
    'autopay', case when a.id is not null then jsonb_build_object('id', a.id, 'tier', a.tier, 'tier_name', (select t.name from public.website_plan_tiers t where t.tier = a.tier), 'months', a.months,
                 'amount', a.amount_paise / 100.0, 'status', a.status, 'next_on', to_char(a.next_charge_at at time zone 'Asia/Kolkata', 'YYYY-MM-DD')) end,
    'autopay_failed', case when f.id is not null then jsonb_build_object('tier', f.tier, 'tier_name', (select t.name from public.website_plan_tiers t where t.tier = f.tier), 'amount', f.amount_paise / 100.0) end,
    -- opened but never answered: the app asks the server about it once
    'autopay_open_id', (select x.id from public.website_autopays x where a.id is null and x.storefront_id = st.id and x.status = 'created' and not x.cancel_wanted and x.razorpay_subscription_id is not null
                          and x.created_at > now() - interval '1 day' order by x.created_at desc limit 1),
    'feature_labels', (select jsonb_object_agg(fl.key, fl.label) from public.website_feature_list() fl),
    'wallet_available', round(v_wallet, 2),
    'pending_payment_id', (select p.id from public.website_payments p where p.vendor_id = vid and p.method = 'razorpay' and p.status = 'created'
                              and p.razorpay_order_id is not null and p.created_at > now() - interval '2 days' order by p.created_at desc limit 1),
    'ai', case when st.id is not null then public.website_ai_left(st) end,
    'wa', case when st.id is not null then public.website_wa_json(st) end,
    'recharge', jsonb_build_object('min', 50, 'max', 10000), 'payment_fee_percent', s.online_fee_percent,
    'orders_30d', v_month.orders, 'sales_30d', v_month.sales,
    'commission_would_be_30d', round(v_month.sales * s.commission_percent / 100, 2),
    'payments', coalesce((select jsonb_agg(jsonb_build_object('id', p.id, 'kind', p.kind, 'months', p.months, 'credits', p.credits, 'amount', p.amount_paise / 100.0, 'tier', p.tier,
                                  'method', p.method, 'status', p.status, 'paid_at', p.paid_at, 'paid_on', to_char(p.paid_at at time zone 'Asia/Kolkata', 'YYYY-MM-DD'), 'period_end', p.period_end) order by p.paid_at desc)
        from (select * from public.website_payments x where x.vendor_id = vid and x.status in ('paid', 'refunded') order by x.paid_at desc limit 24) p), '[]'::jsonb));
end $$;

-- ---------------------------------------------------------------- 6. the super admin
create or replace function public.website_offer_state(o public.website_plan_offers) returns text language sql stable set search_path to '' as $$
  select case when o.stopped_at is not null then 'stopped' when o.ends_at <= now() then 'ended' when o.starts_at > now() then 'scheduled' else 'live' end
$$;

create or replace function public.admin_list_plan_tiers() returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  if not public.is_super_admin() then raise exception 'Not allowed'; end if;
  return jsonb_build_object(
    'tiers', coalesce((select jsonb_agg(to_jsonb(t) - 'updated_by' order by t.sort) from public.website_plan_tiers t), '[]'::jsonb),
    'features', (select jsonb_agg(jsonb_build_object('key', f.key, 'label', f.label, 'area', f.area)) from public.website_feature_list() f),
    'websites', (select jsonb_object_agg(x.tier, x.n) from (select public.website_tier(s) as tier, count(*) as n from public.vendor_storefronts s group by 1) x),
    'growth_price', (public.website_settings(null)).subscription_price,
    'server_time', now(),
    'offers', coalesce((select jsonb_agg(to_jsonb(o) - 'created_by' || jsonb_build_object('state', public.website_offer_state(o), 'shops', coalesce(u.shops, 0), 'sales', coalesce(u.sales, 0),
                  'autopays', (select count(*) from public.website_autopays a where a.offer_id = o.id and a.status in ('authenticated', 'active', 'pending', 'paused') and not a.cancel_wanted)) order by o.created_at desc)
        from (select * from public.website_plan_offers order by created_at desc limit 30) o
        left join lateral (select count(distinct p.vendor_id) as shops, sum(p.amount_paise) / 100.0 as sales from public.website_payments p where p.offer_id = o.id and p.status = 'paid') u on true), '[]'::jsonb),
    'autopay', jsonb_build_object('on', public.website_autopay_on(),
        'live', (select count(*) from public.website_autopays a where a.status in ('authenticated', 'active', 'pending', 'paused') and not a.cancel_wanted),
        'per_month', (select coalesce(round(sum(a.amount_paise / 100.0 / a.months), 2), 0) from public.website_autopays a where a.status in ('authenticated', 'active', 'pending') and not a.cancel_wanted),
        'waiting', (select count(*) from public.website_autopays a where a.status = 'pending' and not a.cancel_wanted),
        'failed_30d', (select count(*) from public.website_autopays a where a.end_reason = 'failed' and a.ended_at > now() - interval '30 days')));
end $$;

create or replace function public.admin_save_plan_tier(p jsonb) returns jsonb language plpgsql security definer set search_path to '' as $$
declare v_tier text := p->>'tier'; v_features text[]; t public.website_plan_tiers;
begin
  if not public.is_super_admin() then raise exception 'Not allowed'; end if;
  if not exists (select 1 from public.website_plan_tiers where tier = v_tier) then raise exception 'Plan not found.'; end if;
  if p ? 'features' then
    select coalesce(array_agg(distinct x), '{}') into v_features from jsonb_array_elements_text(p->'features') x;
    if exists (select 1 from unnest(v_features) k where k not in (select f.key from public.website_feature_list() f)) then raise exception 'Unknown feature.'; end if;
    -- a website never loses its own page or its orders
    if not (v_features @> array['website', 'products', 'orders']) then raise exception 'Website, products and orders stay in every plan.'; end if;
  end if;
  if v_tier = 'free' and coalesce((p->>'monthly_price')::numeric, 0) > 0 then raise exception 'The Free plan has no price.'; end if;
  if v_tier = 'free' and p ? 'features' and v_features && array['custom_domain', 'hide_badge'] then
    raise exception 'Your own domain and removing the badge stay in paid plans only.';
  end if;
  if p ? 'commission_percent' and (p->>'commission_percent')::numeric not between 0 and 50 then raise exception 'Keep the website order fee between 0 and 50 percent.'; end if;
  update public.website_plan_tiers set
    commission_percent = case when v_tier = 'free' then null else coalesce((p->>'commission_percent')::numeric, commission_percent) end,
    name = coalesce(nullif(btrim(p->>'name'), ''), name), blurb = case when p ? 'blurb' then nullif(btrim(p->>'blurb'), '') else blurb end,
    monthly_price = case when p ? 'monthly_price' then nullif((p->>'monthly_price')::numeric, 0) else monthly_price end,
    strike_price = case when v_tier = 'free' then null when p ? 'strike_price' then nullif((p->>'strike_price')::numeric, 0) else strike_price end,
    on_sale = case when v_tier = 'free' then true else coalesce((p->>'on_sale')::boolean, on_sale) end,
    features = coalesce(v_features, features), updated_at = now(), updated_by = auth.uid()
   where tier = v_tier returning * into t;
  if v_tier in ('pro', 'enterprise') and t.on_sale and t.monthly_price is null then
    raise exception 'Enter a price before you turn the plan on.';
  end if;
  if t.strike_price is not null and t.strike_price <= coalesce(t.monthly_price, case when v_tier = 'growth' then (public.website_settings(null)).subscription_price end, 0) then
    raise exception 'The strike price must be higher than the price.';
  end if;
  return public.admin_list_plan_tiers();
exception when invalid_text_representation or numeric_value_out_of_range then raise exception 'Enter a correct price.';
  when check_violation then raise exception 'The price can be Rs 1 to Rs 100000.';
end $$;

-- a new offer (no id) or a change of one. Price and months of an offer somebody already used stay as they are.
create or replace function public.admin_save_plan_offer(p jsonb) returns jsonb language plpgsql security definer set search_path to '' as $$
declare v_id uuid := nullif(p->>'id', '')::uuid; o public.website_plan_offers; n public.website_plan_offers; v_price numeric; x public.website_plan_offers;
begin
  if not public.is_super_admin() then raise exception 'Not allowed'; end if;
  perform pg_advisory_xact_lock(hashtext('website_plan_offers'));
  if v_id is not null then
    select * into o from public.website_plan_offers where id = v_id for update;
    if o.id is null then raise exception 'Offer not found.'; end if;
    if public.website_offer_state(o) in ('stopped', 'ended') then raise exception 'This offer is over. Make a new one.'; end if;
  end if;
  n.tier := coalesce(o.tier, p->>'tier');
  if n.tier is null or n.tier not in ('growth', 'pro', 'enterprise') then raise exception 'Choose the Growth, Pro or Enterprise plan.'; end if;
  n.label := left(coalesce(nullif(btrim(p->>'label'), ''), 'Special offer'), 30);
  n.price := round((p->>'price')::numeric, 2);
  n.starts_at := case when nullif(p->>'starts_at', '') is null then coalesce(o.starts_at, now()) else (p->>'starts_at')::timestamptz end;
  n.ends_at := nullif(p->>'ends_at', '')::timestamptz;
  n.offer_months := nullif(p->>'offer_months', '')::integer;
  n.new_only := coalesce((p->>'new_only')::boolean, false);
  select coalesce(t.monthly_price, case when t.tier = 'growth' then (public.website_settings(null)).subscription_price end) into v_price from public.website_plan_tiers t where t.tier = n.tier;
  if v_price is null then raise exception 'Enter the normal price of this plan first.'; end if;
  if n.price is null or n.price < 1 then raise exception 'Enter the offer price.'; end if;
  if n.price >= v_price then raise exception 'The offer price must be lower than the normal price (Rs %).', trim_scale(v_price); end if;
  if n.offer_months is not null and n.offer_months not between 1 and 12 then raise exception 'The offer can be for 1 to 12 months.'; end if;
  if n.ends_at is not null and n.ends_at <= n.starts_at then raise exception 'The end must be after the start.'; end if;
  if n.ends_at is not null and n.ends_at <= now() then raise exception 'The end time is already over.'; end if;
  select * into x from public.website_plan_offers y where y.tier = n.tier and y.id is distinct from v_id and y.stopped_at is null and (y.ends_at is null or y.ends_at > now())
     and tstzrange(y.starts_at, y.ends_at) && tstzrange(n.starts_at, n.ends_at) limit 1;
  if x.id is not null then raise exception 'The offer "%" runs at the same time. Stop it first or choose other dates.', x.label; end if;
  if v_id is null then
    insert into public.website_plan_offers(tier, label, price, starts_at, ends_at, offer_months, new_only, created_by) values (n.tier, n.label, n.price, n.starts_at, n.ends_at, n.offer_months, n.new_only, auth.uid());
  else
    if (n.price, n.offer_months) is distinct from (o.price, o.offer_months) and exists (select 1 from public.website_payments where offer_id = v_id and status in ('paid', 'refunded')) then
      raise exception 'Shops already used this offer, so its price and months stay. Stop it and make a new one.';
    end if;
    update public.website_plan_offers set label = n.label, price = n.price, starts_at = n.starts_at, ends_at = n.ends_at, offer_months = n.offer_months, new_only = n.new_only, updated_at = now() where id = v_id;
  end if;
  return public.admin_list_plan_tiers();
exception when invalid_text_representation or numeric_value_out_of_range or datetime_field_overflow or invalid_datetime_format then raise exception 'Enter correct numbers and dates.';
  when check_violation then raise exception 'The price can be Rs 1 to Rs 100000 and the name 2 to 30 letters.';
end $$;

create or replace function public.admin_stop_plan_offer(p_id uuid) returns jsonb language plpgsql security definer set search_path to '' as $$
begin
  if not public.is_super_admin() then raise exception 'Not allowed'; end if;
  update public.website_plan_offers set stopped_at = now(), updated_at = now() where id = p_id and stopped_at is null and (ends_at is null or ends_at > now());
  if not found then raise exception 'This offer is already over.'; end if;
  return public.admin_list_plan_tiers();
end $$;

-- shops see the auto pay choice only after this is on (first: the server functions and the webhook events of Razorpay)
create or replace function public.admin_set_website_autopay(p_on boolean) returns jsonb language plpgsql security definer set search_path to '' as $$
begin
  if not public.is_super_admin() then raise exception 'Not allowed'; end if;
  insert into public.app_settings(key, value, updated_by) values ('website_autopay', to_jsonb(coalesce(p_on, false)), auth.uid())
    on conflict (key) do update set value = excluded.value, updated_at = now(), updated_by = excluded.updated_by;
  return public.admin_list_plan_tiers();
end $$;

create or replace function public.admin_refund_website_payment(p_id uuid, p_reason text) returns jsonb language plpgsql security definer set search_path to '' as $$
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
  if pay.kind = 'wa_credits' then
    update public.vendor_storefronts set wa_credits = wa_credits - pay.credits where id = pay.storefront_id and wa_credits >= pay.credits;
    if not found then raise exception 'Some of these messages are already used, so this payment cannot be returned'; end if;
  end if;
  update public.website_payments set status = 'refunded', refunded_at = now(), note = left(trim(p_reason), 200) where id = pay.id;
  if pay.amount_paise > 0 then
    insert into public.vendor_wallet_transactions(vendor_id, type, amount, description)
    values (pay.vendor_id, 'adjustment', round(pay.amount_paise / 100.0, 2), format('Website payment returned: Rs %s. %s', trim_scale(round(pay.amount_paise / 100.0, 2)), left(trim(p_reason), 120)));
  end if;
  if pay.kind = 'plan' then
    update public.vendor_storefronts set plan_expires_at = plan_expires_at - (pay.period_end - pay.period_start) where id = pay.storefront_id and plan_expires_at is not null;
    -- the money went back: the bank must not pay again next month
    update public.website_autopays set cancel_wanted = true, end_reason = 'refunded', updated_at = now()
     where storefront_id = pay.storefront_id and (id = pay.autopay_id or tier = pay.tier) and status in ('authenticated', 'active', 'pending', 'paused') and not cancel_wanted;
  end if;
  select user_id into v_user from public.vendors where id = pay.vendor_id;
  if v_user is not null then
    perform public.create_user_notification(v_user, 'vendor', 'Your website payment was refunded',
      format('Rs %s is back in your wallet. Reason: %s', trim_scale(round(pay.amount_paise / 100.0, 2)), left(trim(p_reason), 120)), jsonb_build_object('type', 'website_plan'));
  end if;
  return jsonb_build_object('ok', true, 'refunded', pay.amount_paise / 100.0);
end $$;

-- ---------------------------------------------------------------- 7. who may call what
do $$
declare f record;
begin
  for f in select p.oid::regprocedure as sig, p.proname from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname in (
      'website_autopay_on', 'website_live_autopay', 'website_plan_quote', 'website_payment_terms', 'website_payment_prepare', 'website_plan_active', 'website_features', 'website_payment_apply', 'website_payment_error',
      'website_autopay_prepare', 'website_autopay_set_plan', 'website_autopay_set_subscription', 'website_autopay_get', 'website_autopay_accept', 'website_autopay_charged', 'website_autopay_event', 'website_autopay_stop',
      'website_autopay_work', 'website_autopay_tried', 'website_autopay_sweep', 'website_plan_reminders', 'website_tiers_json', 'website_offer_state',
      'vendor_pay_website_from_wallet', 'vendor_get_website_plan', 'admin_list_plan_tiers', 'admin_save_plan_tier', 'admin_save_plan_offer', 'admin_stop_plan_offer', 'admin_set_website_autopay', 'admin_refund_website_payment') loop
    execute format('revoke all on function %s from public, anon, authenticated', f.sig);
    execute format('grant execute on function %s to service_role', f.sig);
    if f.proname like 'admin\_%' or f.proname like 'vendor\_%' then execute format('grant execute on function %s to authenticated', f.sig); end if;
  end loop;
end $$;

notify pgrst, 'reload schema';
commit;
