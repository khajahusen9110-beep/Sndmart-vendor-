-- Tests for 20261231170000_speed.sql: the faster functions must give exactly what the slower ones gave.
-- Run on a database that has all website migrations applied (a branch or a local copy), NEVER on production:
--   psql "$BRANCH_DB_URL" -v ON_ERROR_STOP=1 -f supabase/tests/speed_test.sql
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

-- ---------- the hotel starts on Free ----------
insert into public.website_channel_settings(city_id, subscription_plan_enabled, subscription_price) values (t.id('city'), true, 999)
  on conflict (city_id) do update set subscription_plan_enabled = true, subscription_price = 999;
select set_config('sndmart.storefront_admin', 'true', true);
select set_config('sndmart.storefront_admin', 'false', true);
update public.products set stock_qty = 100 where vendor_id = t.id('hotel');

insert into t.ids select k, gen_random_uuid() from unnest(array['b_user', 'hotel2', 'tea', 's_user', 'idli']) k;
insert into public.profiles(id, full_name, phone, role, is_active, city_id) values (t.id('b_user'), 'Other Owner', '+919000000041', 'vendor', true, t.id('city')), (t.id('s_user'), 'Waiter', '+919811122233', 'customer', true, t.id('city'));
insert into public.vendors(id, user_id, name, vendor_type, latitude, longitude, city_id, is_open, is_active, approval_status, commission_percent, delivery_mode, own_delivery_allowed) values
  (t.id('hotel2'), t.id('b_user'), 'Udupi Cafe', 'hotel', 15.0, 75.0, t.id('city'), true, true, 'approved', 15, 'sndmart', false);
insert into public.products(id, vendor_id, name, price, stock_qty) values (t.id('tea'), t.id('hotel'), 'Tea', 15, 100), (t.id('idli'), t.id('hotel2'), 'Idli', 40, 100);
set local role authenticated;
select t.as_user('b_user');
select public.vendor_save_website('{"slug":"udupi-cafe","status":"live"}') is not null;
reset role; select t.as_server();
insert into t.ids select 'sf_b', id from public.vendor_storefronts where vendor_id = t.id('hotel2');
create or replace function t.plan(sf text, tier text) returns void language plpgsql security definer as $$ begin
  perform set_config('sndmart.storefront_admin', 'true', true);
  update public.vendor_storefronts set plan = case when tier = 'free' then 'commission_5' else 'subscription_999' end, plan_tier = case when tier = 'free' then 'growth' else tier end,
         plan_expires_at = case when tier = 'free' then null else now() + interval '30 days' end where id = t.id(sf);
  perform set_config('sndmart.storefront_admin', 'false', true); end $$;
create or replace function t.code(tbl text) returns text language sql security definer as $$ select code from public.website_tables where storefront_id = t.id('sf_h') and name = tbl $$;
create or replace function t.tid(tbl text) returns uuid language sql security definer as $$ select id from public.website_tables where storefront_id = t.id('sf_h') and name = tbl $$;
create or replace function t.ord(k text) returns public.orders language sql security definer as $$ select o from public.orders o where o.id = t.id(k) $$;
create or replace function t.wallet() returns numeric language sql security definer as $$ select public.vendor_wallet_balance(t.id('hotel')) $$;
create or replace function t.tbl(tbl text) returns jsonb language sql as $$ select x from jsonb_array_elements(public.vendor_website_tables()->'tables') x where x->>'name' = tbl $$;
create or replace function t.note(u text, ev text) returns text language sql security definer as $$ select n.title || ' | ' || n.body from public.notifications n where n.user_id = t.id(u) and (n.data->>'event' = ev or n.data->>'type' = ev) order by n.created_at desc, n.id limit 1 $$;
delete from public.product_variants where product_id = t.id('bir');
insert into t.ids select k, gen_random_uuid() from unnest(array['dosa', 'cola', 'salad']) k;
insert into public.products(id, vendor_id, name, price, stock_qty) values (t.id('dosa'), t.id('hotel'), 'Dosa', 40, 100), (t.id('cola'), t.id('hotel'), 'Cola box', 200, 100), (t.id('salad'), t.id('hotel'), 'Salad', 15, 100);

-- ======================= helpers of this file =======================
create or replace function t.today() returns date language sql as $$ select (now() at time zone 'Asia/Kolkata')::date $$;
create or replace function t.dash(k text, a int default 0, b int default 0) returns jsonb language sql as $$ select public.vendor_order_dashboard(k, t.today() - a, t.today() - b) $$;
create or replace function t.money(d jsonb) returns text language sql as $$
  select format('orders %s, all %s = upi %s + cash %s + cash due %s + upi due %s', d->>'orders', trim_scale((d->>'amount')::numeric), trim_scale((d->>'upi')::numeric), trim_scale((d->>'cash')::numeric), trim_scale((d->>'cash_due')::numeric), trim_scale((d->>'upi_due')::numeric)) $$;
create or replace function t.row_of(k text, n text, a int default 0, b int default 0) returns jsonb language sql as $$
  select x from jsonb_array_elements(public.vendor_order_dashboard_list(k, t.today() - a, t.today() - b)->'rows') x where (x->>'id')::uuid = t.id(n) $$;
create or replace function t.rows(k text, f text, q text default null) returns text language sql as $$
  select coalesce(string_agg(i.k, ' ' order by i.k), '-') from jsonb_array_elements(public.vendor_order_dashboard_list(k, t.today(), t.today(), f, q)->'rows') x join t.ids i on i.id = (x->>'id')::uuid $$;
