-- Tests for 20261231100000_website_plans_credits.sql (plans Free / Growth Rs 499 / Pro Rs 999, AI credits, WhatsApp message packs, no loss).
-- Run on a database that has all website migrations applied (a branch or a local copy), NEVER on production:
--   psql "$BRANCH_DB_URL" -v ON_ERROR_STOP=1 -f supabase/tests/website_plans_credits_test.sql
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

create or replace function t.sf(k text) returns public.vendor_storefronts language sql stable security definer as $$ select * from public.vendor_storefronts where id = t.id(k) $$;
create or replace function t.tier(n integer, k text) returns jsonb language sql stable as $$ select public.vendor_get_website_plan()->'tiers'->n->k $$;
grant execute on all functions in schema t to anon, authenticated, service_role;
update public.products set stock_qty = 1000, price = case id when t.id('naan') then 100 else price end where vendor_id = t.id('hotel');

-- ======================= the numbers: nobody can buy below cost + 30% =======================
select t.eq('AI: lowest price of a credit', public.website_min_unit_price(0.85, 30), 1.342);
select t.eq('WhatsApp: lowest price of a message', public.website_min_unit_price(0.8631, 30), 1.362);
do $$
declare s public.website_channel_settings := public.website_settings(t.id('city')); k text; packs jsonb; cost numeric; x jsonb; a integer; n integer; prev integer := 0;
begin
  foreach k in array array['ai', 'wa'] loop
    packs := case k when 'ai' then s.ai_packs else s.wa_packs end; cost := case k when 'ai' then s.ai_unit_cost else s.wa_unit_cost end;
    if public.website_packs_problem(packs, public.website_min_unit_price(cost, 30), k) is not null then raise exception 'FAIL standard packs %', k; end if;
    for x in select e from jsonb_array_elements(packs) e loop
      if (x->>'price')::numeric * public.website_net_of_rupee() < (x->>'n')::numeric * cost * 1.3 then raise exception 'FAIL loss on pack % %', k, x; end if;
    end loop;
    prev := 0;
    for a in 50..10000 loop
      n := public.website_credits_for_amount(packs, a);
      if a * public.website_net_of_rupee() < n * cost * 1.3 then raise exception 'FAIL loss on Rs % (% %)', a, n, k; end if;
      if n < prev then raise exception 'FAIL more money, fewer credits: Rs % (%)', a, k; end if;
      prev := n;
    end loop;
    for x in select e from jsonb_array_elements(packs) e loop
      if public.website_credits_for_amount(packs, (x->>'price')::integer) <> (x->>'n')::integer then raise exception 'FAIL own amount differs from the pack % %', k, x; end if;
    end loop;
  end loop;
  -- what a plan gives every month costs less than the plan brings in
  if s.ai_plan_uses * s.ai_unit_cost > 0.1 * s.subscription_price * public.website_net_of_rupee() then raise exception 'FAIL Growth gives too much'; end if;
  if s.ai_pro_uses * s.ai_unit_cost > 0.1 * 999 * public.website_net_of_rupee() then raise exception 'FAIL Pro gives too much'; end if;
  raise notice 'ok  every pack and every amount from Rs 50 to Rs 10000 earns at least 30%% after GST and the gateway fee';
end $$;

