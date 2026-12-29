-- Rollback of 20261231180000_plan_offers_autopay.sql: plans without offers and without auto pay, as before.
-- FIRST turn auto pay off for every shop (super admin: the button "Turn auto pay off", then stop each subscription in Razorpay > Subscriptions):
-- after this file nobody turns a payment of the bank into plan time. This file stops by itself while a subscription is still running.
-- The payments stay in website_payments (auto pay payments become "razorpay" ones).
begin;
do $$ begin
  if to_regclass('public.website_autopays') is not null and exists (select 1 from public.website_autopays where status in ('authenticated', 'active', 'pending', 'paused', 'halted')) then
    raise exception 'Some shops still have auto pay. Stop it for them first.';
  end if;
end $$;
select cron.unschedule(jobid) from cron.job where jobname = 'website-autopay-sweep';
drop function if exists public.website_payment_prepare(uuid, text, integer, text, integer), public.vendor_pay_website_from_wallet(text, integer, text, integer),
  public.website_payment_terms(public.vendor_storefronts, text, integer, text), public.admin_save_plan_offer(jsonb), public.admin_stop_plan_offer(uuid), public.admin_set_website_autopay(boolean);
CREATE OR REPLACE FUNCTION public.website_payment_terms(st vendor_storefronts, p_kind text, p_quantity integer, p_tier text, OUT kind text, OUT units integer, OUT paise integer)
 RETURNS record
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
end $function$
;
CREATE OR REPLACE FUNCTION public.website_payment_error(p_code text)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO ''
AS $function$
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
$function$
;
CREATE OR REPLACE FUNCTION public.website_payment_prepare(p_user_id uuid, p_kind text, p_quantity integer DEFAULT NULL::integer, p_tier text DEFAULT 'growth'::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
end $function$
;
CREATE OR REPLACE FUNCTION public.vendor_pay_website_from_wallet(p_kind text, p_quantity integer DEFAULT NULL::integer, p_tier text DEFAULT 'growth'::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
end $function$
;
CREATE OR REPLACE FUNCTION public.website_plan_active(st vendor_storefronts)
 RETURNS boolean
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
  select coalesce(st.free_access, false)
      or (coalesce(st.plan, '') = 'subscription_999' and coalesce(st.plan_expires_at > now(), false))
$function$
;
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
$function$
;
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
end $function$
;
CREATE OR REPLACE FUNCTION public.website_plan_reminders()
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare r record; v_key text; n integer := 0;
begin
  for r in select s.id, s.plan_expires_at, s.plan_reminder, v.user_id, v.city_id, s.plan_expires_at > now() as before
             from public.vendor_storefronts s join public.vendors v on v.id = s.vendor_id
            where s.plan = 'subscription_999' and not s.free_access and s.status <> 'suspended' and v.user_id is not null
              and s.plan_expires_at between now() - interval '7 days' and now() + interval '3 days' loop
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
end $function$
;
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
$function$
;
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
end $function$
;
CREATE OR REPLACE FUNCTION public.admin_list_plan_tiers()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  if not public.is_super_admin() then raise exception 'Not allowed'; end if;
  return jsonb_build_object(
    'tiers', coalesce((select jsonb_agg(to_jsonb(t) - 'updated_by' order by t.sort) from public.website_plan_tiers t), '[]'::jsonb),
    'features', (select jsonb_agg(jsonb_build_object('key', f.key, 'label', f.label, 'area', f.area)) from public.website_feature_list() f),
    'websites', (select jsonb_object_agg(x.tier, x.n) from (select public.website_tier(s) as tier, count(*) as n from public.vendor_storefronts s group by 1) x));
end $function$
;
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
end $function$
;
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
end $function$
;
drop function if exists public.website_autopay_prepare(uuid, text, integer, boolean, integer), public.website_autopay_set_plan(uuid, text), public.website_autopay_set_subscription(uuid, text, text),
  public.website_autopay_get(uuid, uuid), public.website_autopay_charged(text, text, integer, bigint), public.website_autopay_event(text, text, bigint), public.website_autopay_stop(uuid),
  public.website_autopay_work(), public.website_autopay_tried(text), public.website_autopay_sweep(), public.website_autopay_on();
drop function if exists public.website_autopay_accept(public.website_autopays), public.website_live_autopay(uuid), public.website_offer_state(public.website_plan_offers),
  public.website_plan_quote(public.vendor_storefronts, text, integer);
update public.website_payments set method = 'razorpay' where method = 'autopay';
alter table public.website_payments drop constraint if exists website_payments_method_check;
alter table public.website_payments add constraint website_payments_method_check check (method in ('razorpay', 'wallet', 'admin'));
drop index if exists public.website_payments_offer_idx;
alter table public.website_payments drop column if exists offer_id, drop column if exists offer_months, drop column if exists autopay_id;
drop table if exists public.website_autopays, public.website_razorpay_plans, public.website_plan_offers;
alter table public.website_plan_tiers drop column if exists strike_price;
delete from public.app_settings where key = 'website_autopay';
do $$ declare f record; begin
  for f in select p.oid::regprocedure as sig, p.proname from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname in ('website_payment_terms', 'website_payment_prepare', 'vendor_pay_website_from_wallet') loop
    execute format('revoke all on function %s from public, anon, authenticated', f.sig);
    execute format('grant execute on function %s to service_role', f.sig);
    if f.proname like 'vendor\_%' then execute format('grant execute on function %s to authenticated', f.sig); end if;
  end loop;
end $$;
notify pgrst, 'reload schema';
commit;
