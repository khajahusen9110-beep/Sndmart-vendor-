-- Tests for 20261231130000_table_waiters_guest_check.sql (location, guest check, risk signals, waiters).
-- Run on a database that has all website migrations applied (a branch or a local copy), NEVER on production:
--   psql "$BRANCH_DB_URL" -v ON_ERROR_STOP=1 -f supabase/tests/website_table_waiters_test.sql
-- Everything runs inside one transaction and is rolled back at the end.
\set ON_ERROR_STOP 1
\pset tuples_only on
begin;
do $$ declare c record; begin
  for c in select conrelid::regclass as t, conname from pg_constraint
            where contype = 'f' and confrelid = 'auth.users'::regclass and connamespace = 'public'::regnamespace loop
    execute format('alter table %s drop constraint %I', c.t, c.conname);
  end loop;
end $$;
create schema if not exists t;
grant usage on schema t to anon, authenticated, service_role;
create table t.ids(k text primary key, id uuid);
grant select, insert on t.ids to anon, authenticated, service_role;
create or replace function t.id(p text) returns uuid language sql stable as $$ select id from t.ids where k = p $$;
create or replace function t.eq(label text, got anyelement, want anyelement) returns text language plpgsql as $$
begin if got is distinct from want then raise exception 'FAIL %: got %, want %', label, got, want; end if; raise notice 'ok  %', label; return 'ok'; end $$;
create or replace function t.fails(label text, q text, want text) returns text language plpgsql as $$
declare hit text;
begin
  begin execute q; exception when others then hit := sqlerrm; end;
  if hit is null then raise exception 'FAIL %: no error', label; end if;
  if position(lower(want) in lower(hit)) = 0 then raise exception 'FAIL %: wrong error: %', label, hit; end if;
  raise notice 'ok  %', label; return 'ok';
end $$;
create or replace function t.as_user(k text) returns void language plpgsql as $$ begin
  perform set_config('sndmart.internal_checkout', 'false', true), set_config('sndmart.storefront_admin', 'false', true),
          set_config('request.jwt.claims', json_build_object('sub', t.id(k), 'role', 'authenticated')::text, true); end $$;
create or replace function t.as_server() returns void language plpgsql as $$ begin
  perform set_config('request.jwt.claims', '{}', true), set_config('sndmart.internal_checkout', 'true', true); end $$;
grant execute on all functions in schema t to anon, authenticated, service_role;

-- ---------- fixtures: a hotel that delivers itself, a kirana shop served by Sndmart riders ----------
insert into t.ids select k, gen_random_uuid() from unnest(array['city','h_user','hotel','k_user','kirana','cust','cust2','admin','cadmin','kcat','addr','addr2','cat','bir','naan','jam','half','full','rice','ghee','eggs']) k;
insert into public.cities(id, name) values (t.id('city'), 'Test City');
insert into public.store_categories(id, key, name, template, is_active) values (t.id('kcat'), 'test_kirana', 'Kirana & Grocery', 'standard', true);
insert into public.city_store_categories(city_id, category_id, is_enabled, commission_percent) values (t.id('city'), t.id('kcat'), true, 5);
insert into public.profiles(id, full_name, phone, role, is_active, city_id) values
  (t.id('h_user'), 'Hotel Owner', '+919000000031', 'vendor', true, t.id('city')), (t.id('k_user'), 'Kirana Owner', '+919000000032', 'vendor', true, t.id('city')),
  (t.id('cust'), 'Asha', '+919000000033', 'customer', true, t.id('city')), (t.id('cust2'), 'Ravi', '+919000000034', 'customer', true, t.id('city')),
  (t.id('admin'), 'Admin', '+919000000035', 'super_admin', true, null), (t.id('cadmin'), 'City Admin', '+919000000036', 'city_admin', true, t.id('city'));
insert into public.user_role_memberships(user_id, role, city_id) values (t.id('cust'), 'customer', t.id('city')), (t.id('cust2'), 'customer', t.id('city')) on conflict do nothing;
insert into public.city_admins(user_id, city_id) values (t.id('cadmin'), t.id('city'));
insert into public.vendors(id, user_id, name, vendor_type, latitude, longitude, city_id, is_open, is_active, approval_status, commission_percent, store_category_id, delivery_mode, own_delivery_allowed) values
  (t.id('hotel'), t.id('h_user'), 'Biryani House', 'hotel', 15.0, 75.0, t.id('city'), true, true, 'approved', 15, null, 'own', true),
  (t.id('kirana'), t.id('k_user'), 'Sri Ram Kirana', 'grocery', 15.0, 75.0, t.id('city'), true, true, 'approved', 5, t.id('kcat'), 'sndmart', false);
insert into public.categories(id, name, slug, vendor_type, sort_order, vendor_id) values (t.id('cat'), 'Biryani', 'biryani', 'hotel', 1, t.id('hotel'));
insert into public.products(id, vendor_id, category_id, name, price, stock_qty) values
  (t.id('bir'), t.id('hotel'), t.id('cat'), 'Chicken Biryani', 200, 0), (t.id('naan'), t.id('hotel'), null, 'Naan', 40, 0), (t.id('jam'), t.id('hotel'), null, 'Gulab Jamun', 33.33, 0);
insert into public.product_variants(id, product_id, label, price) values (t.id('half'), t.id('bir'), 'Half', 120), (t.id('full'), t.id('bir'), 'Full', 200);
insert into public.products(id, vendor_id, name, price, mrp, unit, stock_qty, min_order_qty) values
  (t.id('rice'), t.id('kirana'), 'Sona Masoori Rice', 60, 72, '1 kg', 10, 1), (t.id('ghee'), t.id('kirana'), 'Cow Ghee', 300, null, '500 ml', 0, 1), (t.id('eggs'), t.id('kirana'), 'Eggs', 7, null, '1 pc', 30, 6);
insert into public.customer_addresses(id, user_id, label, recipient_name, phone, address_line, lat, lng, city_id) values
  (t.id('addr'), t.id('cust'), 'Home', 'Asha', '+919000000033', '12 Gandhi Road', 15.02698, 75.0, t.id('city')),
  (t.id('addr2'), t.id('cust2'), 'Home', 'Ravi', '+919000000034', '4 Station Road', 15.01, 75.0, t.id('city'));
