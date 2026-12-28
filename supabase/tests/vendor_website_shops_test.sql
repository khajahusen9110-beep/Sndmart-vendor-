-- Tests: the website for shops (Kirana & Grocery, Vegetables & Fruits, Bakery & Cakes ...), not only hotels.
-- Needs every website migration up to 20261229100000. Run on a development branch or a local copy, NEVER on production:
--   psql "$BRANCH_DB_URL" -v ON_ERROR_STOP=1 -f supabase/tests/vendor_website_shops_test.sql
-- Everything runs inside one transaction and is rolled back at the end.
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
create or replace function t.as_user(u uuid) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated')::text, true) $$;
grant execute on all functions in schema t to anon, authenticated;
create table t.ids(k text primary key, id uuid);
grant select, insert on t.ids to anon, authenticated;
create or replace function t.id(k text) returns uuid language sql stable as $$ select id from t.ids where ids.k = $1 $$;
grant execute on function t.id(text) to anon, authenticated;

-- ---------- fixtures ----------
insert into t.ids values ('city', gen_random_uuid()), ('kirana_cat', gen_random_uuid()), ('bakery_cat', gen_random_uuid()), ('pharma_cat', gen_random_uuid()),
  ('k_user', gen_random_uuid()), ('kirana', gen_random_uuid()), ('b_user', gen_random_uuid()), ('bakery', gen_random_uuid()),
  ('m_user', gen_random_uuid()), ('pharma', gen_random_uuid()), ('cust', gen_random_uuid()), ('addr', gen_random_uuid()),
  ('rice', gen_random_uuid()), ('oil', gen_random_uuid()), ('oil1', gen_random_uuid()), ('oil5', gen_random_uuid()), ('eggs', gen_random_uuid()),
  ('quote', gen_random_uuid()), ('cake', gen_random_uuid()), ('wedding', gen_random_uuid()), ('photo_cake', gen_random_uuid());
insert into public.cities(id, name) values (t.id('city'), 'Test City');
-- this file checks the parts without the online payment fee and with a 0% plan; the fees have their own test (website_plans_credits_test.sql)
insert into public.website_channel_settings(city_id, subscription_price, online_fee_percent, ai_welcome_credits) values (t.id('city'), 999, 0, 0);
update public.website_plan_tiers set commission_percent = 0 where tier <> 'free';
insert into public.store_categories(id, key, name, template, is_active) values
  (t.id('kirana_cat'), 'test_kirana', 'Kirana & Grocery', 'standard', true), (t.id('bakery_cat'), 'test_bakery', 'Bakery & Cakes', 'custom', true),
  (t.id('pharma_cat'), 'test_pharma', 'Medical & Pharmacy', 'prescription', false);
insert into public.city_store_categories(city_id, category_id, is_enabled, commission_percent, cod_limit) values
  (t.id('city'), t.id('kirana_cat'), true, 5, 599), (t.id('city'), t.id('bakery_cat'), true, 10, null);
insert into public.profiles(id, full_name, phone, role, is_active, city_id) values
  (t.id('k_user'), 'Kirana Owner', '+919000000021', 'vendor', true, t.id('city')),
  (t.id('b_user'), 'Bakery Owner', '+919000000022', 'vendor', true, t.id('city')),
  (t.id('m_user'), 'Medical Owner', '+919000000023', 'vendor', true, t.id('city')),
  (t.id('cust'), 'Asha', '+919000000024', 'customer', true, t.id('city'));
insert into public.user_role_memberships(user_id, role, city_id) values (t.id('cust'), 'customer', t.id('city')) on conflict do nothing;
insert into public.vendors(id, user_id, name, vendor_type, latitude, longitude, city_id, is_open, is_active, approval_status, store_category_id) values
  (t.id('kirana'), t.id('k_user'), 'Sri Ram Kirana', 'grocery', 15.0, 75.0, t.id('city'), true, true, 'approved', t.id('kirana_cat')),
  (t.id('bakery'), t.id('b_user'), 'Sweet Bakes', 'grocery', 15.0, 75.0, t.id('city'), true, true, 'approved', t.id('bakery_cat')),
  (t.id('pharma'), t.id('m_user'), 'City Medicals', 'grocery', 15.0, 75.0, t.id('city'), true, true, 'approved', t.id('pharma_cat'));
