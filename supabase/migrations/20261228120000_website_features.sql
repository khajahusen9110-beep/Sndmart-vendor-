-- Vendor websites, phase C: pickup, coupons, stock, visitor counts, and money that stays right when an item is not available
begin;

alter table public.vendor_storefronts add column if not exists delivery_enabled boolean not null default true;
alter table public.vendor_storefronts add column if not exists pickup_enabled boolean not null default false;
alter table public.vendor_storefronts add column if not exists pickup_note text;
alter table public.vendor_storefronts add column if not exists track_stock boolean not null default false;
alter table public.vendor_storefronts drop constraint if exists storefront_fulfilment_mode;
alter table public.vendor_storefronts add constraint storefront_fulfilment_mode check (delivery_enabled or pickup_enabled);
alter table public.vendor_storefronts drop constraint if exists storefront_pickup_note_length;
alter table public.vendor_storefronts add constraint storefront_pickup_note_length check (char_length(pickup_note) <= 120);

-- 'pickup' = the customer collects the order at the shop (website orders only)
alter table public.orders add column if not exists fulfilment text not null default 'delivery';
alter table public.orders drop constraint if exists orders_fulfilment_check;
alter table public.orders add constraint orders_fulfilment_check check (fulfilment in ('delivery', 'pickup'));

-- coupons paid by the vendor (Sndmart's own coupons are a different table and never work on a vendor's website)
create table if not exists public.website_coupons (
  id uuid primary key default gen_random_uuid(),
  storefront_id uuid not null references public.vendor_storefronts(id) on delete cascade,
  code text not null check (code ~ '^[A-Z0-9]{3,15}$'),
  kind text not null check (kind in ('percent', 'flat')),
  value numeric(8,2) not null check (value > 0 and (kind <> 'percent' or value <= 90) and value <= 5000),
  max_discount numeric(8,2) check (max_discount > 0),
  min_order numeric(8,2) not null default 0 check (min_order >= 0),
  first_order_only boolean not null default false,
  per_customer_limit integer check (per_customer_limit > 0),
  usage_limit integer check (usage_limit > 0),
  show_on_site boolean not null default true,
  starts_at timestamptz,
  ends_at timestamptz,
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  constraint website_coupons_code_once unique (storefront_id, code)
);
create table if not exists public.website_coupon_uses (
  order_id uuid primary key references public.orders(id) on delete cascade,
  coupon_id uuid not null references public.website_coupons(id) on delete cascade,
  customer_id uuid,
  discount numeric(12,2) not null,
  created_at timestamptz not null default now()
);
create index if not exists website_coupon_uses_coupon_idx on public.website_coupon_uses(coupon_id, customer_id);

-- which order took how much stock, so a cancelled order gives back exactly that
create table if not exists public.website_stock_moves (
  order_item_id uuid primary key references public.order_items(id) on delete cascade,
  order_id uuid not null references public.orders(id) on delete cascade,
  product_id uuid not null references public.products(id) on delete cascade,
  qty numeric(12,3) not null,
  returned_at timestamptz,
  created_at timestamptz not null default now()
);
create index if not exists website_stock_moves_order_idx on public.website_stock_moves(order_id);

-- visitor counters per day: only numbers, nothing about a person
create table if not exists public.website_visits (
  storefront_id uuid not null references public.vendor_storefronts(id) on delete cascade,
  day date not null,
  event text not null check (event in ('visit', 'visitor', 'product', 'cart', 'checkout')),
  source text not null check (source in ('direct', 'qr', 'whatsapp', 'instagram', 'facebook', 'google', 'other')),
  n integer not null default 0,
  primary key (storefront_id, day, event, source)
);
alter table public.website_coupons enable row level security;
alter table public.website_coupon_uses enable row level security;
alter table public.website_stock_moves enable row level security;
alter table public.website_visits enable row level security;
revoke all on public.website_coupons, public.website_coupon_uses, public.website_stock_moves, public.website_visits from anon, authenticated;

create or replace function public.storefront_fulfilment_problem(st public.vendor_storefronts, p_fulfilment text)
returns text language sql stable set search_path to '' as $$
  select case when coalesce(p_fulfilment, 'delivery') not in ('delivery', 'pickup') then 'Delivery ya pickup chunein.'
              when p_fulfilment = 'pickup' and not st.pickup_enabled then 'Is website par pickup nahi hai.'
              when coalesce(p_fulfilment, 'delivery') = 'delivery' and not st.delivery_enabled then 'Is website par sirf pickup hai.' end
$$;
revoke all on function public.storefront_fulfilment_problem(public.vendor_storefronts, text) from public, anon, authenticated;

CREATE OR REPLACE FUNCTION public.trg_order_delivery_by()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if new.fulfilment = 'pickup' and new.vendor_id is not null then
    -- the customer collects it: no rider, and the shop finishes it with the customer's OTP
    new.delivery_by := 'vendor';
  elsif new.vendor_id is not null and exists (select 1 from public.vendors v where v.id = new.vendor_id and v.delivery_mode = 'own'
                                                                      and v.own_delivery_allowed) then
    new.delivery_by := 'vendor';
  else
    new.delivery_by := 'sndmart';
  end if;
  return new;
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
     or new.delivery_by is distinct from old.delivery_by then
    raise exception 'Order amounts, payment and assignment can only be changed by the server or an admin' using errcode = '42501';
  end if;
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.guard_vendor_order_status()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public'
AS $function$
declare vid uuid;
begin
  if new.status is not distinct from old.status then return new; end if;
  if public.is_privileged_writer()
     or (old.city_id is not null and public.is_city_admin_for(old.city_id))
     or coalesce(current_setting('sndmart.internal_checkout', true), 'false') = 'true' then
    return new;
  end if;
  vid := public.current_vendor_id();
  if vid is null or vid is distinct from old.vendor_id then return new; end if;
  if old.delivery_partner_id is not null and old.delivery_partner_id = public.current_delivery_partner_id() then return new; end if;
  if not public.vendor_order_status_step_allowed(old.status::text, new.status::text, old.delivery_by = 'vendor' and old.fulfilment <> 'pickup') then
    raise exception '%', case
      when new.status::text in ('out_for_delivery', 'delivered') and old.delivery_by is distinct from 'vendor'
        then 'Is order ko Sndmart rider deliver karega. Rider hi ise "out for delivery" aur "delivered" karega.'
      else format('Order ko "%s" se "%s" nahi kar sakte.', old.status, new.status) end
      using errcode = '42501';
  end if;
  return new;
