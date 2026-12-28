-- Tests for 20261230130000_vendor_advanced_phase4.sql (wholesale rates, product feed, API keys).
-- Run on a database that has all website migrations applied (a branch or a local copy), NEVER on production:
--   psql "$BRANCH_DB_URL" -v ON_ERROR_STOP=1 -f supabase/tests/vendor_advanced_phase4_test.sql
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
update public.products set stock_qty = 100 where vendor_id = t.id('kirana');

-- ======================= wholesale rates =======================
set local role authenticated;
select t.as_user('k_user');
select t.eq('Free: not allowed', (public.vendor_get_bulk_prices()->>'allowed')::boolean, false);
select t.fails('Free cannot set a rate', format($$select public.vendor_save_bulk_price('%s', '[{"min_qty":10,"price":55}]')$$, t.id('rice')), 'Enterprise plan');
select t.as_user('h_user');
select t.fails('Pro cannot either', format($$select public.vendor_save_bulk_price('%s', '[{"min_qty":10,"price":30}]')$$, t.id('naan')), 'Enterprise plan');
select t.eq('sized items are not listed', (select count(*)::int from jsonb_array_elements(public.vendor_get_bulk_prices()->'products') x where x->>'name' = 'Chicken Biryani'), 0);
reset role; select t.as_server();
select set_config('sndmart.storefront_admin', 'true', true);
update public.vendor_storefronts set plan = 'subscription_999', plan_tier = 'enterprise', plan_expires_at = now() + interval '30 days' where id = t.id('sf_k');
select set_config('sndmart.storefront_admin', 'false', true);
set local role authenticated;
select t.as_user('k_user');
select t.fails('rate must be below the price', format($$select public.vendor_save_bulk_price('%s', '[{"min_qty":10,"price":60}]')$$, t.id('rice')), 'A larger quantity needs a lower rate (normal rate Rs');
select t.fails('quantity from 2', format($$select public.vendor_save_bulk_price('%s', '[{"min_qty":1,"price":50}]')$$, t.id('rice')), 'Quantity');
select t.fails('same quantity twice', format($$select public.vendor_save_bulk_price('%s', '[{"min_qty":10,"price":55},{"min_qty":10,"price":50}]')$$, t.id('rice')), 'Every quantity must be different');
select t.fails('more pieces, lower rate', format($$select public.vendor_save_bulk_price('%s', '[{"min_qty":10,"price":50},{"min_qty":25,"price":55}]')$$, t.id('rice')), 'A larger quantity needs a lower rate (normal rate Rs');
select t.fails('at most 4', format($$select public.vendor_save_bulk_price('%s', '[{"min_qty":2,"price":59},{"min_qty":3,"price":58},{"min_qty":4,"price":57},{"min_qty":5,"price":56},{"min_qty":6,"price":55}]')$$, t.id('rice')), '4 rate');
select t.fails('not a number', format($$select public.vendor_save_bulk_price('%s', '[{"min_qty":"ten","price":55}]')$$, t.id('rice')), 'Number');
select t.eq('rates saved, in order', (select x->'tiers' from jsonb_array_elements(public.vendor_save_bulk_price(t.id('rice'), '[{"min_qty":25,"price":50},{"min_qty":10,"price":55}]')->'products') x where x->>'name' = 'Sona Masoori Rice'),
  '[{"price": 55, "min_qty": 10}, {"price": 50, "min_qty": 25}]'::jsonb);
