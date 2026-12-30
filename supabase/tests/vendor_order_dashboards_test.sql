-- Tests for 20261231160000_vendor_order_dashboards.sql (separate dashboards for table, website and app orders), with the list of 20261231170000_speed.sql.
-- Run on a database that has all website migrations applied (a branch or a local copy), NEVER on production:
--   psql "$BRANCH_DB_URL" -v ON_ERROR_STOP=1 -f supabase/tests/vendor_order_dashboards_test.sql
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
delete from public.product_variants where product_id = t.id('bir');
insert into t.ids select k, gen_random_uuid() from unnest(array['dosa', 'cola', 'salad']) k;
insert into public.products(id, vendor_id, name, price, stock_qty) values (t.id('dosa'), t.id('hotel'), 'Dosa', 40, 100), (t.id('cola'), t.id('hotel'), 'Cola box', 200, 100), (t.id('salad'), t.id('hotel'), 'Salad', 15, 100);

-- ======================= helpers of this file =======================
create or replace function t.today() returns date language sql as $$ select (now() at time zone 'Asia/Kolkata')::date $$;
create or replace function t.dash(k text, a int default 0, b int default 0) returns jsonb language sql as $$ select public.vendor_order_dashboard(k, t.today() - a, t.today() - b) $$;
create or replace function t.money(d jsonb) returns text language sql as $$
  select format('orders %s, all %s = upi %s + cash %s + cash due %s + upi due %s', d->>'orders', trim_scale((d->>'amount')::numeric), trim_scale((d->>'upi')::numeric), trim_scale((d->>'cash')::numeric), trim_scale((d->>'cash_due')::numeric), trim_scale((d->>'upi_due')::numeric)) $$;
create or replace function t.row_of(k text, n text, a int default 0, b int default 0) returns jsonb language sql as $$
  select x from jsonb_array_elements(public.vendor_order_dashboard_list(k, t.today() - a, t.today() - b)->'rows') x where (x->>'id')::uuid = t.id(n) $$;
create or replace function t.rows(k text, f text, q text default null) returns text language sql as $$
  select coalesce(string_agg(i.k, ' ' order by i.k), '-') from jsonb_array_elements(public.vendor_order_dashboard_list(k, t.today(), t.today(), f, q)->'rows') x join t.ids i on i.id = (x->>'id')::uuid $$;
create or replace function t.step(k text, s text) returns void language plpgsql security definer as $$ begin
  perform set_config('sndmart.internal_checkout', 'true', true); update public.orders set status = s::public.order_status where id = t.id(k); end $$;
create or replace function t.paid(k text, ref text) returns void language plpgsql security definer as $$ declare o public.orders; begin
  select * into o from public.orders where id = t.id(k); perform set_config('sndmart.internal_checkout', 'true', true);
  insert into public.payment_transactions(order_id, amount, status) values (o.id, o.total_amount, 'paid');
  insert into public.payments(order_id, method, status, amount, transaction_id, provider, paid_at) values (o.id, 'upi', 'paid', o.total_amount, ref, 'razorpay', now())
    on conflict (order_id) do update set status = 'paid', amount = excluded.amount, transaction_id = excluded.transaction_id, paid_at = excluded.paid_at;
  update public.orders set payment_status = 'paid' where id = o.id; end $$;
create or replace function t.old(k text, days int) returns void language plpgsql security definer as $$ begin
  perform set_config('sndmart.internal_checkout', 'true', true); update public.orders set created_at = created_at - make_interval(days => days) where id = t.id(k); end $$;
create or replace function t.at_table(tbl text, pay text, item text, q int) returns uuid language sql as $$
  select (public.checkout_website_order(p_storefront_id => t.id('sf_h'), p_address_id => null, p_payment_method => pay::public.payment_method, p_items => jsonb_build_array(t.item(item, q)), p_table => t.code(tbl))).id $$;
