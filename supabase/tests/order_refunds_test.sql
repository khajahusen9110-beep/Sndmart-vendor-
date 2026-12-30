-- Tests for 20261231200000_order_refunds.sql (automatic Razorpay refunds of cancelled paid orders).
-- Run on a database that has all migrations applied (a branch or a local copy), NEVER on production:
--   psql "$BRANCH_DB_URL" -v ON_ERROR_STOP=1 -f supabase/tests/order_refunds_test.sql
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

update public.app_settings set value = jsonb_build_object('on', true, 'from', now() - interval '1 day') where key = 'order_auto_refund';
create table t.n(x int); -- helper: orders and payments
create function t.ord(k text, st text, pay text, method text, total numeric, vend text default 'kirana', made timestamptz default now()) returns uuid language plpgsql security definer as $$
declare v uuid := gen_random_uuid(); begin
  insert into t.ids values (k, v);
  set local session_replication_role = replica;
  insert into public.orders(id, order_number, customer_id, vendor_id, city_id, status, payment_status, payment_method, subtotal, total_amount, delivery_by, created_at)
  values (v, 'R-' || k, t.id('cust'), t.id(vend), t.id('city'), st::public.order_status, pay::public.payment_status, method::public.payment_method, total, total, 'sndmart', made);
  set local session_replication_role = origin;
  return v; end $$;
create function t.txn(k text, o text, st text, prov text, amount numeric, raw jsonb default '{}', method text default 'upi') returns uuid language plpgsql security definer as $$
declare v uuid := gen_random_uuid(); begin
  insert into t.ids values (k, v);
  insert into public.payment_transactions(id, order_id, customer_id, provider, provider_payment_id, amount, status, method, raw_response) values (v, t.id(o), t.id('cust'), 'razorpay', prov, amount, st, method, raw);
  return v; end $$;
-- webhook way: order_... stays, the payment is in raw_response
create function t.paid(k text, o text, paise bigint) returns uuid language sql as $$ select t.txn(k, o, 'paid', 'order_' || k, paise / 100.0, jsonb_build_object('id', 'order_' || k, 'amount', paise, 'payment', jsonb_build_object('id', 'pay_' || k, 'amount', paise, 'status', 'captured'))) $$;
create function t.cancel(o text, st text default 'cancelled') returns void language sql security definer as $$ update public.orders set status = st::public.order_status, cancelled_at = now() where id = t.id(o) $$;
create function t.rows(o text) returns text language sql security definer as $$
  select coalesce(string_agg(kind || ':' || status || ':' || amount_paise || ':' || coalesce(razorpay_payment_id, '-'), ' ' order by kind, amount_paise, razorpay_payment_id), 'none') from public.order_refunds where order_id = t.id(o) $$;
create function t.rid(o text, p_kind text default 'cancel') returns uuid language sql security definer as $$ select id from public.order_refunds where order_id = t.id(o) and kind = p_kind order by created_at limit 1 $$;
create function t.o(o text) returns text language sql security definer as $$ select status || '/' || payment_status || '/' || coalesce(advance_state, '-') from public.orders where id = t.id(o) $$;
create function t.wallet() returns int language sql security definer as $$ select count(*)::int from public.customer_wallet_transactions where customer_id = t.id('cust') $$;
create function t.notes(u text, ttl text) returns int language sql security definer as $$ select count(*)::int from public.notifications where user_id = t.id(u) and title = ttl $$;
create function t.due(o text) returns void language sql security definer as $$ update public.order_refunds set next_try_at = now() - interval '1 second' where order_id = t.id(o) $$;
create function t.body(u text, ttl text, o text) returns text language sql security definer as $$ select body from public.notifications where user_id = t.id(u) and title = ttl and data->>'order_id' = t.id(o)::text $$;
create function t.waits(o text) returns text language sql security definer as $$ select (next_try_at - now())::text from public.order_refunds where order_id = t.id(o) and kind = 'cancel' $$;
grant execute on all functions in schema t to anon, authenticated, service_role;
select t.as_server();

