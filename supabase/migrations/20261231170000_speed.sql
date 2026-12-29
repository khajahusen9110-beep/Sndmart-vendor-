-- Faster vendor websites, QR table ordering and vendor app, with less work for the database.
--   1. The menu of a website is worked out in one go (not product by product) and can be sent in parts.
--   2. One call opens a website: before it were seven.
--   3. Phones that show the tables ask every few seconds, and only get the list when something changed.
--   4. The vendor app asks "did anything change?" with one small call, and loads orders only then.
--   5. The order lists go on from the last order (created_at, id) and look at a few days first, not at the whole year.
--   6. Three timer jobs call their server function only when there is work.
-- No order, price or money rule changes. Rollback: rollbacks/20261231170000_speed_rollback.sql
begin;

-- ---------------------------------------------------------------- 1. the menu
-- The sellable items of a website in the shop's own order, as categories. The price rules are the ones of website_unit_price and the stock rule is the one of
-- website_stock_limit, worked out for all items at once (the tests compare both).
--   p_from, p_size: the part to send (p_size null = everything). The first part of a small menu (up to 150 items) is always the whole menu.
--   p_ids: only these products, plus up to p_more others of the same category.
--   p_picks: products the home page shows on top; they come with the first part of a big menu.
create or replace function public.website_menu_build(st public.vendor_storefronts, p_from integer default 0, p_size integer default null, p_ids uuid[] default null, p_more integer default 0, p_picks uuid[] default null)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v public.vendors; v_shop boolean; v_ask boolean; v_off numeric; res jsonb;
begin
  select * into v from public.vendors where id = st.vendor_id;
  v_shop := public.website_vendor_kind(v) is not distinct from 'shop';
  v_ask := coalesce(st.whatsapp_phone, st.contact_phone) is not null;
  v_off := coalesce(st.website_discount_percent, 0);
  with p as materialized (
    select x.* from public.products x
     where x.vendor_id = st.vendor_id and x.is_active and x.is_available
       and (x.category_id is null or not (x.category_id = any (st.hidden_category_ids)))
       and (v_ask or public.website_item_problem(x) is null)
       and (p_ids is null or x.id = any (p_ids)
            or (p_more > 0 and exists (select 1 from public.products y where y.id = any (p_ids) and y.vendor_id = st.vendor_id and y.category_id is not distinct from x.category_id)))
  ), cp as materialized (
    select c.product_id, c.variant_id, c.is_available, c.price from public.product_channel_prices c join p on p.id = c.product_id where c.channel = 'website'
  ), va as (
    select pv.product_id, coalesce(bool_or(pv.is_available), false) as has_open,
           jsonb_agg(jsonb_build_object('id', pv.id, 'label', pv.label, 'price', w.price) order by pv.price, pv.label, pv.id) filter (where pv.is_available and w.price is not null) as list
      from public.product_variants pv join p on p.id = pv.product_id
      left join cp own on own.product_id = pv.product_id and own.variant_id = pv.id
      left join cp gone on gone.product_id = pv.product_id and gone.variant_id is null and gone.is_available = false
      cross join lateral (select case when own.product_id is not null and not own.is_available then null
                                      when own.product_id is null and gone.product_id is not null then null
                                      when own.price is not null then own.price
                                      when v_off > 0 then greatest(round(coalesce(pv.price, p.price) * (100 - v_off) / 100), 1)
                                      else coalesce(pv.price, p.price) end as price) w
     where pv.is_active group by pv.product_id
  ), s as (
    select p.*, coalesce(p.needs_quote, false) as ask, coalesce(va.list, '[]'::jsonb) as sizes, coalesce(va.has_open, false) as has_sizes,
           case when own.product_id is not null and not own.is_available then null
                when own.price is not null then own.price
                when v_off > 0 then greatest(round(p.price * (100 - v_off) / 100), 1)
                else p.price end as web_price,
           case when va.product_id is not null or not v_shop then null else greatest(floor(coalesce(p.stock_qty, 0)), 0) end as stock_left,
           greatest(coalesce(p.min_order_qty, 1), 1) as least_qty
      from p left join va on va.product_id = p.id left join cp own on own.product_id = p.id and own.variant_id is null
  ), n as materialized (
    select s.id, s.name, s.description, s.image_url, s.is_veg, s.food_type, s.is_featured, s.unit, s.is_customizable, s.custom_lead_hours, s.custom_allow_note, s.custom_allow_photo,
           s.custom_note_label, s.custom_required, s.custom_extra_charge, s.ask, s.sizes, s.web_price, s.stock_left, s.least_qty, s.mrp,
           case when lower(trim(s.brand)) <> 'sndmart' then nullif(trim(s.brand), '') end as brand,
           coalesce(s.stock_left < s.least_qty, false) as sold_out,
           case when not s.ask and jsonb_array_length(s.sizes) = 0 and s.web_price is not null and s.mrp > s.web_price then round((s.mrp - s.web_price) / s.mrp * 100) else 0 end as percent_off,
           c.id as cat_id, coalesce(c.name, 'Menu') as cat_name,
           row_number() over (order by coalesce(array_position(st.category_order, c.id), 100000), coalesce(c.sort_order, 9999), coalesce(c.name, 'Menu'), c.id,
                                       coalesce(s.stock_left < s.least_qty, false), s.name, s.id) as pos
      from s left join public.categories c on c.id = s.category_id
     where s.ask or (s.has_sizes and jsonb_array_length(s.sizes) > 0) or (not s.has_sizes and s.web_price is not null)
  ), lim as (
    select count(*)::integer as total, case when p_size is null or p_ids is not null or (coalesce(p_from, 0) = 0 and count(*) <= 150) then null else p_size end as size from n
  ), picks as (
    select x.id from (select n.id from n where n.id = any (p_picks)) x
    union
    select x.id from (select n.id from n where v_shop and n.percent_off >= 5 and not n.sold_out order by n.percent_off desc, n.pos limit 8) x
  ), want as materialized (
    select n.id, 'menu' as part from n, lim
     where p_ids is null and n.pos > coalesce(p_from, 0) and (lim.size is null or n.pos <= coalesce(p_from, 0) + lim.size)
    union all
    select x.id, 'menu' from (select n.id, n.id = any (p_ids) as asked, row_number() over (partition by n.cat_id, n.id = any (p_ids) order by n.pos) as r from n where p_ids is not null) x
     where x.asked or x.r <= p_more
    union all
    select picks.id, 'picks' from picks, lim where p_ids is null and coalesce(p_from, 0) = 0 and lim.size is not null
  ), j as (
    select w.part, n.pos, n.cat_id, jsonb_build_object('id', n.id, 'name', n.name, 'description', n.description, 'image_url', n.image_url,
             'is_veg', n.is_veg, 'food_type', n.food_type, 'price', case when not n.ask then n.web_price end, 'variants', case when n.ask then '[]'::jsonb else n.sizes end,
             'mrp', case when n.mrp > coalesce(n.web_price, 0) and not n.ask then n.mrp end,
             'ask_price', n.ask, 'offer', n.is_featured,
             'photos', case when cardinality(pd.photos) > 0 then to_jsonb(pd.photos) end, 'specs', case when jsonb_array_length(pd.specs) > 0 then pd.specs end,
             'lead_hours', case when coalesce(n.is_customizable, false) then coalesce(n.custom_lead_hours, 0) else 0 end,
             'unit', nullif(trim(n.unit), ''), 'brand', n.brand, 'min_qty', n.least_qty, 'sold_out', n.sold_out, 'max_qty', least(n.stock_left, 50),
             'custom', case when coalesce(n.is_customizable, false) and (coalesce(n.custom_allow_note, false) or coalesce(n.custom_allow_photo, false)) then
               jsonb_build_object('note_label', coalesce(nullif(trim(n.custom_note_label), ''), 'Message'), 'note', coalesce(n.custom_allow_note, false),
                                  'photo', coalesce(n.custom_allow_photo, false), 'required', coalesce(n.custom_required, false), 'extra_charge', coalesce(n.custom_extra_charge, 0)) end) as item
      from want w join n on n.id = w.id left join public.product_details pd on pd.product_id = n.id
  ), cat as (
    select n.cat_id, min(n.cat_name) as cat_name, min(n.pos) as pos, count(*) as items, (array_agg(n.image_url order by n.pos) filter (where n.image_url is not null))[1] as photo from n group by n.cat_id
  ), jc as (
    select j.cat_id, jsonb_agg(j.item order by j.pos) as items from j where j.part = 'menu' group by j.cat_id
  )
  select jsonb_build_object('total', lim.total, 'from', coalesce(p_from, 0),
           'next', case when lim.size is not null and coalesce(p_from, 0) + lim.size < lim.total then coalesce(p_from, 0) + lim.size end,
           'categories', coalesce((select jsonb_agg(jsonb_build_object('category_id', cat.cat_id, 'category', cat.cat_name, 'items', coalesce(jc.items, '[]'::jsonb))
                                                    -- the first part of a big menu names every category, also those whose items come later
                                                    || case when lim.size is not null and coalesce(p_from, 0) = 0 then jsonb_build_object('count', cat.items, 'photo', cat.photo) else '{}'::jsonb end order by cat.pos)
                                     from cat left join jc on jc.cat_id is not distinct from cat.cat_id
                                    where jc.items is not null or (lim.size is not null and coalesce(p_from, 0) = 0)), '[]'::jsonb))
         || case when lim.size is not null and coalesce(p_from, 0) = 0 then jsonb_build_object(
              'picks', coalesce((select jsonb_agg(j.item order by j.pos) from j where j.part = 'picks'), '[]'::jsonb),
              'has_offer', (select coalesce(bool_or(n.percent_off > 0), false) from n),
              'brands', case when v_shop then coalesce((select jsonb_agg(b.brand order by b.c desc, b.brand) from (
                            select n.brand, count(*) as c, count(*) over () as kinds from n where n.brand is not null group by n.brand order by 2 desc, 1 limit 15) b where b.kinds > 1), '[]'::jsonb) else '[]'::jsonb end)
            else '{}'::jsonb end
    into res from lim;
  return res;