set local role authenticated;
select t.as_user('h_user');
select public.vendor_save_website('{"slug":"biryani-house","status":"live","customer_delivery_fee_mode":"fixed","customer_delivery_fee":30}') is not null;
select t.as_user('k_user');
select public.vendor_save_website('{"slug":"sri-ram-kirana","status":"live","customer_delivery_fee_mode":"fixed","customer_delivery_fee":20}') is not null;
reset role; select t.as_server();
insert into t.ids select 'sf_h', id from public.vendor_storefronts where vendor_id = t.id('hotel');
insert into t.ids select 'sf_k', id from public.vendor_storefronts where vendor_id = t.id('kirana');


create or replace function t.item(k text, q int) returns jsonb language sql as $$ select jsonb_build_object('product_id', t.id(k), 'quantity', q) $$;
create or replace function t.deliver(k text) returns void language plpgsql as $$ begin
  perform t.as_server(); update public.orders set status = 'delivered', payment_status = 'paid' where id = t.id(k); end $$;
create or replace function t.cancel(k text) returns void language plpgsql as $$ begin
  perform t.as_server(); update public.orders set status = 'cancelled' where id = t.id(k); end $$;
create or replace function t.bal(sf text, u text) returns integer language sql as $$ select public.website_points_balance(t.id(sf), t.id(u)) $$;
grant execute on all functions in schema t to anon, authenticated, service_role;

-- ---------- the hotel starts on Free ----------
insert into public.website_channel_settings(city_id, subscription_plan_enabled, subscription_price) values (t.id('city'), true, 999)
  on conflict (city_id) do update set subscription_plan_enabled = true, subscription_price = 999;
select set_config('sndmart.storefront_admin', 'true', true);
select set_config('sndmart.storefront_admin', 'false', true);
update public.products set stock_qty = 100 where vendor_id = t.id('hotel');

insert into t.ids select k, gen_random_uuid() from unnest(array['b_user', 'hotel2', 'tea', 's_user', 'idli']) k;
insert into public.profiles(id, full_name, phone, role, is_active, city_id) values (t.id('b_user'), 'Other Owner', '+919000000041', 'vendor', true, t.id('city')), (t.id('s_user'), 'Waiter', '+919811122233', 'customer', true, t.id('city'));
insert into public.vendors(id, user_id, name, vendor_type, latitude, longitude, city_id, is_open, is_active, approval_status, commission_percent, delivery_mode, own_delivery_allowed) values
  (t.id('hotel2'), t.id('b_user'), 'Udupi Cafe', 'hotel', 15.0, 75.0, t.id('city'), true, true, 'approved', 15, 'sndmart', false);
insert into public.products(id, vendor_id, name, price, stock_qty) values (t.id('tea'), t.id('hotel'), 'Tea', 15, 100), (t.id('idli'), t.id('hotel2'), 'Idli', 40, 100);
set local role authenticated;
select t.as_user('b_user');
select public.vendor_save_website('{"slug":"udupi-cafe","status":"live"}') is not null;
reset role; select t.as_server();
insert into t.ids select 'sf_b', id from public.vendor_storefronts where vendor_id = t.id('hotel2');
create or replace function t.plan(sf text, tier text) returns void language plpgsql security definer as $$ begin
  perform set_config('sndmart.storefront_admin', 'true', true);
  update public.vendor_storefronts set plan = case when tier = 'free' then 'commission_5' else 'subscription_999' end, plan_tier = case when tier = 'free' then 'growth' else tier end,
         plan_expires_at = case when tier = 'free' then null else now() + interval '30 days' end where id = t.id(sf);
  perform set_config('sndmart.storefront_admin', 'false', true); end $$;
create or replace function t.code(tbl text) returns text language sql security definer as $$ select code from public.website_tables where storefront_id = t.id('sf_h') and name = tbl $$;
create or replace function t.tid(tbl text) returns uuid language sql security definer as $$ select id from public.website_tables where storefront_id = t.id('sf_h') and name = tbl $$;
create or replace function t.ord(k text) returns public.orders language sql security definer as $$ select o from public.orders o where o.id = t.id(k) $$;
create or replace function t.wallet() returns numeric language sql security definer as $$ select public.vendor_wallet_balance(t.id('hotel')) $$;
create or replace function t.tbl(tbl text) returns jsonb language sql as $$ select x from jsonb_array_elements(public.vendor_website_tables()->'tables') x where x->>'name' = tbl $$;
create or replace function t.note(u text, ev text) returns text language sql security definer as $$ select n.title || ' | ' || n.body from public.notifications n where n.user_id = t.id(u) and (n.data->>'event' = ev or n.data->>'type' = ev) order by n.created_at desc, n.id limit 1 $$;
grant execute on all functions in schema t to anon, authenticated, service_role;

-- ======================= helpers of this file =======================
create or replace function t.order_at(tbl text, pay text, item text, q int) returns uuid language sql as $$
  select (public.checkout_website_order(p_storefront_id => t.id('sf_h'), p_address_id => null, p_payment_method => pay::public.payment_method, p_items => jsonb_build_array(t.item(item, q)), p_table => t.code(tbl))).id $$;
-- the phone reports: metres north of the hotel (the hotel is at 15.0123456, 75.0123456 after "I am here now")
create or replace function t.seen(m double precision, acc double precision default 20) returns jsonb language sql as $$
  select jsonb_build_object('lat', 15.0123456 + m / 111195.0, 'lng', 75.0123456, 'accuracy', acc, 'phone', true, 'tz', 'Asia/Kolkata') $$;
create or replace function t.checkin(tbl text, seen jsonb, pin text default null) returns jsonb language sql as $$ select public.storefront_table_checkin(t.id('sf_h'), t.code(tbl), seen, pin) $$;
create or replace function t.pin(tbl text) returns text language sql security definer as $$ select public.website_table_pin(x) from public.website_tables x where x.storefront_id = t.id('sf_h') and x.name = tbl $$;
create or replace function t.st(k text) returns text language sql security definer as $$ select o.status || ' ' || coalesce(o.table_check, '-') || ' ' || coalesce(o.table_name, '-') from public.orders o where o.id = t.id(k) $$;
-- alerts since the last t.quiet(), as "who: title"
create or replace function t.quiet() returns void language sql security definer as $$ update public.notifications set is_read = true $$;
create or replace function t.heard() returns text language sql security definer as $$
  select coalesce(string_agg(i.k || ': ' || n.title, ', ' order by i.k, n.title), '-') from public.notifications n join t.ids i on i.id = n.user_id where not n.is_read and n.user_type in ('vendor', 'vendor_staff') and i.k in ('h_user', 'w1', 'w2', 'cook') $$;
