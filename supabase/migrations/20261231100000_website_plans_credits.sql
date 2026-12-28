-- Website plans and recharge packs, so that Sndmart never pays from its own pocket:
--   Free Rs 0, Growth Rs 499, Pro Rs 999 (Enterprise stays "coming soon").
--   Website orders: Free = the city's fee (5%), Growth 2%, Pro 0%. Orders in the Sndmart app keep their own commission: nothing here touches it.
--   Website orders paid online also carry the payment gateway's fee (2.36%), so a 0% plan is not a loss.
--   AI: every use has a price in credits (text 1, design 5, photo 5, one answer to a customer 1 ...). A few credits come with the plan;
--   everybody can recharge with a pack or with any amount in rupees.
--   WhatsApp offers: the same packs, one credit = one message. A message that does not go out gives its credit back.
--   No pack can be saved below: Sndmart's own cost + 30%, after 18% GST and the payment gateway's fee.
begin;

-- ---------------------------------------------------------------- the lowest price that still earns the wanted share
-- What stays of Rs 1 paid by a vendor: 1/1.18 (GST) minus 0.0236 (gateway fee 2% + GST on it).
create or replace function public.website_net_of_rupee()
returns numeric language sql immutable set search_path to '' as $$ select 1 / 1.18 - 0.0236 $$;

create or replace function public.website_min_unit_price(p_cost numeric, p_markup numeric)
returns numeric language sql immutable set search_path to '' as $$
  select round(ceil(p_cost * (1 + p_markup / 100) / public.website_net_of_rupee() * 1000) / 1000, 3)
$$;

create or replace function public.website_default_packs(p_kind text)
returns jsonb language sql immutable set search_path to '' as $$
  select case p_kind
    when 'ai' then '[{"n": 50, "price": 99}, {"n": 100, "price": 179}, {"n": 250, "price": 399}, {"n": 500, "price": 749}, {"n": 1000, "price": 1399}]'::jsonb
    when 'wa' then '[{"n": 50, "price": 79}, {"n": 100, "price": 149}, {"n": 250, "price": 369}, {"n": 500, "price": 719}, {"n": 1000, "price": 1399}]'::jsonb
    when 'ai_costs' then '{"write": 1, "edit": 2, "design": 5, "insights": 2, "translate": 3, "photo": 5, "chat": 1}'::jsonb end
$$;

-- ---------------------------------------------------------------- settings of a city
do $$
begin
  -- first run only: move the old standard numbers to the new ones; numbers an admin chose stay
  if not exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'website_channel_settings' and column_name = 'ai_packs') then
    update public.website_channel_settings set subscription_price = 499, subscription_plan_enabled = true where subscription_price = 999;
    update public.website_channel_settings set ai_free_uses = 0 where ai_free_uses = 5;
    update public.website_channel_settings set ai_plan_uses = 20 where ai_plan_uses = 100;
    -- "0% commission" is now a number of each plan; "automation" is not built yet, so no plan may promise it
    update public.website_plan_tiers set features = array_remove(array_remove(features, 'zero_commission'), 'automation');
    update public.website_plan_tiers set monthly_price = 999, on_sale = true where tier = 'pro' and monthly_price is null;
    update public.website_plan_tiers set blurb = 'GST bills, detailed reports and staff accounts' where tier = 'pro' and blurb like 'Automatic kaam%';
  end if;
end $$;

alter table public.website_channel_settings
  alter column subscription_price set default 499,
  alter column subscription_plan_enabled set default true,
  alter column ai_free_uses set default 0,
  alter column ai_plan_uses set default 20,
  add column if not exists ai_pro_uses integer not null default 60 check (ai_pro_uses between 0 and 5000),
  add column if not exists ai_welcome_credits integer not null default 5 check (ai_welcome_credits between 0 and 100),
  add column if not exists ai_costs jsonb not null default public.website_default_packs('ai_costs'),
  add column if not exists ai_unit_cost numeric not null default 0.85 check (ai_unit_cost > 0 and ai_unit_cost <= 100),
  add column if not exists wa_unit_cost numeric not null default 0.8631 check (wa_unit_cost > 0 and wa_unit_cost <= 100),
  add column if not exists credit_markup_percent numeric not null default 30 check (credit_markup_percent between 0 and 500),
  add column if not exists ai_packs jsonb not null default public.website_default_packs('ai'),
  add column if not exists wa_packs jsonb not null default public.website_default_packs('wa'),
  add column if not exists online_fee_percent numeric not null default 2.36 check (online_fee_percent between 0 and 5),
  drop column if exists ai_credit_price,
  drop column if exists wa_campaign_price;
comment on column public.website_channel_settings.ai_plan_uses is 'AI credits of a Growth website every month';
comment on column public.website_channel_settings.ai_pro_uses is 'AI credits of a Pro (or higher) website every month';
comment on column public.website_channel_settings.ai_free_uses is 'AI credits of a Free website every month';
comment on column public.website_channel_settings.ai_unit_cost is 'Rs that one AI credit costs Sndmart (Google)';
comment on column public.website_channel_settings.wa_unit_cost is 'Rs that one WhatsApp marketing message costs Sndmart (Meta), without GST';
comment on column public.website_channel_settings.online_fee_percent is 'payment gateway fee on website orders paid online, paid by the shop';

-- the fee on website orders of each plan; null = the city's own fee (Free)
alter table public.website_plan_tiers add column if not exists commission_percent numeric check (commission_percent between 0 and 50);
update public.website_plan_tiers set commission_percent = case tier when 'growth' then 2 else 0 end where tier <> 'free' and commission_percent is null;

-- ---------------------------------------------------------------- credits and payments
alter table public.vendor_storefronts add column if not exists wa_credits integer not null default 0 check (wa_credits >= 0);

alter table public.website_payments drop constraint if exists website_payments_kind_check, drop constraint if exists website_payments_kind_fields;
alter table public.website_payments
  add constraint website_payments_kind_check check (kind in ('plan', 'ai_credits', 'wa_credits')),
  add constraint website_payments_kind_fields check ((kind = 'plan' and months is not null and credits is null) or (kind in ('ai_credits', 'wa_credits') and credits is not null and months is null));

alter table public.website_ai_uses drop constraint if exists website_ai_uses_kind_check, drop constraint if exists website_ai_uses_source_check;
alter table public.website_ai_uses
  add constraint website_ai_uses_kind_check check (kind in ('write', 'edit', 'design', 'insights', 'translate', 'photo', 'chat')),
  add constraint website_ai_uses_source_check check (source in ('month', 'credits', 'both')),
  add column if not exists cost integer not null default 1 check (cost between 0 and 100),
  add column if not exists from_credits integer not null default 0,
  add column if not exists tokens_in integer, add column if not exists tokens_out integer, add column if not exists images integer,
  add column if not exists real_cost_paise numeric;
update public.website_ai_uses set from_credits = 1 where source = 'credits' and from_credits = 0;

alter table public.website_ai_chats add column if not exists use_id uuid;

alter table public.website_wa_campaigns
  alter column price set default 0, alter column amount set default 0,
  add column if not exists returned integer not null default 0;
alter table public.wa_outbox
  add column if not exists website_campaign_id uuid references public.website_wa_campaigns(id) on delete set null,
  add column if not exists credit_returned boolean not null default false;
create index if not exists wa_outbox_website_campaign on public.wa_outbox(website_campaign_id) where website_campaign_id is not null;
create index if not exists wa_outbox_website_message on public.wa_outbox(wa_message_id) where website_campaign_id is not null;

update public.api_guard_config set est_cost_paise = 250, updated_at = now() where endpoint = 'website_ai' and est_cost_paise = 20;
update public.api_guard_config set est_cost_paise = 85, updated_at = now() where endpoint = 'website_ai_chat' and est_cost_paise = 5;

