-- Undo of 20261229100000_website_categories.sql. Extra photos and details of products are deleted; designs go back to the first six.
delete from public.website_templates where key in ('kirana', 'dairy', 'vegetables-fruits', 'dry-fruits', 'meat-fish', 'bakery-sweets', 'stationery', 'baby-kids', 'pets', 'beauty', 'home-kitchen', 'hardware', 'electrical', 'plumbing', 'sports-toys', 'automobile', 'agri', 'pooja', 'cleaning', 'ice-cream', 'gifts-flowers', 'personalised', 'printing', 'electronics', 'footwear', 'jewellery', 'watches', 'bags', 'furniture', 'quick-shop', 'fresh-farm', 'clean-home', 'royal-gold', 'soft-blush', 'street-style', 'tech-night', 'pro-tools', 'happy-play', 'craft-studio');
update public.website_templates set layout = case layout when 'market' then 'modern' when 'boutique' then 'bold' when 'catalog' then 'classic' else 'modern' end
 where layout in ('market', 'boutique', 'catalog', 'studio');
drop function if exists public.checkout_website_order(uuid, uuid, public.payment_method, jsonb, text, text, text, timestamptz);
CREATE OR REPLACE FUNCTION public.checkout_website_order(p_storefront_id uuid, p_address_id uuid, p_payment_method payment_method, p_items jsonb, p_notes text DEFAULT NULL::text, p_fulfilment text DEFAULT 'delivery'::text, p_coupon text DEFAULT NULL::text)
 RETURNS orders
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  o public.orders; st public.vendor_storefronts; v public.vendors; a public.customer_addresses; me public.profiles; l record;
  v_sub numeric := 0; v_fee numeric; v_charge numeric; v_commission numeric; v_distance numeric := 0; v_reason text; v_sig text; v_dup uuid;
  v_cod_limit numeric; v_pickup boolean := coalesce(p_fulfilment, 'delivery') = 'pickup'; v_coupon jsonb; v_disc numeric := 0;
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
    insert into public.order_items(order_id, product_id, variant_id, product_name, variant_label, quantity, unit_price, total_price, vendor_id, custom_note)
    values (o.id, l.product_id, l.variant_id, l.product_name, l.variant_label, l.quantity, l.unit_price, l.quantity * l.unit_price, v.id, l.custom_note);
    v_sub := v_sub + l.quantity * l.unit_price;
  end loop;
  if not v_pickup then perform public.assert_delivery_allowed(v.city_id, v_distance, v_sub); end if;
  v_reason := public.storefront_order_problem(st, p_payment_method::text, v_sub, v_distance);
  if v_reason is not null then raise exception '%', v_reason; end if;
  v_fee := case when v_pickup then 0 else public.storefront_customer_delivery_fee(st, v_sub) end;
  if nullif(btrim(coalesce(p_coupon, '')), '') is not null then
    -- one checkout at a time per coupon, so a limit cannot be passed by two orders at once
    perform 1 from public.website_coupons c where c.storefront_id = st.id and c.code = upper(regexp_replace(p_coupon, '\s', '', 'g')) for update;
    v_coupon := public.website_coupon_check(st, p_coupon, auth.uid(), v_sub, o.id);
    if v_coupon->>'problem' is not null then raise exception '%', v_coupon->>'problem'; end if;
    v_disc := coalesce((v_coupon->>'discount')::numeric, 0);
  end if;
  -- the coupon is the shop's money: commission is taken on what the customer really paid for the items
  v_commission := round((v_sub - v_disc) * public.website_effective_commission(st, v.city_id) / 100, 2);
  if p_payment_method = 'cash' and public.website_vendor_kind(v) = 'shop' then
    v_cod_limit := least(coalesce((select cc.cod_limit from public.city_store_categories cc where cc.city_id = v.city_id and cc.category_id = v.store_category_id), 1000000000),
                         coalesce(v.store_cod_limit, 1000000000));
    if v_sub - v_disc + v_fee > v_cod_limit then
      raise exception 'Cash on delivery is available only for orders up to Rs % here. Please pay with UPI.', trim_scale(v_cod_limit);
    end if;
  end if;
  perform set_config('sndmart.internal_checkout', 'true', true);
  update public.orders set subtotal = v_sub, discount_amount = v_disc, delivery_fee = v_fee, total_amount = v_sub - v_disc + v_fee, commission_amount = v_commission,
                           vendor_amount = v_sub - v_disc - v_commission + v_fee, vendor_delivery_charge = v_charge, updated_at = now()
   where id = o.id returning * into o;
  if v_disc > 0 then
    insert into public.website_coupon_uses(order_id, coupon_id, customer_id, discount) values (o.id, (v_coupon->>'id')::uuid, auth.uid(), v_disc);
  end if;
  o := public.apply_cod_advance(o.id);
  perform public.notify_vendor_website_order(o.id);
  return o;
