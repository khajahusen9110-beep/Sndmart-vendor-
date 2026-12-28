-- Rollback of 20261231100000_website_plans_credits.sql: the plan and AI functions as they were before.
-- Bought WhatsApp messages (vendor_storefronts.wa_credits) are lost: give that money back first (admin_refund_website_payment).
begin;


select cron.unschedule(jobid) from cron.job where jobname = 'website-wa-dispatch';

drop trigger if exists website_wa_outbox_failed on public.wa_outbox;
drop trigger if exists website_wa_event_failed on public.whatsapp_events;
drop trigger if exists website_wa_optout on public.wa_optouts;

alter table public.website_channel_settings
  add column if not exists ai_credit_price numeric not null default 2 check (ai_credit_price between 0 and 100),
  add column if not exists wa_campaign_price numeric not null default 0 check (wa_campaign_price between 0 and 10);

drop function if exists public.website_ai_real_cost(integer,integer,integer),
  public.website_ai_spend(uuid,text),
  public.trg_website_wa_event(),
  public.trg_website_wa_optout(),
  public.website_ai_finish(uuid,boolean,jsonb),
  public.website_wa_ready(),
  public.website_ai_chat_finish(uuid,boolean,jsonb),
  public.website_wa_dispatch(),
  public.website_net_of_rupee(),
  public.website_min_unit_price(numeric,numeric),
  public.website_settings_of(public.vendor_storefronts),
  public.website_packs_problem(jsonb,numeric,text),
  public.website_credits_for_amount(jsonb,integer),
  public.website_ai_cost(public.website_channel_settings,text),
  public.website_payment_terms(public.vendor_storefronts,text,integer,text),
  public.website_wa_json(public.vendor_storefronts),
  public.website_wa_return(uuid),
  public.trg_website_wa_outbox();

CREATE OR REPLACE FUNCTION public.website_payment_price(st vendor_storefronts, p_kind text, p_quantity integer, p_tier text)
 RETURNS integer
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
end $function$
;