end $$;
revoke all on function public.website_menu_build(public.vendor_storefronts, integer, integer, uuid[], integer, uuid[]) from public, anon, authenticated;
grant execute on function public.website_menu_build(public.vendor_storefronts, integer, integer, uuid[], integer, uuid[]) to service_role;

-- The website whose menu may be read: live or paused, or a draft with its secret preview token.
create or replace function public.website_menu_store(p_storefront_id uuid, p_preview_token text) returns public.vendor_storefronts
language sql stable security definer set search_path to '' as $$
  select * from public.vendor_storefronts where id = p_storefront_id
     and (status in ('live', 'paused') or (status = 'draft' and p_preview_token is not null and preview_token = p_preview_token))
$$;
revoke all on function public.website_menu_store(uuid, text) from public, anon, authenticated;
grant execute on function public.website_menu_store(uuid, text) to service_role;

-- The whole menu, as before (older pages still ask for it).
create or replace function public.get_storefront_menu(p_storefront_id uuid, p_preview_token text default null) returns jsonb
language plpgsql stable security definer set search_path to 'public' as $$
declare st public.vendor_storefronts := public.website_menu_store(p_storefront_id, p_preview_token);
begin
  if st.id is null then return '[]'::jsonb; end if;
  return public.website_menu_build(st)->'categories';
