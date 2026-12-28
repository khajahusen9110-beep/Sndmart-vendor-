-- Tests for 20261231120000_website_tables.sql (QR ordering at the tables).
-- Run on a database that has all website migrations applied (a branch or a local copy), NEVER on production:
--   psql "$BRANCH_DB_URL" -v ON_ERROR_STOP=1 -f supabase/tests/website_tables_test.sql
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

-- ======================= who may use it =======================
set local role authenticated;
select t.as_user('k_user');
select t.eq('a kirana has no tables', (public.vendor_website_tables()->>'fits')::boolean, false);
select t.as_user('h_user');
select t.eq('a hotel has', (public.vendor_website_tables()->>'fits')::boolean, true);
select t.eq('Free: locked', (public.vendor_website_tables()->>'allowed')::boolean, false);
select t.eq('it is in the Growth plan', public.vendor_website_tables()->>'plan_name', 'Growth');
select t.fails('Free cannot add tables', $$select public.vendor_add_tables(4)$$, 'Growth plan');
select t.fails('Free cannot turn it on', $$select public.vendor_save_table_settings(true, true)$$, 'Growth plan');
select t.as_user('cust');
select t.fails('a customer is not the hotel', $$select public.vendor_website_tables()$$, 'Vendor access');
select t.fails('no direct table access', $$select * from public.website_tables$$, 'permission denied');
select t.fails('no direct call access', $$select * from public.website_table_calls$$, 'permission denied');
select t.fails('no helper access', $$select public.website_table_open_orders(gen_random_uuid())$$, 'permission denied');
reset role;
select t.plan('sf_h', 'growth'), t.plan('sf_b', 'growth'), t.plan('sf_k', 'growth');

