-- Tests for 20261231190000_security_fixes.sql (riders, stopped shops, delivery code, server-only functions).
-- Run on a database that has all migrations applied (a branch or a local copy), NEVER on production:
--   psql "$BRANCH_DB_URL" -v ON_ERROR_STOP=1 -f supabase/tests/security_fixes_test.sql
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
insert into t.ids select k, gen_random_uuid() from unnest(array['r_user','rider','r2_user','rider2','o1','o2','o3','o4','g1','g2','grp','paid','bad','a1']) k;
insert into public.profiles(id, full_name, phone, role, is_active, city_id) values
  (t.id('r_user'), 'Rider One', '+919000000041', 'delivery_partner', true, t.id('city')), (t.id('r2_user'), 'Rider Two', '+919000000042', 'delivery_partner', true, t.id('city'));
insert into public.delivery_partners(id, user_id, name, phone, city_id, approval_status, is_active, is_online, is_available, vehicle_type) values
  (t.id('rider'), t.id('r_user'), 'Rider One', '+919000000041', t.id('city'), 'approved', true, true, true, 'bike'), (t.id('rider2'), t.id('r2_user'), 'Rider Two', '+919000000042', t.id('city'), 'approved', true, true, true, 'bike');
set local session_replication_role = replica;
insert into public.order_groups(id, customer_id, city_id) values (t.id('grp'), t.id('cust'), t.id('city'));
insert into public.orders(id, order_number, customer_id, vendor_id, city_id, status, payment_status, payment_method, subtotal, total_amount, delivery_partner_id, delivery_by, group_id) values
  (t.id('o1'), 'T-1', t.id('cust'), t.id('kirana'), t.id('city'), 'out_for_delivery', 'pending', 'cash', 300, 300, t.id('rider'), 'sndmart', null),
  (t.id('o2'), 'T-2', t.id('cust'), t.id('kirana'), t.id('city'), 'out_for_delivery', 'pending', 'cash', 200, 200, t.id('rider'), 'sndmart', null),
  (t.id('o3'), 'T-3', t.id('cust2'), t.id('kirana'), t.id('city'), 'ready', 'pending', 'cash', 100, 100, null, 'sndmart', null),
  (t.id('g1'), 'T-G1', t.id('cust'), t.id('kirana'), t.id('city'), 'out_for_delivery', 'pending', 'cash', 100, 100, t.id('rider2'), 'sndmart', t.id('grp')),
  (t.id('g2'), 'T-G2', t.id('cust'), t.id('hotel'), t.id('city'), 'out_for_delivery', 'pending', 'cash', 150, 150, t.id('rider2'), 'sndmart', t.id('grp')),
  (t.id('paid'), 'T-P', t.id('cust'), t.id('kirana'), t.id('city'), 'cancelled', 'paid', 'upi', 500, 500, null, 'sndmart', null);
set local session_replication_role = origin;
insert into public.delivery_assignments(id, order_id, delivery_partner_id, status) values
  (t.id('a1'), t.id('o1'), t.id('rider'), 'out_for_delivery'), (gen_random_uuid(), t.id('o2'), t.id('rider'), 'out_for_delivery'),
  (gen_random_uuid(), t.id('g1'), t.id('rider2'), 'out_for_delivery'), (gen_random_uuid(), t.id('g2'), t.id('rider2'), 'out_for_delivery');
create function t.asg(k text) returns uuid language sql security definer as $$ select a.id from public.delivery_assignments a where a.order_id = t.id(k) order by created_at desc limit 1 $$;
create function t.code(k text) returns text language sql security definer as $$ select code from public.delivery_otp_codes where assignment_id = t.asg(k) $$;
create function t.wrong(k text) returns text language sql security definer as $$ select case when t.code(k) = '0000' then '1111' else '0000' end $$;
create function t.ostatus(k text) returns text language sql security definer as $$ select status::text from public.orders where id = t.id(k) $$;
create function t.photo(k text) returns text language sql security definer as $$ select t.asg(k)::text || '/x.jpg' $$;
update public.delivery_otp_codes c set code = (select code from public.delivery_otp_codes where assignment_id = t.asg('g1')) where assignment_id = t.asg('g2');
insert into public.delivery_partner_reviews(delivery_partner_id, customer_id, order_id, rating) values (t.id('rider'), t.id('cust'), t.id('paid'), 5);
create function t.as_anon() returns void language sql as $$ select set_config('request.jwt.claims', '{"role":"anon"}', true) $$;
create function t.rows_changed(q text) returns int language plpgsql as $$ declare n int; begin execute q; get diagnostics n = row_count; return n; end $$;
grant execute on all functions in schema t to anon, authenticated, service_role;