end $function$;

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
     or (o.delivery_by='vendor' and o.fulfilment<>'pickup' and (o.status,new_status) in (('preparing','out_for_delivery'),('ready','out_for_delivery')))
     -- otp: delivered only after vendor_complete_own_delivery checked the customer's OTP
     or (o.delivery_by='vendor' and (o.status='out_for_delivery' or (o.fulfilment='pickup' and o.status='ready')) and new_status='delivered'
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

CREATE OR REPLACE FUNCTION public.vendor_complete_own_delivery(p_order_id uuid, p_otp text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare vid uuid := public.current_vendor_id(); o public.orders; x public.own_delivery_otps;
        v_otp text := regexp_replace(coalesce(p_otp, ''), '\D', '', 'g'); v_fails int;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  select * into o from public.orders where id = p_order_id for update;
  if o.id is null or o.vendor_id is distinct from vid then raise exception 'Order not found'; end if;
  if o.delivery_by is distinct from 'vendor' then
    raise exception 'Is order ko Sndmart rider deliver karega. Rider hi ise "delivered" karega.';
  end if;
  if o.status = 'delivered' then return jsonb_build_object('ok', true, 'already_delivered', true); end if;
  if o.fulfilment = 'pickup' then
    if o.status <> 'ready' then raise exception 'Pehle order ko "Ready" karein.'; end if;
  elsif o.status <> 'out_for_delivery' then raise exception 'Pehle order ko "Out for delivery" karein.'; end if;

  perform public.own_delivery_otp_ensure(o.id);
  select * into x from public.own_delivery_otps where order_id = o.id for update;
  if x.failed_attempts >= 5 and x.last_failed_at > now() - interval '15 minutes' then
    return jsonb_build_object('ok', false, 'reason', 'locked',
      'wait_minutes', greatest(1, ceil(extract(epoch from (x.last_failed_at + interval '15 minutes' - now())) / 60)::int));
  end if;
  if v_otp = '' or v_otp <> x.otp then
    -- wrong OTP: counted, and returned (not raised) so the count is kept
    update public.own_delivery_otps
       set failed_attempts = case when last_failed_at is null or last_failed_at < now() - interval '15 minutes' then 1 else failed_attempts + 1 end,
           last_failed_at = now()
     where order_id = o.id returning failed_attempts into v_fails;
    return jsonb_build_object('ok', false, 'reason', 'wrong_otp', 'tries_left', greatest(0, 5 - v_fails));
  end if;

  update public.own_delivery_otps set verified_at = now(), failed_attempts = 0 where order_id = o.id;
  perform public.transition_order_status(o.id, 'delivered', auth.uid(), case when o.fulfilment = 'pickup' then 'Collected at the shop with the customer''s OTP' else 'Delivered by the shop with the customer''s OTP' end);
  return jsonb_build_object('ok', true);
end $function$;

CREATE OR REPLACE FUNCTION public.vendor_send_own_delivery_otp(p_order_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare vid uuid := public.current_vendor_id(); o public.orders; x public.own_delivery_otps; v_otp text;
        prof record; ph text; t record; win boolean; ch text := null;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  select * into o from public.orders where id = p_order_id;
  if o.id is null or o.vendor_id is distinct from vid then raise exception 'Order not found'; end if;
  if o.delivery_by is distinct from 'vendor' then raise exception 'Is order ko Sndmart rider deliver karega.'; end if;
  if o.status::text not in ('ready', 'out_for_delivery') then return jsonb_build_object('ok', false, 'reason', 'not_ready'); end if;
  if o.customer_id is null then return jsonb_build_object('ok', false, 'reason', 'no_customer'); end if;

  v_otp := public.own_delivery_otp_ensure(o.id);
  select * into x from public.own_delivery_otps where order_id = o.id for update;
  if x.last_sent_at is not null and x.last_sent_at > now() - interval '60 seconds' then
    return jsonb_build_object('ok', false, 'reason', 'wait', 'seconds', ceil(60 - extract(epoch from now() - x.last_sent_at))::int);
  end if;
  if x.sent_count >= 5 then return jsonb_build_object('ok', false, 'reason', 'limit'); end if;
  update public.own_delivery_otps set sent_count = sent_count + 1, last_sent_at = now() where order_id = o.id;

  perform public.create_user_notification(o.customer_id, 'customer', case when o.fulfilment = 'pickup' then 'Pickup OTP: ' else 'Delivery OTP: ' end || v_otp,
    'Order ' || coalesce(o.order_number, '') || case when o.fulfilment = 'pickup' then ': order lete waqt ye OTP dukaan par batayein.' else ': ye OTP sirf dukaan ke delivery wale ko order milne par batayein.' end,
    jsonb_build_object('order_id', o.id, 'event', 'own_delivery_otp', 'status', o.status));

  -- WhatsApp, same rules as the rider's "Send OTP" (delivery_partner_send_delivery_otp)
  begin
    select phone into prof from public.profiles where id = o.customer_id;
    ph := public.wa_digits(prof.phone);
    if ph ~ '^91[6-9][0-9]{9}$' then
      select * into t from public.wa_notify_templates where key = 'delivery_otp' and enabled;
      if found then
        insert into public.wa_outbox (kind, phone, template_key, params) values ('template', ph, 'delivery_otp', jsonb_build_array(o.order_number, v_otp));
        ch := 'template';
      else
        select exists (select 1 from public.whatsapp_events e where e.direction = 'inbound' and e.from_number = ph and e.received_at > now() - interval '24 hours') into win;
        if win then
          insert into public.wa_outbox (kind, phone, template_key, body) values ('text', ph, 'delivery_otp',
            'Sndmart delivery code for order ' || o.order_number || ': ' || v_otp || '. Share it only with the shop''s delivery person when you receive your order.');
          ch := 'text';
        end if;
      end if;
      if ch is not null then
        begin
          perform net.http_post(url := 'https://zennmoughfhennwgecgo.supabase.co/functions/v1/whatsapp-notify', headers := public.internal_push_headers(), body := '{}'::jsonb);
        exception when others then null; end;
      end if;
    end if;
  exception when others then ch := null;   -- WhatsApp is extra; the app notification above already went out
  end;
  return jsonb_build_object('ok', true, 'app', true, 'whatsapp', ch);
end $function$;

CREATE OR REPLACE FUNCTION public.default_customer_notification(p_event text)
 RETURNS TABLE(title text, body text)
 LANGUAGE sql
 IMMUTABLE
AS $function$
  select t.title, t.body from (values
    ('confirmed',        'Order confirmed ✅',          'Your order {order_number} is confirmed. We are getting it ready.'),
    ('preparing',        'Preparing your order 👨‍🍳',   'Your order {order_number} is being prepared.'),
    ('ready',            'Order packed 📦',             'Your order {order_number} is packed and waiting for the delivery partner.'),
    ('out_for_delivery', 'On the way 🛵',               'Your order {order_number} is out for delivery. Keep your delivery OTP ready.'),
    ('delivered',        'Delivered 🎉',                'Your order {order_number} was delivered. Enjoy, and rate it in the app!'),
    ('cancelled',        'Order cancelled',             'Your order {order_number} was cancelled. Any amount paid will be refunded.'),
    ('rejected',         'Order could not be accepted', 'Sorry, your order {order_number} could not be accepted. Any amount paid will be refunded.'),
    ('partner_assigned', 'Delivery partner assigned 🧑', 'A delivery partner has been assigned to your order {order_number}.'),
    -- the shop delivers these orders itself
    ('ready_own',            'Order packed 📦', 'Your order {order_number} is packed. The shop will deliver it to you.'),
    ('ready_pickup',         'Ready to collect 🛍️', 'Your order {order_number} is ready. Collect it at the shop and show the OTP in your order.'),
    ('delivered_pickup',     'Collected 🎉',        'You collected your order {order_number}. Enjoy!'),
    ('out_for_delivery_own', 'On the way 🛵',   'Your order {order_number} is on the way with the shop''s delivery person. Give them the delivery OTP shown in your order.')
  ) as t(event_key, title, body)
  where t.event_key = p_event;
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
      case when new.fulfilment = 'pickup' and new.status::text in ('ready', 'delivered') then new.status::text || '_pickup'
           when new.delivery_by = 'vendor' and new.status::text in ('ready', 'out_for_delivery')
           then new.status::text || '_own' else new.status::text end);
  end if;
  return new;
end; $function$;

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
    'delivery_by', o.delivery_by, 'channel', o.channel, 'fulfilment', o.fulfilment);
end $function$;

-- one answer for the cart and for the checkout: the discount, or why the code does not work
create or replace function public.website_coupon_check(st public.vendor_storefronts, p_code text, p_customer uuid, p_subtotal numeric, p_this_order uuid default null)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare c public.website_coupons; v_used integer; v_mine integer; d numeric; v_code text := upper(regexp_replace(coalesce(p_code, ''), '\s', '', 'g'));
begin
  if v_code = '' then return null; end if;
  select * into c from public.website_coupons where storefront_id = st.id and code = v_code;
  if c.id is null or not c.is_active or (c.starts_at is not null and c.starts_at > now()) then
    return jsonb_build_object('code', v_code, 'discount', 0, 'problem', 'Ye coupon is website par nahi chalta.');
  end if;
  if c.ends_at is not null and c.ends_at <= now() then return jsonb_build_object('code', v_code, 'discount', 0, 'problem', 'Ye coupon khatam ho gaya hai.'); end if;
  if p_subtotal < c.min_order then
    return jsonb_build_object('code', v_code, 'discount', 0, 'problem', format('Ye coupon Rs %s ya usse zyada ke order par chalta hai.', trim_scale(c.min_order)));
  end if;
  -- cancelled and rejected orders do not count as used
  select count(*), count(*) filter (where u.customer_id = p_customer) into v_used, v_mine
    from public.website_coupon_uses u join public.orders o on o.id = u.order_id
   where u.coupon_id = c.id and o.status not in ('cancelled', 'rejected');
  if c.usage_limit is not null and v_used >= c.usage_limit then return jsonb_build_object('code', v_code, 'discount', 0, 'problem', 'Ye coupon khatam ho gaya hai.'); end if;
  if c.per_customer_limit is not null and v_mine >= c.per_customer_limit then return jsonb_build_object('code', v_code, 'discount', 0, 'problem', 'Aap ye coupon pehle use kar chuke hain.'); end if;
  if c.first_order_only and exists (select 1 from public.orders o where o.customer_id = p_customer and o.vendor_id = st.vendor_id and o.id is distinct from p_this_order and o.status not in ('cancelled', 'rejected')) then
    return jsonb_build_object('code', v_code, 'discount', 0, 'problem', 'Ye coupon sirf pehle order par chalta hai.');
  end if;
  d := case when c.kind = 'percent' then round(p_subtotal * c.value / 100, 2) else c.value end;
  if c.max_discount is not null then d := least(d, c.max_discount); end if;
  -- at least Rs 1 is left to pay for the items
  d := greatest(least(d, p_subtotal - 1), 0);
  return jsonb_build_object('id', c.id, 'code', c.code, 'discount', d, 'problem', null);
end $$;
revoke all on function public.website_coupon_check(public.vendor_storefronts, text, uuid, numeric, uuid) from public, anon, authenticated;

create or replace function public.website_public_offers(p_storefront_id uuid)
returns jsonb language sql stable security definer set search_path to '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('code', c.code, 'kind', c.kind, 'value', c.value, 'max_discount', c.max_discount, 'min_order', c.min_order,
                                               'first_order_only', c.first_order_only, 'ends_at', c.ends_at) order by c.created_at desc), '[]'::jsonb)
    from (select * from public.website_coupons x where x.storefront_id = p_storefront_id and x.is_active and x.show_on_site
             and (x.starts_at is null or x.starts_at <= now()) and (x.ends_at is null or x.ends_at > now())
             and (x.usage_limit is null or x.usage_limit > (select count(*) from public.website_coupon_uses u join public.orders o on o.id = u.order_id
                                                             where u.coupon_id = x.id and o.status not in ('cancelled', 'rejected')))
           order by x.created_at desc limit 5) c
