-- Tests for 20261219100000_vendor_website_phase1.sql.
-- Run on a database that has the migration applied (a Supabase development branch or a local copy), NEVER on production:
--   psql "$BRANCH_DB_URL" -v ON_ERROR_STOP=1 -f supabase/tests/vendor_website_phase1_test.sql
-- Everything runs inside one transaction and is rolled back at the end, so it leaves no data behind.
-- It pretends to be different users by setting request.jwt.claims (what auth.uid() reads) and switching roles.
\set ON_ERROR_STOP 1
begin;
-- test users have no login row, so the links to auth.users are taken off for this test only (rolled back at the end)
do $$ declare c record; begin
  for c in select conrelid::regclass as t, conname from pg_constraint
            where contype = 'f' and confrelid = 'auth.users'::regclass and connamespace = 'public'::regnamespace loop
    execute format('alter table %s drop constraint %I', c.t, c.conname);
  end loop;
end $$;
-- test defaults for required columns the fixtures do not care about
alter table public.customer_addresses alter column address_line set default 'Main Road';
alter table public.delivery_partners alter column name set default 'Rider', alter column phone set default '+919000000099';
create schema if not exists t;
grant usage on schema t to anon, authenticated;
create or replace function t.eq(label text, got anyelement, want anyelement) returns void language plpgsql as $$
begin
  if got is distinct from want then raise exception 'FAIL %: got %, want %', label, got, want; end if;
  raise notice 'ok  %', label;
end $$;
create or replace function t.fails(label text, stmt text, expect text) returns void language plpgsql as $$
begin
  begin execute stmt;
  exception when others then
    if sqlerrm ilike '%' || expect || '%' then raise notice 'ok  % (%)', label, sqlerrm; return; end if;
    raise exception 'FAIL %: wrong error: %', label, sqlerrm;
  end;
  raise exception 'FAIL %: no error', label;
end $$;
-- the server itself: no signed-in user, allowed to move orders (what the payment functions and cron jobs do)
create function t.as_server() returns void language plpgsql as $$ begin perform set_config('request.jwt.claims', '{}', true), set_config('sndmart.internal_checkout', 'true', true); end $$;
create or replace function t.as_user(u uuid) returns void language sql as $$
  select set_config('sndmart.internal_checkout', 'false', true); select set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated')::text, true) $$;
grant execute on all functions in schema t to anon, authenticated;
create table t.ids(k text primary key, id uuid);
grant select, insert on t.ids to anon, authenticated;
create or replace function t.id(k text) returns uuid language sql stable as $$ select id from t.ids where ids.k = $1 $$;
grant execute on function t.id(text) to anon, authenticated;

-- ---------- fixtures (as the database owner) ----------
insert into t.ids values ('city', gen_random_uuid()), ('vendor_user', gen_random_uuid()), ('vendor', gen_random_uuid()),
  ('cust', gen_random_uuid()), ('cust2', gen_random_uuid()), ('admin', gen_random_uuid()),
  ('p1', gen_random_uuid()), ('p2', gen_random_uuid()), ('p3', gen_random_uuid()), ('p4', gen_random_uuid()), ('p5', gen_random_uuid()), ('cat2', gen_random_uuid()), ('half', gen_random_uuid()), ('full', gen_random_uuid()),
  ('cat', gen_random_uuid()), ('addr_near', gen_random_uuid()), ('addr_far', gen_random_uuid()), ('addr2', gen_random_uuid());
insert into public.cities(id, name) values (t.id('city'), 'Test City');
-- this file checks the parts without the online payment fee and with a 0% plan; the fees have their own test (website_plans_credits_test.sql)
insert into public.website_channel_settings(city_id, subscription_price, online_fee_percent, ai_welcome_credits, subscription_plan_enabled) values (t.id('city'), 999, 0, 0, false);
update public.website_plan_tiers set commission_percent = 0 where tier <> 'free';
insert into public.profiles(id, full_name, phone, role, is_active, city_id) values
  (t.id('vendor_user'), 'Hotel Owner', '+919000000001', 'vendor', true, t.id('city')),
  (t.id('cust'), 'Asha', '+919000000002', 'customer', true, t.id('city')),
  (t.id('cust2'), 'Ravi', '+919000000003', 'customer', true, t.id('city')),
  (t.id('admin'), 'Admin', '+919000000009', 'super_admin', true, null);
insert into public.user_role_memberships(user_id, role, city_id) values (t.id('cust'), 'customer', t.id('city')), (t.id('cust2'), 'customer', t.id('city')) on conflict do nothing;
insert into public.vendors(id, user_id, name, vendor_type, latitude, longitude, city_id, is_open, is_active, approval_status, commission_percent)
values (t.id('vendor'), t.id('vendor_user'), 'Biryani House', 'hotel', 15.0, 75.0, t.id('city'), true, true, 'approved', 15);
insert into public.categories(id, name, slug, vendor_type, sort_order, vendor_id) values (t.id('cat'), 'Biryani', 'biryani', 'hotel', 1, t.id('vendor')), (t.id('cat2'), 'Snacks', 'snacks', 'hotel', 2, t.id('vendor'));
insert into public.products(id, vendor_id, category_id, name, price) values
  (t.id('p1'), t.id('vendor'), t.id('cat'), 'Chicken Biryani', 200),
  (t.id('p2'), t.id('vendor'), t.id('cat'), 'Mutton Biryani', 120),
  (t.id('p3'), t.id('vendor'), null, 'Water Bottle', 50),
  (t.id('p4'), t.id('vendor'), t.id('cat'), 'Raita', 40),
  (t.id('p5'), t.id('vendor'), t.id('cat2'), 'Samosa', 30);
