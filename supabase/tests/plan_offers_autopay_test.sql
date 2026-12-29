-- Tests for 20261231180000_plan_offers_autopay.sql (offers on the website plans, auto pay).
-- Run on a database that has all website migrations applied (a branch or a local copy), NEVER on production:
--   psql "$BRANCH_DB_URL" -v ON_ERROR_STOP=1 -f supabase/tests/plan_offers_autopay_test.sql
-- Everything runs inside one transaction and is rolled back at the end.
\set ON_ERROR_STOP 1
\pset tuples_only on
begin;
do $$ declare c record; begin
  for c in select conrelid::regclass as t, conname from pg_constraint where contype = 'f' and confrelid = 'auth.users'::regclass and connamespace = 'public'::regnamespace loop
    execute format('alter table %s drop constraint %I', c.t, c.conname);
  end loop;
end $$;
alter table public.notifications alter column created_at set default clock_timestamp();   -- one transaction: the newest message must be the newest
alter table public.website_plan_offers alter column created_at set default clock_timestamp();
alter table public.website_autopays alter column created_at set default clock_timestamp();
create schema if not exists t;
grant usage on schema t to anon, authenticated, service_role;
create table t.ids(k text primary key, id uuid);
grant select, insert on t.ids to anon, authenticated, service_role;
create or replace function t.id(p text) returns uuid language sql stable as $$ select id from t.ids where k = p $$;
create or replace function t.eq(label text, got anyelement, want anyelement) returns text language plpgsql as $$
begin if got is distinct from want then raise exception 'FAIL %: got %, want %', label, got, want; end if; raise notice 'ok  %', label; return 'ok'; end $$;
create or replace function t.eq(label text, got numeric, want integer) returns text language sql as $$ select t.eq(label, got, want::numeric) $$;
create or replace function t.fails(label text, q text, want text) returns text language plpgsql as $$
declare hit text;
begin
  begin execute q; exception when others then hit := sqlerrm; end;
  if hit is null then raise exception 'FAIL %: no error', label; end if;
  if position(lower(want) in lower(hit)) = 0 then raise exception 'FAIL %: wrong error: %', label, hit; end if;
  raise notice 'ok  %', label; return 'ok';
end $$;
create or replace function t.as_user(k text) returns void language plpgsql as $$ begin
  perform set_config('sndmart.storefront_admin', 'false', true), set_config('request.jwt.claims', json_build_object('sub', t.id(k), 'role', 'authenticated')::text, true); end $$;
create or replace function t.as_server() returns void language plpgsql as $$ begin perform set_config('request.jwt.claims', '{}', true), set_config('sndmart.storefront_admin', 'true', true); end $$;
create or replace function t.site(k text) returns public.vendor_storefronts language sql stable security definer as $$ select * from public.vendor_storefronts where vendor_id = t.id(k) $$;
create or replace function t.q(k text, tier text, m int) returns text language sql stable security definer as $$ select concat_ws('/', q.regular_paise, q.paise, q.renew_paise, coalesce(q.offer_months, 0)) from public.website_plan_quote(t.site(k), tier, m) q $$;
-- a clean plan: nothing paid, nothing running
create or replace function t.clean(k text) returns void language plpgsql security definer as $$ begin
  perform t.as_server();
  delete from public.website_payments where vendor_id = t.id(k); delete from public.website_autopays where vendor_id = t.id(k);
  update public.vendor_storefronts set plan = 'commission_5', plan_tier = 'growth', plan_expires_at = null, free_access = false, plan_reminder = null, status = 'live' where vendor_id = t.id(k);
end $$;
create or replace function t.plan(k text, tier text, ends interval) returns void language sql security definer as $$
  select set_config('sndmart.storefront_admin', 'true', true); update public.vendor_storefronts set plan = 'subscription_999', plan_tier = tier, plan_expires_at = now() + ends where vendor_id = t.id(k) $$;
create or replace function t.days(k text) returns numeric language sql stable security definer as $$ select round(extract(epoch from plan_expires_at - now()) / 86400, 2) from public.vendor_storefronts where vendor_id = t.id(k) $$;
-- days the last payment starts after today: what the days of the old plan became
create or replace function t.kept(k text) returns numeric language sql stable security definer as $$ select round(extract(epoch from max(period_start) - now()) / 86400, 1) from public.website_payments where vendor_id = t.id(k) and tier = (t.site(k)).plan_tier $$;
create or replace function t.note(k text) returns text language sql stable security definer as $$ select title from public.notifications where user_id = t.id(k) order by created_at desc, id desc limit 1 $$;
grant execute on all functions in schema t to anon, authenticated, service_role;

insert into t.ids select k, gen_random_uuid() from unnest(array['city','u1','s1','u2','s2','admin','cadmin','other']) k;
insert into public.cities(id, name) values (t.id('city'), 'Test City');
insert into public.profiles(id, full_name, phone, role, is_active, city_id) values
  (t.id('u1'), 'Hotel Owner', '+919000000031', 'vendor', true, t.id('city')), (t.id('u2'), 'Cafe Owner', '+919000000032', 'vendor', true, t.id('city')),
  (t.id('admin'), 'Admin', '+919000000035', 'super_admin', true, null), (t.id('cadmin'), 'City Admin', '+919000000036', 'city_admin', true, t.id('city')), (t.id('other'), 'Asha', '+919000000037', 'customer', true, t.id('city'));