$$;
revoke all on function public.website_public_offers(uuid) from public, anon, authenticated;

create or replace function public.vendor_list_website_coupons()
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare vid uuid := public.current_vendor_id();
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  return coalesce((select jsonb_agg(to_jsonb(c) - 'storefront_id' || jsonb_build_object('ended', c.ends_at is not null and c.ends_at <= now(),
             'ends_on', to_char(c.ends_at at time zone 'Asia/Kolkata', 'YYYY-MM-DD'), 'used', x.used, 'given', x.given) order by c.is_active desc, c.created_at desc)
    from public.website_coupons c join public.vendor_storefronts st on st.id = c.storefront_id
    cross join lateral (select count(*) as used, coalesce(sum(u.discount), 0) as given from public.website_coupon_uses u join public.orders o on o.id = u.order_id
                         where u.coupon_id = c.id and o.status not in ('cancelled', 'rejected')) x
   where st.vendor_id = vid), '[]'::jsonb);
end $$;
revoke all on function public.vendor_list_website_coupons() from public, anon, authenticated;
grant execute on function public.vendor_list_website_coupons() to authenticated;

-- without "id" a new coupon is made; "ends_on" is the last day it works (India time)
create or replace function public.vendor_save_website_coupon(p jsonb)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare st public.vendor_storefronts := public.vendor_my_storefront_for_update(); c public.website_coupons; v_code text; v_end timestamptz;
begin
  v_code := upper(regexp_replace(coalesce(p->>'code', ''), '\s', '', 'g'));
  if nullif(p->>'ends_on', '') is not null then v_end := ((p->>'ends_on')::date + 1)::timestamp at time zone 'Asia/Kolkata'; end if;
  if nullif(p->>'id', '') is not null then
    select * into c from public.website_coupons where id = (p->>'id')::uuid and storefront_id = st.id;
    if c.id is null then raise exception 'Coupon nahi mila.'; end if;
    -- switching on or off, or changing the text, keeps everything that was not sent
    update public.website_coupons set
      code = case when p ? 'code' then v_code else code end, kind = coalesce(p->>'kind', kind), value = coalesce((p->>'value')::numeric, value),
      max_discount = case when p ? 'max_discount' then nullif((p->>'max_discount')::numeric, 0) else max_discount end,
      min_order = coalesce((p->>'min_order')::numeric, min_order), first_order_only = coalesce((p->>'first_order_only')::boolean, first_order_only),
      per_customer_limit = case when p ? 'per_customer_limit' then nullif((p->>'per_customer_limit')::integer, 0) else per_customer_limit end,
      usage_limit = case when p ? 'usage_limit' then nullif((p->>'usage_limit')::integer, 0) else usage_limit end,
      show_on_site = coalesce((p->>'show_on_site')::boolean, show_on_site), ends_at = case when p ? 'ends_on' then v_end else ends_at end,
      is_active = coalesce((p->>'is_active')::boolean, is_active)
     where id = c.id;
  else
    if (select count(*) from public.website_coupons where storefront_id = st.id) >= 50 then raise exception '50 coupon tak bana sakte hain. Purane hatayein.'; end if;
    insert into public.website_coupons(storefront_id, code, kind, value, max_discount, min_order, first_order_only, per_customer_limit, usage_limit, show_on_site, ends_at)
    values (st.id, v_code, coalesce(p->>'kind', 'percent'), (p->>'value')::numeric, nullif((p->>'max_discount')::numeric, 0), coalesce((p->>'min_order')::numeric, 0),
            coalesce((p->>'first_order_only')::boolean, false), nullif((p->>'per_customer_limit')::integer, 0), nullif((p->>'usage_limit')::integer, 0),
            coalesce((p->>'show_on_site')::boolean, true), v_end);
  end if;
  return public.vendor_list_website_coupons();
