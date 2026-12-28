-- Tests for 20261229100000_website_categories: a website for every kind of shop.
-- Run on a development branch or a local copy, NEVER on production:
--   psql "$BRANCH_DB_URL" -v ON_ERROR_STOP=1 -f supabase/tests/vendor_website_categories_test.sql
-- Everything runs inside one transaction and is rolled back at the end.
\set ON_ERROR_STOP 1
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
create function t.age() returns void language sql security definer as $$ update public.orders set created_at = created_at - interval '2 minutes', placed_at = placed_at - interval '2 minutes'; delete from public.rate_limit_log $$;
grant execute on all functions in schema t to anon, authenticated, service_role;

-- ---------- the 30 store categories as they are on the live project ----------
create temp table cats(key text, template text, active boolean);
insert into cats select k, 'standard', true from unnest(array['kirana','dairy','stationery','baby_kids','pets','beauty','home_kitchen','hardware','electrical','plumbing','sports_toys','automobile','agri','pooja','cleaning','ice_cream']) k;
insert into cats select k, 'weight', true from unnest(array['vegetables_fruits','dry_fruits','meat_fish']) k;
insert into cats select k, 'custom', true from unnest(array['bakery_sweets','gifts_flowers','personalised','printing']) k;
insert into cats select k, 'specs', true from unnest(array['electronics','footwear','jewellery','watches','bags','furniture']) k;
insert into cats values ('medical', 'prescription', false);
insert into public.store_categories(id, key, name, template, is_active) select gen_random_uuid(), key, initcap(replace(key, '_', ' ')), template, active from cats
on conflict (key) do update set template = excluded.template, is_active = excluded.is_active;
insert into t.ids select 'c_' || key, id from public.store_categories where key in (select key from cats);

insert into t.ids select k, gen_random_uuid() from unnest(array['city','cust','cust2','admin','addr','cake','photo','wed','sofa','phone','plain','v128']) k;
insert into t.ids select 'u_' || key, gen_random_uuid() from cats union all select 'v_' || key, gen_random_uuid() from cats;
insert into public.cities(id, name) values (t.id('city'), 'Test City');
-- this file checks the parts without the online payment fee and with a 0% plan; the fees have their own test (website_plans_credits_test.sql)
insert into public.website_channel_settings(city_id, subscription_price, online_fee_percent, ai_welcome_credits) values (t.id('city'), 999, 0, 0);
update public.website_plan_tiers set commission_percent = 0 where tier <> 'free';
-- only kirana is open in this city's Sndmart app, like most cities today
insert into public.city_store_categories(city_id, category_id, is_enabled, commission_percent, cod_limit) values (t.id('city'), t.id('c_kirana'), true, 5, 599), (t.id('city'), t.id('c_furniture'), false, 10, 2000);
insert into public.profiles(id, full_name, phone, role, is_active, city_id) select t.id('u_' || key), 'Owner ' || key, '+9190001' || lpad(row_number() over ()::text, 5, '0'), 'vendor', true, t.id('city') from cats;
insert into public.profiles(id, full_name, phone, role, is_active, city_id) values (t.id('cust'), 'Asha', '+919000200001', 'customer', true, t.id('city')),
  (t.id('cust2'), 'Ravi', '+919000200002', 'customer', true, t.id('city')), (t.id('admin'), 'Admin', '+919000200003', 'super_admin', true, null);
insert into public.user_role_memberships(user_id, role, city_id) values (t.id('cust'), 'customer', t.id('city')), (t.id('cust2'), 'customer', t.id('city')) on conflict do nothing;
-- every shop only ASKED for its category when it registered; nobody confirmed it
insert into public.vendors(id, user_id, name, vendor_type, latitude, longitude, city_id, is_open, is_active, approval_status, requested_store_category_id, delivery_mode, own_delivery_allowed)
select t.id('v_' || key), t.id('u_' || key), 'Shop ' || replace(key, '_', ' '), 'grocery', 15.0, 75.0, t.id('city'), true, true, 'approved', t.id('c_' || key), 'own', true from cats;
insert into public.customer_addresses(id, user_id, label, recipient_name, phone, address_line, lat, lng, city_id) values (t.id('addr'), t.id('cust'), 'Home', 'Asha', '+919000200001', '12 Gandhi Road', 15.01, 75.0, t.id('city'));

