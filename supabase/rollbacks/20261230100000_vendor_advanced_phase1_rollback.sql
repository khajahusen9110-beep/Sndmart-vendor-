-- Undo of 20261230100000_vendor_advanced_phase1.sql: back to the website functions of 29 Dec. Points, reviews, offers and saved carts are deleted.
begin;
drop trigger if exists trg_website_loyalty on public.orders;
drop function if exists public.get_website_quote(uuid, uuid, jsonb, text, text, boolean, text);
drop function if exists public.checkout_website_order(uuid, uuid, public.payment_method, jsonb, text, text, text, timestamptz, boolean, text);
drop function if exists public.website_payment_prepare(uuid, text, integer, text);
drop function if exists public.vendor_pay_website_from_wallet(text, integer, text);
drop function if exists admin_hide_website_review(uuid,boolean,text);
drop function if exists admin_list_plan_tiers();
drop function if exists admin_save_plan_tier(jsonb);
drop function if exists admin_set_storefront_tier(uuid,text);
drop function if exists customer_get_website_cart(uuid);
drop function if exists customer_save_review(uuid,uuid,integer,text);
drop function if exists customer_save_website_cart(uuid,jsonb);
drop function if exists customer_toggle_wishlist(uuid,uuid);
drop function if exists customer_website_account(uuid);
drop function if exists get_storefront_extras(uuid);
drop function if exists get_storefront_product_reviews(uuid,uuid);
drop function if exists trg_website_loyalty();
drop function if exists vendor_delete_offer(text,uuid);
drop function if exists vendor_get_marketing();
drop function if exists vendor_list_saved_carts();
drop function if exists vendor_list_website_reviews();
drop function if exists vendor_reply_website_review(uuid,text);
drop function if exists vendor_save_bundle_offer(jsonb);
drop function if exists vendor_save_flash_sale(jsonb);
drop function if exists vendor_save_marketing_settings(jsonb);
drop function if exists website_cart_money(vendor_storefronts,jsonb,uuid,text,boolean,text,uuid);
drop function if exists website_customer_storefront(uuid);
drop function if exists website_feature_list();
drop function if exists website_feature_tier_name(text);
drop function if exists website_has_feature(vendor_storefronts,text);
drop function if exists website_live_bundles(vendor_storefronts);
drop function if exists website_live_flash_sales(vendor_storefronts);
drop function if exists website_marketing_of(uuid);
drop function if exists website_need_feature(vendor_storefronts,text);
drop function if exists website_norm_code(text);
drop function if exists website_offer_discount(vendor_storefronts,jsonb);
drop function if exists website_own_products(uuid,jsonb);
drop function if exists website_payment_price(vendor_storefronts,text,integer,text);
drop function if exists website_points_balance(uuid,uuid);
drop function if exists website_public_name(uuid);
drop function if exists website_saved_carts_sweep();
drop function if exists website_tier(vendor_storefronts);
drop function if exists website_tier_price(vendor_storefronts,text);
drop function if exists website_tiers_json(vendor_storefronts);
drop table if exists public.website_order_discounts, public.website_saved_carts, public.website_reviews, public.website_wishlist, public.website_referral_uses, public.website_referral_codes, public.website_loyalty_ledger, public.website_bundle_offers, public.website_flash_sales, public.website_marketing;
CREATE OR REPLACE FUNCTION public.get_website_quote(p_storefront_id uuid, p_address_id uuid, p_items jsonb, p_fulfilment text DEFAULT 'delivery'::text, p_coupon text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare st public.vendor_storefronts; v public.vendors; a public.customer_addresses; sub numeric := 0; d numeric := 0; fee numeric; charge numeric; lines jsonb; v_pickup boolean := coalesce(p_fulfilment, 'delivery') = 'pickup'; cp jsonb; disc numeric; reason text; v_lead int; v_missing text;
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
  cp := public.website_coupon_check(st, p_coupon, auth.uid(), sub);
  disc := coalesce((cp->>'discount')::numeric, 0);
  reason := public.storefront_closed_reason(st, charge);
  return jsonb_build_object('lines', lines, 'subtotal', sub, 'delivery_fee', fee, 'discount', disc, 'coupon', cp - 'id', 'total', sub - disc + fee, 'fulfilment', case when v_pickup then 'pickup' else 'delivery' end, 'distance_km', d,
                            'problem', coalesce(public.storefront_fulfilment_problem(st, p_fulfilment), public.storefront_order_problem(st, null, sub, d), v_missing),
                            'lead_hours', v_lead,
                            'min_order', st.min_order_amount, 'cash', st.accept_cash, 'upi', st.accept_upi,
                            'accepting_orders', reason is null,
                            'closed_reason', reason);
end $function$
;
CREATE OR REPLACE FUNCTION public.checkout_website_order(p_storefront_id uuid, p_address_id uuid, p_payment_method payment_method, p_items jsonb, p_notes text DEFAULT NULL::text, p_fulfilment text DEFAULT 'delivery'::text, p_coupon text DEFAULT NULL::text, p_scheduled_for timestamp with time zone DEFAULT NULL::timestamp with time zone)
 RETURNS orders
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  o public.orders; st public.vendor_storefronts; v public.vendors; a public.customer_addresses; me public.profiles; l record;
  v_sub numeric := 0; v_fee numeric; v_charge numeric; v_commission numeric; v_distance numeric := 0; v_reason text; v_sig text; v_dup uuid;
  v_cod_limit numeric; v_pickup boolean := coalesce(p_fulfilment, 'delivery') = 'pickup'; v_coupon jsonb; v_disc numeric := 0; v_lead int := 0;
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
  end loop;
  v_reason := public.website_schedule_problem(st, v_lead, p_scheduled_for);
  if v_reason is not null then raise exception '%', v_reason; end if;
  if not v_pickup then perform public.assert_delivery_allowed(v.city_id, v_distance, v_sub); end if;
  v_reason := public.storefront_order_problem(st, p_payment_method::text, v_sub, v_distance);
  if v_reason is not null then raise exception '%', v_reason; end if;
  v_fee := case when v_pickup then 0 else public.storefront_customer_delivery_fee(st, v_sub) end;
  if nullif(btrim(coalesce(p_coupon, '')), '') is not null then
    perform 1 from public.website_coupons c where c.storefront_id = st.id and c.code = upper(regexp_replace(p_coupon, '\s', '', 'g')) for update;
    v_coupon := public.website_coupon_check(st, p_coupon, auth.uid(), v_sub, o.id);
    if v_coupon->>'problem' is not null then raise exception '%', v_coupon->>'problem'; end if;
    v_disc := coalesce((v_coupon->>'discount')::numeric, 0);
  end if;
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
  if v_disc > 0 then
    insert into public.website_coupon_uses(order_id, coupon_id, customer_id, discount) values (o.id, (v_coupon->>'id')::uuid, auth.uid(), v_disc);
  end if;
  o := public.apply_cod_advance(o.id);
  perform public.notify_vendor_website_order(o.id);
  return o;
end $function$
;
CREATE OR REPLACE FUNCTION public.website_payment_prepare(p_user_id uuid, p_kind text, p_quantity integer DEFAULT NULL::integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare st public.vendor_storefronts; pay public.website_payments; v_paise integer;
begin
  st := public.website_payment_storefront(p_user_id);
  perform 1 from public.vendor_storefronts where id = st.id for update;
  v_paise := public.website_payment_price(st, p_kind, p_quantity);
  select * into pay from public.website_payments where storefront_id = st.id and kind = p_kind and method = 'razorpay' and status = 'created'
     and amount_paise = v_paise and coalesce(months, credits) = p_quantity and created_at > now() - interval '30 minutes' order by created_at desc limit 1;
  if pay.id is null then
    insert into public.website_payments(storefront_id, vendor_id, kind, months, credits, amount_paise, method, created_by)
    values (st.id, st.vendor_id, p_kind, case when p_kind = 'plan' then p_quantity end, case when p_kind = 'ai_credits' then p_quantity end, v_paise, 'razorpay', p_user_id) returning * into pay;
  end if;
  return jsonb_build_object('id', pay.id, 'amount_paise', pay.amount_paise, 'razorpay_order_id', pay.razorpay_order_id, 'status', pay.status);
end $function$
;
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
  perform 1 from public.vendors where id = st.vendor_id for update;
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
end $function$
;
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
    'custom_domain', public.website_plan_active(st), 'hide_badge', public.website_plan_active(st))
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
    'on_sale', s.subscription_plan_enabled and st.id is not null and not coalesce(st.free_access, false),
    'price', s.subscription_price, 'commission_percent', s.commission_percent,
    'months', jsonb_build_array(1, 3, 6, 12),
    'wallet_available', round(v_wallet, 2),
    'pending_payment_id', (select p.id from public.website_payments p where p.vendor_id = vid and p.method = 'razorpay' and p.status = 'created'
                              and p.razorpay_order_id is not null and p.created_at > now() - interval '2 days' order by p.created_at desc limit 1),
    'ai', case when st.id is not null then public.website_ai_left(st) end,
    'orders_30d', v_month.orders, 'sales_30d', v_month.sales,
    'commission_would_be_30d', round(v_month.sales * s.commission_percent / 100, 2),
    'payments', coalesce((select jsonb_agg(jsonb_build_object('id', p.id, 'kind', p.kind, 'months', p.months, 'credits', p.credits, 'amount', p.amount_paise / 100.0,
                                  'method', p.method, 'status', p.status, 'paid_at', p.paid_at, 'paid_on', to_char(p.paid_at at time zone 'Asia/Kolkata', 'YYYY-MM-DD'), 'period_end', p.period_end) order by p.paid_at desc)
        from (select * from public.website_payments x where x.vendor_id = vid and x.status in ('paid', 'refunded') order by x.paid_at desc limit 24) p), '[]'::jsonb));
