-- Vendor websites, phase A: customer privacy, vendor alerts for website orders, brand and delivery text
begin;

-- Needs 20261220100000_own_delivery_approval_otp.sql first.
--   1. A shop sees the customer's number and address only for orders it delivers itself (app or website).
--   2. A website order that the shop delivers itself rings the shop directly, and the shop can accept or reject it.
--      App orders, and website orders delivered by a Sndmart rider, still wait for the City Admin exactly as before.
--   3. The platform name is not shown as the brand of a product on a shop's website.
--   4. The website knows who delivers, so its text is right.

-- 1. customer contact
CREATE OR REPLACE FUNCTION public.vendor_order_contact(p_order_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare vid uuid := public.current_vendor_id(); o public.orders; a public.customer_addresses; pf public.profiles;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  select * into o from public.orders where id = p_order_id and vendor_id = vid;
  if o.id is null then raise exception 'Order not found'; end if;
  if o.delivery_by is distinct from 'vendor' then
    raise exception 'Is order ko Sndmart rider deliver karega, isliye customer ka number nahi dikhaya jata.';
  end if;
  select * into a from public.customer_addresses where id = o.address_id;
  select * into pf from public.profiles where id = o.customer_id;
  return jsonb_build_object(
    'name', coalesce(nullif(a.recipient_name, ''), pf.full_name),
    'phone', coalesce(nullif(a.phone, ''), pf.phone),
    'address', a.address_line, 'landmark', a.landmark, 'lat', a.lat, 'lng', a.lng,
    'delivery_by', o.delivery_by, 'channel', o.channel);
end $function$;

CREATE OR REPLACE FUNCTION public.vendor_get_website_customers(p_limit integer DEFAULT 200)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare vid uuid := public.current_vendor_id(); res jsonb;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  select coalesce(jsonb_agg(r order by r.last_order_at desc), '[]'::jsonb) into res from (
    select o.customer_id,
           coalesce(nullif(pf.full_name, ''), max(ca.recipient_name)) as name,
           -- the number only when the shop delivered (or is delivering) an order itself
           case when bool_or(o.delivery_by = 'vendor') then coalesce(nullif(pf.phone, ''), max(ca.phone) filter (where o.delivery_by = 'vendor')) end as phone,
           count(*) filter (where o.status = 'delivered') as orders,
           coalesce(sum(o.subtotal) filter (where o.status = 'delivered'), 0) as spent,
           max(o.created_at) as last_order_at
      from public.orders o
      left join public.profiles pf on pf.id = o.customer_id
      left join public.customer_addresses ca on ca.id = o.address_id
     where o.vendor_id = vid and o.channel = 'website' and o.status not in ('cancelled', 'rejected')
     group by o.customer_id, pf.full_name, pf.phone
     order by max(o.created_at) desc
     limit least(greatest(coalesce(p_limit, 200), 1), 500)) r;
  return res;
end $function$;

-- 3. brand
CREATE OR REPLACE FUNCTION public.get_storefront_menu(p_storefront_id uuid, p_preview_token text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare st public.vendor_storefronts; res jsonb;
begin
  select * into st from public.vendor_storefronts where id = p_storefront_id
     and (status in ('live', 'paused') or (status = 'draft' and p_preview_token is not null and preview_token = p_preview_token));
  if st.id is null then return '[]'::jsonb; end if;
  with items as (
    select p.*, public.website_unit_price(st, p, null::public.product_variants) as web_price,
           coalesce((select jsonb_agg(jsonb_build_object('id', pv.id, 'label', pv.label, 'price', wp.price) order by pv.price)
                       from public.product_variants pv
                       cross join lateral (select public.website_unit_price(st, p, pv) as price) wp
                      where pv.product_id = p.id and pv.is_active and pv.is_available and wp.price is not null), '[]'::jsonb) as variants,
           exists (select 1 from public.product_variants pv where pv.product_id = p.id and pv.is_active and pv.is_available) as has_variants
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
                                                   'custom', case when coalesce(s.is_customizable, false) and coalesce(s.custom_allow_note, false) then
                                                     jsonb_build_object('note_label', coalesce(nullif(trim(s.custom_note_label), ''), 'Message'),
                                                                        'required', coalesce(s.custom_required, false),
                                                                        'extra_charge', coalesce(s.custom_extra_charge, 0)) end)
                                order by s.name)) cat
      from sellable s left join public.categories c on c.id = s.category_id
     group by c.id, c.sort_order, c.name
  ) q;
  return res;
