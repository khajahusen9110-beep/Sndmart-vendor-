-- Tests for 20261231150000_city_delivery_switch_admin_website.sql: Sndmart delivery on / off for a city, and the City Admin makes a website.
-- Run on a local copy that has the migration applied, NEVER on production:
--   psql "$LOCAL_DB_URL" -v ON_ERROR_STOP=1 -f supabase/tests/city_delivery_switch_test.sql
-- Everything runs inside one transaction and is rolled back at the end.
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
insert into t.ids select k, gen_random_uuid() from unnest(array['city','city2','admin','admin2','a_user','a','b_user','b','c_user','c','p_user','p','cust','addr','rider_user','rider','slot','s_user','s','new_user','new']) k;
insert into public.cities(id, name) values (t.id('city'), 'Test City'), (t.id('city2'), 'Other City');
insert into public.profiles(id, full_name, phone, role, is_active, city_id) select t.id(k), k, '+9190000001' || lpad(n::text, 2, '0'), 'customer', true, t.id('city')
  from unnest(array['admin','admin2','a_user','b_user','c_user','p_user','cust','rider_user','s_user','new_user']) with ordinality x(k, n);
insert into public.city_admins(user_id, city_id) values (t.id('admin'), t.id('city')), (t.id('admin2'), t.id('city2'));
-- a: Sndmart riders; b: delivers itself; c: allowed, still on riders; p: application waiting
insert into public.vendors(id, user_id, name, owner_name, phone, vendor_type, latitude, longitude, city_id, is_open, is_active, approval_status, delivery_mode, own_delivery_allowed) values
  (t.id('a'), t.id('a_user'), 'Asha Tiffins', 'Asha', '+919000000201', 'hotel', 15.0, 75.0, t.id('city'), true, true, 'approved', 'sndmart', false),
  (t.id('b'), t.id('b_user'), 'Bhavani Hotel', 'Bhavani', '+919000000202', 'hotel', 15.0, 75.0, t.id('city'), true, true, 'approved', 'own', true),
  (t.id('c'), t.id('c_user'), 'Chandra Mess', 'Chandra', '+919000000203', 'hotel', 15.0, 75.0, t.id('city'), true, true, 'approved', 'sndmart', true),
  (t.id('p'), t.id('p_user'), 'Pending Cafe', 'Pavan', '+919000000204', 'hotel', 15.0, 75.0, t.id('city'), true, true, 'pending', 'sndmart', false);
insert into public.customer_addresses(id, user_id, label, recipient_name, phone, address_line, lat, lng, city_id)
values (t.id('addr'), t.id('cust'), 'Home', 'Meena', '+919000000013', '12 Gandhi Road', 15.01, 75.0, t.id('city'));
insert into public.delivery_partners(id, user_id, city_id, approval_status, is_active, is_online, is_available, latitude, longitude, last_location_at)
values (t.id('rider'), t.id('rider_user'), t.id('city'), 'approved', true, true, true, 15.0, 75.0, now());
insert into public.partner_shift_slots(id, city_id, name, start_time, end_time, days, waiting_amount, late_cancel_penalty, max_partners, is_active)
values (t.id('slot'), t.id('city'), 'Morning', '09:00', '12:00', '{1,2,3,4,5,6,7}', 200, 50, 5, true);
insert into public.partner_shift_bookings(slot_id, delivery_partner_id, city_id, shift_date, starts_at, ends_at, slot_name, waiting_amount, penalty_amount)
values (t.id('slot'), t.id('rider'), t.id('city'), current_date + 1, now() + interval '1 day', now() + interval '27 hours', 'Morning', 200, 50);
create function t.order(p_key text, p_vendor uuid, p_pay text, p_status text default 'confirmed') returns void language plpgsql as $$
declare o uuid := gen_random_uuid(); begin
  insert into public.orders(id, customer_id, vendor_id, address_id, city_id, status, payment_method, subtotal, delivery_fee, handling_fee, total_amount, commission_amount, vendor_amount, channel)
  values (o, t.id('cust'), p_vendor, t.id('addr'), t.id('city'), p_status::public.order_status, p_pay::public.payment_method, 200, 30, 20, 250, 30, 170, 'app');
  insert into t.ids values (p_key, o);
end $$;

-- ---------- on (as today) ----------
select t.eq('starts on', public.city_delivery_on(t.id('city')), true);
select t.eq('unknown city counts as on', public.city_delivery_on(null), true);
select t.order('o_before', t.id('a'), 'cash');
select t.eq('order goes to a rider', (select delivery_by from public.orders where id = t.id('o_before')), 'sndmart');