insert into public.city_admins(user_id, city_id) values (t.id('cadmin'), t.id('city'));
insert into public.vendors(id, user_id, name, vendor_type, latitude, longitude, city_id, is_open, is_active, approval_status, commission_percent, delivery_mode, own_delivery_allowed) values
  (t.id('s1'), t.id('u1'), 'Offer Hotel', 'hotel', 15.0, 75.0, t.id('city'), true, true, 'approved', 15, 'own', true),
  (t.id('s2'), t.id('u2'), 'Offer Cafe', 'hotel', 15.0, 75.0, t.id('city'), true, true, 'approved', 15, 'own', true);
select t.as_server();
insert into public.vendor_storefronts(vendor_id, slug, status) values (t.id('s1'), 'offer-hotel-t', 'live'), (t.id('s2'), 'offer-cafe-t', 'live');
update public.website_plan_offers set stopped_at = now() where stopped_at is null;
update public.website_plan_tiers set monthly_price = null, on_sale = true, strike_price = null where tier = 'growth';
update public.website_plan_tiers set monthly_price = 999, on_sale = true, strike_price = null where tier = 'pro';
delete from public.website_channel_settings where city_id = t.id('city');
update public.app_settings set value = 'false' where key = 'website_autopay';

-- ---------------------------------------------------------------- the price without an offer
select t.eq('growth 1 month', t.q('s1', 'growth', 1), '49900/49900/49900/0');
select t.eq('pro 12 months', t.q('s1', 'pro', 12), '1198800/1198800/1198800/0');
select t.eq('enterprise has no price', t.q('s1', 'enterprise', 1), '0');

-- ---------------------------------------------------------------- the admin makes offers
select t.as_user('u1');
select t.fails('a shop cannot make offers', $$select public.admin_save_plan_offer('{"tier":"growth","price":1}')$$, 'Not allowed');
select t.fails('a shop cannot turn auto pay on', $$select public.admin_set_website_autopay(true)$$, 'Not allowed');
select t.as_user('cadmin');
select t.fails('a city admin cannot make offers', $$select public.admin_save_plan_offer('{"tier":"growth","price":1}')$$, 'Not allowed');
select t.as_user('admin');
select t.fails('free has no offer', $$select public.admin_save_plan_offer('{"tier":"free","price":10}')$$, 'Choose the Growth');
select t.fails('not cheaper', $$select public.admin_save_plan_offer('{"tier":"growth","price":499}')$$, 'must be lower');
select t.fails('no price', $$select public.admin_save_plan_offer('{"tier":"growth"}')$$, 'Enter the offer price');
select t.fails('zero', $$select public.admin_save_plan_offer('{"tier":"growth","price":0}')$$, 'Enter the offer price');
select t.fails('words', $$select public.admin_save_plan_offer('{"tier":"growth","price":"abc"}')$$, 'Enter correct numbers');
select t.fails('bad date', $$select public.admin_save_plan_offer('{"tier":"growth","price":299,"ends_at":"tomorrowish"}')$$, 'Enter correct numbers');
select t.fails('end before start', $$select public.admin_save_plan_offer('{"tier":"growth","price":299,"starts_at":"2099-01-02T00:00:00Z","ends_at":"2099-01-01T00:00:00Z"}')$$, 'end must be after');
select t.fails('end is over', $$select public.admin_save_plan_offer('{"tier":"growth","price":299,"starts_at":"2020-01-02T00:00:00Z","ends_at":"2020-02-01T00:00:00Z"}')$$, 'already over');
select t.fails('13 months', $$select public.admin_save_plan_offer('{"tier":"growth","price":299,"offer_months":13}')$$, '1 to 12');
select t.fails('enterprise without a price', $$select public.admin_save_plan_offer('{"tier":"enterprise","price":299}')$$, 'normal price');
select t.eq('offer made', (public.admin_save_plan_offer(jsonb_build_object('tier', 'growth', 'label', ' New year offer ', 'price', 299, 'ends_at', now() + interval '10 days', 'offer_months', 2))->'offers'->0->>'state'), 'live');
insert into t.ids select 'o1', id from public.website_plan_offers order by created_at desc limit 1;
select t.eq('label is clean', (select label from public.website_plan_offers where id = t.id('o1')), 'New year offer');
select t.fails('two at the same time', $$select public.admin_save_plan_offer('{"tier":"growth","price":199}')$$, 'New year offer');
select t.eq('one later is fine', (public.admin_save_plan_offer(jsonb_build_object('tier', 'growth', 'price', 199, 'starts_at', now() + interval '11 days'))->'offers'->0->>'state'), 'scheduled');
insert into t.ids select 'o2', id from public.website_plan_offers where price = 199;
select t.fails('moving it over the first', format($$select public.admin_save_plan_offer(jsonb_build_object('id', '%s', 'price', 199, 'starts_at', now() + interval '3 days'))$$, t.id('o2')), 'New year offer');