-- ---------- 1. what goes into the list ----------
select t.ord('a', 'confirmed', 'paid', 'upi', 223.50), t.paid('ta', 'a', 22350);
select t.cancel('a');
select t.eq('a cancelled paid order: the exact money goes back', t.rows('a'), 'cancel:due:22350:pay_ta');
select t.eq('nothing goes into the old wallet', t.wallet(), 0);
select t.eq('still paid until Razorpay has the refund', t.o('a'), 'cancelled/paid/-');
update public.orders set updated_at = now() where id = t.id('a'); select public.order_refund_enqueue(t.id('a'));
select t.eq('one row, also when it runs again', t.rows('a'), 'cancel:due:22350:pay_ta');
select t.ord('b', 'pending', 'paid', 'upi', 99), t.txn('tb', 'b', 'paid', 'pay_tb', 99, '{"id":"order_tb","amount":9900}');
select t.cancel('b', 'rejected');
select t.eq('rejected by the shop, payment confirmed by the app', t.rows('b'), 'cancel:due:9900:pay_tb');
select t.ord('old', 'confirmed', 'paid', 'upi', 500, 'kirana', now() - interval '2 days'), t.paid('told', 'old', 50000); select t.cancel('old');
select t.eq('an old order is not touched', t.rows('old') || ' ' || t.o('old') || ' ' || t.wallet(), 'none cancelled/paid/- 0');
select t.ord('cod', 'confirmed', 'pending', 'cash', 300); select t.cancel('cod');
select t.eq('cash on delivery: nothing to return', t.rows('cod'), 'none');
select t.ord('two', 'confirmed', 'paid', 'upi', 150), t.paid('tw1', 'two', 15000), t.paid('tw2', 'two', 15000); select t.cancel('two');
select t.eq('paid two times by mistake: both go back', t.rows('two'), 'cancel:due:15000:pay_tw1 cancel:due:15000:pay_tw2');
select t.ord('small', 'confirmed', 'paid', 'upi', 0.5), t.paid('tsm', 'small', 50); select t.cancel('small');
select t.eq('less than Rs 1: the admin decides', t.rows('small'), 'cancel:manual:50:pay_tsm');
-- after the delivery, and the QR code at the door
select t.ord('del', 'delivered', 'paid', 'upi', 400), t.paid('tdel', 'del', 40000); select t.cancel('del');
select t.eq('already delivered: the admin decides', t.rows('del'), 'cancel:manual:40000:pay_tdel');
select t.eq('the City Admin is told', t.notes('cadmin', 'Refund: please decide') >= 1, true);
select t.ord('qr', 'out_for_delivery', 'paid', 'upi', 120), t.txn('tqr', 'qr', 'paid', 'qr_1', 120, '{"payment":{"id":"pay_qr1","amount":12000}}', 'upi_qr'); select t.cancel('qr');
select t.eq('paid at the door: the admin decides', t.rows('qr'), 'cancel:manual:12000:pay_qr1');
insert into public.order_groups(id, customer_id, city_id) select gen_random_uuid(), t.id('cust'), t.id('city');
insert into t.ids select 'grp', id from public.order_groups where customer_id = t.id('cust');
select t.ord('g1', 'out_for_delivery', 'paid', 'upi', 100), t.ord('g2', 'out_for_delivery', 'paid', 'upi', 250, 'hotel');
set local session_replication_role = replica; update public.orders set group_id = t.id('grp') where id in (t.id('g1'), t.id('g2')); set local session_replication_role = origin;
select t.txn('tg', 'g1', 'paid', 'qr_g', 350, jsonb_build_object('group_order_ids', jsonb_build_array(t.id('g1'), t.id('g2')), 'payment', '{"id":"pay_g","amount":35000}'::jsonb), 'upi_qr');
select t.cancel('g2');
select t.eq('one QR for two shops: only the part of this order', t.rows('g2') || ' | ' || t.rows('g1'), 'cancel:manual:25000:pay_g | none');
-- the advance of a cash order
select t.ord('adv', 'confirmed', 'pending', 'cash', 600), t.ord('forf', 'confirmed', 'pending', 'cash', 600);
set local session_replication_role = replica;
update public.orders set advance_state = 'paid', advance_amount = 100, advance_total = 600, cod_amount = 500 where id = t.id('adv'); update public.orders set advance_state = 'forfeited', advance_amount = 100, advance_total = 600, cod_amount = 500 where id = t.id('forf');
set local session_replication_role = origin;
select t.paid('tadv', 'adv', 10000), t.paid('tforf', 'forf', 10000); select t.cancel('adv'), t.cancel('forf');
select t.eq('the advance goes back', t.rows('adv'), 'cancel:due:10000:pay_tadv');
select t.eq('a forfeited advance stays', t.rows('forf'), 'none');

