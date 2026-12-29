-- Stores first: Sndmart delivery on / off for a whole city, and the City Admin makes a website for a shop.
--
-- 1. City Admin > Websites & delivery > "Sndmart delivery in this city" (admin_set_city_delivery).
--    OFF: every shop of the city delivers its own orders (vendors.delivery_mode = 'own', as in 20261219120000_vendor_own_delivery.sql,
--         so OTP, wallet, commission and charges follow the rules that shop deliveries already have). New shops start that way too.
--         Sndmart's own groceries (orders without a shop) cannot be ordered, riders get no target messages and cannot book slots
--         (a slot has a waiting amount), and slots that have not started are cancelled without a penalty.
--         Orders a rider already has stay with the rider.
--    ON:  every shop gets back what it had before.
--    It starts ON: running this file changes nothing until somebody uses the switch.
-- 2. City Admin > Websites & delivery > "Shops without a website" > Make website (admin_make_website). The shop starts on the Free plan
--    with the design of its category and changes everything later in the vendor app.
--
-- Changed production functions (bodies copied from production on 29 Dec 2026): trg_order_delivery_by, vendor_get_delivery_mode,
-- vendor_set_delivery_mode, push_tick, push_tick_weekly.
-- Needs 20261231140000_registration_resume_one_number.sql. Undo: rollbacks/20261231150000_city_delivery_switch_admin_website_rollback.sql

begin;

-- ---------------------------------------------------------------- the switch
alter table public.cities add column if not exists sndmart_delivery boolean not null default true;
alter table public.cities add column if not exists sndmart_delivery_changed_at timestamptz;
comment on column public.cities.sndmart_delivery is 'false = no Sndmart riders in this city: every shop delivers its own orders. Changed only with admin_set_city_delivery.';

-- What each shop had before the city was switched off, to give it back later. A shop that is not here had Sndmart delivery.
create table if not exists public.city_delivery_off_vendors (
  vendor_id uuid primary key references public.vendors(id) on delete cascade,
  city_id uuid not null references public.cities(id) on delete cascade,
  was_mode text not null check (was_mode in ('sndmart', 'own')),
  was_allowed boolean not null,
  was_allowed_at timestamptz,
  was_allowed_by uuid,
  created_at timestamptz not null default now()
);
create index if not exists city_delivery_off_vendors_city_idx on public.city_delivery_off_vendors(city_id);
alter table public.city_delivery_off_vendors enable row level security;
revoke all on public.city_delivery_off_vendors from public, anon, authenticated;

create or replace function public.city_delivery_on(p_city_id uuid) returns boolean
language sql stable security definer set search_path to '' as $$
  select coalesce((select c.sndmart_delivery from public.cities c where c.id = p_city_id), true) $$;

-- While the city is off, no shop can be on Sndmart delivery: not a new one, not one that moves here, not by a change for one shop.
create or replace function public.vendor_follow_city_delivery() returns trigger
language plpgsql security definer set search_path to '' as $$
declare r public.city_delivery_off_vendors;
begin
  if not public.city_delivery_on(new.city_id) then
    if tg_op = 'UPDATE' and new.city_id is not distinct from old.city_id and old.delivery_mode = 'own' and (new.delivery_mode <> 'own' or not new.own_delivery_allowed) then
      raise exception 'Sndmart delivery is off in this city, so every shop delivers its own orders.' using errcode = 'P0001';
    end if;
    if tg_op = 'UPDATE' and new.city_id is distinct from old.city_id and public.city_delivery_on(old.city_id) then
      insert into public.city_delivery_off_vendors (vendor_id, city_id, was_mode, was_allowed, was_allowed_at, was_allowed_by)
      values (old.id, new.city_id, old.delivery_mode, old.own_delivery_allowed, old.own_delivery_allowed_at, old.own_delivery_allowed_by) on conflict (vendor_id) do nothing;
    end if;
    if new.delivery_mode <> 'own' then new.delivery_mode_changed_at := now(); end if;
    new.delivery_mode := 'own'; new.own_delivery_allowed := true;
  elsif tg_op = 'UPDATE' and new.city_id is distinct from old.city_id and not public.city_delivery_on(old.city_id) then
    delete from public.city_delivery_off_vendors where vendor_id = new.id returning * into r;
    new.delivery_mode := coalesce(r.was_mode, 'sndmart'); new.delivery_mode_changed_at := now();
    new.own_delivery_allowed := coalesce(r.was_allowed, false); new.own_delivery_allowed_at := r.was_allowed_at; new.own_delivery_allowed_by := r.was_allowed_by;
  end if;
  return new;