create or replace function t.step(k text, s text) returns void language plpgsql security definer as $$ begin
  perform set_config('sndmart.internal_checkout', 'true', true); update public.orders set status = s::public.order_status where id = t.id(k); end $$;
create or replace function t.paid(k text, ref text) returns void language plpgsql security definer as $$ declare o public.orders; begin
  select * into o from public.orders where id = t.id(k); perform set_config('sndmart.internal_checkout', 'true', true);
  insert into public.payment_transactions(order_id, amount, status) values (o.id, o.total_amount, 'paid');
  insert into public.payments(order_id, method, status, amount, transaction_id, provider, paid_at) values (o.id, 'upi', 'paid', o.total_amount, ref, 'razorpay', now())
    on conflict (order_id) do update set status = 'paid', amount = excluded.amount, transaction_id = excluded.transaction_id, paid_at = excluded.paid_at;
  update public.orders set payment_status = 'paid' where id = o.id; end $$;
create or replace function t.old(k text, days int) returns void language plpgsql security definer as $$ begin
  perform set_config('sndmart.internal_checkout', 'true', true); update public.orders set created_at = created_at - make_interval(days => days) where id = t.id(k); end $$;
create or replace function t.at_table(tbl text, pay text, item text, q int) returns uuid language sql as $$
  select (public.checkout_website_order(p_storefront_id => t.id('sf_h'), p_address_id => null, p_payment_method => pay::public.payment_method, p_items => jsonb_build_array(t.item(item, q)), p_table => t.code(tbl))).id $$;
create or replace function t.online(pay text, item text, q int, pickup boolean) returns uuid language sql as $$
  select (public.checkout_website_order(p_storefront_id => t.id('sf_h'), p_address_id => case when pickup then null else t.id('addr') end, p_payment_method => pay::public.payment_method,
    p_items => jsonb_build_array(t.item(item, q)), p_fulfilment => case when pickup then 'pickup' else 'delivery' end)).id $$;
-- the page after o orders: each page goes on after the last order of the one before
create or replace function t.page(o int) returns jsonb language plpgsql as $$ declare d jsonb; v_at timestamptz; v_id uuid; begin
  for i in 0 .. o / 30 loop
    d := public.vendor_order_dashboard_list('app', t.today() - 40, t.today() - 40, 'all', null, v_at, v_id);
    v_at := (d#>>'{rows,-1,at}')::timestamptz; v_id := (d#>>'{rows,-1,id}')::uuid;
  end loop;
  return d; end $$;
create or replace function t.app(k text, v text, pay text, sub numeric, fee numeric, comm numeric) returns void language plpgsql security definer as $$ begin
  perform set_config('sndmart.internal_checkout', 'true', true);
  insert into t.ids values (k, gen_random_uuid());
  insert into public.orders(id, customer_id, vendor_id, address_id, city_id, status, payment_method, subtotal, delivery_fee, handling_fee, total_amount, commission_amount, vendor_amount, channel)
  values (t.id(k), t.id('cust'), t.id(v), t.id('addr'), t.id('city'), 'confirmed', pay::public.payment_method, sub, fee, 5, sub + fee + 5, comm, sub - comm, 'app');
  insert into public.order_items(order_id, vendor_id, product_name, quantity, unit_price, total_price) values (t.id(k), t.id(v), 'Item of ' || k, 1, sub, sub); end $$;
grant execute on all functions in schema t to anon, authenticated, service_role;


-- the menu as it was worked out before, product by product
CREATE OR REPLACE FUNCTION t.old_menu(p_storefront_id uuid, p_preview_token text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare st public.vendor_storefronts; v public.vendors; res jsonb;
begin
  select * into st from public.vendor_storefronts where id = p_storefront_id
     and (status in ('live', 'paused') or (status = 'draft' and p_preview_token is not null and preview_token = p_preview_token));
  if st.id is null then return '[]'::jsonb; end if;
  select * into v from public.vendors where id = st.vendor_id;
  with items as (
    select p.*, public.website_unit_price(st, p, null::public.product_variants) as web_price,
           coalesce((select jsonb_agg(jsonb_build_object('id', pv.id, 'label', pv.label, 'price', wp.price) order by pv.price)
                       from public.product_variants pv
                       cross join lateral (select public.website_unit_price(st, p, pv) as price) wp
                      where pv.product_id = p.id and pv.is_active and pv.is_available and wp.price is not null), '[]'::jsonb) as variants,
           exists (select 1 from public.product_variants pv where pv.product_id = p.id and pv.is_active and pv.is_available) as has_variants,
           public.website_stock_limit(v, p, exists (select 1 from public.product_variants pv where pv.product_id = p.id and pv.is_active)) as stock_left
      from public.products p
     where p.vendor_id = st.vendor_id and p.is_active and p.is_available
       and (p.category_id is null or not (p.category_id = any (st.hidden_category_ids)))
       and (public.website_item_problem(p) is null or coalesce(st.whatsapp_phone, st.contact_phone) is not null)
  ), sellable as (
    select i.*, pd.photos, pd.specs from items i left join public.product_details pd on pd.product_id = i.id
     where i.needs_quote or (i.has_variants and jsonb_array_length(i.variants) > 0) or (not i.has_variants and i.web_price is not null)
  )
  select coalesce(jsonb_agg(cat order by cat_pos, cat_sort, cat_name), '[]'::jsonb) into res from (
    select coalesce(array_position(st.category_order, c.id), 100000) cat_pos, coalesce(c.sort_order, 9999) cat_sort, coalesce(c.name, 'Menu') cat_name,
           jsonb_build_object('category_id', c.id, 'category', coalesce(c.name, 'Menu'),
             'items', jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name, 'description', s.description, 'image_url', s.image_url,
                                                   'is_veg', s.is_veg, 'food_type', s.food_type, 'price', case when not coalesce(s.needs_quote, false) then s.web_price end, 'variants', case when coalesce(s.needs_quote, false) then '[]'::jsonb else s.variants end,
                                                   'mrp', case when s.mrp > coalesce(s.web_price, 0) and not coalesce(s.needs_quote, false) then s.mrp end,
                                                   'ask_price', coalesce(s.needs_quote, false), 'offer', s.is_featured,
                                                   'photos', case when cardinality(s.photos) > 0 then to_jsonb(s.photos) end, 'specs', case when jsonb_array_length(s.specs) > 0 then s.specs end,
                                                   'lead_hours', case when coalesce(s.is_customizable, false) then coalesce(s.custom_lead_hours, 0) else 0 end,
                                                   'unit', nullif(trim(s.unit), ''), 'brand', case when lower(trim(s.brand)) <> 'sndmart' then nullif(trim(s.brand), '') end,
                                                   'min_qty', greatest(coalesce(s.min_order_qty, 1), 1),
                                                   'sold_out', coalesce(s.stock_left < greatest(coalesce(s.min_order_qty, 1), 1), false),
                                                   'max_qty', least(s.stock_left, 50),
                                                   'custom', case when coalesce(s.is_customizable, false) and (coalesce(s.custom_allow_note, false) or coalesce(s.custom_allow_photo, false)) then
                                                     jsonb_build_object('note_label', coalesce(nullif(trim(s.custom_note_label), ''), 'Message'),
                                                                        'note', coalesce(s.custom_allow_note, false), 'photo', coalesce(s.custom_allow_photo, false),
                                                                        'required', coalesce(s.custom_required, false),
                                                                        'extra_charge', coalesce(s.custom_extra_charge, 0)) end)
                                order by coalesce(s.stock_left < greatest(coalesce(s.min_order_qty, 1), 1), false), s.name)) cat
      from sellable s left join public.categories c on c.id = s.category_id
     group by c.id, c.sort_order, c.name
  ) q;
  return res;