CREATE OR REPLACE FUNCTION public.admin_get_website_extras(p_city_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare s public.website_channel_settings;
begin
  if p_city_id is null or not (public.is_super_admin() or public.is_city_admin_for(p_city_id)) then raise exception 'Not allowed'; end if;
  s := public.website_settings(p_city_id);
  return jsonb_build_object('ai_chat_daily', coalesce(s.ai_chat_daily, 50), 'wa_campaign_price', coalesce(s.wa_campaign_price, 0),
    'wa_template_ready', exists (select 1 from public.wa_notify_templates t where t.key = 'vendor_offer' and t.enabled));
end $function$
;

CREATE OR REPLACE FUNCTION public.website_ai_chat_finish(p_chat_id uuid, p_ok boolean)
 RETURNS void
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
  update public.website_ai_chats set status = 'done' where id = p_chat_id and p_ok;
  delete from public.website_ai_chats where id = p_chat_id and not p_ok;
$function$
;

CREATE OR REPLACE FUNCTION public.website_ai_finish(p_use_id uuid, p_ok boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare u public.website_ai_uses; st public.vendor_storefronts;
begin
  select * into u from public.website_ai_uses where id = p_use_id;
  if u.id is null then return null; end if;
  perform 1 from public.vendor_storefronts where id = u.storefront_id for update;
  update public.website_ai_uses set status = case when p_ok then 'done' else 'returned' end where id = u.id and status = 'open';
  if found and not p_ok and u.source = 'credits' then update public.vendor_storefronts set ai_credits = ai_credits + 1 where id = u.storefront_id; end if;
  select * into st from public.vendor_storefronts where id = u.storefront_id;
  return public.website_ai_left(st);
end $function$
;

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
end $function$
;

CREATE OR REPLACE FUNCTION public.admin_save_website_extras(p_city_id uuid, p_ai_chat_daily integer, p_wa_campaign_price numeric)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
end $function$
;

CREATE OR REPLACE FUNCTION public.website_payment_prepare(p_user_id uuid, p_kind text, p_quantity integer DEFAULT NULL::integer, p_tier text DEFAULT 'growth'::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
end $function$
;

CREATE OR REPLACE FUNCTION public.vendor_pay_website_from_wallet(p_kind text, p_quantity integer DEFAULT NULL::integer, p_tier text DEFAULT 'growth'::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
end $function$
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
end $function$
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
    'custom_domain', public.website_plan_active(st), 'hide_badge', public.website_plan_active(st),
    'tier', public.website_tier(st),
    'tier_name', (select t.name from public.website_plan_tiers t where t.tier = public.website_tier(st)),
    'keys', coalesce((select to_jsonb(t.features) from public.website_plan_tiers t where t.tier = public.website_tier(st)), '[]'::jsonb))
$function$
;

CREATE OR REPLACE FUNCTION public.website_tiers_json(st vendor_storefronts)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  select coalesce(jsonb_agg(jsonb_build_object('tier', t.tier, 'name', t.name, 'blurb', t.blurb, 'features', to_jsonb(t.features),
           'price', case when t.tier = 'free' then 0 else public.website_tier_price(st, t.tier) end,
           'on_sale', t.tier = 'free' or public.website_tier_price(st, t.tier) is not null,
           'current', t.tier = public.website_tier(st)) order by t.sort), '[]'::jsonb)
    from public.website_plan_tiers t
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
    'orders_30d', v_month.orders, 'sales_30d', v_month.sales,
    'commission_would_be_30d', round(v_month.sales * s.commission_percent / 100, 2),
    'payments', coalesce((select jsonb_agg(jsonb_build_object('id', p.id, 'kind', p.kind, 'months', p.months, 'credits', p.credits, 'amount', p.amount_paise / 100.0, 'tier', p.tier,
                                  'method', p.method, 'status', p.status, 'paid_at', p.paid_at, 'paid_on', to_char(p.paid_at at time zone 'Asia/Kolkata', 'YYYY-MM-DD'), 'period_end', p.period_end) order by p.paid_at desc)
        from (select * from public.website_payments x where x.vendor_id = vid and x.status in ('paid', 'refunded') order by x.paid_at desc limit 24) p), '[]'::jsonb));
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
end $function$
;

CREATE OR REPLACE FUNCTION public.website_effective_commission(st vendor_storefronts, p_city_id uuid)
 RETURNS numeric
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  select case when public.website_plan_active(st) then 0::numeric
              -- the plan ended: the normal rate of the city
              when st.plan = 'subscription_999' then (public.website_settings(p_city_id)).commission_percent
              else st.website_commission_percent end
$function$
;

CREATE OR REPLACE FUNCTION public.checkout_website_order(p_storefront_id uuid, p_address_id uuid, p_payment_method payment_method, p_items jsonb, p_notes text DEFAULT NULL::text, p_fulfilment text DEFAULT 'delivery'::text, p_coupon text DEFAULT NULL::text, p_scheduled_for timestamp with time zone DEFAULT NULL::timestamp with time zone, p_use_points boolean DEFAULT false, p_referral text DEFAULT NULL::text)
 RETURNS orders
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
end $function$
;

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
$function$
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
end $function$
;

CREATE OR REPLACE FUNCTION public.website_ai_left(st vendor_storefronts)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare s public.website_channel_settings; v_limit integer; v_used integer;
begin
  s := public.website_settings((select v.city_id from public.vendors v where v.id = st.vendor_id));
  v_limit := case when public.website_plan_active(st) then s.ai_plan_uses else s.ai_free_uses end;
  select count(*) into v_used from public.website_ai_uses u where u.storefront_id = st.id and u.source = 'month' and u.status <> 'returned'
     and u.created_at >= date_trunc('month', now() at time zone 'Asia/Kolkata') at time zone 'Asia/Kolkata';
  return jsonb_build_object('month_limit', v_limit, 'month_left', greatest(v_limit - v_used, 0), 'credits', st.ai_credits,
                            'left', greatest(v_limit - v_used, 0) + st.ai_credits, 'credit_price', s.ai_credit_price,
                            'packs', case when s.ai_credit_price > 0 then jsonb_build_array(25, 50, 100, 250) else '[]'::jsonb end);
end $function$
;

CREATE OR REPLACE FUNCTION public.website_ai_take(p_user_id uuid, p_kind text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare st public.vendor_storefronts; v_back integer; v_left jsonb; v_source text; v_id uuid;
begin
  if p_kind not in ('write', 'design', 'insights', 'photo') then raise exception 'INVALID_REQUEST'; end if;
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
end $function$
;

CREATE OR REPLACE FUNCTION public.get_storefront_ai_chat(p_storefront_id uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  select coalesce((select st.ai_chat_on and st.status = 'live' and public.website_ai_chat_limit(st) > 0
                     from public.vendor_storefronts st where st.id = p_storefront_id), false)
$function$
;

CREATE OR REPLACE FUNCTION public.vendor_get_whatsapp_campaigns()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
end $function$
;

CREATE OR REPLACE FUNCTION public.vendor_send_whatsapp_campaign(p_offer text, p_expected integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
end $function$
;

CREATE OR REPLACE FUNCTION public.website_ai_chat_start(p_storefront_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare st public.vendor_storefronts; v public.vendors; v_id uuid; v_kind text;
begin
  select * into st from public.vendor_storefronts where id = p_storefront_id for update;
  if st.id is null or st.status <> 'live' or not st.ai_chat_on or public.website_ai_chat_limit(st) = 0 then return jsonb_build_object('ok', false, 'why', 'off'); end if;
  delete from public.website_ai_chats c where c.storefront_id = st.id and c.created_at < now() - interval '3 days';
  if public.website_ai_chat_used(st) >= public.website_ai_chat_limit(st) then return jsonb_build_object('ok', false, 'why', 'limit'); end if;
  insert into public.website_ai_chats(storefront_id) values (st.id) returning id into v_id;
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
end $function$
;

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
  if st.id is null then raise exception 'Pehle website banayein.'; end if;
  return jsonb_build_object('allowed', public.website_has_feature(st, 'ai_chatbot'), 'on', st.ai_chat_on,
    'daily_limit', public.website_ai_chat_limit(st), 'used_today', public.website_ai_chat_used(st),
    'plan_name', public.website_feature_tier_name('ai_chatbot'),
    -- the AI tools for the vendor (product texts, posts, tips) and the products to pick from
    'tools_allowed', public.website_has_feature(st, 'ai_advanced'), 'photos_allowed', public.website_has_feature(st, 'ai_photos'), 'tools_plan_name', public.website_feature_tier_name('ai_advanced'),
    'products', coalesce((select jsonb_agg(jsonb_build_object('id', p.id, 'name', p.name, 'has_description', coalesce(p.description, '') <> '', 'has_photo', coalesce(p.image_url, '') <> '') order by p.name)
                            from (select * from public.products x where x.vendor_id = vid and x.is_active order by x.name limit 400) p), '[]'::jsonb));
end $function$
;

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
  if new.status = 'live' and (tg_op = 'INSERT' or old.status is distinct from 'live') and new.went_live_at is null then
    new.went_live_at := now();
  end if;
  new.updated_at := now();
  return new;
end $function$
;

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
    insert into public.website_payments(storefront_id, vendor_id, kind, months, amount_paise, method, status, paid_at, period_start, period_end, note, created_by)
    values (st.id, st.vendor_id, 'plan', 1, 0, 'admin', 'paid', now(), st.plan_expires_at - interval '1 month', st.plan_expires_at, 'Given by the super admin', auth.uid());
  end if;
  return public.storefront_json(st);
end $function$
;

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
end $function$
;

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
     where p_city_id is null or v.city_id = p_city_id) r;
  return res;
end $function$
;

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
end $function$
;

CREATE OR REPLACE FUNCTION public.admin_get_website_settings(p_city_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not (public.is_super_admin() or public.is_city_admin_for(p_city_id)) then raise exception 'Not allowed'; end if;
  return to_jsonb(public.website_settings(p_city_id));
end $function$
;

CREATE OR REPLACE FUNCTION public.vendor_credit_note(o orders)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE
AS $function$
  select case when o.channel = 'website' then
    format('Order #%s (website): items Rs %s - commission Rs %s (%s%%) + delivery fee Rs %s = Rs %s credited to wallet',
           coalesce(o.order_number, left(o.id::text, 6)),
           trim_scale(round(coalesce(o.subtotal, 0), 2)),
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
$function$
;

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
                                'subscription_plan_enabled', s.subscription_plan_enabled, 'subscription_price', s.subscription_price),
    'avg_order_value', avg_order,
    'break_even_orders', case when s.commission_percent > 0 then ceil(s.subscription_price / (avg_order * s.commission_percent / 100)) end,
    'stats', stats);
end $function$
;

CREATE OR REPLACE FUNCTION public.website_feature_list()
 RETURNS TABLE(key text, label text, area text)
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO ''
AS $function$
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
$function$
;

alter table public.website_channel_settings
  alter column subscription_price set default 999, alter column subscription_plan_enabled set default false,
  alter column ai_free_uses set default 5, alter column ai_plan_uses set default 100,
  drop column if exists ai_pro_uses, drop column if exists ai_welcome_credits, drop column if exists ai_costs, drop column if exists ai_unit_cost, drop column if exists wa_unit_cost,
  drop column if exists credit_markup_percent, drop column if exists ai_packs, drop column if exists wa_packs, drop column if exists online_fee_percent;
drop function if exists public.website_default_packs(text);
update public.website_channel_settings set subscription_price = 999, subscription_plan_enabled = false where subscription_price = 499;
update public.website_channel_settings set ai_free_uses = 5 where ai_free_uses = 0;
update public.website_channel_settings set ai_plan_uses = 100 where ai_plan_uses = 20;

alter table public.website_plan_tiers drop column if exists commission_percent;
update public.website_plan_tiers set features = features || '{zero_commission}'::text[] where tier <> 'free' and not ('zero_commission' = any (features));
update public.website_plan_tiers set features = features || '{automation}'::text[] where tier in ('pro', 'enterprise') and not ('automation' = any (features));
update public.website_plan_tiers set monthly_price = null, on_sale = false where tier = 'pro' and monthly_price = 999;
update public.website_plan_tiers set blurb = 'Automatic kaam, GST bill aur detailed reports' where tier = 'pro' and blurb = 'GST bills, detailed reports and staff accounts';

alter table public.website_payments drop constraint if exists website_payments_kind_check, drop constraint if exists website_payments_kind_fields;
alter table public.website_payments
  add constraint website_payments_kind_check check (kind in ('plan', 'ai_credits')) not valid,
  add constraint website_payments_kind_fields check ((kind = 'plan' and months is not null and credits is null) or (kind = 'ai_credits' and credits is not null and months is null)) not valid;

update public.website_ai_uses set kind = case kind when 'edit' then 'design' else 'write' end where kind in ('edit', 'translate', 'chat');
update public.website_ai_uses set source = 'credits' where source = 'both';
alter table public.website_ai_uses drop constraint if exists website_ai_uses_kind_check, drop constraint if exists website_ai_uses_source_check;
alter table public.website_ai_uses
  add constraint website_ai_uses_kind_check check (kind in ('write', 'design', 'insights', 'photo')),
  add constraint website_ai_uses_source_check check (source in ('month', 'credits')),
  drop column if exists cost, drop column if exists from_credits, drop column if exists tokens_in, drop column if exists tokens_out, drop column if exists images, drop column if exists real_cost_paise;
alter table public.website_ai_chats drop column if exists use_id;
alter table public.wa_outbox drop column if exists website_campaign_id, drop column if exists credit_returned;
alter table public.website_wa_campaigns alter column price drop default, alter column amount drop default, drop column if exists returned;
alter table public.vendor_storefronts drop column if exists wa_credits;
update public.api_guard_config set est_cost_paise = 20 where endpoint = 'website_ai' and est_cost_paise = 250;
update public.api_guard_config set est_cost_paise = 5 where endpoint = 'website_ai_chat' and est_cost_paise = 85;


revoke all on function public.website_payment_price(public.vendor_storefronts,text,integer,text) from public, anon, authenticated;
grant execute on function public.website_payment_price(public.vendor_storefronts,text,integer,text) to service_role;
revoke all on function public.admin_get_website_extras(uuid) from public, anon, authenticated;
grant execute on function public.admin_get_website_extras(uuid) to authenticated, service_role;
revoke all on function public.website_ai_chat_finish(uuid,boolean) from public, anon, authenticated;
grant execute on function public.website_ai_chat_finish(uuid,boolean) to service_role;
revoke all on function public.website_ai_finish(uuid,boolean) from public, anon, authenticated;
grant execute on function public.website_ai_finish(uuid,boolean) to service_role;
revoke all on function public.website_payment_price(public.vendor_storefronts,text,integer) from public, anon, authenticated;
grant execute on function public.website_payment_price(public.vendor_storefronts,text,integer) to service_role;
revoke all on function public.admin_save_website_extras(uuid,integer,numeric) from public, anon, authenticated;
grant execute on function public.admin_save_website_extras(uuid,integer,numeric) to authenticated, service_role;
revoke all on function public.website_payment_prepare(uuid,text,integer,text) from public, anon, authenticated;
grant execute on function public.website_payment_prepare(uuid,text,integer,text) to service_role;
revoke all on function public.vendor_pay_website_from_wallet(text,integer,text) from public, anon, authenticated;
grant execute on function public.vendor_pay_website_from_wallet(text,integer,text) to authenticated, service_role;
revoke all on function public.website_payment_apply(uuid) from public, anon, authenticated;
grant execute on function public.website_payment_apply(uuid) to service_role;
revoke all on function public.website_features(public.vendor_storefronts) from public, anon, authenticated;
grant execute on function public.website_features(public.vendor_storefronts) to service_role;
revoke all on function public.website_tiers_json(public.vendor_storefronts) from public, anon, authenticated;
grant execute on function public.website_tiers_json(public.vendor_storefronts) to service_role;
revoke all on function public.vendor_get_website_plan() from public, anon, authenticated;
grant execute on function public.vendor_get_website_plan() to authenticated, service_role;
revoke all on function public.admin_save_plan_tier(jsonb) from public, anon, authenticated;
grant execute on function public.admin_save_plan_tier(jsonb) to authenticated, service_role;
revoke all on function public.website_effective_commission(public.vendor_storefronts,uuid) from public, anon, authenticated;
grant execute on function public.website_effective_commission(public.vendor_storefronts,uuid) to service_role;
revoke all on function public.checkout_website_order(uuid,uuid,payment_method,jsonb,text,text,text,timestamp with time zone,boolean,text) from public, anon, authenticated;
grant execute on function public.checkout_website_order(uuid,uuid,payment_method,jsonb,text,text,text,timestamp with time zone,boolean,text) to authenticated, service_role;
revoke all on function public.website_payment_error(text) from public, anon, authenticated;
grant execute on function public.website_payment_error(text) to service_role;
revoke all on function public.admin_refund_website_payment(uuid,text) from public, anon, authenticated;
grant execute on function public.admin_refund_website_payment(uuid,text) to authenticated, service_role;
revoke all on function public.website_ai_left(public.vendor_storefronts) from public, anon, authenticated;
grant execute on function public.website_ai_left(public.vendor_storefronts) to service_role;
revoke all on function public.website_ai_take(uuid,text) from public, anon, authenticated;
grant execute on function public.website_ai_take(uuid,text) to service_role;
revoke all on function public.get_storefront_ai_chat(uuid) from public, anon, authenticated;
grant execute on function public.get_storefront_ai_chat(uuid) to anon, authenticated, service_role;
revoke all on function public.vendor_get_whatsapp_campaigns() from public, anon, authenticated;
grant execute on function public.vendor_get_whatsapp_campaigns() to authenticated, service_role;
revoke all on function public.vendor_send_whatsapp_campaign(text,integer) from public, anon, authenticated;
grant execute on function public.vendor_send_whatsapp_campaign(text,integer) to authenticated, service_role;
revoke all on function public.website_ai_chat_start(uuid) from public, anon, authenticated;
grant execute on function public.website_ai_chat_start(uuid) to service_role;
revoke all on function public.vendor_get_ai_tools() from public, anon, authenticated;
grant execute on function public.vendor_get_ai_tools() to authenticated, service_role;
revoke all on function public.trg_storefront_rules() from public, anon, authenticated;
grant execute on function public.trg_storefront_rules() to service_role;
revoke all on function public.admin_set_storefront_plan(uuid,text,numeric) from public, anon, authenticated;
grant execute on function public.admin_set_storefront_plan(uuid,text,numeric) to authenticated, service_role;
revoke all on function public.admin_save_website_settings(uuid,jsonb) from public, anon, authenticated;
grant execute on function public.admin_save_website_settings(uuid,jsonb) to authenticated, service_role;
revoke all on function public.admin_list_storefronts(uuid) from public, anon, authenticated;
grant execute on function public.admin_list_storefronts(uuid) to authenticated, service_role;
revoke all on function public.website_settings(uuid) from public, anon, authenticated;
grant execute on function public.website_settings(uuid) to service_role;
revoke all on function public.admin_get_website_settings(uuid) from public, anon, authenticated;
grant execute on function public.admin_get_website_settings(uuid) to authenticated, service_role;
revoke all on function public.vendor_get_my_website() from public, anon, authenticated;
grant execute on function public.vendor_get_my_website() to authenticated, service_role;


commit;