insert into public.products(id, vendor_id, name, price, mrp, unit, brand, min_order_qty, needs_quote) values
  (t.id('rice'), t.id('kirana'), 'Sona Masoori Rice', 60, 72, '1 kg', 'sndmart', 1, false),
  (t.id('oil'), t.id('kirana'), 'Sunflower Oil', 150, 180, null, 'sndmart', 1, false),
  (t.id('eggs'), t.id('kirana'), 'Eggs', 7, null, '1 pc', 'sndmart', 6, false),
  (t.id('quote'), t.id('kirana'), 'Bulk Rice Bag', 0, null, '25 kg', 'sndmart', 1, true);
update public.products set stock_qty = 100 where vendor_id = t.id('kirana');
insert into public.product_variants(id, product_id, label, price) values (t.id('oil1'), t.id('oil'), '1 ltr', 150), (t.id('oil5'), t.id('oil'), '5 ltr', 700);
insert into public.products(id, vendor_id, name, price, is_customizable, custom_allow_note, custom_allow_photo, custom_required, custom_note_label, custom_extra_charge, custom_lead_hours) values
  (t.id('cake'), t.id('bakery'), 'Chocolate Cake 500g', 400, true, true, false, false, 'Name on cake', 50, 0),
  (t.id('wedding'), t.id('bakery'), 'Wedding Cake', 3000, true, true, false, true, 'Message', 0, 24),
  (t.id('photo_cake'), t.id('bakery'), 'Photo Cake', 900, true, true, true, true, 'Message', 0, 0);
update public.products set stock_qty = 100 where vendor_id = t.id('bakery'); -- a shop item with 0 stock is sold out
insert into public.customer_addresses(id, user_id, label, recipient_name, phone, lat, lng, city_id)
values (t.id('addr'), t.id('cust'), 'Home', 'Asha', '+919000000024', 15.01, 75.0, t.id('city'));