end $function$
;

-- where the old order was left to chance (two sizes at one price, two items with one name) both sides are put in the same order
create or replace function t.norm(m jsonb) returns jsonb language sql as $$
  select jsonb_agg(c.x - 'items' || jsonb_build_object('items', (
      select jsonb_agg(i.y - 'variants' || jsonb_build_object('variants', (select jsonb_agg(v.z order by v.z->>'price', v.z->>'id') from jsonb_array_elements(i.y->'variants') v(z)))
               order by (i.y->>'sold_out')::boolean, i.y->>'name', i.y->>'id') from jsonb_array_elements(c.x->'items') i(y))) order by c.n)
    from jsonb_array_elements(m) with ordinality c(x, n) $$;
create or replace function t.same_menu(label text, sf text, token text default null) returns text language plpgsql security definer as $$
declare a jsonb := t.norm(t.old_menu(t.id(sf), token)); b jsonb := t.norm(public.get_storefront_menu(t.id(sf), token)); begin
  if a is distinct from b then raise exception 'FAIL %: the menus differ', label; end if;
  return t.eq(label, coalesce(jsonb_array_length(b), 0) >= 0, true); end $$;
create or replace function t.ids_of(cats jsonb) returns text[] language sql as $$ select array(select i->>'id' from jsonb_array_elements(cats) with ordinality c(x, n), jsonb_array_elements(c.x->'items') with ordinality y(i, m) order by n, m) $$;
create or replace function t.stamp() returns text language sql as $$ select public.vendor_tables_live()->>'stamp' $$;
create or replace function t.moved(label text, was text) returns text language plpgsql as $$ begin
  if t.stamp() = was then raise exception 'FAIL %: the stamp did not move', label; end if; return t.eq(label, public.vendor_tables_live(was) ? 'tables', true); end $$;
create table t.keep(k text primary key, v text); grant all on t.keep to anon, authenticated, service_role;
create or replace function t.put(p text, x text) returns text language sql as $$ insert into t.keep values (p, x) on conflict (k) do update set v = excluded.v returning v $$;
create or replace function t.got(p text) returns text language sql stable as $$ select v from t.keep where k = p $$;
grant execute on all functions in schema t to anon, authenticated, service_role;

-- ======================= the menu: the same as before =======================
select t.same_menu('small hotel', 'sf_h'), t.same_menu('small shop', 'sf_k'), t.same_menu('hotel on its own', 'sf_b');
-- 400 products of every kind in each shop: sizes, own website prices, switched off, out of stock, on request, made to order
insert into public.categories(id, name, slug, vendor_type, sort_order, vendor_id)
  select md5(v.k || g)::uuid, 'Group ' || g, v.k || '-group-' || g, case v.k when 'hotel' then 'hotel' else 'grocery' end::public.vendor_type, (g * 7) % 5, t.id(v.k) from (values ('hotel'), ('kirana')) v(k), generate_series(1, 9) g;