-- ---------- 1. riders on / off, reviews ----------
set local role anon; select t.as_anon();
select t.fails('a visitor cannot switch a rider off', format('select public.set_delivery_partner_availability(%L, false, false)', t.id('rider')), 'permission denied');
select t.eq('a visitor sees no rider reviews', (select count(*)::int from public.delivery_partner_reviews), 0);
select t.fails('a visitor cannot finish a delivery', format('select public.delivery_partner_complete_delivery(%L, %L, null)', t.id('a1'), '1'), 'permission denied');
reset role; set local role authenticated;
select t.as_user('cust2'); select t.fails('a customer cannot switch a rider off', format('select public.set_delivery_partner_availability(%L, false, false)', t.id('rider')), 'Not authorized');
select t.eq('another customer sees no rider reviews', (select count(*)::int from public.delivery_partner_reviews), 0);
select t.as_user('cust'); select t.eq('the customer sees the own review', (select count(*)::int from public.delivery_partner_reviews), 1);
select t.as_user('r2_user'); select t.fails('another rider cannot switch a rider off', format('select public.set_delivery_partner_availability(%L, false, false)', t.id('rider')), 'Not authorized');
select t.as_user('r_user'); select t.eq('the rider sees the own reviews', (select count(*)::int from public.delivery_partner_reviews), 1);
select t.eq('the rider switches off', public.set_delivery_partner_availability(t.id('rider'), true, false), true);
select t.as_user('cadmin'); select t.eq('the City Admin can switch a rider', public.set_delivery_partner_availability(t.id('rider'), true, true), true);
select t.eq('the City Admin sees rider reviews', (select count(*)::int from public.delivery_partner_reviews), 1);
reset role; set local role service_role; select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select t.eq('the server can switch a rider', public.set_delivery_partner_availability(t.id('rider'), true, true), true);

-- ---------- 2. stopped shops ----------
reset role; select set_config('request.jwt.claims', '{}', true); update public.vendors set is_active = false where id = t.id('kirana');
set local role authenticated; select t.as_user('k_user');
select t.fails('a stopped shop cannot start itself', format('update public.vendors set is_active = true where id = %L', t.id('kirana')), 'Only an admin can change');
select t.fails('no badge by itself', format('update public.vendors set store_verified = true where id = %L', t.id('kirana')), 'Only an admin can change');
select t.fails('no cash limit by itself', format('update public.vendors set store_cod_limit = 99999 where id = %L', t.id('kirana')), 'Only an admin can change');
select t.fails('no price tier by itself', format('update public.vendors set price_tier_override = %L where id = %L', 'premium', t.id('kirana')), 'Only an admin can change');
select t.fails('no other category by itself', format('update public.vendors set store_category_id = null where id = %L', t.id('kirana')), 'Only an admin can change');
select t.fails('no lower commission by itself', format('update public.vendors set commission_percent = 0 where id = %L', t.id('kirana')), 'Only an admin can change');
select t.eq('the shop still changes its own profile', t.rows_changed(format('update public.vendors set name = %L, phone = %L, address = %L, opening_time = %L, banner_url = %L, is_open = false, city_id = city_id, latitude = 15.1 where id = %L', 'New Name', '+919000000032', 'Main Road', '08:00', 'x', t.id('kirana'))), 1);
select t.as_user('cadmin'); select t.eq('the City Admin starts the shop again', t.rows_changed(format('update public.vendors set is_active = true, store_verified = true, store_cod_limit = 500 where id = %L', t.id('kirana'))), 1);
select t.as_user('admin'); select t.eq('the super admin can change it too', t.rows_changed(format('update public.vendors set store_verified = false where id = %L', t.id('kirana'))), 1);

