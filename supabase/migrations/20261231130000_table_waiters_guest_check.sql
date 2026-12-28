-- Table ordering, part 2: no wasted food from fake orders, and a waiter mode in the vendor app.
-- 1. Location: before every order to pay later the website asks the phone where it is. Inside the hotel's radius (metres) it goes on; outside, or when the
--    guest does not allow it, only UPI or the table code works; when the phone finds no position, the staff check the guest. Stored: the distance, never the position.
-- 2. Manual approval: the first order of a guest waits (orders.table_check = 'waiting') until a waiter taps "Guest is here" or the guest types the 4-digit
--    table code. The table session ends with the bill, by time, or when the phone leaves the hotel.
-- 3. Risk signals: a position that jumps or looks typed, a program or a computer instead of a phone, VPN or a foreign network, several numbers on one phone,
--    several tables, fake orders at the same QR. One signal = the staff check; two = UPI or the table code only.
-- 4. "Nobody here" cancels the order and stops paying later for that number and that phone.
-- 5. Staff role "waiter": tables, calls, guest checks, food that is ready. Alerts go to the waiters on duty, else to the other staff, else to the owner.
begin;

-- ---------------------------------------------------------------- tables
alter table public.website_tables
  add column if not exists salt text not null default replace(gen_random_uuid()::text, '-', ''),
  -- goes up when the bill is closed: the next guests are new guests, and the table code is a new one
  add column if not exists visit integer not null default 1,
  -- the waiter of this table; null = every waiter
  add column if not exists waiter_id uuid references public.vendor_staff(id) on delete set null,
  -- one QR code can be switched off
  add column if not exists is_on boolean not null default true;