-- ---------------------------------------------------------------- the price with an offer: 2 months at Rs 299, the rest regular
select t.as_server();
select t.eq('1 month', t.q('s1', 'growth', 1), '49900/29900/49900/1');
select t.eq('3 months: 2 cheap', t.q('s1', 'growth', 3), '149700/109700/149700/2');
select t.eq('12 months: 2 cheap', t.q('s1', 'growth', 12), '598800/558800/598800/2');
select t.eq('pro has none', t.q('s1', 'pro', 1), '99900/99900/99900/0');
select t.as_user('u1');
select t.eq('the app sees it', (select concat_ws('|', (x->>'price')::float, (x->>'strike_price')::float, (x->'offer'->>'price')::float, x->'offer'->>'label', x->'offer'->>'months_left', x->'offer'->>'off_percent', (x->'quotes'->0->>'amount')::float, (x->'quotes'->1->>'amount')::float, (x->'quotes'->1->>'regular')::float, (x->'quotes'->1->>'renew')::float)
   from jsonb_array_elements(public.vendor_get_website_plan()->'tiers') x where x->>'tier' = 'growth'), '499|499|299|New year offer|2|40|299|1097|1497|1497');
select t.as_user('admin');
select t.fails('strike lower than the price', $$select public.admin_save_plan_tier('{"tier":"growth","strike_price":499}')$$, 'strike price must be higher');
select t.eq('strike saved', (select (x->>'strike_price')::numeric from jsonb_array_elements(public.admin_save_plan_tier('{"tier":"growth","strike_price":799}')->'tiers') x where x->>'tier' = 'growth'), 799.00);
select t.eq('strike kept by an old admin page', (select (x->>'strike_price')::numeric from jsonb_array_elements(public.admin_save_plan_tier('{"tier":"growth","name":"Growth"}')->'tiers') x where x->>'tier' = 'growth'), 799.00);
select public.admin_save_plan_tier('{"tier":"pro","strike_price":1499}') is null;
select t.as_user('u1');
select t.eq('strike in the app', (select string_agg(concat_ws('|', x->>'tier', x->>'strike_price', x->'offer'->>'off_percent'), ' ' order by x->>'tier') from jsonb_array_elements(public.vendor_get_website_plan()->'tiers') x where x->>'tier' in ('growth', 'pro')), 'growth|799.00|62 pro|1499.00');

-- ---------------------------------------------------------------- paying with an offer
select t.as_server();
select t.fails('the price changed in between', format($$select public.website_payment_prepare('%s', 'plan', 1, 'growth', 49900)$$, t.id('u1')), 'PRICE_CHANGED');
create temp table p1 as select public.website_payment_prepare(t.id('u1'), 'plan', 1, 'growth', 29900) j;
select t.eq('order for Rs 299', (select (j->>'amount_paise')::int from p1), 29900);
update public.website_payments set created_at = now() - interval '5 hours' where id = (select (j->>'id')::uuid from p1);
select t.eq('an old app sends no price, and never a second cheap order', public.website_payment_prepare(t.id('u1'), 'plan', 1, 'growth')->>'id', (select j->>'id' from p1));
select t.eq('order set', public.website_payment_set_order((select (j->>'id')::uuid from p1), 'order_a1'), 'order_a1');
select t.eq('wrong amount', public.website_payment_mark_paid('order_a1', 'pay_a1', 49900), 'amount_mismatch');
select t.eq('paid', public.website_payment_mark_paid('order_a1', 'pay_a1', 29900), 'paid');
select t.eq('paid once', public.website_payment_mark_paid('order_a1', 'pay_a1', 29900), 'already_paid');
select t.eq('one month', (t.site('s1')).plan_expires_at, now() + interval '1 month');
select t.eq('1 cheap month is left', t.q('s1', 'growth', 3), '149700/129700/149700/1');
select t.eq('another shop still has 2', t.q('s2', 'growth', 3), '149700/109700/149700/2');
insert into public.vendor_wallet_transactions(vendor_id, type, amount, description) values (t.id('s1'), 'credit', 5000, 'test');
select t.as_user('u1');
select t.fails('wallet: the price changed', $$select public.vendor_pay_website_from_wallet('plan', 3, 'growth', 109700)$$, 'price has just changed');
select t.eq('wallet: 3 months, 1 cheap', (select sum((x->>'amount')::numeric) from jsonb_array_elements(public.vendor_pay_website_from_wallet('plan', 3, 'growth', 129700)->'payments') x), 299 + 1297);
select t.as_server();
select t.eq('wallet lost exactly that', (select amount from public.vendor_wallet_transactions where vendor_id = t.id('s1') and type = 'website_fee'), 1297.00);
select t.eq('no cheap month is left', t.q('s1', 'growth', 1), '49900/49900/49900/0');
select t.as_user('admin');
select t.eq('the admin sees the use', (select concat_ws('|', x->>'shops', (x->>'sales')::numeric(10,2)) from jsonb_array_elements(public.admin_list_plan_tiers()->'offers') x where x->>'id' = t.id('o1')::text), '1|1596.00');
select t.fails('used: the price stays', format($$select public.admin_save_plan_offer(jsonb_build_object('id', '%s', 'price', 99, 'offer_months', 2, 'ends_at', now() + interval '9 days'))$$, t.id('o1')), 'already used');
select t.eq('used: a shorter time is fine', (select (x->>'ends_at')::timestamptz from jsonb_array_elements(public.admin_save_plan_offer(jsonb_build_object('id', t.id('o1'), 'label', 'New year offer', 'price', 299, 'offer_months', 2, 'ends_at', now() + interval '9 days'))->'offers') x where x->>'id' = t.id('o1')::text), now() + interval '9 days');
select t.eq('stopped', (select x->>'state' from jsonb_array_elements(public.admin_stop_plan_offer(t.id('o1'))->'offers') x where x->>'id' = t.id('o1')::text), 'stopped');
select t.fails('stopped once', format($$select public.admin_stop_plan_offer('%s')$$, t.id('o1')), 'already over');
select t.fails('a stopped one cannot change', format($$select public.admin_save_plan_offer(jsonb_build_object('id', '%s', 'price', 299))$$, t.id('o1')), 'is over');
select t.as_server();
select t.eq('stopped: regular price', t.q('s2', 'growth', 1), '49900/49900/49900/0');
update public.website_plan_offers set starts_at = now() - interval '5 days', ends_at = now() - interval '1 second' where id = t.id('o2');
select t.eq('ended: regular price', t.q('s2', 'growth', 1), '49900/49900/49900/0');
update public.website_plan_offers set ends_at = now() + interval '1 second' where id = t.id('o2');
select t.eq('the last second counts', t.q('s2', 'growth', 1), '49900/19900/19900/1');
select t.eq('no month limit: every month and every auto pay', t.q('s2', 'growth', 12), '598800/238800/238800/12');
update public.website_plan_offers set new_only = true where id = t.id('o2');
select t.eq('only new shops: s2 is new', t.q('s2', 'growth', 1), '49900/19900/19900/1');
select t.eq('only new shops: s1 paid before', t.q('s1', 'growth', 1), '49900/49900/49900/0');
insert into public.website_channel_settings(city_id, subscription_price, subscription_plan_enabled) values (t.id('city'), 150, true) on conflict (city_id) do update set subscription_price = 150;
select t.eq('a city that is cheaper keeps its price', t.q('s2', 'growth', 1), '15000/15000/15000/0');
delete from public.website_channel_settings where city_id = t.id('city');
update public.website_plan_offers set new_only = false, stopped_at = now() where id = t.id('o2');