end $function$;
revoke all on function public.checkout_website_order(uuid, uuid, public.payment_method, jsonb, text, text, text) from public, anon, authenticated, service_role;
grant execute on function public.checkout_website_order(uuid, uuid, public.payment_method, jsonb, text, text, text) to authenticated, service_role;

CREATE OR REPLACE FUNCTION public.get_website_quote(p_storefront_id uuid, p_address_id uuid, p_items jsonb, p_fulfilment text DEFAULT 'delivery'::text, p_coupon text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare st public.vendor_storefronts; v public.vendors; a public.customer_addresses; sub numeric := 0; d numeric := 0; fee numeric; charge numeric; lines jsonb; v_pickup boolean := coalesce(p_fulfilment, 'delivery') = 'pickup'; cp jsonb; disc numeric; reason text;
begin
  if auth.uid() is null then raise exception 'Authentication required'; end if;
  select * into st from public.vendor_storefronts where id = p_storefront_id;
  if st.id is null then raise exception 'Website not found'; end if;
  select * into v from public.vendors where id = st.vendor_id;
  select coalesce(jsonb_agg(to_jsonb(l)), '[]'::jsonb), coalesce(sum(l.quantity * l.unit_price), 0) into lines, sub from public.website_cart_lines(st, p_items) l;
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
                            'problem', coalesce(public.storefront_fulfilment_problem(st, p_fulfilment), public.storefront_order_problem(st, null, sub, d)),
                            'min_order', st.min_order_amount, 'cash', st.accept_cash, 'upi', st.accept_upi,
                            'accepting_orders', reason is null,
                            'closed_reason', reason);
end $function$;

drop function if exists public.website_cart_lines(public.vendor_storefronts, jsonb, boolean);
CREATE OR REPLACE FUNCTION public.website_cart_lines(p_storefront vendor_storefronts, p_items jsonb)
 RETURNS TABLE(product_id uuid, variant_id uuid, product_name text, variant_label text, quantity numeric, unit_price numeric, custom_note text)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare x jsonb; v_left numeric; v_vendor public.vendors; pr public.products; pv public.product_variants; qty numeric; unit numeric; note text; problem text;
begin
  if jsonb_typeof(p_items) is distinct from 'array' or jsonb_array_length(p_items) = 0 then raise exception 'Cart is empty'; end if;
  if jsonb_array_length(p_items) > 60 then raise exception 'Too many items in one order'; end if;
  select * into v_vendor from public.vendors where id = p_storefront.vendor_id;
  for x in select * from jsonb_array_elements(p_items) loop
    qty := coalesce((x->>'quantity')::numeric, 0);
    if qty <= 0 or qty > 50 or qty <> trunc(qty) then raise exception 'Invalid quantity'; end if;
    pr := null; pv := null;
    select * into pr from public.products p where p.id = (x->>'product_id')::uuid and p.vendor_id = p_storefront.vendor_id and p.is_active and p.is_available;
    if pr.id is null then
      raise exception '% is no longer available. Please remove it from your cart.', coalesce((select p.name from public.products p where p.id = (x->>'product_id')::uuid), 'An item');
    end if;
    problem := public.website_item_problem(pr);
    if problem is not null then raise exception '%', problem; end if;
    if qty < coalesce(pr.min_order_qty, 1) then
      raise exception 'The minimum order for % is % (you chose %).', pr.name, pr.min_order_qty, trim_scale(qty);
    end if;
    if nullif(x->>'variant_id', '') is not null then
      select * into pv from public.product_variants v where v.id = (x->>'variant_id')::uuid and v.product_id = pr.id and v.is_active and v.is_available;
      if pv.id is null then raise exception '% (selected size) is no longer available. Please remove it from your cart.', pr.name; end if;
    elsif exists (select 1 from public.product_variants v where v.product_id = pr.id and v.is_active) then
      raise exception 'Please choose a size / option for %.', pr.name;
    end if;
    v_left := public.website_stock_limit(v_vendor, pr, pv.id is not null);
    if v_left is not null then
      if v_left < greatest(coalesce(pr.min_order_qty, 1), 1) then raise exception '% is sold out. Please remove it from your cart.', pr.name; end if;
      if qty > v_left then raise exception 'Only % left of %.', trim_scale(v_left), pr.name; end if;
    end if;
    if pr.category_id is not null and pr.category_id = any (p_storefront.hidden_category_ids) then
      raise exception '% is not sold on this website right now. Please remove it from your cart.', pr.name;
    end if;
    unit := public.website_unit_price(p_storefront, pr, pv);
    if unit is null then raise exception '% is not sold on this website right now. Please remove it from your cart.', pr.name; end if;
    note := nullif(btrim(coalesce(x->>'custom_note', '')), '');
    if nullif(btrim(coalesce(x->>'custom_photo_path', '')), '') is not null then
      raise exception 'Photos cannot be added on the website yet. Please order % in the Sndmart app.', pr.name;
    end if;
    if note is not null and not (coalesce(pr.is_customizable, false) and coalesce(pr.custom_allow_note, false)) then
      raise exception '% does not take a message.', pr.name;
    end if;
    if note is not null and char_length(note) > 300 then raise exception 'The message for % is too long (300 letters at most).', pr.name; end if;
    if coalesce(pr.is_customizable, false) and pr.custom_required and coalesce(pr.custom_allow_note, false) and note is null then
      raise exception 'Please write the message for %.', pr.name;
    end if;
    if note is not null and coalesce(pr.custom_extra_charge, 0) > 0 then unit := unit + pr.custom_extra_charge; end if;
    product_id := pr.id; variant_id := pv.id; product_name := pr.name; variant_label := coalesce(pv.label, '');
    quantity := qty; unit_price := unit; custom_note := note;
    return next;
  end loop;