-- ======================= Free =======================
set local role authenticated;
select t.as_user('h_user');
select t.eq('a new website: 5 AI credits once, none every month', (public.vendor_get_website_plan()->'ai') - 'costs' - 'packs', '{"month_limit": 0, "month_left": 0, "credits": 5, "left": 5}'::jsonb);
select t.eq('Free: Rs 0, 5% on website orders', t.tier(0, 'price') || t.tier(0, 'commission_percent'), '[0, 5]'::jsonb);
select t.eq('Growth: Rs 499, 2%, on sale', (t.tier(1, 'price')::numeric || ' ' || t.tier(1, 'commission_percent')::numeric || ' ' || t.tier(1, 'on_sale')::text || ' ' || t.tier(1, 'ai_credits')::text), '499 2 true 20');
select t.eq('Pro: Rs 999, 0%, on sale', (t.tier(2, 'price')::numeric || ' ' || t.tier(2, 'commission_percent')::numeric || ' ' || t.tier(2, 'on_sale')::text || ' ' || t.tier(2, 'ai_credits')::text), '999.00 0 true 60');
select t.eq('Enterprise: not on sale', t.tier(3, 'on_sale')::text, 'false');
select t.eq('no plan promises what is not built', public.vendor_get_website_plan()->'tiers' @> '[{"features": ["automation"]}]' or public.vendor_get_website_plan()->'tiers' @> '[{"features": ["zero_commission"]}]', false);
select t.eq('app commission untouched', (public.vendor_get_my_website()#>>'{rules,app_commission_percent}')::numeric, 15::numeric);
reset role; select t.as_server();
insert into t.ids select 'a1', (public.website_ai_take(t.id('h_user'), 'design')->>'use_id')::uuid;
select t.eq('one design uses all 5', (t.sf('sf_h')).ai_credits, 0);
select t.eq('told that the credits are over', (select count(*) from public.notifications where user_id = t.id('h_user') and title = 'AI credits used up'), 1::bigint);
select t.eq('no credits: no AI, and what it would cost', (select x->>'ok' || ' ' || (x->>'cost') from public.website_ai_take(t.id('h_user'), 'write') x), 'false 1');
select t.eq('the AI failed: all 5 are back', public.website_ai_finish(t.id('a1'), false, '{"in": 3000, "out": 4000}')->>'credits', '5');
select t.eq('the failed try still cost Sndmart something', (select real_cost_paise from public.website_ai_uses where id = t.id('a1')), 327.75);

-- ======================= recharge =======================
select t.eq('pack of 100 AI credits', public.website_payment_prepare(t.id('h_user'), 'ai_credits', 100)->>'amount_paise', '17900');
select t.fails('not a pack', format($$select public.website_payment_prepare('%s', 'ai_credits', 77)$$, t.id('h_user')), 'INVALID_REQUEST');
select t.eq('any amount: Rs 300 at the rate of the 100 pack', (select x->>'amount_paise' || ' ' || (x->>'credits') from public.website_payment_prepare(t.id('h_user'), 'ai_amount', 300) x), '30000 167');
select t.eq('any amount: Rs 50 at the rate of the smallest pack', public.website_payment_prepare(t.id('h_user'), 'ai_amount', 50)->>'credits', '25');
select t.fails('too small an amount', format($$select public.website_payment_prepare('%s', 'ai_amount', 49)$$, t.id('h_user')), 'AMOUNT_LIMIT');
select t.fails('too big an amount', format($$select public.website_payment_prepare('%s', 'ai_amount', 10001)$$, t.id('h_user')), 'AMOUNT_LIMIT');
select t.fails('no amount', format($$select public.website_payment_prepare('%s', 'ai_amount', null)$$, t.id('h_user')), 'INVALID_REQUEST');
select t.fails('unknown kind', format($$select public.website_payment_prepare('%s', 'xx_amount', 100)$$, t.id('h_user')), 'INVALID_REQUEST');
insert into t.ids select 'pay1', (public.website_payment_prepare(t.id('h_user'), 'ai_amount', 300)->>'id')::uuid;
select public.website_payment_set_order(t.id('pay1'), 'order_A1') is not null;
select t.eq('a changed amount is refused', public.website_payment_mark_paid('order_A1', 'pay_A1', 30100), 'amount_mismatch');
select t.eq('paid', public.website_payment_mark_paid('order_A1', 'pay_A1', 30000), 'paid');
select t.eq('credited once', public.website_payment_mark_paid('order_A1', 'pay_A1', 30000), 'already_paid');
select t.eq('5 + 167 credits', (t.sf('sf_h')).ai_credits, 172);
select t.fails('Free: no WhatsApp messages', format($$select public.website_payment_prepare('%s', 'wa_credits', 100)$$, t.id('h_user')), 'WA_NEEDS_PLAN');

-- ======================= Growth Rs 499 =======================
insert into public.vendor_wallet_transactions(vendor_id, type, amount, description) values (t.id('hotel'), 'credit', 5000, 'test money');
set local role authenticated;
select t.as_user('h_user');
select t.eq('Growth from the wallet', public.vendor_pay_website_from_wallet('plan', 1)#>>'{features,tier}', 'growth');
select t.eq('Rs 499 taken', (public.vendor_get_website_plan()->>'wallet_available')::numeric, 4501.00);
select t.eq('20 credits a month first, bought ones stay', (public.vendor_get_website_plan()->'ai') - 'costs' - 'packs', '{"month_limit": 20, "month_left": 20, "credits": 172, "left": 192}'::jsonb);
reset role; select t.as_server();
select t.eq('told the new fee', (select body from public.notifications where user_id = t.id('h_user') and title = 'Your website plan is on') like '%fee on website orders is now 2%', true);
select t.eq('4 designs from the month', (select string_agg(public.website_ai_take(t.id('h_user'), 'design')->>'from', ' ') from generate_series(1, 4)), 'month month month month');
update public.vendor_storefronts set ai_credits = 10 where id = t.id('sf_h');
update public.website_ai_uses set status = 'done' where storefront_id = t.id('sf_h');
update public.website_ai_uses set cost = 2 where id = (select id from public.website_ai_uses where storefront_id = t.id('sf_h') and status = 'done' and cost = 5 and from_credits = 0 limit 1);
insert into t.ids select 'a2', (public.website_ai_take(t.id('h_user'), 'design')->>'use_id')::uuid;
select t.eq('3 left this month + 2 bought', (select source || ' ' || from_credits || ' ' || (t.sf('sf_h')).ai_credits from public.website_ai_uses where id = t.id('a2')), 'both 2 8');
select t.eq('failed: both parts are back', (select (x->>'month_left') || ' ' || (x->>'credits') from public.website_ai_finish(t.id('a2'), false) x), '3 10');
select t.eq('used from the month again', public.website_ai_take(t.id('h_user'), 'translate')->>'from', 'month');
select t.eq('10 bought credits left', (t.sf('sf_h')).ai_credits, 10);

-- the AI helper for customers is paid with credits too
update public.vendor_storefronts set ai_chat_on = true, ai_credits = 1 where id = t.id('sf_h');
select t.eq('helper is on', public.get_storefront_ai_chat(t.id('sf_h')), true);
insert into t.ids select 'c1', (public.website_ai_chat_start(t.id('sf_h'))->>'chat_id')::uuid;
select t.eq('an answer costs one credit', (t.sf('sf_h')).ai_credits, 0);
select t.eq('helper is off without credits', public.get_storefront_ai_chat(t.id('sf_h')), false);
select t.eq('and does not start', public.website_ai_chat_start(t.id('sf_h'))->>'why', 'limit');
select public.website_ai_chat_finish(t.id('c1'), false, '{"in": 5000, "out": 200}');
select t.eq('no answer: credit is back', (t.sf('sf_h')).ai_credits, 1);
select t.fails('the app cannot take a chat credit', format($$select public.website_ai_take('%s', 'chat')$$, t.id('h_user')), 'INVALID_REQUEST');

-- orders: the plan's fee, and the payment gateway's fee only when paid online
set local role authenticated;
select t.as_user('cust');
insert into t.ids select 'o_cash', id from public.checkout_website_order(t.id('sf_h'), t.id('addr'), 'cash', jsonb_build_array(t.item('naan', 10)));
select t.eq('Growth, cash Rs 1000: Rs 20', (select commission_amount || ' ' || vendor_amount from public.orders where id = t.id('o_cash')), '20.00 1010.00');
reset role; update public.orders set placed_at = placed_at - interval '1 hour', created_at = created_at - interval '1 hour'; set local role authenticated;
select t.as_user('cust');
insert into t.ids select 'o_upi', id from public.checkout_website_order(t.id('sf_h'), t.id('addr'), 'upi', jsonb_build_array(t.item('naan', 11)));
-- 1100: 2% = 22; paid online 1130: 2.36% = 26.67
select t.eq('Growth, UPI Rs 1100 + 30: Rs 22 and the gateway fee', (select commission_amount || ' ' || vendor_amount from public.orders where id = t.id('o_upi')), '48.67 1081.33');
reset role;
select t.eq('gateway fee on record', (select details->>'payment_fee' from public.website_order_discounts where order_id = t.id('o_upi')), '26.67');
select t.eq('nothing is lost between shop and Sndmart', (select total_amount - vendor_amount - commission_amount from public.orders where id = t.id('o_upi')), 0.00);
select t.eq('the wallet line says why', (select public.vendor_credit_note(o) from public.orders o where id = t.id('o_upi')) like '%commission and online payment fee Rs 48.67%', true);
select t.eq('cash: only commission', (select public.vendor_credit_note(o) from public.orders o where id = t.id('o_cash')) like '%- commission Rs 20 (2\%)%', true);

-- ======================= WhatsApp messages =======================
select t.as_server();
select t.fails('not before Meta approved the text', format($$select public.website_payment_prepare('%s', 'wa_credits', 100)$$, t.id('h_user')), 'WA_NOT_READY');
update public.wa_notify_templates set enabled = true where key = 'vendor_offer';
set local role authenticated;
select t.as_user('h_user');
select t.eq('any amount from the wallet: Rs 50 is 31 messages', public.vendor_pay_website_from_wallet('wa_amount', 50)#>>'{wa,credits}', '31');
select t.eq('payment list says WhatsApp', public.vendor_get_website_plan()->'payments' @> '[{"kind": "wa_credits", "credits": 31, "amount": 50}]', true);
reset role; select t.as_server();
select t.eq('wallet line', (select count(*) from public.vendor_wallet_transactions where vendor_id = t.id('hotel') and description = 'WhatsApp messages, 31: Rs 50' and amount = 50), 1::bigint);
insert into t.ids select 'pay2', (public.website_payment_prepare(t.id('h_user'), 'wa_credits', 100)->>'id')::uuid;
select public.website_payment_set_order(t.id('pay2'), 'order_W1') is not null;
select t.eq('pack of 100 is Rs 149', public.website_payment_mark_paid('order_W1', 'pay_W1', 14900), 'paid');
select t.eq('131 messages, AI credits untouched', (t.sf('sf_h')).wa_credits || ' ' || (t.sf('sf_h')).ai_credits, '131 1');
select t.deliver('o_cash');
set local role authenticated;
select t.as_user('cust2');
insert into t.ids select 'o_c2', id from public.checkout_website_order(t.id('sf_h'), t.id('addr2'), 'cash', jsonb_build_array(t.item('naan', 2)));
reset role;
select t.deliver('o_c2');
insert into public.wa_marketing_optin(phone, source) values ('919000000033', 'test'), ('919000000034', 'test');
update public.vendor_storefronts set wa_credits = 1 where id = t.id('sf_h');
set local role authenticated;
select t.as_user('h_user');
select t.fails('2 customers, 1 message left', $$select public.vendor_send_whatsapp_campaign('10% off', 2)$$, 'recharge');
reset role;
update public.vendor_storefronts set wa_credits = 10 where id = t.id('sf_h');
set local role authenticated;
select t.as_user('h_user');
select t.eq('sent to 2, 8 left', (select (x->>'sent_to') || ' ' || (x->>'credits') from public.vendor_send_whatsapp_campaign('10% off', 2) x), '2 8');
reset role;
update public.wa_outbox set status = 'failed', error = 'meta 131026' where website_campaign_id is not null and phone = '919000000033';
select t.eq('not sent: message is back', (t.sf('sf_h')).wa_credits, 9);
update public.wa_outbox set status = 'pending' where website_campaign_id is not null and phone = '919000000033';
update public.wa_outbox set status = 'failed' where website_campaign_id is not null and phone = '919000000033';
select t.eq('back only once', (t.sf('sf_h')).wa_credits, 9);
update public.wa_outbox set status = 'sent', wa_message_id = 'wamid.T1' where website_campaign_id is not null and phone = '919000000034';
insert into public.whatsapp_events(direction, wa_message_id, status, raw) values ('status', 'wamid.T1', 'sent', '{}');
select t.eq('sent: stays used', (t.sf('sf_h')).wa_credits, 9);
insert into public.whatsapp_events(direction, wa_message_id, status, raw) values ('status', 'wamid.T1', 'failed', '{}'), ('status', 'wamid.T1', 'failed', '{}'), ('status', 'wamid.other', 'failed', '{}');
select t.eq('WhatsApp could not deliver it: back, once', (t.sf('sf_h')).wa_credits, 10);
select t.eq('history shows 2 of 2 returned', (select recipients || ' ' || returned from public.website_wa_campaigns where storefront_id = t.id('sf_h')), '2 2');
-- STOP while the message waits
update public.website_wa_campaigns set created_at = now() - interval '4 days';
set local role authenticated;
select t.as_user('h_user');
select t.eq('second campaign', public.vendor_send_whatsapp_campaign('Free naan', 2)->>'credits', '8');
reset role;
insert into public.wa_optouts(phone) values ('919000000034');
select t.eq('the customer who said STOP gets nothing', (select string_agg(status, ' ' order by phone) from public.wa_outbox where params->>1 = 'Free naan'), 'pending skipped');
select t.eq('and that message is back', (t.sf('sf_h')).wa_credits, 9);
insert into public.wa_outbox(kind, phone, template_key, params) values ('template', '919000000099', 'order_confirmed', '[]');
update public.wa_outbox set status = 'failed' where phone = '919000000099';
select t.eq('order messages never touch the credits', (t.sf('sf_h')).wa_credits, 9);

-- ======================= Pro Rs 999 =======================
set local role authenticated;
select t.as_user('h_user');
select t.fails('Enterprise is not sold', $$select public.vendor_pay_website_from_wallet('plan', 1, 'enterprise')$$, 'This plan is not available in your city yet');
reset role;
update public.website_payments set paid_at = paid_at - interval '1 minute' where method = 'wallet';
create temp table d0 as select (t.sf('sf_h')).plan_expires_at - now() as left_growth; grant select on d0 to authenticated;
set local role authenticated;
select t.as_user('h_user');
select t.eq('Pro from the wallet', public.vendor_pay_website_from_wallet('plan', 1, 'pro')#>>'{features,tier}', 'pro');
select t.eq('left Growth days become Pro days by price', (t.sf('sf_h')).plan_expires_at, now() + (select left_growth from d0) * (499.0 / 999.00) + interval '1 month');
select t.eq('60 credits a month on Pro', public.vendor_get_website_plan()#>>'{ai,month_limit}', '60');
select t.as_user('cust');
reset role; update public.orders set placed_at = placed_at - interval '1 hour', created_at = created_at - interval '1 hour'; set local role authenticated;
select t.as_user('cust');
insert into t.ids select 'o_pro', id from public.checkout_website_order(t.id('sf_h'), t.id('addr'), 'upi', jsonb_build_array(t.item('naan', 12)));
select t.eq('Pro, UPI Rs 1200 + 30: only the gateway fee', (select commission_amount || ' ' || vendor_amount from public.orders where id = t.id('o_pro')), '29.03 1200.97');
select t.as_user('k_user');
reset role;
-- plan over: back to the city's fee
update public.vendor_storefronts set plan_expires_at = now() - interval '1 minute' where id = t.id('sf_h');
select t.eq('plan over: 5% again', public.website_effective_commission(t.sf('sf_h'), t.id('city')), 5::numeric);
select t.eq('plan over: bought credits stay', (t.sf('sf_h')).ai_credits || ' ' || (t.sf('sf_h')).wa_credits, '1 9');

-- ======================= the admin =======================
set local role authenticated;
select t.as_user('cadmin');
select t.fails('a city admin cannot lower the cost Sndmart pays', format($$select public.admin_save_website_settings('%s', '{"ai_unit_cost": 0.01, "ai_packs": [{"n": 1000, "price": 50}]}')$$, t.id('city')), 'Only the Super Admin can change credits, packs and the payment fee');
select t.fails('or give more free credits', format($$select public.admin_save_website_settings('%s', '{"ai_free_uses": 500}')$$, t.id('city')), 'Only the Super Admin can change credits, packs and the payment fee');
select t.eq('a city admin still saves the city''s own rules', (select (x->>'base_charge') || ' ' || (x->>'subscription_price') || ' ' || (x->>'ai_plan_uses') from public.admin_save_website_settings(t.id('city'), '{"base_charge": 55, "subscription_price": 599, "ai_plan_uses": 20, "ai_chat_daily": 40}') x), '55 599 20');
select public.admin_save_website_settings(t.id('city'), '{"base_charge": 50, "subscription_price": 499}') is not null;
select t.as_user('admin');
select t.eq('admin sees the lowest prices', (select (x->>'ai_min_price') || ' ' || (x->>'wa_min_price') from public.admin_get_website_settings(t.id('city')) x), '1.342 1.362');
select t.fails('a pack below cost + 30% is refused', format($$select public.admin_save_website_settings('%s', '{"ai_packs": [{"n": 100, "price": 130}]}')$$, t.id('city')), 'at least Rs 135');
select t.fails('a dearer Google price asks for new packs', format($$select public.admin_save_website_settings('%s', '{"ai_unit_cost": 1.2}')$$, t.id('city')), ', or Sndmart makes a loss');
select t.fails('WhatsApp packs too', format($$select public.admin_save_website_settings('%s', '{"wa_packs": [{"n": 1000, "price": 1200}]}')$$, t.id('city')), 'WhatsApp messages: the pack of 1000');
select t.fails('a big pack is never dearer', format($$select public.admin_save_website_settings('%s', '{"ai_packs": [{"n": 100, "price": 179}, {"n": 200, "price": 400}]}')$$, t.id('city')), 'cannot have a higher rate than a smaller pack');
select t.fails('packs in order', format($$select public.admin_save_website_settings('%s', '{"ai_packs": [{"n": 200, "price": 400}, {"n": 100, "price": 200}]}')$$, t.id('city')), 'smaller packs first');
select t.fails('packs: rubbish', format($$select public.admin_save_website_settings('%s', '{"ai_packs": [{"n": "x", "price": 200}]}')$$, t.id('city')), 'enter correct pack numbers');
select t.fails('packs: not a list', format($$select public.admin_save_website_settings('%s', '{"ai_packs": 5}')$$, t.id('city')), '1 to 6 packs');
select t.fails('free credits may not eat the plan', format($$select public.admin_save_website_settings('%s', '{"ai_plan_uses": 600}')$$, t.id('city')), 'Growth plan');
select t.fails('Pro too', format($$select public.admin_save_website_settings('%s', '{"ai_pro_uses": 2000}')$$, t.id('city')), 'Pro plan');
select t.fails('a word instead of a number', format($$select public.admin_save_website_settings('%s', '{"ai_plan_uses": "many"}')$$, t.id('city')), 'Enter correct numbers');
select t.fails('unknown AI work', format($$select public.admin_save_website_settings('%s', '{"ai_costs": {"video": 3}}')$$, t.id('city')), 'Every AI work must cost 1 to 50 credits');
select t.eq('saved: other numbers stay', (select (x->>'ai_plan_uses') || ' ' || (x->>'subscription_price') || ' ' || (x->>'base_charge') from public.admin_save_website_settings(t.id('city'), '{"ai_plan_uses": 30, "city_id": null, "rubbish": 1}') x), '30 499 50');
select t.as_user('h_user');
select t.fails('a vendor cannot save settings', format($$select public.admin_save_website_settings('%s', '{"ai_plan_uses": 30}')$$, t.id('city')), 'Not allowed');
select t.fails('a vendor cannot read them', format($$select public.admin_get_website_settings('%s')$$, t.id('city')), 'Not allowed');
select t.fails('a vendor cannot give itself credits', format($$update public.vendor_storefronts set wa_credits = 1000 where id = '%s'$$, t.id('sf_h')), 'permission denied');
select t.fails('or spend them for another shop', format($$select public.website_ai_spend('%s', 'design')$$, t.id('sf_k')), 'permission denied');
select t.fails('or send without paying', $$insert into public.wa_outbox(phone) values ('919000000033')$$, 'permission denied');
select t.as_user('admin');
select t.eq('fee of a plan is the super admin''s', (select x->>'commission_percent' from jsonb_array_elements(public.admin_save_plan_tier('{"tier":"growth","commission_percent":3}')->'tiers') x where x->>'tier' = 'growth'), '3');
select t.fails('fee limit', $$select public.admin_save_plan_tier('{"tier":"growth","commission_percent":60}')$$, 'Keep the website order fee between 0 and 50 percent');
select t.fails('used messages cannot be paid back', $$select public.admin_refund_website_payment(t.id('pay2'), 'by mistake')$$, 'already used');
select t.eq('list: plan, fee now and credits', (select (x->>'tier') || ' ' || (x->>'ai_credits') || ' ' || (x->>'wa_credits') from jsonb_array_elements(public.admin_list_storefronts(t.id('city'))) x where x->>'id' = t.id('sf_h')::text), 'free 1 9');
reset role;
select t.as_server();
select set_config('sndmart.storefront_admin', 'true', true);
update public.vendor_storefronts set plan = 'subscription_999', plan_tier = 'growth', plan_expires_at = now() + interval '5 days', wa_credits = 100 where id = t.id('sf_h');
select set_config('sndmart.storefront_admin', 'false', true);
update public.website_channel_settings set commission_percent = 1 where city_id = t.id('city');
select t.eq('a paid plan is never dearer than Free', public.website_effective_commission(t.sf('sf_h'), t.id('city')), 1::numeric);
set local role authenticated;
select t.as_user('admin');
select t.eq('unused messages: money back', (public.admin_refund_website_payment(t.id('pay2'), 'by mistake')->>'refunded')::numeric, 149.00);
reset role;
select t.eq('messages gone', (t.sf('sf_h')).wa_credits, 0);
select t.eq('real AI cost is on record', (select count(*) > 0 from public.website_ai_uses where real_cost_paise > 0), true);

rollback;