exception
  when unique_violation then raise exception 'Is naam ka coupon pehle se hai.';
  when check_violation or not_null_violation then
    raise exception 'Coupon check karein: code 3 se 15 akshar (A-Z, 0-9), discount 1 se 90%% ya Rs 1 se Rs 5000.';
  when invalid_text_representation or invalid_datetime_format or datetime_field_overflow or numeric_value_out_of_range then raise exception 'Number ya tareekh sahi daalein.';
end $$;
revoke all on function public.vendor_save_website_coupon(jsonb) from public, anon, authenticated;
grant execute on function public.vendor_save_website_coupon(jsonb) to authenticated;

create or replace function public.vendor_delete_website_coupon(p_id uuid)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare st public.vendor_storefronts := public.vendor_my_storefront_for_update();
begin
  -- a used coupon stays in the books, switched off
  if exists (select 1 from public.website_coupon_uses u join public.website_coupons c on c.id = u.coupon_id where c.id = p_id and c.storefront_id = st.id) then
    update public.website_coupons set is_active = false, show_on_site = false where id = p_id and storefront_id = st.id;
  else
    delete from public.website_coupons where id = p_id and storefront_id = st.id;
  end if;
  return public.vendor_list_website_coupons();
end $$;
revoke all on function public.vendor_delete_website_coupon(uuid) from public, anon, authenticated;
grant execute on function public.vendor_delete_website_coupon(uuid) to authenticated;