create or replace function public.website_settings(p_city_id uuid)
returns public.website_channel_settings language plpgsql stable security definer set search_path to 'public' as $$
declare s public.website_channel_settings;
begin
  select * into s from public.website_channel_settings where city_id = p_city_id;
  if s.city_id is null then
    s.city_id := p_city_id; s.base_km := 5; s.base_charge := 50; s.per_km_after := 10;
    s.wallet_floor := -300; s.wallet_alert_at := -200; s.commission_percent := 5;
    s.subscription_plan_enabled := true; s.subscription_price := 499;
    s.ai_free_uses := 0; s.ai_plan_uses := 20; s.ai_pro_uses := 60; s.ai_welcome_credits := 5; s.ai_chat_daily := 50;
    s.ai_costs := public.website_default_packs('ai_costs');
    s.ai_unit_cost := 0.85; s.wa_unit_cost := 0.8631; s.credit_markup_percent := 30; s.online_fee_percent := 2.36;
    s.ai_packs := public.website_default_packs('ai'); s.wa_packs := public.website_default_packs('wa');
  end if;
  return s;
end $$;

create or replace function public.website_settings_of(st public.vendor_storefronts)
returns public.website_channel_settings language sql stable security definer set search_path to '' as $$
  select public.website_settings((select v.city_id from public.vendors v where v.id = st.vendor_id))
$$;

-- a list of packs: 1 to 6, bigger packs never dearer for one credit, never below the lowest price. Returns what is wrong, or null.
create or replace function public.website_packs_problem(p_packs jsonb, p_min numeric, p_what text)
returns text language plpgsql immutable set search_path to '' as $$
declare e jsonb; v_n integer; v_price numeric; v_last_n integer := 0; v_last_rate numeric; v_rate numeric;
begin
  if jsonb_typeof(p_packs) is distinct from 'array' or jsonb_array_length(p_packs) not between 1 and 6 then return p_what || ': keep 1 to 6 packs.'; end if;
  for e in select x from jsonb_array_elements(p_packs) x loop
    begin
      v_n := (e->>'n')::integer; v_price := (e->>'price')::numeric;
    exception when others then return p_what || ': enter correct pack numbers.'; end;
    if v_n is null or v_price is null or v_n not between 10 and 10000 or v_price not between 1 and 50000 or v_price <> round(v_price, 2) then return p_what || ': a pack can have 10 to 10000 and cost Rs 1 to Rs 50000.'; end if;
    if v_n <= v_last_n then return p_what || ': smaller packs first, bigger ones after.'; end if;
    v_rate := v_price / v_n;
    if v_rate < p_min then return format('%s: the pack of %s must cost at least Rs %s, or Sndmart makes a loss.', p_what, v_n, ceil(p_min * v_n)); end if;
    if v_rate > v_last_rate then return format('%s: the pack of %s cannot have a higher rate than a smaller pack.', p_what, v_n); end if;
    v_last_n := v_n; v_last_rate := v_rate;
  end loop;
  return null;
end $$;

