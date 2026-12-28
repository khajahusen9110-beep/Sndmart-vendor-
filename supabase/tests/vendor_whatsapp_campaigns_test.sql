-- Tests for 20261230180000_vendor_whatsapp_campaigns.sql (WhatsApp offer campaigns).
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
-- two delivered customers of the hotel; only Asha said yes to WhatsApp offers
set local role authenticated;
select t.as_user('cust');
insert into t.ids select 'o1', id from public.checkout_website_order(t.id('sf_h'), t.id('addr'), 'cash', jsonb_build_array(t.item('naan', 2)));
select t.as_user('cust2');
insert into t.ids select 'o2', id from public.checkout_website_order(t.id('sf_h'), t.id('addr2'), 'cash', jsonb_build_array(t.item('naan', 2)));
reset role;
select t.deliver('o1'); select t.deliver('o2');
insert into public.wa_marketing_optin(phone, source) values ('919000000033', 'test'), ('919000000034', 'test');
insert into public.wa_optouts(phone) values ('919000000034');

set local role authenticated;
select t.as_user('h_user');
select t.eq('not ready yet', (public.vendor_get_whatsapp_campaigns()->>'ready')::boolean, false);
select t.eq('1 customer can get it', (public.vendor_get_whatsapp_campaigns()->>'audience')::int, 1);
select t.fails('off until set up', $$select public.vendor_send_whatsapp_campaign('Biryani 10% off', 1)$$, 'chalu nahi');
reset role;
update public.wa_notify_templates set enabled = true where key = 'vendor_offer';
update public.website_channel_settings set wa_campaign_price = 1 where city_id = t.id('city');
set local role authenticated;
select t.as_user('h_user');
select t.eq('ready', (public.vendor_get_whatsapp_campaigns()->>'ready')::boolean, true);
select t.fails('no links', $$select public.vendor_send_whatsapp_campaign('See www.x.com', 1)$$, 'link');
select t.fails('count changed', $$select public.vendor_send_whatsapp_campaign('Biryani 10% off', 5)$$, 'badal gayi');
select t.fails('wallet too low', $$select public.vendor_send_whatsapp_campaign('Biryani 10% off', 1)$$, 'Wallet');
reset role;
insert into public.vendor_wallet_transactions(vendor_id, type, amount, description) values (t.id('hotel'), 'credit', 100, 'test');
set local role authenticated;
select t.as_user('h_user');
select t.eq('sent to 1', (public.vendor_send_whatsapp_campaign(' Biryani *10%* off ', 1)->>'sent_to')::int, 1);
select t.fails('once in 3 days', $$select public.vendor_send_whatsapp_campaign('Again', 1)$$, '3 din');
select t.as_user('k_user');
select t.fails('Free plan cannot', $$select public.vendor_send_whatsapp_campaign('Sale', 1)$$, 'Growth plan');
reset role;
select t.eq('one message queued, to Asha', (select phone from public.wa_outbox where template_key = 'vendor_offer'), '919000000033');
select t.eq('offer text cleaned', (select params->>1 from public.wa_outbox where template_key = 'vendor_offer'), 'Biryani 10% off');
select t.eq('website link in the message', (select params->>2 from public.wa_outbox where template_key = 'vendor_offer') like 'https://biryani-house.%', true);
select t.eq('Rs 1 taken from the wallet', (select amount from public.vendor_wallet_transactions where vendor_id = t.id('hotel') and type = 'website_fee' and description like 'WhatsApp%'), 1.00);

set local role authenticated;
select t.as_user('cadmin');
select t.eq('city admin reads', (public.admin_get_website_extras(t.id('city'))->>'wa_campaign_price')::numeric, 1::numeric);
select t.eq('city admin saves', (public.admin_save_website_extras(t.id('city'), 80, 0.9)->>'ai_chat_daily')::int, 80);
select t.fails('price limit', format($$select public.admin_save_website_extras('%s', 80, 50)$$, t.id('city')), '0 se 10');
select t.as_user('h_user');
select t.fails('vendor cannot', format($$select public.admin_save_website_extras('%s', 80, 0)$$, t.id('city')), 'Not allowed');
reset role;

rollback;
