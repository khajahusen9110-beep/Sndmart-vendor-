-- Own delivery: City Admin approval, customer OTP, and City Admin control of hotel websites.
-- Builds on 20261219100000_vendor_website_phase1.sql, 20261219110000_vendor_website_design.sql,
-- 20261219120000_vendor_own_delivery.sql and 20261219130000_vendor_order_status_guard.sql (all live since Dec 20).
--
-- Run once in the Supabase SQL Editor (not between 5:30 and 8 PM). Safe to run twice.
--
-- What changes
--   1. Own delivery needs City Admin approval, per hotel/shop. It starts OFF for everyone.
--      * vendors.own_delivery_allowed (default false). Only a City Admin (of that city) or the super admin can change it.
--      * A vendor can pick "Own delivery" only while it is allowed (app button and direct table writes are both checked).
--      * Turning it off moves the vendor back to Sndmart riders for NEW orders. Orders it is already delivering stay with it.
--      * Any vendor already on own delivery when this runs goes back to Sndmart delivery (live count on Dec 20: 0).
--   2. Own delivery needs the customer's OTP to finish.
--      * Every own-delivery order gets a 4-digit OTP, kept in its own table that vendors cannot read.
--      * The customer sees it in the app / website (customer_own_delivery_otp) and can get it again by app notification
--        and WhatsApp when the shop presses "Send OTP" (vendor_send_own_delivery_otp).
--      * The vendor marks "delivered" only with that OTP (vendor_complete_own_delivery). 5 wrong tries lock it for 15 minutes.
--      * The old direct "out for delivery -> delivered" step for vendors is removed (table write and transition_order_status).
--      * A City Admin can still mark such an order delivered from the City Admin Orders page if the customer has no phone.
--   3. Customer notifications for own-delivery orders say the shop will deliver (not "waiting for the delivery partner").
--   4. City Admin (for their own city) can now also change website rates, a website's plan and custom-domain status,
--      and see the custom-domain list. Before this only the super admin could.
--   5. Closes an old hole: generate_delivery_otp could be called by anyone (even logged out) and returned a fresh rider OTP.
--      No app uses it, so outside callers lose access. The rider flow (delivery_partner_complete_delivery) is unchanged.
--
-- Changed production functions (bodies copied from production on Dec 20, changes marked "approval" or "otp"):
--   trg_order_delivery_by, vendor_set_delivery_mode, vendor_get_delivery_mode, admin_set_vendor_delivery_mode,
--   vendor_order_status_step_allowed, transition_order_status, notify_order_status_change, default_customer_notification,
--   admin_save_website_settings, admin_set_storefront_plan, admin_set_website_domain_status.

begin;

-- =============================================================================================
-- 1. City Admin approval for own delivery
-- =============================================================================================
alter table public.vendors add column if not exists own_delivery_allowed boolean not null default false;
alter table public.vendors add column if not exists own_delivery_allowed_at timestamptz;
alter table public.vendors add column if not exists own_delivery_allowed_by uuid;
comment on column public.vendors.own_delivery_allowed is
  'City Admin approval for own delivery. Off by default; while off the vendor cannot choose delivery_mode = own.';

-- start with everyone OFF (approval): a vendor that switched itself on before this goes back to Sndmart riders.
-- Orders already placed keep their delivery_by, so nothing on its way is stranded.
update public.vendors
   set delivery_mode = 'sndmart', delivery_mode_changed_at = now()
 where delivery_mode = 'own' and not own_delivery_allowed;