end $function$;
revoke all on function public.website_cart_lines(public.vendor_storefronts, jsonb) from public, anon, authenticated, service_role;
grant execute on function public.website_cart_lines(public.vendor_storefronts, jsonb) to service_role;

CREATE OR REPLACE FUNCTION public.website_item_problem(p products)
 RETURNS text
 LANGUAGE sql
 STABLE
AS $function$
  select case
    when coalesce(p.needs_quote, false) then format('%s needs a price quote from the shop. Please ask for it in the Sndmart app.', p.name)
    when coalesce(p.is_customizable, false) and coalesce(p.custom_lead_hours, 0) > 0
      then format('%s is made to order and needs %s hour(s) notice. Please order it in the Sndmart app.', p.name, p.custom_lead_hours)
    when coalesce(p.is_customizable, false) and coalesce(p.custom_required, false) and coalesce(p.custom_allow_photo, false)
      then format('%s needs your photo. Please order it in the Sndmart app.', p.name)
  end
$function$;

CREATE OR REPLACE FUNCTION public.get_storefront_menu(p_storefront_id uuid, p_preview_token text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare st public.vendor_storefronts; v public.vendors; res jsonb;
begin
  select * into st from public.vendor_storefronts where id = p_storefront_id
     and (status in ('live', 'paused') or (status = 'draft' and p_preview_token is not null and preview_token = p_preview_token));
  if st.id is null then return '[]'::jsonb; end if;
  select * into v from public.vendors where id = st.vendor_id;
  with items as (
    select p.*, public.website_unit_price(st, p, null::public.product_variants) as web_price,
           coalesce((select jsonb_agg(jsonb_build_object('id', pv.id, 'label', pv.label, 'price', wp.price) order by pv.price)
                       from public.product_variants pv
                       cross join lateral (select public.website_unit_price(st, p, pv) as price) wp
                      where pv.product_id = p.id and pv.is_active and pv.is_available and wp.price is not null), '[]'::jsonb) as variants,
           exists (select 1 from public.product_variants pv where pv.product_id = p.id and pv.is_active and pv.is_available) as has_variants,
           public.website_stock_limit(v, p, exists (select 1 from public.product_variants pv where pv.product_id = p.id and pv.is_active)) as stock_left
      from public.products p
     where p.vendor_id = st.vendor_id and p.is_active and p.is_available
       and (p.category_id is null or not (p.category_id = any (st.hidden_category_ids)))
       and public.website_item_problem(p) is null
  ), sellable as (
    select * from items i where (i.has_variants and jsonb_array_length(i.variants) > 0) or (not i.has_variants and i.web_price is not null)
  )
  select coalesce(jsonb_agg(cat order by cat_pos, cat_sort, cat_name), '[]'::jsonb) into res from (
    select coalesce(array_position(st.category_order, c.id), 100000) cat_pos, coalesce(c.sort_order, 9999) cat_sort, coalesce(c.name, 'Menu') cat_name,
           jsonb_build_object('category_id', c.id, 'category', coalesce(c.name, 'Menu'),
             'items', jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name, 'description', s.description, 'image_url', s.image_url,
                                                   'is_veg', s.is_veg, 'food_type', s.food_type, 'price', s.web_price, 'variants', s.variants,
                                                   'mrp', case when s.mrp > coalesce(s.web_price, 0) then s.mrp end,
                                                   'unit', nullif(trim(s.unit), ''), 'brand', case when lower(trim(s.brand)) <> 'sndmart' then nullif(trim(s.brand), '') end,
                                                   'min_qty', greatest(coalesce(s.min_order_qty, 1), 1),
                                                   'sold_out', coalesce(s.stock_left < greatest(coalesce(s.min_order_qty, 1), 1), false),
                                                   'max_qty', least(s.stock_left, 50),
                                                   'custom', case when coalesce(s.is_customizable, false) and coalesce(s.custom_allow_note, false) then
                                                     jsonb_build_object('note_label', coalesce(nullif(trim(s.custom_note_label), ''), 'Message'),
                                                                        'required', coalesce(s.custom_required, false),
                                                                        'extra_charge', coalesce(s.custom_extra_charge, 0)) end)
                                order by coalesce(s.stock_left < greatest(coalesce(s.min_order_qty, 1), 1), false), s.name)) cat
      from sellable s left join public.categories c on c.id = s.category_id
     group by c.id, c.sort_order, c.name
  ) q;
  return res;