select t.fails('another vendor''s product', format($$select public.vendor_save_bulk_price('%s', '[{"min_qty":10,"price":30}]')$$, t.id('naan')), 'Product not found');
select t.as_user('cust');
select t.eq('5 bags: normal rate', (public.get_website_quote(t.id('sf_k'), t.id('addr'), jsonb_build_array(t.item('rice', 5)))->>'offer_discount')::numeric, 0.00);
select t.eq('10 bags: Rs 55 each', (public.get_website_quote(t.id('sf_k'), t.id('addr'), jsonb_build_array(t.item('rice', 10)))->>'offer_discount')::numeric, 50.00);
select t.eq('25 bags: Rs 50 each', (public.get_website_quote(t.id('sf_k'), t.id('addr'), jsonb_build_array(t.item('rice', 25)))->>'offer_discount')::numeric, 250.00);
select t.eq('the line says wholesale', public.get_website_quote(t.id('sf_k'), t.id('addr'), jsonb_build_array(t.item('rice', 25)))#>>'{offers,0,kind}', 'bulk');
select t.as_user('k_user');
select public.vendor_save_flash_sale(jsonb_build_object('title', 'Rice sale', 'percent', 20, 'hours', 5, 'product_ids', jsonb_build_array(t.id('rice')))) is not null;
select t.as_user('cust');
select t.eq('a bigger flash sale wins', public.get_website_quote(t.id('sf_k'), t.id('addr'), jsonb_build_array(t.item('rice', 10)))#>>'{offers,0,kind}', 'flash');
select t.eq('flash sale 20% of 600', (public.get_website_quote(t.id('sf_k'), t.id('addr'), jsonb_build_array(t.item('rice', 10)))->>'offer_discount')::numeric, 120.00);
select t.eq('at 25 bags wholesale wins again', (public.get_website_quote(t.id('sf_k'), t.id('addr'), jsonb_build_array(t.item('rice', 25)))->>'offer_discount')::numeric, 300.00);
insert into t.ids select 'o1', id from public.checkout_website_order(t.id('sf_k'), t.id('addr'), 'cash', jsonb_build_array(t.item('rice', 25)));
select t.eq('checkout takes the same discount', (select discount_amount from public.orders where id = t.id('o1')), 300.00);
reset role;
set local role anon;
select t.eq('website shows the rates', public.get_storefront_bulk_prices(t.id('sf_k')) ? t.id('rice')::text, true);
select t.eq('hotel website has none', public.get_storefront_bulk_prices(t.id('sf_h')), '{}'::jsonb);
reset role;

-- ======================= product feed =======================
select t.as_server();
select t.eq('feed off at first', public.get_storefront_feed('sri-ram-kirana'), null::jsonb);
set local role authenticated;
select t.as_user('k_user');
select t.eq('feed on', (public.vendor_set_feed(true)->>'feed_on')::boolean, true);
reset role;
select t.eq('feed has the products', jsonb_array_length(public.get_storefront_feed('sri-ram-kirana')->'items'), 3);
select t.eq('item link', (select x->>'link' from jsonb_array_elements(public.get_storefront_feed('Sri-Ram-Kirana ')->'items') x where x->>'title' = 'Cow Ghee'),
  public.get_storefront_feed('sri-ram-kirana')->>'url' || '/item/' || t.id('ghee'));
select t.eq('brand is the shop', (select x->>'brand' from jsonb_array_elements(public.get_storefront_feed('sri-ram-kirana')->'items') x where x->>'title' = 'Eggs'), 'Sri Ram Kirana');
select t.fails('anon cannot read it directly', $$set local role anon; select public.get_storefront_feed('sri-ram-kirana')$$, 'permission');
reset role;
select set_config('sndmart.storefront_admin', 'true', true);
update public.vendor_storefronts set plan_expires_at = now() - interval '1 day' where id = t.id('sf_k');
select set_config('sndmart.storefront_admin', 'false', true);
select t.eq('plan ended: no feed', public.get_storefront_feed('sri-ram-kirana'), null::jsonb);
select t.eq('plan ended: no wholesale rate', (public.website_offer_discount((select s from public.vendor_storefronts s where s.id = t.id('sf_k')), jsonb_build_array(jsonb_build_object('product_id', t.id('rice'), 'quantity', 25, 'unit_price', 60)))->>'discount')::numeric, 0::numeric);
select set_config('sndmart.storefront_admin', 'true', true);
update public.vendor_storefronts set plan_expires_at = now() + interval '30 days' where id = t.id('sf_k');
select set_config('sndmart.storefront_admin', 'false', true);

-- ======================= API keys =======================
set local role authenticated;
select t.as_user('h_user');
select t.fails('Pro: no API key', $$select public.vendor_create_api_key('Tally')$$, 'Enterprise plan');
select t.as_user('k_user');
create temp table k(key text);
grant all on k to authenticated;
insert into k select public.vendor_create_api_key('My billing app')->>'key';
select t.eq('key looks right', (select key ~ '^snd_live_[0-9a-f]{48}$' from k), true);
select t.eq('list does not show the key', public.vendor_list_api_keys()->'keys'->0 ? 'key', false);
select t.eq('list shows its start', public.vendor_list_api_keys()#>>'{keys,0,prefix}', (select left(key, 13) from k));
select t.fails('no name', $$select public.vendor_create_api_key('  ')$$, 'The key name must have 1 to 40 characters');
reset role;
select t.eq('only the hash is kept', (select count(*)::int from public.vendor_api_keys a, k where a.key_hash = encode(extensions.digest(k.key, 'sha256'), 'hex')), 1);
insert into t.ids select 'key1', a.id from public.vendor_api_keys a, k where a.key_hash = encode(extensions.digest(k.key, 'sha256'), 'hex');
select t.eq('API: products', jsonb_array_length(public.vendor_api_read((select encode(extensions.digest(key, 'sha256'), 'hex') from k), 'products')->'data'), 3);
select t.eq('API: orders', jsonb_array_length(public.vendor_api_read((select encode(extensions.digest(key, 'sha256'), 'hex') from k), 'orders')->'data'), 1);
select t.eq('API: order items', public.vendor_api_read((select encode(extensions.digest(key, 'sha256'), 'hex') from k), 'orders')#>>'{data,0,items,0,name}', 'Sona Masoori Rice');
select t.eq('API: no phone or address', public.vendor_api_read((select encode(extensions.digest(key, 'sha256'), 'hex') from k), 'orders')->'data'->0 ?| array['address_id', 'phone', 'customer_id', 'notes'], false);
select t.eq('API: since filter', jsonb_array_length(public.vendor_api_read((select encode(extensions.digest(key, 'sha256'), 'hex') from k), 'orders', now() + interval '1 hour')->'data'), 0);
select t.eq('API: wrong key', public.vendor_api_read(repeat('0', 64), 'orders')->>'error', 'invalid_key');
select t.eq('API: unknown resource', public.vendor_api_read((select encode(extensions.digest(key, 'sha256'), 'hex') from k), 'customers')->>'error', 'unknown_resource');
select t.eq('last used is set', (select last_used_at is not null from public.vendor_api_keys where vendor_id = t.id('kirana')), true);
set local role authenticated;
select t.as_user('k_user');
select public.vendor_create_api_key('k' || g) from generate_series(2, 5) g;
select t.fails('5 keys at most', $$select public.vendor_create_api_key('six')$$, '5 key');
select t.eq('revoked', jsonb_array_length(public.vendor_revoke_api_key(t.id('key1'))->'keys'), 4);
reset role;
select t.eq('revoked key stops working', public.vendor_api_read((select encode(extensions.digest(key, 'sha256'), 'hex') from k), 'orders')->>'error', 'invalid_key');

rollback;