set local session_replication_role = replica;
insert into public.products(id, vendor_id, category_id, name, description, price, mrp, unit, brand, stock_qty, min_order_qty, is_active, is_available, is_featured, needs_quote, is_veg, image_url,
                            is_customizable, custom_allow_note, custom_allow_photo, custom_note_label, custom_required, custom_extra_charge, custom_lead_hours)
  select md5(v.k || 'p' || g)::uuid, t.id(v.k), case when g % 11 = 0 then null else md5(v.k || (g % 9 + 1))::uuid end, 'Item ' || lpad(((g * 37) % 400)::text, 3, '0'), case when g % 3 = 0 then 'Text ' || g end,
         10 + (g * 13) % 700 + case when g % 5 = 0 then 0.5 else 0 end, case when g % 4 = 0 then 10 + (g * 17) % 900 end, case when g % 2 = 0 then ' 1 kg ' end, (array['Tata', ' Sndmart ', 'Amul', '', 'Amul'])[1 + g % 5],
         g % 13, case when g % 7 = 0 then 3 else 1 end, g % 29 <> 0, g % 23 <> 0, g % 10 = 0, g % 31 = 0, (array[true, false, null])[1 + g % 3], case when g % 6 <> 0 then 'https://img.test/' || g end,
         g % 8 = 0, g % 16 = 0, g % 24 = 0, case when g % 32 = 0 then 'Name on the cake' end, g % 48 = 0, g % 3, g % 50
    from (values ('hotel'), ('kirana')) v(k), generate_series(1, 400) g;
insert into public.product_variants(id, product_id, label, price, is_active, is_available)
  select md5(p.id::text || g)::uuid, p.id, (array['Small', 'Medium', 'Large'])[g], case when g = 3 and ('x' || left(md5(p.id::text), 2))::bit(8)::int % 4 = 0 then p.price else p.price + g * 5 end, g <> 2 or p.price > 300, g <> 3 or p.price < 500
    from public.products p, generate_series(1, 3) g where p.name ~ '[05]$' and p.vendor_id in (t.id('hotel'), t.id('kirana'));
insert into public.product_channel_prices(vendor_id, product_id, variant_id, channel, price, is_available)
  select p.vendor_id, p.id, null, 'website', case when p.name !~ '[15]5$' then p.price - 1 end, p.name !~ '[15]5$' from public.products p where p.name ~ '[125]$' and p.vendor_id in (t.id('hotel'), t.id('kirana'))
  union all select p.vendor_id, p.id, x.id, 'website', case x.label when 'Large' then 77 when 'Medium' then p.price + 3 end, x.label <> 'Small' from public.products p join public.product_variants x on x.product_id = p.id where p.name ~ '[24]0$' and p.vendor_id in (t.id('hotel'), t.id('kirana'));
insert into public.product_details(product_id, photos, specs) select p.id, array['https://img.test/a', 'https://img.test/b'], '[{"k":"Size","v":"Big"}]'::jsonb from public.products p where p.name ~ '3$' and p.vendor_id = t.id('kirana');
set local session_replication_role = origin;
select t.eq('a real mix', (select count(*) from public.products where vendor_id = t.id('kirana')) > 400 and (select count(*) from public.product_channel_prices) > 100, true);
select t.same_menu('big hotel', 'sf_h'), t.same_menu('big shop', 'sf_k');
update public.vendor_storefronts set website_discount_percent = 7 where id in (t.id('sf_h'), t.id('sf_k'));
select t.same_menu('big hotel, 7 percent off', 'sf_h'), t.same_menu('big shop, 7 percent off', 'sf_k');
update public.vendor_storefronts set hidden_category_ids = array[md5('kirana2')::uuid], category_order = array[md5('kirana5')::uuid, md5('kirana1')::uuid] where id = t.id('sf_k');
select t.same_menu('a hidden group and an own order', 'sf_k');
update public.vendor_storefronts set whatsapp_phone = '+919000000032' where id = t.id('sf_k');
select t.same_menu('prices on request with a phone number', 'sf_k');
update public.vendor_storefronts set whatsapp_phone = null, contact_phone = null where id = t.id('sf_h');
select t.same_menu('prices on request without a phone number', 'sf_h');
update public.vendor_storefronts set status = 'draft', preview_token = 'abcdefabcdefabcdef' where id = t.id('sf_b');
select t.same_menu('a draft', 'sf_b'), t.same_menu('a draft with its token', 'sf_b', 'abcdefabcdefabcdef'), t.same_menu('a draft with a wrong token', 'sf_b', 'wrong');
select t.eq('a draft shows nothing', public.get_storefront_menu(t.id('sf_b')), '[]'::jsonb), t.eq('a draft with its token', jsonb_array_length(public.get_storefront_menu(t.id('sf_b'), 'abcdefabcdefabcdef')), 1);

-- ======================= the menu in parts =======================
set local role anon; select set_config('request.jwt.claims', '{"role":"anon"}', true);
select t.put('all', to_jsonb(t.ids_of(public.get_storefront_menu(t.id('sf_k'))))::text) is not null;
select t.eq('the parts are the whole', (with recursive w as (select public.storefront_menu(t.id('sf_k')) as d union all select public.storefront_menu(t.id('sf_k'), (d->>'next')::integer, 100) from w where d ? 'next')
          select array_agg(i order by (d->>'from')::integer, n) from w, unnest(t.ids_of(d->'categories')) with ordinality u(i, n)), array(select jsonb_array_elements_text(t.got('all')::jsonb)));