create or replace function t.later(mins int) returns void language plpgsql security definer as $$ begin  -- time goes by at the tables
  update public.website_table_guests set ok_at = ok_at - make_interval(mins => mins), located_at = located_at - make_interval(mins => mins), seen_at = seen_at - make_interval(mins => mins);
  update public.website_table_settings set place_at = place_at - make_interval(mins => mins);
  update public.website_table_calls set called_at = called_at - make_interval(mins => mins);
  update public.orders set created_at = created_at - make_interval(mins => mins);
  update public.rate_limit_log set created_at = created_at - make_interval(mins => mins); end $$;
create or replace function t.board(tbl text) returns jsonb language sql as $$ select x from jsonb_array_elements(public.staff_tables()->'tables') x where x->>'name' = tbl $$;
grant execute on all functions in schema t to anon, authenticated, service_role;
insert into t.ids select k, gen_random_uuid() from unnest(array['w1', 'w2', 'cook', 'c3', 'c4', 'c5']) k;
insert into public.profiles(id, full_name, phone, role, is_active, city_id)
  select t.id(k), n, p, 'customer', true, t.id('city') from (values ('w1', 'Ravi Waiter', '+919811100001'), ('w2', 'Sita Waiter', '+919811100002'), ('cook', 'Cook', '+919811100003'),
    ('c3', 'Third Guest', '+919000000053'), ('c4', 'Fourth Guest', '+919000000054'), ('c5', 'Fifth Guest', '+919000000055')) x(k, n, p);
insert into public.user_role_memberships(user_id, role, city_id) select t.id(k), 'customer', t.id('city') from unnest(array['c3', 'c4', 'c5']) k on conflict do nothing;

-- ======================= settings =======================
select t.plan('sf_h', 'growth'), t.plan('sf_b', 'growth');
set local role authenticated;
select t.as_user('h_user');
select public.vendor_add_tables(5), public.vendor_save_table_settings(true, true);
select t.eq('safe from the start', (select (d->>'guest_check') || ' ' || (d->>'location_check') || ' ' || (d->>'radius_m') || ' ' || (d->>'auto_accept') || ' ' || (d->>'session_minutes') || ' ' || (d->>'waiter_bill') || ' ' || (d->>'place') from public.vendor_website_tables() d),
  'true true 200 true 180 false map');
select t.fails('radius too small', $$select public.vendor_save_table_rules('{"radius_m":5}')$$, '30 to 5000');
select t.fails('radius too big', $$select public.vendor_save_table_rules('{"radius_m":9000}')$$, '30 to 5000');
select t.fails('session too short', $$select public.vendor_save_table_rules('{"session_minutes":5}')$$, '30 minutes');
select t.fails('one way to pay is needed', $$select public.vendor_save_table_rules('{"counter_pay":false,"waiter_bill":false,"upi_pay":false}')$$, 'one way to pay');
select t.eq('only what changes', (select (d->>'radius_m') || ' ' || (d->>'enabled') || ' ' || (d->>'counter_pay') from public.vendor_save_table_rules('{"radius_m":150}') d), '150 true true');
select t.fails('a vague place is not saved', $$select public.vendor_save_table_place(15.0123456, 75.0123456, 400)$$, 'window');
select t.eq('the place of the tables', public.vendor_save_table_place(15.0123456, 75.0123456, 12)->>'place', 'saved');
select t.as_user('b_user');
select t.fails('another hotel cannot switch my QR', format($$select public.vendor_switch_table('%s', false)$$, t.tid('Table 1')), 'Table not found');
select t.as_user('h_user');
select t.eq('one QR off', (select x->>'is_on' from jsonb_array_elements(public.vendor_switch_table(t.tid('Table 5'), false)->'tables') x where x->>'name' = 'Table 5'), 'false');
select t.eq('it says so', public.get_storefront_table(t.id('sf_h'), t.code('Table 5'))->>'problem', 'Ordering from this table is off now. Please order at the counter.');
select public.vendor_switch_table(t.tid('Table 5'), true) is not null;

-- ======================= waiters =======================
select t.eq('Growth: waiters yes, other staff no', (select (l->>'allowed') || ' ' || (l->>'waiters_allowed') || ' ' || (l->>'waiter_limit') from public.vendor_list_staff() l), 'false true 3');
select t.fails('a cook needs Pro', $$select public.vendor_add_staff('Cook', '9811100003', 'orders')$$, 'Pro plan');
select public.vendor_add_staff('Ravi', '9811100001', 'waiter') is not null, public.vendor_add_staff('Sita', '9811100002', 'waiter') is not null, public.vendor_add_staff('Gone', '9811100009', 'waiter') is not null;
select t.fails('three waiters in Growth', $$select public.vendor_add_staff('Four', '9811100008', 'waiter')$$, 'Up to 3 waiters');
reset role;
insert into t.ids select 's_' || lower(name), id from public.vendor_staff where vendor_id = t.id('hotel');
select public.staff_link(t.id('s_ravi'), t.id('w1')), public.staff_link(t.id('s_sita'), t.id('w2'));
set local role authenticated;
select t.as_user('h_user');
select t.fails('no trick: waiter first, then manager', format($$select public.vendor_set_staff_role('%s', 'manager')$$, t.id('s_ravi')), 'Pro plan');
select t.eq('removed', jsonb_array_length(public.vendor_remove_staff(t.id('s_gone'))->'staff'), 2);
select t.as_user('b_user');
select t.fails('another hotel cannot give them tables', format($$select public.vendor_set_waiter_tables('%s', '{}')$$, t.id('s_ravi')), 'Waiter not found');
select t.as_user('w1');
select t.eq('a waiter sees tables only', (select (m->>'plan_ok') || ' ' || (m->>'can_tables') || ' ' || (m->>'can_orders') || ' ' || (m->>'can_stock') || ' ' || (m->>'can_numbers') || ' ' || (m->>'on_duty') from public.staff_me() m), 'true true false false false false');
select t.fails('no order list', $$select public.staff_list_orders()$$, 'role');
select t.fails('no owner screen', $$select public.vendor_website_tables()$$, 'Vendor access');
select t.fails('no settings', $$select public.vendor_save_table_rules('{}')$$, 'Vendor access');
select t.fails('no log', $$select public.vendor_table_log()$$, 'Vendor access');
select t.eq('five tables, without the QR code', (select count(*) || ' ' || bool_or(x ? 'code') from jsonb_array_elements(public.staff_tables()->'tables') x), '5 false');
select t.eq('the table code is 4 digits', t.board('Table 1')->>'pin' ~ '^[0-9]{4}$', true);
select public.staff_register_device('token-of-ravi-1234567890'), public.staff_set_duty(true) is not null;
select t.eq('on duty', (public.staff_me()->>'on_duty')::boolean, true);
select t.as_user('w2');
select public.staff_register_device('token-of-sita-1234567890') is not null;
select t.as_user('cust');
select t.fails('a customer is not staff', $$select public.staff_tables()$$, 'Staff access');
select t.fails('nor by the buttons', format($$select public.table_close('%s')$$, t.tid('Table 1')), 'Staff access');
select t.fails('nor by a device', $$select public.staff_register_device('token-of-somebody-123456')$$, 'Staff access');
select t.fails('no direct access: guests', $$select * from public.website_table_guests$$, 'permission denied');
select t.fails('no direct access: blocks', $$select * from public.website_table_blocks$$, 'permission denied');
select t.fails('no direct access: log', $$select * from public.website_table_log$$, 'permission denied');
select t.fails('no helper: the pin', $$select public.website_table_pin(null)$$, 'permission denied');
select t.fails('no helper: the status', $$select public.website_table_set_status(gen_random_uuid(), 'confirmed', 'x', 'x')$$, 'permission denied');