end $$;

-- The menu in parts. Empty fields are left out: a big menu gets a third smaller.
create or replace function public.storefront_menu(p_storefront_id uuid, p_from integer default 0, p_size integer default 60, p_preview_token text default null) returns jsonb
language plpgsql stable security definer set search_path to '' as $$
declare st public.vendor_storefronts := public.website_menu_store(p_storefront_id, p_preview_token); v_picks uuid[];
begin
  if st.id is null then return jsonb_build_object('total', 0, 'from', 0, 'categories', '[]'::jsonb); end if;
  if coalesce(p_from, 0) <= 0 then v_picks := public.website_design_picks(public.storefront_design(st, p_preview_token is not null and st.preview_token = p_preview_token)); end if;
  return jsonb_strip_nulls(public.website_menu_build(st, greatest(coalesce(p_from, 0), 0), least(greatest(coalesce(p_size, 60), 1), 5000), null, 0, v_picks));
end $$;

-- Only some products (a cart that comes back, a product page, the wishlist), with a few others of the same category when asked.
create or replace function public.storefront_menu_items(p_storefront_id uuid, p_ids uuid[], p_more integer default 0, p_preview_token text default null) returns jsonb
language plpgsql stable security definer set search_path to '' as $$
declare st public.vendor_storefronts := public.website_menu_store(p_storefront_id, p_preview_token);
begin
  if st.id is null or coalesce(cardinality(p_ids), 0) = 0 then return '[]'::jsonb; end if;
  return jsonb_strip_nulls(public.website_menu_build(st, 0, null, p_ids[1:100], least(greatest(coalesce(p_more, 0), 0), 12)))->'categories';
