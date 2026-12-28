-- Tests for 20261230160000_vendor_branches.sql (several branches under one owner).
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
create temp table codes(code text); grant all on codes to authenticated;
-- the kirana is the main shop, on Enterprise
select set_config('sndmart.storefront_admin', 'true', true);
update public.vendor_storefronts set plan = 'subscription_999', plan_tier = 'enterprise', plan_expires_at = now() + interval '30 days' where id = t.id('sf_k');
select set_config('sndmart.storefront_admin', 'false', true);
insert into public.products(vendor_id, name, price, mrp) values (t.id('hotel'), 'sona masoori rice ', 65, null);

set local role authenticated;
select t.as_user('h_user');
select t.eq('Pro: no branches', (public.vendor_list_branches()->>'allowed')::boolean, false);
select t.fails('Pro cannot make a code', $$select public.vendor_branch_code()$$, 'Enterprise plan');
select t.as_user('k_user');
insert into codes select public.vendor_branch_code()->>'code';
select t.eq('8-letter code', (select code ~ '^[A-Z2-9]{8}$' from codes), true);
select t.eq('code is waiting', (public.vendor_list_branches()->>'code_valid')::boolean, true);
select t.as_user('h_user');
select t.eq('wrong code', public.vendor_join_branch('Sri Ram Kirana', 'AAAAAAAA')->>'error', 'The shop name or code is wrong, or the code has expired.');
select t.eq('wrong shop name', public.vendor_join_branch('Other Shop', (select code from codes))->>'error', 'The shop name or code is wrong, or the code has expired.');
reset role;
select t.eq('the wrong try is counted', (select tries from public.vendor_branch_codes where main_vendor_id = t.id('kirana')), 1);
set local role authenticated;
select t.as_user('h_user');
select t.eq('joined', public.vendor_join_branch(' sri ram kirana ', lower((select code from codes)))->>'main_name', 'Sri Ram Kirana');
select t.eq('branch sees its main shop', public.vendor_list_branches()->>'main_name', 'Sri Ram Kirana');
select t.fails('a branch cannot make codes', $$select public.vendor_branch_code()$$, 'branch');
select t.as_user('k_user');
select t.eq('code used up', (public.vendor_list_branches()->>'code_valid')::boolean, false);
select t.eq('main sees 1 branch', jsonb_array_length(public.vendor_list_branches()->'branches'), 1);
select t.eq('branch numbers', jsonb_typeof(public.vendor_list_branches()#>'{branches,0,numbers}'), 'object');
select t.eq('branch website', public.vendor_list_branches()#>>'{branches,0,website}' like 'https://biryani-house.%', true);
select t.eq('same name gets the main price', (public.vendor_sync_branch_prices(t.id('hotel'))->>'changed')::int, 1);
select t.eq('price copied', (select price from public.products where vendor_id = t.id('hotel') and name = 'sona masoori rice '), 60.00);
select t.eq('second time nothing changes', (public.vendor_sync_branch_prices(t.id('hotel'))->>'changed')::int, 0);
select t.fails('not my branch', format($$select public.vendor_sync_branch_prices('%s')$$, t.id('kirana')), 'Branch not found');
select t.as_user('cust');
select t.fails('customers cannot', $$select public.vendor_list_branches()$$, 'Vendor access');
reset role;
set local role anon;
select t.eq('hotel website shows the kirana', public.get_storefront_branches(t.id('sf_h'))->0->>'name', 'Sri Ram Kirana');
select t.eq('kirana website shows the hotel', public.get_storefront_branches(t.id('sf_k'))->0->>'name', 'Biryani House');
reset role;
-- the main plan ends: the websites stop showing branches
select set_config('sndmart.storefront_admin', 'true', true);
update public.vendor_storefronts set plan_expires_at = now() - interval '1 day' where id = t.id('sf_k');
select set_config('sndmart.storefront_admin', 'false', true);
select t.eq('plan ended: no branch list', public.get_storefront_branches(t.id('sf_h')), '[]'::jsonb);
set local role authenticated;
select t.as_user('h_user');
select t.eq('branch leaves', public.vendor_remove_branch()->>'role', 'main');
reset role;

rollback;