-- Vendors can write their own vendors row (RLS vendors_owner_admin_write), so the rule lives in a trigger, not only in the RPC.
create or replace function public.guard_vendor_own_delivery()
returns trigger language plpgsql set search_path to 'public' as $$
begin
  if tg_op = 'INSERT' then
    if not (public.is_privileged_writer() or (new.city_id is not null and public.is_city_admin_for(new.city_id))) then
      new.own_delivery_allowed := false;
      new.own_delivery_allowed_at := null;
      new.own_delivery_allowed_by := null;
    end if;
    if new.delivery_mode = 'own' and not coalesce(new.own_delivery_allowed, false) then
      new.delivery_mode := 'sndmart';
    end if;
    return new;
  end if;

  if (new.own_delivery_allowed is distinct from old.own_delivery_allowed
      or new.own_delivery_allowed_at is distinct from old.own_delivery_allowed_at
      or new.own_delivery_allowed_by is distinct from old.own_delivery_allowed_by)
     and not (public.is_privileged_writer() or (old.city_id is not null and public.is_city_admin_for(old.city_id))) then
    raise exception 'Own delivery sirf City Admin chalu ya band kar sakta hai.' using errcode = '42501';
  end if;
  if new.delivery_mode = 'own' and old.delivery_mode is distinct from 'own' and not coalesce(new.own_delivery_allowed, false) then
    raise exception 'Own delivery abhi band hai. City Admin se chalu karwayein.' using errcode = '42501';
  end if;
  -- the permission was taken away while the vendor was on own delivery: new orders go to Sndmart riders again
  if new.delivery_mode = 'own' and not coalesce(new.own_delivery_allowed, false) then
    new.delivery_mode := 'sndmart';
    new.delivery_mode_changed_at := now();
  end if;
  return new;
end $$;
drop trigger if exists trg_guard_vendor_own_delivery on public.vendors;
create trigger trg_guard_vendor_own_delivery
  before insert or update of delivery_mode, own_delivery_allowed, own_delivery_allowed_at, own_delivery_allowed_by on public.vendors
  for each row execute function public.guard_vendor_own_delivery();

-- the order's snapshot also checks the approval (approval)
create or replace function public.trg_order_delivery_by()
returns trigger language plpgsql security definer set search_path to 'public' as $$
begin
  if new.vendor_id is not null and exists (select 1 from public.vendors v where v.id = new.vendor_id and v.delivery_mode = 'own'
                                                                      and v.own_delivery_allowed) then
    new.delivery_by := 'vendor';
  else
    new.delivery_by := 'sndmart';
  end if;
  return new;
end $$;

create or replace function public.vendor_get_delivery_mode()
returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
declare vid uuid := public.current_vendor_id(); v public.vendors;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  select * into v from public.vendors where id = vid;
  return jsonb_build_object(
    'mode', v.delivery_mode, 'changed_at', v.delivery_mode_changed_at,
    'allowed', v.own_delivery_allowed,                                                     -- approval
    'open_own_deliveries', (select count(*) from public.orders o where o.vendor_id = vid and o.delivery_by = 'vendor'
                              and o.status in ('confirmed', 'preparing', 'ready', 'out_for_delivery')),
    'open_rider_deliveries', (select count(*) from public.orders o where o.vendor_id = vid and o.delivery_by = 'sndmart'
                                and o.status in ('confirmed', 'preparing', 'ready', 'out_for_delivery')));
end $$;

create or replace function public.vendor_set_delivery_mode(p_mode text)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare vid uuid := public.current_vendor_id(); v public.vendors;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  if p_mode not in ('sndmart', 'own') then raise exception 'Delivery: sndmart ya own chunein.'; end if;
  select * into v from public.vendors where id = vid for update;
  if v.approval_status <> 'approved' or not v.is_active then raise exception 'Aapka account approve hone ke baad ye badal sakte hain.'; end if;
  if p_mode = 'own' and not v.own_delivery_allowed then                                    -- approval
    raise exception 'Own delivery abhi band hai. City Admin se chalu karwayein.';
  end if;
  if v.delivery_mode is distinct from p_mode then
    update public.vendors set delivery_mode = p_mode, delivery_mode_changed_at = now() where id = vid;
  end if;
  return public.vendor_get_delivery_mode();
end $$;

