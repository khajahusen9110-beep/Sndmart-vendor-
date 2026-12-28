-- Tests for the 20261228* website migrations (fixes, plan payments, pickup + coupons + stock, custom domain, AI, admin).
-- Run on a database that has all website migrations applied (a branch or a local copy), NEVER on production:
--   psql "$BRANCH_DB_URL" -v ON_ERROR_STOP=1 -f supabase/tests/vendor_website_phase2_test.sql
-- Everything runs inside one transaction and is rolled back at the end, so it leaves no data behind.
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
-- this file checks the parts without the online payment fee and with a 0% plan; the fees have their own test (website_plans_credits_test.sql)
insert into public.website_channel_settings(city_id, subscription_price, online_fee_percent, ai_welcome_credits) values (t.id('city'), 999, 0, 0);
update public.website_plan_tiers set commission_percent = 0 where tier <> 'free';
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

-- ======================= A: privacy, alerts, brand, delivery text =======================
select t.eq('website says who delivers: the hotel', public.get_storefront('biryani-house')->>'delivery_by', 'vendor');
select t.eq('website says who delivers: Sndmart', public.get_storefront('sri-ram-kirana')->>'delivery_by', 'sndmart');
select t.eq('platform name is not a brand', (select i->>'brand' from jsonb_array_elements(public.get_storefront_menu(t.id('sf_k'))) c, jsonb_array_elements(c->'items') i where i->>'name' = 'Sona Masoori Rice'), null::text);

set local role authenticated;
select t.as_user('cust');
insert into t.ids select 'o1', id from public.checkout_website_order(t.id('sf_h'), t.id('addr'), 'cash', jsonb_build_array(jsonb_build_object('product_id', t.id('naan'), 'quantity', 2)));
insert into t.ids select 'o2', id from public.checkout_website_order(t.id('sf_h'), t.id('addr'), 'upi', jsonb_build_array(jsonb_build_object('product_id', t.id('jam'), 'quantity', 3)));
insert into t.ids select 'o3', id from public.checkout_website_order(t.id('sf_k'), t.id('addr'), 'cash', jsonb_build_array(jsonb_build_object('product_id', t.id('rice'), 'quantity', 2)));
reset role; select t.as_server();
create function t.alerts(k text, u text) returns bigint language sql as $$ select count(*) from public.notifications where user_id = t.id(u) and data->>'order_id' = t.id(k)::text and data->>'event' = 'vendor_new_website_order' $$;
select t.eq('own website order: the shop is told at once', t.alerts('o1', 'h_user'), 1::bigint);
select t.eq('the title rings the vendor app', (select title from public.notifications where user_id = t.id('h_user') and data->>'order_id' = t.id('o1')::text) like 'New Order - Please Prepare%', true);
select t.eq('unpaid UPI order: not yet', t.alerts('o2', 'h_user'), 0::bigint);
update public.orders set payment_status = 'paid' where id = t.id('o2');
select t.eq('told when the UPI payment arrives', t.alerts('o2', 'h_user'), 1::bigint);
update public.orders set payment_status = 'paid' where id = t.id('o2');
select t.eq('told only once', t.alerts('o2', 'h_user'), 1::bigint);
select t.eq('rider-delivered website order: waits for the City Admin', (select count(*) from public.notifications where user_id = t.id('k_user') and data->>'order_id' = t.id('o3')::text), 0::bigint);

set local role authenticated;
select t.as_user('h_user');
select t.eq('own website order: contact shown', public.vendor_order_contact(t.id('o1'))->>'phone', '+919000000033');
select t.eq('own website customer: number shown', public.vendor_get_website_customers()->0->>'phone', '+919000000033');
select t.eq('the shop accepts its website order', (public.vendor_update_order_status(t.id('o1'), 'confirmed')).status::text, 'confirmed');
select t.fails('it cannot jump to delivered', format($$select public.vendor_update_order_status('%s', 'delivered')$$, t.id('o1')), 'Invalid vendor transition');
select t.eq('the shop rejects a website order', (public.vendor_update_order_status(t.id('o2'), 'rejected')).status::text, 'rejected');
select t.as_user('k_user');
select t.fails('rider-delivered website order: no contact', format($$select public.vendor_order_contact('%s')$$, t.id('o3')), 'A Sndmart rider delivers this order, so the customer''s number is not shown');
select t.eq('rider-delivered website customer: no number', public.vendor_get_website_customers()->0->>'phone', null::text);
select t.fails('rider-delivered website order: only the City Admin accepts', format($$select public.vendor_update_order_status('%s', 'confirmed')$$, t.id('o3')), 'Invalid vendor transition');
reset role; select t.as_server();
select t.eq('no second alert after its own accept', (select count(*) from public.notifications where user_id = t.id('h_user') and data->>'order_id' = t.id('o1')::text), 1::bigint);
select t.fails('the alert helper is not callable from the app', $$set local role authenticated; select public.notify_vendor_website_order(null)$$, 'permission denied');
reset role;

-- ======================= B: the monthly plan =======================
create function t.plan(k text) returns public.vendor_storefronts language sql stable security definer as $$ select * from public.vendor_storefronts where id = t.id(k) $$;
create function t.wallet(k text) returns numeric language sql stable security definer as $$ select public.vendor_wallet_balance(t.id(k)) $$;
insert into public.website_channel_settings(city_id, subscription_plan_enabled, subscription_price) values (t.id('city'), false, 999)
  on conflict (city_id) do update set subscription_plan_enabled = false, subscription_price = 999;
select t.fails('plan not on sale: no payment', format($$select public.website_payment_prepare('%s', 'plan', 1)$$, t.id('h_user')), 'PLAN_NOT_AVAILABLE');
update public.website_channel_settings set subscription_plan_enabled = true where city_id = t.id('city');