select t.put('first', public.storefront_menu(t.id('sf_k'))::text) is not null;
select t.eq('60 items first', cardinality(t.ids_of(t.got('first')::jsonb->'categories')), 60), t.eq('then from 60', t.got('first')::jsonb->>'next', '60'),
       t.eq('the total', (t.got('first')::jsonb->>'total')::integer, jsonb_array_length(t.got('all')::jsonb));
select t.eq('every group is named', (select string_agg(x->>'category', ',' order by n) from jsonb_array_elements(t.got('first')::jsonb->'categories') with ordinality c(x, n)),
            (select string_agg(x->>'category', ',' order by n) from jsonb_array_elements(public.get_storefront_menu(t.id('sf_k'))) with ordinality c(x, n)));
select t.eq('how many in each group', (select string_agg(x->>'count', ',' order by n) from jsonb_array_elements(t.got('first')::jsonb->'categories') with ordinality c(x, n)),
            (select string_agg(jsonb_array_length(x->'items')::text, ',' order by n) from jsonb_array_elements(public.get_storefront_menu(t.id('sf_k'))) with ordinality c(x, n)));
select t.eq('a photo for each group', (select string_agg(coalesce(x->>'photo', '-'), ',' order by n) from jsonb_array_elements(t.got('first')::jsonb->'categories') with ordinality c(x, n)),
            (select string_agg(coalesce(jsonb_path_query_first(x, '$.items[*] ? (@.image_url != null)')->>'image_url', '-'), ',' order by n) from jsonb_array_elements(public.get_storefront_menu(t.id('sf_k'))) with ordinality c(x, n)));
select t.eq('brands of a shop, most items first', (select string_agg(b, ',') from jsonb_array_elements_text(t.got('first')::jsonb->'brands') b), (select string_agg(b, ',' order by n desc, b) from (
            select y->>'brand' as b, count(*) as n from jsonb_array_elements(public.get_storefront_menu(t.id('sf_k'))) x, jsonb_array_elements(x->'items') y where y->>'brand' is not null group by 1) z));
select t.eq('the shop has offers', t.got('first')::jsonb->>'has_offer', 'true'), t.eq('8 best offers on top', jsonb_array_length(t.got('first')::jsonb->'picks'), 8);
select t.eq('they are the biggest', (select min(round(((y->>'mrp')::numeric - (y->>'price')::numeric) / (y->>'mrp')::numeric * 100)) from jsonb_array_elements(t.got('first')::jsonb->'picks') y),
            (select min(p) from (select round(((y->>'mrp')::numeric - (y->>'price')::numeric) / (y->>'mrp')::numeric * 100) as p from jsonb_array_elements(public.get_storefront_menu(t.id('sf_k'))) x, jsonb_array_elements(x->'items') y
                                  where jsonb_array_length(y->'variants') = 0 and y->>'mrp' is not null and not (y->>'sold_out')::boolean order by 1 desc limit 8) z));
select t.eq('an item of a part is the item of the menu, without its empty fields', (select y from jsonb_array_elements(public.storefront_menu(t.id('sf_k'), 60, 1)->'categories') x, jsonb_array_elements(x->'items') y),
            (select jsonb_strip_nulls(y) from jsonb_array_elements(public.get_storefront_menu(t.id('sf_k'))) x, jsonb_array_elements(x->'items') y where y->>'id' = (t.got('all')::jsonb->>60)));
select t.eq('past the end', public.storefront_menu(t.id('sf_k'), 9999, 60)->'categories', '[]'::jsonb), t.eq('an odd size', cardinality(t.ids_of(public.storefront_menu(t.id('sf_k'), -5, 0)->'categories')), 1);
select t.eq('a hotel has no brand filter and no offers of its own', (public.storefront_menu(t.id('sf_h'))->'brands')::text || (public.storefront_menu(t.id('sf_h'))->'picks')::text, '[][]');
select t.eq('a draft stays closed', public.storefront_menu(t.id('sf_b')), '{"from": 0, "total": 0, "categories": []}'::jsonb), t.eq('its token opens it', (public.storefront_menu(t.id('sf_b'), 0, 60, 'abcdefabcdefabcdef')->>'total')::integer, 1);
-- only some products
select t.eq('three items', (select string_agg(i, ',' order by i) from unnest(t.ids_of(public.storefront_menu_items(t.id('sf_k'), array[t.id('rice'), (t.got('all')::jsonb->>5)::uuid, (t.got('all')::jsonb->>200)::uuid, t.id('bir')]))) i),
            (select string_agg(i, ',' order by i) from unnest(array[t.id('rice')::text, t.got('all')::jsonb->>5, t.got('all')::jsonb->>200]) i));
select t.eq('one item and 8 like it', (select jsonb_array_length(d) || ' ' || jsonb_array_length(d->0->'items') from public.storefront_menu_items(t.id('sf_k'), array[(t.got('all')::jsonb->>200)::uuid], 8) d), '1 9');
select t.eq('it is the same item', (select y from jsonb_array_elements(public.storefront_menu_items(t.id('sf_k'), array[(t.got('all')::jsonb->>200)::uuid], 8)) x, jsonb_array_elements(x->'items') y where y->>'id' = t.got('all')::jsonb->>200),
            (select jsonb_strip_nulls(y) from jsonb_array_elements(public.get_storefront_menu(t.id('sf_k'))) x, jsonb_array_elements(x->'items') y where y->>'id' = t.got('all')::jsonb->>200));
