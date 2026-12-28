-- Tests for 20261230100000_vendor_advanced_phase1.sql (plans, flash sale, buy X get Y, points, referral, wishlist, reviews, saved carts).
-- Run on a database that has all website migrations applied (a branch or a local copy), NEVER on production:
--   psql "$BRANCH_DB_URL" -v ON_ERROR_STOP=1 -f supabase/tests/vendor_advanced_phase1_test.sql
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

-- ======================= plans =======================
insert into public.website_channel_settings(city_id, subscription_plan_enabled, subscription_price) values (t.id('city'), true, 999)
  on conflict (city_id) do update set subscription_plan_enabled = true, subscription_price = 999;
-- the fees have their own test (website_plans_credits_test.sql)
update public.website_channel_settings set online_fee_percent = 0 where city_id = t.id('city');
update public.website_plan_tiers set commission_percent = 0 where tier <> 'free';
select t.eq('a new website is on Free', public.website_tier((select s from public.vendor_storefronts s where id = t.id('sf_h'))), 'free');
select t.eq('Free keeps coupons', public.website_has_feature((select s from public.vendor_storefronts s where id = t.id('sf_h')), 'coupons'), true);
select t.eq('Free has no flash sale', public.website_has_feature((select s from public.vendor_storefronts s where id = t.id('sf_h')), 'flash_sale'), false);
set local role authenticated;
select t.as_user('h_user');
select t.eq('app sees four plans', jsonb_array_length(public.vendor_get_website_plan()->'tiers'), 4);
select t.eq('Growth costs the city price', (public.vendor_get_website_plan()->'tiers'->1->>'price')::numeric, 999.00);
select t.eq('Pro is on sale for Rs 999', (public.vendor_get_website_plan()->'tiers'->2->>'price')::numeric, 999.00);
select t.eq('Enterprise is not on sale', (public.vendor_get_website_plan()->'tiers'->3->>'on_sale')::boolean, false);
select t.eq('current plan is Free', public.vendor_get_website_plan()#>>'{features,tier}', 'free');
select t.fails('flash sale needs Growth', $$select public.vendor_save_flash_sale('{"title":"Diwali","percent":10,"hours":24}')$$, 'Growth plan');
select t.fails('points need Growth', $$select public.vendor_save_marketing_settings('{"loyalty_enabled":true}')$$, 'Growth plan');
select t.fails('a vendor cannot set plan prices', $$select public.admin_save_plan_tier('{"tier":"pro","monthly_price":1999,"on_sale":true}')$$, 'Not allowed');
select t.fails('a vendor cannot pick its tier', format($$select public.admin_set_storefront_tier('%s', 'enterprise')$$, t.id('sf_h')), 'Not allowed');
reset role; select t.as_server();
select t.fails('Enterprise cannot be bought before it has a price', format($$select public.website_payment_prepare('%s', 'plan', 1, 'enterprise')$$, t.id('h_user')), 'PLAN_NOT_AVAILABLE');
insert into t.ids select 'pay0', (public.website_payment_prepare(t.id('h_user'), 'plan', 1)->>'id')::uuid;
select t.eq('old callers still buy Growth', (select amount_paise from public.website_payments where id = t.id('pay0')), 99900);
set local role authenticated;
select t.as_user('admin');
select t.fails('Enterprise needs a price to go on sale', $$select public.admin_save_plan_tier('{"tier":"enterprise","on_sale":true}')$$, 'price');
select t.fails('Free cannot give an own domain', $$select public.admin_save_plan_tier('{"tier":"free","features":["website","products","orders","custom_domain"]}')$$, 'paid plan');
select t.fails('every plan keeps orders', $$select public.admin_save_plan_tier('{"tier":"growth","features":["website","products"]}')$$, 'Website, products and orders stay in every plan');
select t.fails('unknown feature', $$select public.admin_save_plan_tier('{"tier":"growth","features":["website","products","orders","rocket"]}')$$, 'Unknown');
select t.eq('Pro on sale at Rs 1998', (select x->>'monthly_price' from jsonb_array_elements(public.admin_save_plan_tier('{"tier":"pro","monthly_price":1998,"on_sale":true}')->'tiers') x where x->>'tier' = 'pro'), '1998.00');
reset role; select t.as_server();
-- the hotel buys Growth from its wallet, then moves up to Pro after the first half of the month
insert into public.vendor_wallet_transactions(vendor_id, type, amount, description) values (t.id('hotel'), 'credit', 5000, 'test money');
set local role authenticated;
select t.as_user('h_user');
select t.eq('Growth bought from the wallet', public.vendor_pay_website_from_wallet('plan', 1)#>>'{features,tier}', 'growth');
reset role; select t.as_server();
select t.eq('Growth now has flash sale', public.website_has_feature((select s from public.vendor_storefronts s where id = t.id('sf_h')), 'flash_sale'), true);
update public.vendor_storefronts set plan_expires_at = now() + interval '20 days' where id = t.id('sf_h');
update public.website_payments set paid_at = now() - interval '1 minute' where storefront_id = t.id('sf_h');
set local role authenticated;
select t.as_user('h_user');
select t.eq('Pro bought: plan says Pro', public.vendor_pay_website_from_wallet('plan', 1, 'pro')#>>'{features,tier}', 'pro');
reset role; select t.as_server();
-- 20 days of Rs 999 are worth 10 days of Rs 1998, then 1 month of Pro
select t.eq('days left are turned into Pro days', abs(extract(epoch from (select plan_expires_at from public.vendor_storefronts where id = t.id('sf_h')) - (now() + interval '10 days' + interval '1 month'))) < 5, true);
select t.eq('Pro paid at its price', (select amount_paise from public.website_payments where storefront_id = t.id('sf_h') and tier = 'pro'), 199800);
select t.eq('wallet line names the plan', (select count(*) from public.vendor_wallet_transactions where vendor_id = t.id('hotel') and description like 'Website Pro plan, 1 month%'), 1::bigint);
select t.eq('Pro has GST bills', public.website_has_feature((select s from public.vendor_storefronts s where id = t.id('sf_h')), 'gst_invoice'), true);
select t.eq('Pro has no API (Enterprise)', public.website_has_feature((select s from public.vendor_storefronts s where id = t.id('sf_h')), 'api_access'), false);
set local role authenticated;
select t.as_user('cadmin');
select t.eq('city admin sets the tier', public.admin_set_storefront_tier(t.id('sf_h'), 'growth')->>'plan_tier', 'growth');
reset role; select t.as_server();
select t.eq('back on Growth', public.website_tier((select s from public.vendor_storefronts s where id = t.id('sf_h'))), 'growth');
-- an ended plan falls back to Free
update public.vendor_storefronts set plan_expires_at = now() - interval '1 minute' where id = t.id('sf_k');
select t.eq('kirana without a plan is Free', public.website_tier((select s from public.vendor_storefronts s where id = t.id('sf_k'))), 'free');

-- ======================= flash sale and buy X get Y =======================
set local role authenticated;
select t.as_user('h_user');
select t.fails('only own items', format($$select public.vendor_save_flash_sale('{"title":"x sale","percent":10,"product_ids":["%s"]}')$$, t.id('rice')), 'Some items are not yours');
select t.fails('at most 90%', $$select public.vendor_save_flash_sale('{"title":"Mega","percent":95}')$$, '90');
select t.fails('at most 31 days', $$select public.vendor_save_flash_sale('{"title":"Long","percent":10,"hours":800}')$$, 'Please check: name 2 to 40 characters, discount 1 to 90');
select t.eq('flash sale on jamun', jsonb_array_length(public.vendor_save_flash_sale(jsonb_build_object('title', 'Jamun sale', 'percent', 10, 'hours', 5, 'product_ids', jsonb_build_array(t.id('jam'))))->'flash_sales'), 1);
select t.eq('buy 2 get 1 on naan', jsonb_array_length(public.vendor_save_bundle_offer(jsonb_build_object('buy', 2, 'get', 1, 'product_ids', jsonb_build_array(t.id('naan'))))->'bundles'), 1);
select t.eq('offer name is made', public.vendor_get_marketing()->'bundles'->0->>'title', 'Buy 2 get 1 free');
reset role; set local role anon; select t.as_server();
select t.eq('website shows the sale', (public.get_storefront_extras(t.id('sf_h'))->'flash_sales'->0->>'percent')::numeric, 10.00);
select t.eq('website shows the offer', (public.get_storefront_extras(t.id('sf_h'))->'bundles'->0->>'buy')::int, 2);
reset role;
set local role authenticated;
select t.as_user('cust');
-- naan 40 x 3: one free (40); jamun 33.33 x 3 = 99.99, 10% = 10.00; biryani no offer
select t.eq('quote: offers', (public.get_website_quote(t.id('sf_h'), t.id('addr'), jsonb_build_array(t.item('naan', 3), t.item('jam', 3)))->>'offer_discount')::numeric, 50.00);
select t.eq('quote: total', (public.get_website_quote(t.id('sf_h'), t.id('addr'), jsonb_build_array(t.item('naan', 3), t.item('jam', 3)))->>'total')::numeric, 219.99 - 50.00 + 30);
select t.eq('2 naan: no free one yet', (public.get_website_quote(t.id('sf_h'), t.id('addr'), jsonb_build_array(t.item('naan', 2)))->>'offer_discount')::numeric, 0.00);
select t.eq('6 naan: two free', (public.get_website_quote(t.id('sf_h'), t.id('addr'), jsonb_build_array(t.item('naan', 6)))->>'offer_discount')::numeric, 80.00);
insert into t.ids select 'a1', id from public.checkout_website_order(t.id('sf_h'), t.id('addr'), 'cash', jsonb_build_array(t.item('naan', 3), t.item('jam', 3)));
reset role; select t.as_server();
select t.eq('order: offers off the total', (select discount_amount from public.orders where id = t.id('a1')), 50.00);
select t.eq('order: vendor pays the offer (0% commission on Growth)', (select vendor_amount from public.orders where id = t.id('a1')), 219.99 - 50.00 + 30);
select t.eq('order: discount kept by kind', (select offer_discount from public.website_order_discounts where order_id = t.id('a1')), 50.00);
-- the plan ends: offers stop
update public.vendor_storefronts set plan_expires_at = now() - interval '1 minute' where id = t.id('sf_h');
select t.eq('plan ended: no sale on the website', jsonb_array_length(public.get_storefront_extras(t.id('sf_h'))->'flash_sales'), 0);
set local role authenticated;
select t.as_user('cust');
select t.eq('plan ended: no offer at checkout', (public.get_website_quote(t.id('sf_h'), t.id('addr'), jsonb_build_array(t.item('naan', 3)))->>'offer_discount')::numeric, 0.00);
reset role; select t.as_server();
update public.vendor_storefronts set plan_expires_at = now() + interval '20 days' where id = t.id('sf_h');

-- ======================= loyalty points =======================
set local role authenticated;
select t.as_user('h_user');
select t.fails('point value at most Rs 10', $$select public.vendor_save_marketing_settings('{"loyalty_enabled":true,"point_value":50}')$$, 'Please check: 0.5 to 50 points per Rs 100, 1 point Rs 0.1 to Rs 10, 5 to 50');
select t.eq('points on: 2 per Rs 100, 1 point = Rs 1, 20% of an order, from 50 points',
            (public.vendor_save_marketing_settings('{"loyalty_enabled":true,"earn_per_100":2,"point_value":1,"max_redeem_percent":20,"min_redeem_points":50}')#>>'{settings,loyalty_enabled}')::boolean, true);
select t.eq('referral on', (public.vendor_save_marketing_settings('{"referral_enabled":true,"referral_discount":40,"referral_reward_points":30}')#>>'{settings,referral_enabled}')::boolean, true);
reset role;
select t.deliver('a1');
-- delivered a1: 219.99 - 50 = 169.99 -> 3 points
select t.eq('points earned on delivery', t.bal('sf_h', 'cust'), 3);
update public.orders set status = 'delivered' where id = t.id('a1');
select t.eq('earned once', t.bal('sf_h', 'cust'), 3);
insert into public.website_loyalty_ledger(storefront_id, customer_id, kind, points, note) values (t.id('sf_h'), t.id('cust'), 'adjust', 197, 'test');
set local role authenticated;
select t.as_user('cust');
select t.eq('account shows points', (public.customer_website_account(t.id('sf_h'))#>>'{points,balance}')::int, 200);
-- biryani full (200) x 2 = 400: 20% = 80 points max
select t.eq('quote: points cap 20%', (public.get_website_quote(t.id('sf_h'), t.id('addr'), jsonb_build_array(jsonb_build_object('product_id', t.id('bir'), 'variant_id', t.id('full'), 'quantity', 2)), 'delivery', null, true)#>>'{points,used}')::int, 80);
select t.eq('quote: points will earn', (public.get_website_quote(t.id('sf_h'), t.id('addr'), jsonb_build_array(jsonb_build_object('product_id', t.id('bir'), 'variant_id', t.id('full'), 'quantity', 2)), 'delivery', null, true)#>>'{points,will_earn}')::int, 6);
insert into t.ids select 'a2', id from public.checkout_website_order(t.id('sf_h'), t.id('addr'), 'upi', jsonb_build_array(jsonb_build_object('product_id', t.id('bir'), 'variant_id', t.id('full'), 'quantity', 2)), null, 'delivery', null, null, true);
reset role; select t.as_server();
select t.eq('points spent', t.bal('sf_h', 'cust'), 120);
select t.eq('order total after points', (select total_amount from public.orders where id = t.id('a2')), 400 - 80 + 30.00);
select t.cancel('a2');
select t.eq('cancelled: points come back', t.bal('sf_h', 'cust'), 200);
update public.orders set status = 'rejected' where id = t.id('a2');
select t.eq('given back once', t.bal('sf_h', 'cust'), 200);
update public.website_loyalty_ledger set points = 10 where kind = 'adjust' and customer_id = t.id('cust');
set local role authenticated;
select t.as_user('cust');
select t.fails('too few points', $$select public.checkout_website_order(t.id('sf_h'), t.id('addr'), 'cash', jsonb_build_array(t.item('naan', 1)), null, 'delivery', null, null, true)$$, 'at least 50 points');

-- ======================= referral =======================
select t.eq('a customer with a delivered order gets a code', public.customer_website_account(t.id('sf_h'))#>>'{referral,code}' ~ '^[A-Z0-9]{6,10}$', true);
reset role;
create temp table t_code as select code from public.website_referral_codes where customer_id = t.id('cust') and storefront_id = t.id('sf_h');
grant select on t_code to authenticated;
set local role authenticated;
select t.as_user('cust');
select t.eq('own code is refused', public.get_website_quote(t.id('sf_h'), t.id('addr'), jsonb_build_array(t.item('naan', 2)), 'delivery', null, false, (select code from t_code))#>>'{referral,problem}', 'You cannot use your own referral code.');
select t.as_user('cust2');
select t.eq('a new customer gets Rs 40 off', (public.get_website_quote(t.id('sf_h'), t.id('addr2'), jsonb_build_array(t.item('naan', 2)), 'delivery', null, false, lower((select code from t_code)))#>>'{referral,discount}')::numeric, 40.00);
select t.eq('wrong code', public.get_website_quote(t.id('sf_h'), t.id('addr2'), jsonb_build_array(t.item('naan', 2)), 'delivery', null, false, 'ZZZZ9999')#>>'{referral,problem}', 'This referral code is not correct.');
select t.fails('not with a coupon too', $$select public.checkout_website_order(t.id('sf_h'), t.id('addr2'), 'cash', jsonb_build_array(t.item('naan', 2)), null, 'delivery', 'SAVE10', null, false, (select code from t_code))$$, 'One order can use a coupon or a referral code, not both');
insert into t.ids select 'r1', id from public.checkout_website_order(t.id('sf_h'), t.id('addr2'), 'cash', jsonb_build_array(t.item('naan', 2)), null, 'delivery', null, null, false, (select code from t_code));
reset role; select t.as_server();
select t.eq('referral order: Rs 40 off', (select discount_amount from public.orders where id = t.id('r1')), 40.00);
select t.eq('sharer gets nothing before delivery', t.bal('sf_h', 'cust'), 13);
select t.deliver('r1');
select t.eq('sharer gets 30 points on delivery', t.bal('sf_h', 'cust'), 43);
set local role authenticated;
select t.as_user('cust2');
select t.eq('second order: referral no more', public.get_website_quote(t.id('sf_h'), t.id('addr2'), jsonb_build_array(t.item('naan', 2)), 'delivery', null, false, (select code from t_code))#>>'{referral,problem}', 'A referral code works only on the first order.');

-- ======================= wishlist and reviews =======================
select t.eq('wishlist add', public.customer_toggle_wishlist(t.id('sf_h'), t.id('bir')), true);
select t.eq('wishlist list', public.customer_website_account(t.id('sf_h'))->'wishlist'->>0, t.id('bir')::text);
select t.eq('wishlist remove', public.customer_toggle_wishlist(t.id('sf_h'), t.id('bir')), false);
select t.fails('only items of this shop', format($$select public.customer_toggle_wishlist('%s', '%s')$$, t.id('sf_h'), t.id('rice')), 'not found');
select t.as_user('cust');
select t.fails('no review before delivery', format($$select public.customer_save_review('%s', null, 5)$$, t.id('a2')), 'deliver');
select t.fails('only own orders', format($$select public.customer_save_review('%s', null, 5)$$, t.id('r1')), 'not found');
select t.fails('only items of the order', format($$select public.customer_save_review('%s', '%s', 5)$$, t.id('a1'), t.id('bir')), 'This item was not in this order');
select t.eq('review the naan', (public.customer_save_review(t.id('a1'), t.id('naan'), 4, 'Garam aur soft')->>'rating')::int, 4);
select t.eq('change it', (public.customer_save_review(t.id('a1'), t.id('naan'), 5, 'Bahut badhiya')->>'rating')::int, 5);
select t.eq('review the shop', (public.customer_save_review(t.id('a1'), null, 4)->>'rating')::int, 4);
select t.as_user('cust2');
select t.eq('second customer reviews the naan', (public.customer_save_review(t.id('r1'), t.id('naan'), 3, 'Thik tha')->>'rating')::int, 3);
reset role; set local role anon;
select t.eq('website: naan rating', public.get_storefront_extras(t.id('sf_h'))->'ratings'->(t.id('naan')::text)->>'avg', '4.0');
select t.eq('website: first name only', (select x->>'name' from jsonb_array_elements(public.get_storefront_extras(t.id('sf_h'))->'reviews') x where x->>'comment' = 'Bahut badhiya'), 'Asha');
select t.eq('website: no phone in reviews', public.get_storefront_extras(t.id('sf_h'))::text like '%+9190000%', false);
reset role;
insert into t.ids select 'rev3', id from public.website_reviews where comment = 'Thik tha';
set local role authenticated;
select t.as_user('h_user');
select t.eq('vendor sees 3 reviews', jsonb_array_length(public.vendor_list_website_reviews()->'reviews'), 3);
select t.eq('vendor replies', (select x->>'reply' from jsonb_array_elements(public.vendor_reply_website_review(t.id('rev3'), 'Agli baar aur achha denge')->'reviews') x where x->>'comment' = 'Thik tha'), 'Agli baar aur achha denge');
select t.fails('vendor cannot hide a review', format($$select public.admin_hide_website_review('%s', true)$$, t.id('rev3')), 'Not allowed');
select t.as_user('cadmin');
select public.admin_hide_website_review(t.id('rev3'), true, 'test');
reset role; set local role anon;
select t.eq('hidden review is gone from the website', public.get_storefront_extras(t.id('sf_h'))->'ratings'->(t.id('naan')::text)->>'avg', '5.0');
reset role;

-- ======================= saved carts =======================
set local role authenticated;
select t.as_user('cust2');
select public.customer_save_website_cart(t.id('sf_h'), jsonb_build_array(t.item('bir', 1), t.item('naan', 2), t.item('rice', 3)));
select t.eq('cart comes back on another phone', jsonb_array_length(public.customer_get_website_cart(t.id('sf_h'))), 3);
reset role; select t.as_server();
select t.eq('only the shop''s items are counted', (select item_count from public.website_saved_carts where customer_id = t.id('cust2')), 2);
update public.website_saved_carts set updated_at = now() - interval '3 hours';
set local role authenticated;
select t.as_user('h_user');
select t.eq('vendor sees the left cart', (public.vendor_list_saved_carts()->>'count')::int, 1);
select t.eq('no phone number in carts', public.vendor_list_saved_carts()::text like '%+9190000%', false);
select t.as_user('cust2');
insert into t.ids select 'c1', id from public.checkout_website_order(t.id('sf_h'), t.id('addr2'), 'cash', jsonb_build_array(t.item('jam', 2)));
select t.eq('ordering clears the saved cart', public.customer_get_website_cart(t.id('sf_h')), null::jsonb);
select t.as_user('k_user');
select t.fails('saved carts need Growth', $$select public.vendor_list_saved_carts()$$, 'Growth plan');
select t.as_user('h_user');
select t.eq('marketing report counts discounted delivered orders', (public.vendor_get_marketing()->'stats'->'discounts_30d'->>'orders')::int, 2);
reset role;

rollback;