-- how many can be sold: null = no limit (hotels, and items with sizes). The app shows 0 stock as sold out, so the website does too.
create or replace function public.website_stock_limit(v public.vendors, p public.products, p_has_variants boolean)
returns numeric language sql stable security definer set search_path to '' as $$
  select case when p_has_variants or public.website_vendor_kind(v) is distinct from 'shop' then null else greatest(floor(coalesce(p.stock_qty, 0)), 0) end
$$;
revoke all on function public.website_stock_limit(public.vendors, public.products, boolean) from public, anon, authenticated;

-- a shop that switched "count my stock" on: every order (app or website) takes its items out of the stock
create or replace function public.trg_website_stock_take()
returns trigger language plpgsql security definer set search_path to '' as $$
declare p public.products; v public.vendors; o_channel text; v_take numeric; v_left numeric;
begin
  if new.product_id is null or new.variant_id is not null then return new; end if;
  select x.* into p from public.products x join public.vendor_storefronts st on st.vendor_id = x.vendor_id and st.track_stock where x.id = new.product_id;
  if p.id is null then return new; end if;
  select * into v from public.vendors where id = p.vendor_id;
  if public.website_vendor_kind(v) is distinct from 'shop' then return new; end if;
  select channel into o_channel from public.orders where id = new.order_id;
  select * into p from public.products where id = new.product_id for update;
  if o_channel = 'website' and p.stock_qty < new.quantity then
    raise exception '%', case when p.stock_qty < 1 then format('%s is sold out. Please remove it from your cart.', p.name) else format('Only %s left of %s.', trim_scale(floor(p.stock_qty)), p.name) end;
  end if;
  -- an app order is never stopped here
  v_take := least(new.quantity, greatest(p.stock_qty, 0));
  if v_take <= 0 then return new; end if;
  update public.products set stock_qty = stock_qty - v_take where id = p.id returning stock_qty into v_left;
  insert into public.website_stock_moves(order_item_id, order_id, product_id, qty) values (new.id, new.order_id, p.id, v_take);
  if v_left < 1 and v.user_id is not null then
    perform public.create_user_notification(v.user_id, 'vendor', 'Stock khatam: ' || p.name, 'Ye item ab app aur website par "Sold out" dikhega. Naya stock aane par number badlein.',
      jsonb_build_object('type', 'stock_zero', 'product_id', p.id));
  end if;
  return new;
end $$;
revoke all on function public.trg_website_stock_take() from public, anon, authenticated;

create or replace function public.trg_website_stock_return()
returns trigger language plpgsql security definer set search_path to '' as $$
begin
  with back as (update public.website_stock_moves set returned_at = now() where order_id = new.id and returned_at is null returning product_id, qty)
  update public.products p set stock_qty = p.stock_qty + b.qty from (select product_id, sum(qty) as qty from back group by 1) b where p.id = b.product_id;
  return new;
end $$;
revoke all on function public.trg_website_stock_return() from public, anon, authenticated;

drop trigger if exists trg_website_stock_take on public.order_items;
create trigger trg_website_stock_take after insert on public.order_items for each row execute function public.trg_website_stock_take();
drop trigger if exists trg_website_stock_return on public.orders;
create trigger trg_website_stock_return after update of status on public.orders for each row
  when (new.status in ('cancelled', 'rejected') and old.status not in ('cancelled', 'rejected')) execute function public.trg_website_stock_return();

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

drop function if exists public.get_website_quote(uuid,uuid,jsonb);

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
revoke all on function public.get_website_quote(uuid,uuid,jsonb,text,text) from public, anon, authenticated;
grant execute on function public.get_website_quote(uuid,uuid,jsonb,text,text) to authenticated;

drop function if exists public.checkout_website_order(uuid,uuid,payment_method,jsonb,text);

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
revoke all on function public.checkout_website_order(uuid,uuid,payment_method,jsonb,text,text,text) from public, anon, authenticated;
grant execute on function public.checkout_website_order(uuid,uuid,payment_method,jsonb,text,text,text) to authenticated;

-- website orders: the shop keeps the delivery fee and pays its coupon also after an item is taken out (app orders: unchanged)
CREATE OR REPLACE FUNCTION public.vendor_reject_order_item(p_item_id uuid, p_reason text DEFAULT NULL::text, p_mark_unavailable boolean DEFAULT true)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare it public.order_items; o public.orders; v public.vendors; remaining int; old_sub numeric; new_sub numeric; ratio numeric;
        new_disc numeric; new_promo numeric; gross numeric; new_wallet numeric; new_total numeric; rate numeric; comm numeric;
        online_refund numeric := 0; wallet_refund numeric := 0; pu uuid; msg text; uid uuid := auth.uid(); cancelled boolean := false;