select t.eq('nothing asked', public.storefront_menu_items(t.id('sf_k'), '{}'), '[]'::jsonb), t.eq('items of a draft', public.storefront_menu_items(t.id('sf_b'), array[t.id('idli')]), '[]'::jsonb);
select t.fails('the helper is closed', $$select public.website_menu_build(null)$$, 'permission denied'), t.fails('the store helper is closed', $$select public.website_menu_store(null, null)$$, 'permission denied');

-- ======================= one call opens a website =======================
select t.put('open', public.storefront_open('sri-ram-kirana.sndmart.in')::text) is not null;
select t.eq('the same website', t.got('open')::jsonb->'site', public.get_storefront('sri-ram-kirana')), t.eq('the first part of the menu', t.got('open')::jsonb->'menu', public.storefront_menu(t.id('sf_k'))),
       t.eq('the offers', t.got('open')::jsonb->'extras', public.get_storefront_extras(t.id('sf_k'))), t.eq('wholesale prices', t.got('open')::jsonb->'bulk', public.get_storefront_bulk_prices(t.id('sf_k'))),
       t.eq('branches', t.got('open')::jsonb->'branches', public.get_storefront_branches(t.id('sf_k'))), t.eq('no Kannada', t.got('open')::jsonb->>'has_kn', 'false'), t.eq('no list for a big menu', t.got('open')::jsonb->'tr', 'null'::jsonb);
select t.eq('an unknown address', public.storefront_open('nobody.sndmart.in'), null::jsonb), t.eq('a draft', public.storefront_open('udupi-cafe'), null::jsonb);
reset role; select t.as_server(); update public.vendor_storefronts set status = 'live' where id = t.id('sf_b'); update public.products set name_kn = 'ಇಡ್ಲಿ' where id = t.id('idli'); update public.products set name_kn = 'ಅಕ್ಕಿ' where id = t.id('rice');
set local role anon; select set_config('request.jwt.claims', '{"role":"anon"}', true);
select t.eq('a small menu comes complete', (select (d->'menu'->>'total') || ' ' || (d->'menu' ? 'next') || ' ' || (d->>'has_kn') || ' ' || (d->'tr' = public.get_storefront_translations(t.id('sf_b'))) from public.storefront_open('udupi-cafe') d), '1 false true true');
select t.eq('a big one says that there is Kannada', (select (d->>'has_kn') || ' ' || (d->'tr')::text from public.storefront_open('sri-ram-kirana') d), 'true null');
-- nothing about a person: the same answer for a customer
set local role authenticated; select t.as_user('cust');
select t.eq('the same for everybody', public.storefront_open('sri-ram-kirana') = (public.storefront_open('sri-ram-kirana')), true);
select t.put('mine', public.storefront_open('udupi-cafe')::text) is not null;
set local role anon; select set_config('request.jwt.claims', '{"role":"anon"}', true);
select t.eq('a customer gets no other answer than a visitor', public.storefront_open('udupi-cafe'), t.got('mine')::jsonb);