-- City Admin (own city) or super admin: allow / stop own delivery for one vendor
create or replace function public.admin_set_vendor_own_delivery(p_vendor_id uuid, p_allowed boolean)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare v public.vendors; was_allowed boolean; was_mode text;
begin
  select * into v from public.vendors where id = p_vendor_id for update;
  if v.id is null then raise exception 'Vendor not found'; end if;
  if not (public.is_super_admin() or (v.city_id is not null and public.is_city_admin_for(v.city_id))) then raise exception 'Not allowed'; end if;
  if p_allowed is null then raise exception 'Choose on or off'; end if;
  was_allowed := v.own_delivery_allowed; was_mode := v.delivery_mode;
  if p_allowed then
    update public.vendors set own_delivery_allowed = true,
           own_delivery_allowed_at = case when was_allowed then own_delivery_allowed_at else now() end,
           own_delivery_allowed_by = case when was_allowed then own_delivery_allowed_by else auth.uid() end
     where id = v.id returning * into v;
  else
    update public.vendors set own_delivery_allowed = false, own_delivery_allowed_at = null, own_delivery_allowed_by = auth.uid(),
           delivery_mode = 'sndmart',
           delivery_mode_changed_at = case when delivery_mode = 'own' then now() else delivery_mode_changed_at end
     where id = v.id returning * into v;
  end if;
  if v.user_id is not null and was_allowed is distinct from p_allowed then
    if p_allowed then
      perform public.create_user_notification(v.user_id, 'vendor', 'Own delivery ki permission mil gayi',
        'Ab aap app mein Delivery setting se "Own delivery" chun sakte hain. Har order customer ke OTP se hi delivered hoga.',
        jsonb_build_object('type', 'own_delivery_allowed', 'allowed', true));
    else
      perform public.create_user_notification(v.user_id, 'vendor', 'Own delivery band ki gayi',
        case when was_mode = 'own'
             then 'Naye orders ab Sndmart rider deliver karenge. Jo orders aap abhi deliver kar rahe hain, unhe customer ke OTP se poora karein.'
             else 'City Admin ne own delivery ki permission band kar di hai.' end,
        jsonb_build_object('type', 'own_delivery_allowed', 'allowed', false));
    end if;
  end if;
  return jsonb_build_object('vendor_id', v.id, 'allowed', v.own_delivery_allowed, 'mode', v.delivery_mode,
    'open_own_deliveries', (select count(*) from public.orders o where o.vendor_id = v.id and o.delivery_by = 'vendor'
                              and o.status in ('confirmed', 'preparing', 'ready', 'out_for_delivery')));
end $$;

-- City Admin page: every approved vendor of the city with its delivery setting
create or replace function public.admin_list_vendor_delivery(p_city_id uuid)
returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
begin
  if p_city_id is null or not (public.is_super_admin() or public.is_city_admin_for(p_city_id)) then raise exception 'Not allowed'; end if;
  return coalesce((
    select jsonb_agg(r order by r.own_delivery_allowed desc, r.open_own_deliveries desc, r.name) from (
      select v.id, v.name, v.vendor_type::text as vendor_type, v.is_active, v.is_open, v.delivery_mode, v.own_delivery_allowed,
             v.own_delivery_allowed_at, v.delivery_mode_changed_at,
             (select count(*) from public.orders o where o.vendor_id = v.id and o.delivery_by = 'vendor'
                and o.status in ('confirmed', 'preparing', 'ready', 'out_for_delivery')) as open_own_deliveries,
             (select count(*) from public.orders o where o.vendor_id = v.id and o.delivery_by = 'vendor' and o.status = 'delivered'
                and o.created_at > now() - interval '30 days') as own_delivered_30d,
             st.slug as website_slug, st.status as website_status
        from public.vendors v
        left join public.vendor_storefronts st on st.vendor_id = v.id
       where v.city_id = p_city_id and v.approval_status::text = 'approved') r), '[]'::jsonb);
end $$;