-- ======================= tables =======================
set local role authenticated;
select t.as_user('k_user');
select t.fails('still nothing for a kirana', $$select public.vendor_add_tables(2)$$, 'hotels, bakeries');
select t.as_user('h_user');
select t.fails('first the tables', $$select public.vendor_save_table_settings(true, true)$$, 'Add your tables first');
select t.fails('no zero', $$select public.vendor_add_tables(0)$$, '1 to 100');
select t.eq('three tables', jsonb_array_length(public.vendor_add_tables(3)->'tables'), 3);
select t.eq('one more with a name', public.vendor_save_table(null, '  Family   room ')#>>'{tables,3,name}', 'Family room');
select t.fails('a name only once', $$select public.vendor_save_table(null, 'table 2')$$, 'already have a table');
select t.fails('a name is needed', $$select public.vendor_save_table(null, '  ')$$, '1 to 20');
select t.eq('renamed', public.vendor_save_table(t.tid('Table 3'), 'Garden 3')#>>'{tables,2,name}', 'Garden 3');
select t.eq('numbers go on', (select string_agg(x->>'name', ',') from jsonb_array_elements(public.vendor_add_tables(2)->'tables') x), 'Table 1,Table 2,Garden 3,Table 3,Table 4,Family room');
select t.fails('100 at most', $$select public.vendor_add_tables(95)$$, 'Up to 100');
select t.eq('codes are long and different', (select count(distinct x->>'code') || ' ' || min(length(x->>'code')) from jsonb_array_elements(public.vendor_website_tables()->'tables') x), '6 12');
select t.eq('the QR address', public.vendor_website_tables()->>'home_url' like 'https://biryani-house.%', true);
select t.eq('off until the hotel turns it on', public.get_storefront_table(t.id('sf_h'), t.code('Table 1'))->>'problem', 'Ordering from this table is off now. Please order at the counter.');
select t.eq('on', (public.vendor_save_table_settings(true, true)->>'enabled')::boolean, true);
-- the guest check and the automatic accept are tested in website_table_waiters_test.sql; without them everything works as described here
select public.vendor_save_table_rules('{"guest_check":false,"location_check":false,"auto_accept":false}') is not null;
select public.vendor_save_website('{"accept_upi":false}') is not null;
select t.fails('no UPI and no counter', $$select public.vendor_save_table_settings(true, false)$$, 'UPI');
-- the website's own rules are for deliveries: high minimum, no cash, no pickup
select public.vendor_save_website('{"accept_upi":true,"accept_cash":false,"pickup_enabled":false,"min_order_amount":500}') is not null;
select t.as_user('b_user');
select public.vendor_add_tables(1), public.vendor_save_table_settings(true, true);
select public.vendor_save_table_rules('{"guest_check":false,"location_check":false,"auto_accept":false}') is not null;
select t.fails('another hotel cannot rename it', format($$select public.vendor_save_table('%s', 'Mine')$$, t.tid('Table 1')), 'Table not found');
select t.fails('or change its code', format($$select public.vendor_new_table_code('%s')$$, t.tid('Table 1')), 'Table not found');
select t.fails('or remove it', format($$select public.vendor_remove_table('%s')$$, t.tid('Table 1')), 'Table not found');
select t.fails('or close it', format($$select public.vendor_close_table('%s')$$, t.tid('Table 1')), 'Table not found');
reset role;

-- ======================= at the table, before signing in =======================
set local role anon;
select set_config('request.jwt.claims', '{"role":"anon"}', true);
select t.eq('the QR shows the table', public.get_storefront_table(t.id('sf_h'), upper(t.code('Table 1')))->>'name', 'Table 1');
select t.eq('it is on', (public.get_storefront_table(t.id('sf_h'), t.code('Table 1'))->>'on')::boolean, true);
select t.eq('wrong code: nothing', public.get_storefront_table(t.id('sf_h'), 'abc'), null::jsonb);
select t.eq('code of another hotel: nothing', public.get_storefront_table(t.id('sf_b'), t.code('Table 1')), null::jsonb);
select t.eq('call the waiter', public.storefront_table_call(t.id('sf_h'), t.code('Table 1'), 'waiter')->'calls', '["waiter"]'::jsonb);
select t.eq('twice is one call', public.storefront_table_call(t.id('sf_h'), t.code('Table 1'), 'waiter')->'calls', '["waiter"]'::jsonb);
select t.eq('and the bill', public.storefront_table_call(t.id('sf_h'), t.code('Table 1'), 'bill')->'calls', '["bill", "waiter"]'::jsonb);
select t.fails('nothing else can be called', format($$select public.storefront_table_call('%s', '%s', 'police')$$, t.id('sf_h'), t.code('Table 1')), 'Choose');
select t.fails('a wrong code cannot call', format($$select public.storefront_table_call('%s', 'abc', 'waiter')$$, t.id('sf_h')), 'off now');
select t.fails('no owner functions', $$select public.vendor_website_tables()$$, 'permission denied');
reset role;
select t.eq('the owner is told', t.note('h_user', 'table_call'), (select n.title || ' | ' || n.body from public.notifications n where n.user_id = t.id('h_user') and n.data->>'type' = 'table_call' order by n.created_at desc, n.id limit 1));
select t.eq('one alert per call', (select string_agg(n.body, ' ' order by n.body) from public.notifications n where n.user_id = t.id('h_user') and n.data->>'type' = 'table_call'), 'Table 1 asks for the bill. Table 1 asks for the waiter.');
set local role authenticated;
select t.as_user('h_user');
select t.eq('the owner sees both', jsonb_array_length(t.tbl('Table 1')->'calls'), 2);
select t.eq('one is done', (select jsonb_array_length(x->'calls') from jsonb_array_elements(public.vendor_table_call_done((t.tbl('Table 1')#>>'{calls,0,id}')::uuid)->'tables') x where x->>'name' = 'Table 1'), 1);
select t.as_user('b_user');
select public.vendor_table_call_done((select c.id from (select (x#>>'{calls,0,id}')::uuid as id from jsonb_array_elements('[]'::jsonb) x) c)) is not null;
reset role;
do $$ declare i int; begin
  for i in 1..10 loop
    update public.website_table_calls set done_at = now() where done_at is null;
    begin perform public.storefront_table_call(t.id('sf_h'), t.code('Table 2'), 'waiter'); exception when others then
      if sqlerrm not like 'You called several times%' then raise; end if; raise notice 'ok  too many calls stop at %', i;
      if i <> 7 then raise exception 'FAIL limit at %', i; end if; exit; end;
    if i = 10 then raise exception 'FAIL no limit'; end if;
  end loop; end $$;

-- ======================= ordering =======================
update public.voice_automation_settings set order_confirmation_enabled = true, delivery_feedback_enabled = true;
insert into public.voice_automation_settings(id, order_confirmation_enabled, delivery_feedback_enabled) select true, true, true where not exists (select 1 from public.voice_automation_settings);
update public.wa_notify_templates set enabled = true where key = 'order_confirm_request';
insert into public.wa_notify_templates(key, enabled, template_name) select 'order_confirm_request', true, 'order_confirm_request' where not exists (select 1 from public.wa_notify_templates where key = 'order_confirm_request');
set local role authenticated;
select t.as_user('cust');
select t.eq('total at the table: no fee', (select (q->>'total') || ' ' || (q->>'delivery_fee') || ' ' || (q->>'table') || ' ' || coalesce(q->>'problem', '-') || ' ' || (q->>'cash')
  from public.get_website_quote(p_storefront_id => t.id('sf_h'), p_address_id => null, p_items => jsonb_build_array(t.item('naan', 2)), p_table => t.code('Table 1')) q), '80.00 0 Table 1 - true');
select t.eq('without the table the rules stay', public.get_website_quote(p_storefront_id => t.id('sf_h'), p_address_id => null, p_items => jsonb_build_array(t.item('naan', 2)))->>'problem', 'The minimum order on this website is Rs 500.');
select t.eq('a wrong table', public.get_website_quote(p_storefront_id => t.id('sf_h'), p_address_id => null, p_items => jsonb_build_array(t.item('naan', 2)), p_table => 'nope')->>'problem', 'Ordering from this table is off now. Please order at the counter.');
insert into t.ids select 'o1', (public.checkout_website_order(p_storefront_id => t.id('sf_h'), p_address_id => null, p_payment_method => 'cash', p_items => jsonb_build_array(t.item('naan', 2), t.item('tea', 2)), p_notes => 'less spicy', p_table => t.code('Table 1'))).id;
select t.eq('a table order', (select o.table_name || ' ' || o.fulfilment || ' ' || o.delivery_by || ' ' || o.status || ' ' || o.payment_method || ' ' || o.total_amount || ' ' || o.delivery_fee || ' ' || coalesce(o.address_id::text, 'no address') from t.ord('o1') o),
  'Table 1 pickup vendor pending cash 110.00 0.00 no address');
select t.eq('2% on Growth, no app commission', (select o.commission_amount || ' ' || o.vendor_amount from t.ord('o1') o), '2.20 107.80');
select t.fails('no order with a wrong code', format($$select public.checkout_website_order(p_storefront_id => '%s', p_address_id => null, p_payment_method => 'cash', p_items => '%s', p_table => 'nope')$$, t.id('sf_h'), jsonb_build_array(t.item('jam', 1))), 'off now');
select t.fails('no order with the code of another hotel', format($$select public.checkout_website_order(p_storefront_id => '%s', p_address_id => null, p_payment_method => 'cash', p_items => '%s', p_table => '%s')$$, t.id('sf_b'), jsonb_build_array(t.item('idli', 1)), t.code('Table 1')), 'off now');
select t.fails('no booking for later', format($$select public.checkout_website_order(p_storefront_id => '%s', p_address_id => null, p_payment_method => 'cash', p_items => '%s', p_table => '%s', p_scheduled_for => now() + interval '1 day')$$, t.id('sf_h'), jsonb_build_array(t.item('jam', 1)), t.code('Table 1')), 'for now');
select t.fails('pickup is still off', format($$select public.checkout_website_order(p_storefront_id => '%s', p_address_id => null, p_payment_method => 'cash', p_items => '%s', p_fulfilment => 'pickup')$$, t.id('sf_h'), jsonb_build_array(t.item('jam', 1))), 'no pickup');
select t.as_user('cust');
select t.fails('the customer cannot change the table', format($$update public.orders set table_name = 'Table 9' where id = '%s'$$, t.id('o1')), 'can only be changed');
select t.fails('or finish the order', format($$select public.vendor_finish_table_order('%s')$$, t.id('o1')), 'Vendor access');
reset role;
select t.eq('the alert has the table', (select n.title from public.notifications n where n.user_id = t.id('h_user') and n.data->>'event' = 'vendor_new_website_order'), 'New Order - Please Prepare (Table 1)');
select t.eq('no confirmation call or WhatsApp', (select count(*) from public.voice_call_queue where order_id = t.id('o1')) + (select count(*) from public.wa_outbox where order_id = t.id('o1')), 0::bigint);
-- the counter can be switched off: UPI only
set local role authenticated;
select t.as_user('h_user');
select public.vendor_save_table_settings(true, false) is not null;
select t.as_user('cust');
select t.fails('UPI only', format($$select public.checkout_website_order(p_storefront_id => '%s', p_address_id => null, p_payment_method => 'cash', p_items => '%s', p_table => '%s')$$, t.id('sf_h'), jsonb_build_array(t.item('jam', 1)), t.code('Table 1')), 'Please pay by UPI');
insert into t.ids select 'o2', (public.checkout_website_order(p_storefront_id => t.id('sf_h'), p_address_id => null, p_payment_method => 'upi', p_items => jsonb_build_array(t.item('naan', 5)), p_table => t.code('Table 1'))).id;
select t.eq('UPI: 2% + 2.36% payment fee', (select o.commission_amount || ' ' || o.total_amount from t.ord('o2') o), '8.72 200.00');
select t.as_user('h_user');
select public.vendor_save_table_settings(true, true) is not null;
select t.eq('an unpaid UPI order is not on the table', jsonb_array_length(t.tbl('Table 1')->'orders'), 1);
select t.eq('a new order is not in the bill yet', (t.tbl('Table 1')->>'due')::numeric, 0::numeric);
select t.eq('what the kitchen needs', t.tbl('Table 1')#>>'{orders,0,note}' || ' ' || (t.tbl('Table 1')#>>'{orders,0,customer}') || ' ' || jsonb_array_length(t.tbl('Table 1')#>'{orders,0,items}'), 'less spicy Asha 2');
select t.fails('accept it first', format($$select public.vendor_close_table('%s')$$, t.tid('Table 1')), 'Accept or reject');
select t.fails('not finished before accepting', format($$select public.vendor_finish_table_order('%s')$$, t.id('o1')), 'Invalid vendor transition');
select t.as_user('b_user');
select t.fails('another hotel cannot finish it', format($$select public.vendor_finish_table_order('%s')$$, t.id('o1')), 'Order not found');
select t.as_user('h_user');
select public.transition_order_status(t.id('o1'), 'confirmed', t.id('h_user'));
select t.eq('now it is in the bill', (t.tbl('Table 1')->>'due')::numeric, 110::numeric);
select public.transition_order_status(t.id('o1'), 'preparing', t.id('h_user')), public.transition_order_status(t.id('o1'), 'ready', t.id('h_user'));
reset role;
select t.eq('the customer is told', (select n.title || ' | ' || n.body from public.notifications n where n.user_id = t.id('cust') and n.data->>'event' = 'ready_table'), 'Your food is ready 🍽️ | Your order ' || (select o.order_number from t.ord('o1') o) || ' is ready. It comes to your table now.');
-- the UPI order is paid
select t.as_server();
insert into public.payment_transactions(order_id, amount, status) values (t.id('o2'), 200, 'paid');
update public.orders set payment_status = 'paid' where id = t.id('o2');
-- a second person at the same table orders too, second round
set local role authenticated;
select t.as_user('cust2');
insert into t.ids select 'o3', (public.checkout_website_order(p_storefront_id => t.id('sf_h'), p_address_id => null, p_payment_method => 'cash', p_items => jsonb_build_array(t.item('jam', 3)), p_table => t.code('Table 1'))).id;
select t.eq('a customer sees only their own orders', (select count(*) from public.orders where table_name = 'Table 1'), 1::bigint);
select t.as_user('h_user');
select t.eq('three orders on the table', jsonb_array_length(t.tbl('Table 1')->'orders'), 3);
select public.transition_order_status(t.id('o2'), 'confirmed', t.id('h_user')), public.transition_order_status(t.id('o3'), 'confirmed', t.id('h_user'));
select t.eq('to collect and already paid', (t.tbl('Table 1')->>'due') || ' ' || (t.tbl('Table 1')->>'paid'), '209.99 200.00');
select t.fails('a table with a bill cannot be removed', format($$select public.vendor_remove_table('%s')$$, t.tid('Table 1')), 'Close its bill');
create temp table w as select t.wallet() b;
select t.fails('the amount changed meanwhile', format($$select public.vendor_close_table('%s', 110)$$, t.tid('Table 1')), 'The bill is now Rs 209.99');
select t.eq('bill paid: three orders closed', (public.vendor_close_table(t.tid('Table 1'), 209.99)->>'closed')::int, 3);
select t.eq('the table is free', jsonb_array_length(t.tbl('Table 1')->'orders') || ' ' || jsonb_array_length(t.tbl('Table 1')->'calls') || ' ' || (t.tbl('Table 1')->>'due'), '0 0 0');
select t.eq('all are done', (select string_agg(status::text, ' ') from public.orders where id in (t.id('o1'), t.id('o2'), t.id('o3'))), 'delivered delivered delivered');
-- cash 110 + 99.99 stayed with the hotel, so the wallet only gives the fee; the UPI money comes in less 2% and 2.36%
select t.eq('wallet to the paisa', t.wallet() - (select b from w), (-2.20 - 2.00 + 191.28)::numeric);
select t.eq('closing again does nothing', (public.vendor_close_table(t.tid('Table 1'))->>'closed')::int, 0);
select t.eq('counted on their own', (select (d->>'table_orders') || ' ' || (d->>'table_sales') || ' ' || (d->>'pickup_orders') from public.vendor_website_dashboard(7) d), '3 409.99 0');
reset role;
select t.eq('the bill has the table', public.website_bill_data(t.id('o1'))#>>'{buyer,address}', 'Table 1');
select t.eq('no feedback call', (select count(*) from public.voice_call_queue where order_id in (t.id('o1'), t.id('o2'), t.id('o3'))), 0::bigint);
select t.eq('no rider, no rider cash', (select count(*) from public.delivery_assignments where order_id in (t.id('o1'), t.id('o2'), t.id('o3'))) + (select count(*) from public.delivery_partner_cash_ledger where order_id in (t.id('o1'), t.id('o2'), t.id('o3'))), 0::bigint);

-- ======================= one order from the orders screen; a new code; removing =======================
set local role authenticated;
select t.as_user('cust');
insert into t.ids select 'o4', (public.checkout_website_order(p_storefront_id => t.id('sf_h'), p_address_id => null, p_payment_method => 'cash', p_items => jsonb_build_array(t.item('tea', 1)), p_table => t.code('Table 2'))).id;
select t.as_user('h_user');
select public.transition_order_status(t.id('o4'), 'confirmed', t.id('h_user'));
select t.eq('finished', (public.vendor_finish_table_order(t.id('o4'))->>'ok')::boolean, true);
select t.eq('again is fine', (public.vendor_finish_table_order(t.id('o4'))->>'already')::boolean, true);
create temp table oldcode as select t.code('Table 2') c;
grant select on oldcode to anon;
select public.vendor_new_table_code(t.tid('Table 2')) is not null;
select t.eq('the old QR is dead', public.get_storefront_table(t.id('sf_h'), (select c from oldcode)), null::jsonb);
select t.eq('the new one works', public.get_storefront_table(t.id('sf_h'), t.code('Table 2'))->>'name', 'Table 2');
select t.eq('removed', jsonb_array_length(public.vendor_remove_table(t.tid('Table 2'))->'tables'), 5);
select t.eq('the order keeps its table', (select o.table_name || ' ' || coalesce(o.table_id::text, '-') from t.ord('o4') o), 'Table 2 -');

-- ======================= orders without a table are as before =======================
select public.vendor_save_website('{"accept_cash":true,"pickup_enabled":true,"min_order_amount":0}') is not null;
select t.as_user('cust');
insert into t.ids select 'p1', (public.checkout_website_order(p_storefront_id => t.id('sf_h'), p_address_id => null, p_payment_method => 'cash', p_items => jsonb_build_array(t.item('bir', 1) || jsonb_build_object('variant_id', t.id('half'))), p_fulfilment => 'pickup')).id;
insert into t.ids select 'd1', (public.checkout_website_order(t.id('sf_h'), t.id('addr'), 'cash', jsonb_build_array(t.item('jam', 6)))).id;
select t.eq('pickup and delivery have no table', (select count(*) from public.orders where id in (t.id('p1'), t.id('d1')) and table_name is null and table_id is null), 2::bigint);
select t.eq('delivery has its fee', (select o.fulfilment || ' ' || o.delivery_fee from t.ord('d1') o), 'delivery 30.00');
select t.as_user('h_user');
select t.fails('they cannot be finished as a table order', format($$select public.vendor_finish_table_order('%s')$$, t.id('p1')), 'not a table order');
select public.transition_order_status(t.id('p1'), 'confirmed', t.id('h_user')), public.transition_order_status(t.id('p1'), 'preparing', t.id('h_user')), public.transition_order_status(t.id('p1'), 'ready', t.id('h_user'));
select t.fails('pickup still needs the OTP', format($$select public.transition_order_status('%s', 'delivered', '%s')$$, t.id('p1'), t.id('h_user')), 'Invalid vendor transition');
reset role;
select t.eq('the confirmation WhatsApp still goes for them', (select count(*) from public.wa_outbox where order_id in (t.id('p1'), t.id('d1')) and template_key = 'order_confirm_request'), 2::bigint);

-- ======================= staff =======================
select t.plan('sf_h', 'pro');
insert into public.vendor_staff(vendor_id, name, phone, role, status, user_id, joined_at) values (t.id('hotel'), 'Waiter', '+919811122233', 'orders', 'active', t.id('s_user'), now());
set local role anon;
select set_config('request.jwt.claims', '{"role":"anon"}', true);
select public.storefront_table_call(t.id('sf_h'), t.code('Family room'), 'waiter') is not null;
reset role;
set local role authenticated;
select t.as_user('s_user');
select t.eq('staff see who calls', public.staff_table_calls()#>>'{0,table}', 'Family room');
select t.eq('staff see the table on the order', (select x->>'table' from jsonb_array_elements(public.staff_list_orders()) x where x->>'id' = t.id('o1')::text), 'Table 1');
select t.fails('staff cannot close a bill', $$select public.vendor_website_tables()$$, 'Vendor access');
select t.eq('staff answered', public.staff_table_call_done((public.staff_table_calls()#>>'{0,id}')::uuid), '[]'::jsonb);
select t.as_user('cust');
select t.fails('a customer is not staff', $$select public.staff_table_calls()$$, 'Staff access');

-- ======================= the plan ends =======================
select t.as_user('cust2');
insert into t.ids select 'o5', (public.checkout_website_order(p_storefront_id => t.id('sf_h'), p_address_id => null, p_payment_method => 'cash', p_items => jsonb_build_array(t.item('tea', 4)), p_table => t.code('Table 1'))).id;
select t.as_user('h_user');
select public.transition_order_status(t.id('o5'), 'confirmed', t.id('h_user'));
reset role;
select t.plan('sf_h', 'free');
set local role authenticated;
select t.as_user('cust');
select t.eq('no new table orders', (public.get_storefront_table(t.id('sf_h'), t.code('Table 1'))->>'on')::boolean, false);
select t.as_user('h_user');
select t.eq('the open bill can still be closed', (public.vendor_close_table(t.tid('Table 1'))->>'closed')::int, 1);
select t.eq('tables can be removed', (select count(*) from (select public.vendor_remove_table((x->>'id')::uuid) from jsonb_array_elements(public.vendor_website_tables()->'tables') x) z), 5::bigint);
select t.eq('no tables: off', (public.vendor_website_tables()->>'enabled')::boolean, false);
reset role;
rollback;
\echo 'ALL TESTS PASSED'