end $$;
drop trigger if exists trg_vendor_follow_city_delivery on public.vendors;  -- runs after trg_guard_vendor_own_delivery (alphabetical)
create trigger trg_vendor_follow_city_delivery before insert or update of delivery_mode, own_delivery_allowed, city_id on public.vendors
  for each row execute function public.vendor_follow_city_delivery();

-- A slot pays a waiting amount, so without deliveries it must not be booked.
create or replace function public.guard_slot_city_delivery() returns trigger
language plpgsql security definer set search_path to '' as $$
begin
  if new.status = 'booked' and not public.city_delivery_on(new.city_id) then
    raise exception 'Sndmart delivery is off in your city now, so slots cannot be booked.' using errcode = 'P0001';
  end if;
  return new;
end $$;
drop trigger if exists trg_guard_slot_city_delivery on public.partner_shift_bookings;
create trigger trg_guard_slot_city_delivery before insert on public.partner_shift_bookings
  for each row execute function public.guard_slot_city_delivery();

-- For the screen: on or off, and how many shops, riders and open orders it is about.
create or replace function public.admin_get_city_delivery(p_city_id uuid) returns jsonb
language plpgsql stable security definer set search_path to '' as $$
declare c public.cities;
begin
  if p_city_id is null or not (public.is_super_admin() or public.is_city_admin_for(p_city_id)) then raise exception 'Not allowed'; end if;
  select * into c from public.cities where id = p_city_id;
  if c.id is null then raise exception 'City not found.'; end if;
  return jsonb_build_object('on', c.sndmart_delivery, 'changed_at', c.sndmart_delivery_changed_at,
    'shops', (select count(*) from public.vendors v where v.city_id = c.id and v.approval_status::text = 'approved' and v.is_active),
    'shops_own', (select count(*) from public.vendors v where v.city_id = c.id and v.approval_status::text = 'approved' and v.is_active and v.delivery_mode = 'own'),
    'riders', (select count(*) from public.delivery_partners d where d.city_id = c.id and d.approval_status::text = 'approved' and d.is_active),
    'rider_orders', (select count(*) from public.orders o where o.city_id = c.id and o.delivery_by = 'sndmart' and o.status::text in ('pending', 'confirmed', 'preparing', 'ready', 'out_for_delivery')),
    'slots', (select count(*) from public.partner_shift_bookings b where b.city_id = c.id and b.status = 'booked' and b.starts_at > now()));
end $$;