-- ---------------------------------------------------------------- another plan: cheap days never become expensive ones
select t.clean('s1');
insert into public.website_plan_offers(tier, label, price, offer_months) values ('pro', 'Pro week', 99, 1);
insert into public.website_payments(storefront_id, vendor_id, kind, months, amount_paise, method, status, paid_at, tier) values ((t.site('s1')).id, t.id('s1'), 'plan', 12, 598800, 'razorpay', 'paid', now(), 'growth') returning public.website_payment_apply(id) is null;
create temp table d0 as select t.days('s1') d;
select t.eq('order for pro at Rs 99', (public.website_payment_prepare(t.id('u1'), 'plan', 1, 'pro')->>'amount_paise')::int, 9900);
select public.website_payment_set_order((select id from public.website_payments where vendor_id = t.id('s1') and status = 'created'), 'order_b1') is null;
select t.eq('paid pro', public.website_payment_mark_paid('order_b1', 'pay_b1', 9900), 'paid');
select t.eq('12 Growth months become 12 x 499/999 of Pro, not 60', t.kept('s1'), round((select d from d0) * 499 / 999, 1));
select t.clean('s1');
insert into public.website_payments(storefront_id, vendor_id, kind, months, amount_paise, method, status, paid_at, tier) values ((t.site('s1')).id, t.id('s1'), 'plan', 12, 118800, 'razorpay', 'paid', now(), 'growth') returning public.website_payment_apply(id) is null;
insert into public.website_payments(storefront_id, vendor_id, kind, months, amount_paise, method, status, paid_at, tier) values ((t.site('s1')).id, t.id('s1'), 'plan', 1, 99900, 'razorpay', 'paid', now(), 'pro') returning public.website_payment_apply(id) is null;
select t.eq('12 months bought for Rs 99 each are worth Rs 1188 of Pro', t.kept('s1'), round((select d from d0) * 99 / 999, 1));
update public.website_plan_offers set stopped_at = now() where stopped_at is null;