end $function$;

CREATE OR REPLACE FUNCTION public.storefront_public_json(st vendor_storefronts, p_draft boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v public.vendors; reason text;
begin
  select * into v from public.vendors where id = st.vendor_id;
  reason := public.storefront_closed_reason(st);
  return jsonb_build_object(
    'id', st.id, 'slug', st.slug, 'status', st.status, 'preview', p_draft,
    'home_url', 'https://' || st.slug || '.' || public.website_base_domain(),
    'url', case when st.domain_verified and st.custom_domain is not null and public.website_plan_active(st)
                then 'https://' || coalesce(st.domain_host, st.custom_domain) else 'https://' || st.slug || '.' || public.website_base_domain() end,
    'tagline', st.tagline, 'theme', st.theme, 'badge_enabled', st.badge_enabled or not public.website_plan_active(st),
    'about', st.about, 'announcement', st.announcement, 'seo_title', st.seo_title, 'seo_description', st.seo_description,
    'contact', jsonb_build_object('phone', st.contact_phone, 'whatsapp', st.whatsapp_phone, 'instagram', st.instagram_url, 'facebook', st.facebook_url),
    'rules', jsonb_build_object('min_order', st.min_order_amount, 'radius_km', st.delivery_radius_km, 'cash', st.accept_cash, 'upi', st.accept_upi,
                                'open_time', st.website_open_time, 'close_time', st.website_close_time),
    'accepting_orders', reason is null and not (p_draft and st.status = 'draft'), 'closed_reason', coalesce(reason, case when p_draft and st.status = 'draft' then 'Ye preview hai. Website abhi live nahi hai.' end),
    'delivery', jsonb_build_object('mode', st.customer_delivery_fee_mode, 'fee', st.customer_delivery_fee, 'free_above', st.free_delivery_above),
    'fulfilment', jsonb_build_object('delivery', st.delivery_enabled, 'pickup', st.pickup_enabled, 'pickup_note', st.pickup_note),
    'offers', public.website_public_offers(st.id),
    'design', public.storefront_design(st, p_draft),
    'kind', coalesce(public.website_vendor_kind(v), 'hotel'),
    'delivery_by', case when v.delivery_mode = 'own' then 'vendor' else 'sndmart' end,
    'category', (select c.name from public.store_categories c where c.id = v.store_category_id),
    'vendor', jsonb_build_object('id', v.id, 'name', v.name, 'logo_url', v.logo_url, 'banner_url', v.banner_url, 'address', v.address,
                                 'city_id', v.city_id, 'is_open', v.is_open, 'opening_time', v.opening_time, 'closing_time', v.closing_time,
                                 'latitude', v.latitude, 'longitude', v.longitude));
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
           st.custom_domain, st.domain_status,
           v.id as vendor_id, v.name as vendor_name, v.city_id, ci.name as city_name, public.vendor_wallet_balance(v.id) as wallet_balance,
           public.website_vendor_kind(v) as kind, (select c.name from public.store_categories c where c.id = v.store_category_id) as category,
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
end $function$;

CREATE OR REPLACE FUNCTION public.website_ai_facts(p_user_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
end $function$;

CREATE OR REPLACE FUNCTION public.admin_save_website_template(p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare t public.website_templates; k text := lower(trim(coalesce(p->>'key', ''))); clean jsonb;
begin
  if not public.is_super_admin() then raise exception 'Not allowed'; end if;
  select * into t from public.website_templates where key = k;
  clean := public.website_clean_design(coalesce(p->'defaults', t.defaults, '{}'::jsonb), '{}'::jsonb, null) - 'featured_product_ids' - 'gallery';
  insert into public.website_templates as w(key, name, description, layout, preview_image_url, defaults, requires_plan, for_kind, is_active, sort_order, updated_at, updated_by)
  values (k, coalesce(nullif(trim(p->>'name'), ''), t.name), coalesce(nullif(trim(p->>'description'), ''), t.description),
          coalesce(p->>'layout', t.layout), coalesce(nullif(trim(p->>'preview_image_url'), ''), t.preview_image_url), clean,
          case when p ? 'requires_plan' then nullif(p->>'requires_plan', '') else t.requires_plan end,
          coalesce(nullif(p->>'for_kind', ''), t.for_kind, 'all'),
          coalesce((p->>'is_active')::boolean, t.is_active, true), coalesce((p->>'sort_order')::int, t.sort_order, 100), now(), auth.uid())
  on conflict (key) do update set name = excluded.name, description = excluded.description, layout = excluded.layout,
     preview_image_url = excluded.preview_image_url, defaults = excluded.defaults, requires_plan = excluded.requires_plan, for_kind = excluded.for_kind,
     is_active = excluded.is_active, sort_order = excluded.sort_order, updated_at = now(), updated_by = auth.uid()
  returning * into t;
  return to_jsonb(t);
exception
  when check_violation then raise exception 'Template sahi nahi hai: key (a-z, 0-9, -), naam 2-40 akshar, layout classic/modern/minimal/bold, kiske liye all/hotel/shop, photo link https se.';
  when not_null_violation then raise exception 'Naye template ke liye key, naam aur layout zaroori hain.';
end $function$;

CREATE OR REPLACE FUNCTION public.vendor_get_website_design()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare vid uuid := public.current_vendor_id(); st public.vendor_storefronts; draft jsonb;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  select * into st from public.vendor_storefronts where vendor_id = vid;
  if st.id is null then return null; end if;
  draft := public.storefront_design(st, true);
  return jsonb_build_object(
    'draft', draft,
    'published', case when st.published_design is not null then public.storefront_design(st, false) end,
    'has_unpublished_changes', st.draft_design is not null and st.draft_design is distinct from st.published_design,
    'design_version', st.design_version, 'published_at', st.published_at,
    'preview_url', 'https://' || st.slug || '.' || public.website_base_domain() || '/?preview=' || st.preview_token,
    'templates', public.vendor_list_website_templates(),
    'versions', coalesce((select jsonb_agg(jsonb_build_object('version', w.version, 'published_at', w.published_at) order by w.version desc)
                            from public.website_design_versions w where w.storefront_id = st.id), '[]'::jsonb));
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

CREATE OR REPLACE FUNCTION public.website_template_for(st vendor_storefronts)
 RETURNS website_templates
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select coalesce(
    (select t from public.website_templates t where t.id = st.template_id),
    (select t from public.website_templates t where t.is_active order by t.sort_order, t.name limit 1))
$function$;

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
    and (vendor_type = 'hotel'::public.vendor_type or store_category_id is not null)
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

CREATE OR REPLACE FUNCTION public.website_vendor_kind(p_vendor vendors)
 RETURNS text
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select case
    when p_vendor.id is null then null
    when p_vendor.vendor_type::text = 'hotel' and p_vendor.store_category_id is null then 'hotel'
    when p_vendor.store_category_id is not null and exists (
           select 1 from public.store_categories c
            where c.id = p_vendor.store_category_id and c.is_active and coalesce(c.template, 'standard') <> 'prescription') then 'shop'
  end
$function$;


drop function if exists public.website_schedule_problem(public.vendor_storefronts, integer, timestamptz);
drop function if exists public.vendor_save_product_details(uuid, text[], jsonb);
drop function if exists public.vendor_get_product_details(uuid);
drop table if exists public.product_details;
drop function if exists public.website_highlight_list();
drop function if exists public.website_template_fits(public.website_templates, public.vendors);
drop function if exists public.website_category_id(public.vendors);
alter table public.website_templates drop constraint if exists website_templates_categories_check;
alter table public.website_templates drop column if exists categories;
alter table public.website_templates drop constraint if exists website_templates_layout_check;
alter table public.website_templates add constraint website_templates_layout_check check (layout in ('classic', 'modern', 'minimal', 'bold'));
notify pgrst, 'reload schema';
