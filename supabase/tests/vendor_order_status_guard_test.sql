-- Tests for 20261219130000_vendor_order_status_guard.sql (needs the phase 1, design and own delivery migrations,
-- and 20261220100000_own_delivery_approval_otp.sql: own delivery needs City Admin approval and the customer's OTP).
-- Run on a development branch or a local copy, NEVER on production:
--   psql "$BRANCH_DB_URL" -v ON_ERROR_STOP=1 -f supabase/tests/vendor_order_status_guard_test.sql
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
create or replace function t.set_status(o uuid, s text) returns text language plpgsql as $$
begin
  -- each call is like a new request from the app: a flag that server code set earlier in this test transaction is cleared
  perform set_config('sndmart.internal_checkout', '', true);
  update public.orders set status = s::public.order_status where id = o; return (select status::text from public.orders where id = o); end $$;
grant execute on function t.set_status(uuid, text) to anon, authenticated;
-- the customer's own-delivery OTP (vendors cannot read it; the test owner can)
create or replace function t.otp(o uuid) returns text language sql security definer set search_path to 'public' as $$ select public.own_delivery_otp_ensure(o) $$;
grant execute on function t.otp(uuid) to anon, authenticated;

-- ---------- fixtures ----------
insert into t.ids values ('city', gen_random_uuid()), ('v_user', gen_random_uuid()), ('v', gen_random_uuid()), ('o_user', gen_random_uuid()), ('own', gen_random_uuid()),
  ('other_user', gen_random_uuid()), ('other', gen_random_uuid()), ('cust', gen_random_uuid()), ('admin', gen_random_uuid());
insert into public.cities(id, name) values (t.id('city'), 'Test City');
insert into public.profiles(id, full_name, phone, role, is_active, city_id) values
  (t.id('v_user'), 'Rider Shop', '+919000000031', 'vendor', true, t.id('city')),
  (t.id('o_user'), 'Own Shop', '+919000000032', 'vendor', true, t.id('city')),
  (t.id('other_user'), 'Other Shop', '+919000000033', 'vendor', true, t.id('city')),
  (t.id('cust'), 'Asha', '+919000000034', 'customer', true, t.id('city')),
  (t.id('admin'), 'Admin', '+919000000039', 'super_admin', true, null);
insert into public.vendors(id, user_id, name, vendor_type, city_id, is_open, is_active, approval_status, delivery_mode, own_delivery_allowed) values
  (t.id('v'), t.id('v_user'), 'Rider Kitchen', 'hotel', t.id('city'), true, true, 'approved', 'sndmart', false),
  (t.id('own'), t.id('o_user'), 'Own Kitchen', 'hotel', t.id('city'), true, true, 'approved', 'own', true),
  (t.id('other'), t.id('other_user'), 'Other Kitchen', 'hotel', t.id('city'), true, true, 'approved', 'sndmart', false);
create or replace function t.new_order(v uuid, s text, pm text default 'cash') returns uuid language sql as $$
  insert into public.orders(customer_id, vendor_id, city_id, status, payment_method, subtotal, total_amount, vendor_amount)
  values (t.id('cust'), v, t.id('city'), s::public.order_status, pm::public.payment_method, 100, 100, 85) returning id $$;
insert into t.ids values ('r1', t.new_order(t.id('v'), 'confirmed')), ('r2', t.new_order(t.id('v'), 'ready')), ('r3', t.new_order(t.id('v'), 'out_for_delivery')),
  ('r4', t.new_order(t.id('v'), 'pending')), ('r5', t.new_order(t.id('v'), 'delivered')), ('r6', t.new_order(t.id('v'), 'confirmed')),
  ('w1', t.new_order(t.id('own'), 'confirmed')), ('w2', t.new_order(t.id('own'), 'ready')), ('w3', t.new_order(t.id('own'), 'preparing'));
select t.eq('rider order snapshot', (select delivery_by from public.orders where id = t.id('r1')), 'sndmart');
select t.eq('own order snapshot', (select delivery_by from public.orders where id = t.id('w1')), 'vendor');

-- ---------- the step list ----------
select t.eq('confirmed -> preparing ok', public.vendor_order_status_step_allowed('confirmed', 'preparing', false), true);
select t.eq('ready -> delivered never', public.vendor_order_status_step_allowed('ready', 'delivered', true), false);
select t.eq('out_for_delivery -> delivered only own', public.vendor_order_status_step_allowed('out_for_delivery', 'delivered', false), false);
select t.eq('out_for_delivery -> delivered not even own (only with the OTP)', public.vendor_order_status_step_allowed('out_for_delivery', 'delivered', true), false);

-- ---------- vendor of an order a Sndmart rider delivers ----------
set local role authenticated;
select t.as_user(t.id('v_user'));
select t.eq('start preparing', t.set_status(t.id('r1'), 'preparing'), 'preparing');
select t.eq('mark ready', t.set_status(t.id('r1'), 'ready'), 'ready');
select t.eq('accept a new order', t.set_status(t.id('r4'), 'confirmed'), 'confirmed');
select t.eq('cancel before preparing', t.set_status(t.id('r6'), 'cancelled'), 'cancelled');
select t.fails('cannot mark a rider order delivered', format($$select t.set_status('%s', 'delivered')$$, t.id('r3')), 'A Sndmart rider delivers this order. Only the rider can mark it "out for delivery" and "delivered"');
select t.fails('cannot send a rider order out', format($$select t.set_status('%s', 'out_for_delivery')$$, t.id('r2')), 'A Sndmart rider delivers this order. Only the rider can mark it "out for delivery" and "delivered"');
select t.fails('cannot jump ready -> delivered', format($$select t.set_status('%s', 'delivered')$$, t.id('r2')), 'Sndmart rider');
select t.fails('cannot cancel once ready', format($$select t.set_status('%s', 'cancelled')$$, t.id('r2')), 'An order cannot go from "');
select t.fails('cannot reopen a delivered order', format($$select t.set_status('%s', 'preparing')$$, t.id('r5')), 'An order cannot go from "');
select t.fails('cannot step back ready -> preparing', format($$select t.set_status('%s', 'preparing')$$, t.id('r2')), 'An order cannot go from "');
-- the app's own path still works
select t.eq('vendor_update_order_status still works', (public.vendor_update_order_status(t.id('r4'), 'preparing')).status::text, 'preparing');

-- ---------- vendor who delivers its own orders ----------
select t.as_user(t.id('o_user'));
select t.eq('own: preparing', t.set_status(t.id('w1'), 'preparing'), 'preparing');
select t.eq('own: straight out from preparing', t.set_status(t.id('w3'), 'out_for_delivery'), 'out_for_delivery');
select t.fails('own: delivered needs the customer''s OTP', format($$select t.set_status('%s', 'delivered')$$, t.id('w3')), 'An order cannot go from "');
select t.eq('own: delivered with the OTP', (public.vendor_complete_own_delivery(t.id('w3'), t.otp(t.id('w3')))->>'ok')::boolean, true);
select t.eq('own: out from ready', t.set_status(t.id('w2'), 'out_for_delivery'), 'out_for_delivery');
select t.fails('own: cannot skip to delivered from preparing', format($$select t.set_status('%s', 'delivered')$$, t.id('w1')), 'An order cannot go from "');
select t.fails('own: cannot undo delivered', format($$select t.set_status('%s', 'out_for_delivery')$$, t.id('w3')), 'An order cannot go from "');

-- ---------- others are not limited by this check ----------
select t.as_user(t.id('admin'));
select t.eq('admin can still correct a status', t.set_status(t.id('r2'), 'delivered'), 'delivered');
reset role;
select t.eq('server code can move any step', t.set_status(t.id('r3'), 'delivered'), 'delivered');
set local role authenticated;
select t.as_user(t.id('v_user'));
select set_config('sndmart.internal_checkout', '', true);
update public.orders set notes = 'ring the bell' where id = t.id('r5');
reset role;
select t.eq('an edit that keeps the status is not checked', (select notes from public.orders where id = t.id('r5')), 'ring the bell');

select 'ALL ORDER STATUS GUARD TESTS PASSED' as result;
rollback;