-- the super admin's old switch: also open to the City Admin, and choosing "own" gives the approval too
create or replace function public.admin_set_vendor_delivery_mode(p_vendor_id uuid, p_mode text)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare v public.vendors;
begin
  select * into v from public.vendors where id = p_vendor_id;
  if v.id is null then raise exception 'Vendor not found'; end if;
  if not (public.is_super_admin() or (v.city_id is not null and public.is_city_admin_for(v.city_id))) then raise exception 'Not allowed'; end if;
  if p_mode not in ('sndmart', 'own') then raise exception 'Mode must be sndmart or own'; end if;
  update public.vendors set delivery_mode = p_mode, delivery_mode_changed_at = now(),
         own_delivery_allowed = case when p_mode = 'own' then true else own_delivery_allowed end,
         own_delivery_allowed_at = case when p_mode = 'own' and not own_delivery_allowed then now() else own_delivery_allowed_at end,
         own_delivery_allowed_by = case when p_mode = 'own' and not own_delivery_allowed then auth.uid() else own_delivery_allowed_by end
   where id = p_vendor_id;
  return jsonb_build_object('vendor_id', p_vendor_id, 'mode', p_mode);
end $$;

-- =============================================================================================
-- 2. Customer OTP for own delivery
-- =============================================================================================
create table if not exists public.own_delivery_otps (
  order_id uuid primary key references public.orders(id) on delete cascade,
  otp text not null,
  created_at timestamptz not null default now(),
  verified_at timestamptz,
  failed_attempts int not null default 0,
  last_failed_at timestamptz,
  sent_count int not null default 0,
  last_sent_at timestamptz
);
comment on table public.own_delivery_otps is
  'Delivery OTP of orders the vendor delivers itself. Only server functions read it: the customer gets it via customer_own_delivery_otp.';
alter table public.own_delivery_otps enable row level security;   -- no policies: no direct reads or writes from the apps
revoke all on public.own_delivery_otps from anon, authenticated;

create or replace function public.own_delivery_otp_ensure(p_order_id uuid)
returns text language plpgsql security definer set search_path to 'public' as $$
declare v text;
begin
  insert into public.own_delivery_otps(order_id, otp)
  values (p_order_id, lpad((abs(hashtextextended(gen_random_uuid()::text, 0)) % 10000)::text, 4, '0'))
  on conflict (order_id) do nothing;
  select otp into v from public.own_delivery_otps where order_id = p_order_id;
  return v;
end $$;

create or replace function public.trg_own_delivery_otp()
returns trigger language plpgsql security definer set search_path to 'public' as $$
begin
  perform public.own_delivery_otp_ensure(new.id);
  return new;
end $$;
drop trigger if exists trg_own_delivery_otp_insert on public.orders;
create trigger trg_own_delivery_otp_insert after insert on public.orders
  for each row when (new.delivery_by = 'vendor') execute function public.trg_own_delivery_otp();
drop trigger if exists trg_own_delivery_otp_status on public.orders;
create trigger trg_own_delivery_otp_status after update of status on public.orders
  for each row when (new.delivery_by = 'vendor' and new.status in ('confirmed', 'out_for_delivery')) execute function public.trg_own_delivery_otp();

-- the customer (app or website) reads the OTP of their own order
create or replace function public.customer_own_delivery_otp(p_order_id uuid)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare o public.orders;
begin
  if auth.uid() is null then raise exception 'Login required'; end if;
  select * into o from public.orders where id = p_order_id;
  if o.id is null or o.customer_id is distinct from auth.uid() then raise exception 'Order not found'; end if;
  if o.delivery_by is distinct from 'vendor' or o.status::text not in ('confirmed', 'preparing', 'ready', 'out_for_delivery') then
    return jsonb_build_object('delivery_by', o.delivery_by, 'status', o.status, 'otp', null);
  end if;
  return jsonb_build_object('delivery_by', o.delivery_by, 'status', o.status, 'otp', public.own_delivery_otp_ensure(o.id));
end $$;

-- the vendor finishes an own-delivery order with the customer's OTP
create or replace function public.vendor_complete_own_delivery(p_order_id uuid, p_otp text)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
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
  if o.status <> 'out_for_delivery' then raise exception 'Pehle order ko "Out for delivery" karein.'; end if;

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
  perform public.transition_order_status(o.id, 'delivered', auth.uid(), 'Delivered by the shop with the customer''s OTP');
  return jsonb_build_object('ok', true);
end $$;