alter table public.website_table_settings
  add column if not exists guest_check boolean not null default true,
  add column if not exists location_check boolean not null default true,
  -- orders of checked guests and paid orders go to the kitchen without a tap
  add column if not exists auto_accept boolean not null default true,
  -- cash to the waiter at the table (COD): waiters may take the money and close the bill
  add column if not exists waiter_bill boolean not null default false,
  -- pay by UPI at the tables (the website's own UPI switch must be on too)
  add column if not exists upi_pay boolean not null default true,
  add column if not exists radius_m integer not null default 200 check (radius_m between 30 and 5000),
  add column if not exists session_minutes integer not null default 180 check (session_minutes between 30 and 720),
  -- where the tables are, saved by the owner standing there; null = the shop's place on the map
  add column if not exists lat double precision,
  add column if not exists lng double precision,
  add column if not exists place_at timestamptz;

alter table public.website_table_calls drop constraint if exists website_table_calls_kind_check;
alter table public.website_table_calls add constraint website_table_calls_kind_check check (kind in ('waiter', 'bill', 'water', 'clean'));
alter table public.website_table_calls
  add column if not exists called_at timestamptz not null default now(),
  add column if not exists times integer not null default 1;

-- who is a real guest of the table's present visit, and what their phone said
create table if not exists public.website_table_guests (
  table_id uuid not null references public.website_tables(id) on delete cascade,
  customer_id uuid not null,
  visit integer not null,
  ok boolean not null default false,
  how text check (how in ('code', 'staff')),
  ok_at timestamptz,
  loc text check (loc in ('near', 'far', 'denied', 'unknown')),
  -- at least this many metres from the hotel (the phone's own error is taken off)
  away_m integer,
  located_at timestamptz,
  risk text[] not null default '{}',
  -- a random number that the website keeps on the phone (hashed)
  device text,
  pay_at text check (pay_at in ('waiter', 'counter')),
  -- the guests sit at another table now
  moved_to uuid references public.website_tables(id) on delete set null,
  seen_at timestamptz not null default now(),
  primary key (table_id, customer_id)
);
create index if not exists website_table_guests_customer on public.website_table_guests(customer_id);
create index if not exists website_table_guests_device on public.website_table_guests(device) where device is not null;

-- numbers that ordered while nobody sat at the table: they pay by UPI, or show the table code
create table if not exists public.website_table_blocks (
  id uuid primary key default gen_random_uuid(),
  storefront_id uuid not null references public.vendor_storefronts(id) on delete cascade,
  customer_id uuid not null,
  device text,
  order_id uuid references public.orders(id) on delete set null,
  by_name text,
  created_at timestamptz not null default now(),
  unique (storefront_id, customer_id)
);
create index if not exists website_table_blocks_customer on public.website_table_blocks(customer_id);
create index if not exists website_table_blocks_device on public.website_table_blocks(device) where device is not null;

-- what happened at the tables: orders that were stopped, and who checked, cancelled or closed what
create table if not exists public.website_table_log (
  id bigint generated always as identity primary key,
  storefront_id uuid not null references public.vendor_storefronts(id) on delete cascade,
  table_name text,
  customer_id uuid,
  what text not null,
  who text,
  detail text not null,
  created_at timestamptz not null default now()
);
create index if not exists website_table_log_site on public.website_table_log(storefront_id, created_at desc);

alter table public.website_table_guests enable row level security;
alter table public.website_table_blocks enable row level security;
alter table public.website_table_log enable row level security;
revoke all on public.website_table_guests, public.website_table_blocks, public.website_table_log from public, anon, authenticated;
grant all on public.website_table_guests, public.website_table_blocks, public.website_table_log to service_role;

alter table public.orders
  -- 'waiting' = nobody in the hotel saw this guest yet; 'ok', 'paid', 'off' = goes on; 'fake' = nobody was at the table
  add column if not exists table_check text,
  add column if not exists table_served_at timestamptz;

alter table public.vendor_staff drop constraint if exists vendor_staff_role_check;
alter table public.vendor_staff add constraint vendor_staff_role_check check (role in ('orders', 'stock', 'manager', 'waiter'));
-- "on duty" since; it ends by itself after 14 hours
alter table public.vendor_staff add column if not exists duty_at timestamptz;

-- the open orders of a table are read every few seconds; finished orders stay out of this index
create index if not exists orders_table_now on public.orders(table_id) where table_id is not null and status in ('pending', 'confirmed', 'preparing', 'ready');

-- ---------------------------------------------------------------- small helpers
create or replace function public.website_table_note(p_storefront_id uuid, p_table text, p_customer uuid, p_what text, p_who text, p_detail text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  insert into public.website_table_log(storefront_id, table_name, customer_id, what, who, detail) values (p_storefront_id, p_table, p_customer, p_what, p_who, p_detail);
  if random() < 0.02 then delete from public.website_table_log where created_at < now() - interval '90 days'; end if;
end $$;

-- orders that are still on the table: not finished, and a UPI order only once it is paid
create or replace function public.website_table_open_orders(p_table_id uuid)
returns setof public.orders language sql stable security definer set search_path = '' as $$
  select * from public.orders o where o.table_id = p_table_id and o.status in ('pending', 'confirmed', 'preparing', 'ready')
     and (o.payment_method::text <> 'upi' or o.payment_status::text = 'paid')
$$;

-- the table of a QR code; for a guest whom the staff moved to another table it is the new table
create or replace function public.website_table_find(st public.vendor_storefronts, p_code text)
returns public.website_tables language sql stable security definer set search_path = '' as $$
  select x from public.website_tables t
    left join public.website_table_guests g on g.table_id = t.id and g.customer_id = auth.uid() and g.moved_to is not null and g.visit = t.visit - 1 and g.ok_at > now() - interval '6 hours'
    join public.website_tables x on x.id = coalesce(g.moved_to, t.id)
   where t.storefront_id = st.id and t.code = lower(btrim(coalesce(p_code, '')))
$$;

-- the 4 digits the staff tell the guests: new after every bill and every morning at 5
create or replace function public.website_table_pin(t public.website_tables)
returns text language sql stable set search_path = '' as $$
  select lpad((('x' || left(md5(t.salt || ':' || t.visit || ':' || ((now() at time zone 'Asia/Kolkata') - interval '5 hours')::date), 8))::bit(32)::bigint % 10000)::text, 4, '0')
$$;

-- the hotel's settings, with the defaults when nothing is saved
create or replace function public.website_table_rules(p_storefront_id uuid)
returns public.website_table_settings language plpgsql stable security definer set search_path = '' as $$
declare s public.website_table_settings;
begin
  select * into s from public.website_table_settings x where x.storefront_id = p_storefront_id;
  if s.storefront_id is null then
    s.storefront_id := p_storefront_id; s.enabled := false; s.counter_pay := true; s.guest_check := true; s.location_check := true; s.auto_accept := true; s.waiter_bill := false; s.upi_pay := true;
    s.radius_m := 200; s.session_minutes := 180;
  end if;
  return s;
end $$;

-- the session of a guest at a table: opened by the staff or the table code; closed by the bill (visit), by time, or by leaving
create or replace function public.website_table_session(t public.website_tables, p_customer uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.website_table_guests g where g.table_id = t.id and g.customer_id = p_customer and g.visit = t.visit and g.ok
                    and g.ok_at > now() - make_interval(mins => (public.website_table_rules(t.storefront_id)).session_minutes))
$$;

-- the middle and the radius of the hotel. The place on the map is often some houses off: until the owner saved the real place, 500 m are allowed.
create or replace function public.website_table_place(st public.vendor_storefronts, out lat double precision, out lng double precision, out radius integer)
language sql stable security definer set search_path = '' as $$
  select coalesce(s.lat, v.latitude::double precision), coalesce(s.lng, v.longitude::double precision), case when s.lat is null then greatest(s.radius_m, 500) else s.radius_m end
    from public.website_table_rules(st.id) s, public.vendors v where v.id = st.vendor_id
$$;

-- false when guests whom the staff saw in the hotel measured outside: then the saved place is wrong, and nobody may be stopped for it
create or replace function public.website_table_map_ok(st public.vendor_storefronts)
returns boolean language sql stable security definer set search_path = '' as $$
  select not (count(*) filter (where x.loc = 'far') >= 2 and count(*) filter (where x.loc = 'far') * 2 >= count(*))
    from (select g.loc from public.website_table_guests g join public.website_tables t on t.id = g.table_id
           where t.storefront_id = st.id and g.ok and g.loc in ('near', 'far') and g.located_at > coalesce((public.website_table_rules(st.id)).place_at, '-infinity') order by g.ok_at desc limit 10) x
$$;

-- does the website ask for the location at the tables?
create or replace function public.website_table_locates(st public.vendor_storefronts)
returns boolean language sql stable security definer set search_path = '' as $$
  select coalesce((public.website_table_rules(st.id)).location_check and (select p.lat is not null and p.lng is not null from public.website_table_place(st) p) and public.website_table_map_ok(st), false)
$$;

create or replace function public.website_table_blocked(p_storefront_id uuid, p_customer uuid, p_device text)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.website_table_blocks b where b.storefront_id = p_storefront_id and (b.customer_id = p_customer or b.device = p_device))
      -- two hotels said so: not trusted anywhere
      or (select count(distinct b.storefront_id) from public.website_table_blocks b where b.customer_id = p_customer or b.device = p_device) >= 2
$$;

create or replace function public.website_table_away(p_m integer)
returns text language sql immutable set search_path = '' as $$
  select case when p_m >= 1000 then trim_scale(round(p_m / 1000.0, 1)) || ' km' else p_m || ' m' end
$$;

create or replace function public.website_table_risk_text(p text)
returns text language sql immutable set search_path = '' as $$
  select case p when 'jump' then 'The phone moved too fast between two positions' when 'typed' then 'The position looks typed, not measured' when 'robot' then 'A program orders, not a person'
    when 'computer' then 'A computer, not a phone' when 'abroad' then 'VPN or a foreign network' when 'numbers' then 'Several phone numbers on this phone' when 'tables' then 'Orders at several tables'
    when 'repeat' then 'Fake orders at this table today' when 'cancels' then 'Many cancelled orders before' else p end
$$;

-- may this guest order now and pay later? 'go' = to the kitchen, 'staff' = the staff look first, 'refuse' = only UPI or the table code
create or replace function public.website_table_gate(st public.vendor_storefronts, t public.website_tables, p_customer uuid, out state text, out why text)
language plpgsql stable security definer set search_path = '' as $$
declare s public.website_table_settings := public.website_table_rules(st.id); g public.website_table_guests; v_locates boolean := public.website_table_locates(st); v_fresh boolean; n integer;
begin
  select * into g from public.website_table_guests x where x.table_id = t.id and x.customer_id = p_customer and x.visit = t.visit;
  v_fresh := coalesce(g.loc is not null and g.located_at > now() - interval '10 minutes', false);
  state := 'go';
  if public.website_table_session(t, p_customer) and (v_fresh or not v_locates) then return; end if;
  if public.website_table_blocked(st.id, p_customer, g.device) then state := 'refuse'; why := 'blocked'; return; end if;
  n := coalesce(cardinality(g.risk), 0);
  if v_locates and v_fresh and g.loc = 'far' then state := 'refuse'; why := 'far'; return; end if;
  if v_locates and v_fresh and g.loc = 'denied' then state := 'refuse'; why := 'denied'; return; end if;
  if n >= 2 and (s.location_check or s.guest_check) then state := 'refuse'; why := 'risk'; return; end if;
  if s.location_check and not (v_locates and v_fresh and g.loc = 'near') then state := 'staff'; why := 'unknown'; return; end if;
  if n >= 1 and (s.location_check or s.guest_check) then state := 'staff'; why := 'risk'; return; end if;
  if s.guest_check then state := 'staff'; why := 'first'; end if;
end $$;

-- the same in words for the guest, for an order that is paid later; null = the order can be placed
create or replace function public.website_table_guest_problem(st public.vendor_storefronts, t public.website_tables, p_customer uuid, p_payment text)
returns text language plpgsql stable security definer set search_path = '' as $$
declare a record; g public.website_table_guests; v_upi text;
begin
  if p_payment is distinct from 'cash' or t.id is null then return null; end if;
  select * into a from public.website_table_gate(st, t, p_customer);
  if a.state = 'go' then return null; end if;
  v_upi := case when st.accept_upi and (public.website_table_rules(st.id)).upi_pay then ', or pay by UPI' else '' end;
  if a.state = 'refuse' then
    if a.why = 'far' then
      select * into g from public.website_table_guests x where x.table_id = t.id and x.customer_id = p_customer;
      return format('Your phone is about %s away from here. If you sit at the table, ask the staff for the table code%s.', public.website_table_away(g.away_m), v_upi);
    end if;
    return case when a.why = 'denied' then 'Allow the location to pay later. Or ask the staff for the table code' else 'Please ask the staff for the table code' end || v_upi || '.';
  end if;
  if (select count(*) from public.orders o where o.customer_id = p_customer and o.storefront_id = st.id and o.table_check = 'waiting' and o.status::text = 'pending') >= 2
     or (select count(*) from public.website_table_open_orders(t.id) o where o.table_check = 'waiting') >= 4 then
    return 'The staff come to your table first. Then you can order more.';
  end if;
  return null;
end $$;

-- why this table order cannot be taken, or null (payment, time and notice are null while the customer is still choosing)
create or replace function public.website_table_problem(st public.vendor_storefronts, t public.website_tables, p_payment text, p_lead_hours integer, p_for timestamptz)
returns text language sql stable security definer set search_path = '' as $$
  select case
    when t.id is null or not t.is_on or not public.website_tables_on(st) then 'Ordering from this table is off now. Please order at the counter.'
    when p_payment = 'upi' and not (st.accept_upi and s.upi_pay) then 'Please pay at the counter.'
    when p_payment = 'cash' and not (s.counter_pay or s.waiter_bill) then 'Please pay by UPI to order from this table.'
    when p_for is not null then 'An order from the table is for now. A time cannot be chosen.'
    when coalesce(p_lead_hours, 0) > 0 then 'An item in your cart is made to order and cannot be ordered at the table.' end
  from public.website_table_rules(st.id) s
$$;

-- ---------------------------------------------------------------- alerts
-- is this staff member at work, with a phone that can ring?
create or replace function public.website_staff_reachable(s public.vendor_staff)
returns boolean language sql stable security definer set search_path = '' as $$
  select s.status = 'active' and s.user_id is not null and s.duty_at > now() - interval '14 hours'
     and exists (select 1 from public.device_tokens d where d.user_id = s.user_id::text and d.user_type = 'vendor_staff' and d.active)
$$;

-- p_to 'all': everybody (a guest calls again). 'kitchen': the owner and the order staff. 'owner': only the owner.
-- 'service': the table's waiter, else all waiters, else the order staff, else the owner: the first of these that is there.
-- p_owner_title: other words for the owner (the app rings loudly for "New Order - Please Prepare")
create or replace function public.website_table_alert(st public.vendor_storefronts, t public.website_tables, p_to text, p_title text, p_body text, p_data jsonb, p_owner_title text default null)
returns void language plpgsql security definer set search_path = '' as $$
declare v_users uuid[]; v_owner uuid; u uuid;
begin
  select v.user_id into v_owner from public.vendors v where v.id = st.vendor_id;
  select array_agg(s.user_id) into v_users from public.vendor_staff s where s.vendor_id = st.vendor_id and public.website_staff_reachable(s)
     and case p_to when 'all' then s.role in ('waiter', 'orders', 'manager') when 'kitchen' then s.role in ('orders', 'manager') when 'owner' then false else s.role = 'waiter' and s.id = t.waiter_id end;
  if p_to = 'service' and v_users is null then
    select array_agg(s.user_id) into v_users from public.vendor_staff s where s.vendor_id = st.vendor_id and s.role = 'waiter' and public.website_staff_reachable(s);
  end if;
  if p_to = 'service' and v_users is null then
    select array_agg(s.user_id) into v_users from public.vendor_staff s where s.vendor_id = st.vendor_id and s.role in ('orders', 'manager') and public.website_staff_reachable(s);
  end if;
  -- the person who did it needs no alert
  foreach u in array coalesce(v_users, '{}'::uuid[]) loop
    if u is distinct from auth.uid() then perform public.create_user_notification(u, 'vendor_staff', p_title, p_body, p_data); end if;
  end loop;
  if (v_users is null or p_to <> 'service') and v_owner is not null and v_owner is distinct from auth.uid() then
    perform public.create_user_notification(v_owner, 'vendor', coalesce(p_owner_title, p_title), p_body, p_data);
  end if;
end $$;

-- ---------------------------------------------------------------- the steps of a table order
-- server code changes the status (the callers have checked who asks)
create or replace function public.website_table_set_status(p_order_id uuid, p_status text, p_by text, p_note text)
returns void language plpgsql security definer set search_path = '' as $$
declare v_was text := current_setting('sndmart.internal_checkout', true); o public.orders;
begin
  select * into o from public.orders where id = p_order_id for update;
  if o.status::text = p_status then return; end if;
  perform set_config('sndmart.internal_checkout', 'true', true);
  update public.orders set status = p_status::public.order_status, updated_at = now(),
         confirmed_at = case when p_status = 'confirmed' then coalesce(confirmed_at, now()) else confirmed_at end,
         delivered_at = case when p_status = 'delivered' then coalesce(delivered_at, now()) else delivered_at end,
         cancelled_at = case when p_status in ('cancelled', 'rejected') then coalesce(cancelled_at, now()) else cancelled_at end
   where id = o.id;
  perform set_config('sndmart.internal_checkout', coalesce(v_was, 'false'), true);
  insert into public.order_status_history(order_id, status, changed_by, note) values (o.id, p_status::public.order_status, auth.uid(), p_note);
  perform public.log_order_event(o.id, 'table_status_changed', p_by, auth.uid(), jsonb_build_object('from', o.status::text, 'status', p_status, 'note', p_note));
end $$;

-- somebody saw the guest (or the guest knew the table code): the waiting orders go on
create or replace function public.website_table_guest_yes(t public.website_tables, p_customer uuid, p_how text, p_accept boolean)
returns void language plpgsql security definer set search_path = '' as $$
declare st public.vendor_storefronts; o public.orders; v_was text;
begin
  select * into st from public.vendor_storefronts where id = t.storefront_id;
  insert into public.website_table_guests as g (table_id, customer_id, visit, ok, how, ok_at) values (t.id, p_customer, t.visit, true, p_how, now())
  on conflict (table_id, customer_id) do update set ok = true, how = excluded.how, ok_at = now(), moved_to = null, visit = excluded.visit,
     loc = case when g.visit = excluded.visit then g.loc end, away_m = case when g.visit = excluded.visit then g.away_m end, risk = case when g.visit = excluded.visit then g.risk else '{}' end;
  delete from public.website_table_blocks b where b.storefront_id = st.id and (b.customer_id = p_customer
     or b.device = (select g.device from public.website_table_guests g where g.table_id = t.id and g.customer_id = p_customer));
  loop
    select * into o from public.orders x where x.table_id = t.id and x.customer_id = p_customer and x.table_check = 'waiting' and x.status::text = 'pending' order by x.created_at limit 1;
    exit when o.id is null;
    if p_accept or (public.website_table_rules(st.id)).auto_accept then
      perform public.website_table_set_status(o.id, 'confirmed', 'website', case p_how when 'code' then 'The guest has the table code' else 'The staff saw the guest' end);
    else
      v_was := current_setting('sndmart.internal_checkout', true);
      perform set_config('sndmart.internal_checkout', 'true', true);
      update public.orders set table_check = 'ok', updated_at = now() where id = o.id;
      perform set_config('sndmart.internal_checkout', coalesce(v_was, 'false'), true);
      perform public.website_table_alert(st, t, 'owner', format('New Order - Please Prepare (%s)', t.name), format('Order #%s, Rs %s. The guest is at the table: accept it now.', o.order_number, trim_scale(round(o.total_amount, 2))),
        jsonb_build_object('type', 'new_order', 'event', 'vendor_new_website_order', 'order_id', o.id, 'status', 'pending', 'city_id', o.city_id));
      perform public.notify_new_order_alerts(o.id);
    end if;
  end loop;
end $$;

-- a table order is real now: placed to pay at the counter, or paid by UPI. Works once per order.
create or replace function public.website_table_order_in(p_order_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare o public.orders; st public.vendor_storefronts; t public.website_tables; s public.website_table_settings; g public.website_table_guests; v_check text; v_was text; v_data jsonb; v_seen integer;
begin
  select * into o from public.orders where id = p_order_id for update;
  if o.id is null or o.table_name is null or o.status::text <> 'pending' or o.table_check is not null then return; end if;
  select * into st from public.vendor_storefronts where id = o.storefront_id;
  select * into t from public.website_tables where id = o.table_id;
  s := public.website_table_rules(st.id);
  v_check := case when o.payment_method::text = 'upi' then 'paid' when t.id is null or not (s.guest_check or s.location_check) then 'off'
                  when (select x.state from public.website_table_gate(st, t, o.customer_id) x) = 'go' then 'ok' else 'waiting' end;
  -- a session stays open while the guest orders
  update public.website_table_guests set ok_at = now() where v_check = 'ok' and table_id = t.id and customer_id = o.customer_id and visit = t.visit and ok;
  v_was := current_setting('sndmart.internal_checkout', true);
  perform set_config('sndmart.internal_checkout', 'true', true);
  update public.orders set table_check = v_check, updated_at = now() where id = o.id;
  perform set_config('sndmart.internal_checkout', coalesce(v_was, 'false'), true);
  v_data := jsonb_build_object('order_id', o.id, 'city_id', o.city_id, 'status', 'pending', 'event', 'vendor_new_website_order');
  if v_check = 'waiting' then
    select * into g from public.website_table_guests where table_id = t.id and customer_id = o.customer_id and visit = t.visit;
    select count(*) into v_seen from public.orders x where x.customer_id = o.customer_id and x.vendor_id = o.vendor_id and x.status::text = 'delivered';
    perform public.website_table_alert(st, t, 'service', format('%s: is the guest there?', t.name),
      format('First order of this guest, Rs %s.%s%s Look at the table, then tap "Guest is here" or "Nobody here".', trim_scale(round(o.total_amount, 2)),
             case when v_seen > 0 then format(' Regular guest: %s earlier orders.', v_seen) else '' end,
             case when cardinality(g.risk) > 0 then ' Look well: ' || public.website_table_risk_text(g.risk[1]) || '.' when g.loc = 'far' then format(' The phone is about %s away!', public.website_table_away(g.away_m))
                  when g.loc in ('unknown', 'denied') or (g.loc is null and s.location_check) then ' The location is not known.' else '' end),
      v_data || jsonb_build_object('type', 'table_check'), format('New Order - Please Prepare (%s): check the guest', t.name));
  elsif v_check in ('ok', 'paid') and s.auto_accept then
    perform public.website_table_set_status(o.id, 'confirmed', 'website', case v_check when 'paid' then 'Paid by UPI' else 'Guest of the table' end);
  else
    perform public.website_table_alert(st, t, 'owner', format('New Order - Please Prepare (%s)', o.table_name),
      format('Order #%s, Rs %s%s. Accept it now.', o.order_number, trim_scale(round(o.total_amount, 2)), case when v_check = 'paid' then ', paid by UPI' else '' end), v_data || jsonb_build_object('type', 'new_order'));
  end if;
end $$;

-- the hotel accepts a waiting order in the old way (or a paid one before the alert came): that is a "yes" too
create or replace function public.trg_website_table_check()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.status::text = 'confirmed' and old.status::text = 'pending' and new.table_check = 'waiting' then new.table_check := 'ok'; end if;
  return new;
end $$;

create or replace function public.trg_website_table_step()
returns trigger language plpgsql security definer set search_path = '' as $$
declare st public.vendor_storefronts; t public.website_tables;
begin
  if new.status is not distinct from old.status or new.status::text not in ('confirmed', 'ready') then return new; end if;
  select * into st from public.vendor_storefronts where id = new.storefront_id;
  select * into t from public.website_tables where id = new.table_id;
  if new.status::text = 'confirmed' then
    if old.table_check = 'waiting' then
      if t.id is not null and new.customer_id is not null and not public.website_table_session(t, new.customer_id) then perform public.website_table_guest_yes(t, new.customer_id, 'staff', false); end if;
      perform public.notify_new_order_alerts(new.id);
    end if;
    perform public.website_table_alert(st, t, 'kitchen', format('New Order - Please Prepare (%s)', new.table_name),
      format('Order #%s, Rs %s%s. It is accepted: start preparing it.', new.order_number, trim_scale(round(new.total_amount, 2)), case when new.payment_method::text = 'upi' then ', paid by UPI' else '' end),
      jsonb_build_object('type', 'new_order', 'event', 'vendor_new_website_order', 'order_id', new.id, 'status', 'confirmed', 'city_id', new.city_id));
  elsif new.table_served_at is null then
    perform public.website_table_alert(st, t, 'service', format('Food is ready for %s', new.table_name), format('Order #%s is ready. Bring it to %s.', new.order_number, new.table_name),
      jsonb_build_object('type', 'table_ready', 'event', 'table_ready', 'order_id', new.id, 'city_id', new.city_id));
  end if;
  return new;
end $$;
drop trigger if exists trg_website_table_check on public.orders;
create trigger trg_website_table_check before update of status on public.orders for each row when (new.table_name is not null) execute function public.trg_website_table_check();
drop trigger if exists trg_website_table_step on public.orders;
create trigger trg_website_table_step after update of status on public.orders for each row when (new.table_name is not null) execute function public.trg_website_table_step();

-- ---------------------------------------------------------------- the guest
create or replace function public.get_storefront_table(p_storefront_id uuid, p_code text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare st public.vendor_storefronts; t public.website_tables; v_problem text; s public.website_table_settings; a record;
begin
  select * into st from public.vendor_storefronts where id = p_storefront_id and status = 'live';
  t := public.website_table_find(st, p_code);
  if t.id is null then return null; end if;
  v_problem := public.website_table_problem(st, t, null, 0, null);
  s := public.website_table_rules(st.id);
  select * into a from public.website_table_gate(st, t, auth.uid());
  return jsonb_build_object('name', t.name, 'on', v_problem is null, 'problem', v_problem, 'upi', st.accept_upi and s.upi_pay,
    -- counter: an order can be paid later; waiter / desk: to whom
    'counter', s.counter_pay or s.waiter_bill, 'desk', s.counter_pay, 'waiter', s.waiter_bill,
    -- another code than the one asked for: the staff moved this guest to another table
    'code', case when t.code <> lower(btrim(p_code)) then t.code end,
    'calls', coalesce((select jsonb_agg(c.kind order by c.kind) from public.website_table_calls c where c.table_id = t.id and c.done_at is null), '[]'::jsonb),
    -- called more than 2 minutes ago and nobody came: these can be called again
    'again', coalesce((select jsonb_agg(c.kind order by c.kind) from public.website_table_calls c where c.table_id = t.id and c.done_at is null and c.called_at < now() - interval '2 minutes'), '[]'::jsonb),
    'locate', public.website_table_locates(st), 'session', auth.uid() is not null and public.website_table_session(t, auth.uid()),
    -- what happens with an order that is paid later (the location is asked again when it is placed)
    'gate', a.state, 'why', a.why, 'gate_text', case when a.state = 'refuse' then public.website_table_guest_problem(st, t, auth.uid(), 'cash') end);
end $$;

create or replace function public.storefront_table_call(p_storefront_id uuid, p_code text, p_kind text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare st public.vendor_storefronts; t public.website_tables; c public.website_table_calls;
begin
  if p_kind is null or p_kind not in ('waiter', 'bill', 'water', 'clean') then raise exception 'Choose what you need.'; end if;
  select * into st from public.vendor_storefronts where id = p_storefront_id and status = 'live';
  t := public.website_table_find(st, p_code);
  if public.website_table_problem(st, t, null, 0, null) is not null then raise exception 'This table is off now. Please talk to the staff.'; end if;
  select * into c from public.website_table_calls x where x.table_id = t.id and x.kind = p_kind and x.done_at is null;
  if c.id is null or c.called_at < now() - interval '2 minutes' then
    if not public.check_rate_limit('table:' || t.id::text, 'table_call', 6, 600) then
      raise exception 'You called several times. Please wait a few minutes or talk to the staff.';
    end if;
    if c.id is null then
      insert into public.website_table_calls(table_id, kind) values (t.id, p_kind) on conflict do nothing returning * into c;
    else
      update public.website_table_calls set called_at = now(), times = times + 1 where id = c.id returning * into c;
    end if;
    if c.id is not null then
      -- nobody came the first time: now everybody hears it
      perform public.website_table_alert(st, t, case when c.times > 1 then 'all' else 'service' end,
        case p_kind when 'bill' then t.name || ': bill please' when 'water' then t.name || ': water please' when 'clean' then t.name || ': please clean the table' else t.name || ' is calling' end
          || case when c.times > 1 then ' (again)' else '' end,
        case p_kind when 'bill' then format('%s asks for the bill.', t.name) when 'water' then format('%s asks for water.', t.name) when 'clean' then format('%s asks to clean the table.', t.name)
                    else format('%s asks for the waiter.', t.name) end || case when c.times > 1 then ' Nobody came yet.' else '' end,
        jsonb_build_object('type', 'table_call', 'table_id', t.id, 'kind', p_kind, 'event', 'call:' || c.id || ':' || c.times));
    end if;
  end if;
  return public.get_storefront_table(p_storefront_id, p_code);
end $$;

-- What the phone says before the order, and the table code when the guest has it. A right code opens the session and releases the orders that wait.
-- p_seen: {lat, lng, accuracy} or {state: 'denied' | 'unknown'}; device (random number of the website), phone (a phone or tablet?), tz, bot, pay ('waiter' | 'counter').
-- All of this comes from the phone and can be faked, so it never opens a session on its own: it only decides whether the staff have to look.
create or replace function public.storefront_table_checkin(p_storefront_id uuid, p_code text, p_seen jsonb default '{}'::jsonb, p_pin text default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare st public.vendor_storefronts; t public.website_tables; g public.website_table_guests; b record; x jsonb := case when jsonb_typeof(p_seen) = 'object' then p_seen else '{}'::jsonb end;
        v_uid uuid := auth.uid(); v_pin text := regexp_replace(coalesce(p_pin, ''), '\D', '', 'g'); v_problem text; v_loc text; v_far numeric; v_m integer; v_risk text[] := '{}'; v_device text;
        v_lat double precision; v_lng double precision; v_acc double precision; v_ok boolean; v_speed numeric; h jsonb;
begin
  if v_uid is null then raise exception 'Authentication required'; end if;
  select * into st from public.vendor_storefronts where id = p_storefront_id and status = 'live';
  t := public.website_table_find(st, p_code);
  if public.website_table_problem(st, t, null, 0, null) is not null then raise exception 'This table is off now. Please talk to the staff.'; end if;
  select * into g from public.website_table_guests q where q.table_id = t.id and q.customer_id = v_uid;
  v_device := case when char_length(x->>'device') between 16 and 80 then md5(x->>'device') else g.device end;
  -- ---- where is the phone?
  if jsonb_typeof(x->'lat') = 'number' and jsonb_typeof(x->'lng') = 'number' then
    v_lat := (x->>'lat')::double precision; v_lng := (x->>'lng')::double precision; v_acc := case when jsonb_typeof(x->'accuracy') = 'number' then (x->>'accuracy')::double precision end;
    if v_lat not between -90 and 90 or v_lng not between -180 and 180 then raise exception 'Invalid position.'; end if;
    select * into b from public.website_table_place(st);
    if b.lat is not null then
      v_far := public.haversine_km(v_lat::numeric, v_lng::numeric, b.lat::numeric, b.lng::numeric) * 1000;
      v_m := least(greatest(v_far - greatest(coalesce(v_acc, 0), 0)::numeric, 0), 20000000)::integer;
      -- outside even with the phone's own error taken off; or too vague to say
      v_loc := case when v_m > b.radius then 'far' when coalesce(v_acc, 0) > 300 then 'unknown' else 'near' end;
      if v_loc = 'unknown' then v_m := null; end if;
      -- a real position has an error and many decimals, and is never exactly the hotel's own
      if coalesce(v_acc, 0) <= 0 or v_far < 0.5 or (v_lat::numeric = round(v_lat::numeric, 4) and v_lng::numeric = round(v_lng::numeric, 4)) then v_risk := v_risk || 'typed'::text; end if;
      -- from far away to here faster than any car (compared with the last check at any table)
      select abs(q.away_m - v_far) / 1000 / greatest(extract(epoch from now() - q.located_at) / 3600, 0.003) into v_speed from public.website_table_guests q join public.website_tables w on w.id = q.table_id
       where q.customer_id = v_uid and w.storefront_id = st.id and q.away_m is not null and q.located_at > greatest(now() - interval '6 hours', (public.website_table_rules(st.id)).place_at) order by q.located_at desc limit 1;
      if v_speed > 150 and v_loc = 'near' then v_risk := v_risk || 'jump'::text; end if;
    end if;
  elsif x->>'state' in ('denied', 'unknown') then v_loc := x->>'state'; end if;
  -- ---- what else is unusual?
  if (x->>'bot') = 'true' then v_risk := v_risk || 'robot'::text; end if;
  if (x->>'phone') = 'false' then v_risk := v_risk || 'computer'::text; end if;
  begin h := nullif(current_setting('request.headers', true), '')::jsonb; exception when others then h := null; end;
  if coalesce(nullif(upper(h->>'cf-ipcountry'), ''), 'IN') not in ('IN', 'XX') or (x->>'tz') not in ('Asia/Kolkata', 'Asia/Calcutta', 'UTC', '') then v_risk := v_risk || 'abroad'::text; end if;
  if v_device is not null and (select count(distinct q.customer_id) from public.website_table_guests q where q.device = v_device and q.customer_id <> v_uid and q.seen_at > now() - interval '7 days') >= 2 then v_risk := v_risk || 'numbers'::text; end if;
  if (select count(*) from public.website_table_guests q join public.website_tables w on w.id = q.table_id
       where q.customer_id = v_uid and w.storefront_id = st.id and q.table_id <> t.id and q.moved_to is null and not q.ok and q.seen_at > now() - interval '1 hour') >= 2 then v_risk := v_risk || 'tables'::text; end if;
  if (select count(*) from public.orders o where o.storefront_id = st.id and o.table_name = t.name and o.table_check = 'fake' and o.created_at > now() - interval '24 hours') >= 2 then v_risk := v_risk || 'repeat'::text; end if;
  if not public.customer_cod_allowed(v_uid) then v_risk := v_risk || 'cancels'::text; end if;
  -- an old jump or typed position is not forgotten when the next one looks right
  if g.visit = t.visit then v_risk := v_risk || array(select r from unnest(g.risk) r where r in ('jump', 'typed', 'robot') and not (r = any (v_risk))); end if;
  -- ---- the session: the same visit, and the phone did not leave the hotel since
  v_ok := coalesce(g.ok and g.visit = t.visit, false);
  if v_ok and v_loc in ('far', 'denied') and g.loc = 'near' then v_ok := false; end if;
  insert into public.website_table_guests as q (table_id, customer_id, visit, loc, away_m, located_at, risk, device, pay_at, seen_at)
  values (t.id, v_uid, t.visit, v_loc, v_m, case when v_loc is not null then now() end, v_risk, v_device, case when x->>'pay' in ('waiter', 'counter') then x->>'pay' end, now())
  on conflict (table_id, customer_id) do update set visit = excluded.visit, ok = v_ok, moved_to = null, risk = excluded.risk, device = excluded.device, seen_at = now(),
     loc = case when excluded.loc is not null then excluded.loc when q.visit = excluded.visit then q.loc end,
     away_m = case when excluded.loc is not null then excluded.away_m when q.visit = excluded.visit then q.away_m end,
     located_at = case when excluded.loc is not null then now() when q.visit = excluded.visit then q.located_at end,
     pay_at = coalesce(excluded.pay_at, case when q.visit = excluded.visit then q.pay_at end);
  -- ---- the table code
  if v_pin <> '' and not public.website_table_session(t, v_uid) then
    -- the answer is returned, not raised, so that the wrong tries stay counted
    if not public.check_rate_limit('table_pin:' || v_uid::text, 'table_pin', 5, 600) or not public.check_rate_limit('table_pin:' || t.id::text, 'table_pin', 30, 3600) then
      v_problem := 'Too many wrong codes. Please ask the staff to check your order.';
    elsif v_pin <> public.website_table_pin(t) then
      v_problem := 'This table code is not right. Please ask the staff again.';
    else
      perform public.website_table_guest_yes(t, v_uid, 'code', false);
    end if;
  end if;
  -- the hotel sees what was stopped (once in 30 minutes for the same reason)
  select * into b from public.website_table_gate(st, t, v_uid);
  if b.state = 'refuse' and not exists (select 1 from public.website_table_log l where l.storefront_id = st.id and l.customer_id = v_uid and l.what = 'stopped_' || b.why and l.created_at > now() - interval '30 minutes') then
    perform public.website_table_note(st.id, t.name, v_uid, 'stopped_' || b.why, null, case b.why when 'far' then format('Stopped: the phone was about %s away', public.website_table_away(v_m))
      when 'denied' then 'Stopped: the location was not allowed' when 'blocked' then 'Stopped: a blocked number tried again'
      else 'Stopped: ' || (select string_agg(public.website_table_risk_text(r), ', ') from unnest(v_risk) r) end);
  end if;
  return public.get_storefront_table(p_storefront_id, p_code) || jsonb_build_object('pin_problem', v_problem);
end $$;

-- ---------------------------------------------------------------- owner and staff: the same tables, the same buttons
-- staff who work with tables: every waiter of a hotel whose plan has table ordering, and the order staff of a plan with staff accounts
create or replace function public.staff_plan_ok(s public.vendor_staff, st public.vendor_storefronts)
returns boolean language sql stable security definer set search_path = '' as $$
  select st.id is not null and (public.website_has_feature(st, 'staff_accounts') or (s.role = 'waiter' and public.website_has_feature(st, 'table_ordering')))
$$;

-- what the staff should know before they look: where the phone is, and the risk signals
create or replace function public.website_table_signs(t public.website_tables, p_customer uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare g public.website_table_guests; v jsonb := '[]'::jsonb; r text;
begin
  select * into g from public.website_table_guests x where x.table_id = t.id and x.customer_id = p_customer and x.visit = t.visit;
  if g.loc = 'far' then v := v || to_jsonb(format('The phone is about %s away', public.website_table_away(g.away_m)));
  elsif g.loc is distinct from 'near' and (public.website_table_rules(t.storefront_id)).location_check then v := v || to_jsonb('The location is not known'::text); end if;
  foreach r in array coalesce(g.risk, '{}'::text[]) loop v := v || to_jsonb(public.website_table_risk_text(r)); end loop;
  return jsonb_build_object('near', coalesce(g.loc = 'near', false), 'warn', v);
end $$;

create or replace function public.website_tables_json(st public.vendor_storefronts, p_owner boolean, p_staff uuid)
returns jsonb language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', t.id, 'name', t.name, 'pin', public.website_table_pin(t), 'waiter_id', t.waiter_id,
        'waiter', (select w.name from public.vendor_staff w where w.id = t.waiter_id and w.status = 'active'), 'mine', p_staff is not null and t.waiter_id = p_staff,
        'calls', coalesce((select jsonb_agg(jsonb_build_object('id', c.id, 'kind', c.kind, 'at', c.created_at, 'times', c.times) order by c.created_at)
                             from public.website_table_calls c where c.table_id = t.id and c.done_at is null), '[]'::jsonb),
        -- "Nobody here" in the last 24 hours: time for a new QR code
        'fakes', (select count(*) from public.orders o where o.table_id = t.id and o.table_check = 'fake' and o.created_at > now() - interval '24 hours'),
        'since', (select min(o.created_at) from public.website_table_open_orders(t.id) o where o.table_check is distinct from 'waiting'),
        'due', coalesce((select sum(o.total_amount) from public.website_table_open_orders(t.id) o where o.payment_method::text = 'cash' and o.status::text <> 'pending'), 0),
        'paid', coalesce((select sum(o.total_amount) from public.website_table_open_orders(t.id) o where o.payment_method::text <> 'cash'), 0),
        'orders', coalesce((select jsonb_agg(jsonb_build_object('id', o.id, 'number', o.order_number, 'status', o.status, 'total', o.total_amount,
              'paid', o.payment_method::text <> 'cash', 'at', o.created_at, 'note', o.notes, 'check', o.table_check, 'served', o.table_served_at is not null,
              'pay_at', (select g.pay_at from public.website_table_guests g where g.table_id = t.id and g.customer_id = o.customer_id and g.visit = t.visit),
              'signs', case when o.table_check = 'waiting' then public.website_table_signs(t, o.customer_id) end,
              'earlier', case when o.table_check = 'waiting' then (select count(*) from public.orders x where x.customer_id = o.customer_id and x.vendor_id = o.vendor_id and x.status::text = 'delivered') end,
              'customer', coalesce(nullif(split_part(btrim((select p.full_name from public.profiles p where p.id = o.customer_id)), ' ', 1), ''), 'Customer'),
              'items', (select jsonb_agg(jsonb_build_object('name', i.product_name, 'size', nullif(i.variant_label, ''), 'quantity', i.quantity, 'note', i.custom_note) order by i.created_at, i.product_name)
                          from public.order_items i where i.order_id = o.id)) order by o.created_at)
            from public.website_table_open_orders(t.id) o), '[]'::jsonb))
        || case when p_owner then jsonb_build_object('code', t.code, 'is_on', t.is_on) else '{}'::jsonb end order by t.sort, t.created_at), '[]'::jsonb)
    from public.website_tables t where t.storefront_id = st.id
$$;

create or replace function public.vendor_website_tables()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare vid uuid := public.current_vendor_id(); st public.vendor_storefronts; v public.vendors; s public.website_table_settings;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  select * into v from public.vendors where id = vid;
  select * into st from public.vendor_storefronts where vendor_id = vid;
  s := public.website_table_rules(st.id);
  return jsonb_build_object(
    'fits', st.id is not null and public.website_tables_fit(v), 'live', coalesce(st.status = 'live', false),
    'allowed', st.id is not null and public.website_has_feature(st, 'table_ordering'), 'plan_name', public.website_feature_tier_name('table_ordering'),
    'enabled', s.enabled, 'counter_pay', s.counter_pay, 'upi', coalesce(st.accept_upi and s.upi_pay, false), 'website_upi', coalesce(st.accept_upi, false), 'waiter_bill', s.waiter_bill,
    'guest_check', s.guest_check, 'location_check', s.location_check, 'radius_m', s.radius_m, 'auto_accept', s.auto_accept, 'session_minutes', s.session_minutes,
    -- place: 'saved' by the owner, only the 'map' of the shop, or 'none'. place_wrong: guests whom the staff saw in the hotel measured outside
    'place', case when s.lat is not null then 'saved' when v.latitude is not null and v.longitude is not null then 'map' else 'none' end, 'place_wrong', st.id is not null and not public.website_table_map_ok(st),
    'order_fee_percent', case when st.id is not null then public.website_effective_commission(st, v.city_id) end,
    -- the QR always opens the website's Sndmart address: sign-in and UPI work there
    'home_url', case when st.id is not null then 'https://' || st.slug || '.' || public.website_base_domain() end,
    'waiters', coalesce((select jsonb_agg(jsonb_build_object('id', w.id, 'name', w.name, 'on_duty', coalesce(w.duty_at > now() - interval '14 hours', false), 'rings', public.website_staff_reachable(w)) order by w.name)
                           from public.vendor_staff w where w.vendor_id = vid and w.role = 'waiter' and w.status = 'active'), '[]'::jsonb),
    'stopped', (select count(*) from public.website_table_log l where l.storefront_id = st.id and l.created_at > now() - interval '7 days' and (l.what = 'fake' or l.what like 'stopped%')),
    'blocked', coalesce((select jsonb_agg(jsonb_build_object('id', b.id, 'at', b.created_at, 'by', b.by_name, 'name', coalesce(nullif(btrim(p.full_name), ''), 'Customer'), 'phone_end', right(p.phone, 4)) order by b.created_at desc)
                           from public.website_table_blocks b left join public.profiles p on p.id = b.customer_id where b.storefront_id = st.id), '[]'::jsonb),
    'tables', public.website_tables_json(st, true, null));
end $$;

create or replace function public.staff_tables()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare s public.vendor_staff := public.staff_need('tables'); st public.vendor_storefronts;
begin
  select * into st from public.vendor_storefronts where vendor_id = s.vendor_id;
  return jsonb_build_object('on_duty', coalesce(s.duty_at > now() - interval '14 hours', false), 'staff_id', s.id,
    'can_bill', s.role <> 'waiter' or (public.website_table_rules(st.id)).waiter_bill, 'can_cancel', s.role = 'manager',
    'tables', public.website_tables_json(st, false, s.id));
end $$;

-- who taps: the owner, or a staff member whose role allows p_need ('tables', 'bill', 'cancel')
create or replace function public.website_tables_actor(p_need text, out st public.vendor_storefronts, out who text, out is_owner boolean)
language plpgsql stable security definer set search_path = '' as $$
declare vid uuid := public.current_vendor_id(); s public.vendor_staff;
begin
  if vid is not null then
    is_owner := true; who := 'the owner';
    select * into st from public.vendor_storefronts where vendor_id = vid;
    if st.id is null then raise exception 'Create your website first.'; end if;
    return;
  end if;
  s := public.staff_need('tables');
  is_owner := false; who := s.name;
  select * into st from public.vendor_storefronts where vendor_id = s.vendor_id;
  if (p_need = 'bill' and s.role = 'waiter' and not (public.website_table_rules(st.id)).waiter_bill) or (p_need = 'cancel' and s.role <> 'manager') then
    raise exception 'Your role cannot do this. Please ask the owner.' using errcode = '42501';
  end if;
end $$;

create or replace function public.website_tables_answer(p_owner boolean)
returns jsonb language sql stable security definer set search_path = '' as $$
  select case when p_owner then public.vendor_website_tables() else public.staff_tables() end
$$;

create or replace function public.table_call_done(p_call_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare a record;
begin
  select * into a from public.website_tables_actor('tables');
  update public.website_table_calls c set done_at = now(), done_by = auth.uid()
    from public.website_tables t where c.id = p_call_id and t.id = c.table_id and t.storefront_id = (a.st).id and c.done_at is null;
  return public.website_tables_answer(a.is_owner);
end $$;

-- "Guest is here"
create or replace function public.table_guest_here(p_order_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare a record; o public.orders; t public.website_tables;
begin
  select * into a from public.website_tables_actor('tables');
  select * into o from public.orders where id = p_order_id and storefront_id = (a.st).id and table_name is not null for update;
  if o.id is null then raise exception 'Order not found.'; end if;
  select * into t from public.website_tables where id = o.table_id;
  -- somebody else was faster: nothing to do
  if o.status::text = 'pending' and o.table_check = 'waiting' and t.id is not null then
    perform public.website_table_guest_yes(t, o.customer_id, 'staff', a.is_owner);
    perform public.website_table_note((a.st).id, t.name, o.customer_id, 'here', a.who, format('Guest checked, order #%s', o.order_number));
  end if;
  return public.website_tables_answer(a.is_owner);
end $$;

-- "Nobody here": the waiting orders of this guest are cancelled, and the number cannot order to pay later any more
create or replace function public.table_guest_missing(p_order_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare a record; o public.orders; x record; v_was text;
begin
  select * into a from public.website_tables_actor('tables');
  select * into o from public.orders where id = p_order_id and storefront_id = (a.st).id and table_name is not null for update;
  if o.id is null then raise exception 'Order not found.'; end if;
  if o.status::text = 'pending' and o.table_check = 'waiting' then
    v_was := current_setting('sndmart.internal_checkout', true);
    for x in select q.id from public.orders q where q.storefront_id = o.storefront_id and q.customer_id = o.customer_id and q.table_check = 'waiting' and q.status::text = 'pending' loop
      perform set_config('sndmart.internal_checkout', 'true', true);
      update public.orders set table_check = 'fake', updated_at = now() where id = x.id;
      perform set_config('sndmart.internal_checkout', coalesce(v_was, 'false'), true);
      perform public.website_table_set_status(x.id, 'rejected', case when a.is_owner then 'vendor' else 'vendor_staff' end, format('Nobody at the table (%s)', a.who));
    end loop;
    insert into public.website_table_blocks(storefront_id, customer_id, device, order_id, by_name)
    values (o.storefront_id, o.customer_id, (select g.device from public.website_table_guests g where g.table_id = o.table_id and g.customer_id = o.customer_id), o.id, a.who)
    on conflict (storefront_id, customer_id) do update set device = coalesce(excluded.device, public.website_table_blocks.device), order_id = excluded.order_id, by_name = excluded.by_name, created_at = now();
    perform public.website_table_note(o.storefront_id, o.table_name, o.customer_id, 'fake', a.who, format('Nobody at the table: order #%s cancelled, number blocked', o.order_number));
  elsif o.status::text <> 'rejected' then
    raise exception 'This order is accepted already.';
  end if;
  return public.website_tables_answer(a.is_owner);
end $$;

-- the food is on the table
create or replace function public.table_order_served(p_order_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare a record; o public.orders; v_was text;
begin
  select * into a from public.website_tables_actor('tables');
  select * into o from public.orders where id = p_order_id and storefront_id = (a.st).id and table_name is not null for update;
  if o.id is null then raise exception 'Order not found.'; end if;
  if o.status::text not in ('confirmed', 'preparing', 'ready') then raise exception 'This order is not accepted, or it is finished.'; end if;
  if o.table_served_at is null then
    v_was := current_setting('sndmart.internal_checkout', true);
    perform set_config('sndmart.internal_checkout', 'true', true);
    update public.orders set table_served_at = now(), updated_at = now() where id = o.id;
    perform set_config('sndmart.internal_checkout', coalesce(v_was, 'false'), true);
    perform public.website_table_set_status(o.id, 'ready', case when a.is_owner then 'vendor' else 'vendor_staff' end, format('Served by %s', a.who));
  end if;
  return public.website_tables_answer(a.is_owner);
end $$;

-- an accepted order that cannot be cooked or was a mistake (owner and manager; an amount paid by UPI goes back like for every cancelled order)
create or replace function public.table_order_cancel(p_order_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare a record; o public.orders;
begin
  select * into a from public.website_tables_actor('cancel');
  select * into o from public.orders where id = p_order_id and storefront_id = (a.st).id and table_name is not null for update;
  if o.id is null then raise exception 'Order not found.'; end if;
  if o.status::text not in ('pending', 'confirmed', 'preparing') then raise exception 'This order is ready or finished and cannot be cancelled.'; end if;
  perform public.website_table_set_status(o.id, 'rejected', case when a.is_owner then 'vendor' else 'vendor_staff' end, format('Cancelled by %s', a.who));
  perform public.website_table_note(o.storefront_id, o.table_name, o.customer_id, 'cancelled', a.who, format('Order #%s cancelled, Rs %s', o.order_number, trim_scale(round(o.total_amount, 2))));
  return public.website_tables_answer(a.is_owner);
end $$;

-- the guests sit down somewhere else: their orders, their bill and their phones go along
create or replace function public.table_move(p_from uuid, p_to uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare a record; f public.website_tables; t public.website_tables; v_was text;
begin
  select * into a from public.website_tables_actor('tables');
  perform 1 from public.website_tables where storefront_id = (a.st).id and id in (p_from, p_to) order by id for update;
  select * into f from public.website_tables where id = p_from and storefront_id = (a.st).id;
  select * into t from public.website_tables where id = p_to and storefront_id = (a.st).id;
  if f.id is null or t.id is null or f.id = t.id then raise exception 'Choose another table.'; end if;
  if not exists (select 1 from public.website_table_open_orders(f.id)) then raise exception '% has no open orders.', f.name; end if;
  v_was := current_setting('sndmart.internal_checkout', true);
  perform set_config('sndmart.internal_checkout', 'true', true);
  update public.orders o set table_id = t.id, table_name = t.name, updated_at = now() where o.id in (select x.id from public.website_table_open_orders(f.id) x);
  perform set_config('sndmart.internal_checkout', coalesce(v_was, 'false'), true);
  insert into public.website_table_guests(table_id, customer_id, visit, ok, how, ok_at, loc, away_m, located_at, risk, device, pay_at)
  select t.id, g.customer_id, t.visit, g.ok, g.how, g.ok_at, g.loc, g.away_m, g.located_at, g.risk, g.device, g.pay_at from public.website_table_guests g where g.table_id = f.id and g.visit = f.visit
  on conflict (table_id, customer_id) do update set visit = excluded.visit, ok = excluded.ok, how = excluded.how, ok_at = excluded.ok_at, loc = excluded.loc, away_m = excluded.away_m, located_at = excluded.located_at,
     risk = excluded.risk, device = excluded.device, pay_at = excluded.pay_at, moved_to = null;
  update public.website_table_guests set moved_to = t.id where (table_id = f.id and visit = f.visit and ok) or moved_to = f.id;
  update public.website_table_calls set done_at = now(), done_by = auth.uid() where table_id = f.id and done_at is null;
  update public.website_tables set visit = visit + 1 where id = f.id;
  perform public.website_table_note((a.st).id, f.name, null, 'moved', a.who, format('Moved to %s', t.name));
  return public.website_tables_answer(a.is_owner);
end $$;

-- "bill paid": every accepted order of the table is finished, and the table is free. Works also after the plan has ended.
-- p_due: the amount that was seen and collected; when another order came in meanwhile, nothing is closed.
create or replace function public.table_close(p_table_id uuid, p_due numeric default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare a record; o record; n int := 0; v_due numeric;
begin
  select * into a from public.website_tables_actor('bill');
  perform 1 from public.website_tables where id = p_table_id and storefront_id = (a.st).id for update;
  if not found then raise exception 'Table not found.'; end if;
  if exists (select 1 from public.website_table_open_orders(p_table_id) x where x.status::text = 'pending') then
    raise exception 'This table has a new order. Accept or reject it first.';
  end if;
  select coalesce(sum(x.total_amount), 0) into v_due from public.website_table_open_orders(p_table_id) x where x.payment_method::text = 'cash';
  if p_due is not null and p_due <> v_due then raise exception 'The bill is now Rs %. Please check it again.', trim_scale(v_due); end if;
  for o in select x.id, x.table_name from public.website_table_open_orders(p_table_id) x order by x.created_at loop
    perform public.website_table_set_status(o.id, 'delivered', case when a.is_owner then 'vendor' else 'vendor_staff' end, format('Served at %s, bill closed by %s', o.table_name, a.who));
    n := n + 1;
  end loop;
  update public.website_table_calls set done_at = now(), done_by = auth.uid() where table_id = p_table_id and done_at is null;
  update public.website_tables set visit = visit + 1 where id = p_table_id;
  if n > 0 then
    perform public.website_table_note((a.st).id, (select t.name from public.website_tables t where t.id = p_table_id), null, 'closed', a.who, format('Bill closed: %s %s, Rs %s collected', n, case when n = 1 then 'order' else 'orders' end, trim_scale(v_due)));
  end if;
  return public.website_tables_answer(a.is_owner) || jsonb_build_object('closed', n);
end $$;

-- the app that is installed today calls this name
create or replace function public.vendor_close_table(p_table_id uuid, p_due numeric default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  perform public.vendor_tables_site(false);
  return public.table_close(p_table_id, p_due);
end $$;

-- ---------------------------------------------------------------- the owner's settings
-- p holds only what changes: enabled, counter_pay, waiter_bill, upi_pay, location_check, radius_m, guest_check, auto_accept, session_minutes
create or replace function public.vendor_save_table_rules(p jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare st public.vendor_storefronts := public.vendor_tables_site(coalesce((p->>'enabled')::boolean, false)); s public.website_table_settings := public.website_table_rules(st.id);
begin
  s.enabled := coalesce((p->>'enabled')::boolean, s.enabled); s.counter_pay := coalesce((p->>'counter_pay')::boolean, s.counter_pay); s.waiter_bill := coalesce((p->>'waiter_bill')::boolean, s.waiter_bill);
  s.upi_pay := coalesce((p->>'upi_pay')::boolean, s.upi_pay); s.location_check := coalesce((p->>'location_check')::boolean, s.location_check); s.guest_check := coalesce((p->>'guest_check')::boolean, s.guest_check);
  s.auto_accept := coalesce((p->>'auto_accept')::boolean, s.auto_accept); s.radius_m := coalesce((p->>'radius_m')::integer, s.radius_m); s.session_minutes := coalesce((p->>'session_minutes')::integer, s.session_minutes);
  if s.enabled and not exists (select 1 from public.website_tables t where t.storefront_id = st.id) then raise exception 'Add your tables first.'; end if;
  if s.radius_m not between 30 and 5000 then raise exception 'The radius can be 30 to 5000 metres.'; end if;
  if s.session_minutes not between 30 and 720 then raise exception 'A table session can be 30 minutes to 12 hours.'; end if;
  if not (s.counter_pay or s.waiter_bill or (s.upi_pay and st.accept_upi)) then
    raise exception 'Guests need one way to pay. Turn on UPI in the website settings first, or keep "pay at the counter" on.';
  end if;
  insert into public.website_table_settings(storefront_id, enabled, counter_pay, waiter_bill, upi_pay, location_check, guest_check, auto_accept, radius_m, session_minutes)
  values (st.id, s.enabled, s.counter_pay, s.waiter_bill, s.upi_pay, s.location_check, s.guest_check, s.auto_accept, s.radius_m, s.session_minutes)
  on conflict (storefront_id) do update set enabled = excluded.enabled, counter_pay = excluded.counter_pay, waiter_bill = excluded.waiter_bill, upi_pay = excluded.upi_pay, location_check = excluded.location_check,
     guest_check = excluded.guest_check, auto_accept = excluded.auto_accept, radius_m = excluded.radius_m, session_minutes = excluded.session_minutes, updated_at = now();
  return public.vendor_website_tables();
end $$;

-- the app that is installed today calls this name
create or replace function public.vendor_save_table_settings(p_enabled boolean, p_counter_pay boolean)
returns jsonb language sql security definer set search_path = '' as $$
  select public.vendor_save_table_rules(jsonb_build_object('enabled', coalesce(p_enabled, false), 'counter_pay', coalesce(p_counter_pay, true)))
$$;

-- "I am in the hotel now": the middle of the radius. Nothing = back to the shop's place on the map.
create or replace function public.vendor_save_table_place(p_lat double precision default null, p_lng double precision default null, p_accuracy double precision default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare st public.vendor_storefronts := public.vendor_tables_site(false);
begin
  if p_lat is not null or p_lng is not null then
    if p_lat is null or p_lng is null or p_lat not between -90 and 90 or p_lng not between -180 and 180 or (p_lat = 0 and p_lng = 0) then raise exception 'Invalid position.'; end if;
    if coalesce(p_accuracy, 1000) > 60 then raise exception 'The phone does not know its position well enough (% m). Go to a window or outside the door and try again.', round(coalesce(p_accuracy, 1000)::numeric); end if;
  end if;
  insert into public.website_table_settings(storefront_id, lat, lng, place_at) values (st.id, p_lat, p_lng, now())
  on conflict (storefront_id) do update set lat = excluded.lat, lng = excluded.lng, place_at = now(), updated_at = now();
  return public.vendor_website_tables();
end $$;

-- exactly these tables belong to the waiter
create or replace function public.vendor_set_waiter_tables(p_staff_id uuid, p_table_ids uuid[])
returns jsonb language plpgsql security definer set search_path = '' as $$
declare st public.vendor_storefronts := public.vendor_tables_site(false);
begin
  if not exists (select 1 from public.vendor_staff s where s.id = p_staff_id and s.vendor_id = st.vendor_id and s.role = 'waiter' and s.status = 'active') then raise exception 'Waiter not found.'; end if;
  update public.website_tables set waiter_id = case when id = any (coalesce(p_table_ids, '{}'::uuid[])) then p_staff_id end
   where storefront_id = st.id and (waiter_id = p_staff_id or id = any (coalesce(p_table_ids, '{}'::uuid[])));
  return public.vendor_website_tables();
end $$;

create or replace function public.vendor_switch_table(p_id uuid, p_on boolean)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare st public.vendor_storefronts := public.vendor_tables_site(false);
begin
  update public.website_tables set is_on = coalesce(p_on, true) where id = p_id and storefront_id = st.id;
  if not found then raise exception 'Table not found.'; end if;
  return public.vendor_website_tables();
end $$;

create or replace function public.vendor_table_log()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare st public.vendor_storefronts := public.vendor_tables_site(false);
begin
  return coalesce((select jsonb_agg(jsonb_build_object('at', l.created_at, 'table', l.table_name, 'what', l.what, 'who', l.who, 'text', l.detail) order by l.id desc)
    from (select * from public.website_table_log x where x.storefront_id = st.id order by x.id desc limit 100) l), '[]'::jsonb);
end $$;

create or replace function public.vendor_unblock_guest(p_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare st public.vendor_storefronts := public.vendor_tables_site(false);
begin
  delete from public.website_table_blocks where id = p_id and storefront_id = st.id;
  return public.vendor_website_tables();
end $$;

-- ---------------------------------------------------------------- the staff member's phone
create or replace function public.staff_set_duty(p_on boolean)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare s public.vendor_staff := public.staff_row();
begin
  if s.id is null then raise exception 'Staff access required' using errcode = '42501'; end if;
  update public.vendor_staff set duty_at = case when coalesce(p_on, false) then now() end where id = s.id;
  return public.staff_me();
end $$;

create or replace function public.staff_register_device(p_token text)
returns boolean language plpgsql security definer set search_path = '' as $$
declare s public.vendor_staff := public.staff_row(); v_token text := btrim(coalesce(p_token, ''));
begin
  if s.id is null then raise exception 'Staff access required' using errcode = '42501'; end if;
  if v_token = '' then  -- logged out: this phone is silent
    delete from public.device_tokens d where d.user_id = s.user_id::text and d.user_type = 'vendor_staff';
    update public.vendor_staff set duty_at = null where id = s.id;
    return false;
  end if;
  if length(v_token) not between 20 and 4096 then raise exception 'FCM token required'; end if;
  -- one phone rings for one person
  delete from public.device_tokens d where d.fcm_token = v_token and d.user_type = 'vendor_staff' and d.user_id <> s.user_id::text;
  delete from public.vendor_fcm_tokens f where f.fcm_token = v_token;
  insert into public.device_tokens(user_id, user_type, fcm_token, active, firebase_project, updated_at) values (s.user_id::text, 'vendor_staff', v_token, true, 'native', now())
  on conflict (user_id, user_type) do update set fcm_token = excluded.fcm_token, active = true, firebase_project = 'native', updated_at = now();
  return true;
end $$;

revoke all on function public.website_table_note(uuid, text, uuid, text, text, text), public.website_table_pin(public.website_tables), public.website_table_rules(uuid), public.website_table_session(public.website_tables, uuid),
  public.website_table_place(public.vendor_storefronts), public.website_table_map_ok(public.vendor_storefronts), public.website_table_locates(public.vendor_storefronts),
  public.website_table_blocked(uuid, uuid, text), public.website_table_away(integer), public.website_table_risk_text(text), public.website_table_signs(public.website_tables, uuid),
  public.website_table_gate(public.vendor_storefronts, public.website_tables, uuid), public.website_table_guest_problem(public.vendor_storefronts, public.website_tables, uuid, text),
  public.website_staff_reachable(public.vendor_staff), public.website_table_alert(public.vendor_storefronts, public.website_tables, text, text, text, jsonb, text),
  public.website_table_set_status(uuid, text, text, text), public.website_table_guest_yes(public.website_tables, uuid, text, boolean), public.website_table_order_in(uuid),
  public.trg_website_table_check(), public.trg_website_table_step(), public.staff_plan_ok(public.vendor_staff, public.vendor_storefronts),
  public.website_tables_json(public.vendor_storefronts, boolean, uuid), public.website_tables_actor(text), public.website_tables_answer(boolean) from public, anon, authenticated;
revoke all on function public.storefront_table_checkin(uuid, text, jsonb, text), public.staff_tables(), public.table_call_done(uuid),
  public.table_guest_here(uuid), public.table_guest_missing(uuid), public.table_order_served(uuid), public.table_order_cancel(uuid), public.table_move(uuid, uuid), public.table_close(uuid, numeric),
  public.vendor_save_table_rules(jsonb), public.vendor_save_table_place(double precision, double precision, double precision), public.vendor_set_waiter_tables(uuid, uuid[]), public.vendor_switch_table(uuid, boolean), public.vendor_table_log(),
  public.vendor_unblock_guest(uuid), public.staff_set_duty(boolean), public.staff_register_device(text) from public, anon, authenticated;
grant execute on function public.storefront_table_checkin(uuid, text, jsonb, text), public.staff_tables(), public.table_call_done(uuid),
  public.table_guest_here(uuid), public.table_guest_missing(uuid), public.table_order_served(uuid), public.table_order_cancel(uuid), public.table_move(uuid, uuid), public.table_close(uuid, numeric),
  public.vendor_save_table_rules(jsonb), public.vendor_save_table_place(double precision, double precision, double precision), public.vendor_set_waiter_tables(uuid, uuid[]), public.vendor_switch_table(uuid, boolean), public.vendor_table_log(),
  public.vendor_unblock_guest(uuid), public.staff_set_duty(boolean), public.staff_register_device(text) to authenticated;

-- ---------------------------------------------------------------- existing functions, changed only where a table order or a waiter differs

-- the guest check at the tables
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
    v_reason := coalesce(public.website_table_problem(st, v_tbl, p_payment_method::text, 0, p_scheduled_for), public.website_table_guest_problem(st, v_tbl, auth.uid(), p_payment_method::text));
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
    -- paid at the counter: no advance, so the alerts go out now; the admins hear of the order once somebody saw the guest
    perform set_config('sndmart.advance_hold', 'false', true);
    perform public.notify_vendor_website_order(o.id);
    select * into o from public.orders where id = o.id;
    if o.table_check is distinct from 'waiting' then perform public.notify_new_order_alerts(o.id); end if;
  else
    o := public.apply_cod_advance(o.id);
  end if;
  perform public.notify_vendor_website_order(o.id);
  return o;
end $function$;

-- the ways to pay at the tables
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
                            'cash', case when p_table is null then st.accept_cash else (select s.counter_pay or s.waiter_bill from public.website_table_rules(st.id) s) end,
                            'upi', st.accept_upi and (p_table is null or (public.website_table_rules(st.id)).upi_pay),
                            'accepting_orders', reason is null,
                            'closed_reason', reason);
end $function$;

-- table orders have their own alerts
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
  if o.table_name is not null then perform public.website_table_order_in(o.id); return; end if;
  select v.user_id into v_user from public.vendors v where v.id = o.vendor_id;
  if v_user is null or exists (select 1 from public.notifications n where n.user_id = v_user and n.data->>'event' = 'vendor_new_website_order' and n.data->>'order_id' = o.id::text) then return; end if;
  perform public.create_user_notification(v_user, 'vendor', 'New Order - Please Prepare (your website)',
    format('Order #%s from your website, Rs %s. Accept it within 15 minutes.',
           coalesce(o.order_number, left(o.id::text, 6)), trim_scale(round(o.total_amount, 2))),
    jsonb_build_object('type', 'new_order', 'event', 'vendor_new_website_order', 'order_id', o.id, 'status', o.status, 'city_id', o.city_id));
end $function$;

-- nobody passes the guest check by hand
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
     or new.table_check is distinct from old.table_check or new.table_served_at is distinct from old.table_served_at
     or new.table_name is distinct from old.table_name or (new.table_id is distinct from old.table_id and new.table_id is not null)
     or new.delivery_by is distinct from old.delivery_by then
    raise exception 'Order amounts, payment and assignment can only be changed by the server or an admin' using errcode = '42501';
  end if;
  return new;
end;
$function$;

-- no second alert for a table order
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
     and not (new.channel = 'website' and new.status = 'confirmed' and auth.uid() is not distinct from vendor_user)
     -- table orders: trg_website_table_step tells the right people
     and not (new.table_name is not null and (new.status::text in ('confirmed', 'ready', 'delivered') or new.table_check = 'fake')) then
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

-- the last order frees the table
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
  -- the last open order: the next guests are new guests
  if not exists (select 1 from public.website_table_open_orders(o.table_id)) then update public.website_tables set visit = visit + 1 where id = o.table_id; end if;
  return jsonb_build_object('ok', true);
end $function$;

-- push to the phones of the staff (they use the vendor app)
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

  elsif new.user_type in ('customer', 'delivery_partner', 'city_admin', 'vendor_staff') then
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

-- one phone rings for one person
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
  -- a staff member used this phone before
  delete from public.device_tokens where fcm_token = p_token and user_type = 'vendor_staff';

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

-- the waiter role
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
  if not public.staff_plan_ok(s, st) then raise exception 'The shop''s plan has ended. Please talk to the owner.'; end if;
  if (p_what = 'orders' and s.role not in ('orders', 'manager')) or (p_what = 'stock' and s.role not in ('stock', 'manager'))
     or (p_what = 'numbers' and s.role <> 'manager') or (p_what = 'tables' and s.role not in ('waiter', 'orders', 'manager')) then raise exception 'Your role cannot do this.' using errcode = '42501'; end if;
  return s;
end $function$;

-- the tables, and "on duty"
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
    'can_tables', s.role = 'waiter' or (s.role in ('orders', 'manager') and exists (select 1 from public.website_tables t where t.storefront_id = st.id) and public.website_has_feature(st, 'table_ordering')),
    'on_duty', coalesce(s.duty_at > now() - interval '14 hours', false),
    -- the plan ended: the staff screens close until the owner renews
    'plan_ok', public.staff_plan_ok(s, st));
end $function$;

-- the kitchen sees which guest is not checked yet
CREATE OR REPLACE FUNCTION public.staff_list_orders()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare s public.vendor_staff := public.staff_need('orders');
begin
  return coalesce((select jsonb_agg(jsonb_build_object('id', o.id, 'order_number', o.order_number, 'status', o.status, 'channel', coalesce(o.channel, 'app'),
      'fulfilment', o.fulfilment, 'table', o.table_name, 'check', o.table_check, 'created_at', o.created_at, 'scheduled_for', o.scheduled_for, 'total', o.total_amount, 'payment_method', o.payment_method,
      'note', coalesce(o.cooking_instructions, o.notes),
      'items', (select jsonb_agg(jsonb_build_object('name', i.product_name, 'size', i.variant_label, 'quantity', i.quantity, 'note', i.custom_note) order by i.created_at)
                  from public.order_items i where i.order_id = o.id)) order by o.created_at desc)
    from (select * from public.orders x where x.vendor_id = s.vendor_id
            and (x.created_at >= date_trunc('day', now() at time zone 'Asia/Kolkata') at time zone 'Asia/Kolkata'
                 or x.status in ('pending', 'confirmed', 'preparing', 'ready'))
          order by x.created_at desc limit 150) o), '[]'::jsonb);
end $function$;

-- waiters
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
  -- waiters belong to table ordering; the other roles are in the plan with staff accounts
  perform public.website_need_feature(st, case when p_role = 'waiter' then 'table_ordering' else 'staff_accounts' end);
  if v_name is null or length(v_name) > 60 then raise exception 'The name must have 1 to 60 characters.'; end if;
  if v_phone is null then raise exception 'Enter a correct mobile number.'; end if;
  if coalesce(p_role, '') not in ('orders', 'stock', 'manager', 'waiter') then raise exception 'Choose a role.'; end if;
  select public.staff_phone(coalesce(v.phone, (select pr.phone from public.profiles pr where pr.id = v.user_id))) into v_owner_phone from public.vendors v where v.id = vid;
  if v_phone = v_owner_phone then raise exception 'This is your own number.'; end if;
  if (select count(*) from public.vendor_staff s where s.vendor_id = vid and s.status <> 'removed') >= 20 then raise exception 'Up to 20 staff in one shop.'; end if;
  if p_role = 'waiter' and not public.website_has_feature(st, 'staff_accounts') and (select count(*) from public.vendor_staff s where s.vendor_id = vid and s.role = 'waiter' and s.status <> 'removed') >= 3 then
    raise exception 'Up to 3 waiters in your plan. The % plan has up to 20 staff.', coalesce(public.website_feature_tier_name('staff_accounts'), 'Pro');
  end if;
  if exists (select 1 from public.vendor_staff s where s.vendor_id = vid and s.phone = v_phone and s.status <> 'removed') then raise exception 'This number is already in your staff.'; end if;
  insert into public.vendor_staff(vendor_id, name, phone, role) values (vid, v_name, v_phone, p_role) returning id into v_id;
  return public.vendor_list_staff() || jsonb_build_object('code', public.staff_new_code(v_id), 'code_for', v_id);
end $function$;

-- waiters
CREATE OR REPLACE FUNCTION public.vendor_set_staff_role(p_staff_id uuid, p_role text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare vid uuid := public.current_vendor_id(); st public.vendor_storefronts;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  if coalesce(p_role, '') not in ('orders', 'stock', 'manager', 'waiter') then raise exception 'Choose a role.'; end if;
  select * into st from public.vendor_storefronts where vendor_id = vid;
  perform public.website_need_feature(st, case when p_role = 'waiter' then 'table_ordering' else 'staff_accounts' end);
  update public.website_tables set waiter_id = null where waiter_id = p_staff_id and storefront_id = st.id and p_role <> 'waiter';
  update public.vendor_staff set role = p_role where id = p_staff_id and vendor_id = vid and status <> 'removed';
  return public.vendor_list_staff();
end $function$;

-- their tables are free again
CREATE OR REPLACE FUNCTION public.vendor_remove_staff(p_staff_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare vid uuid := public.current_vendor_id();
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  update public.vendor_staff set status = 'removed', removed_at = now(), code_hash = null, duty_at = null where id = p_staff_id and vendor_id = vid and status <> 'removed';
  update public.website_tables t set waiter_id = null from public.vendor_storefronts st where t.waiter_id = p_staff_id and st.id = t.storefront_id and st.vendor_id = vid;
  return public.vendor_list_staff();
end $function$;

-- waiters
CREATE OR REPLACE FUNCTION public.vendor_list_staff()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare vid uuid := public.current_vendor_id(); st public.vendor_storefronts; v_all boolean;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  select * into st from public.vendor_storefronts where vendor_id = vid;
  v_all := st.id is not null and public.website_has_feature(st, 'staff_accounts');
  return jsonb_build_object('allowed', v_all, 'limit', 20, 'waiter_limit', case when v_all then 20 else 3 end,
    'waiters_allowed', st.id is not null and public.website_has_feature(st, 'table_ordering') and public.website_tables_fit((select v from public.vendors v where v.id = vid)),
    'plan_name', public.website_feature_tier_name('staff_accounts'),
    'staff', coalesce((select jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name, 'phone', s.phone, 'role', s.role, 'status', s.status,
                                                           'code_valid', s.status = 'invited' and s.code_expires_at > now(), 'joined_at', s.joined_at, 'on_duty', coalesce(s.duty_at > now() - interval '14 hours', false)) order by s.created_at)
                         from public.vendor_staff s where s.vendor_id = vid and s.status <> 'removed'), '[]'::jsonb));
end $function$;

-- the plans can promise it
CREATE OR REPLACE FUNCTION public.website_feature_list()
 RETURNS TABLE(key text, label text, area text)
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO ''
AS $function$
  values
    ('website', 'Your own website and Sndmart subdomain', 'website'), ('templates', 'Designs, colours and fonts', 'website'),
    ('ai_basic', 'AI designer and writer (uses credits)', 'ai'), ('products', 'Products, sizes and stock', 'business'),
    ('orders', 'Orders, delivery and pickup', 'business'), ('table_ordering', 'QR ordering at the tables, with a waiter app', 'business'), ('coupons', 'Coupons', 'marketing'),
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

commit;