-- ---------------------------------------------------------------- auto pay: off, on, three ways to start
select t.clean('s1'), t.clean('s2');
select t.fails('off at first', format($$select public.website_autopay_prepare('%s', 'growth', 1)$$, t.id('u1')), 'AUTOPAY_OFF');
select t.as_user('u1');
select t.eq('the app does not offer it', (public.vendor_get_website_plan()->>'autopay_available')::boolean, false);
select t.as_user('admin');
select t.eq('admin turns it on', (public.admin_set_website_autopay(true)->'autopay'->>'on')::boolean, true);
select t.as_user('u1');
select t.eq('the app offers it', (public.vendor_get_website_plan()->>'autopay_available')::boolean, true);
select t.as_server();
select t.fails('no website', format($$select public.website_autopay_prepare('%s', 'growth', 1)$$, t.id('other')), 'NO_WEBSITE');
select t.fails('2 months', format($$select public.website_autopay_prepare('%s', 'growth', 2)$$, t.id('u1')), 'INVALID_REQUEST');
select t.fails('free', format($$select public.website_autopay_prepare('%s', 'free', 1)$$, t.id('u1')), 'INVALID_REQUEST');
select t.fails('enterprise not on sale', format($$select public.website_autopay_prepare('%s', 'enterprise', 1)$$, t.id('u1')), 'PLAN_NOT_AVAILABLE');
update public.website_plan_tiers set monthly_price = 1499 where tier = 'pro';
select t.fails('more than UPI takes', format($$select public.website_autopay_prepare('%s', 'pro', 12)$$, t.id('u1')), 'AUTOPAY_LIMIT');
update public.website_plan_tiers set monthly_price = 999 where tier = 'pro';
select t.fails('auto pay: price changed', format($$select public.website_autopay_prepare('%s', 'growth', 1, true, 29900)$$, t.id('u1')), 'PRICE_CHANGED');
create temp table a1 as select public.website_autopay_prepare(t.id('u1'), 'growth', 1, true, 49900) j;
select t.eq('starts now', (select concat_ws('|', j->>'mode', j->>'amount_paise', j->>'months', j->>'total_count', j->>'name', coalesce(j->>'start_at', '-'), coalesce(j->>'razorpay_plan_id', '-')) from a1), 'start|49900|1|120|Growth|-|-');
select t.eq('plan id kept', public.website_autopay_set_plan((select (j->>'id')::uuid from a1), 'plan_1'), 'plan_1');
select t.eq('second tap: the first plan', public.website_autopay_set_plan((select (j->>'id')::uuid from a1), 'plan_2'), 'plan_1');
select t.eq('subscription kept', public.website_autopay_set_subscription((select (j->>'id')::uuid from a1), 'sub_1', 'https://rzp.io/i/1')->>'razorpay_subscription_id', 'sub_1');
select t.eq('second tap: the first subscription', public.website_autopay_set_subscription((select (j->>'id')::uuid from a1), 'sub_x')->>'razorpay_subscription_id', 'sub_1');
select t.eq('asked again: the same', public.website_autopay_prepare(t.id('u1'), 'growth', 1)->>'razorpay_subscription_id', 'sub_1');
select t.eq('another shop cannot see it', public.website_autopay_get(t.id('u2'), (select (j->>'id')::uuid from a1)), null::jsonb);
select t.eq('nothing is on before the bank said yes', (public.website_live_autopay((t.site('s1')).id)).id, null::uuid);
select t.eq('unknown subscription', public.website_autopay_charged('sub_none', 'pay_1', 49900), 'not_found');
select t.eq('wrong amount', public.website_autopay_charged('sub_1', 'pay_1', 100), 'amount_mismatch');
select t.eq('first payment', public.website_autopay_charged('sub_1', 'pay_1', 49900, extract(epoch from now() + interval '1 month')::bigint), 'paid');
select t.eq('told twice', public.website_autopay_charged('sub_1', 'pay_1', 49900), 'already_paid');
select t.eq('activated comes later', public.website_autopay_event('sub_1', 'activated'), 'ok');
select t.eq('plan on for one month', (t.site('s1')).plan_expires_at, now() + interval '1 month');
select t.eq('one payment', (select concat_ws('|', count(*), sum(amount_paise), min(method)) from public.website_payments where vendor_id = t.id('s1') and status = 'paid'), '1|49900|autopay');
select t.eq('told the shop', t.note('u1'), 'Rs 499 paid by auto pay');
select t.as_user('u1');
select t.eq('the app shows it', (select concat_ws('|', a->>'tier', a->>'tier_name', a->>'months', (a->>'amount')::numeric::int, a->>'status', a->>'next_on') from (select public.vendor_get_website_plan()->'autopay' a) x), concat_ws('|', 'growth', 'Growth', 1, 499, 'active', to_char((now() + interval '1 month') at time zone 'Asia/Kolkata', 'YYYY-MM-DD')));
select t.fails('wallet: nobody pays twice', $$select public.vendor_pay_website_from_wallet('plan', 1, 'growth')$$, 'Auto pay is on for this plan');
select t.as_server();
select t.fails('UPI: nobody pays twice', format($$select public.website_payment_prepare('%s', 'plan', 1, 'growth')$$, t.id('u1')), 'AUTOPAY_ON');
select t.fails('no second auto pay', format($$select public.website_autopay_prepare('%s', 'growth', 3)$$, t.id('u1')), 'AUTOPAY_ON');
select t.eq('AI credits still sell', (public.website_payment_prepare(t.id('u1'), 'ai_amount', 100, 'growth')->>'amount_paise')::int, 10000);