-- "Send OTP": the customer gets the OTP again as an app notification, and on WhatsApp when that is set up
create or replace function public.vendor_send_own_delivery_otp(p_order_id uuid)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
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

  perform public.create_user_notification(o.customer_id, 'customer', 'Delivery OTP: ' || v_otp,
    'Order ' || coalesce(o.order_number, '') || ': ye OTP sirf dukaan ke delivery wale ko order milne par batayein.',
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
end $$;

-- vendors can no longer write "delivered" themselves (otp)
create or replace function public.vendor_order_status_step_allowed(p_from text, p_to text, p_own_delivery boolean)
 returns boolean
 language sql
 immutable
as $function$
  select (p_from, p_to) in (('pending', 'confirmed'), ('pending', 'rejected'), ('pending', 'cancelled'),
                            ('confirmed', 'preparing'), ('confirmed', 'cancelled'), ('confirmed', 'rejected'),
                            ('preparing', 'ready'))
      or (coalesce(p_own_delivery, false)
          and (p_from, p_to) in (('preparing', 'out_for_delivery'), ('ready', 'out_for_delivery')))
      -- out_for_delivery -> delivered: only through vendor_complete_own_delivery, with the customer's OTP
$function$;

create or replace function public.transition_order_status(p_order_id uuid, p_new_status text, p_actor_id uuid default null::uuid, p_note text default null::text)
 returns boolean
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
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

-- =============================================================================================
-- 3. Customer notifications for own-delivery orders
-- =============================================================================================
create or replace function public.default_customer_notification(p_event text)
 returns table(title text, body text)
 language sql
 immutable
as $function$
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
    ('out_for_delivery_own', 'On the way 🛵',   'Your order {order_number} is on the way with the shop''s delivery person. Give them the delivery OTP shown in your order.')
  ) as t(event_key, title, body)
  where t.event_key = p_event;
$function$;

create or replace function public.notify_order_status_change()
 returns trigger
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare vendor_user uuid; v_vendor_id uuid; v_hide_from_vendor boolean;
begin
  if new.status is not distinct from old.status then return new; end if;
  v_hide_from_vendor := (new.payment_method = 'upi' and new.payment_status is distinct from 'paid');

  v_vendor_id := new.vendor_id;
  IF v_vendor_id IS NULL THEN
    SELECT vendor_id INTO v_vendor_id FROM public.order_items WHERE order_id = new.id AND vendor_id IS NOT NULL LIMIT 1;
  END IF;
  select user_id into vendor_user from public.vendors where id=v_vendor_id;

  if vendor_user is not null and new.status != 'preparing' and not v_hide_from_vendor then
    perform public.notify_vendor_order_event(new.id, vendor_user);
  end if;
  if new.customer_id is not null and new.status::text <> 'pending' then
    perform public.notify_customer_order_event(new.id,
      case when new.delivery_by = 'vendor' and new.status::text in ('ready', 'out_for_delivery')
           then new.status::text || '_own' else new.status::text end);
  end if;
  return new;
end; $function$;

-- =============================================================================================
-- 4. Hotel websites: the City Admin manages its own city too
-- =============================================================================================
create or replace function public.admin_save_website_settings(p_city_id uuid, p jsonb)
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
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
  if nxt.base_km < 0 or nxt.base_km > 50 then raise exception 'Base km 0 se 50 ke beech rakhein'; end if;
  if nxt.base_charge < 0 or nxt.base_charge > 1000 then raise exception 'Base charge 0 se 1000 ke beech rakhein'; end if;
  if nxt.per_km_after < 0 or nxt.per_km_after > 200 then raise exception 'Per km charge 0 se 200 ke beech rakhein'; end if;
  if nxt.commission_percent < 0 or nxt.commission_percent > 50 then raise exception 'Commission 0 se 50 pratishat ke beech rakhein'; end if;
  if nxt.wallet_floor > 0 or nxt.wallet_floor < -100000 then raise exception 'Wallet ki neeche ki limit 0 ya minus mein rakhein'; end if;
  if nxt.wallet_alert_at > 0 or nxt.wallet_alert_at < nxt.wallet_floor then raise exception 'Alert wallet limit aur 0 ke beech rakhein'; end if;
  if nxt.subscription_price < 0 or nxt.subscription_price > 100000 then raise exception 'Monthly plan ki keemat 0 se 100000 ke beech rakhein'; end if;
  insert into public.website_channel_settings as w(city_id, base_km, base_charge, per_km_after, wallet_floor, wallet_alert_at,
                                                   commission_percent, subscription_plan_enabled, subscription_price, updated_at, updated_by)
  values (p_city_id, nxt.base_km, nxt.base_charge, nxt.per_km_after, nxt.wallet_floor, nxt.wallet_alert_at,
          nxt.commission_percent, nxt.subscription_plan_enabled, nxt.subscription_price, now(), auth.uid())
  on conflict (city_id) do update set base_km = excluded.base_km, base_charge = excluded.base_charge, per_km_after = excluded.per_km_after,
     wallet_floor = excluded.wallet_floor, wallet_alert_at = excluded.wallet_alert_at, commission_percent = excluded.commission_percent,
     subscription_plan_enabled = excluded.subscription_plan_enabled, subscription_price = excluded.subscription_price,
     updated_at = now(), updated_by = auth.uid();
  return to_jsonb(public.website_settings(p_city_id));