-- ---------- 3. the delivery code ----------
select t.eq('every delivery has a code of 4 digits', t.code('o1') ~ '^[0-9]{4}$', true);
select t.as_user('cust'); select t.eq('the customer sees the code', (select a.delivery_otp from public.delivery_assignments a where a.order_id = t.id('o1')), t.code('o1'));
select t.as_user('cust2'); select t.eq('another customer sees no delivery', (select count(*)::int from public.delivery_assignments a where a.order_id = t.id('o1')), 0);
select t.as_user('k_user'); select t.eq('the shop does not see the code', (select a.delivery_otp from public.delivery_assignments a where a.order_id = t.id('o1')), null::text);
select t.as_user('r_user'); select t.eq('the rider sees the delivery', (select count(*)::int from public.delivery_assignments a where a.order_id = t.id('o1')), 1);
select t.eq('the rider does not see the code', (select a.delivery_otp from public.delivery_assignments a where a.order_id = t.id('o1')), null::text);
select t.eq('no trick with a made-up row', (select public.delivery_otp(row(t.id('a1'), t.id('o1'), t.id('rider'), null, null, null, null, null, null, null, null, null, null, null, null, null, null, null)::public.delivery_assignments)), null::text);
select t.eq('the details have no code', public.get_delivery_assignment_details(t.id('a1')) ->> 'delivery_otp', null::text);
select t.fails('the rider cannot read the code table', 'select * from public.delivery_otp_codes', 'permission denied');
select t.fails('the rider cannot use the old check', format('select public.verify_delivery_otp(%L, %L, null)', t.id('a1'), '1'), 'permission denied');
select t.fails('the rider cannot call the inner function', format('select public.delivery_partner_complete_delivery_impl(%L, %L, null)', t.id('a1'), '1'), 'permission denied');
select t.fails('the rider cannot finish without the OTP', format('select public.transition_order_status(%L, %L)', t.id('o1'), 'delivered'), 'Invalid delivery transition');
select t.eq('no direct change of the order', t.rows_changed(format('update public.orders set status = %L where id = %L', 'delivered', t.id('o1'))), 0);
select t.eq('no direct change of the delivery', t.rows_changed(format('update public.delivery_assignments set status = %L where id = %L', 'delivered', t.id('a1'))), 0);
select t.fails('a wrong photo is still refused', format('select public.delivery_partner_complete_delivery(%L, %L, %L)', t.id('a1'), t.code('o1'), 'other/x.jpg'), 'Invalid delivery proof photo');
select t.eq('a wrong code: message for the app', public.delivery_partner_complete_delivery(t.id('a1'), t.wrong('o1'), t.photo('o1')) ->> 'message', 'Invalid delivery OTP');
select t.eq('a wrong code: status 400', current_setting('response.status', true), '400');
select set_config('response.status', '', true);
select t.eq('a wrong code: the order stays open', t.ostatus('o1'), 'out_for_delivery');
select t.eq('the right code finishes', public.delivery_partner_complete_delivery(t.id('a1'), ' ' || t.code('o1') || ' ', t.photo('o1')) ->> 'status', 'delivered');
select t.eq('the order is delivered', t.ostatus('o1'), 'delivered');
select t.eq('no error status after success', coalesce(current_setting('response.status', true), ''), '');
select t.fails('not twice', format('select public.delivery_partner_complete_delivery(%L, %L, %L)', t.id('a1'), t.code('o1'), t.photo('o1')), 'Order must be picked up first');
select t.eq('five wrong codes in 15 minutes', (select count(*)::int from generate_series(1, 5) g where public.delivery_partner_deliver_group(t.asg('o2'), t.wrong('o2'), t.photo('o2')) ->> 'message' = 'Invalid delivery OTP'), 5);
select t.fails('then it is locked, also for the right code', format('select public.delivery_partner_deliver_group(%L, %L, %L)', t.asg('o2'), t.code('o2'), t.photo('o2')), 'Too many wrong OTPs');
reset role; update public.delivery_otp_attempts set attempted_at = now() - interval '16 minutes' where assignment_id = t.asg('o2'); set local role authenticated;
select t.eq('after 15 minutes the right code works', public.delivery_partner_deliver_group(t.asg('o2'), t.code('o2'), t.photo('o2')) -> 0 ->> 'status', 'delivered');
select t.eq('cash is written down once per order', (select count(*)::int || ' ' || sum(amount) from public.delivery_partner_cash_ledger where delivery_partner_id = t.id('rider') and entry_type = 'collected'), '2 500.00');
select t.as_user('r2_user');
select t.fails('another rider cannot finish it', format('select public.delivery_partner_complete_delivery(%L, %L, %L)', t.asg('o1'), t.code('o1'), t.photo('o1')), 'Assignment not found');
select t.eq('trip: wrong tries count together', (select count(*)::int from (select public.delivery_partner_deliver_group(t.asg(k), t.wrong('g1'), t.photo(k)) ->> 'message' m from unnest(array['g1','g2','g1','g2']) k) x where m = 'Invalid delivery OTP'), 4);
select t.eq('trip: one code finishes both shops', jsonb_array_length(public.delivery_partner_deliver_group(t.asg('g1'), t.code('g1'), t.photo('g1'))), 2);
select t.eq('trip: both orders are delivered', t.ostatus('g1') || t.ostatus('g2'), 'delivereddelivered');
select t.as_user('cadmin');
select t.eq('a rider given by the City Admin', (public.city_admin_assign_delivery_partner(t.id('o3'), t.id('rider'))).status, 'assigned');
select t.eq('that delivery has a code too', t.code('o3') ~ '^[0-9]{4}$', true);
select t.as_user('cust2'); select t.eq('and the customer sees it', (select a.delivery_otp from public.delivery_assignments a where a.order_id = t.id('o3')), t.code('o3'));
select t.as_user('r_user'); select t.eq('the rider accepts it', (public.delivery_partner_respond_assignment(t.asg('o3'), true)).status, 'accepted');
select t.as_user('cadmin'); select t.eq('the City Admin can finish an order without the OTP, as before', public.transition_order_status(t.id('o3'), 'delivered'), true);
reset role; select t.eq('the server makes a new code', public.generate_delivery_otp(t.asg('o3')) = t.code('o3'), true);

-- ---------- 4. server only ----------
set local role authenticated;
select t.as_user('k_user'); select t.fails('a shop cannot mark an order refunded', format('select public.mark_cancelled_order_refund_required(%L)', t.id('paid')), 'permission denied');
select t.as_user('r_user'); select t.fails('a rider cannot mark an order refunded', format('select public.mark_cancelled_order_refund_required(%L)', t.id('paid')), 'permission denied');
select t.fails('nobody builds a call list from outside', format('select public.voice_campaign_build_targets(%L)', t.id('bad')), 'permission denied');
select t.as_user('admin'); select t.eq('the super admin marks it, as before', (public.admin_mark_order_refunded(t.id('paid'))).payment_status::text, 'refunded');
rollback;
