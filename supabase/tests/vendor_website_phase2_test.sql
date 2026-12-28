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
select t.fails('rider-delivered website order: no contact', format($$select public.vendor_order_contact('%s')$$, t.id('o3')), 'number nahi dikhaya');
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
select t.fails('saving the website cannot switch the plan on', $$select public.vendor_save_website('{"plan":"subscription_999"}')$$, 'payment ke baad');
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
select t.eq('told once', (select count(*) from public.notifications where user_id = t.id('h_user') and title = 'Website plan chalu hai'), 1::bigint);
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
select t.fails('money on its way to the bank cannot be used', $$select public.vendor_pay_website_from_wallet('plan', 1)$$, 'abhi Rs 900 hai');
reset role; select t.as_server();
update public.vendor_withdrawals set status = 'rejected' where vendor_id = t.id('kirana');
set local role authenticated;
select t.as_user('k_user');
select t.eq('paid from the wallet', (public.vendor_pay_website_from_wallet('plan', 1)#>>'{features,plan_active}')::boolean, true);
select t.fails('a double tap does not pay twice', $$select public.vendor_pay_website_from_wallet('plan', 1)$$, 'abhi ho chuka');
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

--NEXT--
rollback;