-- how many credits an amount in rupees buys: at the rate of the biggest pack it could pay for (below the smallest pack: the smallest pack's rate)
create or replace function public.website_credits_for_amount(p_packs jsonb, p_rupees integer)
returns integer language sql immutable set search_path to '' as $$
  select floor(p_rupees * (x->>'n')::numeric / (x->>'price')::numeric)::integer
    from jsonb_array_elements(p_packs) with ordinality a(x, i)
   order by ((x->>'price')::numeric <= p_rupees) desc, case when (x->>'price')::numeric <= p_rupees then -i else i end limit 1
$$;

-- ---------------------------------------------------------------- the fee on website orders
create or replace function public.website_effective_commission(st public.vendor_storefronts, p_city_id uuid)
returns numeric language sql stable security definer set search_path to '' as $$
  select case when coalesce(st.free_access, false) then 0::numeric
              -- a paid plan is never dearer than the Free fee of the city
              when public.website_plan_active(st) then least(coalesce((select t.commission_percent from public.website_plan_tiers t where t.tier = coalesce(st.plan_tier, 'growth')), 0),
                                                             (public.website_settings(p_city_id)).commission_percent)
              when st.plan = 'subscription_999' then (public.website_settings(p_city_id)).commission_percent
              else st.website_commission_percent end
$$;

-- ---------------------------------------------------------------- AI credits
create or replace function public.website_ai_cost(s public.website_channel_settings, p_kind text)
returns integer language sql immutable set search_path to '' as $$
  select coalesce((s.ai_costs->>p_kind)::integer, (public.website_default_packs('ai_costs')->>p_kind)::integer, 1)
$$;

create or replace function public.website_ai_left(st public.vendor_storefronts)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare s public.website_channel_settings := public.website_settings_of(st); v_limit integer; v_used integer;
begin
  v_limit := case public.website_tier(st) when 'free' then s.ai_free_uses when 'growth' then s.ai_plan_uses else s.ai_pro_uses end;
  select coalesce(sum(u.cost - u.from_credits), 0) into v_used from public.website_ai_uses u where u.storefront_id = st.id and u.status <> 'returned'
     and u.created_at >= date_trunc('month', now() at time zone 'Asia/Kolkata') at time zone 'Asia/Kolkata';
  return jsonb_build_object('month_limit', v_limit, 'month_left', greatest(v_limit - v_used, 0), 'credits', st.ai_credits,
                            'left', greatest(v_limit - v_used, 0) + st.ai_credits,
                            'costs', public.website_default_packs('ai_costs') || s.ai_costs, 'packs', s.ai_packs);
end $$;

-- takes the credits of one use: this month's first, then the bought ones
create or replace function public.website_ai_spend(p_storefront_id uuid, p_kind text)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare st public.vendor_storefronts; v_left jsonb; v_id uuid; v_cost integer; v_month integer; v_from integer; v_user uuid;
begin
  if p_kind not in ('write', 'edit', 'design', 'insights', 'translate', 'photo', 'chat') then raise exception 'INVALID_REQUEST'; end if;
  perform 1 from public.vendor_storefronts where id = p_storefront_id for update;
  -- a use that never came back (the server stopped) is returned after 10 minutes
  with lost as (update public.website_ai_uses set status = 'returned' where storefront_id = p_storefront_id and status = 'open' and created_at < now() - interval '10 minutes' returning from_credits)
  update public.vendor_storefronts set ai_credits = ai_credits + (select coalesce(sum(from_credits), 0) from lost) where id = p_storefront_id returning * into st;
  v_left := public.website_ai_left(st);
  v_cost := public.website_ai_cost(public.website_settings_of(st), p_kind);
  if (v_left->>'left')::integer < v_cost then return v_left || jsonb_build_object('ok', false, 'cost', v_cost); end if;
  v_month := least((v_left->>'month_left')::integer, v_cost);
  v_from := v_cost - v_month;
  if v_from > 0 then update public.vendor_storefronts set ai_credits = ai_credits - v_from where id = st.id; end if;
  insert into public.website_ai_uses(storefront_id, kind, source, cost, from_credits)
  values (st.id, p_kind, case when v_from = 0 then 'month' when v_month = 0 then 'credits' else 'both' end, v_cost, v_from) returning id into v_id;
  select * into st from public.vendor_storefronts where id = st.id;
  if (v_left->>'left')::integer = v_cost then
    select v.user_id into v_user from public.vendors v where v.id = st.vendor_id;
    if v_user is not null then
      perform public.create_user_notification(v_user, 'vendor', 'AI credits used up', 'Recharge in Website > Plan and AI starts again. Credits you buy never expire.',
                                              jsonb_build_object('type', 'website_ai', 'storefront_id', st.id));
    end if;
  end if;
  return public.website_ai_left(st) || jsonb_build_object('ok', true, 'cost', v_cost, 'use_id', v_id, 'from', case when v_from = 0 then 'month' when v_month = 0 then 'credits' else 'both' end);
end $$;

create or replace function public.website_ai_take(p_user_id uuid, p_kind text)
returns jsonb language plpgsql security definer set search_path to '' as $$
begin
  if p_kind = 'chat' then raise exception 'INVALID_REQUEST'; end if;
  return public.website_ai_spend((public.website_payment_storefront(p_user_id)).id, p_kind);
end $$;

-- Google's price from 1 January 2027 (text $1.50 in / $7.50 out for 1M tokens, one picture $0.039), Rs 95 for a dollar
create or replace function public.website_ai_real_cost(p_in integer, p_out integer, p_images integer)
returns numeric language sql immutable set search_path to '' as $$
  select round((coalesce(p_in, 0) * 1.5 / 1000000 + coalesce(p_out, 0) * 7.5 / 1000000 + coalesce(p_images, 0) * 0.039) * 95 * 100, 2)
$$;

drop function if exists public.website_ai_finish(uuid, boolean);
create or replace function public.website_ai_finish(p_use_id uuid, p_ok boolean, p_usage jsonb default null)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare u public.website_ai_uses; st public.vendor_storefronts;
begin
  select * into u from public.website_ai_uses where id = p_use_id;
  if u.id is null then return null; end if;
  perform 1 from public.vendor_storefronts where id = u.storefront_id for update;
  update public.website_ai_uses set status = case when p_ok then 'done' else 'returned' end where id = u.id and status = 'open';
  if found and not p_ok and u.from_credits > 0 then update public.vendor_storefronts set ai_credits = ai_credits + u.from_credits where id = u.storefront_id; end if;
  -- what the answer really cost, also when it failed: shown to the admin next to the income
  if p_usage is not null then
    begin
      update public.website_ai_uses set tokens_in = (p_usage->>'in')::integer, tokens_out = (p_usage->>'out')::integer, images = (p_usage->>'images')::integer,
             real_cost_paise = public.website_ai_real_cost((p_usage->>'in')::integer, (p_usage->>'out')::integer, (p_usage->>'images')::integer) where id = u.id;
    exception when others then null;
    end;
  end if;
  select * into st from public.vendor_storefronts where id = u.storefront_id;
  return public.website_ai_left(st);
end $$;

-- the AI helper for a website's customers: one answer = credits of the shop
drop function if exists public.website_ai_chat_finish(uuid, boolean);
create or replace function public.website_ai_chat_finish(p_chat_id uuid, p_ok boolean, p_usage jsonb default null)
returns void language plpgsql security definer set search_path to '' as $$
declare v_use uuid;
begin
  select c.use_id into v_use from public.website_ai_chats c where c.id = p_chat_id;
  if p_ok then update public.website_ai_chats set status = 'done' where id = p_chat_id;
  else delete from public.website_ai_chats where id = p_chat_id; end if;
  if v_use is not null then perform public.website_ai_finish(v_use, p_ok, p_usage); end if;
end $$;

create or replace function public.get_storefront_ai_chat(p_storefront_id uuid)
returns boolean language sql stable security definer set search_path to '' as $$
  select coalesce((select st.ai_chat_on and st.status = 'live' and public.website_ai_chat_limit(st) > 0
                          and (public.website_ai_left(st)->>'left')::integer >= public.website_ai_cost(public.website_settings_of(st), 'chat')
                     from public.vendor_storefronts st where st.id = p_storefront_id), false)
$$;

-- ---------------------------------------------------------------- what is for sale
-- p_kind: plan (p_quantity = months), ai_credits / wa_credits (p_quantity = a pack), ai_amount / wa_amount (p_quantity = any rupees from 50 to 10000)
drop function if exists public.website_payment_price(public.vendor_storefronts, text, integer);
drop function if exists public.website_payment_price(public.vendor_storefronts, text, integer, text);
create or replace function public.website_payment_terms(st public.vendor_storefronts, p_kind text, p_quantity integer, p_tier text, out kind text, out units integer, out paise integer)
language plpgsql stable security definer set search_path to '' as $$
declare s public.website_channel_settings := public.website_settings_of(st); v_price numeric; v_packs jsonb;
begin
  if p_kind = 'plan' then
    if coalesce(st.free_access, false) then raise exception 'ALREADY_FREE'; end if;
    if p_tier is null or p_tier not in ('growth', 'pro', 'enterprise') then raise exception 'INVALID_REQUEST'; end if;
    v_price := public.website_tier_price(st, p_tier);
    if v_price is null or v_price <= 0 then raise exception 'PLAN_NOT_AVAILABLE'; end if;
    if p_quantity is null or p_quantity not in (1, 3, 6, 12) then raise exception 'INVALID_REQUEST'; end if;
    kind := 'plan'; units := p_quantity; paise := round(v_price * 100)::integer * p_quantity;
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

-- WhatsApp offers work only when Meta has approved the message text (template vendor_offer)
create or replace function public.website_wa_ready()
returns boolean language sql stable security definer set search_path to '' as $$
  select exists (select 1 from public.wa_notify_templates t where t.key = 'vendor_offer' and t.enabled)
$$;

create or replace function public.website_payment_error(p_code text)
returns text language sql immutable set search_path to '' as $$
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
    else p_code end
$$;

create or replace function public.website_payment_prepare(p_user_id uuid, p_kind text, p_quantity integer default null, p_tier text default 'growth')
returns jsonb language plpgsql security definer set search_path to '' as $$
declare st public.vendor_storefronts; pay public.website_payments; d record; v_tier text := coalesce(nullif(p_tier, ''), 'growth');
begin
  st := public.website_payment_storefront(p_user_id);
  perform 1 from public.vendor_storefronts where id = st.id for update;
  select * into d from public.website_payment_terms(st, p_kind, p_quantity, v_tier);
  if d.kind <> 'plan' then v_tier := 'growth'; end if;
  select * into pay from public.website_payments p where p.storefront_id = st.id and p.kind = d.kind and p.method = 'razorpay' and p.status = 'created'
     and p.amount_paise = d.paise and coalesce(p.months, p.credits) = d.units and p.tier = v_tier
     and p.created_at > now() - interval '30 minutes' order by p.created_at desc limit 1;
  if pay.id is null then
    insert into public.website_payments(storefront_id, vendor_id, kind, months, credits, amount_paise, method, created_by, tier)
    values (st.id, st.vendor_id, d.kind, case when d.kind = 'plan' then d.units end, case when d.kind <> 'plan' then d.units end, d.paise, 'razorpay', p_user_id, v_tier) returning * into pay;
  end if;
  return jsonb_build_object('id', pay.id, 'amount_paise', pay.amount_paise, 'razorpay_order_id', pay.razorpay_order_id, 'status', pay.status, 'credits', pay.credits);
end $$;

create or replace function public.vendor_pay_website_from_wallet(p_kind text, p_quantity integer default null, p_tier text default 'growth')
returns jsonb language plpgsql security definer set search_path to '' as $$
declare st public.vendor_storefronts; pay public.website_payments; d record; v_amount numeric; v_tier text := coalesce(nullif(p_tier, ''), 'growth');
begin
  if auth.uid() is null then raise exception 'Please sign in again.'; end if;
  begin
    st := public.website_payment_storefront(auth.uid());
    select * into d from public.website_payment_terms(st, p_kind, p_quantity, v_tier);
  exception when raise_exception then raise exception '%', public.website_payment_error(sqlerrm); end;
  if d.kind <> 'plan' then v_tier := 'growth'; end if;
  perform 1 from public.vendors where id = st.vendor_id for update;
  if exists (select 1 from public.website_payments p where p.storefront_id = st.id and p.kind = d.kind and p.method = 'wallet' and p.status = 'paid' and p.paid_at > now() - interval '20 seconds') then
    raise exception 'This payment was made just now.';
  end if;
  v_amount := d.paise / 100.0;
  if public.vendor_wallet_available(st.vendor_id) < v_amount then
    raise exception 'You need Rs % in the wallet, it has Rs % now. Please pay by UPI.', trim_scale(round(v_amount, 2)), trim_scale(round(greatest(public.vendor_wallet_available(st.vendor_id), 0), 2));
  end if;
  insert into public.website_payments(storefront_id, vendor_id, kind, months, credits, amount_paise, method, status, paid_at, created_by, tier)
  values (st.id, st.vendor_id, d.kind, case when d.kind = 'plan' then d.units end, case when d.kind <> 'plan' then d.units end, d.paise, 'wallet', 'paid', now(), auth.uid(), v_tier) returning * into pay;
  insert into public.vendor_wallet_transactions(vendor_id, type, amount, description)
  values (st.vendor_id, 'website_fee', round(v_amount, 2),
          case d.kind when 'plan' then format('Website %s plan, %s month(s): Rs %s', (select t.name from public.website_plan_tiers t where t.tier = v_tier), d.units, trim_scale(round(v_amount, 2)))
                      when 'wa_credits' then format('WhatsApp messages, %s: Rs %s', d.units, trim_scale(round(v_amount, 2)))
                      else format('Website AI credits, %s: Rs %s', d.units, trim_scale(round(v_amount, 2))) end);
  perform public.website_payment_apply(pay.id);
  return public.vendor_get_website_plan();
end $$;

-- ---------------------------------------------------------------- WhatsApp offers, paid with message credits
create or replace function public.website_wa_json(st public.vendor_storefronts)
returns jsonb language sql stable security definer set search_path to '' as $$
  select jsonb_build_object('allowed', public.website_has_feature(st, 'whatsapp_campaigns'), 'plan_name', public.website_feature_tier_name('whatsapp_campaigns'),
                            'ready', public.website_wa_ready(), 'credits', st.wa_credits, 'packs', (public.website_settings_of(st)).wa_packs)
$$;

create or replace function public.vendor_get_whatsapp_campaigns()
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare vid uuid := public.current_vendor_id(); st public.vendor_storefronts;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  select * into st from public.vendor_storefronts where vendor_id = vid;
  if st.id is null then raise exception 'Create your website first.'; end if;
  return public.website_wa_json(st) || jsonb_build_object(
    'audience', (select count(*) from public.website_wa_audience(vid)), 'wallet', round(public.vendor_wallet_available(vid), 2),
    'next_at', (select max(c.created_at) + interval '3 days' from public.website_wa_campaigns c where c.storefront_id = st.id having max(c.created_at) > now() - interval '3 days'),
    'history', coalesce((select jsonb_agg(jsonb_build_object('offer', c.offer, 'recipients', c.recipients, 'returned', c.returned, 'at', c.created_at) order by c.created_at desc)
                           from (select * from public.website_wa_campaigns x where x.storefront_id = st.id order by x.created_at desc limit 10) c), '[]'::jsonb));
end $$;

create or replace function public.vendor_send_whatsapp_campaign(p_offer text, p_expected integer)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare vid uuid := public.current_vendor_id(); st public.vendor_storefronts; v public.vendors;
        v_offer text := nullif(btrim(regexp_replace(regexp_replace(coalesce(p_offer, ''), '[<>*_~]', '', 'g'), '\s+', ' ', 'g')), '');
        v_n integer; v_id uuid; v_url text;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  select * into st from public.vendor_storefronts where vendor_id = vid for update;
  if st.id is null then raise exception 'Create your website first.'; end if;
  perform public.website_need_feature(st, 'whatsapp_campaigns');
  if st.status <> 'live' then raise exception 'The website must be live.'; end if;
  select * into v from public.vendors where id = vid;
  if not public.website_wa_ready() then raise exception 'WhatsApp campaigns have not started yet.'; end if;
  if v_offer is null or length(v_offer) > 120 then raise exception 'The offer must have 1 to 120 characters.'; end if;
  if v_offer ~* '(https?://|www\.|\.com|\.in\b)' then raise exception 'Do not put a link in the offer: your website link is added to the message by itself.'; end if;
  if exists (select 1 from public.website_wa_campaigns c where c.storefront_id = st.id and c.created_at > now() - interval '3 days') then
    raise exception 'One campaign every 3 days. Customers block you if they get too many messages.';
  end if;
  select count(*) into v_n from public.website_wa_audience(vid);
  v_n := least(v_n, 1000);
  if v_n = 0 then raise exception 'No customer has said yes to WhatsApp offers yet.'; end if;
  if v_n is distinct from p_expected then raise exception 'The number of customers has changed (now %). Please check again and send.', v_n; end if;
  if st.wa_credits < v_n then raise exception 'You need % WhatsApp messages and have %. Recharge first.', v_n, st.wa_credits; end if;
  v_url := public.website_public_url(st);
  update public.vendor_storefronts set wa_credits = wa_credits - v_n where id = st.id;
  insert into public.website_wa_campaigns(storefront_id, offer, recipients, created_by) values (st.id, v_offer, v_n, auth.uid()) returning id into v_id;
  insert into public.wa_outbox(kind, phone, template_key, params, status, website_campaign_id)
  select 'template', a.phone, 'vendor_offer', jsonb_build_array(left(v.name, 60), v_offer, v_url), 'pending', v_id
    from (select phone from public.website_wa_audience(vid) order by phone limit 1000) a;
  perform public.website_wa_dispatch();
  return public.vendor_get_whatsapp_campaigns() || jsonb_build_object('sent_to', v_n);
end $$;

-- a message that did not go out gives its credit back, once
create or replace function public.website_wa_return(p_outbox_id uuid)
returns void language plpgsql security definer set search_path to '' as $$
declare v_campaign uuid;
begin
  update public.wa_outbox set credit_returned = true where id = p_outbox_id and website_campaign_id is not null and not credit_returned returning website_campaign_id into v_campaign;
  if v_campaign is null then return; end if;
  update public.website_wa_campaigns set returned = returned + 1 where id = v_campaign;
  update public.vendor_storefronts s set wa_credits = s.wa_credits + 1 from public.website_wa_campaigns c where c.id = v_campaign and s.id = c.storefront_id;
end $$;

create or replace function public.trg_website_wa_outbox()
returns trigger language plpgsql security definer set search_path to '' as $$
begin
  perform public.website_wa_return(new.id);
  return null;
exception when others then
  raise warning 'website WhatsApp credit not returned: %', sqlstate;
  return null;
end $$;
drop trigger if exists website_wa_outbox_failed on public.wa_outbox;
create trigger website_wa_outbox_failed after update of status on public.wa_outbox for each row
  when (new.website_campaign_id is not null and new.status in ('failed', 'skipped') and old.status is distinct from new.status) execute function public.trg_website_wa_outbox();

-- WhatsApp accepted the message and could not deliver it: Meta does not charge it, so the credit goes back
create or replace function public.trg_website_wa_event()
returns trigger language plpgsql security definer set search_path to '' as $$
declare v_id uuid;
begin
  select o.id into v_id from public.wa_outbox o where o.wa_message_id = new.wa_message_id and o.website_campaign_id is not null limit 1;
  if v_id is not null then perform public.website_wa_return(v_id); end if;
  return null;
exception when others then
  raise warning 'website WhatsApp credit not returned: %', sqlstate;
  return null;
end $$;
drop trigger if exists website_wa_event_failed on public.whatsapp_events;
create trigger website_wa_event_failed after insert on public.whatsapp_events for each row
  when (new.status = 'failed' and new.wa_message_id is not null) execute function public.trg_website_wa_event();

-- a customer who says STOP after a campaign was queued does not get it any more
create or replace function public.trg_website_wa_optout()
returns trigger language plpgsql security definer set search_path to '' as $$
begin
  update public.wa_outbox set status = 'skipped', error = 'opted out'
   where website_campaign_id is not null and status = 'pending' and public.wa_digits(phone) = public.wa_digits(new.phone);
  return null;
exception when others then
  raise warning 'website WhatsApp messages not stopped: %', sqlstate;
  return null;
end $$;
drop trigger if exists website_wa_optout on public.wa_optouts;
create trigger website_wa_optout after insert on public.wa_optouts for each row execute function public.trg_website_wa_optout();

-- the WhatsApp sender takes 20 messages a call: called every minute while messages of a shop's campaign wait
create or replace function public.website_wa_dispatch()
returns boolean language plpgsql security definer set search_path to '' as $$
begin
  if not exists (select 1 from public.wa_outbox o where o.website_campaign_id is not null and o.status = 'pending' and o.run_after <= now()) then return false; end if;
  perform net.http_post(url := 'https://zennmoughfhennwgecgo.supabase.co/functions/v1/whatsapp-notify', headers := public.internal_push_headers(), body := '{}'::jsonb);
  return true;
exception when others then
  raise warning 'website_wa_dispatch: %', sqlstate;
  return false;
end $$;
select cron.schedule('website-wa-dispatch', '* * * * *', 'select public.website_wa_dispatch()');

-- ---------------------------------------------------------------- the admin's settings
drop function if exists public.admin_get_website_extras(uuid);
drop function if exists public.admin_save_website_extras(uuid, integer, numeric);

-- the settings, the lowest prices they allow, and what the AI really cost in the last 30 days
create or replace function public.admin_get_website_settings(p_city_id uuid)
returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
declare s public.website_channel_settings; v_real numeric; v_charged integer; v_uses integer;
begin
  if p_city_id is null or not (public.is_super_admin() or public.is_city_admin_for(p_city_id)) then raise exception 'Not allowed'; end if;
  s := public.website_settings(p_city_id);
  select sum(u.real_cost_paise) / 100, sum(u.cost) filter (where u.status = 'done'), count(*) into v_real, v_charged, v_uses
    from public.website_ai_uses u join public.vendor_storefronts st on st.id = u.storefront_id join public.vendors v on v.id = st.vendor_id
   where v.city_id = p_city_id and u.real_cost_paise is not null and u.created_at > now() - interval '30 days';
  return to_jsonb(s) || jsonb_build_object(
    'ai_min_price', public.website_min_unit_price(s.ai_unit_cost, s.credit_markup_percent),
    'wa_min_price', public.website_min_unit_price(s.wa_unit_cost, s.credit_markup_percent),
    'net_of_rupee', round(public.website_net_of_rupee(), 4),
    'wa_template_ready', public.website_wa_ready(),
    'pro_price', (select t.monthly_price from public.website_plan_tiers t where t.tier = 'pro'),
    'growth_commission', (select t.commission_percent from public.website_plan_tiers t where t.tier = 'growth'),
    'pro_commission', (select t.commission_percent from public.website_plan_tiers t where t.tier = 'pro'),
    'ai_real', jsonb_build_object('uses', v_uses, 'credits', coalesce(v_charged, 0), 'cost', round(coalesce(v_real, 0), 2),
                                  'per_credit', case when v_charged > 0 then round(v_real / v_charged, 3) end));
end $$;

create or replace function public.admin_save_website_settings(p_city_id uuid, p jsonb)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare cur public.website_channel_settings; nxt public.website_channel_settings; problem text; r record; v_pro numeric;
begin
  if p_city_id is null or not (public.is_super_admin() or public.is_city_admin_for(p_city_id)) then raise exception 'Not allowed'; end if;
  cur := public.website_settings(p_city_id);
  begin
    nxt := jsonb_populate_record(cur, jsonb_strip_nulls(p) - array['city_id', 'updated_at', 'updated_by']);
  exception when invalid_text_representation or numeric_value_out_of_range then raise exception 'Enter correct numbers.';
  end;
  if nxt.base_km < 0 or nxt.base_km > 50 then raise exception 'Keep the base km between 0 and 50'; end if;
  if nxt.base_charge < 0 or nxt.base_charge > 1000 then raise exception 'Keep the base charge between 0 and 1000'; end if;
  if nxt.per_km_after < 0 or nxt.per_km_after > 200 then raise exception 'Keep the per km charge between 0 and 200'; end if;
  if nxt.commission_percent < 0 or nxt.commission_percent > 50 then raise exception 'Keep the commission between 0 and 50 percent'; end if;
  if nxt.wallet_floor > 0 or nxt.wallet_floor < -100000 then raise exception 'The lowest wallet balance must be 0 or a minus amount'; end if;
  if nxt.wallet_alert_at > 0 or nxt.wallet_alert_at < nxt.wallet_floor then raise exception 'Keep the warning balance between the wallet limit and 0'; end if;
  if nxt.subscription_price < 1 or nxt.subscription_price > 100000 then raise exception 'Keep the Growth plan price between Rs 1 and Rs 100000'; end if;
  if nxt.online_fee_percent not between 0 and 5 then raise exception 'Keep the payment fee between 0 and 5 percent'; end if;
  -- what costs Sndmart money is the super admin's: costs, packs, free credits, the payment fee
  if not public.is_super_admin() and (nxt.ai_unit_cost, nxt.wa_unit_cost, nxt.credit_markup_percent, nxt.ai_costs, nxt.ai_packs, nxt.wa_packs, nxt.online_fee_percent,
                                      nxt.ai_welcome_credits, nxt.ai_free_uses, nxt.ai_plan_uses, nxt.ai_pro_uses)
     is distinct from (cur.ai_unit_cost, cur.wa_unit_cost, cur.credit_markup_percent, cur.ai_costs, cur.ai_packs, cur.wa_packs, cur.online_fee_percent,
                       cur.ai_welcome_credits, cur.ai_free_uses, cur.ai_plan_uses, cur.ai_pro_uses) then
    raise exception 'Only the Super Admin can change credits, packs and the payment fee.';
  end if;
  if nxt.ai_chat_daily not between 0 and 5000 then raise exception 'AI helper: 0 to 5000 answers a day'; end if;
  if nxt.ai_welcome_credits not between 0 and 100 then raise exception 'Keep the free credits at the start between 0 and 100'; end if;
  if nxt.ai_free_uses not between 0 and 1000 or nxt.ai_plan_uses not between 0 and 5000 or nxt.ai_pro_uses not between 0 and 5000 then raise exception 'Keep the AI credits between 0 and 5000'; end if;
  if nxt.ai_unit_cost <= 0 or nxt.ai_unit_cost > 100 or nxt.wa_unit_cost <= 0 or nxt.wa_unit_cost > 100 then raise exception 'Sndmart''s cost must be more than Rs 0 and up to Rs 100'; end if;
  if nxt.credit_markup_percent not between 0 and 500 then raise exception 'Keep the profit between 0 and 500 percent'; end if;
  if jsonb_typeof(nxt.ai_costs) is distinct from 'object' then raise exception 'Enter the AI credits correctly.'; end if;
  nxt.ai_costs := cur.ai_costs || nxt.ai_costs;
  for r in select key, value from jsonb_each_text(nxt.ai_costs) loop
    if not (public.website_default_packs('ai_costs') ? r.key) or r.value !~ '^[0-9]{1,2}$' or r.value::integer not between 1 and 50 then raise exception 'Every AI work must cost 1 to 50 credits.'; end if;
  end loop;
  problem := coalesce(public.website_packs_problem(nxt.ai_packs, public.website_min_unit_price(nxt.ai_unit_cost, nxt.credit_markup_percent), 'AI credits'),
                      public.website_packs_problem(nxt.wa_packs, public.website_min_unit_price(nxt.wa_unit_cost, nxt.credit_markup_percent), 'WhatsApp messages'));
  if problem is not null then raise exception '%', problem; end if;
  -- the credits inside a plan may never eat up the plan's price
  if nxt.ai_plan_uses * nxt.ai_unit_cost > nxt.subscription_price * public.website_net_of_rupee() then raise exception 'This many free AI credits on the Growth plan makes a loss. Lower the credits.'; end if;
  select t.monthly_price into v_pro from public.website_plan_tiers t where t.tier = 'pro' and t.on_sale;
  if nxt.ai_pro_uses * nxt.ai_unit_cost > v_pro * public.website_net_of_rupee() then raise exception 'This many free AI credits on the Pro plan makes a loss. Lower the credits.'; end if;
  nxt.updated_at := now(); nxt.updated_by := auth.uid();
  delete from public.website_channel_settings where city_id = p_city_id;
  insert into public.website_channel_settings select (nxt).*;
  return public.admin_get_website_settings(p_city_id);
end $$;

-- ---------------------------------------------------------------- existing functions, changed only where the plans need it

-- only what is built can be promised; the fee on orders is a number of each plan
CREATE OR REPLACE FUNCTION public.website_feature_list()
 RETURNS TABLE(key text, label text, area text)
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO ''
AS $function$
  values
    ('website', 'Your own website and Sndmart subdomain', 'website'), ('templates', 'Designs, colours and fonts', 'website'),
    ('ai_basic', 'AI designer and writer (uses credits)', 'ai'), ('products', 'Products, sizes and stock', 'business'),
    ('orders', 'Orders, delivery and pickup', 'business'), ('coupons', 'Coupons', 'marketing'),
    ('reviews', 'Customer reviews and ratings', 'customers'), ('wishlist', 'Wishlist', 'customers'),
    ('custom_domain', 'Your own domain', 'website'), ('hide_badge', 'Remove the "Made on Sndmart" badge', 'website'),
    ('ai_advanced', 'AI tools (product text, posts, tips)', 'ai'),
    ('ai_chatbot', 'AI answers customers'' questions', 'ai'),
    ('push_offers', 'Offer notifications to customers', 'marketing'), ('ai_photos', 'AI photo background', 'ai'),
    ('whatsapp_campaigns', 'WhatsApp offer campaign', 'marketing'),
    ('flash_sale', 'Flash sale', 'marketing'), ('bundle_offers', 'Buy X get Y offers', 'marketing'),
    ('loyalty', 'Loyalty points', 'marketing'), ('referral', 'Referral program', 'marketing'),
    ('saved_carts', 'Carts left behind', 'marketing'), ('marketing_analytics', 'Marketing report', 'reports'),
    ('gst_invoice', 'GST bill', 'business'), ('advanced_reports', 'Profit-loss and detailed reports', 'reports'),
    ('staff_accounts', 'Staff accounts and permissions', 'business'),
    ('export_data', 'Data export (Excel)', 'growth'), ('integrations', 'Connect other apps', 'growth'),
    ('api_access', 'API access', 'growth'), ('multi_branch', 'Many branches in one account', 'growth'), ('b2b_pricing', 'Wholesale and B2B rates', 'business')
$function$;

CREATE OR REPLACE FUNCTION public.admin_save_plan_tier(p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_tier text := p->>'tier'; v_features text[];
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
    on_sale = case when v_tier = 'free' then true else coalesce((p->>'on_sale')::boolean, on_sale) end,
    features = coalesce(v_features, features), updated_at = now(), updated_by = auth.uid()
   where tier = v_tier;
  if v_tier in ('pro', 'enterprise') and (select t.on_sale and t.monthly_price is null from public.website_plan_tiers t where t.tier = v_tier) then
    raise exception 'Enter a price before you turn the plan on.';
  end if;
  return public.admin_list_plan_tiers();
exception when invalid_text_representation or numeric_value_out_of_range then raise exception 'Enter a correct price.';
  when check_violation then raise exception 'The price can be Rs 1 to Rs 100000.';
end $function$;

CREATE OR REPLACE FUNCTION public.website_tiers_json(st vendor_storefronts)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  select coalesce(jsonb_agg(jsonb_build_object('tier', t.tier, 'name', t.name, 'blurb', t.blurb, 'features', to_jsonb(t.features),
           'price', case when t.tier = 'free' then 0 else public.website_tier_price(st, t.tier) end,
           'commission_percent', case when t.tier = 'free' then s.commission_percent else least(coalesce(t.commission_percent, 0), s.commission_percent) end,
         'ai_credits', case t.tier when 'free' then s.ai_free_uses when 'growth' then s.ai_plan_uses else s.ai_pro_uses end,
         'welcome_credits', case when t.tier = 'free' then s.ai_welcome_credits else 0 end,
         'on_sale', t.tier = 'free' or public.website_tier_price(st, t.tier) is not null,
           'current', t.tier = public.website_tier(st)) order by t.sort), '[]'::jsonb)
    from public.website_plan_tiers t cross join lateral (select * from public.website_settings_of(st)) s
$function$;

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
    'payment_fee_percent', (public.website_settings_of(st)).online_fee_percent,
    'custom_domain', public.website_plan_active(st), 'hide_badge', public.website_plan_active(st),
    'tier', public.website_tier(st),
    'tier_name', (select t.name from public.website_plan_tiers t where t.tier = public.website_tier(st)),
    'keys', coalesce((select to_jsonb(t.features) from public.website_plan_tiers t where t.tier = public.website_tier(st)), '[]'::jsonb))
$function$;

CREATE OR REPLACE FUNCTION public.website_payment_apply(p_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
      perform public.create_user_notification(v.user_id, 'vendor', 'Your website plan is on',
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
  end if;
  select user_id into v_user from public.vendors where id = pay.vendor_id;
  if v_user is not null then
    perform public.create_user_notification(v_user, 'vendor', 'Your website payment was refunded',
      format('Rs %s is back in your wallet. Reason: %s', trim_scale(round(pay.amount_paise / 100.0, 2)), left(trim(p_reason), 120)), jsonb_build_object('type', 'website_plan'));
  end if;
  return jsonb_build_object('ok', true, 'refunded', pay.amount_paise / 100.0);
end $function$;

CREATE OR REPLACE FUNCTION public.admin_set_storefront_plan(p_storefront_id uuid, p_plan text, p_commission_percent numeric DEFAULT NULL::numeric)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare st public.vendor_storefronts; v_city uuid;
begin
  select v.city_id into v_city from public.vendor_storefronts s join public.vendors v on v.id = s.vendor_id where s.id = p_storefront_id;
  if not (public.is_super_admin() or (v_city is not null and public.is_city_admin_for(v_city))) then raise exception 'Not allowed'; end if;
  if p_plan not in ('commission_5', 'subscription_999') then raise exception 'Invalid plan'; end if;
  if p_commission_percent is not null and (p_commission_percent < 0 or p_commission_percent > 50) then raise exception 'Commission must be 0 to 50'; end if;
  perform set_config('sndmart.storefront_admin', 'true', true);
  update public.vendor_storefronts s set plan = p_plan,
         -- given by hand: one month from now, or one more month after the days that are left
         plan_expires_at = case when p_plan = 'subscription_999' then greatest(now(), case when s.plan = 'subscription_999' then coalesce(s.plan_expires_at, now()) else now() end) + interval '1 month' end,
         plan_reminder = null,
         website_commission_percent = case when p_plan = 'subscription_999' then 0
                                           else coalesce(p_commission_percent,
                                                         case when s.plan = 'subscription_999'
                                                              then (public.website_settings((select v.city_id from public.vendors v where v.id = s.vendor_id))).commission_percent
                                                              else s.website_commission_percent end) end
   where s.id = p_storefront_id returning * into st;
  if st.id is null then raise exception 'Website not found'; end if;
  if p_plan = 'subscription_999' then
    insert into public.website_payments(storefront_id, vendor_id, kind, months, amount_paise, method, status, paid_at, period_start, period_end, note, created_by, tier)
    values (st.id, st.vendor_id, 'plan', 1, 0, 'admin', 'paid', now(), st.plan_expires_at - interval '1 month', st.plan_expires_at, 'Given by the super admin', auth.uid(), coalesce(st.plan_tier, 'growth'));
  end if;
  return public.storefront_json(st);
end $function$;

CREATE OR REPLACE FUNCTION public.admin_list_storefronts(p_city_id uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare res jsonb;
begin
  if not (public.is_super_admin() or (p_city_id is not null and public.is_city_admin_for(p_city_id))) then raise exception 'Not allowed'; end if;
  select coalesce(jsonb_agg(r order by r.orders_30d desc, r.vendor_name), '[]'::jsonb) into res from (
    select st.id, st.slug, 'https://' || st.slug || '.' || public.website_base_domain() as url, st.status, st.plan, st.website_commission_percent,
           st.website_discount_percent, st.customer_delivery_fee_mode, st.customer_delivery_fee, st.free_delivery_above,
           st.suspended_reason, st.went_live_at, st.created_at, st.free_access, st.plan_expires_at, public.website_plan_active(st) as plan_active,
           public.website_tier(st) as tier, st.plan_tier, public.website_effective_commission(st, v.city_id) as commission_now, st.ai_credits, st.wa_credits, coalesce(ai.used, 0) as ai_used_30d,
           st.custom_domain, st.domain_status,
           v.id as vendor_id, v.name as vendor_name, v.city_id, ci.name as city_name, public.vendor_wallet_balance(v.id) as wallet_balance,
           public.website_vendor_kind(v) as kind, (select c.name from public.store_categories c where c.id = public.website_category_id(v)) as category,
           coalesce(o.orders_30d, 0) as orders_30d, coalesce(o.sales_30d, 0) as sales_30d,
           coalesce(o.commission_30d, 0) as commission_30d, coalesce(o.delivery_charges_30d, 0) as delivery_charges_30d
      from public.vendor_storefronts st
      join public.vendors v on v.id = st.vendor_id
      left join public.cities ci on ci.id = v.city_id
      left join lateral (
        select count(*) filter (where x.status = 'delivered') orders_30d, sum(x.subtotal) filter (where x.status = 'delivered') sales_30d,
               sum(x.commission_amount) filter (where x.status = 'delivered') commission_30d,
               sum(x.vendor_delivery_charge) filter (where x.status = 'delivered') delivery_charges_30d
          from public.orders x where x.storefront_id = st.id and x.created_at > now() - interval '30 days') o on true
      left join lateral (select sum(u.cost) as used from public.website_ai_uses u where u.storefront_id = st.id and u.status = 'done' and u.created_at > now() - interval '30 days') ai on true
     where p_city_id is null or v.city_id = p_city_id) r;
  return res;
end $function$;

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
    'on_sale', s.subscription_plan_enabled and st.id is not null and not coalesce(st.free_access, false) and public.website_tier_price(st, 'growth') is not null,
    'price', coalesce(public.website_tier_price(st, 'growth'), s.subscription_price), 'commission_percent', s.commission_percent,
    'months', jsonb_build_array(1, 3, 6, 12),
    'tiers', case when st.id is not null then public.website_tiers_json(st) end,
    'feature_labels', (select jsonb_object_agg(f.key, f.label) from public.website_feature_list() f),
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
end $function$;

CREATE OR REPLACE FUNCTION public.vendor_get_my_website()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare vid uuid := public.current_vendor_id(); v public.vendors; st public.vendor_storefronts; s public.website_channel_settings;
        bal numeric; avg_order numeric; stats jsonb;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  select * into v from public.vendors where id = vid;
  select * into st from public.vendor_storefronts where vendor_id = vid;
  s := public.website_settings(v.city_id);
  bal := public.vendor_wallet_balance(vid);
  select round(avg(subtotal)) into avg_order from public.orders
   where vendor_id = vid and status = 'delivered' and created_at > now() - interval '60 days';
  avg_order := coalesce(nullif(avg_order, 0), 272);
  select jsonb_build_object(
           'orders_30d', count(*) filter (where o.status = 'delivered'),
           'sales_30d', coalesce(sum(o.subtotal) filter (where o.status = 'delivered'), 0),
           'commission_30d', coalesce(sum(o.commission_amount) filter (where o.status = 'delivered'), 0),
           'delivery_charges_30d', coalesce(sum(o.vendor_delivery_charge) filter (where o.status = 'delivered'), 0),
           'customers_30d', count(distinct o.customer_id) filter (where o.status = 'delivered'),
           'open_orders', count(*) filter (where o.status in ('pending', 'confirmed', 'preparing', 'ready', 'out_for_delivery')))
    into stats
    from public.orders o where o.vendor_id = vid and o.channel = 'website' and o.created_at > now() - interval '30 days';
  return jsonb_build_object(
    'eligible', public.website_vendor_kind(v) is not null and v.approval_status = 'approved' and v.is_active,
    'kind', public.website_vendor_kind(v),
    'category', (select jsonb_build_object('key', c.key, 'name', c.name) from public.store_categories c where c.id = public.website_category_id(v)),
    -- a website works in every category; the Sndmart app shows a shop only where the city has opened its category
    'in_app', v.vendor_type::text = 'hotel' or exists (select 1 from public.city_store_categories cc
                                                        where cc.city_id = v.city_id and cc.category_id = v.store_category_id and cc.is_enabled),
    'storefront', public.storefront_json(st),
    'suggested_slug', case when st.id is null then public.website_slug_suggestion(vid) end,
    'base_domain', public.website_base_domain(),
    'wallet_balance', bal,
    'accepting_orders', st.id is not null and public.storefront_closed_reason(st) is null,
    'closed_reason', case when st.id is not null then public.storefront_closed_reason(st) end,
    'rules', jsonb_build_object('base_km', s.base_km, 'base_charge', s.base_charge, 'per_km_after', s.per_km_after,
                                'wallet_floor', s.wallet_floor, 'wallet_alert_at', s.wallet_alert_at,
                                'commission_percent', s.commission_percent, 'app_commission_percent', public.vendor_app_commission_percent(v),
                                'subscription_plan_enabled', s.subscription_plan_enabled, 'subscription_price', s.subscription_price,
                                'growth_commission_percent', least(coalesce((select t.commission_percent from public.website_plan_tiers t where t.tier = 'growth'), 0), s.commission_percent),
                                'payment_fee_percent', s.online_fee_percent),
    'avg_order_value', avg_order,
    'break_even_orders', (select ceil(s.subscription_price / (avg_order * (s.commission_percent - t.commission_percent) / 100)) from public.website_plan_tiers t where t.tier = 'growth' and t.commission_percent < s.commission_percent),
    'stats', stats);
end $function$;

CREATE OR REPLACE FUNCTION public.trg_storefront_rules()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare s public.website_channel_settings; v public.vendors;
begin
  select * into v from public.vendors where id = new.vendor_id;
  s := public.website_settings(v.city_id);
  new.slug := lower(new.slug);
  if new.plan = 'subscription_999' then
    new.website_commission_percent := 0;
  else
    if coalesce(current_setting('sndmart.storefront_admin', true), '') <> 'true'
       and (tg_op = 'INSERT' or old.plan is distinct from new.plan or old.website_commission_percent is distinct from new.website_commission_percent) then
      new.website_commission_percent := s.commission_percent;
    end if;
  end if;
  -- a few credits once, to try the AI
  if tg_op = 'INSERT' then new.ai_credits := s.ai_welcome_credits; new.wa_credits := 0; end if;
  if new.status = 'live' and (tg_op = 'INSERT' or old.status is distinct from 'live') and new.went_live_at is null then
    new.went_live_at := now();
  end if;
  new.updated_at := now();
  return new;
end $function$;

-- one answer to a customer takes the credits of the shop
CREATE OR REPLACE FUNCTION public.website_ai_chat_start(p_storefront_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare st public.vendor_storefronts; v public.vendors; v_id uuid; v_kind text; v_take jsonb;
begin
  select * into st from public.vendor_storefronts where id = p_storefront_id for update;
  if st.id is null or st.status <> 'live' or not st.ai_chat_on or public.website_ai_chat_limit(st) = 0 then return jsonb_build_object('ok', false, 'why', 'off'); end if;
  delete from public.website_ai_chats c where c.storefront_id = st.id and c.created_at < now() - interval '3 days';
  if public.website_ai_chat_used(st) >= public.website_ai_chat_limit(st) then return jsonb_build_object('ok', false, 'why', 'limit'); end if;
  v_take := public.website_ai_spend(st.id, 'chat');
  if not (v_take->>'ok')::boolean then return jsonb_build_object('ok', false, 'why', 'limit'); end if;
  insert into public.website_ai_chats(storefront_id, use_id) values (st.id, (v_take->>'use_id')::uuid) returning id into v_id;
  select * into v from public.vendors where id = st.vendor_id;
  v_kind := coalesce(public.website_vendor_kind(v), 'hotel');
  return jsonb_build_object('ok', true, 'chat_id', v_id, 'facts', jsonb_build_object(
    'name', v.name, 'kind', v_kind, 'category', (select c.name from public.store_categories c where c.id = v.store_category_id),
    'address', left(v.address, 160), 'city', (select c.name from public.cities c where c.id = v.city_id),
    'phone', st.contact_phone, 'whatsapp', st.whatsapp_phone, 'tagline', st.tagline, 'about', left(st.about, 600),
    'open_time', coalesce(st.website_open_time::text, v.opening_time::text), 'close_time', coalesce(st.website_close_time::text, v.closing_time::text),
    'open_now', v.is_open, 'delivery', st.delivery_enabled, 'pickup', st.pickup_enabled, 'pickup_note', st.pickup_note,
    'delivery_fee', jsonb_build_object('mode', st.customer_delivery_fee_mode, 'fee', st.customer_delivery_fee, 'free_above', st.free_delivery_above),
    'min_order', st.min_order_amount, 'cash', st.accept_cash, 'upi', st.accept_upi,
    'offers', public.website_public_offers(st.id),
    'flash_sales', coalesce((select jsonb_agg(jsonb_build_object('title', f.title, 'percent', f.percent)) from public.website_live_flash_sales(st) f), '[]'::jsonb),
    'buy_x_get_y', coalesce((select jsonb_agg(jsonb_build_object('title', b.title, 'buy', b.buy_qty, 'get', b.get_qty)) from public.website_live_bundles(st) b), '[]'::jsonb),
    'items', coalesce((select jsonb_agg(jsonb_build_object('name', p.name, 'price', p.price, 'unit', p.unit, 'veg', p.is_veg, 'available', p.is_available,
                                                           'category', p.cat, 'sizes', p.sizes))
                         from (select x.name, x.price, x.unit, x.is_veg, x.is_available, c.name as cat,
                                      (select jsonb_agg(pv.label || ' Rs ' || trim_scale(pv.price)) from public.product_variants pv where pv.product_id = x.id and pv.is_active) as sizes
                                 from public.products x left join public.categories c on c.id = x.category_id
                                where x.vendor_id = v.id and x.is_active and not (x.category_id = any (coalesce(st.hidden_category_ids, '{}'::uuid[])))
                                order by x.is_featured desc nulls last, x.name limit 120) p), '[]'::jsonb),
    'returns', 'A customer can ask for a return from the order page within 48 hours of delivery; the shop decides.',
    'track', 'Customers see their orders and their status on the My orders page of this website.'));
end $function$;

CREATE OR REPLACE FUNCTION public.vendor_get_ai_tools()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare vid uuid := public.current_vendor_id(); st public.vendor_storefronts;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  select * into st from public.vendor_storefronts where vendor_id = vid;
  if st.id is null then raise exception 'Create your website first.'; end if;
  return jsonb_build_object('allowed', public.website_has_feature(st, 'ai_chatbot'), 'on', st.ai_chat_on,
    'cost', public.website_ai_cost(public.website_settings_of(st), 'chat'), 'left', (public.website_ai_left(st)->>'left')::integer,
    'daily_limit', public.website_ai_chat_limit(st), 'used_today', public.website_ai_chat_used(st),
    'plan_name', public.website_feature_tier_name('ai_chatbot'),
    -- the AI tools for the vendor (product texts, posts, tips) and the products to pick from
    'tools_allowed', public.website_has_feature(st, 'ai_advanced'), 'photos_allowed', public.website_has_feature(st, 'ai_photos'), 'tools_plan_name', public.website_feature_tier_name('ai_advanced'),
    'products', coalesce((select jsonb_agg(jsonb_build_object('id', p.id, 'name', p.name, 'has_description', coalesce(p.description, '') <> '', 'has_photo', coalesce(p.image_url, '') <> '') order by p.name)
                            from (select * from public.products x where x.vendor_id = vid and x.is_active order by x.name limit 400) p), '[]'::jsonb));
end $function$;

-- website orders only: the online payment fee. Orders in the Sndmart app use other functions and are not changed
CREATE OR REPLACE FUNCTION public.checkout_website_order(p_storefront_id uuid, p_address_id uuid, p_payment_method payment_method, p_items jsonb, p_notes text DEFAULT NULL::text, p_fulfilment text DEFAULT 'delivery'::text, p_coupon text DEFAULT NULL::text, p_scheduled_for timestamp with time zone DEFAULT NULL::timestamp with time zone, p_use_points boolean DEFAULT false, p_referral text DEFAULT NULL::text)
 RETURNS orders
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  o public.orders; st public.vendor_storefronts; v public.vendors; a public.customer_addresses; me public.profiles; l record;
  v_sub numeric := 0; v_gateway numeric := 0; v_fee numeric; v_charge numeric; v_commission numeric; v_distance numeric := 0; v_reason text; v_sig text; v_dup uuid;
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
    if v_dup is not null then raise exception 'This order was placed just now. Check "My Orders" before you order again.'; end if;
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
  if coalesce(p_use_points, false) and (v_money->>'points_used')::int = 0 then raise exception 'Points cannot be used on this order.'; end if;
  v_disc := (v_money->>'discount')::numeric;
  v_commission := round((v_sub - v_disc) * public.website_effective_commission(st, v.city_id) / 100, 2);
  -- paid online: the payment gateway keeps its fee from the whole amount, so it is the shop's cost and not Sndmart's
  if p_payment_method <> 'cash' then
    v_gateway := least(round((v_sub - v_disc + v_fee) * (public.website_settings_of(st)).online_fee_percent / 100, 2), v_sub - v_disc - v_commission + v_fee);
    v_commission := v_commission + v_gateway;
  end if;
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
          (v_money->>'points_discount')::numeric, jsonb_build_object('offers', v_money->'offers', 'points_used', (v_money->>'points_used')::int, 'payment_fee', v_gateway));
  delete from public.website_saved_carts where storefront_id = st.id and customer_id = auth.uid();
  o := public.apply_cod_advance(o.id);
  perform public.notify_vendor_website_order(o.id);
  return o;
end $function$;

CREATE OR REPLACE FUNCTION public.vendor_credit_note(o orders)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE
AS $function$
  select case when o.channel = 'website' then
    format('Order #%s (website): items Rs %s - %s Rs %s (%s%%) + delivery fee Rs %s = Rs %s credited to wallet',
           coalesce(o.order_number, left(o.id::text, 6)),
           trim_scale(round(coalesce(o.subtotal, 0), 2)),
           case when o.payment_method::text <> 'cash' then 'commission and online payment fee' else 'commission' end,
           trim_scale(round(coalesce(o.commission_amount, 0), 2)),
           trim_scale(round(case when coalesce(o.subtotal, 0) > 0 then coalesce(o.commission_amount, 0) * 100 / o.subtotal else 0 end, 1)),
           trim_scale(round(coalesce(o.delivery_fee, 0), 2)),
           trim_scale(round(public.vendor_credit_for_order(o), 2)))
  else
    format('Order #%s: items Rs %s - commission Rs %s (%s%%) = Rs %s credited to wallet',
           coalesce(o.order_number, left(o.id::text, 6)),
           trim_scale(round(coalesce(o.subtotal, 0), 2)),
           trim_scale(round(coalesce(o.commission_amount, 0), 2)),
           trim_scale(round(case when coalesce(o.subtotal, 0) > 0 then coalesce(o.commission_amount, 0) * 100 / o.subtotal else 0 end, 1)),
           trim_scale(round(public.vendor_credit_for_order(o), 2)))
  end
$function$;

-- ---------------------------------------------------------------- who may call what
revoke all on function public.website_net_of_rupee(), public.website_min_unit_price(numeric, numeric), public.website_default_packs(text), public.website_settings(uuid),
  public.website_settings_of(public.vendor_storefronts), public.website_packs_problem(jsonb, numeric, text), public.website_credits_for_amount(jsonb, integer),
  public.website_effective_commission(public.vendor_storefronts, uuid), public.website_ai_cost(public.website_channel_settings, text), public.website_ai_left(public.vendor_storefronts),
  public.website_ai_spend(uuid, text), public.website_ai_take(uuid, text), public.website_ai_real_cost(integer, integer, integer), public.website_ai_finish(uuid, boolean, jsonb),
  public.website_ai_chat_finish(uuid, boolean, jsonb), public.website_payment_terms(public.vendor_storefronts, text, integer, text), public.website_wa_ready(), public.website_payment_error(text),
  public.website_payment_prepare(uuid, text, integer, text), public.website_wa_json(public.vendor_storefronts), public.website_wa_return(uuid), public.website_wa_dispatch(),
  public.trg_website_wa_outbox(), public.trg_website_wa_event(), public.trg_website_wa_optout() from public, anon, authenticated;
grant execute on function public.website_ai_take(uuid, text), public.website_ai_finish(uuid, boolean, jsonb), public.website_ai_chat_finish(uuid, boolean, jsonb),
  public.website_payment_prepare(uuid, text, integer, text) to service_role;

revoke all on function public.admin_get_website_settings(uuid), public.admin_save_website_settings(uuid, jsonb), public.vendor_get_whatsapp_campaigns(), public.vendor_send_whatsapp_campaign(text, integer),
  public.vendor_pay_website_from_wallet(text, integer, text) from public, anon;
grant execute on function public.admin_get_website_settings(uuid), public.admin_save_website_settings(uuid, jsonb), public.vendor_get_whatsapp_campaigns(), public.vendor_send_whatsapp_campaign(text, integer),
  public.vendor_pay_website_from_wallet(text, integer, text) to authenticated;

commit;