create or replace function public.admin_set_city_delivery(p_city_id uuid, p_on boolean) returns jsonb
language plpgsql security definer set search_path to '' as $$
declare c public.cities; r record;
begin
  if p_city_id is null or not (public.is_super_admin() or public.is_city_admin_for(p_city_id)) then raise exception 'Not allowed'; end if;
  if p_on is null then raise exception 'Choose on or off.'; end if;
  select * into c from public.cities where id = p_city_id for update;
  if c.id is null then raise exception 'City not found.'; end if;
  if c.sndmart_delivery = p_on then return public.admin_get_city_delivery(p_city_id); end if;

  if p_on then
    update public.cities set sndmart_delivery = true, sndmart_delivery_changed_at = now() where id = c.id;
    for r in select v.id, v.user_id, v.approval_status::text = 'approved' and v.is_active as active, coalesce(o.was_mode, 'sndmart') as mode, coalesce(o.was_allowed, false) as allowed,
                    o.was_allowed_at, o.was_allowed_by
               from public.vendors v left join public.city_delivery_off_vendors o on o.vendor_id = v.id where v.city_id = c.id order by v.id loop
      update public.vendors set delivery_mode = r.mode, own_delivery_allowed = r.allowed, own_delivery_allowed_at = r.was_allowed_at, own_delivery_allowed_by = r.was_allowed_by,
             delivery_mode_changed_at = case when delivery_mode is distinct from r.mode then now() else delivery_mode_changed_at end where id = r.id;
      if r.active and r.user_id is not null and r.mode = 'sndmart' then
        perform public.create_user_notification(r.user_id, 'vendor', 'Sndmart riders deliver again',
          'Sndmart delivery is on again in ' || c.name || '. Riders deliver your new orders. Finish the orders you are delivering now with the customer''s OTP.',
          jsonb_build_object('type', 'city_delivery', 'on', true));
      end if;
    end loop;
    delete from public.city_delivery_off_vendors where city_id = c.id;
  else
    delete from public.city_delivery_off_vendors where city_id = c.id;
    insert into public.city_delivery_off_vendors (vendor_id, city_id, was_mode, was_allowed, was_allowed_at, was_allowed_by)
    select v.id, c.id, v.delivery_mode, v.own_delivery_allowed, v.own_delivery_allowed_at, v.own_delivery_allowed_by from public.vendors v where v.city_id = c.id
    on conflict (vendor_id) do update set city_id = excluded.city_id, was_mode = excluded.was_mode, was_allowed = excluded.was_allowed, was_allowed_at = excluded.was_allowed_at, was_allowed_by = excluded.was_allowed_by, created_at = now();
    update public.cities set sndmart_delivery = false, sndmart_delivery_changed_at = now() where id = c.id;
    for r in select v.id, v.user_id, v.approval_status::text = 'approved' and v.is_active as active, v.delivery_mode as mode from public.vendors v where v.city_id = c.id order by v.id loop
      update public.vendors set delivery_mode = 'own', own_delivery_allowed = true,
             own_delivery_allowed_at = coalesce(own_delivery_allowed_at, now()), own_delivery_allowed_by = coalesce(own_delivery_allowed_by, auth.uid()),
             delivery_mode_changed_at = case when delivery_mode <> 'own' then now() else delivery_mode_changed_at end where id = r.id;
      if r.active and r.user_id is not null and r.mode <> 'own' then
        perform public.create_user_notification(r.user_id, 'vendor', 'You now deliver your own orders',
          'Sndmart delivery is off in ' || c.name || '. You deliver your new orders yourself and finish each one with the customer''s 4-digit OTP. The delivery fee is yours.',
          jsonb_build_object('type', 'city_delivery', 'on', false));
      end if;
    end loop;
    for r in update public.partner_shift_bookings b set status = 'admin_cancelled', cancelled_at = now(), settled_at = now(), result_note = 'Sndmart delivery is off in the city (no penalty)'
              where b.city_id = c.id and b.status = 'booked' and b.starts_at > now() returning b.id loop null; end loop;
  end if;

  for r in select d.user_id from public.delivery_partners d where d.city_id = c.id and d.approval_status::text = 'approved' and d.is_active and d.user_id is not null loop
    if p_on then
      perform public.create_user_notification(r.user_id, 'delivery_partner', 'Sndmart delivery is on again', 'Go online to get orders in ' || c.name || '.', jsonb_build_object('type', 'city_delivery', 'on', true));
    else
      perform public.create_user_notification(r.user_id, 'delivery_partner', 'Sndmart delivery is off for now',
        'Shops in ' || c.name || ' deliver their own orders, so no new orders come to you. Finish the orders you already have. Slots that have not started are cancelled without a penalty.',
        jsonb_build_object('type', 'city_delivery', 'on', false));
    end if;
  end loop;
  return public.admin_get_city_delivery(p_city_id);
end $$;

-- ---------------------------------------------------------------- who delivers an order, and what the shop and the riders see
CREATE OR REPLACE FUNCTION public.trg_order_delivery_by()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not public.city_delivery_on(new.city_id) then  -- the City Admin switched Sndmart delivery off
    if new.vendor_id is null then
      raise exception 'Sndmart is not delivering in your city now, so Sndmart''s own groceries cannot be ordered. Please order from a shop.' using errcode = 'P0001';
    end if;
    new.delivery_by := 'vendor';
    return new;
  end if;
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
CREATE OR REPLACE FUNCTION public.vendor_get_delivery_mode()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare vid uuid := public.current_vendor_id(); v public.vendors;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  select * into v from public.vendors where id = vid;
  return jsonb_build_object(
    'mode', v.delivery_mode, 'changed_at', v.delivery_mode_changed_at,
    'allowed', v.own_delivery_allowed,
    'city_delivery', public.city_delivery_on(v.city_id),  -- false: no Sndmart delivery in this city, every shop delivers itself                                                     -- approval
    'open_own_deliveries', (select count(*) from public.orders o where o.vendor_id = vid and o.delivery_by = 'vendor'
                              and o.status in ('confirmed', 'preparing', 'ready', 'out_for_delivery')),
    'open_rider_deliveries', (select count(*) from public.orders o where o.vendor_id = vid and o.delivery_by = 'sndmart'
                                and o.status in ('confirmed', 'preparing', 'ready', 'out_for_delivery')));