-- ---------- 2. money that comes after the cancel ----------
select t.ord('late', 'pending', 'pending', 'upi', 80), t.txn('tl', 'late', 'created', 'order_tl', 80, '{"id":"order_tl","amount":8000}'); select t.cancel('late');
select t.eq('not paid: Razorpay is asked later', t.rows('late'), 'cancel:check:8000:-');
select t.eq('not before 10 minutes', (select next_try_at = now() + interval '10 minutes' from public.order_refunds where id = t.rid('late')), true);
update public.payment_transactions set status = 'paid', raw_response = raw_response || '{"payment":{"id":"pay_tl","amount":8000}}' where id = t.id('tl');
select t.eq('the customer paid after the cancel: it goes back', t.rows('late') || ' ' || t.o('late'), 'cancel:due:8000:pay_tl cancelled/paid/-');
select t.ord('lost', 'pending', 'pending', 'upi', 70), t.txn('tlo', 'lost', 'created', 'order_tlo', 70, '{"id":"order_tlo","amount":7000}'); select t.cancel('lost'); select t.due('lost');
select t.ord('never', 'pending', 'pending', 'upi', 60), t.txn('tne', 'never', 'created', 'order_tne', 60, '{"id":"order_tne","amount":6000}'); select t.cancel('never'); select t.due('never');
select t.ord('live', 'confirmed', 'paid', 'upi', 60), t.paid('tli', 'live', 6000);
select t.eq('a running order has no refund', t.rows('live'), 'none');

-- ---------- 3. the server function ----------
set local role service_role; select set_config('request.jwt.claims', '{"role":"service_role"}', true), set_config('sndmart.internal_checkout', 'false', true);
select t.eq('there is work', public.order_refund_waiting(), true);
update public.app_settings set value = value || '{"on":false}' where key = 'order_auto_refund';
select t.eq('switched off: no work, nothing given out', public.order_refund_waiting()::text || (select count(*) from public.order_refund_claim(50)), 'false0');
update public.app_settings set value = value || '{"on":true}' where key = 'order_auto_refund';
create temp table w as select * from public.order_refund_claim(50); grant select on w to public;
select t.eq('given out', (select string_agg(order_number || ':' || task || ':' || amount_paise || ':' || coalesce(payment_id, razorpay_order_id), ' ' order by order_number, amount_paise, payment_id) from w),
  'R-a:send:22350:pay_ta R-adv:send:10000:pay_tadv R-b:send:9900:pay_tb R-late:send:8000:pay_tl R-lost:check:7000:order_tlo R-never:check:6000:order_tne R-two:send:15000:pay_tw1 R-two:send:15000:pay_tw2');