end $$;

-- The vendor's own choice of products for the top of the home page.
create or replace function public.website_design_picks(d jsonb) returns uuid[] language sql immutable set search_path to '' as $$
  select array(select x::uuid from jsonb_array_elements_text(case when jsonb_typeof(d->'featured_product_ids') = 'array' then d->'featured_product_ids' else '[]'::jsonb end) x
                where x ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' limit 40)
$$;
revoke all on function public.website_design_picks(jsonb) from public, anon, authenticated;
grant execute on function public.website_design_picks(jsonb) to service_role;

-- ---------------------------------------------------------------- 2. one call opens a website
-- Everything the first screen shows, the same for every visitor (nothing about a person is in it), so that it can be kept near the visitors for a short time.
create or replace function public.storefront_open(p_host text) returns jsonb
language plpgsql stable security definer set search_path to '' as $$
declare v_site jsonb := public.get_storefront(p_host); st public.vendor_storefronts; v_menu jsonb; v_tr jsonb;
begin
  if v_site is null then return null; end if;
  select * into st from public.vendor_storefronts where id = (v_site->>'id')::uuid;
  v_menu := jsonb_strip_nulls(public.website_menu_build(st, 0, 60, null, 0, public.website_design_picks(v_site->'design')));
  v_tr := public.get_storefront_translations(st.id);
  return jsonb_build_object('site', v_site, 'menu', v_menu,
    'extras', public.get_storefront_extras(st.id), 'bulk', public.get_storefront_bulk_prices(st.id), 'branches', public.get_storefront_branches(st.id),
    'offers_on', coalesce((public.get_storefront_offer_follow(st.id)->>'on')::boolean, false), 'ai_chat', public.get_storefront_ai_chat(st.id),
    -- the Kannada names of a big menu are only sent to people who read Kannada
    'has_kn', v_tr->'products' <> '{}'::jsonb or v_tr->'categories' <> '{}'::jsonb, 'tr', case when v_menu->'next' is null then v_tr end);
end $$;

revoke all on function public.storefront_menu(uuid, integer, integer, text), public.storefront_menu_items(uuid, uuid[], integer, text), public.storefront_open(text) from public;
grant execute on function public.storefront_menu(uuid, integer, integer, text), public.storefront_menu_items(uuid, uuid[], integer, text), public.storefront_open(text) to anon, authenticated, service_role;

-- ---------------------------------------------------------------- 3. tables
-- "Nobody here" orders of a table, without reading every order the table ever had
create index if not exists orders_table_fake on public.orders (table_id, created_at) where table_check = 'fake';

-- Changes when anything on the tables screen changes: a table, an open order, a call, a guest, the staff, the rules, a blocked guest, or the day of the PIN codes.
create or replace function public.website_tables_stamp(st public.vendor_storefronts) returns text
language sql stable security definer set search_path to '' as $$
  with t as materialized (select x.* from public.website_tables x where x.storefront_id = st.id)
  select md5(concat_ws('~',
    (select string_agg(t::text, '|' order by t.id) from t),
    (select string_agg(concat_ws(',', o.id, o.status, o.payment_status, o.table_check, o.updated_at), '|' order by o.id) from t cross join lateral public.website_table_open_orders(t.id) o),
    (select string_agg(c::text, '|' order by c.id) from public.website_table_calls c join t on t.id = c.table_id where c.done_at is null),
    (select string_agg(concat_ws(',', g.table_id, g.customer_id, g.pay_at, g.loc, g.away_m, g.risk::text), '|' order by g.table_id, g.customer_id) from public.website_table_guests g join t on t.id = g.table_id and t.visit = g.visit),
    (select string_agg(concat_ws(',', w.id, w.name, w.role, w.status, w.duty_at), '|' order by w.id) from public.vendor_staff w where w.vendor_id = st.vendor_id),
    (select s::text from public.website_table_settings s where s.storefront_id = st.id),
    (select string_agg(b.id::text, '|' order by b.id) from public.website_table_blocks b where b.storefront_id = st.id),
    ((now() at time zone 'Asia/Kolkata') - interval '5 hours')::date::text))
$$;
revoke all on function public.website_tables_stamp(public.vendor_storefronts) from public, anon, authenticated;
grant execute on function public.website_tables_stamp(public.vendor_storefronts) to service_role;

-- The tables screen of the owner and of the waiters: everything with a stamp; asked again with that stamp, only "same" while nothing changed.
create or replace function public.vendor_tables_live(p_stamp text default null) returns jsonb
language plpgsql stable security definer set search_path to '' as $$
declare vid uuid := public.current_vendor_id(); st public.vendor_storefronts; v_new text;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  select * into st from public.vendor_storefronts where vendor_id = vid;
  if st.id is null then return public.vendor_website_tables(); end if;
  v_new := public.website_tables_stamp(st);
  if v_new = p_stamp then return jsonb_build_object('same', true, 'stamp', v_new); end if;
  return public.vendor_website_tables() || jsonb_build_object('stamp', v_new);
end $$;
create or replace function public.staff_tables_live(p_stamp text default null) returns jsonb
language plpgsql stable security definer set search_path to '' as $$
declare s public.vendor_staff := public.staff_need('tables'); st public.vendor_storefronts; v_new text;
begin
  select * into st from public.vendor_storefronts where vendor_id = s.vendor_id;
  v_new := public.website_tables_stamp(st);
  if v_new = p_stamp then return jsonb_build_object('same', true, 'stamp', v_new); end if;
  return public.staff_tables() || jsonb_build_object('stamp', v_new);
end $$;

-- ---------------------------------------------------------------- 4. "did anything change?"
-- Changes when an order of the last days or an open order changes. Every update of an order sets updated_at (trigger orders_updated_at).
create or replace function public.vendor_orders_stamp(p_vendor uuid) returns text
language sql stable security definer set search_path to '' as $$
  select md5(coalesce(string_agg(concat_ws(',', x.id, x.status, x.payment_status, x.updated_at), '|' order by x.id), '')) from (
    select o.id, o.status, o.payment_status, o.updated_at from public.orders o where o.vendor_id = p_vendor and o.created_at > now() - interval '36 hours'
    union
    select o.id, o.status, o.payment_status, o.updated_at from public.orders o where o.vendor_id = p_vendor and o.status in ('pending', 'confirmed', 'preparing', 'ready', 'out_for_delivery')) x
$$;
revoke all on function public.vendor_orders_stamp(uuid) from public, anon, authenticated;
grant execute on function public.vendor_orders_stamp(uuid) to service_role;

-- The vendor app asks this every few seconds: is this phone still the active one, and did the orders or the price requests change?
create or replace function public.vendor_pulse(p_device_id text default null) returns jsonb
language plpgsql stable security definer set search_path to '' as $$
declare vid uuid := public.current_vendor_id();
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  return jsonb_build_object('active', p_device_id is null or public.is_my_vendor_device_active(p_device_id), 'orders', public.vendor_orders_stamp(vid),
    'quotes', (select md5(coalesce(string_agg(concat_ws(',', q.id, q.status, q.updated_at, q.status = 'requested' and q.expires_at < now(), q.status in ('quoted', 'accepted') and q.valid_until < now()), '|' order by q.id), ''))
                 from (select * from public.store_quotes x where x.vendor_id = vid order by x.created_at desc limit 100) q));
end $$;

-- The orders screen of the staff, with the calls from the tables, in one call.
create or replace function public.staff_orders_live(p_stamp text default null) returns jsonb
language plpgsql stable security definer set search_path to '' as $$
declare s public.vendor_staff := public.staff_need('orders'); v_calls jsonb := public.staff_table_calls(); v_new text;
begin
  v_new := md5(public.vendor_orders_stamp(s.vendor_id) || v_calls::text || (now() at time zone 'Asia/Kolkata')::date::text);
  if v_new = p_stamp then return jsonb_build_object('same', true, 'stamp', v_new); end if;
  return jsonb_build_object('stamp', v_new, 'orders', public.staff_list_orders(), 'calls', v_calls);
end $$;

revoke all on function public.vendor_tables_live(text), public.staff_tables_live(text), public.vendor_pulse(text), public.staff_orders_live(text) from public, anon;
grant execute on function public.vendor_tables_live(text), public.staff_tables_live(text), public.vendor_pulse(text), public.staff_orders_live(text) to authenticated, service_role;

-- The vendor app loads its wallet with every refresh of the Home screen: the last 50 entries, not every entry since the shop began (the Earnings screen pages through all).
create or replace function public.get_my_vendor_wallet() returns jsonb language sql stable security definer set search_path to 'public' as $$
  select jsonb_build_object(
    'vendor_id', v.id,
    'balance', public.vendor_wallet_balance(v.id),
    'rules', public.vendor_withdrawal_rules(v.id),
    'transactions', coalesce((select jsonb_agg(to_jsonb(t) order by t.created_at desc) from (
        select * from public.vendor_wallet_transactions x where x.vendor_id = v.id order by x.created_at desc limit 50) t), '[]'::jsonb))
  from public.vendors v where v.user_id = auth.uid();
$$;

-- ---------------------------------------------------------------- 5. the list behind an order dashboard
-- Goes on after the last order that was shown (p_before_at, p_before_id) instead of counting past all earlier ones, and looks at a few days first.
drop function if exists public.vendor_order_dashboard_list(text, date, date, text, text, integer);
create or replace function public.vendor_order_dashboard_list(p_kind text, p_from date, p_to date, p_filter text default 'all', p_search text default null, p_before_at timestamptz default null, p_before_id uuid default null) returns jsonb
language plpgsql stable security definer set search_path to '' as $$
declare vid uuid := public.current_vendor_id(); v_from timestamptz; v_to timestamptz; v_start timestamptz; v_step interval := interval '2 days'; v_ids uuid[]; v_min timestamptz;
  q text := lower(left(btrim(coalesce(p_search, '')), 40)); f text := coalesce(p_filter, 'all'); v_rows jsonb;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  if coalesce(p_kind, '') not in ('table', 'website', 'app') then raise exception 'Invalid dashboard'; end if;
  if f not in ('all', 'pending', 'cash', 'upi', 'cancelled') then raise exception 'Invalid filter'; end if;
  if p_from is null or p_to is null or p_to < p_from then raise exception 'Choose correct dates.'; end if;
  if p_to - p_from > 366 then raise exception 'Choose up to 1 year at a time.'; end if;
  v_from := p_from::timestamp at time zone 'Asia/Kolkata'; v_to := (p_to + 1)::timestamp at time zone 'Asia/Kolkata';
  if p_before_at is not null then v_to := least(v_to, p_before_at + interval '1 microsecond'); end if;
  q := ltrim(q, '#');
  -- the newest 31 that fit: first the last 2 days, then 4 times as many each time
  v_start := least(v_to, now() + interval '1 day');
  loop
    v_start := greatest(v_from, v_start - v_step);
    select array_agg(r.id), min(r.created_at) into v_ids, v_min from (
      select d.id, d.created_at from public.vendor_dashboard_orders(vid, p_kind, v_start, v_to) d join public.orders o on o.id = d.id left join public.profiles p on p.id = o.customer_id
       where case f when 'pending' then d.cash_due + d.upi_due > 0 when 'cash' then d.cash > 0 when 'upi' then d.upi > 0 when 'cancelled' then d.closed else true end
         and (q = '' or position(q in lower(coalesce(o.order_number, ''))) > 0 or position(q in lower(coalesce(p.full_name, ''))) > 0 or position(q in lower(coalesce(o.table_name, ''))) > 0)
         and (p_before_at is null or d.created_at < p_before_at or (d.created_at = p_before_at and d.id > coalesce(p_before_id, 'ffffffff-ffff-ffff-ffff-ffffffffffff'::uuid)))
       order by d.created_at desc, d.id limit 31) r;
    exit when coalesce(cardinality(v_ids), 0) >= 31 or v_start <= v_from;
    v_step := v_step * 4;
  end loop;
  select coalesce(jsonb_agg(r.j order by r.at desc, r.id), '[]'::jsonb) into v_rows from (
    select d.id, d.created_at as at, jsonb_build_object(
        'id', o.id, 'number', o.order_number, 'at', o.created_at, 'status', d.status, 'pay', d.pay, 'upi', d.upi, 'cash', d.cash, 'cash_due', d.cash_due, 'upi_due', d.upi_due, 'rider', d.by_rider,
        'table', o.table_name, 'way', case when o.table_name is not null then 'table' when o.fulfilment = 'pickup' then 'pickup' when o.delivery_by = 'vendor' then 'own' else 'sndmart' end,
        'customer', coalesce(nullif(btrim(p.full_name), ''), 'Customer'),
        'subtotal', coalesce(o.subtotal, 0), 'discount', coalesce(o.discount_amount, 0), 'promo', coalesce(o.promo_discount, 0), 'wallet', coalesce(o.wallet_used_amount, 0), 'delivery_fee', coalesce(o.delivery_fee, 0), 'fees', coalesce(o.handling_fee, 0) + coalesce(o.platform_fee, 0),
        'total', coalesce(case when o.advance_state = 'awaiting' then o.advance_total end, o.total_amount, 0),
        'commission', coalesce(o.commission_amount, 0), 'delivery_charge', case when o.channel = 'website' then coalesce(o.vendor_delivery_charge, 0) else 0 end, 'earning', d.earning,
        'confirmed_at', o.confirmed_at, 'delivered_at', o.delivered_at, 'cancelled_at', o.cancelled_at, 'scheduled_for', o.scheduled_for,
        'paid_at', (select y.paid_at from public.payments y where y.order_id = o.id and d.upi > 0 order by y.paid_at desc nulls last limit 1),
        'payment_ref', case when p_kind <> 'app' then (select y.transaction_id from public.payments y where y.order_id = o.id and d.upi > 0 order by y.paid_at desc nulls last limit 1) end,
        'note', nullif(btrim(coalesce(o.cooking_instructions, o.notes, '')), ''),
        -- who closed the bill, or why the order was cancelled
        'last_step', case when o.table_name is not null or d.closed then (select left(h.note, 200) from public.order_status_history h where h.order_id = o.id and coalesce(h.note, '') not in ('', 'Order created', 'Automatic status event') order by h.created_at desc, h.id limit 1) end,
        'bill_no', case when o.channel = 'website' then (select i.invoice_no from public.website_invoices i where i.order_id = o.id) end,
        'refund', (select r.refund_amount from public.website_return_requests r where r.order_id = o.id and r.status = 'refunded' order by r.refunded_at desc nulls last limit 1),
        'items', coalesce((select jsonb_agg(jsonb_build_object('name', i.product_name, 'size', nullif(i.variant_label, ''), 'qty', i.quantity, 'price', i.unit_price, 'total', i.total_price,
                    'removed', coalesce(i.item_status = 'rejected', false)) order by i.created_at, i.product_name) from public.order_items i where i.order_id = o.id), '[]'::jsonb)) as j
      from public.vendor_dashboard_orders(vid, p_kind, v_min, v_to) d join public.orders o on o.id = d.id left join public.profiles p on p.id = o.customer_id
     where d.id = any (v_ids)) r;
  return jsonb_build_object('rows', case when jsonb_array_length(v_rows) > 30 then v_rows - 30 else v_rows end, 'more', jsonb_array_length(v_rows) > 30);
end $$;
revoke all on function public.vendor_order_dashboard_list(text, date, date, text, text, timestamptz, uuid) from public, anon;
grant execute on function public.vendor_order_dashboard_list(text, date, date, text, text, timestamptz, uuid) to authenticated, service_role;

-- ---------------------------------------------------------------- 6. timer jobs that call a server function: only when there is work
do $$ declare j record; begin
  for j in select c.jobname, c.schedule, c.command, w.rule from cron.job c join (values
      ('wa-outbox-dispatch', $r$exists (select 1 from public.wa_outbox where status = 'pending' and run_after <= now())
   or (extract(minute from now())::integer % 5 = 0 and exists (select 1 from public.wa_notify_templates where not enabled))$r$),
      ('partner-cash-sweep', $r$exists (select 1 from public.partner_cash_pay_pending())$r$),
      ('helper-payments-sweep', $r$exists (select 1 from public.helper_pending_payments()) or exists (select 1 from public.helper_refunds_due())
   or exists (select 1 from public.helper_pending_extension_payments()) or exists (select 1 from public.helper_extension_refunds_due())$r$)) w(name, rule) on w.name = c.jobname
   where position('/* only when there is work */' in c.command) = 0 and c.command ilike '%net.http_post%'
  loop
    perform cron.schedule(j.jobname, j.schedule, rtrim(j.command, E' \n;') || E'\n where /* only when there is work */ ' || j.rule);
  end loop;
end $$;

commit;
