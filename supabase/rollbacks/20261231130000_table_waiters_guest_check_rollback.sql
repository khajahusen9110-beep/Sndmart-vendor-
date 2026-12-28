-- Rollback of 20261231130000_table_waiters_guest_check.sql: no guest check and no waiters any more. Waiters lose their access; orders, tables and QR codes stay.
begin;

drop trigger if exists trg_website_table_check on public.orders;
drop trigger if exists trg_website_table_step on public.orders;
CREATE OR REPLACE FUNCTION public.website_table_open_orders(p_table_id uuid)
 RETURNS SETOF orders
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  select * from public.orders o where o.table_id = p_table_id and o.status::text in ('pending', 'confirmed', 'preparing', 'ready')
     and (o.payment_method::text <> 'upi' or o.payment_status::text = 'paid')
$function$;
CREATE OR REPLACE FUNCTION public.website_table_find(st vendor_storefronts, p_code text)
 RETURNS website_tables
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  select t from public.website_tables t where t.storefront_id = st.id and t.code = lower(btrim(coalesce(p_code, '')))
$function$;
CREATE OR REPLACE FUNCTION public.get_storefront_table(p_storefront_id uuid, p_code text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare st public.vendor_storefronts; t public.website_tables; v_problem text;
begin
  select * into st from public.vendor_storefronts where id = p_storefront_id and status = 'live';
  t := public.website_table_find(st, p_code);
  if t.id is null then return null; end if;
  v_problem := public.website_table_problem(st, t, null, 0, null);
  return jsonb_build_object('name', t.name, 'on', v_problem is null, 'problem', v_problem, 'upi', st.accept_upi,
    'counter', coalesce((select s.counter_pay from public.website_table_settings s where s.storefront_id = st.id), true),
    'calls', coalesce((select jsonb_agg(c.kind order by c.kind) from public.website_table_calls c where c.table_id = t.id and c.done_at is null), '[]'::jsonb));
end $function$;
CREATE OR REPLACE FUNCTION public.storefront_table_call(p_storefront_id uuid, p_code text, p_kind text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare st public.vendor_storefronts; t public.website_tables; v_id uuid; v_user uuid;
begin
  if p_kind is null or p_kind not in ('waiter', 'bill') then raise exception 'Choose the waiter or the bill.'; end if;
  select * into st from public.vendor_storefronts where id = p_storefront_id and status = 'live';
  t := public.website_table_find(st, p_code);
  if public.website_table_problem(st, t, null, 0, null) is not null then raise exception 'This table is off now. Please talk to the staff.'; end if;
  if not exists (select 1 from public.website_table_calls c where c.table_id = t.id and c.kind = p_kind and c.done_at is null) then
    if not public.check_rate_limit('table:' || t.id::text, 'table_call', 6, 600) then
      raise exception 'You called several times. Please wait a few minutes or talk to the staff.';
    end if;
    insert into public.website_table_calls(table_id, kind) values (t.id, p_kind) on conflict do nothing returning id into v_id;
    if v_id is not null then
      select v.user_id into v_user from public.vendors v where v.id = st.vendor_id;
      if v_user is not null then
        perform public.create_user_notification(v_user, 'vendor', case when p_kind = 'bill' then t.name || ': bill please' else t.name || ' is calling' end,
          case when p_kind = 'bill' then format('%s asks for the bill.', t.name) else format('%s asks for the waiter.', t.name) end,
          jsonb_build_object('type', 'table_call', 'table_id', t.id, 'kind', p_kind));
      end if;
    end if;
  end if;
  return public.get_storefront_table(p_storefront_id, p_code);
end $function$;
CREATE OR REPLACE FUNCTION public.vendor_website_tables()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare vid uuid := public.current_vendor_id(); st public.vendor_storefronts; v public.vendors; s public.website_table_settings;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  select * into v from public.vendors where id = vid;
  select * into st from public.vendor_storefronts where vendor_id = vid;
  select * into s from public.website_table_settings where storefront_id = st.id;
  return jsonb_build_object(
    'fits', st.id is not null and public.website_tables_fit(v), 'live', coalesce(st.status = 'live', false),
    'allowed', st.id is not null and public.website_has_feature(st, 'table_ordering'), 'plan_name', public.website_feature_tier_name('table_ordering'),
    'enabled', coalesce(s.enabled, false), 'counter_pay', coalesce(s.counter_pay, true), 'upi', coalesce(st.accept_upi, false),
    'order_fee_percent', case when st.id is not null then public.website_effective_commission(st, v.city_id) end,
    -- the QR always opens the website's Sndmart address: sign-in and UPI work there
    'home_url', case when st.id is not null then 'https://' || st.slug || '.' || public.website_base_domain() end,
    'tables', coalesce((select jsonb_agg(jsonb_build_object('id', t.id, 'name', t.name, 'code', t.code,
        'calls', coalesce((select jsonb_agg(jsonb_build_object('id', c.id, 'kind', c.kind, 'at', c.created_at) order by c.created_at)
                             from public.website_table_calls c where c.table_id = t.id and c.done_at is null), '[]'::jsonb),
        'due', coalesce((select sum(o.total_amount) from public.website_table_open_orders(t.id) o where o.payment_method::text = 'cash' and o.status::text <> 'pending'), 0),
        'paid', coalesce((select sum(o.total_amount) from public.website_table_open_orders(t.id) o where o.payment_method::text <> 'cash'), 0),
        'orders', coalesce((select jsonb_agg(jsonb_build_object('id', o.id, 'number', o.order_number, 'status', o.status, 'total', o.total_amount,
              'paid', o.payment_method::text <> 'cash', 'at', o.created_at, 'note', o.notes,
              'customer', coalesce(nullif(split_part(btrim((select p.full_name from public.profiles p where p.id = o.customer_id)), ' ', 1), ''), 'Customer'),
              'items', (select jsonb_agg(jsonb_build_object('name', i.product_name, 'size', nullif(i.variant_label, ''), 'quantity', i.quantity, 'note', i.custom_note) order by i.created_at, i.product_name)
                          from public.order_items i where i.order_id = o.id)) order by o.created_at)
            from public.website_table_open_orders(t.id) o), '[]'::jsonb)) order by t.sort, t.created_at)
      from public.website_tables t where t.storefront_id = st.id), '[]'::jsonb));
end $function$;
CREATE OR REPLACE FUNCTION public.vendor_close_table(p_table_id uuid, p_due numeric DEFAULT NULL::numeric)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare st public.vendor_storefronts := public.vendor_tables_site(false); o record; n int := 0; v_due numeric;
begin
  perform 1 from public.website_tables where id = p_table_id and storefront_id = st.id for update;
  if not found then raise exception 'Table not found.'; end if;
  if exists (select 1 from public.website_table_open_orders(p_table_id) x where x.status::text = 'pending') then
    raise exception 'This table has a new order. Accept or reject it first.';
  end if;
  select coalesce(sum(x.total_amount), 0) into v_due from public.website_table_open_orders(p_table_id) x where x.payment_method::text = 'cash';
  if p_due is not null and p_due <> v_due then raise exception 'The bill is now Rs %. Please check it again.', trim_scale(v_due); end if;
  for o in select x.id, x.table_name from public.website_table_open_orders(p_table_id) x order by x.created_at loop
    perform public.transition_order_status(o.id, 'delivered', auth.uid(), 'Served at ' || o.table_name || ', bill closed');
    n := n + 1;
  end loop;
  update public.website_table_calls set done_at = now(), done_by = auth.uid() where table_id = p_table_id and done_at is null;
  return public.vendor_website_tables() || jsonb_build_object('closed', n);
end $function$;
CREATE OR REPLACE FUNCTION public.vendor_save_table_settings(p_enabled boolean, p_counter_pay boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare st public.vendor_storefronts := public.vendor_tables_site(coalesce(p_enabled, false));
begin
  if coalesce(p_enabled, false) and not exists (select 1 from public.website_tables t where t.storefront_id = st.id) then raise exception 'Add your tables first.'; end if;
  if not coalesce(p_counter_pay, true) and not st.accept_upi then raise exception 'Turn on UPI in the website settings first, or keep "pay at the counter" on.'; end if;
  insert into public.website_table_settings(storefront_id, enabled, counter_pay) values (st.id, coalesce(p_enabled, false), coalesce(p_counter_pay, true))
  on conflict (storefront_id) do update set enabled = excluded.enabled, counter_pay = excluded.counter_pay, updated_at = now();
  return public.vendor_website_tables();
end $function$;
CREATE OR REPLACE FUNCTION public.website_table_problem(st vendor_storefronts, t website_tables, p_payment text, p_lead_hours integer, p_for timestamp with time zone)
 RETURNS text
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  select case
    when t.id is null or not public.website_tables_on(st) then 'Ordering from this table is off now. Please order at the counter.'
    when p_payment = 'upi' and not st.accept_upi then 'Please pay at the counter.'
    when p_payment = 'cash' and not coalesce((select s.counter_pay from public.website_table_settings s where s.storefront_id = st.id), true) then 'Please pay by UPI to order from this table.'
    when p_for is not null then 'An order from the table is for now. A time cannot be chosen.'
    when coalesce(p_lead_hours, 0) > 0 then 'An item in your cart is made to order and cannot be ordered at the table.' end
$function$;
CREATE OR REPLACE FUNCTION public.checkout_website_order(p_storefront_id uuid, p_address_id uuid, p_payment_method payment_method, p_items jsonb, p_notes text DEFAULT NULL::text, p_fulfilment text DEFAULT 'delivery'::text, p_coupon text DEFAULT NULL::text, p_scheduled_for timestamp with time zone DEFAULT NULL::timestamp with time zone, p_use_points boolean DEFAULT false, p_referral text DEFAULT NULL::text, p_table text DEFAULT NULL::text)
 RETURNS orders
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  o public.orders; st public.vendor_storefronts; v public.vendors; a public.customer_addresses; me public.profiles; l record;
  v_sub numeric := 0; v_gateway numeric := 0; v_fee numeric; v_charge numeric; v_commission numeric; v_distance numeric := 0; v_reason text; v_sig text; v_dup uuid;
  v_cod_limit numeric; v_pickup boolean := coalesce(p_fulfilment, 'delivery') = 'pickup' or p_table is not null; v_tbl public.website_tables; v_money jsonb; v_disc numeric := 0; v_lead int := 0; v_lines jsonb := '[]'::jsonb;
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
  if p_table is not null then
    v_tbl := public.website_table_find(st, p_table);
    v_reason := public.website_table_problem(st, v_tbl, p_payment_method::text, 0, p_scheduled_for);
  else
    v_reason := public.storefront_fulfilment_problem(st, p_fulfilment);
  end if;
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
  -- at a table the hotel sees the customer and accepts each order itself
  if p_payment_method = 'cash' and v_tbl.id is null and not public.customer_cod_allowed(auth.uid()) then
    raise exception 'Cash on Delivery is not available on your account due to repeated cancelled orders. Please pay online with UPI.';
  end if;
  if v.latitude is not null and a.lat is not null then v_distance := public.fee_distance_km(a.lng, a.lat, v.longitude, v.latitude); end if;
  v_charge := case when v_pickup then 0 else public.website_order_delivery_charge(v, v_distance) end;
  v_reason := public.storefront_closed_reason(st, v_charge);
  if v_reason is not null then raise exception '%', v_reason; end if;
  perform public.advance_hold_begin(p_payment_method::text);
  insert into public.orders(customer_id, vendor_id, address_id, city_id, city_name_snapshot, payment_method, payment_status, subtotal, discount_amount,
                            delivery_fee, handling_fee, platform_fee, total_amount, commission_amount, vendor_amount, notes, placed_at,
                            channel, storefront_id, brand, delivery_distance_km, fulfilment, table_id, table_name)
  values (auth.uid(), v.id, a.id, v.city_id, (select name from public.cities where id = v.city_id), p_payment_method, 'pending', 0, 0,
          0, 0, 0, 0, 0, 0, p_notes, now(), 'website', st.id, 'sndmart', v_distance, case when v_pickup then 'pickup' else 'delivery' end, v_tbl.id, v_tbl.name)
  returning * into o;
  for l in select * from public.website_cart_lines(st, p_items) loop
    insert into public.order_items(order_id, product_id, variant_id, product_name, variant_label, quantity, unit_price, total_price, vendor_id, custom_note, custom_photo_path)
    values (o.id, l.product_id, l.variant_id, l.product_name, l.variant_label, l.quantity, l.unit_price, l.quantity * l.unit_price, v.id, l.custom_note, l.custom_photo_path);
    v_sub := v_sub + l.quantity * l.unit_price; v_lead := greatest(v_lead, l.lead_hours);
    v_lines := v_lines || jsonb_build_object('product_id', l.product_id, 'variant_id', l.variant_id, 'quantity', l.quantity, 'unit_price', l.unit_price);
  end loop;
  v_reason := case when v_tbl.id is not null then public.website_table_problem(st, v_tbl, null, v_lead, null) else public.website_schedule_problem(st, v_lead, p_scheduled_for) end;
  if v_reason is not null then raise exception '%', v_reason; end if;
  if not v_pickup then perform public.assert_delivery_allowed(v.city_id, v_distance, v_sub); end if;
  -- the minimum order, the km limit and the cash switch are about deliveries
  v_reason := case when v_tbl.id is null then public.storefront_order_problem(st, p_payment_method::text, v_sub, v_distance) end;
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
  if p_payment_method = 'cash' and v_tbl.id is null and public.website_vendor_kind(v) = 'shop' then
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
  if v_tbl.id is not null and p_payment_method = 'cash' then
    -- paid at the counter: no advance, so the new-order alerts go out now
    perform set_config('sndmart.advance_hold', 'false', true);
    perform public.notify_new_order_alerts(o.id);
  else
    o := public.apply_cod_advance(o.id);
  end if;
  perform public.notify_vendor_website_order(o.id);
  return o;
end $function$;
CREATE OR REPLACE FUNCTION public.get_website_quote(p_storefront_id uuid, p_address_id uuid, p_items jsonb, p_fulfilment text DEFAULT 'delivery'::text, p_coupon text DEFAULT NULL::text, p_use_points boolean DEFAULT false, p_referral text DEFAULT NULL::text, p_table text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare st public.vendor_storefronts; v public.vendors; a public.customer_addresses; sub numeric := 0; d numeric := 0; fee numeric; charge numeric; lines jsonb;
        v_pickup boolean := coalesce(p_fulfilment, 'delivery') = 'pickup' or p_table is not null; v_tbl public.website_tables; money jsonb; disc numeric; reason text; v_lead int; v_missing text;
begin
  if auth.uid() is null then raise exception 'Authentication required'; end if;
  select * into st from public.vendor_storefronts where id = p_storefront_id;
  if st.id is null then raise exception 'Website not found'; end if;
  select * into v from public.vendors where id = st.vendor_id;
  if p_table is not null then v_tbl := public.website_table_find(st, p_table); end if;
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
                            'table', v_tbl.name,
                            'problem', coalesce(case when p_table is not null then public.website_table_problem(st, v_tbl, null, v_lead, null)
                                                     else coalesce(public.storefront_fulfilment_problem(st, p_fulfilment), public.storefront_order_problem(st, null, sub, d)) end, v_missing,
                                                case when money->'referral'->>'problem' is not null or (money->'points'->>'used')::int = 0 and coalesce(p_use_points, false) then money->>'problem' end),
                            'lead_hours', v_lead,
                            'min_order', case when p_table is null then st.min_order_amount else 0 end,
                            'cash', case when p_table is null then st.accept_cash else coalesce((select s.counter_pay from public.website_table_settings s where s.storefront_id = st.id), true) end, 'upi', st.accept_upi,
                            'accepting_orders', reason is null,
                            'closed_reason', reason);
end $function$;
CREATE OR REPLACE FUNCTION public.notify_vendor_website_order(p_order_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare o public.orders; v_user uuid;
begin
  select * into o from public.orders where id = p_order_id;
  if o.id is null or o.channel is distinct from 'website' or o.delivery_by is distinct from 'vendor' or o.status::text <> 'pending' then return; end if;
  -- not yet a real order: waiting for the UPI payment or for the advance
  if o.advance_state = 'awaiting' or (o.payment_method::text = 'upi' and o.payment_status::text is distinct from 'paid') then return; end if;
  select v.user_id into v_user from public.vendors v where v.id = o.vendor_id;
  if v_user is null or exists (select 1 from public.notifications n where n.user_id = v_user and n.data->>'event' = 'vendor_new_website_order' and n.data->>'order_id' = o.id::text) then return; end if;
  perform public.create_user_notification(v_user, 'vendor', 'New Order - Please Prepare (' || coalesce(o.table_name, 'your website') || ')',
    format(case when o.table_name is not null then 'Order #%s, Rs %s. The customer is at the table: accept it now.' else 'Order #%s from your website, Rs %s. Accept it within 15 minutes.' end,
           coalesce(o.order_number, left(o.id::text, 6)), trim_scale(round(o.total_amount, 2))),
    jsonb_build_object('type', 'new_order', 'event', 'vendor_new_website_order', 'order_id', o.id, 'status', o.status, 'city_id', o.city_id));
end $function$;
CREATE OR REPLACE FUNCTION public.guard_order_money_columns()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public'
AS $function$
begin
  if public.is_privileged_writer()
     or (old.city_id is not null and public.is_city_admin_for(old.city_id))
     or coalesce(current_setting('sndmart.internal_checkout', true), 'false') = 'true' then
    return new;
  end if;
  if new.total_amount is distinct from old.total_amount or new.subtotal is distinct from old.subtotal
     or new.discount_amount is distinct from old.discount_amount or new.delivery_fee is distinct from old.delivery_fee
     or new.handling_fee is distinct from old.handling_fee or new.commission_amount is distinct from old.commission_amount
     or new.vendor_amount is distinct from old.vendor_amount or new.payment_status is distinct from old.payment_status
     or new.payment_method is distinct from old.payment_method or new.vendor_id is distinct from old.vendor_id
     or new.delivery_partner_id is distinct from old.delivery_partner_id or new.city_id is distinct from old.city_id
     or new.address_id is distinct from old.address_id or new.customer_id is distinct from old.customer_id
     or new.wallet_used_amount is distinct from old.wallet_used_amount or new.cashback_amount is distinct from old.cashback_amount
     or new.item_refund_amount is distinct from old.item_refund_amount
     or new.advance_amount is distinct from old.advance_amount or new.advance_total is distinct from old.advance_total or new.advance_state is distinct from old.advance_state or new.cod_amount is distinct from old.cod_amount
     or new.channel is distinct from old.channel or new.storefront_id is distinct from old.storefront_id
     or new.vendor_delivery_charge is distinct from old.vendor_delivery_charge
     or new.fulfilment is distinct from old.fulfilment
     or new.table_name is distinct from old.table_name or (new.table_id is distinct from old.table_id and new.table_id is not null)
     or new.delivery_by is distinct from old.delivery_by then
    raise exception 'Order amounts, payment and assignment can only be changed by the server or an admin' using errcode = '42501';
  end if;
  return new;
end;
$function$;
CREATE OR REPLACE FUNCTION public.notify_order_status_change()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare vendor_user uuid; v_vendor_id uuid; v_hide_from_vendor boolean;
begin
  if new.status is not distinct from old.status then return new; end if;
  v_hide_from_vendor := (new.payment_method = 'upi' and new.payment_status is distinct from 'paid');

  v_vendor_id := new.vendor_id;
  IF v_vendor_id IS NULL THEN
    SELECT vendor_id INTO v_vendor_id FROM public.order_items WHERE order_id = new.id AND vendor_id IS NOT NULL LIMIT 1;
  END IF;
  select user_id into vendor_user from public.vendors where id=v_vendor_id;

  if vendor_user is not null and new.status != 'preparing' and not v_hide_from_vendor
     -- the shop accepted its own website order: no need to tell it again
     and not (new.channel = 'website' and new.status = 'confirmed' and auth.uid() is not distinct from vendor_user) then
    perform public.notify_vendor_order_event(new.id, vendor_user);
  end if;
  if new.customer_id is not null and new.status::text <> 'pending' then
    perform public.notify_customer_order_event(new.id,
      case when new.table_name is not null and new.status::text in ('ready', 'delivered') then new.status::text || '_table'
           when new.fulfilment = 'pickup' and new.status::text in ('ready', 'delivered') then new.status::text || '_pickup'
           when new.delivery_by = 'vendor' and new.status::text in ('ready', 'out_for_delivery')
           then new.status::text || '_own' else new.status::text end);
  end if;
  return new;
end; $function$;
CREATE OR REPLACE FUNCTION public.vendor_finish_table_order(p_order_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare vid uuid := public.current_vendor_id(); o public.orders;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  select * into o from public.orders where id = p_order_id and vendor_id = vid for update;
  if o.id is null then raise exception 'Order not found'; end if;
  if o.table_name is null then raise exception 'This is not a table order.'; end if;
  if o.status::text = 'delivered' then return jsonb_build_object('ok', true, 'already', true); end if;
  perform public.transition_order_status(o.id, 'delivered', auth.uid(), 'Served at ' || o.table_name);
  return jsonb_build_object('ok', true);
end $function$;
CREATE OR REPLACE FUNCTION public.auto_send_vendor_fcm_push()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_vendor_id uuid;
  v_token text;
  v_firebase_project text;
  v_function_url text;
  v_payload jsonb;
begin
  if new.user_type = 'vendor' then
    select v.id into v_vendor_id from public.vendors v where v.user_id = new.user_id limit 1;
    if v_vendor_id is null then return new; end if;

    select fcm_token, firebase_project into v_token, v_firebase_project
    from public.vendor_fcm_tokens
    where vendor_id = v_vendor_id::text and is_active = true
    order by updated_at desc nulls last limit 1;
    if v_token is null then return new; end if;

    v_function_url := case
      when v_firebase_project = 'native_vendor' then 'https://zennmoughfhennwgecgo.supabase.co/functions/v1/send-fcm-vendor-native'
      else 'https://zennmoughfhennwgecgo.supabase.co/functions/v1/send-fcm-order-alert'
    end;

    v_payload := coalesce(new.data, '{}'::jsonb) || jsonb_build_object('token', v_token, 'title', new.title, 'message', new.body);

    perform net.http_post(url := v_function_url, headers := public.internal_push_headers(), body := v_payload);

  elsif new.user_type in ('customer', 'delivery_partner', 'city_admin') then
    select fcm_token, firebase_project into v_token, v_firebase_project
    from public.device_tokens
    where user_id = new.user_id::text and user_type = new.user_type and active = true
    order by updated_at desc nulls last limit 1;
    if v_token is null then return new; end if;

    v_function_url := case
      when v_firebase_project = 'native' then 'https://zennmoughfhennwgecgo.supabase.co/functions/v1/send-fcm-vendor-native'
      else 'https://zennmoughfhennwgecgo.supabase.co/functions/v1/send-fcm-order-alert'
    end;

    v_payload := coalesce(new.data, '{}'::jsonb) || jsonb_build_object('token', v_token, 'title', new.title, 'message', new.body);

    perform net.http_post(url := v_function_url, headers := public.internal_push_headers(), body := v_payload);
  end if;

  return new;
end;
$function$;
CREATE OR REPLACE FUNCTION public.register_my_vendor_device_token(p_token text, p_email text DEFAULT NULL::text, p_device_id text DEFAULT NULL::text)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_vendor_id uuid; v_type text;
  v_old public.vendor_fcm_tokens;
begin
  if nullif(trim(p_token), '') is null then
    raise exception 'FCM token required';
  end if;

  select id, vendor_type::text into v_vendor_id, v_type
  from public.vendors
  where user_id = auth.uid() and is_active = true
    and (vendor_type = 'hotel'::public.vendor_type or store_category_id is not null
         or exists (select 1 from public.vendor_storefronts s where s.vendor_id = vendors.id))
  order by (vendor_type = 'hotel'::public.vendor_type) desc
  limit 1;
  if v_vendor_id is null then
    raise exception 'Vendor not found';
  end if;

  select * into v_old from public.vendor_fcm_tokens where vendor_id = v_vendor_id::text;

  delete from public.vendor_fcm_tokens
  where fcm_token = p_token and vendor_id <> v_vendor_id::text;

  insert into public.vendor_fcm_tokens (vendor_id, vendor_type, vendor_email, fcm_token, platform, is_active, firebase_project, device_id, updated_at)
  values (v_vendor_id::text, v_type, p_email, p_token, 'android', true, 'native_vendor', p_device_id, now())
  on conflict (vendor_id) do update
    set fcm_token = excluded.fcm_token,
        vendor_type = excluded.vendor_type,
        vendor_email = coalesce(excluded.vendor_email, public.vendor_fcm_tokens.vendor_email),
        platform = 'android',
        is_active = true,
        firebase_project = 'native_vendor',
        device_id = excluded.device_id,
        updated_at = now();

  if v_old.id is not null
     and v_old.is_active
     and v_old.fcm_token <> p_token
     and v_old.firebase_project = 'native_vendor'
     and v_old.device_id is distinct from p_device_id then
    begin
      perform net.http_post(
        url := 'https://zennmoughfhennwgecgo.supabase.co/functions/v1/send-fcm-vendor-native',
        headers := public.internal_push_headers(),
        body := jsonb_build_object(
          'token', v_old.fcm_token,
          'order_id', 'force_logout',
          'title', 'Logged out',
          'message', 'Your Sndmart Vendor account was opened on another phone.'
        )
      );
    exception when others then
      raise warning 'force logout push failed: %', sqlerrm;
    end;
  end if;

  return true;
end;
$function$;
CREATE OR REPLACE FUNCTION public.staff_need(p_what text)
 RETURNS vendor_staff
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare s public.vendor_staff := public.staff_row(); st public.vendor_storefronts;
begin
  if s.id is null then raise exception 'Staff access required' using errcode = '42501'; end if;
  select * into st from public.vendor_storefronts where vendor_id = s.vendor_id;
  if st.id is null or not public.website_has_feature(st, 'staff_accounts') then raise exception 'The shop''s plan has ended. Please talk to the owner.'; end if;
  if (p_what = 'orders' and s.role not in ('orders', 'manager')) or (p_what = 'stock' and s.role not in ('stock', 'manager'))
     or (p_what = 'numbers' and s.role <> 'manager') then raise exception 'Your role cannot do this.' using errcode = '42501'; end if;
  return s;
end $function$;
CREATE OR REPLACE FUNCTION public.staff_me()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare s public.vendor_staff := public.staff_row(); v public.vendors; st public.vendor_storefronts;
begin
  if s.id is null then return null; end if;
  select * into v from public.vendors where id = s.vendor_id;
  select * into st from public.vendor_storefronts where vendor_id = v.id;
  return jsonb_build_object('staff_id', s.id, 'name', s.name, 'role', s.role, 'vendor_id', v.id, 'vendor_name', v.name, 'kind', coalesce(public.website_vendor_kind(v), 'hotel'),
    'can_orders', s.role in ('orders', 'manager'), 'can_stock', s.role in ('stock', 'manager'), 'can_numbers', s.role = 'manager',
    -- the plan ended: the staff screens close until the owner renews
    'plan_ok', st.id is not null and public.website_has_feature(st, 'staff_accounts'));
end $function$;
CREATE OR REPLACE FUNCTION public.staff_list_orders()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare s public.vendor_staff := public.staff_need('orders');
begin
  return coalesce((select jsonb_agg(jsonb_build_object('id', o.id, 'order_number', o.order_number, 'status', o.status, 'channel', coalesce(o.channel, 'app'),
      'fulfilment', o.fulfilment, 'table', o.table_name, 'created_at', o.created_at, 'scheduled_for', o.scheduled_for, 'total', o.total_amount, 'payment_method', o.payment_method,
      'note', coalesce(o.cooking_instructions, o.notes),
      'items', (select jsonb_agg(jsonb_build_object('name', i.product_name, 'size', i.variant_label, 'quantity', i.quantity, 'note', i.custom_note) order by i.created_at)
                  from public.order_items i where i.order_id = o.id)) order by o.created_at desc)
    from (select * from public.orders x where x.vendor_id = s.vendor_id
            and (x.created_at >= date_trunc('day', now() at time zone 'Asia/Kolkata') at time zone 'Asia/Kolkata'
                 or x.status in ('pending', 'confirmed', 'preparing', 'ready'))
          order by x.created_at desc limit 150) o), '[]'::jsonb);
end $function$;
CREATE OR REPLACE FUNCTION public.vendor_add_staff(p_name text, p_phone text, p_role text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare vid uuid := public.current_vendor_id(); st public.vendor_storefronts; v_phone text := public.staff_phone(p_phone);
        v_name text := nullif(btrim(coalesce(p_name, '')), ''); v_id uuid; v_owner_phone text;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  select * into st from public.vendor_storefronts where vendor_id = vid;
  if st.id is null then raise exception 'Create your website first.'; end if;
  perform public.website_need_feature(st, 'staff_accounts');
  if v_name is null or length(v_name) > 60 then raise exception 'The name must have 1 to 60 characters.'; end if;
  if v_phone is null then raise exception 'Enter a correct mobile number.'; end if;
  if p_role not in ('orders', 'stock', 'manager') then raise exception 'Choose a role.'; end if;
  select public.staff_phone(coalesce(v.phone, (select pr.phone from public.profiles pr where pr.id = v.user_id))) into v_owner_phone from public.vendors v where v.id = vid;
  if v_phone = v_owner_phone then raise exception 'This is your own number.'; end if;
  if (select count(*) from public.vendor_staff s where s.vendor_id = vid and s.status <> 'removed') >= 10 then raise exception 'Up to 10 staff in one shop.'; end if;
  if exists (select 1 from public.vendor_staff s where s.vendor_id = vid and s.phone = v_phone and s.status <> 'removed') then raise exception 'This number is already in your staff.'; end if;
  insert into public.vendor_staff(vendor_id, name, phone, role) values (vid, v_name, v_phone, p_role) returning id into v_id;
  return public.vendor_list_staff() || jsonb_build_object('code', public.staff_new_code(v_id), 'code_for', v_id);
end $function$;
CREATE OR REPLACE FUNCTION public.vendor_set_staff_role(p_staff_id uuid, p_role text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare vid uuid := public.current_vendor_id();
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  if p_role not in ('orders', 'stock', 'manager') then raise exception 'Choose a role.'; end if;
  update public.vendor_staff set role = p_role where id = p_staff_id and vendor_id = vid and status <> 'removed';
  return public.vendor_list_staff();
end $function$;
CREATE OR REPLACE FUNCTION public.vendor_remove_staff(p_staff_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare vid uuid := public.current_vendor_id();
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  update public.vendor_staff set status = 'removed', removed_at = now(), code_hash = null where id = p_staff_id and vendor_id = vid and status <> 'removed';
  return public.vendor_list_staff();
end $function$;
CREATE OR REPLACE FUNCTION public.vendor_list_staff()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare vid uuid := public.current_vendor_id(); st public.vendor_storefronts;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  select * into st from public.vendor_storefronts where vendor_id = vid;
  return jsonb_build_object('allowed', st.id is not null and public.website_has_feature(st, 'staff_accounts'),
    'plan_name', public.website_feature_tier_name('staff_accounts'),
    'staff', coalesce((select jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name, 'phone', s.phone, 'role', s.role, 'status', s.status,
                                                           'code_valid', s.status = 'invited' and s.code_expires_at > now(), 'joined_at', s.joined_at) order by s.created_at)
                         from public.vendor_staff s where s.vendor_id = vid and s.status <> 'removed'), '[]'::jsonb));
end $function$;
CREATE OR REPLACE FUNCTION public.website_feature_list()
 RETURNS TABLE(key text, label text, area text)
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO ''
AS $function$
  values
    ('website', 'Your own website and Sndmart subdomain', 'website'), ('templates', 'Designs, colours and fonts', 'website'),
    ('ai_basic', 'AI designer and writer (uses credits)', 'ai'), ('products', 'Products, sizes and stock', 'business'),
    ('orders', 'Orders, delivery and pickup', 'business'), ('table_ordering', 'QR ordering at the tables', 'business'), ('coupons', 'Coupons', 'marketing'),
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
drop function if exists public.vendor_switch_table(uuid, boolean),
  public.vendor_table_log(),
  public.website_table_note(uuid, text, uuid, text, text, text),
  public.staff_register_device(text),
  public.staff_set_duty(boolean),
  public.vendor_unblock_guest(uuid),
  public.vendor_set_waiter_tables(uuid, uuid[]),
  public.vendor_save_table_rules(jsonb),
  public.vendor_save_table_place(double precision, double precision, double precision),
  public.table_close(uuid, numeric),
  public.table_move(uuid, uuid),
  public.table_order_cancel(uuid),
  public.table_order_served(uuid),
  public.table_guest_missing(uuid),
  public.table_guest_here(uuid),
  public.table_call_done(uuid),
  public.staff_tables(),
  public.website_tables_answer(boolean),
  public.website_tables_actor(text),
  public.website_tables_json(public.vendor_storefronts, boolean, uuid),
  public.staff_plan_ok(public.vendor_staff, public.vendor_storefronts),
  public.storefront_table_checkin(uuid, text, jsonb, text),
  public.website_table_signs(public.website_tables, uuid),
  public.trg_website_table_check(),
  public.trg_website_table_step(),
  public.website_table_order_in(uuid),
  public.website_table_guest_yes(public.website_tables, uuid, text, boolean),
  public.website_table_set_status(uuid, text, text, text),
  public.website_table_alert(public.vendor_storefronts, public.website_tables, text, text, text, jsonb, text),
  public.website_staff_reachable(public.vendor_staff),
  public.website_table_guest_problem(public.vendor_storefronts, public.website_tables, uuid, text),
  public.website_table_gate(public.vendor_storefronts, public.website_tables, uuid),
  public.website_table_blocked(uuid, uuid, text),
  public.website_table_locates(public.vendor_storefronts),
  public.website_table_map_ok(public.vendor_storefronts),
  public.website_table_place(public.vendor_storefronts),
  public.website_table_session(public.website_tables, uuid),
  public.website_table_away(integer),
  public.website_table_risk_text(text),
  public.website_table_rules(uuid),
  public.website_table_pin(public.website_tables);

-- orders that still wait for the guest check are normal new orders again
drop index if exists public.orders_table_now;
alter table public.orders drop column if exists table_check, drop column if exists table_served_at;
drop table if exists public.website_table_log;
drop table if exists public.website_table_blocks;
drop table if exists public.website_table_guests;
delete from public.website_table_calls where kind not in ('waiter', 'bill');
alter table public.website_table_calls drop column if exists called_at, drop column if exists times, drop constraint if exists website_table_calls_kind_check;
alter table public.website_table_calls add constraint website_table_calls_kind_check check (kind in ('waiter', 'bill'));
alter table public.website_table_settings drop column if exists guest_check, drop column if exists location_check, drop column if exists auto_accept, drop column if exists waiter_bill,
  drop column if exists upi_pay, drop column if exists radius_m, drop column if exists session_minutes, drop column if exists lat, drop column if exists lng, drop column if exists place_at;
alter table public.website_tables drop column if exists salt, drop column if exists visit, drop column if exists waiter_id, drop column if exists is_on;
delete from public.device_tokens where user_type = 'vendor_staff';
delete from public.vendor_staff where role = 'waiter';
alter table public.vendor_staff drop column if exists duty_at, drop constraint if exists vendor_staff_role_check;
alter table public.vendor_staff add constraint vendor_staff_role_check check (role in ('orders', 'stock', 'manager'));
commit;