insert into public.product_variants(id, product_id, label, price) values (t.id('half'), t.id('p2'), 'Half', 120), (t.id('full'), t.id('p2'), 'Full', 200);
-- near address ~3 km north, far address ~7.2 km north of the hotel
insert into public.customer_addresses(id, user_id, label, recipient_name, phone, lat, lng, city_id) values
  (t.id('addr_near'), t.id('cust'), 'Home', 'Asha', '+919000000002', 15.02698, 75.0, t.id('city')),
  (t.id('addr_far'), t.id('cust'), 'Office', 'Asha', '+919000000002', 15.06475, 75.0, t.id('city')),
  (t.id('addr2'), t.id('cust2'), 'Home', 'Ravi', '+919000000003', 15.01, 75.0, t.id('city'));
-- an ordinary app order from cust2 (its number must never show on the website customer list)
insert into public.orders(customer_id, vendor_id, address_id, city_id, subtotal, total_amount, status) values (t.id('cust2'), t.id('vendor'), t.id('addr2'), t.id('city'), 100, 100, 'delivered');

-- ---------- the delivery charge rule ----------
select t.eq('charge 0 km', public.website_delivery_charge(t.id('city'), 0), 50::numeric);
select t.eq('charge 5 km', public.website_delivery_charge(t.id('city'), 5), 50::numeric);
select t.eq('charge 5.5 km = 6 km', public.website_delivery_charge(t.id('city'), 5.5), 60::numeric);
select t.eq('charge 7.2 km = 8 km', public.website_delivery_charge(t.id('city'), 7.2), 80::numeric);
select t.eq('charge 10 km', public.website_delivery_charge(t.id('city'), 10), 100::numeric);