select t.eq('not given out twice', (select count(*)::int from public.order_refund_claim(50)), 0);
select t.eq('it is being sent', t.rows('a'), 'cancel:sending:22350:pay_ta');
-- Razorpay accepted it
select t.eq('accepted', public.order_refund_done(t.rid('a'), 'rfnd_a', false, 22350), 'sent');
select t.eq('the order shows it', t.o('a') || ' ' || t.rows('a'), 'cancelled/refunded/- cancel:sent:22350:pay_ta');
select t.eq('the customer is told', t.body('cust', 'Refund sent', 'a'), 'Rs 223.5 for order #R-a goes back to the UPI or bank account you paid from. It usually takes 5 to 7 working days.');
select t.eq('looked at again after a day', (select next_try_at = now() + interval '1 day' from public.order_refunds where id = t.rid('a')), true);
select t.due('a'); select t.eq('look', (select task || refund_id from public.order_refund_claim(5) where payment_id = 'pay_ta'), 'lookrfnd_a');
select t.eq('finished', public.order_refund_done(t.rid('a'), 'rfnd_a', true, 22350) || t.rows('a') || t.notes('cust', 'Refund sent'), 'refundedcancel:refunded:22350:pay_ta1');
select t.eq('never again', public.order_refund_done(t.rid('a'), 'rfnd_x', true, 22350) || public.order_refund_failed(t.rid('a'), 'x'), 'not_opennot_open');
-- the advance
select public.order_refund_done(t.rid('adv'), 'rfnd_adv', true, 10000); select t.eq('advance returned', t.o('adv'), 'cancelled/refunded/refunded');
-- both payments of an order paid twice
select public.order_refund_done((select id from w where payment_id = 'pay_tw1'), 'rfnd_tw1', true, 15000); select t.eq('one of two is back: still open', t.o('two'), 'cancelled/paid/-');
select public.order_refund_done((select id from w where payment_id = 'pay_tw2'), 'rfnd_tw2', true, 15000); select t.eq('both are back', t.o('two'), 'cancelled/refunded/-');
-- lost message about the payment
select t.eq('nothing paid', public.order_refund_checked(t.rid('never'), null) || t.rows('never'), 'not_paidcancel:check:6000:-');
select public.order_refund_checked(t.rid('never'), null), public.order_refund_checked(t.rid('never'), null);
select t.eq('after three looks it is closed', t.rows('never') || t.o('never'), 'cancel:none:6000:-cancelled/pending/-');
select t.eq('Razorpay has the money', public.order_refund_checked(t.rid('lost'), '{"id":"pay_tlo","amount":7000,"status":"captured"}'), 'paid');
select t.eq('so it goes back', t.rows('lost') || ' ' || t.o('lost'), 'cancel:due:7000:pay_tlo cancelled/paid/-');
select t.eq('an answer that comes late changes nothing', public.order_refund_checked(t.rid('lost'), null), 'done_before');
update public.payment_transactions set status = 'paid', raw_response = raw_response || '{"payment":{"id":"pay_tne","amount":6000}}' where id = t.id('tne');
select t.eq('paid very late: also back', t.rows('never'), 'cancel:due:6000:pay_tne');
-- it does not work
select t.eq('no money at Razorpay: again later', public.order_refund_failed(t.rid('b'), 'Your account does not have enough balance to carry out the refund operation.') || t.waits('b'), 'due00:05:00');
select t.eq('the City Admin knows at once', t.body('cadmin', 'Refund is waiting', 'b'),
  'Order #R-b, Rs 99: Your account does not have enough balance to carry out the refund operation. Please add money in Razorpay. It is tried again by itself.');
do $$ begin for i in 2..13 loop perform t.due('b'); perform public.order_refund_claim(50); perform public.order_refund_failed(t.rid('b'), 'Your account does not have enough balance'); end loop; end $$;
select t.eq('one message, not one for every try', t.notes('cadmin', 'Refund is waiting') || t.rows('b') || t.waits('b'), '1cancel:due:9900:pay_tb1 day');
select t.due('b'); select count(*) from public.order_refund_claim(50); select t.eq('after a week the admin must look', public.order_refund_failed(t.rid('b'), 'x') || t.notes('cadmin', 'Refund not possible') || t.o('b'), 'failed1rejected/paid/-');
-- Razorpay took it and gave it back later
select public.order_refund_done(t.rid('late'), 'rfnd_l', false, 8000); select t.eq('sent', t.o('late'), 'cancelled/refunded/-');
select t.eq('it came back: open again', public.order_refund_failed(t.rid('late'), 'The bank did not take it') || t.o('late') || t.rows('late'), 'duecancelled/paid/-cancel:due:8000:pay_tl');
-- the function stopped in the middle
select t.due('late'); select count(*) from public.order_refund_claim(50); select t.eq('being sent', (select count(*)::int from public.order_refund_claim(50)), 0);
update public.order_refunds set claimed_at = now() - interval '11 minutes' where id = t.rid('late');
select t.eq('given out again after 10 minutes', (select task || amount_paise from public.order_refund_claim(50) where payment_id = 'pay_tl'), 'send8000');
-- Razorpay is slow
select public.order_refund_done(t.rid('late'), 'rfnd_l2', false, 8000); update public.order_refunds set sent_at = now() - interval '11 days', alerted_at = null where id = t.rid('late');
select public.order_refund_done(t.rid('late'), 'rfnd_l2', false, 8000), public.order_refund_done(t.rid('late'), 'rfnd_l2', false, 8000); select t.eq('slow: one message', t.notes('cadmin', 'Refund takes long'), 1);