set local role authenticated;
select t.as_user('h_user');
select t.fails('saving the website cannot switch the plan on', $$select public.vendor_save_website('{"plan":"subscription_999"}')$$, 'plan starts after payment. Pay in "Plan"');
select t.fails('the app cannot call the payment functions: prepare', $$select public.website_payment_prepare(null, 'plan', 1)$$, 'permission denied');
select t.fails('the app cannot call the payment functions: mark paid', $$select public.website_payment_mark_paid('order_x', 'pay_x', 99900)$$, 'permission denied');
select t.fails('the app cannot call the payment functions: apply', $$select public.website_payment_apply(null)$$, 'permission denied');
select t.fails('the app cannot read the payments table', $$select * from public.website_payments$$, 'permission denied');
select t.fails('no plan, no own domain', $$select public.vendor_set_website_domain('biryanihouse.in')$$, 'monthly plan');
select t.eq('without a plan the badge stays', (public.vendor_save_website('{"badge_enabled":false}')#>>'{storefront,badge_enabled}')::boolean, true);
reset role; select t.as_server();

-- Razorpay
insert into t.ids select 'p1', (public.website_payment_prepare(t.id('h_user'), 'plan', 1)->>'id')::uuid;
select t.eq('price comes from the city setting, in paise', (select amount_paise from public.website_payments where id = t.id('p1')), 99900);
select t.eq('a second tap opens the same payment', (public.website_payment_prepare(t.id('h_user'), 'plan', 1)->>'id')::uuid, t.id('p1'));
select t.fails('odd number of months', format($$select public.website_payment_prepare('%s', 'plan', 2)$$, t.id('h_user')), 'INVALID_REQUEST');
select t.fails('unknown kind', format($$select public.website_payment_prepare('%s', 'gold', 1)$$, t.id('h_user')), 'INVALID_REQUEST');
select t.fails('a customer has no website', format($$select public.website_payment_prepare('%s', 'plan', 1)$$, t.id('cust')), 'NO_WEBSITE');
select t.eq('first Razorpay order is kept', public.website_payment_set_order(t.id('p1'), 'order_ONE'), 'order_ONE');
select t.eq('a second Razorpay order is not used', public.website_payment_set_order(t.id('p1'), 'order_TWO'), 'order_ONE');
select t.eq('another vendor cannot see the payment', public.website_payment_get(t.id('k_user'), t.id('p1')), null::jsonb);
select t.eq('wrong amount', public.website_payment_mark_paid('order_ONE', 'pay_ONE', 100), 'amount_mismatch');
select t.eq('unknown order', public.website_payment_mark_paid('order_ZZZ', 'pay_ONE', 99900), 'not_found');
select t.eq('nothing switched on yet', public.website_plan_active(t.plan('sf_h')), false);
select t.eq('paid', public.website_payment_mark_paid('order_ONE', 'pay_ONE', 99900), 'paid');
select t.eq('the webhook repeats it: no change', public.website_payment_mark_paid('order_ONE', 'pay_ONE', 99900), 'already_paid');
select t.eq('plan is on for one month', (t.plan('sf_h')).plan_expires_at, now() + interval '1 month');
select t.eq('told once', (select count(*) from public.notifications where user_id = t.id('h_user') and title = 'Your website plan is on'), 1::bigint);
-- renewal before the end is added on top
insert into t.ids select 'p2', (public.website_payment_prepare(t.id('h_user'), 'plan', 3)->>'id')::uuid;
select t.eq('three months cost three times', (select amount_paise from public.website_payments where id = t.id('p2')), 299700);
select t.eq('order for p2', public.website_payment_set_order(t.id('p2'), 'order_THREE'), 'order_THREE');
select t.eq('paid early', public.website_payment_mark_paid('order_THREE', 'pay_THREE', 299700), 'paid');
select t.eq('the days that were left are kept', (t.plan('sf_h')).plan_expires_at, now() + interval '1 month' + interval '3 months');

-- what the plan changes
set local role authenticated;
select t.as_user('cust');
insert into t.ids select 'b1', id from public.checkout_website_order(t.id('sf_h'), t.id('addr'), 'cash', jsonb_build_array(jsonb_build_object('product_id', t.id('jam'), 'quantity', 3)));
reset role; select t.as_server();
select t.eq('plan on: no commission', (select commission_amount from public.orders where id = t.id('b1')), 0::numeric);
select t.eq('plan on: the shop gets everything', (select vendor_amount from public.orders where id = t.id('b1')), (select total_amount from public.orders where id = t.id('b1')));
set local role authenticated;
select t.as_user('h_user');
select t.eq('plan on: the badge can be hidden', (public.vendor_save_website('{"badge_enabled":false}')#>>'{storefront,badge_enabled}')::boolean, false);
select t.eq('an old app that sends its old plan does not switch it off', public.vendor_save_website('{"plan":"commission_5"}')#>>'{storefront,plan}', 'subscription_999');
select t.eq('plan on: own domain', public.vendor_set_website_domain('biryanihouse.in')->>'status', 'pending');
reset role; select t.as_server();
update public.vendor_storefronts set domain_verified = true, domain_status = 'verified' where id = t.id('sf_h');
select t.eq('plan on: the domain opens the site', public.get_storefront('biryanihouse.in')->>'slug', 'biryani-house');
select t.eq('plan on: no badge', (public.get_storefront('biryani-house')->>'badge_enabled')::boolean, false);

-- reminder, then the end
update public.vendor_storefronts set plan_expires_at = now() + interval '2 days' where id = t.id('sf_h');
select t.eq('reminder before the end', public.website_plan_reminders(), 1);
select t.eq('reminder only once', public.website_plan_reminders(), 0);
update public.vendor_storefronts set plan_expires_at = now() - interval '1 second' where id = t.id('sf_h');
select t.eq('told that it ended', public.website_plan_reminders(), 1);
select t.eq('told only once that it ended', public.website_plan_reminders(), 0);
select t.eq('ended: the domain is kept', (t.plan('sf_h')).custom_domain, 'biryanihouse.in');
select t.eq('ended: the domain does not open the site', public.get_storefront('biryanihouse.in'), null::jsonb);
select t.eq('ended: the free address still works', public.get_storefront('biryani-house')->>'url', 'https://biryani-house.sndmart.in');
select t.eq('ended: the badge is back', (public.get_storefront('biryani-house')->>'badge_enabled')::boolean, true);
set local role authenticated;
select t.as_user('cust2');
insert into t.ids select 'b2', id from public.checkout_website_order(t.id('sf_h'), t.id('addr2'), 'cash', jsonb_build_array(jsonb_build_object('product_id', t.id('jam'), 'quantity', 3)));
reset role; select t.as_server();
select t.eq('ended: 5% again (99.99 -> 5.00)', (select commission_amount from public.orders where id = t.id('b2')), 5.00);

-- wallet
insert into public.vendor_wallet_transactions(vendor_id, type, amount, description) values (t.id('kirana'), 'credit', 1500, 'test money');
insert into public.vendor_bank_details(vendor_id, payout_method, upi_id) values (t.id('kirana'), 'upi', 'kirana@upi') on conflict do nothing;
insert into public.vendor_withdrawals(vendor_id, city_id, amount, status) values (t.id('kirana'), t.id('city'), 600, 'pending');
set local role authenticated;
select t.as_user('k_user');
select t.fails('money on its way to the bank cannot be used', $$select public.vendor_pay_website_from_wallet('plan', 1)$$, 'it has Rs 900 now');
reset role; select t.as_server();
update public.vendor_withdrawals set status = 'rejected' where vendor_id = t.id('kirana');
set local role authenticated;
select t.as_user('k_user');
select t.eq('paid from the wallet', (public.vendor_pay_website_from_wallet('plan', 1)#>>'{features,plan_active}')::boolean, true);
select t.fails('a double tap does not pay twice', $$select public.vendor_pay_website_from_wallet('plan', 1)$$, 'This payment was made just now');
select t.eq('the plan page shows the payment', (public.vendor_get_website_plan()#>>'{payments,0,amount}')::numeric, 999::numeric);
select t.fails('a vendor cannot refund', $$select public.admin_refund_website_payment(gen_random_uuid(), 'because I want')$$, 'Not allowed');
select t.fails('a vendor cannot give itself the plan', format($$select public.admin_set_storefront_free_access('%s', true)$$, t.id('sf_k')), 'Not allowed');
reset role; select t.as_server();
select t.eq('wallet: 1500 - 999', t.wallet('kirana'), 501::numeric);
set local role authenticated;
select t.as_user('admin');
select t.eq('the city books still balance', (select (r->>'difference')::numeric from jsonb_array_elements(public.city_admin_vendor_wallet_reconciliation(t.id('city'))) r where r->>'vendor_id' = t.id('kirana')::text), 1500::numeric);
select t.eq('admin sees the payments', jsonb_array_length(public.admin_list_website_payments()) >= 3, true);
-- refund
select t.eq('refund', (public.admin_refund_website_payment((select (x->>'id')::uuid from jsonb_array_elements(public.admin_list_website_payments(t.id('city'))) x where x->>'method' = 'wallet'), 'Paid by mistake')->>'refunded')::numeric, 999::numeric);
reset role; select t.as_server();
select t.eq('refund: money is back', t.wallet('kirana'), 1500::numeric);
select t.eq('refund: the plan is off', public.website_plan_active(t.plan('sf_k')), false);
set local role authenticated;
select t.as_user('admin');
select t.fails('no second refund', format($$select public.admin_refund_website_payment('%s', 'Paid by mistake')$$, (select x->>'id' from jsonb_array_elements(public.admin_list_website_payments(t.id('city'))) x where x->>'method' = 'wallet')), 'Only a paid');
-- free access
select t.eq('free access switches everything on', (public.admin_set_storefront_free_access(t.id('sf_k'), true)#>>'{features,custom_domain}')::boolean, true);
reset role; select t.as_server();
select t.fails('nothing to pay with free access', format($$select public.website_payment_prepare('%s', 'plan', 1)$$, t.id('k_user')), 'ALREADY_FREE');
set local role authenticated;
select t.as_user('admin');
select t.eq('free access off', (public.admin_set_storefront_free_access(t.id('sf_k'), false)#>>'{features,plan_active}')::boolean, false);
select t.eq('given by hand: one month', (public.admin_set_storefront_plan(t.id('sf_k'), 'subscription_999')#>>'{features,plan_active}')::boolean, true);
select t.eq('taken back', (public.admin_set_storefront_plan(t.id('sf_k'), 'commission_5')#>>'{features,plan_active}')::boolean, false);
select t.as_user('cadmin');
select t.eq('the city admin sees its own city', jsonb_array_length(public.admin_list_website_payments(t.id('city'))) >= 3, true);
select t.fails('but not all cities', $$select public.admin_list_website_payments()$$, 'Not allowed');
reset role; select t.as_server();

-- ======================= C: pickup, coupons, stock, counters =======================
create function t.ord(k text) returns public.orders language sql stable security definer as $$ select * from public.orders where id = t.id(k) $$;
create function t.stock(k text) returns numeric language sql stable security definer as $$ select stock_qty from public.products where id = t.id(k) $$;
create function t.line(k text, q numeric, v text default null) returns jsonb language sql stable as $$ select jsonb_build_array(jsonb_strip_nulls(jsonb_build_object('product_id', t.id(k), 'quantity', q, 'variant_id', t.id(v)))) $$;
create function t.otp(k text) returns text language sql stable security definer as $$ select otp from public.own_delivery_otps where order_id = t.id(k) $$;
grant execute on all functions in schema t to anon, authenticated;
-- the duplicate-order guard looks at the last minute: make the older test orders older
create function t.age() returns void language sql security definer as $$ update public.orders set created_at = created_at - interval '2 minutes', placed_at = placed_at - interval '2 minutes' $$;
grant execute on function t.age() to authenticated;
delete from public.rate_limit_log;
update public.vendor_storefronts set plan = 'commission_5', website_commission_percent = 5, plan_expires_at = null where id in (t.id('sf_h'), t.id('sf_k'));
select t.age();

-- pickup
set local role authenticated;
select t.as_user('cust');
select t.fails('pickup is off until the shop switches it on', $$select public.checkout_website_order(t.id('sf_k'), null, 'cash', t.line('rice', 1), null, 'pickup')$$, 'This website has no pickup');
select t.eq('the cart says it too', public.get_website_quote(t.id('sf_k'), null, t.line('rice', 1), 'pickup')->>'problem', 'This website has no pickup.');
select t.as_user('k_user');
select t.fails('delivery and pickup cannot both be off', $$select public.vendor_save_website('{"delivery_enabled":false}')$$, 'Keep at least one on: delivery or pickup');
select t.eq('pickup on', (public.vendor_save_website('{"pickup_enabled":true,"pickup_note":"Counter 2"}')#>>'{storefront,pickup_enabled}')::boolean, true);
select t.eq('the website knows', public.get_storefront('sri-ram-kirana')#>>'{fulfilment,pickup_note}', 'Counter 2');
select t.as_user('cust');
select t.eq('quote: no delivery fee', (public.get_website_quote(t.id('sf_k'), t.id('addr'), t.line('rice', 2), 'pickup')->>'total')::numeric, 120::numeric);
select t.eq('quote: delivery costs 20 more', (public.get_website_quote(t.id('sf_k'), t.id('addr'), t.line('rice', 2))->>'total')::numeric, 140::numeric);
insert into t.ids select 'pk', id from public.checkout_website_order(t.id('sf_k'), null, 'cash', t.line('rice', 2), null, 'pickup');
reset role; select t.as_server();
select t.eq('pickup order: total', (t.ord('pk')).total_amount, 120::numeric);
select t.eq('pickup order: no rider, no Sndmart delivery charge', (t.ord('pk')).delivery_by || ' ' || (t.ord('pk')).vendor_delivery_charge, 'vendor 0');
select t.eq('pickup order: 5% commission', (t.ord('pk')).commission_amount, 6.00);
select t.eq('pickup order: the shop is told at once', t.alerts('pk', 'k_user'), 1::bigint);
set local role authenticated;
select t.as_user('k_user');
select t.eq('accept', (public.vendor_update_order_status(t.id('pk'), 'confirmed')).status::text, 'confirmed');
select t.eq('prepare', (public.vendor_update_order_status(t.id('pk'), 'preparing')).status::text, 'preparing');
select t.fails('OTP only when it is ready', $$select public.vendor_complete_own_delivery(t.id('pk'), '0000')$$, 'Ready');
select t.eq('ready', (public.vendor_update_order_status(t.id('pk'), 'ready')).status::text, 'ready');
select t.fails('a pickup order never goes out for delivery', $$select public.vendor_update_order_status(t.id('pk'), 'out_for_delivery')$$, 'Invalid vendor transition');
select t.fails('not finished without the OTP', $$select public.vendor_update_order_status(t.id('pk'), 'delivered')$$, 'Invalid vendor transition');
select t.eq('wrong OTP', public.vendor_complete_own_delivery(t.id('pk'), 'x')->>'reason', 'wrong_otp');
select t.eq('right OTP', (public.vendor_complete_own_delivery(t.id('pk'), t.otp('pk'))->>'ok')::boolean, true);
reset role; select t.as_server();
select t.eq('collected', (t.ord('pk')).status::text, 'delivered');
select t.eq('customer is told to collect', (select count(*) from public.notifications where user_id = t.id('cust') and data->>'order_id' = t.id('pk')::text and title like 'Ready to collect%'), 1::bigint);
select t.eq('wallet: 114 earned, 120 cash already in the shop''s hand', (select sum(public.vendor_wallet_signed(type, amount)) from public.vendor_wallet_transactions where order_id = t.id('pk')), -6.00);
set local role authenticated;
select t.as_user('k_user');
select t.eq('pickup only', (public.vendor_save_website('{"delivery_enabled":false}')#>>'{storefront,delivery_enabled}')::boolean, false);
select t.as_user('cust'); select t.age();
select t.fails('no delivery on a pickup-only website', $$select public.checkout_website_order(t.id('sf_k'), t.id('addr'), 'cash', t.line('rice', 1))$$, 'This website has pickup only');
select t.as_user('k_user');
select public.vendor_save_website('{"delivery_enabled":true}') is not null;

-- stock
select t.as_user('cust');
select t.fails('sold out', $$select public.checkout_website_order(t.id('sf_k'), t.id('addr'), 'cash', t.line('ghee', 1))$$, 'sold out');
select t.fails('more than there is', $$select public.checkout_website_order(t.id('sf_k'), t.id('addr'), 'cash', t.line('rice', 11))$$, 'Only 10 left');
select t.eq('the website shows it as sold out', (select (i->>'sold_out')::boolean from jsonb_array_elements(public.get_storefront_menu(t.id('sf_k'))) c, jsonb_array_elements(c->'items') i where i->>'name' = 'Cow Ghee'), true);
select t.eq('a hotel has no stock limit (50 is the most in one order)', (select i->>'max_qty' from jsonb_array_elements(public.get_storefront_menu(t.id('sf_h'))) c, jsonb_array_elements(c->'items') i where i->>'name' = 'Naan'), '50');
select t.eq('stock is not counted unless the shop asks', t.stock('rice'), 10::numeric);
select t.as_user('k_user');
select public.vendor_save_website('{"track_stock":true}') is not null;
select t.as_user('cust'); select t.age();
insert into t.ids select 's1', id from public.checkout_website_order(t.id('sf_k'), t.id('addr'), 'cash', t.line('rice', 8));
select t.eq('stock goes down', t.stock('rice'), 2::numeric);
select t.as_user('cust2');
select t.fails('only what is left', $$select public.checkout_website_order(t.id('sf_k'), t.id('addr2'), 'cash', t.line('rice', 3))$$, 'Only 2 left');
insert into t.ids select 's2', id from public.checkout_website_order(t.id('sf_k'), t.id('addr2'), 'cash', t.line('rice', 2));
reset role; select t.as_server();
select t.eq('zero stock: the shop is told', (select count(*) from public.notifications where user_id = t.id('k_user') and data->>'type' = 'stock_zero'), 1::bigint);
update public.orders set status = 'cancelled' where id = t.id('s1');
select t.eq('a cancelled order gives the stock back', t.stock('rice'), 8::numeric);
update public.orders set status = 'rejected' where id = t.id('s1');
select t.eq('but only once', t.stock('rice'), 8::numeric);
-- an app order (no website) also counts, and is never stopped
insert into public.orders(id, customer_id, vendor_id, city_id, status, payment_method) values (gen_random_uuid(), t.id('cust'), t.id('kirana'), t.id('city'), 'pending', 'cash');
insert into t.ids select 'app1', id from public.orders where vendor_id = t.id('kirana') and channel = 'app' limit 1;
insert into public.order_items(order_id, product_id, product_name, quantity, unit_price, total_price, vendor_id) values (t.id('app1'), t.id('rice'), 'Rice', 9, 60, 540, t.id('kirana'));
select t.eq('app order: stock stops at zero, the order goes through', t.stock('rice'), 0::numeric);
update public.orders set status = 'cancelled' where id = t.id('app1');
select t.eq('app order cancelled: gives back what it took', t.stock('rice'), 8::numeric);
select t.eq('app order: delivered by Sndmart as before', (t.ord('app1')).delivery_by || ' ' || (t.ord('app1')).fulfilment, 'sndmart delivery');

-- coupons
set local role authenticated;
select t.as_user('h_user');
select t.fails('bad code', $$select public.vendor_save_website_coupon('{"code":"a b!","kind":"percent","value":10}')$$, 'Please check the coupon: code 3 to 15 characters (A-Z, 0-9), discount 1 to 90');
select t.fails('95% is too much', $$select public.vendor_save_website_coupon('{"code":"BIG95","kind":"percent","value":95}')$$, 'Please check the coupon: code 3 to 15 characters (A-Z, 0-9), discount 1 to 90');
select t.eq('new coupon', public.vendor_save_website_coupon('{"code":"save 10","kind":"percent","value":10,"max_discount":50,"min_order":90,"per_customer_limit":1}')->0->>'code', 'SAVE10');
select t.fails('same code twice', $$select public.vendor_save_website_coupon('{"code":"SAVE10","kind":"flat","value":10}')$$, 'A coupon with this name already exists');
select t.eq('flat coupon', jsonb_array_length(public.vendor_save_website_coupon('{"code":"FLAT100","kind":"flat","value":100,"usage_limit":1,"show_on_site":false}')), 2);
select t.eq('first order coupon', jsonb_array_length(public.vendor_save_website_coupon('{"code":"NEW20","kind":"percent","value":20,"first_order_only":true}')), 3);
select t.eq('ended coupon', jsonb_array_length(public.vendor_save_website_coupon('{"code":"OLD5","kind":"percent","value":5,"ends_on":"2020-01-01"}')), 4);
select t.eq('the website shows the open ones only', (select string_agg(x->>'code', ',' order by x->>'code') from jsonb_array_elements(public.get_storefront('biryani-house')->'offers') x), 'NEW20,SAVE10');
insert into t.ids select 'cp', (x->>'id')::uuid from jsonb_array_elements(public.vendor_list_website_coupons()) x where x->>'code' = 'SAVE10';
select t.as_user('k_user');
select t.fails('another shop cannot change it', format($$select public.vendor_save_website_coupon('{"id":"%s","value":50}')$$, t.id('cp')), 'Coupon not found');
select t.eq('or delete it', jsonb_array_length(public.vendor_delete_website_coupon(t.id('cp'))), 0);
select t.as_user('cust'); select t.age();
select t.fails('the app cannot read the table', $$select * from public.website_coupons$$, 'permission denied');
select t.eq('quote: 10% of 99.99', (public.get_website_quote(t.id('sf_h'), t.id('addr'), t.line('jam', 3), 'delivery', ' save10 ')->>'discount')::numeric, 10.00);
select t.eq('quote: total', (public.get_website_quote(t.id('sf_h'), t.id('addr'), t.line('jam', 3), 'delivery', 'SAVE10')->>'total')::numeric, 119.99);
select t.eq('quote: below the minimum', public.get_website_quote(t.id('sf_h'), t.id('addr'), t.line('naan', 1), 'delivery', 'SAVE10')#>>'{coupon,problem}', 'This coupon works on orders of Rs 90 or more.');
select t.eq('quote: max discount', (public.get_website_quote(t.id('sf_h'), t.id('addr'), t.line('bir', 5, 'full'), 'delivery', 'SAVE10')->>'discount')::numeric, 50::numeric);
select t.eq('quote: unknown code', public.get_website_quote(t.id('sf_h'), t.id('addr'), t.line('jam', 3), 'delivery', 'NOPE')#>>'{coupon,problem}', 'This coupon does not work on this website.');
select t.eq('quote: ended code', public.get_website_quote(t.id('sf_h'), t.id('addr'), t.line('jam', 3), 'delivery', 'OLD5')#>>'{coupon,problem}', 'This coupon has ended.');
select t.fails('not a first order', $$select public.checkout_website_order(t.id('sf_h'), t.id('addr'), 'cash', t.line('jam', 3), null, 'delivery', 'NEW20')$$, 'This coupon works only on the first order');
insert into t.ids select 'c1', id from public.checkout_website_order(t.id('sf_h'), t.id('addr'), 'cash', t.line('jam', 3), null, 'delivery', 'save10');
reset role; select t.as_server();
select t.eq('order: discount', (t.ord('c1')).discount_amount, 10.00);
select t.eq('order: total = 99.99 - 10 + 30', (t.ord('c1')).total_amount, 119.99);
select t.eq('order: commission on what was paid (5% of 89.99)', (t.ord('c1')).commission_amount, 4.50);
select t.eq('order: the shop gets the rest', (t.ord('c1')).vendor_amount, 115.49);
select t.eq('order: nothing is lost', (t.ord('c1')).vendor_amount + (t.ord('c1')).commission_amount, (t.ord('c1')).total_amount);
set local role authenticated;
select t.as_user('cust'); select t.age();
select t.fails('once per customer', $$select public.checkout_website_order(t.id('sf_h'), t.id('addr'), 'cash', t.line('jam', 3), null, 'delivery', 'SAVE10')$$, 'You have already used this coupon');
reset role; select t.as_server();
update public.orders set status = 'cancelled' where id = t.id('c1');
set local role authenticated;
select t.as_user('cust');
insert into t.ids select 'c2', id from public.checkout_website_order(t.id('sf_h'), t.id('addr'), 'cash', t.line('jam', 3) || t.line('naan', 2), null, 'delivery', 'SAVE10');
select t.eq('a cancelled order gives the coupon back', (t.ord('c2')).discount_amount, 18.00);
insert into t.ids select 'c3', id from public.checkout_website_order(t.id('sf_h'), t.id('addr'), 'cash', t.line('bir', 1, 'full'), null, 'delivery', 'FLAT100');
select t.eq('flat', (t.ord('c3')).total_amount, 130::numeric);
select t.as_user('cust2');
select t.fails('the only use is gone', $$select public.checkout_website_order(t.id('sf_h'), t.id('addr2'), 'cash', t.line('bir', 1, 'full'), null, 'delivery', 'FLAT100')$$, 'This coupon has ended');
select t.as_user('h_user');
select t.eq('the shop sees the use', (select (x->>'used')::int from jsonb_array_elements(public.vendor_list_website_coupons()) x where x->>'code' = 'FLAT100'), 1);
-- an item is not available: 179.99 -> 99.99, coupon 18 -> 10, fee stays the shop's
select public.vendor_update_order_status(t.id('c2'), 'confirmed') is not null;
select public.vendor_reject_order_item((select id from public.order_items where order_id = t.id('c2') and product_id = t.id('naan')), 'over', false) is not null;
reset role; select t.as_server();
select t.eq('item out: discount in proportion', (t.ord('c2')).discount_amount, 10.00);
select t.eq('item out: total', (t.ord('c2')).total_amount, 119.99);
select t.eq('item out: commission', (t.ord('c2')).commission_amount, 4.50);
select t.eq('item out: the shop keeps its delivery fee', (t.ord('c2')).vendor_amount, 115.49);
set local role authenticated;
select t.as_user('h_user');
select t.eq('a used coupon is switched off, not deleted', (select (x->>'is_active')::boolean from jsonb_array_elements(public.vendor_delete_website_coupon((select (y->>'id')::uuid from jsonb_array_elements(public.vendor_list_website_coupons()) y where y->>'code' = 'FLAT100'))) x where x->>'code' = 'FLAT100'), false);
select t.eq('an unused coupon is deleted', jsonb_array_length(public.vendor_delete_website_coupon((select (y->>'id')::uuid from jsonb_array_elements(public.vendor_list_website_coupons()) y where y->>'code' = 'OLD5'))), 3);

-- counters
reset role; set local role anon;
select public.storefront_track(t.id('sf_h'), 'visitor', 'qr'), public.storefront_track(t.id('sf_h'), 'visitor', 'qr'), public.storefront_track(t.id('sf_h'), 'visitor', 'evil source'),
       public.storefront_track(t.id('sf_h'), 'hack', 'qr'), public.storefront_track(gen_random_uuid(), 'visit', 'qr'), public.storefront_track(t.id('sf_h'), null, null);
reset role; select t.as_server();
select t.eq('only known words are counted', (select string_agg(event || ':' || source || ':' || n, ',' order by source) from public.website_visits), 'visitor:other:1,visitor:qr:2');
set local role authenticated;
select t.as_user('h_user');
select t.eq('the dashboard shows visitors', (public.vendor_website_dashboard(7)->>'visitors')::int, 3);
select t.eq('and where they came from', public.vendor_website_dashboard(7)#>>'{sources,0,source}', 'qr');
reset role; select t.as_server();

-- ======================= D: own domain =======================
select t.eq('host: ' || d, public.website_domain_host(d), w) from (values ('biryanihouse.in', 'www.biryanihouse.in'), ('biryanihouse.co.in', 'www.biryanihouse.co.in'),
  ('order.biryanihouse.in', 'order.biryanihouse.in'), ('order.biryanihouse.co.in', 'order.biryanihouse.co.in'), ('shop.online', 'www.shop.online'), (null, null)) x(d, w);
update public.vendor_storefronts set plan = 'subscription_999', plan_expires_at = now() + interval '20 days' where id in (t.id('sf_h'), t.id('sf_k'));
set local role authenticated;
select t.as_user('h_user');
select t.eq('domain waits', public.vendor_set_website_domain('https://www.MyBiryani.in/menu')->>'host', 'www.mybiryani.in');
select t.eq('bare name can be forwarded', public.vendor_get_website_domain()->>'forward_from', 'mybiryani.in');
select t.fails('the vendor cannot say it is connected', $$select public.website_domain_cf_set(t.id('sf_h'), 'www.mybiryani.in', 'cf1', 'verified', null)$$, 'permission denied');
select t.fails('or read the work list', $$select public.website_domain_work()$$, 'permission denied');
select t.fails('or the clean-up list', $$select * from public.website_domain_cleanup$$, 'permission denied');
select t.as_user('k_user');
select t.fails('one domain, one website', $$select public.vendor_set_website_domain('mybiryani.in')$$, 'This domain is connected to another website');
select t.eq('a vendor sees only its own', public.website_domain_my()->>'host', null::text);
reset role; select t.as_server();
select t.eq('sweep: one waiting', jsonb_array_length(public.website_domain_work()->'check'), 1);
select t.eq('registered', (public.website_domain_cf_set(t.id('sf_h'), 'www.mybiryani.in', 'cf1', 'pending', null)->>'automatic')::boolean, true);
select t.eq('sweep: not again right away', jsonb_array_length(public.website_domain_work()->'check'), 0);
select t.eq('an answer for another domain is ignored', public.website_domain_cf_set(t.id('sf_h'), 'www.other.in', 'cf9', 'verified', null), null::jsonb);
select t.eq('not open yet', public.get_storefront('www.mybiryani.in'), null::jsonb);
select t.eq('connected', public.website_domain_cf_set(t.id('sf_h'), 'www.mybiryani.in', 'cf1', 'verified', null)->>'status', 'verified');
select public.website_domain_cf_set(t.id('sf_h'), 'www.mybiryani.in', 'cf1', 'verified', null) is not null;
select t.eq('told once', (select count(*) from public.notifications where user_id = t.id('h_user') and title = 'Your domain is connected'), 1::bigint);
select t.eq('opens on its own domain', public.get_storefront('www.mybiryani.in')->>'url', 'https://www.mybiryani.in');
select t.eq('checkout stays on the Sndmart address', public.get_storefront('mybiryani.in')->>'home_url', 'https://biryani-house.sndmart.in');
update public.vendor_storefronts set plan_expires_at = now() - interval '1 day' where id = t.id('sf_h');
select t.eq('plan over: the own domain is closed', public.get_storefront('www.mybiryani.in'), null::jsonb);
select t.eq('plan over: the Sndmart address works', public.get_storefront('biryani-house')->>'url', 'https://biryani-house.sndmart.in');
update public.vendor_storefronts set plan_expires_at = now() + interval '20 days' where id = t.id('sf_h');
set local role authenticated;
select t.as_user('h_user');
select t.eq('another domain starts again', public.vendor_set_website_domain('order.mybiryani.in')->>'status', 'pending');
select t.eq('its record', public.vendor_get_website_domain()#>>'{records,0,name}', 'order');
reset role; select t.as_server();
select t.eq('the old registration is cleaned up', public.website_domain_work()->'remove', '["cf1"]'::jsonb);
select public.website_domain_cleaned('cf1');
select public.website_domain_cf_set(t.id('sf_h'), 'order.mybiryani.in', 'cf2', 'pending', null) is not null;
set local role authenticated;
select t.as_user('h_user');
select t.eq('removed', public.vendor_remove_website_domain()->>'status', 'none');
reset role; select t.as_server();
select t.eq('removed at Cloudflare too', public.website_domain_work()->'remove', '["cf2"]'::jsonb);

-- ======================= E: AI writer, AI designer, credits, looks =======================
create or replace function t.take(p_user text, p_kind text default 'design') returns jsonb language sql as $$ select public.website_ai_take(t.id(p_user), p_kind) $$;
-- the hotel has the monthly plan, the kirana shop has not
update public.vendor_storefronts set plan = 'subscription_999', plan_expires_at = now() + interval '20 days' where id = t.id('sf_h');
update public.vendor_storefronts set plan = 'commission_5', plan_expires_at = null where id = t.id('sf_k');
set local role authenticated;
select t.as_user('admin');
select t.eq('AI numbers: defaults', (select jsonb_build_array(x->'ai_free_uses', x->'ai_plan_uses', x->'ai_pro_uses', x->'ai_welcome_credits') from public.admin_get_website_settings(t.id('city')) x), '[0, 20, 60, 0]'::jsonb);
select t.eq('AI numbers: saved', (select jsonb_build_array(x->'ai_free_uses', x->'ai_plan_uses', x#>'{ai_costs,design}', x#>'{ai_costs,photo}') from public.admin_save_website_settings(t.id('city'), '{"ai_free_uses":2,"ai_plan_uses":3,"ai_costs":{"design":1}}') x), '[2, 3, 1, 5]'::jsonb);
select t.eq('AI numbers: other settings stay', public.admin_save_website_settings(t.id('city'), '{"ai_free_uses":2}')->>'ai_plan_uses', '3');
select t.fails('AI numbers: limits', $$select public.admin_save_website_settings(t.id('city'), '{"ai_plan_uses":9000}')$$, 'AI credits');
select t.fails('AI costs: limits', $$select public.admin_save_website_settings(t.id('city'), '{"ai_costs":{"design":0}}')$$, 'Every AI work must cost 1 to 50 credits');
select t.as_user('k_user');
select t.fails('a vendor cannot take uses itself', $$select public.website_ai_take(t.id('k_user'), 'design')$$, 'permission denied');
select t.fails('or give them back', $$select public.website_ai_finish(gen_random_uuid(), false)$$, 'permission denied');
select t.fails('or read the facts of a shop', $$select public.website_ai_facts(t.id('h_user'))$$, 'permission denied');
select t.fails('or read the uses', $$select * from public.website_ai_uses$$, 'permission denied');
select t.eq('plan page: AI credits left', (public.vendor_get_website_plan()->'ai') - 'costs' - 'packs', '{"month_limit": 2, "month_left": 2, "credits": 0, "left": 2}'::jsonb);
reset role; select t.as_server();
insert into t.ids select 'u1', (t.take('k_user')->>'use_id')::uuid;
select t.eq('one use gone', public.website_ai_finish(t.id('u1'), true)->>'left', '1');
select t.eq('finish again: nothing', public.website_ai_finish(t.id('u1'), false)->>'left', '1');
insert into t.ids select 'u2', (t.take('k_user', 'write')->>'use_id')::uuid;
select t.eq('none left', t.take('k_user')->'ok', 'false'::jsonb);
select t.eq('the AI failed: the use is back', public.website_ai_finish(t.id('u2'), false)->>'month_left', '1');
select t.eq('back only once', public.website_ai_finish(t.id('u2'), false)->>'month_left', '1');
select t.eq('used again', t.take('k_user')->'left', '0'::jsonb);
select t.eq('customer has no website', (select count(*) from public.website_ai_uses), 3::bigint);
select t.fails('a customer cannot use it', $$select public.website_ai_take(t.id('cust'), 'design')$$, 'NO_WEBSITE');
select t.fails('unknown kind', $$select public.website_ai_take(t.id('k_user'), 'video')$$, 'INVALID_REQUEST');
-- credits
select t.eq('price: paise', public.website_payment_prepare(t.id('k_user'), 'ai_credits', 50)->>'amount_paise', '9900');
select t.fails('only these packs', $$select public.website_payment_prepare(t.id('k_user'), 'ai_credits', 10)$$, 'INVALID_REQUEST');
insert into t.ids select 'pc', (public.website_payment_prepare(t.id('k_user'), 'ai_credits', 50)->>'id')::uuid;
select t.eq('the same payment for a second tap', (public.website_payment_prepare(t.id('k_user'), 'ai_credits', 50)->>'id')::uuid, t.id('pc'));
select public.website_payment_set_order(t.id('pc'), 'order_CRED') is not null;
select t.eq('credits paid', public.website_payment_mark_paid('order_CRED', 'pay_CRED', 9900), 'paid');
select t.eq('credits paid only once', public.website_payment_mark_paid('order_CRED', 'pay_CRED', 9900), 'already_paid');
select t.eq('50 credits', (select ai_credits from public.vendor_storefronts where id = t.id('sf_k')), 50);
select t.eq('the plan is not switched on by credits', (select plan from public.vendor_storefronts where id = t.id('sf_k')), 'commission_5');
insert into t.ids select 'u3', (x->>'use_id')::uuid from (select t.take('k_user') x) y;
select t.eq('a credit is used', (select source || ai_credits from public.website_ai_uses u join public.vendor_storefronts s on s.id = u.storefront_id where u.id = t.id('u3')), 'credits49');
set local role authenticated;
select t.as_user('admin');
select t.fails('used credits cannot be returned', $$select public.admin_refund_website_payment(t.id('pc'), 'by mistake')$$, 'already used');
reset role; select t.as_server();
select t.eq('credit back', public.website_ai_finish(t.id('u3'), false)->>'credits', '50');
select t.eq('credit back only once', public.website_ai_finish(t.id('u3'), false)->>'credits', '50');
insert into t.ids select 'u4', (t.take('k_user')->>'use_id')::uuid;
update public.website_ai_uses set created_at = now() - interval '11 minutes' where id = t.id('u4');
select t.eq('an answer that never came gives the credit back', t.take('k_user')->>'credits', '49');
select t.eq('a very late answer changes nothing', public.website_ai_finish(t.id('u4'), true)->>'credits', '49');
update public.website_ai_uses set status = 'returned' where storefront_id = t.id('sf_k') and source = 'credits';
update public.vendor_storefronts set ai_credits = 50 where id = t.id('sf_k');
update public.website_ai_uses set created_at = now() - interval '40 days' where storefront_id = t.id('sf_k');
select t.eq('a new month: uses are back, credits stay', public.website_ai_left((select s from public.vendor_storefronts s where id = t.id('sf_k')))->>'left', '52');
set local role authenticated;
select t.as_user('admin');
select t.eq('unused credits: money back to the wallet', (public.admin_refund_website_payment(t.id('pc'), 'by mistake')->>'refunded')::numeric, 99.00);
reset role; select t.as_server();
select t.eq('credits gone', (select ai_credits from public.vendor_storefronts where id = t.id('sf_k')), 0);
insert into public.vendor_wallet_transactions(vendor_id, type, amount, description) values (t.id('kirana'), 'adjustment', 500, 'test money');
create temp table w0 as select public.vendor_wallet_available(t.id('kirana')) as w;
grant select on w0 to authenticated;
set local role authenticated;
select t.as_user('k_user');
select t.eq('credits from the wallet', public.vendor_pay_website_from_wallet('ai_credits', 50)->'ai'->>'credits', '50');
select t.fails('no double tap', $$select public.vendor_pay_website_from_wallet('ai_credits', 50)$$, 'This payment was made just now');
select t.eq('Rs 99 taken', (select w from w0) - (public.vendor_get_website_plan()->>'wallet_available')::numeric, 99.00);
select t.eq('payment date for the app', public.vendor_get_website_plan()#>>'{payments,0,paid_on}', to_char(now() at time zone 'Asia/Kolkata', 'YYYY-MM-DD'));
select t.as_user('h_user');
select t.eq('plan end date for the app', public.vendor_get_website_plan()#>>'{features,plan_ends_on}', to_char((now() + interval '20 days') at time zone 'Asia/Kolkata', 'YYYY-MM-DD'));
select t.eq('with the plan: more uses', public.vendor_get_website_plan()#>>'{ai,month_limit}', '3');
reset role; select t.as_server();
select t.eq('wallet line', (select count(*) from public.vendor_wallet_transactions where vendor_id = t.id('kirana') and description = 'Website AI credits, 50: Rs 99'), 1::bigint);
-- facts
select t.eq('facts: hotel', (select jsonb_build_array(x->>'name', x->>'kind', x->>'city', x->'all_veg', x->'items'->0) from public.website_ai_facts(t.id('h_user')) x), '["Biryani House", "hotel", "Test City", false, "Chicken Biryani (Biryani)"]'::jsonb);
select t.eq('facts: no phone, money or customer', public.website_ai_facts(t.id('h_user'))::text ~* 'phone|wallet|price"|customer|user_id|vendor_id', false);
select t.eq('facts: shop templates only', exists (select 1 from jsonb_array_elements(public.website_ai_facts(t.id('k_user'))->'templates') x where x->>'key' = 'bold'), false);
-- looks, and what is not sent stays
set local role authenticated;
select t.as_user('h_user');
select t.eq('look saved', public.vendor_save_website_design('{"look":{"header":"brand","cards":"shadow"},"labels":{"featured":"Hamare khaas <b>"}}')#>'{draft,look}', '{"header": "brand", "cards": "shadow"}'::jsonb);
select t.eq('heading without tags', public.vendor_get_website_design()#>>'{draft,labels,featured}', 'Hamare khaas b');
select t.fails('look: only from the list', $$select public.vendor_save_website_design('{"look":{"header":"url(x)"}}')$$, 'This choice is not available in the look:');
select t.fails('heading too long', $$select public.vendor_save_website_design(jsonb_build_object('labels', jsonb_build_object('menu', repeat('x', 40))))$$, 'A heading can have up to 32 characters');
select t.eq('unknown keys are dropped', public.vendor_save_website_design('{"look":{"script":"x"},"css":"body{}"}')->'draft' ? 'css', false);
select public.vendor_save_website_design(jsonb_build_object('featured_product_ids', jsonb_build_array(t.id('bir')))) is not null;
select t.eq('an app that does not send look or specials keeps them', (select jsonb_build_array(x#>>'{draft,look,header}', x#>'{draft,featured_product_ids}', x#>>'{draft,font}') from public.vendor_save_website_design('{"font":"lora"}') x), jsonb_build_array('brand', jsonb_build_array(t.id('bir')), 'lora'));
select t.eq('specials can still be emptied', public.vendor_save_website_design('{"featured_product_ids":[]}')#>'{draft,featured_product_ids}', '[]'::jsonb);
-- the live website keeps its template until the vendor publishes
select public.vendor_apply_website_template('classic') is not null;
select public.vendor_publish_website_design() is not null;
select t.eq('an AI design brings its template', public.vendor_save_website_design('{"template":"bold","colors":{"primary":"#facc15"}}')#>>'{draft,layout}', 'bold');
select t.fails('not a template of another kind', $$select public.vendor_save_website_design('{"template":"showroom"}')$$, 'template');
select t.eq('customers still see the old one', public.get_storefront('biryani-house')#>>'{design,layout}', 'classic');
select t.eq('undo brings the old template back', public.vendor_discard_website_draft()#>>'{draft,layout}', 'classic');
select public.vendor_save_website_design('{"template":"bold"}') is not null;
select t.eq('published', public.vendor_publish_website_design()#>>'{published,layout}', 'bold');
select t.eq('customers see it now', public.get_storefront('biryani-house')#>>'{design,layout}', 'bold');
reset role; select t.as_server();
update public.website_templates set requires_plan = 'subscription_999' where key = 'modern';
set local role authenticated;
select t.as_user('h_user');
select t.eq('plan template: open with the plan', (select x->'locked' from jsonb_array_elements(public.vendor_list_website_templates()) x where x->>'key' = 'modern'), 'false'::jsonb);
select t.as_user('k_user');
select t.eq('plan template: locked without it', (select x->'locked' from jsonb_array_elements(public.vendor_list_website_templates()) x where x->>'key' = 'modern'), 'true'::jsonb);
select t.fails('plan template: refused without it', $$select public.vendor_save_website_design('{"template":"modern"}')$$, 'template');
reset role; select t.as_server();
update public.vendor_storefronts set free_access = true where id = t.id('sf_k');
set local role authenticated;
select t.as_user('k_user');
select t.eq('plan template: open with free access', public.vendor_apply_website_template('modern')#>>'{draft,layout}', 'modern');
reset role; select t.as_server();

-- names of websites
select t.eq('own names of Sndmart cannot be taken', (select bool_and(public.website_slug_problem(n, null) is not null) from unnest(array['agent','cityadmin','stores','www','telecaller']) n), true);
select t.eq('kolar, chola and chocolate are normal names', (select bool_and(public.website_slug_problem(n, null) is null) from unnest(array['kolar-hotel','chola-bhature','chocolate-room','tuber-farm']) n), true);
select t.eq('ola and uber themselves are refused', (select bool_and(public.website_slug_problem(n, null) is not null) from unnest(array['ola','ola-cabs','my-uber','uber-eats']) n), true);

--NEXT--
rollback;