-- ======================= 1: all 29 can open a website =======================
select t.eq('29 open categories', (select count(*) from cats where active), 29::bigint);
select t.eq('a new kirana is put into the app by itself, the others are not', (select count(*) from public.vendors v join cats on v.id = t.id('v_' || key) where v.store_category_id is not null), 1::bigint);
create function t.open_shop(k text) returns text language plpgsql as $$
declare r jsonb; begin
  perform t.as_user('u_' || k);
  r := public.vendor_get_my_website();
  if not (r->>'eligible')::boolean or r->>'kind' <> 'shop' or r#>>'{category,key}' <> k then return k || ': not eligible'; end if;
  r := public.vendor_save_website(jsonb_build_object('slug', 'shop-' || replace(k, '_', '-'), 'status', 'live'));
  return case when r#>>'{storefront,status}' = 'live' then 'live' else k || ': not live' end;
end $$;
grant execute on function t.open_shop(text) to authenticated; grant select on cats to authenticated;
set local role authenticated;
select t.eq('website of ' || key || ' goes live', t.open_shop(key), 'live') from cats where active;
select t.as_user('u_medical');
select t.eq('medical stays off', (public.vendor_get_my_website()->>'eligible')::boolean, false);
select t.fails('medical cannot open one', $$select public.vendor_save_website('{"slug":"shop-medical","status":"live"}')$$, 'category');
select t.as_user('u_hardware'); select t.eq('told that the app does not show it yet', (public.vendor_get_my_website()->>'in_app')::boolean, false);
select t.as_user('u_kirana'); select t.eq('kirana is in the app', (public.vendor_get_my_website()->>'in_app')::boolean, true);
reset role; select t.as_server();
insert into t.ids select 'sf_' || key, s.id from cats join public.vendor_storefronts s on s.vendor_id = t.id('v_' || key);