end $function$;

create or replace function public.admin_set_storefront_plan(p_storefront_id uuid, p_plan text, p_commission_percent numeric default null::numeric)
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare st public.vendor_storefronts; v_city uuid;
begin
  select v.city_id into v_city from public.vendor_storefronts s join public.vendors v on v.id = s.vendor_id where s.id = p_storefront_id;
  if not (public.is_super_admin() or (v_city is not null and public.is_city_admin_for(v_city))) then raise exception 'Not allowed'; end if;
  if p_plan not in ('commission_5', 'subscription_999') then raise exception 'Invalid plan'; end if;
  if p_commission_percent is not null and (p_commission_percent < 0 or p_commission_percent > 50) then raise exception 'Commission must be 0 to 50'; end if;
  perform set_config('sndmart.storefront_admin', 'true', true);
  update public.vendor_storefronts s set plan = p_plan,
         website_commission_percent = case when p_plan = 'subscription_999' then 0
                                           else coalesce(p_commission_percent,
                                                         case when s.plan = 'subscription_999'
                                                              then (public.website_settings((select v.city_id from public.vendors v where v.id = s.vendor_id))).commission_percent
                                                              else s.website_commission_percent end) end
   where s.id = p_storefront_id returning * into st;
  if st.id is null then raise exception 'Website not found'; end if;
  return public.storefront_json(st);
end $function$;

create or replace function public.admin_set_website_domain_status(p_storefront_id uuid, p_status text, p_note text default null::text)
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare st public.vendor_storefronts; v public.vendors;
begin
  if p_status not in ('verified', 'failed', 'pending') then raise exception 'Status must be verified, failed or pending'; end if;
  select * into st from public.vendor_storefronts where id = p_storefront_id for update;
  if st.id is null or st.custom_domain is null then raise exception 'This website has no domain'; end if;
  select * into v from public.vendors where id = st.vendor_id;
  if not (public.is_super_admin() or (v.city_id is not null and public.is_city_admin_for(v.city_id))) then raise exception 'Not allowed'; end if;
  if p_status = 'verified' and st.plan <> 'subscription_999' then raise exception 'Custom domains are only on the monthly plan'; end if;
  update public.vendor_storefronts set domain_status = p_status, domain_verified = (p_status = 'verified'),
         domain_verified_at = case when p_status = 'verified' then now() end, domain_note = left(nullif(trim(p_note), ''), 200)
   where id = st.id returning * into st;
  if v.user_id is not null and p_status <> 'pending' then
    perform public.create_user_notification(v.user_id, 'vendor',
      case when p_status = 'verified' then 'Aapka domain chalu ho gaya' else 'Domain abhi chalu nahi hua' end,
      case when p_status = 'verified' then 'Aapki website ab ' || st.custom_domain || ' par khulti hai.'
           else coalesce('Wajah: ' || st.domain_note, 'DNS records dobara check karein.') end,
      jsonb_build_object('type', 'website_domain', 'status', p_status, 'storefront_id', st.id));
  end if;
  return public.storefront_domain_json(st) || jsonb_build_object('storefront_id', st.id);