-- ======================= tables: only when something changed =======================
reset role; select t.plan('sf_h', 'growth'); update public.products set stock_qty = 1000 where vendor_id = t.id('hotel');
set local role authenticated; select t.as_user('h_user');
select public.vendor_save_website('{"pickup_enabled":true}') is not null, public.vendor_add_tables(4) is not null, public.vendor_save_table_settings(true, true) is not null, public.vendor_save_table_rules('{"guest_check":true,"location_check":false,"auto_accept":false}') is not null;
select t.eq('everything, with a stamp', public.vendor_tables_live() - 'stamp', public.vendor_website_tables()), t.eq('asked again: the same', public.vendor_tables_live(t.stamp()), jsonb_build_object('same', true, 'stamp', t.stamp()));
select t.eq('an old stamp: everything', public.vendor_tables_live('old') ? 'tables', true);
select t.put('s', t.stamp()) is not null; select t.as_user('cust'); insert into t.ids select 'o1', t.at_table('Table 1', 'cash', 'naan', 2); select t.as_user('h_user'); select t.moved('a new order', t.got('s'));
select t.put('s', t.stamp()) is not null; select public.table_guest_here(t.id('o1')) is not null; select t.moved('the guest is here', t.got('s'));
select t.put('s', t.stamp()) is not null; select t.as_user('cust'); select public.storefront_table_call(t.id('sf_h'), t.code('Table 1'), 'water') is not null; select t.as_user('h_user'); select t.moved('a call', t.got('s'));
reset role; select t.put('s', md5('x')) is not null; set local role authenticated; select t.as_user('h_user');
select t.put('s', t.stamp()) is not null; reset role; update public.website_table_calls set times = 2; set local role authenticated; select t.as_user('h_user'); select t.moved('called again', t.got('s'));
select t.put('s', t.stamp()) is not null; reset role; update public.website_table_guests set pay_at = 'counter' where customer_id = t.id('cust'); set local role authenticated; select t.as_user('h_user'); select t.moved('the guest says how to pay', t.got('s'));
select t.put('s', t.stamp()) is not null; reset role; update public.website_table_guests set loc = 'far', away_m = 900 where customer_id = t.id('cust'); set local role authenticated; select t.as_user('h_user'); select t.moved('the guest is far away', t.got('s'));
select t.put('s', t.stamp()) is not null; select public.vendor_save_table(t.tid('Table 4'), 'Garden') is not null; select t.moved('a new name', t.got('s'));
select t.put('s', t.stamp()) is not null; select public.vendor_save_table_rules('{"guest_check":false}') is not null; select t.moved('a rule', t.got('s'));
select t.put('s', t.stamp()) is not null; reset role; insert into public.vendor_staff(vendor_id, user_id, name, phone, role, status) values (t.id('hotel'), t.id('s_user'), 'Kumar', '+919811122233', 'waiter', 'active'); set local role authenticated; select t.as_user('h_user'); select t.moved('a new waiter', t.got('s'));
select t.put('s', t.stamp()) is not null; reset role; update public.vendor_staff set duty_at = now(); set local role authenticated; select t.as_user('h_user'); select t.moved('the waiter starts work', t.got('s'));
select t.put('s', t.stamp()) is not null; reset role; insert into public.website_table_blocks(storefront_id, customer_id) values (t.id('sf_h'), t.id('cust2')); set local role authenticated; select t.as_user('h_user'); select t.moved('a blocked guest', t.got('s'));
select t.put('s', t.stamp()) is not null; reset role; select t.step('o1', 'preparing'); set local role authenticated; select t.as_user('h_user'); select t.moved('an order moves on', t.got('s'));
select t.eq('and then it is quiet', public.vendor_tables_live(t.stamp())->>'same', 'true');
select t.as_user('s_user');
select t.eq('a waiter: everything', public.staff_tables_live() - 'stamp', public.staff_tables()), t.eq('a waiter: the same', (public.staff_tables_live(public.staff_tables_live()->>'stamp'))->>'same', 'true');
select t.fails('a waiter has no orders screen', $$select public.staff_orders_live()$$, 'role cannot');
reset role; select t.plan('sf_h', 'pro'); update public.vendor_staff set role = 'manager'; set local role authenticated; select t.as_user('s_user');
select t.eq('staff orders: everything', public.staff_orders_live() - 'stamp', jsonb_build_object('orders', public.staff_list_orders(), 'calls', public.staff_table_calls())), t.eq('staff orders: the same', public.staff_orders_live(public.staff_orders_live()->>'stamp')->>'same', 'true');
select t.put('s', public.staff_orders_live()->>'stamp') is not null; reset role; select t.step('o1', 'ready'); set local role authenticated; select t.as_user('s_user');
select t.eq('staff orders: a change', public.staff_orders_live(t.got('s')) ? 'orders', true);
select t.put('s', public.staff_orders_live()->>'stamp') is not null; reset role; update public.website_table_calls set done_at = now(); set local role authenticated; select t.as_user('s_user');
select t.eq('staff orders: a call is done', public.staff_orders_live(t.got('s'))->'calls', '[]'::jsonb);
select t.as_user('cust');
select t.fails('a customer: no tables', $$select public.vendor_tables_live()$$, 'Vendor access'), t.fails('a customer: no staff tables', $$select public.staff_tables_live()$$, 'Staff access'), t.fails('a customer: no staff orders', $$select public.staff_orders_live()$$, 'Staff access'), t.fails('a customer: no pulse', $$select public.vendor_pulse()$$, 'Vendor access');
select t.fails('the stamp helper is closed', $$select public.vendor_orders_stamp(gen_random_uuid())$$, 'permission denied');
set local role anon;
select t.fails('not without a login: tables', $$select public.vendor_tables_live()$$, 'permission denied'), t.fails('not without a login: pulse', $$select public.vendor_pulse()$$, 'permission denied');
set local role authenticated; select t.as_user('b_user');
select t.eq('a hotel without tables', public.vendor_tables_live() - 'stamp', public.vendor_website_tables());

-- ======================= the pulse =======================
select t.as_user('h_user');
select t.put('p', public.vendor_pulse('phone-1')::text) is not null;
select t.eq('quiet', public.vendor_pulse('phone-1'), t.got('p')::jsonb), t.eq('this phone is active', t.got('p')::jsonb->>'active', 'true');
reset role; select t.app('a1', 'hotel', 'cash', 200, 30, 30); set local role authenticated; select t.as_user('h_user');
select t.eq('a new order', public.vendor_pulse('phone-1')->>'orders' <> t.got('p')::jsonb->>'orders', true), t.eq('no price request', public.vendor_pulse('phone-1')->>'quotes', t.got('p')::jsonb->>'quotes');
select t.put('p', public.vendor_pulse('phone-1')::text) is not null; reset role; update public.orders set payment_status = 'paid' where id = t.id('a1'); set local role authenticated; select t.as_user('h_user');
select t.eq('a payment', public.vendor_pulse('phone-1')->>'orders' <> t.got('p')::jsonb->>'orders', true);
reset role; select t.old('a1', 20); set local role authenticated; select t.as_user('h_user'); select t.put('p', public.vendor_pulse()::text) is not null; reset role; select t.step('a1', 'preparing'); set local role authenticated; select t.as_user('h_user');
select t.eq('an old order that is still open', public.vendor_pulse()->>'orders' <> t.got('p')::jsonb->>'orders', true);
select t.put('p', public.vendor_pulse()::text) is not null; reset role; select t.app('k1', 'kirana', 'cash', 90, 20, 5); set local role authenticated; select t.as_user('h_user');
select t.eq('not the orders of another shop', public.vendor_pulse(), t.got('p')::jsonb);
reset role; insert into public.store_quotes(city_id, customer_id, vendor_id, product_id, quantity, expires_at) values (t.id('city'), t.id('cust'), t.id('hotel'), t.id('tea'), 5, now() + interval '1 day'); set local role authenticated; select t.as_user('h_user');
select t.eq('a price request', public.vendor_pulse()->>'quotes' <> t.got('p')::jsonb->>'quotes', true);
select t.put('p', public.vendor_pulse()::text) is not null; reset role; update public.store_quotes set expires_at = now() - interval '1 minute'; set local role authenticated; select t.as_user('h_user');
select t.eq('its time is over', public.vendor_pulse()->>'quotes' <> t.got('p')::jsonb->>'quotes', true);
reset role; insert into public.vendor_fcm_tokens(vendor_id, fcm_token, vendor_type, is_active, device_id) values (t.id('hotel')::text, 'tok', 'hotel', true, 'phone-2'); set local role authenticated; select t.as_user('h_user');
select t.eq('another phone took over', (public.vendor_pulse('phone-1')->>'active') || ' ' || (public.vendor_pulse('phone-2')->>'active'), 'false true');