create or replace function t.online(pay text, item text, q int, pickup boolean) returns uuid language sql as $$
  select (public.checkout_website_order(p_storefront_id => t.id('sf_h'), p_address_id => case when pickup then null else t.id('addr') end, p_payment_method => pay::public.payment_method,
    p_items => jsonb_build_array(t.item(item, q)), p_fulfilment => case when pickup then 'pickup' else 'delivery' end)).id $$;
-- the page after o orders: each page goes on after the last order of the one before
create or replace function t.page(o int) returns jsonb language plpgsql as $$ declare d jsonb; v_at timestamptz; v_id uuid; begin
  for i in 0 .. o / 30 loop
    d := public.vendor_order_dashboard_list('app', t.today() - 40, t.today() - 40, 'all', null, v_at, v_id);
    v_at := (d#>>'{rows,-1,at}')::timestamptz; v_id := (d#>>'{rows,-1,id}')::uuid;
  end loop;
  return d; end $$;
create or replace function t.app(k text, v text, pay text, sub numeric, fee numeric, comm numeric) returns void language plpgsql security definer as $$ begin
  perform set_config('sndmart.internal_checkout', 'true', true);
  insert into t.ids values (k, gen_random_uuid());
  insert into public.orders(id, customer_id, vendor_id, address_id, city_id, status, payment_method, subtotal, delivery_fee, handling_fee, total_amount, commission_amount, vendor_amount, channel)
  values (t.id(k), t.id('cust'), t.id(v), t.id('addr'), t.id('city'), 'confirmed', pay::public.payment_method, sub, fee, 5, sub + fee + 5, comm, sub - comm, 'app');
  insert into public.order_items(order_id, vendor_id, product_name, quantity, unit_price, total_price) values (t.id(k), t.id(v), 'Item of ' || k, 1, sub, sub); end $$;
grant execute on all functions in schema t to anon, authenticated, service_role;

-- ======================= who may look =======================
set local role authenticated;
select t.as_user('cust');
select t.fails('a customer: no overview', $$select public.vendor_order_dashboards()$$, 'Vendor access');
select t.fails('a customer: no dashboard', $$select t.dash('app')$$, 'Vendor access');
select t.fails('a customer: no list', $$select public.vendor_order_dashboard_list('app', current_date, current_date)$$, 'Vendor access');
select t.fails('nobody calls the helper', $$select * from public.vendor_dashboard_orders(gen_random_uuid(), null, now(), now())$$, 'permission denied');
set local role anon;
select t.fails('not without a login: overview', $$select public.vendor_order_dashboards()$$, 'permission denied');
select t.fails('not without a login: dashboard', $$select public.vendor_order_dashboard('app', current_date, current_date)$$, 'permission denied');
select t.fails('not without a login: list', $$select public.vendor_order_dashboard_list('app', current_date, current_date)$$, 'permission denied');
set local role authenticated;
select t.as_user('h_user');
select t.fails('unknown dashboard', $$select t.dash('other')$$, 'Invalid dashboard');
select t.fails('unknown filter', $$select public.vendor_order_dashboard_list('app', current_date, current_date, 'x')$$, 'Invalid filter');
select t.fails('dates the wrong way round', $$select t.dash('app', 0, 2)$$, 'correct dates');
select t.fails('no dates', $$select public.vendor_order_dashboard('app', null, null)$$, 'correct dates');
select t.fails('more than a year', $$select t.dash('app', 400, 0)$$, '1 year');
select t.fails('more than a year: list', $$select public.vendor_order_dashboard_list('app', current_date - 400, current_date)$$, '1 year');
select t.eq('empty: all zero', t.money(t.dash('table')), 'orders 0, all 0 = upi 0 + cash 0 + cash due 0 + upi due 0');
select t.eq('empty: lists', (select (d->'by_day')::text || (d->'tables')::text || (d->'top_items')::text || (d->'earlier')::text from t.dash('table') d), '[][][]{"amount": 0, "orders": 0}');
select t.eq('a hotel has all three', (select (d->>'has_tables') || ' ' || (d->>'has_website') from public.vendor_order_dashboards() d), 'true true');
select t.as_user('k_user');
select t.eq('a kirana has no tables', (select (d->>'has_tables') || ' ' || (d->>'has_website') from public.vendor_order_dashboards() d), 'false true');

-- ======================= orders of all three kinds =======================
reset role; select t.plan('sf_h', 'growth');
set local role authenticated;
select t.as_user('h_user');
select public.vendor_save_website('{"pickup_enabled":true}') is not null, public.vendor_add_tables(4) is not null, public.vendor_save_table_settings(true, true) is not null, public.vendor_save_table_rules('{"guest_check":false,"location_check":false,"auto_accept":false}') is not null;
select t.as_user('cust');
insert into t.ids select 't1', t.at_table('Table 1', 'cash', 'naan', 2);   -- 80, cash, bill closed
insert into t.ids select 't2', t.at_table('Table 1', 'upi', 'bir', 1);     -- 200, paid by UPI
insert into t.ids select 't3', t.at_table('Table 2', 'cash', 'jam', 3);    -- 99.99, still eating
insert into t.ids select 't4', t.at_table('Table 2', 'upi', 'tea', 2);     -- 30, UPI not finished
select t.as_user('cust2');
insert into t.ids select 't5', t.at_table('Table 3', 'cash', 'tea', 1);    -- rejected
insert into t.ids select 't6', t.at_table('Table 3', 'cash', 'naan', 1);   -- 40, yesterday, paid
insert into t.ids select 't7', t.at_table('Table 4', 'cash', 'jam', 1);    -- 33.33, yesterday, never closed
select t.as_user('cust');
insert into t.ids select 'w1', t.online('cash', 'dosa', 3, false);         -- 120 + 30, delivered, cash
insert into t.ids select 'w2', t.online('upi', 'cola', 1, true);           -- 200, pickup, paid by UPI
insert into t.ids select 'w3', t.online('cash', 'salad', 4, false);        -- 60 + 30, on the way
reset role;
select t.paid('t2', 'pay_table2'), t.paid('w2', 'pay_web2');
select t.app('a1', 'hotel', 'cash', 200, 30, 30), t.app('a2', 'hotel', 'upi', 300, 0, 45), t.app('a3', 'hotel', 'cash', 100, 20, 15);
select t.paid('a2', 'pay_app2');
select t.old('t6', 1), t.old('t7', 1);
set local role authenticated;
select t.as_user('h_user');
select t.eq('before anybody accepts: tables', t.money(t.dash('table')), 'orders 5, all 424.99 = upi 200 + cash 0 + cash due 194.99 + upi due 30');
reset role;
select t.step(k, 'confirmed') from unnest(array['t1', 't2', 't3', 't6', 't7', 'w1', 'w2', 'w3']) k;
select t.step('t5', 'rejected');
create temp table w0 as select t.wallet() b; grant select on w0 to authenticated;
select t.step(k, s) from unnest(array['t1', 't2', 't6', 'w1', 'w2', 'a1', 'a2']) k, unnest(array['preparing', 'ready']) s;
select t.step(k, 'out_for_delivery') from unnest(array['w1', 'a1', 'a2']) k;
select t.step(k, 'delivered') from unnest(array['t1', 't2', 't6', 'w1', 'w2', 'a1', 'a2']) k;

-- ======================= three dashboards, each on its own =======================
set local role authenticated;
select t.as_user('h_user');
select t.eq('tables today', t.money(t.dash('table')), 'orders 4, all 409.99 = upi 200 + cash 80 + cash due 99.99 + upi due 30');
select t.eq('website today', t.money(t.dash('website')), 'orders 3, all 440 = upi 200 + cash 150 + cash due 90 + upi due 0');
select t.eq('app today', t.money(t.dash('app')), 'orders 3, all 665 = upi 305 + cash 235 + cash due 125 + upi due 0');
select t.eq('how many of each', (select format('%s delivered, %s open, %s cancelled, upi %s, cash %s, due %s + %s', d->>'delivered', d->>'open', d->>'cancelled', d->>'upi_orders', d->>'cash_orders', d->>'cash_due_orders', d->>'upi_due_orders') from t.dash('table') d),
  '2 delivered, 2 open, 1 cancelled, upi 1, cash 1, due 1 + 1');
select t.eq('yesterday', t.money(t.dash('table', 1, 1)), 'orders 2, all 73.33 = upi 0 + cash 40 + cash due 33.33 + upi due 0');
select t.eq('both days', t.money(t.dash('table', 1, 0)), 'orders 6, all 483.32 = upi 200 + cash 120 + cash due 133.32 + upi due 30');
select t.eq('today says what is open from before', (t.dash('table')->'earlier')::text, '{"amount": 33.33, "orders": 1}');
select t.eq('nothing before yesterday', (t.dash('table', 1, 0)->'earlier'->>'orders')::int, 0);
select t.eq('older than 92 days is left out', (select count(*) from public.vendor_order_dashboard('table', t.today() + 100, t.today() + 100) d where (d->'earlier'->>'orders')::int = 0), 1::bigint);
select t.eq('day by day adds up', (select string_agg(format('%s %s', x->>'orders', trim_scale((x->>'amount')::numeric)), ', ' order by x->>'day') from jsonb_array_elements(t.dash('table', 6, 0)->'by_day') x), '2 73.33, 4 409.99');
select t.eq('table by table', (select string_agg(format('%s: %s, %s, due %s', x->>'name', x->>'orders', trim_scale((x->>'amount')::numeric), trim_scale((x->>'pending')::numeric)), '; ') from jsonb_array_elements(t.dash('table')->'tables') x),
  'Table 1: 2, 280, due 0; Table 2: 2, 129.99, due 129.99');
select t.eq('no tables in the other two', (t.dash('website')->'tables')::text || (t.dash('app')->'tables')::text, '[][]');
select t.eq('best sellers', (select string_agg(format('%s %s', x->>'name', trim_scale((x->>'qty')::numeric)), ', ') from jsonb_array_elements(t.dash('table')->'top_items') x), 'Chicken Biryani 1, Gulab Jamun 3, Naan 2, Tea 2');
select t.eq('website: pickup and customers', (select (d->>'pickup_orders') || ' ' || (d->>'customers') from t.dash('website') d), '1 1');
select t.eq('own delivery: no rider has the cash', (t.dash('app')->>'cash_rider')::numeric, 0::numeric);
-- the wallet got exactly: earnings - cash the hotel took itself (all delivered orders, today and yesterday)
select t.eq('earnings match the wallet to the paisa', (select sum((d->>'earning')::numeric - (d->>'cash')::numeric) from (values (t.dash('table', 1, 0)), (t.dash('website', 1, 0)), (t.dash('app', 1, 0))) x(d)), t.wallet() - (select b from w0));
select t.eq('home: today', (select string_agg(format('%s %s/%s/%s', k, d->'today'->k->>'orders', trim_scale((d->'today'->k->>'amount')::numeric), trim_scale((d->'today'->k->>'pending')::numeric)), ' ' order by k) from public.vendor_order_dashboards() d, unnest(array['app', 'table', 'website']) k),
  'app 3/665/125 table 4/409.99/129.99 website 3/440/90');

-- ======================= the list behind it =======================
select t.eq('all table orders of today', t.rows('table', 'all'), 't1 t2 t3 t4 t5');
select t.eq('pending payment', t.rows('table', 'pending'), 't3 t4');
select t.eq('cash received', t.rows('table', 'cash'), 't1');
select t.eq('UPI paid', t.rows('table', 'upi'), 't2');
select t.eq('cancelled', t.rows('table', 'cancelled'), 't5');
select t.eq('website list', t.rows('website', 'all'), 'w1 w2 w3');
select t.eq('app list', t.rows('app', 'all'), 'a1 a2 a3');
select t.eq('search a table', t.rows('table', 'all', 'table 2'), 't3 t4');
select t.eq('search an order number', t.rows('table', 'all', '#' || (t.ord('t1')).order_number), 't1');
select t.eq('search a customer', t.rows('table', 'all', 'RAVI'), 't5');
select t.eq('nothing found', t.rows('table', 'all', 'zzz'), '-');
select t.eq('% is not a wildcard', t.rows('table', 'all', '%'), '-');
select t.eq('labels', (select string_agg(k || '=' || (t.row_of('table', k)->>'pay'), ' ' order by k) from unnest(array['t1', 't2', 't3', 't4', 't5']) k), 't1=cash_paid t2=upi_paid t3=cash_due t4=upi_due t5=cancelled');
select t.eq('one table order in full', (select format('%s | %s | %s | %s | %s x %s = %s | total %s', x->>'table', x->>'way', x->>'customer', x->>'status', x#>>'{items,0,name}', trim_scale((x#>>'{items,0,qty}')::numeric), trim_scale((x#>>'{items,0,total}')::numeric), trim_scale((x->>'total')::numeric)) from t.row_of('table', 't3') x),
  'Table 2 | table | Asha | confirmed | Gulab Jamun x 3 = 99.99 | total 99.99');
select t.eq('the payment number for own orders', (t.row_of('table', 't2')->>'payment_ref') || ' ' || (t.row_of('table', 't2')->>'paid_at' is not null), 'pay_table2 true');
select t.eq('not for app orders', t.row_of('app', 'a2')->>'payment_ref', null::text);
select t.eq('the bill number', t.row_of('website', 'w1')->>'bill_no' is not null, true);
select t.eq('ways', (t.row_of('website', 'w1')->>'way') || ' ' || (t.row_of('website', 'w2')->>'way') || ' ' || (t.row_of('app', 'a1')->>'way'), 'own pickup own');
reset role;
insert into public.order_status_history(order_id, status, note) values (t.id('t1'), 'delivered', 'Served at Table 1, bill closed by Ravi'), (t.id('t5'), 'rejected', 'Item(s) unavailable / out of stock');
set local role authenticated;
select t.eq('who closed the bill, and why it was cancelled', (t.row_of('table', 't1')->>'last_step') || ' | ' || (t.row_of('table', 't5')->>'last_step'), 'Served at Table 1, bill closed by Ravi | Item(s) unavailable / out of stock');
select t.eq('system notes are not shown', t.row_of('table', 't2')->>'last_step', null::text);
select t.eq('no phone number in the list', public.vendor_order_dashboard_list('website', t.today(), t.today())::text ~ '90000000', false);
select t.as_user('b_user');
select t.eq('another hotel sees nothing', t.rows('table', 'all') || t.rows('website', 'all') || t.rows('app', 'all'), '---');
select t.eq('and no money', t.money(t.dash('app', 30, 0)), 'orders 0, all 0 = upi 0 + cash 0 + cash due 0 + upi due 0');

-- ======================= app orders with Sndmart riders, refunds, advance =======================
reset role;
select t.app('k1', 'kirana', 'cash', 100, 20, 5), t.app('k2', 'kirana', 'upi', 200, 20, 10), t.app('k3', 'kirana', 'cash', 50, 20, 2.5), t.app('k4', 'kirana', 'upi', 80, 20, 4), t.app('k5', 'kirana', 'upi', 60, 20, 3), t.app('k6', 'kirana', 'cash', 400, 0, 20), t.app('k7', 'kirana', 'upi', 500, 0, 25);
select t.paid('k2', 'p2'), t.paid('k4', 'p4');
select t.step(k, s) from unnest(array['k1', 'k2']) k, unnest(array['preparing', 'ready', 'out_for_delivery', 'delivered']) s;
select t.step('k4', 'cancelled'), t.step('k5', 'cancelled');
select set_config('sndmart.internal_checkout', 'true', true);
alter table public.orders disable trigger user;
update public.orders set status = 'pending' where id = t.id('k3');                                                                   -- waits for the City Admin
update public.orders set advance_state = 'paid', advance_total = 405, advance_amount = 100, cod_amount = 305 where id = t.id('k6');     -- Rs 100 paid now, Rs 305 at the door
update public.orders set advance_state = 'awaiting', advance_total = 505, total_amount = 50, advance_amount = 50, status = 'confirmed' where id = t.id('k7');
update public.orders set wallet_used_amount = 8, promo_discount = 12, total_amount = total_amount - 20 where id = t.id('k1');                                 -- Rs 8 from the customer's Sndmart wallet, Rs 12 off by a Sndmart offer
alter table public.orders enable trigger user;
set local role authenticated;
select t.as_user('k_user');
select t.eq('an order that waits for the City Admin is not shown', t.rows('app', 'all'), 'k1 k2 k4 k5 k6 k7');
select t.eq('riders took the cash; the advance is split', t.money(t.dash('app')), 'orders 4, all 1240 = upi 325 + cash 105 + cash due 305 + upi due 505');
select t.eq('cash with the rider', (t.dash('app')->>'cash_rider')::numeric, 105::numeric);
select t.eq('the wallet part is told apart', (t.dash('app')->>'wallet')::numeric, 8::numeric);
select t.eq('a bill adds up', (select (x->>'subtotal')::numeric - (x->>'discount')::numeric - (x->>'promo')::numeric + (x->>'delivery_fee')::numeric + (x->>'fees')::numeric - (x->>'wallet')::numeric - (x->>'total')::numeric from t.row_of('app', 'k1') x), 0::numeric);
select t.eq('labels of closed orders', (t.row_of('app', 'k4')->>'pay') || ' ' || (t.row_of('app', 'k5')->>'pay') || ' ' || (t.row_of('app', 'k6')->>'pay'), 'paid_cancelled not_paid cash_due'); -- k4 is refunded only when Razorpay has the refund (20261231200000)
select t.eq('a kirana sees its rider way', t.row_of('app', 'k1')->>'way', 'sndmart');
select t.eq('its earning: only delivered orders', (t.dash('app')->>'earning')::numeric, (95 + 190)::numeric);

-- ======================= many orders: 30 at a time =======================
reset role;
select t.app('m' || n, 'kirana', 'cash', n, 0, 0) from generate_series(1, 65) n;
alter table public.orders disable trigger user;
update public.orders o set created_at = ((t.today() - 40)::timestamp at time zone 'Asia/Kolkata') + make_interval(mins => substr(i.k, 2)::int) from t.ids i where i.id = o.id and i.k ~ '^m\d+$';
-- the edges of a day in India: 00:00 belongs to the day, the last second of the day before does not
update public.orders set created_at = (t.today() - 40)::timestamp at time zone 'Asia/Kolkata' where id = t.id('m1');
update public.orders set created_at = ((t.today() - 40)::timestamp at time zone 'Asia/Kolkata') - interval '1 second' where id = t.id('m2');
alter table public.orders enable trigger user;
set local role authenticated;
select t.as_user('k_user');
select t.eq('three pages', (select string_agg(jsonb_array_length(t.page(o)->'rows') || ' ' || (t.page(o)->>'more'), ', ' order by o) from unnest(array[0, 30, 60]) o), '30 true, 30 true, 4 false');
select t.eq('no order twice', (select count(distinct x->>'id') from unnest(array[0, 30, 60]) o, jsonb_array_elements(t.page(o)->'rows') x), 64::bigint);
select t.eq('newest first', (t.page(0)#>>'{rows,0,subtotal}') || ' ' || (t.page(60)#>>'{rows,3,subtotal}'), '65.00 1.00');
select t.eq('the day before has the other one', t.money(t.dash('app', 41, 41)), 'orders 1, all 7 = upi 0 + cash 0 + cash due 7 + upi due 0');
select t.eq('the sum is the sum of the list', (t.dash('app', 40, 40)->>'amount')::numeric, (select sum((x->>'total')::numeric) from unnest(array[0, 30, 60]) o, jsonb_array_elements(t.page(o)->'rows') x));

-- ======================= nothing was changed =======================
select t.eq('they only read', (select string_agg(p.provolatile::text, '') from pg_catalog.pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname in ('vendor_dashboard_orders', 'vendor_order_dashboards', 'vendor_order_dashboard', 'vendor_order_dashboard_list')), 'ssss');
reset role;
rollback;
