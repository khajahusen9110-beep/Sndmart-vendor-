-- Vendor advanced features, phase 3: more AI for the vendor (product texts, Google search text, social posts, growth tips,
-- price tips) and an AI helper that answers customers' questions on the website.
-- Every AI answer for the vendor is one AI use (the month's uses first, then bought credits), as before.
-- Customer questions are not taken from the vendor's uses: each plan gets a number of answers per day.
-- The website-ai edge function calls these; nothing here calls the AI itself.
begin;

-- ---------------------------------------------------------------- 1. uses: a tip list is one use too
alter table public.website_ai_uses drop constraint if exists website_ai_uses_kind_check;
alter table public.website_ai_uses add constraint website_ai_uses_kind_check check (kind in ('write', 'design', 'insights', 'photo'));

create or replace function public.website_ai_take(p_user_id uuid, p_kind text)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare st public.vendor_storefronts; v_back integer; v_left jsonb; v_source text; v_id uuid;
begin
  if p_kind not in ('write', 'design', 'insights', 'photo') then raise exception 'INVALID_REQUEST'; end if;
  st := public.website_payment_storefront(p_user_id);
  perform 1 from public.vendor_storefronts where id = st.id for update;
  -- a use whose answer never came (the function was stopped) goes back
  with lost as (update public.website_ai_uses set status = 'returned' where storefront_id = st.id and status = 'open' and created_at < now() - interval '10 minutes' returning source)
  select count(*) filter (where source = 'credits') into v_back from lost;
  update public.vendor_storefronts set ai_credits = ai_credits + v_back where id = st.id returning * into st;
  v_left := public.website_ai_left(st);
  v_source := case when (v_left->>'month_left')::integer > 0 then 'month' when st.ai_credits > 0 then 'credits' end;
  if v_source is null then return v_left || jsonb_build_object('ok', false); end if;
  if v_source = 'credits' then update public.vendor_storefronts set ai_credits = ai_credits - 1 where id = st.id; end if;
  insert into public.website_ai_uses(storefront_id, kind, source) values (st.id, p_kind, v_source) returning id into v_id;
  select * into st from public.vendor_storefronts where id = st.id;
  return public.website_ai_left(st) || jsonb_build_object('ok', true, 'use_id', v_id, 'from', v_source);
end $$;
revoke all on function public.website_ai_take(uuid, text) from public, anon, authenticated;
grant execute on function public.website_ai_take(uuid, text) to service_role;

-- the edge function asks before a use is taken: is this AI tool in the vendor's plan?
create or replace function public.website_ai_need(p_user_id uuid, p_key text)
returns void language plpgsql stable security definer set search_path to '' as $$
begin
  perform public.website_need_feature(public.website_payment_storefront(p_user_id), p_key);
end $$;
revoke all on function public.website_ai_need(uuid, text) from public, anon, authenticated;
grant execute on function public.website_ai_need(uuid, text) to service_role;

-- ---------------------------------------------------------------- 2. what the AI may know
-- one product of this vendor (for its description or a post about it)
create or replace function public.website_ai_product_facts(p_user_id uuid, p_product_id uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare st public.vendor_storefronts; p public.products;
begin
  st := public.website_payment_storefront(p_user_id);
  select * into p from public.products where id = p_product_id and vendor_id = st.vendor_id and is_active;
  if p.id is null then raise exception 'NO_PRODUCT'; end if;
  return jsonb_build_object('name', p.name, 'category', (select c.name from public.categories c where c.id = p.category_id),
    'price', p.price, 'mrp', p.mrp, 'unit', p.unit, 'veg', p.is_veg, 'description', left(p.description, 600),
    'sizes', coalesce((select jsonb_agg(jsonb_build_object('label', v.label, 'price', v.price) order by v.price) from public.product_variants v
                        where v.product_id = p.id and v.is_active), '[]'::jsonb),
    'made_to_order', coalesce(p.is_customizable, false), 'image_url', p.image_url);
end $$;
revoke all on function public.website_ai_product_facts(uuid, uuid) from public, anon, authenticated;
grant execute on function public.website_ai_product_facts(uuid, uuid) to service_role;

-- the vendor's own numbers of the last 30 days (both app and website orders), for growth tips and price tips
create or replace function public.website_ai_business_facts(p_user_id uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare st public.vendor_storefronts; v_from timestamptz := now() - interval '30 days';
begin
  st := public.website_payment_storefront(p_user_id);
  return (
    with o as (select * from public.orders x where x.vendor_id = st.vendor_id and x.created_at >= v_from),
    d as (select * from o where o.status = 'delivered'),
    sold as (
      select oi.product_id, sum(oi.quantity) as qty, sum(oi.total_price) as revenue
        from public.order_items oi join d on d.id = oi.order_id group by oi.product_id),
    buyers as (select d.customer_id, count(*) as n from d where d.customer_id is not null group by d.customer_id)
    select jsonb_build_object(
      'days', 30,
      'orders', (select count(*) from d),
      'website_orders', (select count(*) from d where d.channel = 'website'),
      'cancelled', (select count(*) from o where o.status in ('cancelled', 'rejected')),
      'sales', (select coalesce(sum(subtotal), 0) from d),
      'average_order', (select coalesce(round(avg(subtotal)), 0) from d),
      'customers', (select count(*) from buyers),
      'repeat_customers', (select count(*) from buyers where n >= 2),
      'busiest_hour', (select extract(hour from created_at at time zone 'Asia/Kolkata')::int from d group by 1 order by count(*) desc limit 1),
      'busiest_day', (select trim(to_char(created_at at time zone 'Asia/Kolkata', 'Day')) from d group by 1 order by count(*) desc limit 1),
      'products', coalesce((select jsonb_agg(jsonb_build_object('name', p.name, 'price', p.price, 'mrp', p.mrp, 'cost', t.cost_price,
                                                                'sold', coalesce(s.qty, 0), 'revenue', coalesce(s.revenue, 0)) order by coalesce(s.revenue, 0) desc, p.name)
                              from (select * from public.products x where x.vendor_id = st.vendor_id and x.is_active order by x.is_featured desc nulls last, x.name limit 60) p
                              left join sold s on s.product_id = p.id left join public.vendor_product_tax t on t.product_id = p.id), '[]'::jsonb),
      'low_stock', (select count(*) from public.products p where p.vendor_id = st.vendor_id and p.is_active and coalesce(p.low_stock_threshold, 0) > 0
                      and coalesce(p.stock_qty, p.stock_quantity, 0) <= p.low_stock_threshold),
      'rating', (select jsonb_build_object('avg', round(avg(r.rating), 1), 'count', count(*)) from public.website_reviews r where r.storefront_id = st.id and not r.hidden having count(*) > 0),
      'low_ratings_30_days', (select count(*) from public.website_reviews r where r.storefront_id = st.id and r.rating <= 2 and r.created_at >= v_from),
      'left_carts_7_days', (select count(*) from public.website_saved_carts c where c.storefront_id = st.id and c.updated_at >= now() - interval '7 days'),
      'website', jsonb_build_object('live', st.status = 'live', 'plan', public.website_tier(st), 'has_about', coalesce(st.about, '') <> '',
                                    'has_seo', coalesce(st.seo_title, '') <> '', 'own_domain', st.domain_verified is true,
                                    'pickup', st.pickup_enabled, 'delivery', st.delivery_enabled, 'min_order', st.min_order_amount),
      'offers', jsonb_build_object('coupons', jsonb_array_length(public.website_public_offers(st.id)),
                                   'flash_sales', (select count(*) from public.website_live_flash_sales(st)),
                                   'buy_x_get_y', (select count(*) from public.website_live_bundles(st)),
                                   'loyalty', (select m.loyalty_enabled from public.website_marketing m where m.storefront_id = st.id),
                                   'referral', (select m.referral_enabled from public.website_marketing m where m.storefront_id = st.id)),
      'tools_in_plan', (select to_jsonb(t.features) from public.website_plan_tiers t where t.tier = public.website_tier(st)))
  );
end $$;
revoke all on function public.website_ai_business_facts(uuid) from public, anon, authenticated;
grant execute on function public.website_ai_business_facts(uuid) to service_role;

-- the vendor keeps an AI photo (uploaded by the app to its own folder) as the product's photo
create or replace function public.vendor_set_product_image(p_product_id uuid, p_url text)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare vid uuid := public.current_vendor_id();
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  if p_url is null or p_url !~ ('^https://[a-z0-9.-]+/storage/v1/object/public/restaurant-images/' || vid::text || '/[A-Za-z0-9._-]+$') then
    raise exception 'Photo aapke folder ki nahi hai.';
  end if;
  update public.products set image_url = p_url, updated_at = now() where id = p_product_id and vendor_id = vid;
  if not found then raise exception 'Product nahi mila.'; end if;
  return jsonb_build_object('id', p_product_id, 'image_url', p_url);
end $$;
revoke all on function public.vendor_set_product_image(uuid, text) from public, anon, authenticated;
grant execute on function public.vendor_set_product_image(uuid, text) to authenticated;

-- the vendor keeps an AI text as a product's description
create or replace function public.vendor_set_product_description(p_product_id uuid, p_text text)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare vid uuid := public.current_vendor_id(); v_text text := nullif(btrim(regexp_replace(coalesce(p_text, ''), '[<>]', '', 'g')), '');
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  if length(v_text) > 1000 then raise exception 'Description 1000 akshar tak.'; end if;
  update public.products set description = v_text, updated_at = now() where id = p_product_id and vendor_id = vid;
  if not found then raise exception 'Product nahi mila.'; end if;
  return jsonb_build_object('id', p_product_id, 'description', v_text);
end $$;
revoke all on function public.vendor_set_product_description(uuid, text) from public, anon, authenticated;
grant execute on function public.vendor_set_product_description(uuid, text) to authenticated;

-- ---------------------------------------------------------------- 3. AI helper for customers on the website
alter table public.vendor_storefronts add column if not exists ai_chat_on boolean not null default false;
-- answers per website per day on the Growth plan; Pro gets 3 times, Enterprise 10 times
alter table public.website_channel_settings add column if not exists ai_chat_daily integer not null default 50 check (ai_chat_daily between 0 and 5000);

create table if not exists public.website_ai_chats (
  id uuid primary key default gen_random_uuid(),
  storefront_id uuid not null references public.vendor_storefronts(id) on delete cascade,
  status text not null default 'open' check (status in ('open', 'done')),
  created_at timestamptz not null default now()
);
create index if not exists website_ai_chats_storefront_idx on public.website_ai_chats(storefront_id, created_at desc);
alter table public.website_ai_chats enable row level security;
revoke all on public.website_ai_chats from anon, authenticated;

insert into public.api_guard_config(endpoint, enabled, per_subject_cooldown_seconds, per_subject_hourly, per_subject_daily, global_hourly, global_daily, est_cost_paise, blocked_message, note)
values ('website_ai_chat', true, 2, 30, 80, 2000, 15000, 5, 'Abhi bahut saare sawal aa rahe hain. Thodi der baad poochhein.', 'AI helper on vendor websites (Gemini). Subject = customer IP.')
on conflict (endpoint) do nothing;

create or replace function public.website_ai_chat_limit(st public.vendor_storefronts)
returns integer language sql stable security definer set search_path to '' as $$
  select case when not public.website_has_feature(st, 'ai_chatbot') then 0
              else coalesce((public.website_settings((select v.city_id from public.vendors v where v.id = st.vendor_id))).ai_chat_daily, 50)
                   * case public.website_tier(st) when 'enterprise' then 10 when 'pro' then 3 else 1 end end
$$;
revoke all on function public.website_ai_chat_limit(public.vendor_storefronts) from public, anon, authenticated;

-- answers given today (India day); a question whose answer failed is not counted
create or replace function public.website_ai_chat_used(st public.vendor_storefronts)
returns integer language sql stable security definer set search_path to '' as $$
  select count(*)::integer from public.website_ai_chats c where c.storefront_id = st.id
     and c.created_at >= date_trunc('day', now() at time zone 'Asia/Kolkata') at time zone 'Asia/Kolkata'
$$;
revoke all on function public.website_ai_chat_used(public.vendor_storefronts) from public, anon, authenticated;

-- the website shows the helper only when this is true
create or replace function public.get_storefront_ai_chat(p_storefront_id uuid)
returns boolean language sql stable security definer set search_path to '' as $$
  select coalesce((select st.ai_chat_on and st.status = 'live' and public.website_ai_chat_limit(st) > 0
                     from public.vendor_storefronts st where st.id = p_storefront_id), false)
$$;
revoke all on function public.get_storefront_ai_chat(uuid) from public;
grant execute on function public.get_storefront_ai_chat(uuid) to anon, authenticated, service_role;

-- only the edge function: counts one answer and gives the facts a customer may see on the website anyway
create or replace function public.website_ai_chat_start(p_storefront_id uuid)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare st public.vendor_storefronts; v public.vendors; v_id uuid; v_kind text;
begin
  select * into st from public.vendor_storefronts where id = p_storefront_id for update;
  if st.id is null or st.status <> 'live' or not st.ai_chat_on or public.website_ai_chat_limit(st) = 0 then return jsonb_build_object('ok', false, 'why', 'off'); end if;
  delete from public.website_ai_chats c where c.storefront_id = st.id and c.created_at < now() - interval '3 days';
  if public.website_ai_chat_used(st) >= public.website_ai_chat_limit(st) then return jsonb_build_object('ok', false, 'why', 'limit'); end if;
  insert into public.website_ai_chats(storefront_id) values (st.id) returning id into v_id;
  select * into v from public.vendors where id = st.vendor_id;
  v_kind := coalesce(public.website_vendor_kind(v), 'hotel');
  return jsonb_build_object('ok', true, 'chat_id', v_id, 'facts', jsonb_build_object(
    'name', v.name, 'kind', v_kind, 'category', (select c.name from public.store_categories c where c.id = v.store_category_id),
    'address', left(v.address, 160), 'city', (select c.name from public.cities c where c.id = v.city_id),
    'phone', st.contact_phone, 'whatsapp', st.whatsapp_phone, 'tagline', st.tagline, 'about', left(st.about, 600),
    'open_time', coalesce(st.website_open_time::text, v.opening_time::text), 'close_time', coalesce(st.website_close_time::text, v.closing_time::text),
    'open_now', v.is_open, 'delivery', st.delivery_enabled, 'pickup', st.pickup_enabled, 'pickup_note', st.pickup_note,
    'delivery_fee', jsonb_build_object('mode', st.customer_delivery_fee_mode, 'fee', st.customer_delivery_fee, 'free_above', st.free_delivery_above),
    'min_order', st.min_order_amount, 'cash', st.accept_cash, 'upi', st.accept_upi,
    'offers', public.website_public_offers(st.id),
    'flash_sales', coalesce((select jsonb_agg(jsonb_build_object('title', f.title, 'percent', f.percent)) from public.website_live_flash_sales(st) f), '[]'::jsonb),
    'buy_x_get_y', coalesce((select jsonb_agg(jsonb_build_object('title', b.title, 'buy', b.buy_qty, 'get', b.get_qty)) from public.website_live_bundles(st) b), '[]'::jsonb),
    'items', coalesce((select jsonb_agg(jsonb_build_object('name', p.name, 'price', p.price, 'unit', p.unit, 'veg', p.is_veg, 'available', p.is_available,
                                                           'category', p.cat, 'sizes', p.sizes))
                         from (select x.name, x.price, x.unit, x.is_veg, x.is_available, c.name as cat,
                                      (select jsonb_agg(pv.label || ' Rs ' || trim_scale(pv.price)) from public.product_variants pv where pv.product_id = x.id and pv.is_active) as sizes
                                 from public.products x left join public.categories c on c.id = x.category_id
                                where x.vendor_id = v.id and x.is_active and not (x.category_id = any (coalesce(st.hidden_category_ids, '{}'::uuid[])))
                                order by x.is_featured desc nulls last, x.name limit 120) p), '[]'::jsonb),
    'returns', 'A customer can ask for a return from the order page within 48 hours of delivery; the shop decides.',
    'track', 'Customers see their orders and their status on the My orders page of this website.'));
end $$;
revoke all on function public.website_ai_chat_start(uuid) from public, anon, authenticated;
grant execute on function public.website_ai_chat_start(uuid) to service_role;

-- the answer came (done) or not: then it is not counted
create or replace function public.website_ai_chat_finish(p_chat_id uuid, p_ok boolean)
returns void language sql security definer set search_path to '' as $$
  update public.website_ai_chats set status = 'done' where id = p_chat_id and p_ok;
  delete from public.website_ai_chats where id = p_chat_id and not p_ok;
$$;
revoke all on function public.website_ai_chat_finish(uuid, boolean) from public, anon, authenticated;
grant execute on function public.website_ai_chat_finish(uuid, boolean) to service_role;

create or replace function public.vendor_get_ai_tools()
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare vid uuid := public.current_vendor_id(); st public.vendor_storefronts;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  select * into st from public.vendor_storefronts where vendor_id = vid;
  if st.id is null then raise exception 'Pehle website banayein.'; end if;
  return jsonb_build_object('allowed', public.website_has_feature(st, 'ai_chatbot'), 'on', st.ai_chat_on,
    'daily_limit', public.website_ai_chat_limit(st), 'used_today', public.website_ai_chat_used(st),
    'plan_name', public.website_feature_tier_name('ai_chatbot'),
    -- the AI tools for the vendor (product texts, posts, tips) and the products to pick from
    'tools_allowed', public.website_has_feature(st, 'ai_advanced'), 'photos_allowed', public.website_has_feature(st, 'ai_photos'), 'tools_plan_name', public.website_feature_tier_name('ai_advanced'),
    'products', coalesce((select jsonb_agg(jsonb_build_object('id', p.id, 'name', p.name, 'has_description', coalesce(p.description, '') <> '', 'has_photo', coalesce(p.image_url, '') <> '') order by p.name)
                            from (select * from public.products x where x.vendor_id = vid and x.is_active order by x.name limit 400) p), '[]'::jsonb));
end $$;
revoke all on function public.vendor_get_ai_tools() from public, anon, authenticated;
grant execute on function public.vendor_get_ai_tools() to authenticated;

create or replace function public.vendor_set_ai_chat(p_on boolean)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare vid uuid := public.current_vendor_id(); st public.vendor_storefronts;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  select * into st from public.vendor_storefronts where vendor_id = vid;
  if st.id is null then raise exception 'Pehle website banayein.'; end if;
  if p_on then perform public.website_need_feature(st, 'ai_chatbot'); end if;
  update public.vendor_storefronts set ai_chat_on = coalesce(p_on, false), updated_at = now() where id = st.id;
  return public.vendor_get_ai_tools();
end $$;
revoke all on function public.vendor_set_ai_chat(boolean) from public, anon, authenticated;
grant execute on function public.vendor_set_ai_chat(boolean) to authenticated;

commit;