-- ---------------------------------------------------------------- the next month: no gap, no free days
select t.plan('s1', 'growth', interval '-10 hours');
select t.eq('10 hours late: still Growth', public.website_tier(t.site('s1')), 'growth');
select t.eq('days left is never below 0', (public.website_features(t.site('s1'))->>'days_left')::int, 0);
select t.eq('second payment', public.website_autopay_charged('sub_1', 'pay_2', 49900), 'paid');
select t.eq('the new month starts where the old one ended', (t.site('s1')).plan_expires_at, now() - interval '10 hours' + interval '1 month');
select t.plan('s1', 'growth', interval '-5 days');
select t.eq('5 days late: Free', public.website_tier(t.site('s1')), 'free');
select t.eq('paid after that', public.website_autopay_charged('sub_1', 'pay_3', 49900), 'paid');
select t.eq('a full month from today', (t.site('s1')).plan_expires_at, now() + interval '1 month');
select t.eq('three payments', (select concat_ws('|', paid_count, status) from public.website_autopays where razorpay_subscription_id = 'sub_1'), '3|active');

-- ---------------------------------------------------------------- the bank cannot pay
select t.eq('pending', public.website_autopay_event('sub_1', 'pending'), 'ok');
select t.eq('the shop hears it', t.note('u1'), 'Auto pay did not work today');
select count(*) as n0 from public.notifications where user_id = t.id('u1') \gset
select t.eq('pending again', public.website_autopay_event('sub_1', 'pending'), 'ok');
select t.eq('but only once', (select count(*) from public.notifications where user_id = t.id('u1')), :n0::bigint);
select t.eq('halted', public.website_autopay_event('sub_1', 'halted'), 'ok');
select t.eq('the shop hears that too', t.note('u1'), 'Auto pay stopped');
select t.eq('stop it at Razorpay', public.website_autopay_work()->'cancel', '["sub_1"]'::jsonb);
select public.website_autopay_tried('sub_1') is null;
select t.eq('not again at once', public.website_autopay_work()->'cancel', '[]'::jsonb);
select t.as_user('u1');
select t.eq('the app says it', public.vendor_get_website_plan()->'autopay_failed'->>'tier_name', 'Growth');
select t.as_server();
select t.eq('cancelled there', public.website_autopay_event('sub_1', 'cancelled'), 'ok');
select t.eq('reason stays', (select end_reason || '|' || status from public.website_autopays where razorpay_subscription_id = 'sub_1'), 'failed|cancelled');
select t.eq('news after the end', public.website_autopay_event('sub_1', 'activated'), 'ended');
select t.plan('s1', 'growth', interval '-1 hour');
select t.eq('no auto pay: no grace', public.website_tier(t.site('s1')), 'free');

-- ---------------------------------------------------------------- approve: the plan is paid already
select t.clean('s1'); select t.plan('s1', 'growth', interval '12 days');
create temp table a2 as select public.website_autopay_prepare(t.id('u1'), 'growth', 3) j;
select t.eq('nothing today, 3 months later', (select concat_ws('|', j->>'mode', j->>'amount_paise', j->>'total_count', (j->>'start_at')::bigint = extract(epoch from now() + interval '12 days')::bigint) from a2), 'approve|149700|40|t');
select public.website_autopay_set_subscription((select (j->>'id')::uuid from a2), 'sub_2') is null;
select t.eq('approved', public.website_autopay_event('sub_2', 'authenticated'), 'ok');
select t.eq('told', t.note('u1'), 'Auto pay is on');
select t.eq('no money yet', (select count(*) from public.website_payments where vendor_id = t.id('s1')), 0::bigint);
select t.eq('days did not change', t.days('s1'), 12.00);
update public.vendor_storefronts set plan_expires_at = now() + interval '2 days' where vendor_id = t.id('s1');
select public.website_plan_reminders() is null;
select t.eq('reminder says the bank pays', t.note('u1'), 'Auto pay takes your plan soon');
select t.eq('reminder once', (select count(*) from public.notifications where user_id = t.id('u1') and title = 'Auto pay takes your plan soon'), (select public.website_plan_reminders() * 0 + 1)::bigint);
select t.eq('stopped in the UPI app', public.website_autopay_event('sub_2', 'cancelled'), 'ok');
select t.eq('told that too', t.note('u1') || (select end_reason from public.website_autopays where razorpay_subscription_id = 'sub_2'), 'Auto pay is offbank_app');
select t.plan('s1', 'growth', interval '30 minutes');
select t.eq('the plan ends in minutes: pay now', public.website_autopay_prepare(t.id('u1'), 'growth', 1)->>'mode', 'start');