-- ---------- 4. admins ----------
reset role; set local role anon; select set_config('request.jwt.claims', '{"role":"anon"}', true);
select t.fails('a visitor reads nothing', 'select * from public.order_refunds', 'permission denied');
select t.fails('a visitor cannot start a refund', format('select public.admin_send_order_refund(%L)', t.rid('b')), 'permission denied');
select t.fails('a visitor cannot mark a refund', format('select public.admin_mark_order_refunded(%L)', t.id('b')), 'permission denied');
reset role; set local role authenticated; select t.as_user('cust');
select t.fails('a customer reads nothing', 'select * from public.order_refunds', 'permission denied');
select t.fails('a customer cannot see the list', format('select public.admin_order_refunds(%L)', t.id('b')), 'Admin access required');
select t.fails('a customer cannot start a refund', format('select public.admin_send_order_refund(%L)', t.rid('b')), 'Admin access required');
select t.fails('no direct call: put into the list', format('select public.order_refund_enqueue(%L)', t.id('live')), 'permission denied');
select t.fails('no direct call: item', format('select public.order_refund_item(%L, 100, null)', t.id('live')), 'permission denied');
select t.fails('no direct call: done', format('select public.order_refund_done(%L, %L, true, 1)', t.rid('b'), 'x'), 'permission denied');
select t.fails('no direct call: work', 'select * from public.order_refund_claim(1)', 'permission denied');
select t.as_user('k_user'); select t.fails('a shop cannot start a refund', format('select public.admin_send_order_refund(%L)', t.rid('b')), 'Admin access required');
select t.as_user('cadmin');
select t.eq('the City Admin sees it', (select (x->0->>'status') || (x->0->>'amount')::numeric::int || '/' || (x->0->>'attempts') from public.admin_order_refunds(t.id('b')) x), 'failed99/14');
select t.eq('a check is not shown', jsonb_array_length(public.admin_order_refunds(t.id('cod'))), 0);
select t.eq('try again', public.admin_send_order_refund(t.rid('b')) || t.rows('b'), 'duecancel:due:9900:pay_tb');
select t.eq('the decision for a payment at the door', public.admin_send_order_refund(t.rid('qr')) || t.rows('qr'), 'duecancel:due:12000:pay_qr1');
select t.fails('a finished refund is not sent again', format('select public.admin_send_order_refund(%L)', t.rid('a')), 'already on the way');
select t.fails('less than Rs 1: not by Razorpay', format('select public.admin_send_order_refund(%L)', t.rid('small')), 'cannot send this refund');
select t.fails('Razorpay paid it: not again by hand', format('select public.admin_mark_order_refunded(%L)', t.id('a')), 'already sent this refund');
select t.eq('paid by hand', (public.admin_mark_order_refunded(t.id('del'))).payment_status::text || t.rows('del'), 'refundedcancel:by_hand:40000:pay_tdel');
select t.eq('an old order by hand, as before', (public.admin_mark_order_refunded(t.id('old'))).payment_status::text, 'refunded');
reset role; select t.as_server(); select count(*) from public.order_refund_claim(50); set local role authenticated; select t.as_user('admin');
select t.fails('being sent: not by hand', format('select public.mark_order_refunded(%L)', t.id('b')), 'being sent by Razorpay right now');
reset role; select t.as_server(); select public.order_refund_failed(t.rid('b'), 'x', true); set local role authenticated; select t.as_user('admin');
select t.eq('the super admin by hand', (public.mark_order_refunded(t.id('b'))).status::text || t.rows('b'), 'refundedcancel:by_hand:9900:pay_tb');
select t.fails('the super admin: not cancelled', format('select public.mark_order_refunded(%L)', t.id('live')), 'not cancelled');

-- ---------- 5. an order that is opened again ----------
reset role; select t.as_server();
select t.ord('re', 'confirmed', 'paid', 'upi', 90), t.paid('tre', 're', 9000); select t.cancel('re');
update public.orders set status = 'confirmed' where id = t.id('re'); select t.eq('opened again: no refund', t.rows('re'), 'cancel:stopped:9000:pay_tre');
select t.cancel('re'); select t.eq('cancelled again: refund', t.rows('re'), 'cancel:due:9000:pay_tre');
select t.fails('after the refund it stays cancelled', format('update public.orders set status = %L, payment_status = %L where id = %L', 'pending', 'pending', t.id('a')), 'cannot be opened again');