end $function$;

-- 4. who delivers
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
    'url', case when st.domain_verified and st.custom_domain is not null and st.plan = 'subscription_999'
                then 'https://' || st.custom_domain else 'https://' || st.slug || '.' || public.website_base_domain() end,
    'tagline', st.tagline, 'theme', st.theme, 'badge_enabled', st.badge_enabled,
    'about', st.about, 'announcement', st.announcement, 'seo_title', st.seo_title, 'seo_description', st.seo_description,
    'contact', jsonb_build_object('phone', st.contact_phone, 'whatsapp', st.whatsapp_phone, 'instagram', st.instagram_url, 'facebook', st.facebook_url),
    'rules', jsonb_build_object('min_order', st.min_order_amount, 'radius_km', st.delivery_radius_km, 'cash', st.accept_cash, 'upi', st.accept_upi,
                                'open_time', st.website_open_time, 'close_time', st.website_close_time),
    'accepting_orders', reason is null and not (p_draft and st.status = 'draft'), 'closed_reason', coalesce(reason, case when p_draft and st.status = 'draft' then 'Ye preview hai. Website abhi live nahi hai.' end),
    'delivery', jsonb_build_object('mode', st.customer_delivery_fee_mode, 'fee', st.customer_delivery_fee, 'free_above', st.free_delivery_above),
    'design', public.storefront_design(st, p_draft),
    'kind', coalesce(public.website_vendor_kind(v), 'hotel'),
    'delivery_by', case when v.delivery_mode = 'own' then 'vendor' else 'sndmart' end,
    'category', (select c.name from public.store_categories c where c.id = v.store_category_id),
    'vendor', jsonb_build_object('id', v.id, 'name', v.name, 'logo_url', v.logo_url, 'banner_url', v.banner_url, 'address', v.address,
                                 'city_id', v.city_id, 'is_open', v.is_open, 'opening_time', v.opening_time, 'closing_time', v.closing_time,
                                 'latitude', v.latitude, 'longitude', v.longitude));
end $function$;

-- 2. vendor alert. The title starts with "New Order - Please Prepare" because the vendor app rings for that title.
create or replace function public.notify_vendor_website_order(p_order_id uuid)
returns void language plpgsql security definer set search_path to '' as $$
declare o public.orders; v_user uuid;
begin
  select * into o from public.orders where id = p_order_id;
  if o.id is null or o.channel is distinct from 'website' or o.delivery_by is distinct from 'vendor' or o.status::text <> 'pending' then return; end if;
  -- not yet a real order: waiting for the UPI payment or for the advance
  if o.advance_state = 'awaiting' or (o.payment_method::text = 'upi' and o.payment_status::text is distinct from 'paid') then return; end if;
  select v.user_id into v_user from public.vendors v where v.id = o.vendor_id;
  if v_user is null or exists (select 1 from public.notifications n where n.user_id = v_user and n.data->>'event' = 'vendor_new_website_order' and n.data->>'order_id' = o.id::text) then return; end if;
  perform public.create_user_notification(v_user, 'vendor', 'New Order - Please Prepare (your website)',
    format('Order #%s from your website, Rs %s. Accept it within 15 minutes.', coalesce(o.order_number, left(o.id::text, 6)), trim_scale(round(o.total_amount, 2))),
    jsonb_build_object('type', 'new_order', 'event', 'vendor_new_website_order', 'order_id', o.id, 'status', o.status, 'city_id', o.city_id));
end $$;
revoke all on function public.notify_vendor_website_order(uuid) from public, anon, authenticated;