end $function$;
CREATE OR REPLACE FUNCTION public.vendor_set_delivery_mode(p_mode text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare vid uuid := public.current_vendor_id(); v public.vendors;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  if p_mode not in ('sndmart', 'own') then raise exception 'Delivery: choose sndmart or own.'; end if;
  select * into v from public.vendors where id = vid for update;
  if v.approval_status <> 'approved' or not v.is_active then raise exception 'You can change this after your account is approved.'; end if;
  if p_mode = 'sndmart' and not public.city_delivery_on(v.city_id) then
    raise exception 'Sndmart delivery is off in your city now. Every shop delivers its own orders.';
  end if;
  if p_mode = 'own' and not v.own_delivery_allowed then                                    -- approval
    raise exception 'Own delivery is off now. Ask the City Admin to turn it on.';
  end if;
  if v.delivery_mode is distinct from p_mode then
    update public.vendors set delivery_mode = p_mode, delivery_mode_changed_at = now() where id = vid;
  end if;
  return public.vendor_get_delivery_mode();
end $function$;
CREATE OR REPLACE FUNCTION public.push_tick()
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare lt timestamp := (now() at time zone 'Asia/Kolkata'); p record; d record; q record; today text := to_char(lt, 'YYYY-MM-DD'); txt text; slabs text;
begin
  for p in
    select pk.* from public.incentive_peaks pk join public.city_incentive_settings s on s.city_id = pk.city_id and s.enabled and public.city_delivery_on(s.city_id)
     where pk.is_active and extract(dow from lt)::int = any (pk.days)
       and lt::time >= pk.start_time and lt::time < pk.start_time + interval '5 minutes'
  loop
    for d in select du.user_id, du.id from public.delivery_partners du where du.city_id = p.city_id and du.is_active and du.is_online and du.approval_status::text = 'approved' and du.user_id is not null loop
      if not exists (select 1 from public.push_dedupe where kind = 'peak' and key = p.id || ':' || today || ':' || d.id) then
        insert into public.push_dedupe(kind, key) values ('peak', p.id || ':' || today || ':' || d.id);
        perform public.create_user_notification(d.user_id, 'delivery_partner', p.name || ' started: +₹' || trim_scale(p.extra_amount) || ' per order',
          'Extra on every delivery till ' || to_char(p.end_time, 'HH24:MI') || '. Go online and earn more.', jsonb_build_object('type', 'incentive_peak_start'));
      end if;
    end loop;
  end loop;

  if lt::time >= '07:00' and lt::time < '07:05' then
    for p in select s.city_id from public.city_incentive_settings s where s.enabled and public.city_delivery_on(s.city_id) and exists (select 1 from public.incentive_slabs sl where sl.city_id = s.city_id) loop
      select string_agg(sl.min_deliveries || ' orders = ₹' || trim_scale(sl.bonus), ', ' order by sl.min_deliveries) into slabs from public.incentive_slabs sl where sl.city_id = p.city_id;
      for d in select du.user_id, du.id from public.delivery_partners du where du.city_id = p.city_id and du.is_active and du.approval_status::text = 'approved' and du.user_id is not null loop
        if not exists (select 1 from public.push_dedupe where kind = 'day' and key = today || ':' || d.id) then
          insert into public.push_dedupe(kind, key) values ('day', today || ':' || d.id);
          perform public.create_user_notification(d.user_id, 'delivery_partner', 'Today''s incentive targets are live', slabs || '. Complete orders today to earn.', jsonb_build_object('type', 'incentive_day'));
        end if;
      end loop;
    end loop;
  end if;

  for q in select sq.id, sq.customer_id, sq.product_id from public.store_quotes sq
            where sq.status in ('quoted','accepted') and sq.valid_until between now() and now() + interval '2 hours' loop
    if not exists (select 1 from public.push_dedupe where kind = 'quote_exp' and key = q.id::text) then
      insert into public.push_dedupe(kind, key) values ('quote_exp', q.id::text);
      perform public.create_user_notification(q.customer_id, 'customer', 'Your price quote expires soon',
        'Order ' || coalesce((select name from public.products where id = q.product_id), 'your item') || ' within 2 hours at the quoted price.',
        jsonb_build_object('type', 'store_quote', 'event', 'expiring', 'quote_id', q.id));
    end if;
  end loop;

  delete from public.push_dedupe where created_at < now() - interval '3 days';
end $function$;
CREATE OR REPLACE FUNCTION public.push_tick_weekly()
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare lt timestamp := (now() at time zone 'Asia/Kolkata'); c record; d record; txt text; wkd text := to_char(date_trunc('week', (now() at time zone 'Asia/Kolkata')), 'YYYY-MM-DD');
        wk_start timestamptz := (date_trunc('week', (now() at time zone 'Asia/Kolkata')) at time zone 'Asia/Kolkata'); cnt int; nxt record;
begin
  if extract(dow from lt)::int = 1 and lt::time >= '07:00' and lt::time < '07:05' then
    for c in select s.city_id from public.city_weekly_incentive_settings s where s.enabled and public.city_delivery_on(s.city_id) and exists (select 1 from public.weekly_incentive_slabs sl where sl.city_id = s.city_id) loop
      select string_agg(sl.min_deliveries || ' orders = ₹' || trim_scale(sl.bonus), ', ' order by sl.min_deliveries) into txt from public.weekly_incentive_slabs sl where sl.city_id = c.city_id;
      for d in select du.user_id, du.id from public.delivery_partners du where du.city_id = c.city_id and du.is_active and du.approval_status::text = 'approved' and du.user_id is not null loop
        if not exists (select 1 from public.push_dedupe where kind = 'wk_start' and key = wkd || ':' || d.id) then
          insert into public.push_dedupe(kind, key) values ('wk_start', wkd || ':' || d.id);
          perform public.create_user_notification(d.user_id, 'delivery_partner', 'This week''s bonus targets are live', txt || '. Complete orders this week (Mon to Sun) to earn.', jsonb_build_object('type', 'incentive_weekly_start'));
        end if;
      end loop;
    end loop;
  end if;
  if extract(dow from lt)::int = 0 and lt::time >= '18:00' and lt::time < '18:05' then
    for c in select s.city_id from public.city_weekly_incentive_settings s where s.enabled and public.city_delivery_on(s.city_id) loop
      for d in select du.user_id, du.id from public.delivery_partners du where du.city_id = c.city_id and du.is_active and du.approval_status::text = 'approved' and du.user_id is not null loop
        select count(*) into cnt from public.delivery_partner_earnings e where e.delivery_partner_id = d.id and e.created_at >= wk_start and e.order_id is not null and coalesce(e.source, 'delivery') = 'delivery';
        select sl.min_deliveries, sl.bonus into nxt from public.weekly_incentive_slabs sl where sl.city_id = c.city_id and sl.min_deliveries > cnt order by sl.min_deliveries limit 1;
        if nxt.min_deliveries is not null and nxt.min_deliveries - cnt <= 10 and not exists (select 1 from public.push_dedupe where kind = 'wk_end' and key = wkd || ':' || d.id) then
          insert into public.push_dedupe(kind, key) values ('wk_end', wkd || ':' || d.id);
          perform public.create_user_notification(d.user_id, 'delivery_partner', 'Last day of the week: ' || (nxt.min_deliveries - cnt) || ' more orders',
            'Complete ' || (nxt.min_deliveries - cnt) || ' more orders today to reach the weekly target (total ₹' || trim_scale(nxt.bonus) || ').', jsonb_build_object('type', 'incentive_weekly_end'));
        end if;
      end loop;
    end loop;
  end if;
end $function$;

-- ---------------------------------------------------------------- the City Admin makes a website for a shop
create or replace function public.admin_shops_without_website(p_city_id uuid) returns jsonb
language plpgsql stable security definer set search_path to '' as $$
begin
  if p_city_id is null or not (public.is_super_admin() or public.is_city_admin_for(p_city_id)) then raise exception 'Not allowed'; end if;
  return coalesce((select jsonb_agg(to_jsonb(x) order by x.can_make desc, x.items desc, x.name) from (
    select v.id, v.name, v.owner_name, v.phone, v.vendor_type::text as vendor_type, v.logo_url is not null as has_logo, v.banner_url is not null as has_banner,
           (select c.name from public.store_categories c where c.id = public.website_category_id(v)) as category,
           public.website_vendor_kind(v) is not null as can_make, public.website_slug_suggestion(v.id) as slug,
           (select count(*) from public.products p where p.vendor_id = v.id and p.is_active) as items
      from public.vendors v
     where v.city_id = p_city_id and v.approval_status::text = 'approved' and v.is_active
       and not exists (select 1 from public.vendor_storefronts s where s.vendor_id = v.id)) x), '[]'::jsonb);
end $$;

create or replace function public.admin_check_website_name(p_vendor_id uuid, p_slug text) returns jsonb
language plpgsql stable security definer set search_path to '' as $$
declare v public.vendors; s text := lower(btrim(coalesce(p_slug, ''))); problem text;
begin
  select * into v from public.vendors where id = p_vendor_id;
  if v.id is null or not (public.is_super_admin() or public.is_city_admin_for(v.city_id)) then raise exception 'Not allowed'; end if;
  problem := public.website_slug_problem(s, v.id);
  return jsonb_build_object('slug', s, 'available', problem is null, 'reason', problem, 'url', case when problem is null then 'https://' || s || '.' || public.website_base_domain() end);
end $$;

-- p_free_above null = every order pays p_fee; p_fee 0 = free delivery. The same limits as in the vendor app.
create or replace function public.admin_make_website(p_vendor_id uuid, p_slug text, p_fee numeric default 30, p_free_above numeric default 300, p_live boolean default true) returns jsonb
language plpgsql security definer set search_path to '' as $$
declare v public.vendors; st public.vendor_storefronts; s text := lower(btrim(coalesce(p_slug, ''))); problem text; fee numeric := coalesce(p_fee, 0); link text;
begin
  select * into v from public.vendors where id = p_vendor_id for update;
  if v.id is null or not (public.is_super_admin() or public.is_city_admin_for(v.city_id)) then raise exception 'Not allowed'; end if;
  if v.approval_status::text <> 'approved' or not v.is_active then raise exception 'Approve the shop first.'; end if;
  if public.website_vendor_kind(v) is null then raise exception 'There is no website for this category yet.'; end if;
  if exists (select 1 from public.vendor_storefronts x where x.vendor_id = v.id) then raise exception 'This shop already has a website.'; end if;
  problem := public.website_slug_problem(s, v.id);
  if problem is not null then raise exception '%', problem; end if;
  if fee < 0 or fee > 200 or fee <> trunc(fee) then raise exception 'The delivery fee can be Rs 0 to Rs 200.'; end if;
  if p_free_above is not null and (p_free_above < 1 or p_free_above > 99999) then raise exception 'Enter an amount for "Free above".'; end if;
  begin
    insert into public.vendor_storefronts (vendor_id, slug, status, plan, customer_delivery_fee_mode, customer_delivery_fee, free_delivery_above)
    values (v.id, s, case when coalesce(p_live, true) then 'live' else 'draft' end, 'commission_5',
            case when fee = 0 then 'free' when p_free_above is null then 'fixed' else 'free_above' end, fee, case when fee > 0 then p_free_above end) returning * into st;
  exception when unique_violation then raise exception 'This name is already taken.'; end;
  link := 'https://' || st.slug || '.' || public.website_base_domain();
  if v.user_id is not null then
    perform public.create_user_notification(v.user_id, 'vendor', 'Your website is ready',
      case when st.status = 'live' then 'Sndmart made your website: ' || link || '. ' else 'Sndmart prepared your website. Look at it and switch it on. ' end || 'Change the design, photos and offers in "My Website".',
      jsonb_build_object('type', 'website_made', 'storefront_id', st.id));
  end if;
  return jsonb_build_object('id', st.id, 'vendor_id', v.id, 'vendor_name', v.name, 'owner_name', v.owner_name, 'phone', v.phone, 'slug', st.slug, 'url', link, 'status', st.status);
end $$;

-- ---------------------------------------------------------------- who may call what
do $$ declare f text; begin
  foreach f in array array['city_delivery_on(uuid)', 'vendor_follow_city_delivery()', 'guard_slot_city_delivery()', 'admin_get_city_delivery(uuid)', 'admin_set_city_delivery(uuid,boolean)',
    'admin_shops_without_website(uuid)', 'admin_check_website_name(uuid,text)', 'admin_make_website(uuid,text,numeric,numeric,boolean)'] loop
    execute 'revoke all on function public.' || f || ' from public, anon, authenticated';
  end loop;
  foreach f in array array['admin_get_city_delivery(uuid)', 'admin_set_city_delivery(uuid,boolean)', 'admin_shops_without_website(uuid)', 'admin_check_website_name(uuid,text)',
    'admin_make_website(uuid,text,numeric,numeric,boolean)'] loop
    execute 'grant execute on function public.' || f || ' to authenticated, service_role';
  end loop;
end $$;
notify pgrst, 'reload schema';
commit;