-- ---------- vendor turns on the website ----------
set local role authenticated;
select t.as_user(t.id('vendor_user'));
select t.eq('vendor eligible', (public.vendor_get_my_website()->>'eligible')::boolean, true);
select t.eq('suggested slug', public.vendor_get_my_website()->>'suggested_slug', 'biryani-house');
select t.eq('slug: brand name blocked', (public.vendor_check_website_slug('swiggy-biryani')->>'available')::boolean, false);
select t.eq('slug: reserved word', (public.vendor_check_website_slug('www')->>'available')::boolean, false);
select t.eq('slug: too short', (public.vendor_check_website_slug('ab')->>'available')::boolean, false);
select t.eq('slug: free', (public.vendor_check_website_slug('Biryani-House')->>'available')::boolean, true);
select t.fails('Rs 999 plan is not open yet', $$select public.vendor_save_website('{"plan":"subscription_999"}')$$, 'The Rs');
select t.fails('bad colour', $$select public.vendor_save_website('{"theme_color":"red"}')$$, 'RRGGBB');
select t.eq('go live', public.vendor_save_website('{"slug":"biryani-house","status":"live","customer_delivery_fee_mode":"free_above","customer_delivery_fee":30,"free_delivery_above":300,"website_discount_percent":10,"theme_color":"#E23744"}')#>>'{storefront,status}', 'live');
insert into t.ids select 'sf', id from public.vendor_storefronts where slug = 'biryani-house';
select t.eq('5% plan commission', (public.vendor_get_my_website()#>>'{storefront,website_commission_percent}')::numeric, 5::numeric);
select t.eq('break-even orders (avg 100)', (public.vendor_get_my_website()->>'break_even_orders')::numeric, 200::numeric);
select t.fails('vendor cannot write storefront table', $$update public.vendor_storefronts set website_commission_percent = 0$$, 'permission denied');
select t.fails('vendor cannot write price table', $$insert into public.product_channel_prices(vendor_id, product_id, price) values (t.id('vendor'), t.id('p1'), 1)$$, 'permission denied');

-- website rates: Chicken 180, Water hidden, Mutton Full 190, Mutton Half = 10% off 120 = 108
select t.eq('save rates', (public.vendor_set_website_prices(jsonb_build_array(
  jsonb_build_object('product_id', t.id('p1'), 'price', 180),
  jsonb_build_object('product_id', t.id('p3'), 'website_available', false),
  jsonb_build_object('product_id', t.id('p2'), 'variant_id', t.id('full'), 'price', 190)))->>'saved')::int, 3);
select t.eq('rates list: chicken', (select (i->>'website_price')::numeric from jsonb_array_elements(public.vendor_list_website_prices()->'items') i where i->>'name' = 'Chicken Biryani'), 180::numeric);
select t.fails('cannot price another hotel''s item', format($$select public.vendor_set_website_prices('[{"product_id":"%s","price":10}]')$$, gen_random_uuid()), 'not found');

-- ---------- storefront (no login) ----------
reset role; select t.as_server();
set local role anon;
select set_config('request.jwt.claims', '{"role":"anon"}', true);
select t.eq('storefront by host', public.get_storefront('biryani-house.sndmart.in')->>'slug', 'biryani-house');
select t.eq('storefront by messy url', public.get_storefront('https://WWW.Biryani-House.sndmart.in:443/menu')->>'slug', 'biryani-house');
select t.eq('storefront accepting', (public.get_storefront('biryani-house')->>'accepting_orders')::boolean, true);
select t.eq('unknown host', public.get_storefront('nobody.sndmart.in'), null::jsonb);
select t.eq('storefront hides wallet', public.get_storefront('biryani-house') ? 'wallet_balance', false);
select t.eq('menu: chicken at website rate', (select (i->>'price')::numeric from jsonb_array_elements(public.get_storefront_menu(t.id('sf'))->0->'items') i where i->>'name' = 'Chicken Biryani'), 180::numeric);
select t.eq('menu: water hidden', (select count(*) from jsonb_array_elements(public.get_storefront_menu(t.id('sf'))) c, jsonb_array_elements(c->'items') i where i->>'name' = 'Water Bottle'), 0::bigint);
select t.eq('menu: half = 10% off', (select (v->>'price')::numeric from jsonb_array_elements(public.get_storefront_menu(t.id('sf'))->0->'items') i, jsonb_array_elements(i->'variants') v where v->>'label' = 'Half'), 108::numeric);
select t.eq('menu: full custom', (select (v->>'price')::numeric from jsonb_array_elements(public.get_storefront_menu(t.id('sf'))->0->'items') i, jsonb_array_elements(i->'variants') v where v->>'label' = 'Full'), 190::numeric);
select t.fails('anon cannot check out', format($$select public.checkout_website_order('%s', null, 'cash', '[]')$$, t.id('sf')), 'permission denied');
select t.fails('anon cannot read storefront table', $$select * from public.vendor_storefronts$$, 'permission denied');

-- ---------- customer orders on the website ----------
reset role; select t.as_server();
set local role authenticated;
select t.as_user(t.id('cust'));
select t.eq('quote total', (public.get_website_quote(t.id('sf'), t.id('addr_near'), jsonb_build_array(
  jsonb_build_object('product_id', t.id('p1'), 'quantity', 2), jsonb_build_object('product_id', t.id('p2'), 'variant_id', t.id('half'), 'quantity', 1)))->>'total')::numeric, 468::numeric);
create temp table o1 as select * from public.checkout_website_order(t.id('sf'), t.id('addr_near'), 'cash', jsonb_build_array(
  jsonb_build_object('product_id', t.id('p1'), 'quantity', 2), jsonb_build_object('product_id', t.id('p2'), 'variant_id', t.id('half'), 'quantity', 1)));
select t.eq('order channel', (select channel from o1), 'website');
select t.eq('order storefront', (select storefront_id from o1), t.id('sf'));
select t.eq('subtotal at website rates', (select subtotal from o1), 468::numeric);
select t.eq('free delivery above 300', (select delivery_fee from o1), 0::numeric);
select t.eq('no Sndmart fees on website', (select handling_fee + platform_fee from o1), 0::numeric);
select t.eq('total', (select total_amount from o1), 468::numeric);
select t.eq('5% commission', (select commission_amount from o1), 23.40::numeric);
select t.eq('vendor amount', (select vendor_amount from o1), 444.60::numeric);
select t.eq('Sndmart delivery charge (3 km)', (select vendor_delivery_charge from o1), 50::numeric);
select t.eq('item stored at website price', (select unit_price from public.order_items where order_id = (select id from o1) and product_id = t.id('p1')), 180::numeric);
select t.eq('a Sndmart rider delivers it, so the City Admin accepts first and the shop is told after that', (select count(*) from public.notifications where user_id = t.id('vendor_user') and data->>'order_id' = (select id from o1)::text), 0::bigint);
select t.fails('duplicate order blocked', format($$select public.checkout_website_order('%s', '%s', 'cash', '[{"product_id":"%s","quantity":2},{"product_id":"%s","variant_id":"%s","quantity":1}]')$$,
  t.id('sf'), t.id('addr_near'), t.id('p1'), t.id('p2'), t.id('half')), 'This order was placed just now. Check "My Orders" before you order again');
create temp table o2 as select * from public.checkout_website_order(t.id('sf'), t.id('addr_far'), 'upi', jsonb_build_array(jsonb_build_object('product_id', t.id('p2'), 'variant_id', t.id('half'), 'quantity', 1)));
select t.eq('small order pays hotel fee', (select delivery_fee from o2), 30::numeric);
select t.eq('small order total', (select total_amount from o2), 138::numeric);
select t.eq('7.2 km charge 80', (select vendor_delivery_charge from o2), 80::numeric);
select t.fails('hidden item cannot be ordered', format($$select public.checkout_website_order('%s', '%s', 'cash', '[{"product_id":"%s","quantity":1}]')$$, t.id('sf'), t.id('addr_near'), t.id('p3')), 'not sold on this website');
select t.fails('card not allowed', format($$select public.checkout_website_order('%s', '%s', 'card', '[{"product_id":"%s","quantity":1}]')$$, t.id('sf'), t.id('addr_near'), t.id('p1')), 'UPI or Cash');
select t.fails('someone else''s address', format($$select public.checkout_website_order('%s', '%s', 'cash', '[{"product_id":"%s","quantity":1}]')$$, t.id('sf'), t.id('addr2'), t.id('p1')), 'delivery address');
-- (each API call is its own transaction in production; clear the checkout flag this test transaction still carries)
select set_config('sndmart.internal_checkout', 'false', true);
select t.fails('customer cannot move order to app channel', format($$update public.orders set channel = 'app' where id = '%s'$$, (select id from o1)), 'only be changed by the server');
select t.fails('customer cannot lower delivery charge', format($$update public.orders set vendor_delivery_charge = 0 where id = '%s'$$, (select id from o1)), 'only be changed by the server');

-- ---------- delivery debits the wallet ----------
reset role; select t.as_server();
update public.orders set status = 'delivered' where id = (select id from o1);
select t.eq('credit on delivery', (select amount from public.vendor_wallet_transactions where order_id = (select id from o1) and type = 'credit'), 444.60::numeric);
select t.eq('delivery charge debited', (select amount from public.vendor_wallet_transactions where order_id = (select id from o1) and type = 'website_delivery_charge'), 50::numeric);
select t.eq('balance after delivery', public.vendor_wallet_balance(t.id('vendor')), 394.60::numeric);
update public.orders set status = 'delivered' where id = (select id from o1);
select t.eq('charge only once', (select count(*) from public.vendor_wallet_transactions where order_id = (select id from o1) and type = 'website_delivery_charge'), 1::bigint);
-- Sndmart-paid rewards skip website orders
select t.eq('no scratch card on a website order', (select count(*) from public.scratch_cards where order_id = (select id from o1)), 0::bigint);

-- ---------- wallet floor (-300) and alert (-200) ----------
insert into public.vendor_wallet_transactions(vendor_id, type, amount, description) values (t.id('vendor'), 'adjustment', -634.60, 'test: bring balance to -240');
select t.eq('balance -240', public.vendor_wallet_balance(t.id('vendor')), -240::numeric);
set local role authenticated;
select t.as_user(t.id('cust'));
select t.eq('-240 - 50 = -290 still allowed', (select channel from public.checkout_website_order(t.id('sf'), t.id('addr_near'), 'cash', jsonb_build_array(jsonb_build_object('product_id', t.id('p1'), 'quantity', 1)))), 'website');
select t.fails('-240 - 80 = -320 is refused', format($$select public.checkout_website_order('%s', '%s', 'cash', '[{"product_id":"%s","quantity":3}]')$$, t.id('sf'), t.id('addr_far'), t.id('p4')), 'This website is not taking orders now. Please try again later');
reset role; select t.as_server();
update public.orders set payment_status = 'paid' where id = (select id from o2);
update public.orders set status = 'delivered' where id = (select id from o2);  -- +108-5.40+30 = 132.60, -80
select t.eq('wallet note shows the customer delivery fee', (select description from public.vendor_wallet_transactions where order_id = (select id from o2) and type = 'credit') like '%+ delivery fee Rs 30 = Rs 132.6 credited%', true);
select t.eq('balance after far order', public.vendor_wallet_balance(t.id('vendor')), -187.40::numeric);
select t.eq('no alert above -200', (select count(*) from public.notifications where user_id = t.id('vendor_user') and data->>'type' = 'website_wallet_low'), 0::bigint);
insert into public.vendor_wallet_transactions(vendor_id, type, amount, description) values (t.id('vendor'), 'adjustment', -72.60, 'test: bring balance to -260');
select t.eq('closed at -260 (next order would pass -300)', (public.get_storefront('biryani-house')->>'accepting_orders')::boolean, false);
-- deliver the -290 order: balance -260 + 171 - 50 = -139 -> fine; then force an alert case
update public.orders set payment_status = 'paid' where channel = 'website' and status = 'pending' and payment_method = 'upi' and vendor_id = t.id('vendor');
update public.orders set status = 'delivered' where channel = 'website' and status = 'pending' and vendor_id = t.id('vendor');
select t.eq('back open after order credit', (public.get_storefront('biryani-house')->>'accepting_orders')::boolean, true);
insert into public.vendor_wallet_transactions(vendor_id, type, amount, description) values (t.id('vendor'), 'adjustment', -100, 'test');
insert into public.orders(customer_id, vendor_id, address_id, city_id, subtotal, total_amount, commission_amount, vendor_amount, channel, storefront_id, vendor_delivery_charge, status)
values (t.id('cust'), t.id('vendor'), t.id('addr_near'), t.id('city'), 10, 10, 0, 0, 'website', t.id('sf'), 50, 'ready');
update public.orders set status = 'delivered' where status = 'ready' and channel = 'website';
select t.eq('alert sent at or below -200', (select count(*) from public.notifications where user_id = t.id('vendor_user') and data->>'type' = 'website_wallet_low'), 1::bigint);

-- ---------- website customers: only this website's ----------
set local role authenticated;
select t.as_user(t.id('vendor_user'));
select t.eq('website customer listed', (select count(*) from jsonb_array_elements(public.vendor_get_website_customers()) c where c->>'customer_id' = t.id('cust')::text), 1::bigint);
select t.eq('no number, because Sndmart riders delivered', (select count(*) from jsonb_array_elements(public.vendor_get_website_customers()) c where c->>'phone' is not null), 0::bigint);
select t.eq('app customer not listed', (select count(*) from jsonb_array_elements(public.vendor_get_website_customers()) c where c->>'customer_id' = t.id('cust2')::text), 0::bigint);
select t.eq('delivery charges list', jsonb_array_length(public.vendor_website_delivery_charges()) >= 2, true);
select t.as_user(t.id('cust'));
select t.fails('customer is not a vendor', $$select public.vendor_get_website_customers()$$, 'Vendor access required');
select t.fails('customer cannot list storefronts', $$select public.admin_list_storefronts()$$, 'Not allowed');


-- ---------- settings and customisation ----------
reset role; select t.as_server();
insert into public.vendor_wallet_transactions(vendor_id, type, amount, description) values (t.id('vendor'), 'adjustment', 1000, 'test: top up');
set local role authenticated;
select t.as_user(t.id('vendor_user'));
select t.fails('bad instagram link', $$select public.vendor_save_website('{"instagram_url":"http://insta.example/x"}')$$, 'instagram.com');
select t.fails('cash and UPI both off', $$select public.vendor_save_website('{"accept_cash":false,"accept_upi":false}')$$, 'Keep at least one on: cash or UPI');
select t.fails('only an opening time', $$select public.vendor_save_website('{"website_open_time":"10:00"}')$$, 'Enter both the opening and the closing time, or leave both empty');
select t.fails('bad phone', $$select public.vendor_save_website('{"contact_phone":"12345"}')$$, '10 digit');
select t.eq('save settings', public.vendor_save_website(jsonb_build_object(
  'min_order_amount', 150, 'delivery_radius_km', 6, 'accept_cash', false,
  'about', 'Family restaurant since 1998', 'announcement', '10% off on your first order', 'contact_phone', '98765 43210',
  'whatsapp_phone', '+919876543210', 'instagram_url', 'https://instagram.com/biryani_house', 'seo_title', 'Biryani House, order online',
  'category_order', jsonb_build_array(t.id('cat2'), t.id('cat'))))#>>'{storefront,about}', 'Family restaurant since 1998');
select t.eq('phone spaces removed', (select contact_phone from public.vendor_storefronts where id = t.id('sf')), '9876543210');
select t.eq('categories in website order', (select string_agg(c->>'name', ',' order by ord) from jsonb_array_elements(public.vendor_list_website_categories()) with ordinality x(c, ord)), 'Snacks,Biryani');
reset role; select t.as_server();
set local role anon;
select t.eq('website shows about', public.get_storefront('biryani-house')->>'about', 'Family restaurant since 1998');
select t.eq('website shows offer line', public.get_storefront('biryani-house')->>'announcement', '10% off on your first order');
select t.eq('website shows instagram', public.get_storefront('biryani-house')#>>'{contact,instagram}', 'https://instagram.com/biryani_house');
select t.eq('website shows min order', (public.get_storefront('biryani-house')#>>'{rules,min_order}')::numeric, 150::numeric);
select t.eq('website shows cash off', (public.get_storefront('biryani-house')#>>'{rules,cash}')::boolean, false);
select t.eq('menu follows category order', public.get_storefront_menu(t.id('sf'))->0->>'category', 'Snacks');
reset role; select t.as_server();
set local role authenticated;
select t.as_user(t.id('cust'));
select set_config('sndmart.internal_checkout', 'false', true);
select t.fails('cash refused when hotel takes UPI only', format($$select public.checkout_website_order('%s', '%s', 'cash', '[{"product_id":"%s","quantity":5}]')$$, t.id('sf'), t.id('addr_near'), t.id('p5')), 'This website has no cash on delivery. Please pay by UPI');
select t.fails('below minimum order', format($$select public.checkout_website_order('%s', '%s', 'upi', '[{"product_id":"%s","quantity":2}]')$$, t.id('sf'), t.id('addr_near'), t.id('p5')), 'minimum order');
select t.fails('beyond hotel''s km limit', format($$select public.checkout_website_order('%s', '%s', 'upi', '[{"product_id":"%s","quantity":6}]')$$, t.id('sf'), t.id('addr_far'), t.id('p5')), '6 km');
select t.eq('quote says minimum order', public.get_website_quote(t.id('sf'), t.id('addr_near'), jsonb_build_array(jsonb_build_object('product_id', t.id('p5'), 'quantity', 2)))->>'problem', 'The minimum order on this website is Rs 150.');
select t.eq('UPI order within the limits', (select subtotal from public.checkout_website_order(t.id('sf'), t.id('addr_near'), 'upi', jsonb_build_array(jsonb_build_object('product_id', t.id('p5'), 'quantity', 6)))), 162::numeric);  -- 6 x (30 less 10%)
-- hide a category
select t.as_user(t.id('vendor_user'));
select t.eq('hide Snacks', jsonb_typeof(public.vendor_save_website(jsonb_build_object('hidden_category_ids', jsonb_build_array(t.id('cat2'))))), 'object');
select t.eq('Snacks marked hidden', (select (c->>'hidden')::boolean from jsonb_array_elements(public.vendor_list_website_categories()) c where c->>'name' = 'Snacks'), true);
select t.eq('hidden category not on the menu', (select count(*) from jsonb_array_elements(public.get_storefront_menu(t.id('sf'))) c where c->>'category' = 'Snacks'), 0::bigint);
select t.as_user(t.id('cust'));
select t.fails('hidden category cannot be ordered', format($$select public.checkout_website_order('%s', '%s', 'upi', '[{"product_id":"%s","quantity":1},{"product_id":"%s","quantity":9}]')$$, t.id('sf'), t.id('addr_near'), t.id('p1'), t.id('p5')), 'not sold on this website');
-- website hours: a window that is never "now", then cleared
select t.as_user(t.id('vendor_user'));
select public.vendor_save_website(jsonb_build_object('hidden_category_ids', '[]'::jsonb,
  'website_open_time', to_char((now() at time zone 'Asia/Kolkata') + interval '2 hours', 'HH24:MI'),
  'website_close_time', to_char((now() at time zone 'Asia/Kolkata') + interval '3 hours', 'HH24:MI')));
select t.eq('closed outside website hours', (public.vendor_get_my_website()->>'accepting_orders')::boolean, false);
select t.eq('reason names the hours', public.vendor_get_my_website()->>'closed_reason' like 'This website takes orders from %', true);
select public.vendor_save_website('{"website_open_time":"","website_close_time":""}');
select t.eq('open again without hours', (public.vendor_get_my_website()->>'accepting_orders')::boolean, true);
-- overnight hours (6 PM to 2 AM)
reset role; select t.as_server();
select t.eq('no hours set = always within hours', public.storefront_within_hours(null::public.vendor_storefronts, now()), true);
update public.vendor_storefronts set website_open_time = '18:00', website_close_time = '02:00' where id = t.id('sf');
select t.eq('overnight: 11 PM open', public.storefront_within_hours((select v from public.vendor_storefronts v where id = t.id('sf')), '2026-12-19 23:00+05:30'), true);
select t.eq('overnight: 1 AM open', public.storefront_within_hours((select v from public.vendor_storefronts v where id = t.id('sf')), '2026-12-20 01:00+05:30'), true);
select t.eq('overnight: noon closed', public.storefront_within_hours((select v from public.vendor_storefronts v where id = t.id('sf')), '2026-12-20 12:00+05:30'), false);
update public.vendor_storefronts set website_open_time = null, website_close_time = null where id = t.id('sf');

-- ---------- dashboard ----------
update public.orders set payment_status = 'paid' where channel = 'website' and status = 'pending' and payment_method = 'upi' and vendor_id = t.id('vendor');
update public.orders set status = 'delivered' where channel = 'website' and status = 'pending' and vendor_id = t.id('vendor');
set local role authenticated;
select t.as_user(t.id('vendor_user'));
select t.eq('dashboard orders', (public.vendor_website_dashboard(30)->>'orders')::int >= 4, true);
select t.eq('dashboard daily points', jsonb_array_length(public.vendor_website_dashboard(30)->'daily'), 30);
select t.eq('dashboard today has the orders', (public.vendor_website_dashboard(1)->'daily'->0->>'orders')::int >= 4, true);
select t.eq('dashboard top item', public.vendor_website_dashboard(30)->'top_items'->0->>'name', 'Samosa');
select t.eq('dashboard new customers', (public.vendor_website_dashboard(30)->>'new_customers')::int, 1);
select t.eq('dashboard repeat customers', (public.vendor_website_dashboard(30)->>'repeat_customers')::int, 1);
select t.eq('dashboard net = vendor amount - charges', (public.vendor_website_dashboard(30)->>'net_earning')::numeric,
  (select sum(vendor_amount - vendor_delivery_charge) from public.orders where channel = 'website' and status = 'delivered'));
select t.as_user(t.id('cust'));
select t.fails('customer cannot read the dashboard', $$select public.vendor_website_dashboard(30)$$, 'Vendor access required');
reset role; select t.as_server();
set local role authenticated;

-- ---------- design: templates, draft, preview, publish, versions ----------
reset role; select t.as_server();
set local role authenticated;
select t.as_user(t.id('vendor_user'));
select t.eq('4 starter templates', jsonb_array_length(public.vendor_get_website_design()->'templates'), 4);
select t.eq('starts on the first template', public.vendor_get_website_design()#>>'{draft,layout}', 'classic');
select t.eq('nothing unpublished yet', (public.vendor_get_website_design()->>'has_unpublished_changes')::boolean, false);
select t.eq('save draft', (public.vendor_save_website_design(jsonb_build_object(
  'colors', jsonb_build_object('primary', '#123ABC'), 'hero', jsonb_build_object('style', 'banner', 'title', 'Best biryani in town', 'image_url', 'https://zennmoughfhennwgecgo.supabase.co/storage/v1/object/public/restaurant-images/v1/hero.jpg'),
  'featured_product_ids', jsonb_build_array(t.id('p1'), gen_random_uuid()),
  'sections', jsonb_build_array(jsonb_build_object('type', 'menu', 'visible', false), jsonb_build_object('type', 'hero', 'visible', true), jsonb_build_object('type', 'junk'))))
  ->>'has_unpublished_changes')::boolean, true);
select t.eq('colour lower-cased', public.vendor_get_website_design()#>>'{draft,colors,primary}', '#123abc');
select t.eq('menu is always shown', (select (x->>'visible')::boolean from jsonb_array_elements(public.vendor_get_website_design()#>'{draft,sections}') x where x->>'type' = 'menu'), true);
select t.eq('section order kept, all 12 kinds', (select array_agg(x->>'type') from jsonb_array_elements(public.vendor_get_website_design()#>'{draft,sections}') x)::text,
  '{menu,hero,announcement,featured,gallery,about,hours,contact,map,categories,highlights,steps}');
select t.eq('only own items featured', public.vendor_get_website_design()#>'{draft,featured_product_ids}', jsonb_build_array(t.id('p1')));
select t.fails('bad colour', $$select public.vendor_save_website_design('{"colors":{"primary":"red"}}')$$, 'RRGGBB');
select t.fails('outside photo link', $$select public.vendor_save_website_design('{"gallery":["https://evil.example/x.jpg"]}')$$, 'upload');
select t.fails('long banner heading', format($$select public.vendor_save_website_design('{"hero":{"title":"%s"}}')$$, repeat('x', 61)), 'The banner heading can have up to 60 characters');
select t.eq('gallery photo saved', jsonb_array_length(public.vendor_save_website_design(jsonb_build_object('gallery', jsonb_build_array('https://zennmoughfhennwgecgo.supabase.co/storage/v1/object/public/restaurant-images/v1/hero.jpg')))#>'{draft,gallery}'), 1);
create temp table pv as select public.vendor_get_website_design()->>'preview_url' as url;
grant select on pv to anon, authenticated;
reset role; select t.as_server();
set local role anon;
select t.eq('customers do not see the draft yet', public.get_storefront('biryani-house')#>>'{design,hero,title}', null::text);
select t.eq('preview link shows the draft', public.get_storefront_preview('biryani-house', (select split_part(url, 'preview=', 2) from pv))#>>'{design,hero,title}', 'Best biryani in town');
select t.eq('wrong preview token', public.get_storefront_preview('biryani-house', 'aaaaaaaaaaaaaaaaaaaaaaaa'), null::jsonb);
reset role; select t.as_server();
set local role authenticated;
select t.as_user(t.id('vendor_user'));
select t.eq('publish = version 1', (public.vendor_publish_website_design()->>'design_version')::int, 1);
reset role; select t.as_server();
set local role anon;
select t.eq('customers see the published banner', public.get_storefront('biryani-house')#>>'{design,hero,title}', 'Best biryani in town');
select t.eq('menu still served', jsonb_array_length(public.get_storefront_menu(t.id('sf'))) > 0, true);
reset role; select t.as_server();
set local role authenticated;
select t.as_user(t.id('vendor_user'));
select t.eq('switch template keeps banner text', public.vendor_apply_website_template('modern', true)#>>'{draft,hero,title}', 'Best biryani in town');
select t.eq('switch template takes its layout', public.vendor_get_website_design()#>>'{draft,layout}', 'modern');
select t.eq('switch template takes its colours', public.vendor_get_website_design()#>>'{draft,colors,primary}', '#2563eb');
select t.eq('publish = version 2', (public.vendor_publish_website_design()->>'design_version')::int, 2);
select t.eq('two versions kept', jsonb_array_length(public.vendor_get_website_design()->'versions'), 2);
select t.eq('restore version 1 brings back its layout', public.vendor_restore_website_version(1)#>>'{draft,layout}', 'classic');
select t.eq('restored colour in draft', public.vendor_get_website_design()#>>'{draft,colors,primary}', '#123abc');
select t.eq('discard draft', (public.vendor_discard_website_draft()->>'has_unpublished_changes')::boolean, false);
select t.fails('unknown version', $$select public.vendor_restore_website_version(99)$$, 'This version was not found');
select t.eq('new preview link', (select url from pv) <> public.vendor_reset_website_preview_link()->>'preview_url', true);
select t.fails('domain needs the Rs 999 plan', $$select public.vendor_set_website_domain('biryanihouse.in')$$, 'monthly plan');
select t.as_user(t.id('cust'));
select t.fails('customer cannot edit a design', $$select public.vendor_save_website_design('{}')$$, 'Vendor access required');
select t.fails('customer cannot add templates', $$select public.admin_save_website_template('{"key":"x1x","name":"X","layout":"bold"}')$$, 'Not allowed');
select t.as_user(t.id('admin'));
select t.eq('admin adds a template', public.admin_save_website_template(jsonb_build_object('key', 'festive', 'name', 'Festive', 'layout', 'bold',
  'defaults', jsonb_build_object('colors', jsonb_build_object('primary', '#b91c1c'), 'font', 'playfair', 'menu_style', 'grid'), 'sort_order', 50))->>'layout', 'bold');
select t.fails('template with a bad layout', $$select public.admin_save_website_template('{"key":"odd","name":"Odd","layout":"zigzag"}')$$, 'layout');
select t.eq('admin lists the 6 first, 39 category and 1 own template', jsonb_array_length(public.admin_list_website_templates()), 46);
select t.eq('admin hides a template', (public.admin_save_website_template('{"key":"festive","is_active":false}')->>'is_active')::boolean, false);
select t.as_user(t.id('vendor_user'));
select t.eq('hidden template not offered', jsonb_array_length(public.vendor_list_website_templates()), 4);
select t.fails('hidden template cannot be applied', $$select public.vendor_apply_website_template('festive')$$, 'This template is no longer available');
reset role; select t.as_server();
set local role authenticated;
-- ---------- admin: plan, suspend ----------
select t.as_user(t.id('admin'));
select t.eq('admin sees website', jsonb_array_length(public.admin_list_storefronts()), 1);
select t.eq('wallet reconciliation has no difference', (public.city_admin_vendor_wallet_reconciliation(t.id('city'))->0->>'difference')::numeric, 0::numeric);
select t.eq('admin moves to Rs 999 plan: 0%', (public.admin_set_storefront_plan(t.id('sf'), 'subscription_999')->>'website_commission_percent')::numeric, 0::numeric);
select t.eq('back to 5% plan gets the city rate again', (public.admin_set_storefront_plan(t.id('sf'), 'commission_5')->>'website_commission_percent')::numeric, 5::numeric);
select t.eq('admin special rate kept', (public.admin_set_storefront_plan(t.id('sf'), 'commission_5', 3)->>'website_commission_percent')::numeric, 3::numeric);
select t.eq('admin moves to Rs 999 plan again', (public.admin_set_storefront_plan(t.id('sf'), 'subscription_999')->>'website_commission_percent')::numeric, 0::numeric);
-- ---------- custom domain (Rs 999 plan) ----------
select t.as_user(t.id('vendor_user'));
select t.eq('add domain', public.vendor_set_website_domain('https://www.BiryaniHouse.in/')->>'domain', 'biryanihouse.in');
select t.eq('domain pending', public.vendor_get_website_domain()->>'status', 'pending');
select t.eq('one DNS record, for the www address', public.vendor_get_website_domain()->'records', '[{"type": "CNAME", "name": "www", "value": "stores.sndmart.in"}]'::jsonb);
select t.fails('sndmart domain refused', $$select public.vendor_set_website_domain('shop.sndmart.in')$$, 'This domain cannot be connected. Enter your own shop''s domain');
select t.fails('bad domain', $$select public.vendor_set_website_domain('not a domain')$$, 'biryanihouse.in');
reset role; select t.as_server();
set local role anon;
select t.eq('unverified domain does not open the site', public.get_storefront('biryanihouse.in'), null::jsonb);
reset role; select t.as_server();
set local role authenticated;
select t.as_user(t.id('vendor_user'));
select t.fails('vendor cannot verify own domain', format($$select public.admin_set_website_domain_status('%s', 'verified')$$, t.id('sf')), 'Not allowed');
select t.as_user(t.id('admin'));
select t.eq('admin sees the domain', jsonb_array_length(public.admin_list_website_domains()), 1);
select t.eq('admin verifies', (public.admin_set_website_domain_status(t.id('sf'), 'verified')->>'verified')::boolean, true);
reset role; select t.as_server();
set local role anon;
select t.eq('verified domain opens the site', public.get_storefront('www.biryanihouse.in')->>'slug', 'biryani-house');
select t.eq('site url is the domain', public.get_storefront('biryanihouse.in')->>'url', 'https://www.biryanihouse.in');
reset role; select t.as_server();
set local role authenticated;
select t.as_user(t.id('admin'));
select t.eq('back to 5% plan: the domain stays saved', public.admin_set_storefront_plan(t.id('sf'), 'commission_5')->>'custom_domain', 'biryanihouse.in');
select t.eq('back to 5% plan: but it does not open the site', public.get_storefront('biryanihouse.in'), null::jsonb);
select t.eq('back to 5% plan: the site url is the free address', public.get_storefront('biryani-house')->>'url', 'https://biryani-house.sndmart.in');
select t.eq('monthly plan once more', (public.admin_set_storefront_plan(t.id('sf'), 'subscription_999')->>'plan'), 'subscription_999');
select t.eq('admin saves city rates', (public.admin_save_website_settings(t.id('city'), '{"base_charge":60}')->>'base_charge')::numeric, 60::numeric);
reset role; select t.as_server();
select t.eq('new base charge used', public.website_delivery_charge(t.id('city'), 3), 60::numeric);
set local role authenticated;
select t.as_user(t.id('admin'));
select t.eq('suspend', public.admin_set_storefront_status(t.id('sf'), 'suspended', 'Test suspension')->>'status', 'suspended');
select t.as_user(t.id('vendor_user'));
select t.fails('vendor cannot reopen a suspended site', $$select public.vendor_save_website('{"status":"live"}')$$, 'Sndmart has stopped your website:');
select t.fails('vendor cannot change plan via admin RPC', format($$select public.admin_set_storefront_plan('%s', 'commission_5')$$, t.id('sf')), 'Not allowed');
reset role; select t.as_server();
set local role anon;
select t.eq('suspended site is gone', public.get_storefront('biryani-house'), null::jsonb);
reset role; select t.as_server();
select t.eq('no preview for a suspended site', public.get_storefront_preview('biryani-house', (select preview_token from public.vendor_storefronts limit 1)), null::jsonb);

reset role; select t.as_server();
select 'ALL VENDOR WEBSITE TESTS PASSED' as result;
rollback;