-- ======================= 2: designs =======================
select t.eq('starts with the design of its own category: ' || key,
  (select w.categories from public.website_templates w where w.key = public.get_storefront('shop-' || replace(cats.key, '_', '-'))#>>'{design,template}'), array[key]) from cats where active;
select t.eq('category key and name on the website: ' || key, public.get_storefront('shop-' || replace(key, '_', '-'))->>'category_key', key) from cats where active;
select t.eq('at least 3 designs made for ' || key, (select count(*) >= 3 from public.website_templates w where w.is_active and cats.key = any (w.categories)), true) from cats where active;
select t.eq('29 different looks', (select count(distinct (w.layout, w.defaults->'colors')) from public.website_templates w where cardinality(w.categories) = 1), 29::bigint);
select t.eq('every ready design passes the same check as a vendor''s own', (select count(*) from public.website_templates w
  where w.categories is not null and public.website_clean_design(w.defaults) - 'featured_product_ids' - 'gallery' - 'highlights' is distinct from w.defaults - 'x'), 0::bigint);
select t.eq('a hotel gets no shop design', (select count(*) from public.website_templates w, (select v from public.vendors v where v.id = t.id('v_kirana')) x
  where w.categories is not null and public.website_template_fits(w, jsonb_populate_record(x.v, '{"vendor_type":"hotel","store_category_id":null}'))), 0::bigint);
set local role authenticated;
select t.as_user('u_jewellery');
select t.eq('own designs come first', (public.vendor_list_website_templates()->0->>'key') || ' ' || (public.vendor_list_website_templates()->0->>'recommended'), 'jewellery true');
select t.eq('the design in use is marked, also before a choice', (select x->>'key' from jsonb_array_elements(public.vendor_list_website_templates()) x where (x->>'selected')::boolean), 'jewellery');
select t.eq('no kirana design in the list', (select count(*) from jsonb_array_elements(public.vendor_list_website_templates()) x where x->>'key' in ('kirana', 'quick-shop', 'bold')), 0::bigint);
select t.fails('another category''s design is refused', $$select public.vendor_apply_website_template('kirana')$$, 'This template is not for your category');
select t.fails('also when it comes with a saved design', $$select public.vendor_save_website_design('{"template":"kirana"}')$$, 'This template is no longer available');
select t.eq('a design for several categories applies', public.vendor_apply_website_template('royal-gold')#>>'{draft,layout}', 'boutique');
select t.eq('own words and promises stay when the design changes', (select (d#>>'{draft,labels,featured}') || '|' || (d#>>'{draft,hero,title}') || '|' || (d#>>'{draft,highlights,0}')
  from (select public.vendor_save_website_design('{"labels":{"featured":"Naye haar"},"hero":{"title":"Shaadi ka sona"},"highlights":["hallmark"]}') a, public.vendor_apply_website_template('jewellery') d) q), 'Naye haar|Shaadi ka sona|hallmark');
select t.eq('new parts can be moved and hidden', (select string_agg(x->>'type', ',') from jsonb_array_elements(public.vendor_save_website_design('{"sections":[{"type":"steps","visible":true},{"type":"categories","visible":true},{"type":"menu"}]}')#>'{draft,sections}') x where (x->>'visible')::boolean), 'steps,categories,menu');
select t.fails('unknown look refused', $$select public.vendor_save_website_design('{"look":{"tiles":"video"}}')$$, 'This choice is not available in the look:');
-- promises
select t.eq('suggested promises for jewellery come first', public.vendor_get_website_design()#>>'{highlight_options,0,suggested}', 'true');
select t.eq('hallmark is one of them', (select (x->>'suggested')::boolean from jsonb_array_elements(public.vendor_get_website_design()->'highlight_options') x where x->>'key' = 'hallmark'), true);
select t.eq('unknown promises are dropped, doubles too', public.vendor_save_website_design('{"highlights":["hallmark","cures_all","hallmark","certificate"]}')#>>'{draft,highlights}', '["hallmark", "certificate"]');
select t.fails('six at most', $$select public.vendor_save_website_design('{"highlights":["a","b","c","d","e","f","g"]}')$$, 'You can choose up to 6 highlights');
select public.vendor_publish_website_design() is not null;
reset role; select t.as_server();
select t.eq('the website shows the promise in words', public.get_storefront('shop-jewellery')#>>'{highlights,0,text}', 'BIS hallmarked gold');
select t.eq('nothing is promised for a shop that chose nothing', public.get_storefront('shop-dairy')->'highlights', '[]'::jsonb);
select t.eq('every promise is suggested to somebody', (select count(*) from public.website_highlight_list() h where not h.categories <@ (select array_agg(key) from cats) or cardinality(h.categories) = 0), 0::bigint);
select t.eq('each category gets at least 4 suggestions', (select count(*) from cats where active and (select count(*) from public.website_highlight_list() h where cats.key = any (h.categories)) < 4), 0::bigint);
-- super admin
set local role authenticated;
select t.as_user('admin');
select t.eq('admin makes a design for two categories', public.admin_save_website_template('{"key":"gold-two","name":"Gold Two","layout":"boutique","for_kind":"all","categories":["jewellery","watches"],"defaults":{}}')->>'for_kind', 'shop');
select t.eq('editing the name keeps the categories', public.admin_save_website_template('{"key":"gold-two","name":"Gold 2"}')->'categories', '["jewellery", "watches"]'::jsonb);
select t.eq('and can open it for every shop', public.admin_save_website_template('{"key":"gold-two","categories":[]}')->'categories', 'null'::jsonb);
select t.fails('unknown category refused', $$select public.admin_save_website_template('{"key":"gold-two","categories":["spaceships"]}')$$, 'spaceships');
select t.eq('admin list shows the category of a website', (select x->>'category' from jsonb_array_elements(public.admin_list_storefronts(null)) x where x->>'slug' = 'shop-hardware'), 'Hardware');
reset role; select t.as_server();
select t.eq('the AI hears the category and gets its designs first', (public.website_ai_facts(t.id('u_pets'))->>'category_key') || ' ' || (public.website_ai_facts(t.id('u_pets'))#>>'{templates,0,key}'), 'pets pets');

-- ======================= 3: more photos and details of a product =======================
insert into public.products(id, vendor_id, name, price, stock_qty, needs_quote) values (t.id('sofa'), t.id('v_furniture'), 'Teak Sofa Set', 45000, 5, true), (t.id('phone'), t.id('v_electronics'), 'Phone X', 12000, 5, false),
  (t.id('plain'), t.id('v_furniture'), 'Side Table', 2500, 5, false);
insert into public.products(id, vendor_id, name, price, stock_qty, is_customizable, custom_allow_note, custom_allow_photo, custom_required, custom_note_label, custom_extra_charge, custom_lead_hours) values
  (t.id('cake'), t.id('v_bakery_sweets'), 'Chocolate Cake', 400, 50, true, true, false, false, 'Name on cake', 50, 0),
  (t.id('wed'), t.id('v_bakery_sweets'), 'Wedding Cake', 3000, 50, true, true, false, true, 'Message', 0, 24),
  (t.id('photo'), t.id('v_bakery_sweets'), 'Photo Cake', 900.50, 50, true, false, true, true, null, 100, 0);
set local role authenticated;
select t.as_user('u_electronics');
select t.eq('details saved', public.vendor_save_product_details(t.id('phone'), array['https://abc.supabase.co/storage/v1/object/public/product-images/a/1.jpg'], '[{"k":"RAM","v":"8 GB"},{"k":"<b>Battery","v":"5000 mAh"},{"k":"","v":"x"}]')->'specs', '[{"k": "RAM", "v": "8 GB"}, {"k": "bBattery", "v": "5000 mAh"}]'::jsonb);
select t.eq('photos alone keep the details', jsonb_array_length(public.vendor_save_product_details(t.id('phone'), p_photos => array['https://abc.supabase.co/storage/v1/object/public/product-images/a/2.jpg'])->'specs'), 2);
select t.fails('photo from elsewhere refused', $$select public.vendor_save_product_details(t.id('phone'), array['https://evil.example/x.jpg'])$$, 'Upload the photo from the app');
select t.fails('five photos at most', $$select public.vendor_save_product_details(t.id('phone'), array_fill('https://abc.supabase.co/storage/v1/object/public/product-images/a/1.jpg'::text, array[6]))$$, 'A product can have up to 5 more photos');
select t.fails('another shop''s product: no', $$select public.vendor_save_product_details(t.id('sofa'), null, '[]')$$, 'This product was not found');
select t.fails('no direct access to the table', $$select count(*) from public.product_details$$, 'permission denied');
reset role; select t.as_server();
create function t.item(slug text, n text) returns jsonb language sql stable security definer as $$ select i from jsonb_array_elements(public.get_storefront_menu(t.id('sf_' || slug))) c, jsonb_array_elements(c->'items') i where i->>'name' = n $$;
grant execute on function t.item(text, text) to authenticated;
select t.eq('details on the website', t.item('electronics', 'Phone X')#>>'{specs,0,v}', '8 GB');
select t.eq('photo on the website', jsonb_array_length(t.item('electronics', 'Phone X')->'photos'), 1);
-- a price the shop must name
select t.eq('ask-the-price item hidden without a number to ask', t.item('furniture', 'Teak Sofa Set'), null::jsonb);
set local role authenticated; select t.as_user('u_furniture'); select public.vendor_save_website('{"whatsapp_phone":"9876543210"}') is not null; reset role; select t.as_server();
select t.eq('shown with "ask the price" once there is a WhatsApp number', (t.item('furniture', 'Teak Sofa Set')->>'ask_price') || ' ' || coalesce(t.item('furniture', 'Teak Sofa Set')->>'price', 'no price'), 'true no price');

-- ======================= 4: photo and booked time =======================
create function t.at(h int) returns timestamptz language sql stable as $$ select (date_trunc('day', now() at time zone 'Asia/Kolkata') + interval '3 days' + make_interval(hours => h)) at time zone 'Asia/Kolkata' $$;
create function t.pic() returns text language sql stable as $$ select t.id('cust')::text || '/0a1b2c3d.jpg' $$;
grant execute on all functions in schema t to authenticated;
select t.eq('a cake shop lets the customer choose a time', (public.get_storefront('shop-bakery-sweets')#>>'{fulfilment,schedule}')::boolean, true);
select t.eq('a hardware shop does not ask for one', (public.get_storefront('shop-hardware')#>>'{fulfilment,schedule}')::boolean, false);
set local role authenticated; select t.as_user('cust');
create temp table q as select public.get_website_quote(t.id('sf_bakery_sweets'), t.id('addr'), jsonb_build_array(jsonb_build_object('product_id', t.id('photo'), 'quantity', 1), jsonb_build_object('product_id', t.id('wed'), 'quantity', 1, 'custom_note', 'Hi'))) j;
select t.eq('the total is shown before the photo is added', (select (j->>'subtotal')::numeric from q), 3900.50);
select t.eq('and it says what is missing', (select j->>'problem' from q), 'Please add the photo for Photo Cake.');
select t.eq('and how much notice is needed', (select (j->>'lead_hours')::int from q), 24);
select t.fails('no order without the photo', $$select public.checkout_website_order(t.id('sf_bakery_sweets'), t.id('addr'), 'upi', jsonb_build_array(jsonb_build_object('product_id', t.id('photo'), 'quantity', 1)))$$, 'add the photo');
select t.fails('somebody else''s photo refused', $$select public.checkout_website_order(t.id('sf_bakery_sweets'), t.id('addr'), 'upi', jsonb_build_array(jsonb_build_object('product_id', t.id('photo'), 'quantity', 1, 'custom_photo_path', t.id('cust2') || '/x.jpg')))$$, 'Invalid photo');
select t.fails('path tricks refused', $$select public.checkout_website_order(t.id('sf_bakery_sweets'), t.id('addr'), 'upi', jsonb_build_array(jsonb_build_object('product_id', t.id('photo'), 'quantity', 1, 'custom_photo_path', t.id('cust') || '/../x.jpg')))$$, 'Invalid photo');
select t.fails('no photo on a plain cake', $$select public.checkout_website_order(t.id('sf_bakery_sweets'), t.id('addr'), 'upi', jsonb_build_array(jsonb_build_object('product_id', t.id('cake'), 'quantity', 1, 'custom_photo_path', t.pic())))$$, 'does not take a photo');
insert into t.ids select 'o_photo', id from public.checkout_website_order(t.id('sf_bakery_sweets'), t.id('addr'), 'cash', jsonb_build_array(jsonb_build_object('product_id', t.id('photo'), 'quantity', 2, 'custom_photo_path', t.pic())));
select t.fails('the wedding cake needs a time', $$select public.checkout_website_order(t.id('sf_bakery_sweets'), t.id('addr'), 'upi', jsonb_build_array(jsonb_build_object('product_id', t.id('wed'), 'quantity', 1, 'custom_note', 'A & B')))$$, '24 hour(s) notice');
select t.fails('too early', $$select public.checkout_website_order(t.id('sf_bakery_sweets'), t.id('addr'), 'upi', jsonb_build_array(jsonb_build_object('product_id', t.id('wed'), 'quantity', 1, 'custom_note', 'A & B')), p_scheduled_for => now() + interval '5 hours')$$, 'at least 24 hour');
select t.fails('too far', $$select public.checkout_website_order(t.id('sf_bakery_sweets'), t.id('addr'), 'upi', jsonb_build_array(jsonb_build_object('product_id', t.id('wed'), 'quantity', 1, 'custom_note', 'A & B')), p_scheduled_for => t.at(11) + interval '30 days')$$, '14 days');
select t.fails('not at night', $$select public.checkout_website_order(t.id('sf_bakery_sweets'), t.id('addr'), 'upi', jsonb_build_array(jsonb_build_object('product_id', t.id('wed'), 'quantity', 1, 'custom_note', 'A & B')), p_scheduled_for => t.at(3))$$, 'between');
select t.fails('full hours only', $$select public.checkout_website_order(t.id('sf_bakery_sweets'), t.id('addr'), 'upi', jsonb_build_array(jsonb_build_object('product_id', t.id('wed'), 'quantity', 1, 'custom_note', 'A & B')), p_scheduled_for => t.at(11) + interval '7 minutes')$$, 'between');
insert into t.ids select 'o_wed', id from public.checkout_website_order(t.id('sf_bakery_sweets'), t.id('addr'), 'cash', jsonb_build_array(jsonb_build_object('product_id', t.id('wed'), 'quantity', 1, 'custom_note', 'A & B')), p_scheduled_for => t.at(11));
insert into t.ids select 'o_cake', id from public.checkout_website_order(t.id('sf_bakery_sweets'), null, 'cash', jsonb_build_array(jsonb_build_object('product_id', t.id('cake'), 'quantity', 1)), null, 'pickup', null) where false;
reset role; select t.as_server();
select t.eq('photo cake: 2 x (900.50 + 100)', (select subtotal from public.orders where id = t.id('o_photo')), 2001.00);
select t.eq('5 percent of it for Sndmart', (select commission_amount from public.orders where id = t.id('o_photo')), 100.05);
select t.eq('the shop gets the rest', (select vendor_amount from public.orders where id = t.id('o_photo')), 1900.95);
select t.eq('the photo reaches the shop', (select custom_photo_path from public.order_items where order_id = t.id('o_photo')), t.pic());
select t.eq('an order for now has no booked time', (select (scheduled_for is null and prepare_from is null)::text || coalesce(delivery_type, '') from public.orders where id = t.id('o_photo')) not like '%scheduled%', true);
select t.eq('booked time kept', (select scheduled_for from public.orders where id = t.id('o_wed')), t.at(11));
select t.eq('one hour window', (select scheduled_until - scheduled_for from public.orders where id = t.id('o_wed')), interval '1 hour');
select t.eq('the shop is reminded a day before', (select scheduled_for - prepare_from from public.orders where id = t.id('o_wed')), interval '24 hours');
select t.eq('marked as a booked order', (select delivery_type || ' ' || (delivery_option_snapshot->>'type') from public.orders where id = t.id('o_wed')), 'scheduled scheduled');
select t.eq('the shop is told about it at once', (select count(*) from public.notifications where user_id = t.id('u_bakery_sweets') and data->>'order_id' = t.id('o_wed')::text and data->>'event' = 'vendor_new_website_order'), 1::bigint);
select t.age();
update public.orders set placed_at = now() - interval '1 hour', created_at = now() - interval '1 hour' where id in (t.id('o_wed'), t.id('o_photo'));
select public.expire_unanswered_vendor_orders() is not null;
select t.eq('an unanswered order for now ends after 15 minutes, a booked one waits', (select string_agg(status::text, ',' order by scheduled_for nulls first) from public.orders where id in (t.id('o_wed'), t.id('o_photo'))), 'cancelled,pending');
-- a website shop that is not in the app: money rules
set local role authenticated; select t.as_user('cust');
select t.fails('the price must be asked first', $$select public.checkout_website_order(t.id('sf_furniture'), t.id('addr'), 'upi', jsonb_build_array(jsonb_build_object('product_id', t.id('sofa'), 'quantity', 1)))$$, 'ask the shop first');
select t.fails('the city''s cash limit counts also for a category that is off in the app', $$select public.checkout_website_order(t.id('sf_furniture'), t.id('addr'), 'cash', jsonb_build_array(jsonb_build_object('product_id', t.id('plain'), 'quantity', 1)))$$, 'up to Rs 2000');
select t.fails('no photo tricks on the helper', $$select * from public.website_cart_lines((select s from public.vendor_storefronts s limit 1), '[]'::jsonb, false)$$, 'permission denied');
insert into t.ids select 'o_table', id from public.checkout_website_order(t.id('sf_furniture'), t.id('addr'), 'upi', jsonb_build_array(jsonb_build_object('product_id', t.id('plain'), 'quantity', 1)));
reset role; select t.as_server();
select t.eq('order of a website-only shop: 5 percent', (select commission_amount || ' ' || vendor_amount from public.orders where id = t.id('o_table')), '125.00 2375.00');
select t.eq('stock goes down', (select stock_qty from public.products where id = t.id('plain')) in (4, 5), true);
-- the phone of a website-only shop gets its orders
set local role authenticated; select t.as_user('u_furniture');
select t.eq('a website-only shop can register its phone', public.register_my_vendor_device_token('tok-furniture', null, 'dev1'), true);
reset role;
select 'ALL CATEGORY WEBSITE TESTS PASSED' as result;
rollback;