begin
  select * into it from public.order_items where id = p_item_id for update;
  if it.id is null then raise exception 'Item not found'; end if;
  select * into o from public.orders where id = it.order_id for update;
  select * into v from public.vendors where id = coalesce(it.vendor_id, o.vendor_id);
  if not (v.user_id = uid or public.is_super_admin() or public.is_city_admin_for(o.city_id)) then raise exception 'Not allowed'; end if;
  if o.status::text not in ('pending', 'confirmed', 'preparing') then raise exception 'This order can no longer be changed'; end if;
  if it.item_status = 'rejected' then
    return jsonb_build_object('order_id', o.id, 'already', true, 'new_total', o.total_amount);
  end if;
  perform set_config('sndmart.internal_checkout', 'true', true);

  update public.order_items set item_status = 'rejected', rejected_at = now(), reject_reason = nullif(trim(p_reason), '') where id = it.id;
  if p_mark_unavailable then
    if it.variant_id is not null then update public.product_variants set is_available = false where id = it.variant_id;
    else update public.products set is_available = false, updated_at = now() where id = it.product_id; end if;
  end if;

  select count(*) into remaining from public.order_items where order_id = o.id and item_status = 'active';
  select user_id into pu from public.delivery_partners where id = o.delivery_partner_id;

  if remaining = 0 then
    perform public.cancel_order(o.id, uid, 'vendor', coalesce(nullif(trim(p_reason), ''), 'All items are not available'), 0);
    cancelled := true;
    msg := format('Sorry, %s could not fulfil order %s: none of the items are available. The order is cancelled and any payment goes back to your wallet.', coalesce(v.name, 'the store'), o.order_number);
    new_total := 0;
  else
    old_sub := coalesce(o.subtotal, 0);
    select coalesce(sum(total_price), 0) into new_sub from public.order_items where order_id = o.id and item_status = 'active';
    ratio := case when old_sub > 0 then new_sub / old_sub else 0 end;
    new_disc := round(coalesce(o.discount_amount, 0) * ratio, 2);
    new_promo := round(coalesce(o.promo_discount, 0) * ratio, 2);
    gross := new_sub - new_disc - new_promo + coalesce(o.delivery_fee, 0) + coalesce(o.handling_fee, 0) + coalesce(o.platform_fee, 0);
    new_wallet := least(coalesce(o.wallet_used_amount, 0), greatest(gross, 0));
    new_total := greatest(gross - new_wallet, 0);
    rate := case when old_sub > 0 then coalesce(o.commission_amount, 0) / old_sub else 0 end;
    comm := round(new_sub * rate, 2);
    if o.channel = 'website' then
      -- the shop pays its own coupon, commission is on the paid part, and the delivery fee is the shop's
      rate := case when old_sub - coalesce(o.discount_amount, 0) > 0 then coalesce(o.commission_amount, 0) / (old_sub - coalesce(o.discount_amount, 0)) else 0 end;
      comm := round((new_sub - new_disc) * rate, 2);
    end if;
    if o.payment_status::text = 'paid' then online_refund := greatest(coalesce(o.total_amount, 0) - new_total, 0); end if;
    wallet_refund := greatest(coalesce(o.wallet_used_amount, 0) - new_wallet, 0);
    update public.orders set subtotal = new_sub, discount_amount = new_disc, promo_discount = new_promo, wallet_used_amount = new_wallet,
           total_amount = new_total, commission_amount = comm, vendor_amount = new_sub - comm + case when o.channel = 'website' then coalesce(o.delivery_fee, 0) - new_disc else 0 end,
           item_refund_amount = coalesce(item_refund_amount, 0) + online_refund, updated_at = now()
     where id = o.id returning * into o;
    if online_refund + wallet_refund > 0 and o.customer_id is not null then
      insert into public.customer_wallet_transactions(customer_id, order_id, type, amount, reason)
      values (o.customer_id, o.id, 'credit', online_refund + wallet_refund, it.product_name || ' not available, order ' || coalesce(o.order_number, ''));
    end if;
    msg := format('%s is not available at %s. New total Rs %s%s.', it.product_name, coalesce(v.name, 'the store'), trim_scale(new_total),
                  case when online_refund + wallet_refund > 0 then ', Rs ' || trim_scale(online_refund + wallet_refund) || ' refunded to your wallet' else '' end);
  end if;

  perform public.log_order_event(o.id, 'item_rejected', 'vendor', uid, jsonb_build_object('item', it.product_name, 'reason', p_reason, 'new_total', new_total, 'cancelled', cancelled));
  if o.customer_id is not null then
    perform public.create_user_notification(o.customer_id, 'customer', case when cancelled then 'Order cancelled' else 'Item not available' end, msg,
      jsonb_build_object('type', 'order_item_rejected', 'order_id', o.id));
  end if;
  if pu is not null and not cancelled then
    perform public.create_user_notification(pu, 'delivery_partner', 'Order updated',
      format('Order #%s: %s removed. %s', o.order_number, it.product_name,
             case when o.payment_method::text = 'cash' then 'Collect Rs ' || trim_scale(case when o.advance_state = 'paid' then coalesce(o.cod_amount, 0) else new_total end) || ' from the customer.' else 'Paid online, nothing to collect.' end),
      jsonb_build_object('order_id', o.id, 'city_id', o.city_id, 'full_screen', 'false'));
  end if;
  return jsonb_build_object('order_id', o.id, 'cancelled', cancelled, 'new_total', new_total, 'new_subtotal', coalesce(new_sub, 0),
                            'refund', online_refund + wallet_refund, 'remaining_items', remaining);
end $function$;