end $function$;

-- custom domains of one city (admin_list_website_domains lists every city and stays super-admin only)
create or replace function public.city_admin_list_website_domains(p_city_id uuid)
returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
begin
  if p_city_id is null or not (public.is_super_admin() or public.is_city_admin_for(p_city_id)) then raise exception 'Not allowed'; end if;
  return coalesce((select jsonb_agg(public.storefront_domain_json(s) || jsonb_build_object('storefront_id', s.id, 'slug', s.slug, 'vendor_name', v.name,
                                                                                         'plan', s.plan, 'website_status', s.status,
                                                                                         'added_at', s.domain_added_at, 'verified_at', s.domain_verified_at)
                                   order by (s.domain_status = 'pending') desc, s.domain_added_at desc nulls last)
                    from public.vendor_storefronts s join public.vendors v on v.id = s.vendor_id
                   where s.custom_domain is not null and v.city_id = p_city_id), '[]'::jsonb);
end $$;

-- =============================================================================================
-- 5. Old rider OTP helper: nobody outside the database may call it
-- =============================================================================================
revoke execute on function public.generate_delivery_otp(uuid) from public, anon, authenticated;
revoke execute on function public.verify_delivery_otp(uuid, text, uuid) from public, anon;
revoke execute on function public.get_delivery_assignment_details(uuid) from public, anon;

-- =============================================================================================
-- 6. Who may call what
-- =============================================================================================
revoke all on function public.guard_vendor_own_delivery() from public, anon, authenticated;
revoke all on function public.own_delivery_otp_ensure(uuid) from public, anon, authenticated;
revoke all on function public.trg_own_delivery_otp() from public, anon, authenticated;

revoke all on function public.admin_set_vendor_own_delivery(uuid, boolean) from public, anon;
revoke all on function public.admin_list_vendor_delivery(uuid) from public, anon;
revoke all on function public.admin_set_vendor_delivery_mode(uuid, text) from public, anon;
revoke all on function public.customer_own_delivery_otp(uuid) from public, anon;
revoke all on function public.vendor_complete_own_delivery(uuid, text) from public, anon;
revoke all on function public.vendor_send_own_delivery_otp(uuid) from public, anon;
revoke all on function public.city_admin_list_website_domains(uuid) from public, anon;
revoke all on function public.admin_save_website_settings(uuid, jsonb) from public, anon;
revoke all on function public.admin_set_storefront_plan(uuid, text, numeric) from public, anon;
revoke all on function public.admin_set_website_domain_status(uuid, text, text) from public, anon;
revoke all on function public.vendor_set_delivery_mode(text) from public, anon;
revoke all on function public.vendor_get_delivery_mode() from public, anon;

grant execute on function public.admin_set_vendor_own_delivery(uuid, boolean) to authenticated;
grant execute on function public.admin_list_vendor_delivery(uuid) to authenticated;
grant execute on function public.admin_set_vendor_delivery_mode(uuid, text) to authenticated;
grant execute on function public.customer_own_delivery_otp(uuid) to authenticated;
grant execute on function public.vendor_complete_own_delivery(uuid, text) to authenticated;
grant execute on function public.vendor_send_own_delivery_otp(uuid) to authenticated;
grant execute on function public.city_admin_list_website_domains(uuid) to authenticated;
grant execute on function public.admin_save_website_settings(uuid, jsonb) to authenticated;
grant execute on function public.admin_set_storefront_plan(uuid, text, numeric) to authenticated;
grant execute on function public.admin_set_website_domain_status(uuid, text, text) to authenticated;
grant execute on function public.vendor_set_delivery_mode(text) to authenticated;
grant execute on function public.vendor_get_delivery_mode() to authenticated;

notify pgrst, 'reload schema';

commit;

-- After running, this should show own_delivery_allowed = 0 vendors allowed and 0 on own delivery:
--   select count(*) filter (where own_delivery_allowed) allowed, count(*) filter (where delivery_mode = 'own') own from public.vendors;