-- ---------- 6. one item is missing ----------
select t.ord('it', 'confirmed', 'paid', 'upi', 260, 'hotel'), t.paid('tit', 'it', 26000), t.ord('ito', 'confirmed', 'paid', 'upi', 260, 'hotel', now() - interval '3 days'), t.paid('tito', 'ito', 26000);
set local session_replication_role = replica;
update public.orders set subtotal = 240, delivery_fee = 20, commission_amount = 36, vendor_amount = 204 where id in (t.id('it'), t.id('ito'));
insert into t.ids select k, gen_random_uuid() from unnest(array['i1','i2','j1','j2']) k;
insert into public.order_items(id, order_id, product_id, vendor_id, product_name, quantity, unit_price, total_price) values
  (t.id('i1'), t.id('it'), t.id('bir'), t.id('hotel'), 'Chicken Biryani', 1, 200, 200), (t.id('i2'), t.id('it'), t.id('naan'), t.id('hotel'), 'Naan', 1, 40, 40),
  (t.id('j1'), t.id('ito'), t.id('bir'), t.id('hotel'), 'Chicken Biryani', 1, 200, 200), (t.id('j2'), t.id('ito'), t.id('naan'), t.id('hotel'), 'Naan', 1, 40, 40);
set local session_replication_role = origin;
set local role authenticated; select t.as_user('h_user');
select t.eq('the shop has no naan', (public.vendor_reject_order_item(t.id('i2'), 'Finished', false))->>'refund', '40.00');
select t.eq('Rs 40 go back to the bank', t.rows('it') || t.wallet(), 'item:due:4000:pay_tit0');
select t.eq('the customer reads it', t.body('cust', 'Item not available', 'it'), 'Naan is not available at Biryani House. New total Rs 220, Rs 40 goes back to your UPI or bank account.');
select t.eq('commission as before', (select commission_amount || '/' || vendor_amount || '/' || total_amount from public.orders where id = t.id('it')), '30.00/170.00/220.00');
select t.eq('an old order: as before', (public.vendor_reject_order_item(t.id('j2'), 'Finished', false))->>'refund' || t.rows('ito') || t.wallet(), '40.00none1');
reset role; select t.as_server(); select t.cancel('it');
select t.eq('then cancelled: only the rest', t.rows('it'), 'cancel:due:22000:pay_tit item:due:4000:pay_tit');
select t.due('it'); select count(*) from public.order_refund_claim(50);
select public.order_refund_done(t.rid('it'), 'rfnd_it', true, 22000); select t.eq('the item is still open', t.o('it'), 'cancelled/paid/-');
select public.order_refund_done(t.rid('it', 'item'), 'rfnd_it2', true, 4000); select t.eq('all is back: Rs 260', t.o('it') || (select sum(amount_paise) from public.order_refunds where order_id = t.id('it')), 'cancelled/refunded/-26000');
select t.eq('never more than was paid', public.order_refund_item(t.id('live'), 6001, 'x'), false);
-- the advance is more than the new total
select t.ord('av2', 'confirmed', 'pending', 'cash', 600);
set local session_replication_role = replica; update public.orders set advance_state = 'paid', advance_amount = 100, advance_total = 600, cod_amount = 500 where id = t.id('av2'); set local session_replication_role = origin;
select t.paid('tav2', 'av2', 10000); update public.orders set total_amount = 70 where id = t.id('av2');
select t.eq('Rs 30 of the advance go back', t.rows('av2') || (select advance_amount::int || '/' || cod_amount::int from public.orders where id = t.id('av2')), 'item:due:3000:pay_tav270/0');
select t.cancel('av2'); select t.eq('and the rest after a cancel', t.rows('av2'), 'cancel:due:7000:pay_tav2 item:due:3000:pay_tav2');

-- ---------- 7. agent sign-ups ----------
insert into public.api_guard_private(pepper) select 'x' where not exists (select 1 from public.api_guard_private);
do $$ declare ok int := 0; begin for i in 1..25 loop if (public.api_guard_check('agent_signup', '1.2.3.4', null)->>'allowed')::boolean then ok := ok + 1; end if; end loop; perform t.eq('20 sign-ups in an hour from one connection', ok, 20); end $$;
select t.eq('another connection still can', public.api_guard_check('agent_signup', '1.2.3.5', null)->>'allowed', 'true');

select 'ALL OK';
rollback;
