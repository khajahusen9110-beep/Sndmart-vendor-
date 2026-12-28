-- Tests for 20261219120000_vendor_own_delivery.sql (needs the phase 1 migration too,
-- and 20261220100000_own_delivery_approval_otp.sql: own delivery needs City Admin approval and the customer's OTP).
-- Run on a database that has the migration applied (a Supabase development branch or a local copy), NEVER on production:
--   psql "$BRANCH_DB_URL" -v ON_ERROR_STOP=1 -f supabase/tests/vendor_own_delivery_test.sql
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
-- the customer's own-delivery OTP (vendors cannot read it; the test owner can)
create or replace function t.otp(o uuid) returns text language sql security definer set search_path to 'public' as $$ select public.own_delivery_otp_ensure(o) $$;
grant execute on function t.otp(uuid) to anon, authenticated;

-- ---------- fixtures ----------
insert into t.ids values ('city', gen_random_uuid()), ('own_user', gen_random_uuid()), ('own', gen_random_uuid()), ('snd_user', gen_random_uuid()), ('snd', gen_random_uuid()),
  ('cust', gen_random_uuid()), ('addr', gen_random_uuid()), ('rider_user', gen_random_uuid()), ('rider', gen_random_uuid()), ('g1', gen_random_uuid()), ('g2', gen_random_uuid());
insert into public.cities(id, name) values (t.id('city'), 'Test City');
insert into public.profiles(id, full_name, phone, role, is_active, city_id) values
  (t.id('own_user'), 'Own Owner', '+919000000011', 'vendor', true, t.id('city')),
  (t.id('snd_user'), 'Snd Owner', '+919000000012', 'vendor', true, t.id('city')),
  (t.id('cust'), 'Meena', '+919000000013', 'customer', true, t.id('city'));
insert into public.vendors(id, user_id, name, vendor_type, latitude, longitude, city_id, is_open, is_active, approval_status) values
  (t.id('own'), t.id('own_user'), 'Own Kitchen', 'hotel', 15.0, 75.0, t.id('city'), true, true, 'approved'),
  (t.id('snd'), t.id('snd_user'), 'Rider Kitchen', 'hotel', 15.0, 75.0, t.id('city'), true, true, 'approved');
insert into public.customer_addresses(id, user_id, label, recipient_name, phone, address_line, lat, lng, city_id)
values (t.id('addr'), t.id('cust'), 'Home', 'Meena', '+919000000013', '12 Gandhi Road', 15.01, 75.0, t.id('city'));
insert into public.delivery_partners(id, user_id, city_id, approval_status, is_active, is_online, is_available, latitude, longitude, last_location_at)
values (t.id('rider'), t.id('rider_user'), t.id('city'), 'approved', true, true, true, 15.0, 75.0, now());

-- ---------- the choice ----------
set local role authenticated;
select t.as_user(t.id('own_user'));
select t.eq('starts on Sndmart delivery', public.vendor_get_delivery_mode()->>'mode', 'sndmart');
select t.fails('own delivery needs City Admin approval', $$select public.vendor_set_delivery_mode('own')$$, 'Own delivery is off now. Ask the City Admin to turn it on');
reset role; select t.as_server();
update public.vendors set own_delivery_allowed = true where id = t.id('own');   -- what admin_set_vendor_own_delivery does
set local role authenticated;
select t.as_user(t.id('own_user'));
select t.eq('switch to own delivery', public.vendor_set_delivery_mode('own')->>'mode', 'own');
select t.fails('unknown mode', $$select public.vendor_set_delivery_mode('drone')$$, 'Delivery: choose sndmart or own');
select t.fails('vendor cannot use the admin switch', format($$select public.admin_set_vendor_delivery_mode('%s', 'sndmart')$$, t.id('own')), 'Not allowed');
reset role; select t.as_server();
select t.eq('website charge is 0 for own delivery', public.website_order_delivery_charge((select v from public.vendors v where id = t.id('own')), 7.2), 0::numeric);
select t.eq('website charge stays for Sndmart delivery', public.website_order_delivery_charge((select v from public.vendors v where id = t.id('snd')), 7.2), 80::numeric);

-- ---------- orders take the mode when placed ----------
-- own: cash app order (items 200, delivery 30, handling 20, commission 30 -> vendor 170); upi app order; website order
insert into public.orders(id, customer_id, vendor_id, address_id, city_id, status, payment_method, subtotal, delivery_fee, handling_fee, total_amount, commission_amount, vendor_amount, channel)
values (gen_random_uuid(), t.id('cust'), t.id('own'), t.id('addr'), t.id('city'), 'confirmed', 'cash', 200, 30, 20, 250, 30, 170, 'app');
insert into t.ids select 'o_cash', id from public.orders where vendor_id = t.id('own') and payment_method = 'cash';
insert into public.orders(customer_id, vendor_id, address_id, city_id, status, payment_method, subtotal, delivery_fee, handling_fee, total_amount, commission_amount, vendor_amount, channel)
values (t.id('cust'), t.id('own'), t.id('addr'), t.id('city'), 'confirmed', 'upi', 200, 30, 20, 250, 30, 170, 'app');
insert into t.ids select 'o_upi', id from public.orders where vendor_id = t.id('own') and payment_method = 'upi';
insert into public.payment_transactions(order_id, amount, status) values (t.id('o_upi'), 250, 'paid');
insert into public.orders(customer_id, vendor_id, address_id, city_id, status, payment_method, subtotal, delivery_fee, total_amount, commission_amount, vendor_amount, channel)
values (t.id('cust'), t.id('snd'), t.id('addr'), t.id('city'), 'confirmed', 'cash', 100, 30, 130, 15, 85, 'app');
insert into t.ids select 'o_snd', id from public.orders where vendor_id = t.id('snd');
select t.eq('own vendor order: delivered by vendor', (select delivery_by from public.orders where id = t.id('o_cash')), 'vendor');
select t.eq('Sndmart vendor order: delivered by rider', (select delivery_by from public.orders where id = t.id('o_snd')), 'sndmart');

-- ---------- no rider for own delivery ----------
set local role authenticated;
select t.as_user(t.id('own_user'));
select t.eq('own: start preparing', (public.vendor_update_order_status(t.id('o_cash'), 'preparing')).status::text, 'preparing');
select t.as_user(t.id('snd_user'));
select t.eq('Sndmart: start preparing', (public.vendor_update_order_status(t.id('o_snd'), 'preparing')).status::text, 'preparing');
reset role; select t.as_server();
select t.eq('no rider asked for the own order', (select count(*) from public.delivery_assignments where order_id = t.id('o_cash')), 0::bigint);
select t.eq('rider asked for the Sndmart order', (select count(*) from public.delivery_assignments where order_id = t.id('o_snd')), 1::bigint);
select t.fails('a manual rider pick is refused', format($$insert into public.delivery_assignments(order_id, delivery_partner_id, status) values ('%s', '%s', 'assigned')$$, t.id('o_cash'), t.id('rider')), 'delivers its own orders');
-- customer cannot move an order to the other mode
set local role authenticated;
select t.as_user(t.id('cust'));
select set_config('sndmart.internal_checkout', 'false', true);
reset role; select t.as_server();
create policy t_cust_update on public.orders for update to authenticated using (customer_id = auth.uid());
set local role authenticated;
select t.as_user(t.id('cust'));
select t.fails('customer cannot change who delivers', format($$update public.orders set delivery_by = 'sndmart' where id = '%s'$$, t.id('o_cash')), 'only be changed by the server');

-- ---------- the vendor delivers ----------
select t.as_user(t.id('own_user'));
select t.eq('own: out for delivery', (public.vendor_update_order_status(t.id('o_cash'), 'out_for_delivery')).status::text, 'out_for_delivery');
select t.fails('own: delivered needs the OTP', format($$select public.vendor_update_order_status('%s', 'delivered')$$, t.id('o_cash')), 'Invalid vendor transition');
select t.eq('own: delivered with the OTP', (public.vendor_complete_own_delivery(t.id('o_cash'), t.otp(t.id('o_cash')))->>'ok')::boolean, true);
select t.eq('own upi: ready path', (public.vendor_update_order_status(t.id('o_upi'), 'preparing')).status::text, 'preparing');
select t.eq('own upi: ready', (public.vendor_update_order_status(t.id('o_upi'), 'ready')).status::text, 'ready');
select t.eq('own upi: out from ready', (public.vendor_update_order_status(t.id('o_upi'), 'out_for_delivery')).status::text, 'out_for_delivery');
select t.eq('own upi: delivered with the OTP', (public.vendor_complete_own_delivery(t.id('o_upi'), t.otp(t.id('o_upi')))->>'ok')::boolean, true);
select t.as_user(t.id('snd_user'));
select t.fails('Sndmart order: vendor cannot take it out', format($$select public.vendor_update_order_status('%s', 'out_for_delivery')$$, t.id('o_snd')), 'Invalid vendor transition');

-- ---------- money ----------
reset role; select t.as_server();
select t.eq('cash order: order credit 170', (select amount from public.vendor_wallet_transactions where order_id = t.id('o_cash') and type = 'credit'), 170::numeric);
select t.eq('cash order: cash 250 taken off', (select amount from public.vendor_wallet_transactions where order_id = t.id('o_cash') and type = 'own_delivery_cash'), 250::numeric);
select t.eq('cash order: delivery fee 30 to vendor', (select amount from public.vendor_wallet_transactions where order_id = t.id('o_cash') and type = 'adjustment'), 30::numeric);
select t.eq('upi order: no cash line', (select count(*) from public.vendor_wallet_transactions where order_id = t.id('o_upi') and type = 'own_delivery_cash'), 0::bigint);
-- cash: 170 - 250 + 30 = -50 (Sndmart's commission 30 + handling 20); upi: 170 + 30 = 200
select t.eq('wallet: 200 - 50 = 150', public.vendor_wallet_balance(t.id('own')), 150::numeric);
update public.orders set status = 'delivered' where id = t.id('o_cash');
select t.eq('settles once', (select count(*) from public.vendor_wallet_transactions where order_id = t.id('o_cash')), 3::bigint);
insert into public.city_admins(user_id, city_id) values (t.id('own_user'), t.id('city'));
set local role authenticated;
select t.as_user(t.id('own_user'));
select t.eq('reconciliation has no difference', (select (r->>'difference')::numeric from jsonb_array_elements(public.city_admin_vendor_wallet_reconciliation(t.id('city'))) r where r->>'vendor_id' = t.id('own')::text), 0::numeric);
reset role; select t.as_server();
delete from public.city_admins where user_id = t.id('own_user');

-- ---------- customer contact ----------
set local role authenticated;
select t.as_user(t.id('own_user'));
select t.eq('own delivery shows the phone', public.vendor_order_contact(t.id('o_cash'))->>'phone', '+919000000013');
select t.eq('own delivery shows the address', public.vendor_order_contact(t.id('o_cash'))->>'address', '12 Gandhi Road');
select t.as_user(t.id('snd_user'));
select t.fails('rider order hides the phone', format($$select public.vendor_order_contact('%s')$$, t.id('o_snd')), 'A Sndmart rider delivers this order, so the customer''s number is not shown');
select t.fails('other vendor''s order', format($$select public.vendor_order_contact('%s')$$, t.id('o_cash')), 'Order not found');
reset role; select t.as_server();
insert into public.orders(customer_id, vendor_id, address_id, city_id, status, payment_method, subtotal, total_amount, channel)
values (t.id('cust'), t.id('snd'), t.id('addr'), t.id('city'), 'confirmed', 'cash', 100, 100, 'website');
insert into t.ids select 'o_web_snd', id from public.orders where vendor_id = t.id('snd') and channel = 'website';
set local role authenticated;
select t.as_user(t.id('snd_user'));
select t.fails('website order brought by a rider hides the phone too', format($$select public.vendor_order_contact('%s')$$, t.id('o_web_snd')), 'A Sndmart rider delivers this order, so the customer''s number is not shown');

-- ---------- multi-shop trips ----------
reset role; select t.as_server();
insert into public.order_groups(id, city_id, customer_id) values (t.id('g1'), t.id('city'), t.id('cust')), (t.id('g2'), t.id('city'), t.id('cust'));
insert into public.orders(customer_id, vendor_id, address_id, city_id, status, group_id, total_amount) values
  (t.id('cust'), t.id('own'), t.id('addr'), t.id('city'), 'confirmed', t.id('g1'), 100),
  (t.id('cust'), t.id('snd'), t.id('addr'), t.id('city'), 'confirmed', t.id('g1'), 100),
  (t.id('cust'), t.id('own'), t.id('addr'), t.id('city'), 'confirmed', t.id('g2'), 100);
select t.eq('mixed trip dispatched', public.group_try_dispatch(t.id('g1')), true);
select t.eq('rider gets only the Sndmart shop''s order', (select count(*) from public.delivery_assignments a join public.orders o on o.id = a.order_id where o.group_id = t.id('g1')), 1::bigint);
select t.eq('own-only trip is not cancelled', public.group_try_dispatch(t.id('g2')), true);
select t.eq('own-only trip status', (select status from public.order_groups where id = t.id('g2')), 'open');

-- ---------- switching back changes only new orders ----------
set local role authenticated;
select t.as_user(t.id('own_user'));
select t.eq('back to Sndmart delivery', public.vendor_set_delivery_mode('sndmart')->>'mode', 'sndmart');
reset role; select t.as_server();
select t.eq('old order keeps own delivery', (select delivery_by from public.orders where id = t.id('o_cash')), 'vendor');
insert into public.orders(customer_id, vendor_id, address_id, city_id, status, total_amount) values (t.id('cust'), t.id('own'), t.id('addr'), t.id('city'), 'confirmed', 50);
select t.eq('new order goes to riders', (select delivery_by from public.orders where vendor_id = t.id('own') and total_amount = 50), 'sndmart');

select 'ALL OWN DELIVERY TESTS PASSED' as result;
rollback;