-- ---------------------------------------------------------------- the shop turns it off
select t.clean('s1'); select t.plan('s1', 'growth', interval '12 days');
select public.website_autopay_set_subscription((public.website_autopay_prepare(t.id('u1'), 'growth', 1)->>'id')::uuid, 'sub_3') is null;
select public.website_autopay_event('sub_3', 'authenticated') is null;
select t.eq('nothing to stop for another shop', public.website_autopay_stop(t.id('u2')), null::jsonb);
select t.eq('off', public.website_autopay_stop(t.id('u1'))->>'razorpay_subscription_id', 'sub_3');
select t.eq('off once', public.website_autopay_stop(t.id('u1')), null::jsonb);
select t.eq('off at once in the app', (public.website_live_autopay((t.site('s1')).id)).id, null::uuid);
select t.eq('the timer tells Razorpay if the function could not', public.website_autopay_work()->'cancel', '["sub_3"]'::jsonb);
select t.eq('the plan stays', t.days('s1'), 12.00);
select t.eq('the bank was faster', public.website_autopay_charged('sub_3', 'pay_31', 49900), 'paid');
select t.eq('the money is one more month', (t.site('s1')).plan_expires_at, now() + interval '12 days' + interval '1 month');
select t.eq('it stays off', (public.website_live_autopay((t.site('s1')).id)).id, null::uuid);
select t.eq('cancelled', public.website_autopay_event('sub_3', 'cancelled'), 'ok');
select t.eq('the reason is the shop', (select end_reason from public.website_autopays where razorpay_subscription_id = 'sub_3'), 'you');

-- ---------------------------------------------------------------- from Growth to Pro
select t.clean('s1'); select t.plan('s1', 'growth', interval '30 days');
select public.website_autopay_set_subscription((public.website_autopay_prepare(t.id('u1'), 'growth', 1)->>'id')::uuid, 'sub_g') is null;
select public.website_autopay_event('sub_g', 'authenticated') is null;
select t.eq('pro starts now', public.website_autopay_prepare(t.id('u1'), 'pro', 1)->>'mode', 'start');
select public.website_autopay_set_subscription((select id from public.website_autopays where tier = 'pro' and vendor_id = t.id('s1')), 'sub_p') is null;
select t.eq('growth stays until the bank said yes', (public.website_live_autopay((t.site('s1')).id)).tier, 'growth');
select t.eq('pro paid', public.website_autopay_charged('sub_p', 'pay_p', 99900), 'paid');
select t.eq('now pro', concat_ws('|', public.website_tier(t.site('s1')), (public.website_live_autopay((t.site('s1')).id)).tier), 'pro|pro');
select t.eq('30 Growth days are 14.98 Pro days', t.kept('s1'), round(30 * 499 / 999.0, 1));
select t.eq('growth is stopped at Razorpay', public.website_autopay_work()->'cancel', '["sub_g"]'::jsonb);
create temp table d1 as select t.days('s1') d;
select t.eq('growth money that came late', public.website_autopay_charged('sub_g', 'pay_late', 49900), 'paid');
select t.eq('still pro, 14.98 days more', concat_ws('|', public.website_tier(t.site('s1')), round(t.days('s1') - (select d from d1), 1)), 'pro|15.0');
select t.eq('pro auto pay goes on', (public.website_live_autopay((t.site('s1')).id)).tier, 'pro');
-- a normal payment for another plan ends the auto pay too
select t.eq('growth order while pro runs', (public.website_payment_prepare(t.id('u1'), 'plan', 1, 'growth')->>'amount_paise')::int, 49900);
select public.website_payment_set_order((select id from public.website_payments where vendor_id = t.id('s1') and status = 'created'), 'order_c1') is null;
select t.eq('paid growth', public.website_payment_mark_paid('order_c1', 'pay_c1', 49900), 'paid');
select t.eq('pro auto pay ended', (select end_reason || cancel_wanted from public.website_autopays where razorpay_subscription_id = 'sub_p'), 'plan_changedtrue');

-- ---------------------------------------------------------------- offers and auto pay
select t.clean('s1');
insert into public.website_plan_offers(tier, label, price, offer_months) values ('growth', 'First month', 199, 1);
create temp table a4 as select public.website_autopay_prepare(t.id('u1'), 'growth', 1, true, 19900) j;
select t.eq('first month offer: pay it first', (select concat_ws('|', j->>'mode', j->>'amount_paise', j->>'renew_paise', j->>'id') from a4), 'pay_first|19900|49900');
select t.eq('no auto pay was made', (select count(*) from public.website_autopays where vendor_id = t.id('s1')), 0::bigint);
select public.website_payment_set_order((public.website_payment_prepare(t.id('u1'), 'plan', 1, 'growth', 19900)->>'id')::uuid, 'order_d1') is null;
select t.eq('paid Rs 199', public.website_payment_mark_paid('order_d1', 'pay_d1', 19900), 'paid');
select t.eq('then auto pay at Rs 499 from the end', (select concat_ws('|', j->>'mode', j->>'amount_paise') from (select public.website_autopay_prepare(t.id('u1'), 'growth', 1, false) j) x), 'approve|49900');
select t.clean('s1'); select t.plan('s1', 'growth', interval '12 days');
select t.eq('a shop that is paid may take the offer', public.website_autopay_prepare(t.id('u1'), 'growth', 1, true)->>'mode', 'pay_first');
select t.eq('or only turn auto pay on', public.website_autopay_prepare(t.id('u1'), 'growth', 1, false)->>'mode', 'approve');
update public.website_plan_offers set stopped_at = now() where stopped_at is null;
insert into public.website_plan_offers(tier, label, price) values ('growth', 'For ever', 249);
select t.clean('s1');
create temp table a5 as select public.website_autopay_prepare(t.id('u1'), 'growth', 1) j;
select t.eq('no month limit: auto pay takes the offer price', (select concat_ws('|', j->>'mode', j->>'amount_paise') from a5), 'start|24900');
select public.website_autopay_set_subscription((select (j->>'id')::uuid from a5), 'sub_f') is null;
select public.website_autopay_charged('sub_f', 'pay_f1', 24900) is null;
update public.website_plan_offers set stopped_at = now() where stopped_at is null;
select t.plan('s1', 'growth', interval '-1 hour');
select t.eq('it stays after the offer ended', public.website_autopay_charged('sub_f', 'pay_f2', 24900), 'paid');
select t.eq('both belong to the offer', (select count(*) from public.website_payments p join public.website_plan_offers o on o.id = p.offer_id where p.vendor_id = t.id('s1') and o.label = 'For ever' and p.offer_months = 1), 2::bigint);