-- ---------- who may ----------
set local role authenticated;
select t.as_user(t.id('a_user'));
select t.fails('a shop cannot switch', format($$select public.admin_set_city_delivery('%s', false)$$, t.id('city')), 'Not allowed');
select t.fails('a shop cannot read the numbers', format($$select public.admin_get_city_delivery('%s')$$, t.id('city')), 'Not allowed');
select t.fails('nobody reads the memory table', 'select * from public.city_delivery_off_vendors', 'permission denied');
select t.fails('helper is not public', format($$select public.city_delivery_on('%s')$$, t.id('city')), 'permission denied');
update public.cities set sndmart_delivery = false where id = t.id('city');  -- row level security: changes nothing
select t.as_user(t.id('admin2'));
select t.fails('admin of another city cannot switch', format($$select public.admin_set_city_delivery('%s', false)$$, t.id('city')), 'Not allowed');
reset role; select t.as_server();
select t.eq('still on', (select sndmart_delivery from public.cities where id = t.id('city')), true);
set local role anon;
select t.fails('not without login', format($$select public.admin_set_city_delivery('%s', false)$$, t.id('city')), 'permission denied');
reset role;

-- ---------- off ----------
set local role authenticated;
select t.as_user(t.id('admin'));
select t.fails('needs on or off', format($$select public.admin_set_city_delivery('%s', null)$$, t.id('city')), 'Choose on or off');
select t.eq('numbers before', public.admin_get_city_delivery(t.id('city')) - 'changed_at', '{"on": true, "shops": 3, "shops_own": 1, "riders": 1, "rider_orders": 1, "slots": 1}'::jsonb);
select t.eq('switched off', public.admin_set_city_delivery(t.id('city'), false) - 'changed_at', '{"on": false, "shops": 3, "shops_own": 3, "riders": 1, "rider_orders": 1, "slots": 0}'::jsonb);
select t.eq('second press changes nothing', (public.admin_set_city_delivery(t.id('city'), false)->>'on')::boolean, false);
reset role; select t.as_server();
select t.eq('every shop delivers itself, the waiting one too', (select count(*) from public.vendors where city_id = t.id('city') and delivery_mode = 'own' and own_delivery_allowed), 4::bigint);
select t.eq('the other city stays on', public.city_delivery_on(t.id('city2')), true);
select t.eq('told: the two shops that change', (select count(*) from public.notifications where user_type = 'vendor' and title = 'You now deliver your own orders' and user_id in (t.id('a_user'), t.id('c_user'), t.id('b_user'), t.id('p_user'))), 2::bigint);
select t.eq('told: the rider, once', (select count(*) from public.notifications where user_type = 'delivery_partner' and user_id = t.id('rider_user') and title = 'Sndmart delivery is off for now'), 1::bigint);
select t.eq('the slot is cancelled without a penalty', (select status || ':' || coalesce(penalty_charged, 0)::int from public.partner_shift_bookings where delivery_partner_id = t.id('rider')), 'admin_cancelled:0');

set local role authenticated;
select t.as_user(t.id('a_user'));
select t.eq('the app sees it', public.vendor_get_delivery_mode() - 'changed_at', '{"mode": "own", "allowed": true, "city_delivery": false, "open_own_deliveries": 0, "open_rider_deliveries": 1}'::jsonb);
select t.fails('a shop cannot go back to riders', $$select public.vendor_set_delivery_mode('sndmart')$$, 'Sndmart delivery is off in your city now');
select t.as_user(t.id('admin'));
select t.fails('not for one shop either', format($$select public.admin_set_vendor_own_delivery('%s', false)$$, t.id('a')), 'Sndmart delivery is off in this city');
select t.fails('nor with the other admin function', format($$select public.admin_set_vendor_delivery_mode('%s', 'sndmart')$$, t.id('a')), 'Sndmart delivery is off in this city');
select t.as_user(t.id('rider_user'));
select t.fails('no slots', format($$select public.partner_book_shift('%s', (now() at time zone 'Asia/Kolkata')::date + 2)$$, t.id('slot')), 'slots cannot be booked');
reset role; select t.as_server();

