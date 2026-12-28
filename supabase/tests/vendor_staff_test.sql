-- Tests for 20261230150000_vendor_staff.sql (staff accounts).
-- Run on a database that has all website migrations applied (a branch or a local copy), NEVER on production:
--   psql "$BRANCH_DB_URL" -v ON_ERROR_STOP=1 -f supabase/tests/vendor_advanced_phase2_test.sql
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

-- ---------- the hotel is on Pro, the kirana on Free ----------
insert into public.website_channel_settings(city_id, subscription_plan_enabled, subscription_price) values (t.id('city'), true, 999)
  on conflict (city_id) do update set subscription_plan_enabled = true, subscription_price = 999;
select set_config('sndmart.storefront_admin', 'true', true);
update public.vendor_storefronts set plan = 'subscription_999', plan_tier = 'pro', plan_expires_at = now() + interval '30 days' where id = t.id('sf_h');
select set_config('sndmart.storefront_admin', 'false', true);
update public.products set stock_qty = 100 where vendor_id = t.id('hotel');

-- ======================= bills and GST =======================
insert into t.ids select k, gen_random_uuid() from unnest(array['s_user', 's_user2']) k;
insert into auth.users(id, phone) values (t.id('s_user'), '919811122233'), (t.id('s_user2'), '919811122244');
create temp table codes(k text, code text);
grant all on codes to authenticated;