-- ======================= the list behind a dashboard =======================
reset role; select t.as_server();
select t.app('w' || g, 'hotel', case when g % 3 = 0 then 'upi' else 'cash' end, g, 0, 0) from generate_series(1, 150) g;
-- 150 orders over 300 days, always five at the same moment
set local session_replication_role = replica;
update public.orders o set created_at = now() - make_interval(days => 2 * ((x.g - 1) / 5)), payment_status = (case when x.g % 3 = 0 then 'paid' else 'pending' end)::public.payment_status, status = (case when x.g % 10 = 0 then 'cancelled' when x.g % 7 = 0 then 'confirmed' else 'delivered' end)::public.order_status from (select t.id('w' || g) as id, g from generate_series(1, 150) g) x where o.id = x.id;
set local session_replication_role = origin;
create or replace function t.walk(f text, q text default null) returns text[] language plpgsql as $$ declare d jsonb; v_at timestamptz; v_id uuid; r text[] := '{}'; n int := 0; begin
  loop
    d := public.vendor_order_dashboard_list('app', t.today() - 366, t.today(), f, q, v_at, v_id); n := n + 1;
    r := r || array(select x->>'id' from jsonb_array_elements(d->'rows') with ordinality y(x, i) order by i);
    exit when not (d->>'more')::boolean or n > 20;
    if jsonb_array_length(d->'rows') <> 30 then raise exception 'FAIL a page of %', jsonb_array_length(d->'rows'); end if;
    v_at := (d#>>'{rows,-1,at}')::timestamptz; v_id := (d#>>'{rows,-1,id}')::uuid;
  end loop; return r; end $$;
create or replace function t.want(cond text) returns text[] language plpgsql security definer as $$ declare r text[]; begin
  execute 'select array_agg(d.id::text order by d.created_at desc, d.id) from public.vendor_dashboard_orders(t.id(''hotel''), ''app'', now() - interval ''400 days'', now() + interval ''1 day'') d join public.orders o on o.id = d.id where ' || cond into r; return coalesce(r, '{}'); end $$;
grant execute on all functions in schema t to authenticated;
set local role authenticated; select t.as_user('h_user');
select t.eq('all pages, in order, nothing twice, nothing missing', t.walk('all'), t.want('true')), t.eq('more than five pages', cardinality(t.walk('all')) > 150, true);
select t.eq('only cash', t.walk('cash'), t.want('d.cash > 0')), t.eq('only UPI', t.walk('upi'), t.want('d.upi > 0')), t.eq('only cancelled', t.walk('cancelled'), t.want('d.closed')), t.eq('still to pay', t.walk('pending'), t.want('d.cash_due + d.upi_due > 0'));
select t.eq('a search', t.walk('all', (select order_number from public.orders where id = t.id('w149'))), array[t.id('w149')::text]), t.eq('a search without a hit', t.walk('all', 'zzzz'), '{}'::text[]);

-- ======================= the wallet =======================
reset role; select t.as_server();
insert into public.vendor_wallet_transactions(vendor_id, type, amount, created_at) select t.id('hotel2'), 'credit', 1, now() - make_interval(mins => g) from generate_series(1, 70) g;
set local role authenticated; select t.as_user('b_user');
select t.eq('the newest 50 entries', (select jsonb_array_length(d->'transactions') || ' ' || ((d#>>'{transactions,0,created_at}')::timestamptz = now() - interval '1 minute') || ' ' || (abs((d->>'balance')::numeric) = 70) from public.get_my_vendor_wallet() d), '50 true true');

-- ======================= the timer jobs =======================
reset role; select t.as_server();
create or replace function t.runs(p_job text) returns bigint language plpgsql as $$ declare a bigint; begin
  select count(*) into a from net.http_log; execute (select command from cron.job where jobname = p_job); return (select count(*) from net.http_log) - a; end $$;
do $$ begin
  if not exists (select 1 from cron.job where jobname = 'wa-outbox-dispatch') then raise notice 'the timer jobs are not on this database'; return; end if;
  update public.wa_notify_templates set enabled = true; delete from public.wa_outbox; delete from public.partner_cash_payments; 
  perform t.eq('no message waits: no call', t.runs('wa-outbox-dispatch'), 0::bigint), t.eq('no payment waits: no call', t.runs('partner-cash-sweep') + t.runs('helper-payments-sweep'), 0::bigint);
  insert into public.wa_outbox(kind, phone, body, status, run_after) values ('text', '919000000001', 'Hello', 'pending', now() - interval '1 second');
  perform t.eq('a message waits: one call', t.runs('wa-outbox-dispatch'), 1::bigint);
  update public.wa_outbox set run_after = now() + interval '1 hour';
  perform t.eq('a message for later: no call', t.runs('wa-outbox-dispatch'), 0::bigint);
end $$;
rollback;