-- ---------- orders while it is off ----------
select t.order('o_cash', t.id('a'), 'cash'); select t.order('o_upi', t.id('a'), 'upi');
insert into public.payment_transactions(order_id, amount, status) values (t.id('o_upi'), 250, 'paid');
select t.eq('the shop delivers', (select delivery_by from public.orders where id = t.id('o_cash')), 'vendor');
select t.eq('the earlier order stays with the rider', (select delivery_by from public.orders where id = t.id('o_before')), 'sndmart');
select t.fails('own groceries of Sndmart cannot be ordered', $$select t.order('o_own', null, 'cash')$$, 'Sndmart is not delivering in your city now');
select t.eq('no Sndmart charge for website orders', public.website_order_delivery_charge((select v from public.vendors v where id = t.id('a')), 7.2), 0::numeric);
set local role authenticated;
select t.as_user(t.id('a_user'));
select t.eq('preparing', (public.vendor_update_order_status(t.id('o_cash'), 'preparing')).status::text, 'preparing');
select t.eq('the earlier order: preparing', (public.vendor_update_order_status(t.id('o_before'), 'preparing')).status::text, 'preparing');
select t.eq('out', (public.vendor_update_order_status(t.id('o_cash'), 'out_for_delivery')).status::text, 'out_for_delivery');
select t.eq('delivered with the OTP', (public.vendor_complete_own_delivery(t.id('o_cash'), t.otp(t.id('o_cash')))->>'ok')::boolean, true);
select t.eq('upi: preparing', (public.vendor_update_order_status(t.id('o_upi'), 'preparing')).status::text, 'preparing');
select t.eq('upi: out', (public.vendor_update_order_status(t.id('o_upi'), 'out_for_delivery')).status::text, 'out_for_delivery');
select t.eq('upi: delivered with the OTP', (public.vendor_complete_own_delivery(t.id('o_upi'), t.otp(t.id('o_upi')))->>'ok')::boolean, true);
select t.eq('the shop sees the customer''s number', public.vendor_order_contact(t.id('o_cash'))->>'phone', '+919000000013');
reset role; select t.as_server();
select t.eq('no rider for the new orders', (select count(*) from public.delivery_assignments where order_id in (t.id('o_cash'), t.id('o_upi'))), 0::bigint);
select t.eq('a rider for the earlier order', (select count(*) from public.delivery_assignments where order_id = t.id('o_before')), 1::bigint);
-- cash: 170 - 250 + 30 = -50 (commission 30 + handling 20); upi: 170 + 30 = 200
select t.eq('wallet: 200 - 50 = 150, the same as any shop that delivers itself', public.vendor_wallet_balance(t.id('a')), 150::numeric);
select t.eq('riders earned nothing', (select count(*) from public.delivery_partner_earnings where delivery_partner_id = t.id('rider')), 0::bigint);

-- ---------- new shops, and shops that move ----------
insert into public.vendors(id, user_id, name, owner_name, phone, vendor_type, latitude, longitude, city_id, is_open, is_active, approval_status)
values (t.id('new'), t.id('new_user'), 'New Dhaba', 'Naveen', '+919000000205', 'hotel', 15.0, 75.0, t.id('city'), true, true, 'approved');
select t.eq('a new shop delivers itself', (select delivery_mode || own_delivery_allowed::text from public.vendors where id = t.id('new')), 'owntrue');
update public.vendors set city_id = t.id('city2') where id = t.id('c');
select t.eq('moved to a city with riders: as before', (select delivery_mode || own_delivery_allowed::text from public.vendors where id = t.id('c')), 'sndmarttrue');
update public.vendors set city_id = t.id('city') where id = t.id('c');
select t.eq('moved back: delivers itself', (select delivery_mode from public.vendors where id = t.id('c')), 'own');
update public.vendors set name = 'Pending Cafe 2', approval_status = 'approved' where id = t.id('p');
select t.eq('approving a shop works', (select delivery_mode from public.vendors where id = t.id('p')), 'own');

-- ---------- on again ----------
set local role authenticated;
select t.as_user(t.id('admin'));
select t.eq('switched on', (public.admin_set_city_delivery(t.id('city'), true)->>'on')::boolean, true);
reset role; select t.as_server();
select t.eq('everyone has back what they had', (select string_agg(split_part(name, ' ', 1) || '=' || delivery_mode || ':' || own_delivery_allowed, ',' order by name) from public.vendors where city_id = t.id('city')),
  'Asha=sndmart:false,Bhavani=own:true,Chandra=sndmart:true,New=sndmart:false,Pending=sndmart:false');