CREATE OR REPLACE FUNCTION public.vendor_save_website(p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare vid uuid := public.current_vendor_id(); v public.vendors; st public.vendor_storefronts; s public.website_channel_settings;
        problem text; new_slug text; new_plan text; new_status text; color text;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  select * into v from public.vendors where id = vid;
  if public.website_vendor_kind(v) is null then raise exception 'Is category ke liye website abhi nahi hai.'; end if;
  if v.approval_status <> 'approved' or not v.is_active then raise exception 'Aapka account approve hone ke baad website chalu kar sakte hain.'; end if;
  s := public.website_settings(v.city_id);
  select * into st from public.vendor_storefronts where vendor_id = vid for update;
  new_slug := lower(trim(coalesce(p->>'slug', st.slug, public.website_slug_suggestion(vid))));
  problem := public.website_slug_problem(new_slug, vid);
  if problem is not null then raise exception '%', problem; end if;
  -- the plan changes only by a payment (or by the super admin), never by saving the website
  if coalesce(p->>'plan', 'commission_5') not in ('commission_5', 'subscription_999') then raise exception 'Invalid plan'; end if;
  if p->>'plan' = 'subscription_999' and st.plan is distinct from 'subscription_999' and not coalesce(st.free_access, false) then
    if not s.subscription_plan_enabled then
      raise exception 'Rs % wala plan jaldi aa raha hai. Abhi 5%% plan se website chalu karein.', trim_scale(s.subscription_price);
    end if;
    raise exception 'Rs % wala plan payment ke baad chalu hota hai. "Plan" mein jaakar payment karein.', trim_scale(s.subscription_price);
  end if;
  new_plan := coalesce(st.plan, 'commission_5');
  new_status := coalesce(p->>'status', st.status, 'draft');
  if new_status not in ('draft', 'live', 'paused') then raise exception 'Invalid status'; end if;
  if st.status = 'suspended' then raise exception 'Sndmart ne aapki website band ki hai: %. Support se baat karein.', coalesce(st.suspended_reason, 'reason not given'); end if;
  color := nullif(trim(coalesce(p->>'theme_color', st.theme->>'primary_color', '')), '');
  if color is not null and color !~ '^#[0-9a-fA-F]{6}$' then raise exception 'Rang #RRGGBB format mein ho (jaise #E23744).'; end if;
  if st.id is null then
    insert into public.vendor_storefronts(vendor_id, slug, status, plan) values (vid, new_slug, 'draft', new_plan) returning * into st;
  end if;
  begin
  update public.vendor_storefronts set
    slug = new_slug,
    plan = new_plan,
    status = new_status,
    badge_enabled = case when p ? 'badge_enabled' and public.website_plan_active(st) then (p->>'badge_enabled')::boolean else badge_enabled end,
    tagline = case when p ? 'tagline' then nullif(trim(p->>'tagline'), '') else tagline end,
    theme = case when color is null then theme - 'primary_color' else theme || jsonb_build_object('primary_color', lower(color)) end,
    website_discount_percent = coalesce((p->>'website_discount_percent')::numeric, website_discount_percent),
    customer_delivery_fee_mode = coalesce(p->>'customer_delivery_fee_mode', customer_delivery_fee_mode),
    customer_delivery_fee = coalesce((p->>'customer_delivery_fee')::numeric, customer_delivery_fee),
    free_delivery_above = case when p ? 'free_delivery_above' then (p->>'free_delivery_above')::numeric else free_delivery_above end,
    about = case when p ? 'about' then nullif(trim(p->>'about'), '') else about end,
    announcement = case when p ? 'announcement' then nullif(trim(p->>'announcement'), '') else announcement end,
    seo_title = case when p ? 'seo_title' then nullif(trim(p->>'seo_title'), '') else seo_title end,
    seo_description = case when p ? 'seo_description' then nullif(trim(p->>'seo_description'), '') else seo_description end,
    contact_phone = case when p ? 'contact_phone' then nullif(regexp_replace(p->>'contact_phone', '[\s-]', '', 'g'), '') else contact_phone end,
    whatsapp_phone = case when p ? 'whatsapp_phone' then nullif(regexp_replace(p->>'whatsapp_phone', '[\s-]', '', 'g'), '') else whatsapp_phone end,
    instagram_url = case when p ? 'instagram_url' then nullif(trim(p->>'instagram_url'), '') else instagram_url end,
    facebook_url = case when p ? 'facebook_url' then nullif(trim(p->>'facebook_url'), '') else facebook_url end,
    category_order = case when jsonb_typeof(p->'category_order') = 'array'
                          then array(select (e)::uuid from jsonb_array_elements_text(p->'category_order') e
                                      where (e)::uuid in (select c.id from public.categories c where c.vendor_id = vid))
                          else category_order end,
    hidden_category_ids = case when jsonb_typeof(p->'hidden_category_ids') = 'array'
                          then array(select (e)::uuid from jsonb_array_elements_text(p->'hidden_category_ids') e
                                      where (e)::uuid in (select c.id from public.categories c where c.vendor_id = vid))
                          else hidden_category_ids end,
    min_order_amount = coalesce((p->>'min_order_amount')::numeric, min_order_amount),
    delivery_radius_km = case when p ? 'delivery_radius_km' then nullif((p->>'delivery_radius_km')::numeric, 0) else delivery_radius_km end,
    delivery_enabled = coalesce((p->>'delivery_enabled')::boolean, delivery_enabled),
    pickup_enabled = coalesce((p->>'pickup_enabled')::boolean, pickup_enabled),
    pickup_note = case when p ? 'pickup_note' then nullif(trim(p->>'pickup_note'), '') else pickup_note end,
    track_stock = coalesce((p->>'track_stock')::boolean, track_stock),
    accept_cash = coalesce((p->>'accept_cash')::boolean, accept_cash),
    accept_upi = coalesce((p->>'accept_upi')::boolean, accept_upi),
    website_open_time = case when p ? 'website_open_time' then nullif(p->>'website_open_time', '')::time else website_open_time end,
    website_close_time = case when p ? 'website_close_time' then nullif(p->>'website_close_time', '')::time else website_close_time end
   where id = st.id returning * into st;
  exception
    when check_violation then
      get stacked diagnostics problem = constraint_name;
      raise exception '%', case
        when problem like '%about%' then '"About us" 600 akshar tak ho.'
        when problem like '%contact_phone%' or problem like '%whatsapp_phone%' then 'Mobile number 10 digit ka ho (jaise 9876543210).'
        when problem like '%instagram%' then 'Instagram link aise ho: https://instagram.com/aapka_naam'
        when problem like '%facebook%' then 'Facebook link aise ho: https://facebook.com/aapka_page'
        when problem like '%announcement%' then 'Offer line 120 akshar tak ho.'
        when problem like '%seo_title%' then 'Google title 70 akshar tak ho.'
        when problem like '%seo_description%' then 'Google description 160 akshar tak ho.'
        when problem like '%min_order%' then 'Minimum order Rs 0 se Rs 5000 tak ho.'
        when problem like '%radius%' then 'Delivery doori 1 se 30 km tak ho.'
        when problem like '%payment_mode%' then 'Cash ya UPI mein se kam se kam ek chalu rakhein.'
        when problem like '%fulfilment%' then 'Delivery ya pickup mein se kam se kam ek chalu rakhein.'
        when problem like '%pickup_note%' then 'Pickup note 120 akshar tak ho.'
        when problem like '%hours%' then 'Khulne aur band hone ka time dono daalein, ya dono khali chhodein.'
        when problem like '%delivery_fee%' then 'Delivery fee Rs 0 se Rs 200 tak ho.'
        when problem like '%free_above%' then '"Free above" ke liye amount daalein.'
        when problem like '%discount%' then 'Discount 0 se 90% tak ho.'
        else 'Kuch value sahi nahi hai. Dobara check karein.' end;
    when invalid_datetime_format or invalid_text_representation then
      raise exception 'Time ya number sahi format mein daalein.';
  end;
  return public.vendor_get_my_website();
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
    'url', case when st.domain_verified and st.custom_domain is not null and public.website_plan_active(st)
                then 'https://' || st.custom_domain else 'https://' || st.slug || '.' || public.website_base_domain() end,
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

-- called by the website itself; wrong words and closed websites are ignored
create or replace function public.storefront_track(p_storefront_id uuid, p_event text, p_source text default 'direct')
returns void language plpgsql security definer set search_path to '' as $$
begin
  if p_event is null or p_event not in ('visit', 'visitor', 'product', 'cart', 'checkout') then return; end if;
  if not exists (select 1 from public.vendor_storefronts where id = p_storefront_id and status = 'live') then return; end if;
  insert into public.website_visits as w (storefront_id, day, event, source, n)
  values (p_storefront_id, (now() at time zone 'Asia/Kolkata')::date, p_event,
          case when p_source in ('direct', 'qr', 'whatsapp', 'instagram', 'facebook', 'google') then p_source else 'other' end, 1)
  on conflict (storefront_id, day, event, source) do update set n = w.n + 1 where w.n < 1000000;
end $$;
revoke all on function public.storefront_track(uuid, text, text) from public, anon, authenticated;
grant execute on function public.storefront_track(uuid, text, text) to anon, authenticated;

CREATE OR REPLACE FUNCTION public.vendor_website_dashboard(p_days integer DEFAULT 30)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare vid uuid := public.current_vendor_id(); st public.vendor_storefronts; d int; since timestamptz; res jsonb;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  d := least(greatest(coalesce(p_days, 30), 1), 90);
  since := date_trunc('day', now() at time zone 'Asia/Kolkata') at time zone 'Asia/Kolkata' - make_interval(days => d - 1);
  select * into st from public.vendor_storefronts where vendor_id = vid;
  with o as (
    select * from public.orders where vendor_id = vid and channel = 'website' and created_at >= since
  ), del as (select * from o where status = 'delivered'),
  firsts as (
    select customer_id, min(created_at) first_at from public.orders
     where vendor_id = vid and channel = 'website' and status = 'delivered' group by customer_id
  )
  select jsonb_build_object(
    'days', d,
    'orders', (select count(*) from del),
    'sales', coalesce((select sum(subtotal) from del), 0),
    'delivery_fees_collected', coalesce((select sum(delivery_fee) from del), 0),
    'commission', coalesce((select sum(commission_amount) from del), 0),
    'delivery_charges', coalesce((select sum(vendor_delivery_charge) from del), 0),
    'net_earning', coalesce((select sum(vendor_amount - vendor_delivery_charge) from del), 0),
    'avg_order', coalesce((select round(avg(subtotal), 2) from del), 0),
    'cancelled', (select count(*) from o where status in ('cancelled', 'rejected')),
    'open_orders', (select count(*) from o where status in ('pending', 'confirmed', 'preparing', 'ready', 'out_for_delivery')),
    'customers', (select count(distinct customer_id) from del),
    'new_customers', (select count(*) from firsts f where f.first_at >= since),
    'repeat_customers', (select count(*) from (select customer_id from del group by customer_id having count(*) > 1) r),
    'top_items', coalesce((select jsonb_agg(t order by t.qty desc, t.sales desc) from (
        select oi.product_name as name, sum(oi.quantity) as qty, sum(oi.total_price) as sales
          from public.order_items oi join del on del.id = oi.order_id
         where oi.item_status is distinct from 'rejected'
         group by oi.product_name order by sum(oi.quantity) desc, sum(oi.total_price) desc limit 5) t), '[]'::jsonb),
    'daily', coalesce((select jsonb_agg(jsonb_build_object('date', g.day, 'orders', coalesce(x.n, 0), 'sales', coalesce(x.sales, 0)) order by g.day)
        from generate_series((since at time zone 'Asia/Kolkata')::date, (now() at time zone 'Asia/Kolkata')::date, interval '1 day') g(day)
        left join (select (created_at at time zone 'Asia/Kolkata')::date as day, count(*) n, sum(subtotal) sales from del group by 1) x on x.day = g.day::date), '[]'::jsonb),
    'discounts', coalesce((select sum(discount_amount) from del), 0),
    'pickup_orders', (select count(*) from del where fulfilment = 'pickup'),
    'visitors', coalesce((select sum(n) from public.website_visits w where w.storefront_id = st.id and w.event = 'visitor' and w.day >= (since at time zone 'Asia/Kolkata')::date), 0),
    'visits', coalesce((select sum(n) from public.website_visits w where w.storefront_id = st.id and w.event = 'visit' and w.day >= (since at time zone 'Asia/Kolkata')::date), 0),
    'carts', coalesce((select sum(n) from public.website_visits w where w.storefront_id = st.id and w.event = 'cart' and w.day >= (since at time zone 'Asia/Kolkata')::date), 0),
    'checkouts', coalesce((select sum(n) from public.website_visits w where w.storefront_id = st.id and w.event = 'checkout' and w.day >= (since at time zone 'Asia/Kolkata')::date), 0),
    'placed', (select count(*) from o),
    'sources', coalesce((select jsonb_agg(jsonb_build_object('source', q.source, 'visitors', q.n) order by q.n desc) from (
        select w.source, sum(w.n) as n from public.website_visits w where w.storefront_id = st.id and w.event = 'visitor' and w.day >= (since at time zone 'Asia/Kolkata')::date group by 1) q), '[]'::jsonb),
    'wallet_balance', public.vendor_wallet_balance(vid),
    'accepting_orders', st.id is not null and public.storefront_closed_reason(st) is null,
    'closed_reason', case when st.id is not null then public.storefront_closed_reason(st) end
  ) into res;
  return res;
end $function$;

commit;