-- ---------- which shops can have a website ----------
set local role authenticated;
select t.as_user(t.id('k_user'));
select t.eq('kirana is eligible', (public.vendor_get_my_website()->>'eligible')::boolean, true);
select t.eq('kirana is a shop', public.vendor_get_my_website()->>'kind', 'shop');
select t.eq('shop app commission is its category rate', (public.vendor_get_my_website()#>>'{rules,app_commission_percent}')::numeric, 5::numeric);
select t.eq('kirana goes live', public.vendor_save_website('{"slug":"sri-ram-kirana","status":"live","customer_delivery_fee_mode":"fixed","customer_delivery_fee":20}')#>>'{storefront,status}', 'live');
select t.eq('shop sees shop and shared templates only', (select string_agg(x->>'key', ',' order by x->>'key') from jsonb_array_elements(public.vendor_list_website_templates()) x),
  'classic,daily-needs,minimal,modern,showroom');
select t.fails('hotel-only template refused for a shop', $$select public.vendor_apply_website_template('bold')$$, 'This template is not for your category');
select t.eq('shop template applies', public.vendor_apply_website_template('daily-needs', true)#>>'{draft,colors,primary}', '#16a34a');
select t.as_user(t.id('m_user'));
select t.eq('parked medical category: no website', (public.vendor_get_my_website()->>'eligible')::boolean, false);
select t.fails('parked category cannot turn it on', $$select public.vendor_save_website('{"slug":"city-medicals","status":"live"}')$$, 'category');
select t.as_user(t.id('b_user'));
select t.eq('bakery goes live', public.vendor_save_website('{"slug":"sweet-bakes","status":"live"}')#>>'{storefront,status}', 'live');
reset role;

-- ---------- the shop's website ----------
select t.eq('storefront says shop', public.get_storefront('sri-ram-kirana')->>'kind', 'shop');
select t.eq('storefront has the category', public.get_storefront('sri-ram-kirana')->>'category', 'Kirana & Grocery');
create temp table menu as
  select x as item from jsonb_array_elements(public.get_storefront_menu((public.get_storefront('sri-ram-kirana')->>'id')::uuid)) c, jsonb_array_elements(c->'items') x;
grant select on menu to anon, authenticated;
select t.eq('quote-only item is not on the website', (select count(*) from menu where item->>'name' = 'Bulk Rice Bag'), 0::bigint);
select t.eq('MRP shown above the price', (select (item->>'mrp')::numeric from menu where item->>'name' = 'Sona Masoori Rice'), 72::numeric);
select t.eq('pack size shown', (select item->>'unit' from menu where item->>'name' = 'Sona Masoori Rice'), '1 kg');
select t.eq('the platform name is not shown as a brand', (select item->>'brand' from menu where item->>'name' = 'Sona Masoori Rice'), null::text);
select t.eq('minimum quantity shown', (select (item->>'min_qty')::int from menu where item->>'name' = 'Eggs'), 6);
select t.eq('no MRP when there is none', (select item->'mrp' from menu where item->>'name' = 'Eggs'), 'null'::jsonb);
create temp table bmenu as
  select x as item from jsonb_array_elements(public.get_storefront_menu((public.get_storefront('sweet-bakes')->>'id')::uuid)) c, jsonb_array_elements(c->'items') x;
select t.eq('cake takes a message on the website', (select item#>>'{custom,note_label}' from bmenu where item->>'name' = 'Chocolate Cake 500g'), 'Name on cake');
select t.eq('made-to-order cake says its notice', (select (item->>'lead_hours')::int from bmenu where item->>'name' = 'Wedding Cake'), 24);
select t.eq('photo cake asks for a photo', (select (item#>>'{custom,photo}')::boolean from bmenu where item->>'name' = 'Photo Cake'), true);

-- ---------- ordering from a shop's website ----------
set local role authenticated;
select t.as_user(t.id('cust'));
select t.fails('size must be chosen', format($$select public.checkout_website_order('%s', '%s', 'upi', '[{"product_id":"%s","quantity":1}]')$$,
  public.get_storefront('sri-ram-kirana')->>'id', t.id('addr'), t.id('oil')), 'choose a size');
select t.fails('minimum quantity', format($$select public.checkout_website_order('%s', '%s', 'upi', '[{"product_id":"%s","quantity":2}]')$$,
  public.get_storefront('sri-ram-kirana')->>'id', t.id('addr'), t.id('eggs')), 'minimum order for Eggs is 6');
select t.fails('quote-only item refused', format($$select public.checkout_website_order('%s', '%s', 'upi', '[{"product_id":"%s","quantity":1}]')$$,
  public.get_storefront('sri-ram-kirana')->>'id', t.id('addr'), t.id('quote')), 'ask the shop first');
select t.fails('cash limit of the kirana category (Rs 599)', format($$select public.checkout_website_order('%s', '%s', 'cash', '[{"product_id":"%s","variant_id":"%s","quantity":1}]')$$,
  public.get_storefront('sri-ram-kirana')->>'id', t.id('addr'), t.id('oil'), t.id('oil5')), 'up to Rs 599');
select t.eq('kirana UPI order', (public.checkout_website_order((public.get_storefront('sri-ram-kirana')->>'id')::uuid, t.id('addr'), 'upi',
  jsonb_build_array(jsonb_build_object('product_id', t.id('oil'), 'variant_id', t.id('oil5'), 'quantity', 1), jsonb_build_object('product_id', t.id('eggs'), 'quantity', 6)))).subtotal, 742::numeric);
select t.eq('kirana cash order under the limit', (public.checkout_website_order((public.get_storefront('sri-ram-kirana')->>'id')::uuid, t.id('addr'), 'cash',
  jsonb_build_array(jsonb_build_object('product_id', t.id('rice'), 'quantity', 2)))).total_amount, 140::numeric);
select t.fails('message on an item that takes none', format($$select public.checkout_website_order('%s', '%s', 'upi', '[{"product_id":"%s","quantity":1,"custom_note":"hi"},{"product_id":"%s","quantity":6}]')$$,
  public.get_storefront('sri-ram-kirana')->>'id', t.id('addr'), t.id('rice'), t.id('eggs')), 'does not take a message');
select t.fails('photo on an item that takes none', format($$select public.checkout_website_order('%s', '%s', 'upi', '[{"product_id":"%s","quantity":1,"custom_photo_path":"x/y.jpg"}]')$$,
  public.get_storefront('sweet-bakes')->>'id', t.id('addr'), t.id('cake')), 'does not take a photo');
select t.fails('made-to-order cake needs a day and time', format($$select public.checkout_website_order('%s', '%s', 'upi', '[{"product_id":"%s","quantity":1,"custom_note":"Happy day"}]')$$,
  public.get_storefront('sweet-bakes')->>'id', t.id('addr'), t.id('wedding')), 'hour(s) notice');
select t.eq('cake with a name: price + extra charge', (public.checkout_website_order((public.get_storefront('sweet-bakes')->>'id')::uuid, t.id('addr'), 'upi',
  jsonb_build_array(jsonb_build_object('product_id', t.id('cake'), 'quantity', 1, 'custom_note', 'Happy Birthday Riya')))).subtotal, 450::numeric);
reset role;
select t.eq('the message reaches the shop', (select custom_note from public.order_items where product_id = t.id('cake')), 'Happy Birthday Riya');
select t.eq('website commission on the kirana order is the website rate', (select commission_amount from public.orders where vendor_id = t.id('kirana') and subtotal = 742), 37.10::numeric);

select 'ALL SHOP WEBSITE TESTS PASSED' as result;
rollback;