select t.eq('nothing is left behind', (select count(*) from public.city_delivery_off_vendors), 0::bigint);
select t.order('o_after', t.id('a'), 'cash');
select t.eq('orders go to riders again', (select delivery_by from public.orders where id = t.id('o_after')), 'sndmart');
select t.order('o_own', null, 'cash');
select t.eq('own groceries work again', (select delivery_by from public.orders where id = t.id('o_own')), 'sndmart');
set local role authenticated;
select t.as_user(t.id('rider_user'));
select t.eq('slots work again', (public.partner_book_shift(t.id('slot'), (now() at time zone 'Asia/Kolkata')::date + 2)).status, 'booked');

-- ---------- the City Admin makes a website ----------
select t.as_user(t.id('a_user'));
select t.fails('a shop cannot see the list', format($$select public.admin_shops_without_website('%s')$$, t.id('city')), 'Not allowed');
select t.fails('a shop cannot make one here', format($$select public.admin_make_website('%s', 'asha-tiffins')$$, t.id('a')), 'Not allowed');
select t.as_user(t.id('admin2'));
select t.fails('admin of another city cannot', format($$select public.admin_make_website('%s', 'asha-tiffins')$$, t.id('a')), 'Not allowed');
select t.fails('nor check names for it', format($$select public.admin_check_website_name('%s', 'asha-tiffins')$$, t.id('a')), 'Not allowed');
select t.as_user(t.id('admin'));
select t.eq('five shops have none', jsonb_array_length(public.admin_shops_without_website(t.id('city'))), 5);
select t.eq('a name is suggested', (select x->>'slug' from jsonb_array_elements(public.admin_shops_without_website(t.id('city'))) x where x->>'name' = 'Asha Tiffins'), 'asha-tiffins');
select t.eq('name is free', (public.admin_check_website_name(t.id('a'), ' Asha-Tiffins ')->>'available')::boolean, true);
select t.eq('other companies'' names are not', (public.admin_check_website_name(t.id('a'), 'swiggy-asha')->>'available')::boolean, false);
select t.fails('bad name', format($$select public.admin_make_website('%s', 'a b')$$, t.id('a')), '3 to 30 characters');
select t.fails('fee too high', format($$select public.admin_make_website('%s', 'asha-tiffins', 500)$$, t.id('a')), 'Rs 0 to Rs 200');
select t.fails('free above 0', format($$select public.admin_make_website('%s', 'asha-tiffins', 30, 0)$$, t.id('a')), 'Free above');
select t.eq('made and live', (select (r->>'status') || ' ' || (r->>'url') from public.admin_make_website(t.id('a'), 'Asha-Tiffins') r), 'live https://asha-tiffins.' || (select public.website_base_domain()));
select t.fails('only one per shop', format($$select public.admin_make_website('%s', 'asha-two')$$, t.id('a')), 'already has a website');
select t.fails('name is taken now', format($$select public.admin_make_website('%s', 'asha-tiffins')$$, t.id('b')), 'already taken');
select t.eq('prepared, not live', public.admin_make_website(t.id('b'), 'bhavani-hotel', 0, null, false)->>'status', 'draft');
select t.eq('three left', jsonb_array_length(public.admin_shops_without_website(t.id('city'))), 3);
reset role; select t.as_server();
select t.eq('Free plan, 5%, fee 30, free above 300', (select plan || ' ' || website_commission_percent::int || ' ' || customer_delivery_fee_mode || ' ' || customer_delivery_fee::int || ' ' || free_delivery_above::int from public.vendor_storefronts where vendor_id = t.id('a')), 'commission_5 5 free_above 30 300');
select t.eq('no money moved', public.vendor_wallet_balance(t.id('a')), 150::numeric);
select t.eq('the owner is told', (select count(*) from public.notifications where user_id = t.id('a_user') and title = 'Your website is ready'), 1::bigint);
set local role authenticated;
select t.as_user(t.id('a_user'));
select t.eq('the owner sees it in the app', public.vendor_get_my_website()->'storefront'->>'slug', 'asha-tiffins');
select t.eq('and can change it', public.vendor_save_website('{"tagline": "Home food", "customer_delivery_fee": 20}'::jsonb)->'storefront'->>'tagline', 'Home food');
reset role; select t.as_server();
insert into public.vendors(id, user_id, name, vendor_type, city_id, latitude, longitude, is_active, approval_status) values (t.id('s'), t.id('s_user'), 'Waiting Shop', 'hotel', t.id('city'), 15, 75, true, 'pending');
set local role authenticated;
select t.as_user(t.id('admin'));
select t.fails('not before approval', format($$select public.admin_make_website('%s', 'waiting-shop')$$, t.id('s')), 'Approve the shop first');

select 'ALL CITY DELIVERY AND ADMIN WEBSITE TESTS PASSED' as result;
rollback;