create or replace function public.trg_website_order_paid_alert()
returns trigger language plpgsql security definer set search_path to '' as $$
begin
  perform public.notify_vendor_website_order(new.id);
  return new;
end $$;
revoke all on function public.trg_website_order_paid_alert() from public, anon, authenticated;

drop trigger if exists trg_website_order_paid_alert on public.orders;
create trigger trg_website_order_paid_alert after update of payment_status on public.orders
  for each row when (new.channel = 'website' and new.delivery_by = 'vendor') execute function public.trg_website_order_paid_alert();

CREATE OR REPLACE FUNCTION public.checkout_website_order(p_storefront_id uuid, p_address_id uuid, p_payment_method payment_method, p_items jsonb, p_notes text DEFAULT NULL::text)
 RETURNS orders
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  o public.orders; st public.vendor_storefronts; v public.vendors; a public.customer_addresses; me public.profiles; l record;
  v_sub numeric := 0; v_fee numeric; v_charge numeric; v_commission numeric; v_distance numeric := 0; v_reason text; v_sig text; v_dup uuid;
  v_cod_limit numeric;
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
  select * into a from public.customer_addresses where id = p_address_id and user_id = auth.uid();
  if a.id is null then raise exception 'Please choose a delivery address'; end if;
  if a.city_id is not null and a.city_id <> v.city_id then raise exception 'This website does not deliver to the selected address'; end if;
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
  v_charge := public.website_order_delivery_charge(v, v_distance);
  v_reason := public.storefront_closed_reason(st, v_charge);
  if v_reason is not null then raise exception '%', v_reason; end if;
  perform public.advance_hold_begin(p_payment_method::text);
  insert into public.orders(customer_id, vendor_id, address_id, city_id, city_name_snapshot, payment_method, payment_status, subtotal, discount_amount,
                            delivery_fee, handling_fee, platform_fee, total_amount, commission_amount, vendor_amount, notes, placed_at,
                            channel, storefront_id, brand, delivery_distance_km)
  values (auth.uid(), v.id, a.id, v.city_id, (select name from public.cities where id = v.city_id), p_payment_method, 'pending', 0, 0,
          0, 0, 0, 0, 0, 0, p_notes, now(), 'website', st.id, 'sndmart', v_distance)
  returning * into o;
  for l in select * from public.website_cart_lines(st, p_items) loop
    insert into public.order_items(order_id, product_id, variant_id, product_name, variant_label, quantity, unit_price, total_price, vendor_id, custom_note)
    values (o.id, l.product_id, l.variant_id, l.product_name, l.variant_label, l.quantity, l.unit_price, l.quantity * l.unit_price, v.id, l.custom_note);
    v_sub := v_sub + l.quantity * l.unit_price;
  end loop;
  perform public.assert_delivery_allowed(v.city_id, v_distance, v_sub);
  v_reason := public.storefront_order_problem(st, p_payment_method::text, v_sub, v_distance);
  if v_reason is not null then raise exception '%', v_reason; end if;
  v_fee := public.storefront_customer_delivery_fee(st, v_sub);
  v_commission := round(v_sub * st.website_commission_percent / 100, 2);
  if p_payment_method = 'cash' and public.website_vendor_kind(v) = 'shop' then
    v_cod_limit := least(coalesce((select cc.cod_limit from public.city_store_categories cc where cc.city_id = v.city_id and cc.category_id = v.store_category_id), 1000000000),
                         coalesce(v.store_cod_limit, 1000000000));
    if v_sub + v_fee > v_cod_limit then
      raise exception 'Cash on delivery is available only for orders up to Rs % here. Please pay with UPI.', trim_scale(v_cod_limit);
    end if;
  end if;
  perform set_config('sndmart.internal_checkout', 'true', true);
  update public.orders set subtotal = v_sub, delivery_fee = v_fee, total_amount = v_sub + v_fee, commission_amount = v_commission,
                           vendor_amount = v_sub - v_commission + v_fee, vendor_delivery_charge = v_charge, updated_at = now()
   where id = o.id returning * into o;
  o := public.apply_cod_advance(o.id);
  perform public.notify_vendor_website_order(o.id);
  return o;