-- ---------------------------------------------------------------- no money from shops that must not pay
select t.eq('nothing to stop now', public.website_autopay_work()->'cancel', '[]'::jsonb);
savepoint s;
update public.vendor_storefronts set status = 'suspended' where vendor_id = t.id('s1');
select t.eq('stopped website', public.website_autopay_work()->'cancel', '["sub_f"]'::jsonb);
rollback to s;
update public.vendor_storefronts set free_access = true where vendor_id = t.id('s1');
select t.eq('gets it free', public.website_autopay_work()->'cancel', '["sub_f"]'::jsonb);
rollback to s;
update public.vendors set is_active = false where id = t.id('s1');
select t.eq('closed shop', public.website_autopay_work()->'cancel', '["sub_f"]'::jsonb);
rollback to s;
update public.vendor_storefronts set plan = 'commission_5', plan_expires_at = null where vendor_id = t.id('s1');
select t.eq('plan taken away by the admin', public.website_autopay_work()->'cancel', '["sub_f"]'::jsonb);
rollback to s;
delete from public.vendor_storefronts where vendor_id = t.id('s1');
select t.eq('deleted website', public.website_autopay_work()->'cancel', '["sub_f"]'::jsonb);
select t.eq('money for a deleted website is written down', public.website_autopay_charged('sub_f', 'pay_f3', 24900), 'no_website');
select t.eq('with a note', (select note from public.website_payments where razorpay_payment_id = 'pay_f3'), 'The website is deleted: give this money back');
rollback to s;
select t.as_user('admin');
select t.eq('refund', (public.admin_refund_website_payment((select id from public.website_payments where razorpay_payment_id = 'pay_f2'), 'Paid by mistake')->>'refunded')::numeric, 249);
select t.eq('refund ends auto pay', (select end_reason || cancel_wanted from public.website_autopays where razorpay_subscription_id = 'sub_f'), 'refundedtrue');
rollback to s;
select t.as_server();
update public.website_autopays set next_charge_at = now() - interval '4 hours', checked_at = null where razorpay_subscription_id = 'sub_f';
select t.eq('a payment nobody told us of is asked for', public.website_autopay_work()->'check', '["sub_f"]'::jsonb);
select t.eq('the timer calls the function', public.website_autopay_sweep(), true);
select t.eq('asked: not again for hours', public.website_autopay_event('sub_f', 'active'), 'ok');
select t.eq('nothing to do: no call', public.website_autopay_sweep(), false);
select t.as_user('admin');
select t.eq('admin numbers', (select concat_ws('|', x->>'live', (x->>'per_month')::numeric, x->>'waiting', x->>'on') from (select public.admin_list_plan_tiers()->'autopay' x) y), '1|249.00|0|true');

-- ---------------------------------------------------------------- who may do what
select t.eq('tables are closed', (select count(*) from information_schema.role_table_grants where table_schema = 'public' and table_name in ('website_plan_offers', 'website_autopays', 'website_razorpay_plans') and grantee in ('anon', 'authenticated')), 0::bigint);
select t.eq('rls is on', (select bool_and(relrowsecurity) from pg_class where oid in ('public.website_plan_offers'::regclass, 'public.website_autopays'::regclass, 'public.website_razorpay_plans'::regclass)), true);
select t.eq('only the server may touch auto pay', (select string_agg(p.proname, ',') from pg_proc p where p.pronamespace = 'public'::regnamespace and (p.proname like 'website\_autopay%' or p.proname in ('website_live_autopay', 'website_plan_quote', 'website_payment_prepare', 'website_payment_terms', 'website_offer_state'))
   and (has_function_privilege('anon', p.oid, 'execute') or has_function_privilege('authenticated', p.oid, 'execute'))), null::text);
select t.eq('nothing for visitors', (select string_agg(p.proname, ',') from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname in ('admin_save_plan_offer', 'admin_stop_plan_offer', 'admin_set_website_autopay', 'admin_list_plan_tiers', 'vendor_pay_website_from_wallet', 'vendor_get_website_plan') and has_function_privilege('anon', p.oid, 'execute')), null::text);
select t.eq('one version of each', (select max(n) from (select count(*) n from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname in ('website_payment_prepare', 'vendor_pay_website_from_wallet', 'website_payment_terms', 'website_autopay_prepare') group by proname) x), 1::bigint);
rollback;