end $function$
;
grant execute on function public.get_website_quote(uuid, uuid, jsonb, text, text) to authenticated, service_role;
revoke all on function public.get_website_quote(uuid, uuid, jsonb, text, text) from public, anon;
grant execute on function public.checkout_website_order(uuid, uuid, public.payment_method, jsonb, text, text, text, timestamptz) to authenticated, service_role;
revoke all on function public.checkout_website_order(uuid, uuid, public.payment_method, jsonb, text, text, text, timestamptz) from public, anon;
revoke all on function public.website_payment_prepare(uuid, text, integer) from public, anon, authenticated;
grant execute on function public.website_payment_prepare(uuid, text, integer) to service_role;
revoke all on function public.vendor_pay_website_from_wallet(text, integer) from public, anon, authenticated;
grant execute on function public.vendor_pay_website_from_wallet(text, integer) to authenticated, service_role;
alter table public.website_payments drop constraint if exists website_payments_tier_check, drop column if exists tier;
alter table public.vendor_storefronts drop constraint if exists vendor_storefronts_plan_tier_check, drop column if exists plan_tier;
drop table if exists public.website_plan_tiers;
CREATE OR REPLACE FUNCTION public.admin_list_website_payments(p_city_id uuid DEFAULT NULL::uuid, p_limit integer DEFAULT 200)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  if not (public.is_super_admin() or (p_city_id is not null and public.is_city_admin_for(p_city_id))) then raise exception 'Not allowed'; end if;
  return coalesce((select jsonb_agg(r order by r.paid_at desc) from (
    select p.id, p.kind, p.months, p.credits, p.amount_paise / 100.0 as amount, p.method, p.status, p.paid_at, p.period_start, p.period_end, p.note,
           p.razorpay_payment_id, v.id as vendor_id, v.name as vendor_name, v.city_id, st.slug
      from public.website_payments p left join public.vendors v on v.id = p.vendor_id left join public.vendor_storefronts st on st.id = p.storefront_id
     where p.status in ('paid', 'refunded') and (p_city_id is null or v.city_id = p_city_id)
     order by p.paid_at desc limit least(greatest(coalesce(p_limit, 200), 1), 1000)) r), '[]'::jsonb);
end $function$
;

commit;