end $function$;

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
      case when new.delivery_by = 'vendor' and new.status::text in ('ready', 'out_for_delivery')
           then new.status::text || '_own' else new.status::text end);
  end if;
  return new;
end; $function$;

CREATE OR REPLACE FUNCTION public.transition_order_status(p_order_id uuid, p_new_status text, p_actor_id uuid DEFAULT NULL::uuid, p_note text DEFAULT NULL::text)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
 o public.orders; actor uuid:=coalesce(p_actor_id,auth.uid()); new_status public.order_status;
begin
 if actor is null or auth.uid() is distinct from actor then raise exception 'Invalid actor'; end if;
 begin new_status:=p_new_status::public.order_status; exception when invalid_text_representation then raise exception 'Invalid order status'; end;
 select * into o from public.orders where id=p_order_id for update;
 if o.id is null then raise exception 'Order not found'; end if;
 if new_status=o.status then raise exception 'Order is already %',new_status; end if;
 if is_super_admin() or is_city_admin_for(o.city_id) then
   if new_status not in ('pending','confirmed','preparing','ready','out_for_delivery','delivered','cancelled','rejected') then raise exception 'Invalid admin transition'; end if;
 elsif exists(select 1 from public.vendors x where x.id=o.vendor_id and x.user_id=actor and x.is_active=true) then
   if not (
        (o.status,new_status) in (('confirmed','preparing'),('preparing','ready'))
     -- its own website order that it delivers itself: the shop accepts or rejects it
     or (o.channel='website' and o.delivery_by='vendor' and (o.status,new_status) in (('pending','confirmed'),('pending','rejected')))
     or (o.delivery_by='vendor' and (o.status,new_status) in (('preparing','out_for_delivery'),('ready','out_for_delivery')))
     -- otp: delivered only after vendor_complete_own_delivery checked the customer's OTP
     or (o.delivery_by='vendor' and o.status='out_for_delivery' and new_status='delivered'
         and exists(select 1 from public.own_delivery_otps d where d.order_id=o.id and d.verified_at is not null))
   ) then raise exception 'Invalid vendor transition from % to %',o.status,new_status; end if;
 elsif exists(select 1 from public.delivery_partners x where x.id=o.delivery_partner_id and x.user_id=actor and x.is_active=true) then
   if not (
        (o.status='ready' and new_status='out_for_delivery')
     or (o.status in ('confirmed','preparing') and new_status='out_for_delivery'
         and exists(select 1 from public.delivery_assignments a
                     where a.order_id=o.id and a.delivery_partner_id=o.delivery_partner_id
                       and a.pickup_photo_url is not null
                       and a.status in ('picked_up','out_for_delivery')))
     or (o.status='out_for_delivery' and new_status='delivered')
   ) then raise exception 'Invalid delivery transition from % to %',o.status,new_status; end if;
 else
   raise exception 'Not authorized to transition this order';
 end if;
 update public.orders set status=new_status,
   confirmed_at=case when new_status='confirmed' then coalesce(confirmed_at,now()) else confirmed_at end,
   delivered_at=case when new_status='delivered' then coalesce(delivered_at,now()) else delivered_at end,
   cancelled_at=case when new_status in ('cancelled','rejected') then coalesce(cancelled_at,now()) else cancelled_at end,
   updated_at=now()
 where id=o.id;
 insert into public.order_status_history(order_id,status,changed_by,note) values(o.id,new_status,actor,p_note);
 perform public.log_order_event(o.id,'status_changed',o.status::text,actor,jsonb_build_object('status',new_status::text,'note',p_note));
 return true;
end; $function$;

-- how many website orders wait for the shop's answer (used by the vendor app)
create index if not exists orders_website_pending_idx on public.orders(vendor_id, created_at) where channel = 'website' and status = 'pending';

commit;