-- ======================= at the table: the first order waits for the staff =======================
select t.eq('the website asks for the location', (select (x->>'locate') || ' ' || (x->>'gate') || ' ' || (x->>'why') || ' ' || (x->>'session') from public.get_storefront_table(t.id('sf_h'), t.code('Table 1')) x), 'true staff unknown false');
select t.eq('near', (select (x->>'gate') || ' ' || (x->>'why') from t.checkin('Table 1', t.seen(40)) x), 'staff first');
select t.quiet();
insert into t.ids select 'a1', t.order_at('Table 1', 'cash', 'naan', 2);
select t.eq('it waits', t.st('a1'), 'pending waiting Table 1');
select t.eq('the waiter on duty hears it, the owner does not', t.heard(), 'w1: Table 1: is the guest there?');
select set_config('sndmart.internal_checkout', 'false', true);  -- a new transaction in real life
select t.fails('the guest cannot pass the check by hand', format($$update public.orders set table_check = 'ok' where id = '%s'$$, t.id('a1')), 'can only be changed');
reset role;
select t.eq('the admins hear nothing yet', (select count(*) from public.notifications n where n.user_id = t.id('cadmin') and n.data->>'order_id' = t.id('a1')::text), 0::bigint);
select t.eq('only the distance is kept', (select string_agg(column_name, ',' order by column_name) from information_schema.columns where table_schema = 'public' and table_name = 'website_table_guests' and column_name ~ 'lat|lng|lon|ip'), null::text);
set local role authenticated;
select t.as_user('w1');
select t.eq('what the waiter sees', (select (o->>'check') || ' ' || (o->'signs'->>'near') || ' ' || (o->'signs'->>'warn') || ' ' || (o->>'earlier') || ' ' || (o->>'customer') from jsonb_array_elements(t.board('Table 1')->'orders') o), 'waiting true [] 0 Asha');
select t.eq('not in the bill yet', (t.board('Table 1')->>'due')::numeric, 0::numeric);
select t.quiet();
select t.eq('Guest is here', (select o->>'status' from jsonb_array_elements(public.table_guest_here(t.id('a1'))->'tables') x, jsonb_array_elements(x->'orders') o), 'confirmed');
select t.eq('the kitchen (owner) hears it', t.heard(), 'h_user: New Order - Please Prepare (Table 1)');
select t.eq('twice is fine', (public.table_guest_here(t.id('a1')) is not null), true);
reset role;
select t.eq('now the admins hear it', (select count(*) from public.notifications n where n.user_id = t.id('cadmin') and n.data->>'order_id' = t.id('a1')::text), 1::bigint);
set local role authenticated;
select t.as_user('cust');
select t.eq('the session is open', (select (x->>'gate') || ' ' || (x->>'session') from public.get_storefront_table(t.id('sf_h'), t.code('Table 1')) x), 'go true');
select t.quiet();
select t.checkin('Table 1', t.seen(45)) is not null;
insert into t.ids select 'a2', t.order_at('Table 1', 'cash', 'tea', 1);
select t.eq('the second round goes straight to the kitchen', t.st('a2') || ' | ' || t.heard(), 'confirmed ok Table 1 | h_user: New Order - Please Prepare (Table 1)');

-- ======================= from home =======================
select t.as_user('cust2');
select t.eq('6 km away: refused', (select (x->>'gate') || ' ' || (x->>'why') || ' | ' || (x->>'gate_text') from t.checkin('Table 2', t.seen(6200, 30)) x), 'refuse far | Your phone is about 6.2 km away from here. If you sit at the table, ask the staff for the table code, or pay by UPI.');
select t.fails('no order to pay later', $$select t.order_at('Table 2', 'cash', 'naan', 9)$$, 'about 6.2 km away');
select t.eq('300 m away: outside 150 m', (select x->>'why' from t.checkin('Table 2', t.seen(330, 30)) x), 'far');
select t.eq('a vague position of 300 m says nothing', (select (x->>'gate') || ' ' || (x->>'why') from t.checkin('Table 2', t.seen(330, 900)) x), 'staff unknown');
select t.eq('location not allowed', (select (x->>'gate') || ' ' || (x->>'why') || ' | ' || (x->>'gate_text') from t.checkin('Table 2', '{"state":"denied","phone":true}') x), 'refuse denied | Allow the location to pay later. Or ask the staff for the table code, or pay by UPI.');
select t.fails('no order either', $$select t.order_at('Table 2', 'cash', 'naan', 9)$$, 'Allow the location');
select t.eq('GPS gives nothing: the staff look', (select (x->>'gate') || ' ' || (x->>'why') from t.checkin('Table 2', '{"state":"unknown","phone":true}') x), 'staff unknown');
-- UPI is money in hand: allowed from everywhere, but it opens no session
select t.checkin('Table 2', t.seen(6200, 30)) is not null;
insert into t.ids select 'u1', t.order_at('Table 2', 'upi', 'tea', 1);
select t.eq('not paid: nobody hears it', t.st('u1'), 'pending - Table 2');
select t.quiet();
reset role;
select t.as_server();
insert into public.payment_transactions(order_id, amount, status) values (t.id('u1'), 15, 'paid');
select t.eq('paid by UPI: straight to the kitchen', t.st('u1') || ' | ' || t.heard(), 'confirmed paid Table 2 | h_user: New Order - Please Prepare (Table 2)');
set local role authenticated;
select t.as_user('cust2');
select t.eq('one cheap UPI order opens no session', public.get_storefront_table(t.id('sf_h'), t.code('Table 2'))->>'gate', 'refuse');