-- ======================= the owner adds staff =======================
set local role authenticated;
select t.as_user('k_user');
select t.eq('Free: no staff', (public.vendor_list_staff()->>'allowed')::boolean, false);
select t.fails('Free cannot add staff', $$select public.vendor_add_staff('Raju', '9811122233', 'orders')$$, 'Pro plan');
select t.as_user('h_user');
select t.eq('Pro: staff allowed', (public.vendor_list_staff()->>'allowed')::boolean, true);
select t.fails('bad number', $$select public.vendor_add_staff('Raju', '12345', 'orders')$$, 'mobile');
select t.fails('bad role', $$select public.vendor_add_staff('Raju', '9811122233', 'boss')$$, 'Role');
select t.fails('own number', $$select public.vendor_add_staff('Me', '+91 90000 00031', 'orders')$$, 'This is your own number');
insert into codes select 'raju', public.vendor_add_staff('Raju', '098111 22233', 'orders')->>'code';
select t.eq('a 6-digit code', (select code ~ '^[0-9]{6}$' from codes where k = 'raju'), true);
select t.eq('number saved with +91', public.vendor_list_staff()#>>'{staff,0,phone}', '+919811122233');
select t.fails('same number twice', $$select public.vendor_add_staff('Raju 2', '9811122233', 'stock')$$, 'This number is already in your staff');
insert into codes select 'mona', public.vendor_add_staff('Mona', '9811122244', 'stock')->>'code';
reset role;
select t.eq('only the hash is kept', (select count(*)::int from public.vendor_staff s, codes c where s.code_hash = c.code), 0);

-- ======================= joining =======================
set local role authenticated;
select t.as_user('s_user');
select t.eq('not staff yet', public.staff_me(), null::jsonb);
select t.fails('no orders before joining', $$select public.staff_list_orders()$$, 'Staff access');
select t.eq('wrong code', public.staff_accept('000000')->>'error', 'The code is wrong.');
reset role;
select t.eq('the wrong try is counted', (select code_tries from public.vendor_staff where phone = '+919811122233'), 1);
set local role authenticated;
select t.as_user('s_user');
select t.eq('code of another number does not work', public.staff_accept((select code from codes where k = 'mona'))->>'error', 'The code is wrong.');
select t.eq('joined as orders staff', public.staff_accept((select code from codes where k = 'raju'))->>'role', 'orders');
select t.eq('staff sees the shop', public.staff_me()->>'vendor_name', 'Biryani House');
select t.eq('can do orders', (public.staff_me()->>'can_orders')::boolean, true);
select t.eq('cannot do stock', (public.staff_me()->>'can_stock')::boolean, false);
select t.eq('code works once', public.staff_accept((select code from codes where k = 'raju'))->>'error', 'There is no code for this number, or the code has expired. Get a new code from the shop.');
select t.fails('no stock screen', $$select public.staff_list_products()$$, 'role');
select t.fails('no numbers', $$select public.staff_today()$$, 'role');
-- staff are not the vendor: owner functions stay closed
select t.eq('no vendor id for staff', public.current_vendor_id(), null::uuid);
select t.fails('no staff list', $$select public.vendor_list_staff()$$, 'Vendor access');
select t.fails('no API keys', $$select public.vendor_list_api_keys()$$, 'Vendor access');
reset role;
-- the edge function path for a new number: check, then link
select t.eq('join check: the number has an account', (public.staff_join_check('9811122244', (select code from codes where k = 'mona'))->>'has_account')::boolean, true);
select t.eq('join check: wrong code', public.staff_join_check('9811122244', '111111')->>'problem', 'The code is wrong.');
select public.staff_link((public.staff_join_check('9811122244', (select code from codes where k = 'mona'))->>'staff_id')::uuid, t.id('s_user2'));
select t.fails('owner cannot be staff', format($$select public.staff_link('%s', '%s')$$, (select id from public.vendor_staff where phone = '+919811122233'), t.id('h_user')), 'owner');

insert into t.ids select 'raju_id', id from public.vendor_staff where phone = '+919811122233';
insert into t.ids select 'mona_id', id from public.vendor_staff where phone = '+919811122244';
-- ======================= orders =======================
set local role authenticated;
select t.as_user('cust');
insert into t.ids select 'o1', id from public.checkout_website_order(t.id('sf_h'), t.id('addr'), 'cash', jsonb_build_array(t.item('naan', 2)));
select t.as_user('s_user');
select t.eq('staff sees the order', jsonb_array_length(public.staff_list_orders()), 1);
select t.eq('no phone or address', public.staff_list_orders()->0 ?| array['address_id', 'phone', 'customer_id'], false);
select t.eq('items listed', public.staff_list_orders()#>>'{0,items,0,name}', 'Naan');
select t.fails('staff cannot accept', format($$select public.staff_set_order_status('%s', 'confirmed')$$, t.id('o1')), 'Staff cannot change an order from "');
reset role; select t.as_server();
update public.orders set status = 'confirmed' where id = t.id('o1');
set local role authenticated;
select t.as_user('s_user');
select t.eq('staff: preparing', public.staff_set_order_status(t.id('o1'), 'preparing')->0->>'status', 'preparing');
select t.eq('staff: ready', public.staff_set_order_status(t.id('o1'), 'ready')->0->>'status', 'ready');
select t.fails('staff cannot deliver', format($$select public.staff_set_order_status('%s', 'delivered')$$, t.id('o1')), 'Staff cannot change an order from "');
reset role;
select t.eq('event says which staff', (select metadata->>'staff' from public.order_events where order_id = t.id('o1') and event_type = 'staff_status_changed' and metadata->>'status' = 'ready'), 'Raju');
select t.eq('status history has ready', exists (select 1 from public.order_status_history where order_id = t.id('o1') and status = 'ready'), true);

-- ======================= stock =======================
set local role authenticated;
select t.as_user('s_user2');
select t.eq('stock staff sees products', jsonb_array_length(public.staff_list_products()), 3);
select t.eq('marked out of stock', (select (x->>'available')::boolean from jsonb_array_elements(public.staff_set_product(t.id('naan'), false, 0)) x where x->>'name' = 'Naan'), false);
select t.fails('no negative stock', format($$select public.staff_set_product('%s', true, -1)$$, t.id('naan')), 'Stock');
select t.fails('not another shop''s product', format($$select public.staff_set_product('%s', true, 5)$$, t.id('rice')), 'Product not found');
select t.fails('stock staff: no orders', $$select public.staff_list_orders()$$, 'role');

-- ======================= the owner changes and removes =======================
select t.as_user('h_user');
select t.eq('Mona becomes manager', (select x->>'role' from jsonb_array_elements(public.vendor_set_staff_role(t.id('mona_id'), 'manager')->'staff') x where x->>'name' = 'Mona'), 'manager');
select t.as_user('s_user2');
select t.eq('manager sees today', (public.staff_today()->>'open')::int, 1);
select t.eq('manager sees orders too', jsonb_array_length(public.staff_list_orders()), 1);
select t.as_user('h_user');
select t.eq('Raju removed', jsonb_array_length(public.vendor_remove_staff(t.id('raju_id'))->'staff'), 1);
select t.as_user('s_user');
select t.eq('removed staff: no shop', public.staff_me(), null::jsonb);
select t.fails('removed staff: no orders', $$select public.staff_list_orders()$$, 'Staff access');
select t.as_user('h_user');
select t.eq('he can be invited again', public.vendor_add_staff('Raju', '9811122233', 'stock')->>'code' ~ '^[0-9]{6}$', true);
reset role;
-- plan ends: staff screens close
select set_config('sndmart.storefront_admin', 'true', true);
update public.vendor_storefronts set plan_expires_at = now() - interval '1 day' where id = t.id('sf_h');
select set_config('sndmart.storefront_admin', 'false', true);
set local role authenticated;
select t.as_user('s_user2');
select t.eq('plan ended: told so', (public.staff_me()->>'plan_ok')::boolean, false);
select t.fails('plan ended: no orders', $$select public.staff_list_orders()$$, 'The shop''s plan has ended. Please talk to the owner');
reset role;

rollback;
