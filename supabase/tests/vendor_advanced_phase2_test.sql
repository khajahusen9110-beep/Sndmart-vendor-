-- Tests for 20261230110000_vendor_advanced_phase2.sql (bills and GST, sales report and profit, low stock, returns, customer notes, export).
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
set local role authenticated;
select t.as_user('k_user');
select t.eq('Free: no GST bill', (public.vendor_get_tax_profile()->>'gst_allowed')::boolean, false);
select t.fails('Free cannot save a GSTIN', $$select public.vendor_save_tax_profile('{"gstin":"29ABCDE1234F1Z5"}')$$, 'Pro plan');
select t.eq('Free can still set the bill name', public.vendor_save_tax_profile('{"legal_name":"Sri Ram Stores"}')#>>'{profile,legal_name}', 'Sri Ram Stores');
select t.as_user('h_user');
select t.fails('bad GSTIN', $$select public.vendor_save_tax_profile('{"gstin":"12345"}')$$, 'GSTIN');
select t.fails('bad GST rate', $$select public.vendor_save_tax_profile('{"default_gst_rate":7}')$$, 'GST');
select t.eq('Pro saves the GSTIN', public.vendor_save_tax_profile(jsonb_build_object('gstin', '29abcde1234f1z5', 'legal_name', 'Biryani House Pvt Ltd', 'default_gst_rate', 5,
  'products', jsonb_build_array(jsonb_build_object('id', t.id('naan'), 'gst_rate', 5, 'hsn', '1905', 'cost_price', 15), jsonb_build_object('id', t.id('jam'), 'gst_rate', 12, 'cost_price', 10))))#>>'{profile,gstin}', '29ABCDE1234F1Z5');
select t.as_user('cust');
insert into t.ids select 'g1', id from public.checkout_website_order(t.id('sf_h'), t.id('addr'), 'cash', jsonb_build_array(t.item('naan', 3), t.item('jam', 3)));
select t.fails('no bill before delivery', format($$select public.customer_get_bill('%s')$$, t.id('g1')), 'delivered');
reset role;
select t.deliver('g1');
select t.eq('bill number', (select invoice_no from public.website_invoices where order_id = t.id('g1')), 'INV/' || public.website_fy(now()) || '/0001');
select t.eq('it is a GST bill', (select gst from public.website_invoices where order_id = t.id('g1')), true);
-- naan 120 @5% inside: 114.29 + 5.71; jamun 99.99 @12%: 89.28 + 10.71; delivery 30 @5%: 28.57 + 1.43
select t.eq('tax inside the prices', (select (data->>'tax')::numeric from public.website_invoices where order_id = t.id('g1')), 17.85);
select t.eq('taxable value', (select (data->>'taxable')::numeric from public.website_invoices where order_id = t.id('g1')), 232.14);
select t.eq('CGST + SGST = tax', (select (data->>'cgst')::numeric + (data->>'sgst')::numeric from public.website_invoices where order_id = t.id('g1')), 17.85);
select t.eq('total is what the customer paid', (select (data->>'total')::numeric from public.website_invoices where order_id = t.id('g1')), (select total_amount from public.orders where id = t.id('g1')));
select t.eq('HSN on the line', (select x->>'hsn' from public.website_invoices i, jsonb_array_elements(i.data->'lines') x where i.order_id = t.id('g1') and x->>'name' = 'Naan'), '1905');
set local role authenticated;
select t.as_user('cust');
select t.eq('customer gets the same bill', public.customer_get_bill(t.id('g1'))->>'invoice_no', 'INV/' || public.website_fy(now()) || '/0001');
select t.eq('bill has the GSTIN', public.customer_get_bill(t.id('g1'))#>>'{seller,gstin}', '29ABCDE1234F1Z5');
select t.as_user('cust2');
select t.fails('another customer cannot see it', format($$select public.customer_get_bill('%s')$$, t.id('g1')), 'not found');
insert into t.ids select 'g2', id from public.checkout_website_order(t.id('sf_h'), t.id('addr2'), 'cash', jsonb_build_array(jsonb_build_object('product_id', t.id('bir'), 'variant_id', t.id('full'), 'quantity', 1)));
select t.as_user('cust');
insert into t.ids select 'k1', id from public.checkout_website_order(t.id('sf_k'), t.id('addr'), 'cash', jsonb_build_array(t.item('rice', 2)));
reset role;
select t.deliver('g2'); select t.deliver('k1');
select t.eq('next number, no gap', (select invoice_no from public.website_invoices where order_id = t.id('g2')), 'INV/' || public.website_fy(now()) || '/0002');
select t.eq('Free plan: a plain bill', (select gst from public.website_invoices where order_id = t.id('k1')), false);
select t.eq('plain bill: no tax', (select (data->>'tax')::numeric from public.website_invoices where order_id = t.id('k1')), 0::numeric);
select t.eq('plain bill: own numbers per shop', (select invoice_no from public.website_invoices where order_id = t.id('k1')), 'INV/' || public.website_fy(now()) || '/0001');
select t.eq('financial year from April', public.website_fy('2027-03-31 20:00+05:30'), '2026-27');
select t.eq('financial year from April (2)', public.website_fy('2027-04-01 01:00+05:30'), '2027-28');

-- ======================= sales report and profit =======================
set local role authenticated;
select t.as_user('h_user');
select t.fails('at most 3 months', $$select public.vendor_sales_report(current_date - 200, current_date)$$, 'A report can cover up to 3 months at a time');
select t.eq('2 delivered orders', (public.vendor_sales_report(current_date - 1, current_date)->>'orders')::int, 2);
select t.eq('items sold', (public.vendor_sales_report(current_date - 1, current_date)->>'items_sales')::numeric, 219.99 + 200);
select t.eq('top item', public.vendor_sales_report(current_date - 1, current_date)->'top_items'->0->>'name', 'Chicken Biryani');
-- cost: naan 3 x 15 + jamun 3 x 10 = 75; biryani has no cost price
select t.eq('profit: cost', (public.vendor_sales_report(current_date - 1, current_date)#>>'{profit,cost}')::numeric, 75.00);
select t.eq('profit: items without cost price are counted', (public.vendor_sales_report(current_date - 1, current_date)#>>'{profit,items_without_cost}')::int, 1);
select t.eq('website only', (public.vendor_sales_report(current_date - 1, current_date, 'app')->>'orders')::int, 0);
select t.as_user('k_user');
select t.eq('Free: report but no profit', public.vendor_sales_report(current_date - 1, current_date)->'profit', 'null'::jsonb);
select t.eq('Free: report works', (public.vendor_sales_report(current_date - 1, current_date)->>'orders')::int, 1);

-- ======================= low stock =======================
select t.eq('ghee (0 left) is low', public.vendor_low_stock()->0->>'name', 'Cow Ghee');
select t.eq('alert at 5 for rice, ghee alert off', jsonb_array_length(public.vendor_set_stock_alerts(jsonb_build_array(jsonb_build_object('id', t.id('rice'), 'alert_at', 5), jsonb_build_object('id', t.id('ghee'), 'alert_at', 0)))), 0);
reset role;
update public.products set stock_qty = 4 where id = t.id('rice');
select t.eq('the shop is told', (select count(*) from public.notifications where user_id = t.id('k_user') and data->>'type' = 'low_stock'), 1::bigint);
update public.products set stock_qty = 3 where id = t.id('rice');
select t.eq('told once', (select count(*) from public.notifications where user_id = t.id('k_user') and data->>'type' = 'low_stock'), 1::bigint);
set local role authenticated;
select t.as_user('k_user');
select t.eq('low stock list', public.vendor_low_stock()->0->>'name', 'Sona Masoori Rice');
select t.as_user('h_user');
select t.eq('a hotel has no stock list', jsonb_array_length(public.vendor_low_stock()), 0);
select t.eq('only own items', jsonb_array_length(public.vendor_set_stock_alerts(jsonb_build_array(jsonb_build_object('id', t.id('rice'), 'alert_at', 50))) ), 0);
select t.as_user('k_user');
select t.eq('the other shop''s change did nothing', public.vendor_low_stock()->0->>'alert_at', '5.000');
select t.as_user('h_user');

-- ======================= returns and refunds =======================
select t.as_user('cust');
select t.fails('only own orders', format($$select public.customer_request_return('%s', 'refund', 'Not good at all')$$, t.id('g2')), 'not found');
select t.fails('a reason is needed', format($$select public.customer_request_return('%s', 'refund', 'bad')$$, t.id('g1')), 'what went wrong');
select t.eq('refund asked', public.customer_request_return(t.id('g1'), 'refund', 'Jamun were stale')->>'status', 'requested');
select t.fails('asked once', format($$select public.customer_request_return('%s', 'refund', 'Again please')$$, t.id('g1')), 'already asked');
select t.as_user('h_user');
select t.eq('vendor sees it', public.vendor_list_returns()->0->>'reason', 'Jamun were stale');
select t.fails('reject needs a reason', format($$select public.vendor_decide_return('%s', 'reject')$$, (public.vendor_list_returns()->0->>'id')), 'Write the reason for the customer (at least 5 characters)');
select t.eq('approve', (public.vendor_decide_return((public.vendor_list_returns()->0->>'id')::uuid, 'approve', null, null, 'Sorry, refund aa raha hai'))->0->>'status', 'approved');
select t.fails('refund at most the order total', format($$select public.vendor_decide_return('%s', 'refunded', 99999, 'upi')$$, (public.vendor_list_returns()->0->>'id')), 'The amount can be 0 up to the order amount (Rs');
select t.eq('refund recorded as UPI', (public.vendor_decide_return((public.vendor_list_returns()->0->>'id')::uuid, 'refunded', 99.99, 'upi'))->0->>'refund_method', 'upi');
select t.as_user('cust');
select t.eq('customer sees the refund', public.customer_get_return(t.id('g1'))->>'status', 'refunded');
reset role;
select t.eq('customer was told', (select count(*) from public.notifications where user_id = t.id('cust') and data->>'type' = 'website_return'), 2::bigint);
update public.orders set delivered_at = now() - interval '3 days' where id = t.id('g2');
set local role authenticated;
select t.as_user('cust2');
select t.fails('after 48 hours: call the shop', format($$select public.customer_request_return('%s', 'return', 'Too spicy for me')$$, t.id('g2')), '48 hours');

-- ======================= customer notes =======================
select t.as_user('h_user');
select t.eq('tags saved', public.vendor_save_customer_note(t.id('cust'), array['VIP', ' VIP ', 'Pays UPI', ''], 'Likes extra raita')->t.id('cust')::text->'tags', '["Pays UPI", "VIP"]'::jsonb);
select t.fails('only own customers', format($$select public.vendor_save_customer_note('%s', array['x'], null)$$, t.id('admin')), 'Customer not found');

-- ======================= export =======================
select t.eq('orders export', jsonb_array_length(public.vendor_export('orders')), 2);
select t.eq('export has the bill numbers', (select string_agg(x->>'bill', ',' order by x->>'bill') from jsonb_array_elements(public.vendor_export('orders')) x), 'INV/' || public.website_fy(now()) || '/0001,INV/' || public.website_fy(now()) || '/0002');
select t.eq('customers export keeps the notes', (select x->>'note' from jsonb_array_elements(public.vendor_export('customers')) x where x->>'name' = 'Asha'), 'Likes extra raita');
select t.eq('products export', jsonb_array_length(public.vendor_export('products')) >= 3, true);
select t.as_user('k_user');
select t.fails('export needs Pro', $$select public.vendor_export('orders')$$, 'Pro plan');
reset role;

rollback;