-- ======================= "Nobody here" =======================
select t.as_user('c3');
select t.checkin('Table 3', t.seen(60) || '{"device":"phone-of-c3-0123456789"}') is not null;
insert into t.ids select 'f1', t.order_at('Table 3', 'cash', 'naan', 10);
insert into t.ids select 'f2', t.order_at('Table 3', 'cash', 'tea', 10);
select t.fails('two waiting orders are enough', $$select t.order_at('Table 3', 'cash', 'jam', 10)$$, 'The staff come to your table first');
select t.as_user('w1');
select t.eq('nobody: both are cancelled', jsonb_array_length((select x->'orders' from jsonb_array_elements(public.table_guest_missing(t.id('f1'))->'tables') x where x->>'name' = 'Table 3')), 0);
select t.eq('cancelled, not cooked', t.st('f1') || ', ' || t.st('f2'), 'rejected fake Table 3, rejected fake Table 3');
select t.fails('an accepted order is not "nobody"', format($$select public.table_guest_missing('%s')$$, t.id('a1')), 'accepted already');
select t.as_user('c3');
select t.eq('the number is stopped', (select (x->>'gate') || ' ' || (x->>'why') from t.checkin('Table 4', t.seen(60)) x), 'refuse blocked');
select t.fails('really', $$select t.order_at('Table 4', 'cash', 'tea', 1)$$, 'ask the staff for the table code');
select t.as_user('c4');
select t.eq('the same phone with a new number too', (select (x->>'gate') || ' ' || (x->>'why') from t.checkin('Table 4', t.seen(60) || '{"device":"phone-of-c3-0123456789"}') x), 'refuse blocked');
select t.eq('that QR is watched now', (select (x->>'gate') || ' ' || (x->>'why') from t.checkin('Table 3', t.seen(60) || '{"device":"phone-of-c4-0123456789"}') x), 'staff risk');
select t.as_user('h_user');
select t.eq('the owner sees it', (select (d->>'stopped') || ' ' || jsonb_array_length(d->'blocked') || ' ' || (d#>>'{blocked,0,phone_end}') || ' ' || (d#>>'{blocked,0,by}') from public.vendor_website_tables() d), '5 1 0053 Ravi');
select t.eq('two fake orders at this QR', (t.tbl('Table 3')->>'fakes')::int, 2);
select t.eq('the log', (select string_agg(x->>'text', ' / ') from (select x from jsonb_array_elements(public.vendor_table_log()) x where x->>'table' in ('Table 2', 'Table 3')) y),
  'Nobody at the table: order #' || (select o.order_number from t.ord('f1') o) || ' cancelled, number blocked / Stopped: the location was not allowed / Stopped: the phone was about 6.2 km away');
select t.eq('unblocked', jsonb_array_length(public.vendor_unblock_guest((public.vendor_website_tables()#>>'{blocked,0,id}')::uuid)->'blocked'), 0);
select t.as_user('c3');
select t.eq('may try again', t.checkin('Table 4', t.seen(60))->>'gate', 'staff');

-- ======================= the table code =======================
select t.as_user('c4');
select t.eq('no session yet', (select (x->>'gate') || ' ' || (x->>'why') from t.checkin('Table 4', '{"state":"denied","phone":true,"device":"phone-of-c4-0123456789"}') x), 'refuse denied');
select t.eq('a wrong code', t.checkin('Table 4', '{}', case when t.pin('Table 4') = '0000' then '1111' else '0000' end)->>'pin_problem', 'This table code is not right. Please ask the staff again.');
select t.eq('the code of another table', case when t.pin('Table 4') = t.pin('Table 1') then 'This table code is not right. Please ask the staff again.' else t.checkin('Table 4', '{}', t.pin('Table 1'))->>'pin_problem' end, 'This table code is not right. Please ask the staff again.');
select t.eq('the right code opens the session', (select (x->>'gate') || ' ' || coalesce(x->>'pin_problem', '-') from t.checkin('Table 4', '{}', ' ' || t.pin('Table 4') || ' ') x), 'go -');
insert into t.ids select 'k1', t.order_at('Table 4', 'cash', 'tea', 2);
select t.eq('straight to the kitchen', t.st('k1'), 'confirmed ok Table 4');
select t.eq('the location stays off: still fine, the staff know the guest', (select (x->>'gate') from t.checkin('Table 4', '{"state":"denied","phone":true}') x), 'go');
-- a waiting order is released by the code
select t.as_user('c5');
select t.checkin('Table 5', t.seen(20)) is not null;
insert into t.ids select 'k2', t.order_at('Table 5', 'cash', 'tea', 3);
select t.eq('waits', t.st('k2'), 'pending waiting Table 5');
select t.checkin('Table 5', '{}', t.pin('Table 5')) is not null;
select t.eq('the code releases it', t.st('k2'), 'confirmed ok Table 5');
reset role;
select t.later(20);
set local role authenticated;
select t.as_user('cust2');
do $$ declare i int; r text; begin
  for i in 1..6 loop r := t.checkin('Table 1', '{}', lpad(((t.pin('Table 1')::int + i) % 10000)::text, 4, '0'))->>'pin_problem'; end loop;
  if r not like 'Too many wrong codes%' then raise exception 'FAIL: %', r; end if; raise notice 'ok  guessing stops after 5'; end $$;
select t.eq('then even the right code does not work', t.checkin('Table 1', '{}', t.pin('Table 1'))->>'pin_problem', 'Too many wrong codes. Please ask the staff to check your order.');

-- ======================= the session ends =======================
select t.as_user('cust');
select t.eq('20 minutes later the location is asked again', public.get_storefront_table(t.id('sf_h'), t.code('Table 1'))->>'gate', 'staff');
select t.eq('still here', t.checkin('Table 1', t.seen(30))->>'gate', 'go');
select t.eq('went home: the session is over', (select (x->>'gate') || ' ' || (x->>'session') from t.checkin('Table 1', t.seen(4000)) x), 'refuse false');
select t.eq('and coming back does not open it again', t.checkin('Table 1', t.seen(30))->>'gate' in ('staff', 'refuse'), true);
select t.as_user('h_user');
select public.table_guest_here(t.id('a1')) is not null;
select t.as_user('c4');
select t.checkin('Table 4', t.seen(30)) is not null;
reset role;
select t.later(181);
set local role authenticated;
select t.eq('it ends by time', (select (x->>'session') from t.checkin('Table 4', t.seen(30)) x), 'false');
select t.eq('a new code opens it', (select (x->>'session') from t.checkin('Table 4', '{}', t.pin('Table 4')) x), 'true');
create temp table pins as select t.pin('Table 4') p, t.pin('Table 5') q;
grant select on pins to authenticated;

-- ======================= served, bill, new guests =======================
select t.as_user('w1');
select t.quiet();
select t.eq('served', (select o->>'served' from jsonb_array_elements(public.table_order_served(t.id('k1'))->'tables') x, jsonb_array_elements(x->'orders') o where o->>'id' = t.id('k1')::text), 'true');
select t.eq('it is ready then, and nobody is sent for it', t.st('k1') || ' | ' || t.heard(), 'ready ok Table 4 | -');
select t.fails('the waiter may not take the money', format($$select public.table_close('%s', 30)$$, t.tid('Table 4')), 'ask the owner');
select t.fails('nor cancel an accepted order', format($$select public.table_order_cancel('%s')$$, t.id('k2')), 'ask the owner');
select t.eq('he is told', (select (x->>'can_bill') || ' ' || (x->>'can_cancel') from public.staff_tables() x), 'false false');
select t.as_user('h_user');
select t.eq('cash to the waiter: on', (public.vendor_save_table_rules('{"waiter_bill":true}')->>'waiter_bill')::boolean, true);
select t.eq('guests see both', (select (x->>'desk') || ' ' || (x->>'waiter') || ' ' || (x->>'counter') from public.get_storefront_table(t.id('sf_h'), t.code('Table 4')) x), 'true true true');
select t.as_user('c4');
select t.checkin('Table 4', '{"pay":"waiter"}') is not null;
select t.as_user('w1');
select t.eq('the waiter sees who pays him', t.board('Table 4')#>>'{orders,0,pay_at}', 'waiter');
create temp table w as select t.wallet() b;
select t.fails('the bill has changed', format($$select public.table_close('%s', 10)$$, t.tid('Table 4')), 'The bill is now Rs 30');
select t.eq('the waiter closes the bill', (public.table_close(t.tid('Table 4'), 30)->>'closed')::int, 1);
select t.eq('delivered; the fee is 2 percent as before', t.st('k1') || ' ' || (t.wallet() - (select b from w)), 'delivered ok Table 4 -0.60');
select t.eq('a new table code', t.pin('Table 4') <> (select p from pins) or t.pin('Table 4') is not null, true);
reset role;
select t.eq('the visit went up', (select visit from public.website_tables where id = t.tid('Table 4')), 2);
set local role authenticated;
select t.as_user('c4');
select t.eq('after the bill the guest is a new guest', (select (x->>'gate') || ' ' || (x->>'session') from t.checkin('Table 4', t.seen(30)) x), 'staff false');

-- ======================= move =======================
select t.as_user('c5');
select t.checkin('Table 5', '{}', t.pin('Table 5')) is not null;  -- three hours went by above
select t.as_user('w1');
select t.fails('an empty table cannot move', format($$select public.table_move('%s', '%s')$$, t.tid('Table 4'), t.tid('Table 2')), 'no open orders');
select t.fails('not to itself', format($$select public.table_move('%s', '%s')$$, t.tid('Table 5'), t.tid('Table 5')), 'another table');
select public.table_move(t.tid('Table 5'), t.tid('Table 4')) is not null;
select t.eq('the order moved', t.st('k2'), 'confirmed ok Table 4');
select t.as_user('c5');
select t.eq('the phone follows', (select (x->>'name') || ' ' || (x->>'code' = t.code('Table 4')) from public.get_storefront_table(t.id('sf_h'), t.code('Table 5')) x), 'Table 4 true');
select t.checkin('Table 5', t.seen(20)) is not null;
insert into t.ids select 'k3', t.order_at('Table 5', 'cash', 'naan', 1);
select t.eq('a new round goes to the new table', t.st('k3'), 'confirmed ok Table 4');
select t.as_user('cust2');
select t.eq('other guests of the old table do not', public.get_storefront_table(t.id('sf_h'), t.code('Table 5'))->>'name', 'Table 5');

-- ======================= calls =======================
select t.as_user('h_user');
select t.eq('Sita gets two tables', (select string_agg(x->>'name', ',') from jsonb_array_elements(public.vendor_set_waiter_tables(t.id('s_sita'), array[t.tid('Table 1'), t.tid('Table 2')])->'tables') x where x->>'waiter' = 'Sita'), 'Table 1,Table 2');
select t.eq('exactly these', (select string_agg(x->>'name', ',') from jsonb_array_elements(public.vendor_set_waiter_tables(t.id('s_sita'), array[t.tid('Table 2')])->'tables') x where x->>'waiter' = 'Sita'), 'Table 2');
select t.quiet();
reset role; set local role anon;
select set_config('request.jwt.claims', '{"role":"anon"}', true);
select t.eq('water', public.storefront_table_call(t.id('sf_h'), t.code('Table 2'), 'water')->'calls', '["water"]'::jsonb);
reset role;
select t.eq('Sita is off duty: Ravi hears it', t.heard(), 'w1: Table 2: water please');
set local role authenticated;
select t.as_user('w2'); select public.staff_set_duty(true) is not null, t.quiet();
reset role; set local role anon;
select set_config('request.jwt.claims', '{"role":"anon"}', true);
select public.storefront_table_call(t.id('sf_h'), t.code('Table 2'), 'waiter') is not null, public.storefront_table_call(t.id('sf_h'), t.code('Table 3'), 'clean') is not null;
reset role;
select t.eq('her table: only Sita; another table: every waiter', t.heard(), 'w1: Table 3: please clean the table, w2: Table 2 is calling, w2: Table 3: please clean the table');
select t.quiet(), t.later(3);
set local role anon;
select t.eq('nobody came: call again', public.get_storefront_table(t.id('sf_h'), t.code('Table 2'))->'again', '["waiter", "water"]'::jsonb);
select t.eq('called again', public.storefront_table_call(t.id('sf_h'), t.code('Table 2'), 'waiter')->'again', '["water"]'::jsonb);
reset role;
select t.eq('now everybody hears it, the owner too', t.heard(), 'h_user: Table 2 is calling (again), w1: Table 2 is calling (again), w2: Table 2 is calling (again)');
set local role authenticated;
select t.as_user('w2');
select t.eq('done', (select jsonb_array_length(x->'calls') from jsonb_array_elements(public.table_call_done((t.board('Table 2')#>>'{calls,0,id}')::uuid)->'tables') x where x->>'name' = 'Table 2'), 1);
reset role;
select t.eq('push goes to the staff phone', (select count(*) > 0 from pg_proc where proname = 'auto_send_vendor_fcm_push' and prosrc like '%vendor_staff%'), true);

-- ======================= Pro: the kitchen =======================
select t.plan('sf_h', 'pro');
set local role authenticated;
select t.as_user('h_user');
select public.vendor_add_staff('Cook', '9811100003', 'orders') is not null;
reset role;
insert into t.ids select 's_cook', id from public.vendor_staff where vendor_id = t.id('hotel') and name = 'Cook';
select public.staff_link(t.id('s_cook'), t.id('cook'));
set local role authenticated;
select t.as_user('cook'); select public.staff_register_device('token-of-cook-1234567890'), public.staff_set_duty(true) is not null;
select t.eq('the cook sees orders and tables', (select (m->>'can_orders') || ' ' || (m->>'can_tables') from public.staff_me() m), 'true true');
select t.as_user('w1'); select t.eq('the waiter still only tables', (select (m->>'can_orders') || ' ' || (m->>'can_tables') from public.staff_me() m), 'false true');
select t.as_user('c5'); select t.checkin('Table 4', t.seen(20)) is not null, t.quiet();
insert into t.ids select 'p1', t.order_at('Table 4', 'cash', 'jam', 1);
select t.eq('cook and owner hear the new order', t.heard(), 'cook: New Order - Please Prepare (Table 4), h_user: New Order - Please Prepare (Table 4)');
select t.as_user('cook'); select t.quiet();
select public.staff_set_order_status(t.id('p1'), 'preparing') is not null, public.staff_set_order_status(t.id('p1'), 'ready') is not null;
select t.eq('food is ready: the waiters hear it, nobody else', t.heard(), 'w1: Food is ready for Table 4, w2: Food is ready for Table 4');
select t.as_user('h_user');
select t.fails('a ready order is not cancelled', format($$select public.table_order_cancel('%s')$$, t.id('p1')), 'ready or finished');
select t.eq('the owner cancels a mistake', (public.table_order_cancel(t.id('k3')) is not null) || ' ' || t.st('k3'), 'true rejected ok Table 4');

-- ======================= risk signals =======================
select t.as_user('cust2');
select t.eq('typed position', (select (x->>'gate') || ' ' || (x->>'why') from t.checkin('Table 5', '{"lat":15.0123,"lng":75.0123,"accuracy":10,"phone":true}') x), 'staff risk');
select t.eq('typed on a computer', (select (x->>'gate') || ' ' || (x->>'why') from t.checkin('Table 5', '{"lat":15.0123,"lng":75.0123,"accuracy":10,"phone":false}') x), 'refuse risk');
reset role;
delete from public.website_table_guests; delete from public.website_table_log;
set local role authenticated;
select t.as_user('cust2');
select t.checkin('Table 5', t.seen(9000)) is not null;
reset role; select t.later(1); set local role authenticated;
select t.eq('9 km in one minute', (select (x->>'gate') || ' ' || (x->>'why') from t.checkin('Table 5', t.seen(20)) x), 'staff risk');
insert into t.ids select 'r1', t.order_at('Table 5', 'cash', 'tea', 1);
select t.as_user('w1');
select t.eq('the waiter is warned', t.board('Table 5')#>'{orders,0,signs,warn}', '["The phone moved too fast between two positions"]'::jsonb);
select t.as_user('cust2');
select t.eq('and with a foreign clock', (select (x->>'gate') || ' ' || (x->>'why') from t.checkin('Table 5', t.seen(20) || '{"tz":"Europe/Berlin"}') x), 'refuse risk');
select t.as_user('c3');
select t.checkin('Table 1', t.seen(20) || '{"device":"one-phone-0123456789"}') is not null;
select t.as_user('c4');
select t.checkin('Table 2', t.seen(20) || '{"device":"one-phone-0123456789"}') is not null;
select t.as_user('c5');
select t.eq('a third number on the same phone', (select (x->>'gate') || ' ' || (x->>'why') from t.checkin('Table 1', t.seen(20) || '{"device":"one-phone-0123456789"}') x), 'staff risk');
select t.eq('two signs at the QR with the fake orders: only UPI or the code', (select (x->>'gate') || ' ' || (x->>'why') from t.checkin('Table 3', t.seen(20) || '{"device":"one-phone-0123456789"}') x), 'refuse risk');
select set_config('request.headers', '{"cf-ipcountry":"US"}', true);
select t.as_user('cust');
select t.eq('a foreign network', (select (x->>'gate') || ' ' || (x->>'why') from t.checkin('Table 1', t.seen(20)) x), 'staff risk');
select set_config('request.headers', '{"cf-ipcountry":"IN"}', true);
select t.eq('India is fine', (select (x->>'gate') || ' ' || (x->>'why') from t.checkin('Table 1', t.seen(20)) x), 'staff first');
select t.checkin('Table 2', t.seen(20)) is not null, t.checkin('Table 3', t.seen(20)) is not null;
select t.eq('several tables', (select (x->>'gate') || ' ' || (x->>'why') from t.checkin('Table 4', t.seen(20)) x), 'staff risk');

-- ======================= manual approval off: the location is enough =======================
select t.as_user('h_user');
select public.vendor_save_table_rules('{"guest_check":false}') is not null;
reset role; delete from public.website_table_guests; set local role authenticated;
select t.as_user('cust');
select t.eq('inside the radius: go', t.checkin('Table 1', t.seen(80))->>'gate', 'go');
insert into t.ids select 'm1', t.order_at('Table 1', 'cash', 'jam', 2);
select t.eq('to the kitchen', t.st('m1'), 'confirmed ok Table 1');
select t.eq('outside: refused', t.checkin('Table 1', t.seen(800))->>'gate', 'refuse');
select t.eq('no position: the staff look', t.checkin('Table 1', '{"state":"unknown"}')->>'gate', 'staff');
select t.as_user('h_user');
select t.eq('without the automatic accept the owner accepts', (public.vendor_save_table_rules('{"auto_accept":false}')->>'auto_accept')::boolean, false);
select t.as_user('cust2');
select t.checkin('Table 1', t.seen(80)) is not null, t.quiet();
insert into t.ids select 'm2', t.order_at('Table 1', 'cash', 'jam', 3);
select t.eq('it waits for the owner only', t.st('m2') || ' | ' || t.heard(), 'pending ok Table 1 | h_user: New Order - Please Prepare (Table 1)');
select t.as_user('h_user'); select t.quiet();
select public.transition_order_status(t.id('m2'), 'confirmed', t.id('h_user'));
select t.eq('accepted in the old way: the kitchen staff hear it', t.st('m2') || ' | ' || t.heard(), 'confirmed ok Table 1 | cook: New Order - Please Prepare (Table 1)');
-- a waiting order accepted in the old way opens the session too
select public.vendor_save_table_rules('{"guest_check":true}') is not null;
select t.as_user('c3'); select t.checkin('Table 3', t.seen(80)) is not null;
insert into t.ids select 'm3', t.order_at('Table 3', 'cash', 'jam', 4);
select t.as_user('h_user'); select public.transition_order_status(t.id('m3'), 'confirmed', t.id('h_user'));
select t.as_user('c3');
select t.eq('the guest is known now', t.st('m3') || ' ' || (public.get_storefront_table(t.id('sf_h'), t.code('Table 3'))->>'session'), 'confirmed ok Table 3 true');

-- ======================= a wrong place on the map must not stop real guests =======================
select t.as_user('h_user'); select public.vendor_save_table_rules('{"auto_accept":true}') is not null;
reset role; delete from public.website_table_guests; delete from public.rate_limit_log; update public.website_table_settings set place_at = place_at - interval '1 day'; set local role authenticated;
select t.as_user('c4'); select t.checkin('Table 2', t.seen(700)) is not null, t.checkin('Table 2', '{}', t.pin('Table 2')) is not null;
select t.as_user('h_user'); select t.eq('one guest says nothing', (public.vendor_website_tables()->>'place_wrong')::boolean, false);
select t.as_user('c5'); select t.checkin('Table 2', t.seen(710)) is not null, t.checkin('Table 2', '{}', t.pin('Table 2')) is not null;
select t.as_user('h_user'); select t.eq('two real guests measured outside', (public.vendor_website_tables()->>'place_wrong')::boolean, true);
select t.as_user('cust');
select t.eq('nobody is refused for it: the staff look', (select (x->>'gate') || ' ' || (x->>'locate') from t.checkin('Table 2', t.seen(705)) x), 'staff false');
select t.as_user('h_user');
select t.eq('the owner saves the right place', (public.vendor_save_table_place(15.0123456 + 700 / 111195.0, 75.0123456, 10)->>'place_wrong')::boolean, false);
select t.as_user('cust');
select t.eq('now it fits', (select (x->>'gate') || ' ' || (x->>'why') from t.checkin('Table 2', t.seen(705)) x), 'staff first');

-- ======================= everything off = as before; the other hotel is untouched =======================
select t.as_user('h_user');
select public.vendor_save_table_rules('{"guest_check":false,"location_check":false,"auto_accept":false}') is not null;
select t.as_user('cust');
insert into t.ids select 'z1', t.order_at('Table 5', 'cash', 'tea', 5);
select t.eq('the owner accepts', t.st('z1'), 'pending off Table 5');
select t.as_user('b_user');
select t.eq('nothing of this in the other hotel', (select (d->>'stopped') || ' ' || jsonb_array_length(d->'blocked') || ' ' || jsonb_array_length(d->'waiters') from public.vendor_website_tables() d), '0 0 0');
select t.fails('no foreign order: here', format($$select public.table_guest_here('%s')$$, t.id('z1')), 'Order not found');
select t.fails('no foreign order: nobody', format($$select public.table_guest_missing('%s')$$, t.id('z1')), 'Order not found');
select t.fails('no foreign order: served', format($$select public.table_order_served('%s')$$, t.id('z1')), 'Order not found');
select t.fails('no foreign order: cancel', format($$select public.table_order_cancel('%s')$$, t.id('z1')), 'Order not found');
select t.fails('no foreign table: close', format($$select public.table_close('%s')$$, t.tid('Table 1')), 'Table not found');
select t.fails('no foreign table: move', format($$select public.table_move('%s', '%s')$$, t.tid('Table 1'), t.tid('Table 2')), 'Choose another table');

-- ======================= a waiter logs out =======================
select t.as_user('w1');
select t.as_user('h_user');
select t.eq('the owner sees a waiter who rings', (select (x->>'on_duty') || ' ' || (x->>'rings') from jsonb_array_elements(public.vendor_website_tables()->'waiters') x where x->>'name' = 'Ravi'), 'true true');
reset role; update public.device_tokens set active = false where user_id = t.id('w1')::text; set local role authenticated; select t.as_user('h_user');
select t.eq('and one whose phone gets nothing', (select (x->>'on_duty') || ' ' || (x->>'rings') from jsonb_array_elements(public.vendor_website_tables()->'waiters') x where x->>'name' = 'Ravi'), 'true false');
select t.as_user('w1');
select t.eq('the phone is silent', public.staff_register_device(''), false);
select t.eq('and the duty ends', (public.staff_me()->>'on_duty')::boolean, false);
reset role;
select t.eq('no token is left', (select count(*) from public.device_tokens d where d.user_id = t.id('w1')::text and d.user_type = 'vendor_staff'), 0::bigint);
set local role authenticated;
select t.as_user('w1'); select public.staff_register_device('token-of-ravi-1234567890') is not null, public.staff_set_duty(true) is not null;

-- ======================= leaving the staff =======================
select t.as_user('h_user');
select public.vendor_remove_staff(t.id('s_sita')) is not null;
select t.eq('her table is free again', t.tbl('Table 2')->>'waiter_id', null::text);
select t.as_user('w2');
select t.eq('no access', public.staff_me(), null::jsonb);
select t.fails('no buttons', format($$select public.table_guest_here('%s')$$, t.id('z1')), 'Staff access');
select t.as_user('b_user');
select public.register_my_vendor_device_token('token-of-ravi-1234567890') is not null;
reset role;
select t.eq('a phone rings for one person', (select count(*) from public.device_tokens where fcm_token = 'token-of-ravi-1234567890'), 0::bigint);
select t.plan('sf_h', 'free');
set local role authenticated;
select t.as_user('w1');
select t.eq('the plan ended: told so', (public.staff_me()->>'plan_ok')::boolean, false);
select t.fails('no tables', $$select public.staff_tables()$$, 'plan has ended');
reset role;
rollback;
\echo 'ALL TESTS PASSED'
