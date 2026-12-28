-- Vendor advanced features, phase 4: wholesale rates (B2B), a product feed for Google Shopping, and API keys for the vendor's own software.
--   wholesale rates  plan feature b2b_pricing  (Enterprise): buy 10 or more, pay less per piece; the website checkout uses it
--   product feed     plan feature integrations (Pro):        a public list of the website's products in Google's format
--   API keys         plan feature api_access   (Enterprise): the vendor's own software reads orders and products (read only)
begin;

-- ---------------------------------------------------------------- 1. wholesale rates
create table if not exists public.website_bulk_prices (
  product_id uuid primary key references public.products(id) on delete cascade,
  storefront_id uuid not null references public.vendor_storefronts(id) on delete cascade,
  -- [{min_qty, price}], lowest quantity first; the price is for one piece
  tiers jsonb not null,
  updated_at timestamptz not null default now()
);
create index if not exists website_bulk_prices_storefront_idx on public.website_bulk_prices(storefront_id);
alter table public.website_bulk_prices enable row level security;
revoke all on public.website_bulk_prices from anon, authenticated;

-- the price of one piece at this quantity, when a wholesale rate applies (null otherwise)
create or replace function public.website_bulk_unit(st public.vendor_storefronts, p_product_id uuid, p_qty numeric)
returns numeric language sql stable security definer set search_path to '' as $$
  select (select (t->>'price')::numeric from jsonb_array_elements(b.tiers) t where (t->>'min_qty')::numeric <= p_qty order by (t->>'min_qty')::numeric desc limit 1)
    from public.website_bulk_prices b
   where b.product_id = p_product_id and b.storefront_id = st.id and public.website_has_feature(st, 'b2b_pricing')
$$;
revoke all on function public.website_bulk_unit(public.vendor_storefronts, uuid, numeric) from public, anon, authenticated;

-- each line takes its best offer: flash sale, buy X get Y, or the wholesale rate (sizes have no wholesale rate)
create or replace function public.website_offer_discount(st public.vendor_storefronts, p_lines jsonb)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare l jsonb; v_pid uuid; v_qty numeric; v_unit numeric; v_flash numeric; v_flash_title text; v_free numeric; v_bundle_title text; v_total numeric := 0;
        v_bulk numeric; v_bulk_unit numeric; v_out jsonb := '[]'::jsonb; f record; b record;
begin
  for l in select * from jsonb_array_elements(coalesce(p_lines, '[]'::jsonb)) loop
    v_pid := (l->>'product_id')::uuid; v_qty := coalesce((l->>'quantity')::numeric, 0); v_unit := coalesce((l->>'unit_price')::numeric, 0);
    v_flash := 0; v_flash_title := null; v_free := 0; v_bundle_title := null; v_bulk := 0;
    for f in select * from public.website_live_flash_sales(st) x where cardinality(x.product_ids) = 0 or v_pid = any (x.product_ids) loop
      if round(v_qty * v_unit * f.percent / 100, 2) > v_flash then v_flash := round(v_qty * v_unit * f.percent / 100, 2); v_flash_title := f.title; end if;
    end loop;
    for b in select * from public.website_live_bundles(st) x where cardinality(x.product_ids) = 0 or v_pid = any (x.product_ids) loop
      if floor(v_qty / (b.buy_qty + b.get_qty)) * b.get_qty * v_unit > v_free then v_free := floor(v_qty / (b.buy_qty + b.get_qty)) * b.get_qty * v_unit; v_bundle_title := b.title; end if;
    end loop;
    if nullif(l->>'variant_id', '') is null then
      v_bulk_unit := public.website_bulk_unit(st, v_pid, v_qty);
      if v_bulk_unit is not null and v_bulk_unit < v_unit then v_bulk := round((v_unit - v_bulk_unit) * v_qty, 2); end if;
    end if;
    if v_bulk > 0 and v_bulk >= v_free and v_bulk >= v_flash then
      v_total := v_total + v_bulk;
      v_out := v_out || jsonb_build_object('product_id', v_pid, 'kind', 'bulk', 'title', 'Wholesale rate Rs ' || trim_scale(v_bulk_unit) || ' each', 'amount', v_bulk);
    elsif v_free > v_flash then
      v_total := v_total + v_free;
      v_out := v_out || jsonb_build_object('product_id', v_pid, 'kind', 'bundle', 'title', v_bundle_title, 'amount', v_free);
    elsif v_flash > 0 then
      v_total := v_total + v_flash;
      v_out := v_out || jsonb_build_object('product_id', v_pid, 'kind', 'flash', 'title', v_flash_title, 'amount', v_flash);
    end if;
  end loop;
  return jsonb_build_object('discount', round(v_total, 2), 'lines', v_out);
end $$;
revoke all on function public.website_offer_discount(public.vendor_storefronts, jsonb) from public, anon, authenticated;

-- the website shows the rates on the product (only while the plan has them)
create or replace function public.get_storefront_bulk_prices(p_storefront_id uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare st public.vendor_storefronts;
begin
  select * into st from public.vendor_storefronts where id = p_storefront_id and status in ('live', 'paused', 'draft');
  if st.id is null or not public.website_has_feature(st, 'b2b_pricing') then return '{}'::jsonb; end if;
  return coalesce((select jsonb_object_agg(b.product_id, b.tiers) from public.website_bulk_prices b join public.products p on p.id = b.product_id
                    where b.storefront_id = st.id and p.is_active), '{}'::jsonb);
end $$;
revoke all on function public.get_storefront_bulk_prices(uuid) from public;
grant execute on function public.get_storefront_bulk_prices(uuid) to anon, authenticated, service_role;

create or replace function public.vendor_get_bulk_prices()
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare vid uuid := public.current_vendor_id(); st public.vendor_storefronts;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  select * into st from public.vendor_storefronts where vendor_id = vid;
  if st.id is null then raise exception 'Pehle website banayein.'; end if;
  return jsonb_build_object('allowed', public.website_has_feature(st, 'b2b_pricing'), 'plan_name', public.website_feature_tier_name('b2b_pricing'),
    -- items sold in sizes are left out: their sizes already have their own prices
    'products', coalesce((select jsonb_agg(jsonb_build_object('id', p.id, 'name', p.name, 'price', p.price, 'unit', p.unit, 'tiers', coalesce(b.tiers, '[]'::jsonb)) order by b.product_id is null, p.name)
                            from public.products p left join public.website_bulk_prices b on b.product_id = p.id
                           where p.vendor_id = vid and p.is_active
                             and not exists (select 1 from public.product_variants pv where pv.product_id = p.id and pv.is_active)), '[]'::jsonb));
end $$;
revoke all on function public.vendor_get_bulk_prices() from public, anon, authenticated;
grant execute on function public.vendor_get_bulk_prices() to authenticated;

-- tiers: up to 4, each a quantity from 2 and a price below the normal price and below the tier before it; [] removes the rates
create or replace function public.vendor_save_bulk_price(p_product_id uuid, p_tiers jsonb)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare vid uuid := public.current_vendor_id(); st public.vendor_storefronts; p public.products; t jsonb; v_clean jsonb := '[]'::jsonb;
        v_last_qty numeric := 1; v_last_price numeric; v_qty numeric; v_price numeric;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  select * into st from public.vendor_storefronts where vendor_id = vid;
  if st.id is null then raise exception 'Pehle website banayein.'; end if;
  select * into p from public.products where id = p_product_id and vendor_id = vid and is_active;
  if p.id is null then raise exception 'Product nahi mila.'; end if;
  if coalesce(jsonb_typeof(p_tiers), 'null') <> 'array' then raise exception 'Rates sahi nahi hain.'; end if;
  if jsonb_array_length(p_tiers) = 0 then
    delete from public.website_bulk_prices where product_id = p.id;
    return public.vendor_get_bulk_prices();
  end if;
  perform public.website_need_feature(st, 'b2b_pricing');
  if exists (select 1 from public.product_variants pv where pv.product_id = p.id and pv.is_active) then raise exception 'Size wale product par wholesale rate nahi lagta.'; end if;
  if jsonb_array_length(p_tiers) > 4 then raise exception 'Ek product par 4 rate tak.'; end if;
  v_last_price := p.price;
  for t in select x from jsonb_array_elements(p_tiers) x order by (x->>'min_qty')::numeric loop
    v_qty := (t->>'min_qty')::numeric; v_price := round((t->>'price')::numeric, 2);
    if v_qty is null or v_qty <> trunc(v_qty) or v_qty < 2 or v_qty > 100000 then raise exception 'Quantity 2 se 100000 tak poori ginti mein.'; end if;
    if v_qty <= v_last_qty then raise exception 'Har quantity alag honi chahiye.'; end if;
    if v_price is null or v_price <= 0 or v_price >= v_last_price then raise exception 'Zyada quantity par rate kam hona chahiye (normal rate Rs %).', trim_scale(p.price); end if;
    v_clean := v_clean || jsonb_build_object('min_qty', v_qty, 'price', v_price);
    v_last_qty := v_qty; v_last_price := v_price;
  end loop;
  insert into public.website_bulk_prices(product_id, storefront_id, tiers) values (p.id, st.id, v_clean)
    on conflict (product_id) do update set tiers = excluded.tiers, updated_at = now();
  return public.vendor_get_bulk_prices();
exception when invalid_text_representation or numeric_value_out_of_range then raise exception 'Number sahi daalein.';
end $$;
revoke all on function public.vendor_save_bulk_price(uuid, jsonb) from public, anon, authenticated;
grant execute on function public.vendor_save_bulk_price(uuid, jsonb) to authenticated;

-- ---------------------------------------------------------------- 2. product feed for Google Shopping
alter table public.vendor_storefronts add column if not exists feed_on boolean not null default false;

create or replace function public.website_public_url(st public.vendor_storefronts)
returns text language sql stable security definer set search_path to '' as $$
  select case when st.domain_verified and st.custom_domain is not null and public.website_plan_active(st)
              then 'https://' || coalesce(st.domain_host, st.custom_domain) else 'https://' || st.slug || '.' || public.website_base_domain() end
$$;
revoke all on function public.website_public_url(public.vendor_storefronts) from public, anon, authenticated;

-- the products a customer sees on the website anyway, for the website-feed edge function (by the website's address name)
create or replace function public.get_storefront_feed(p_slug text)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare st public.vendor_storefronts; v public.vendors; v_url text;
begin
  select * into st from public.vendor_storefronts where slug = lower(btrim(p_slug)) and status = 'live';
  if st.id is null or not st.feed_on or not public.website_has_feature(st, 'integrations') then return null; end if;
  select * into v from public.vendors where id = st.vendor_id;
  v_url := public.website_public_url(st);
  return jsonb_build_object('name', v.name, 'url', v_url, 'description', coalesce(st.seo_description, st.tagline, v.name),
    'items', coalesce((select jsonb_agg(jsonb_build_object('id', p.id, 'title', p.name, 'description', coalesce(nullif(p.description, ''), p.name),
                                                           'link', v_url || '/item/' || p.id, 'image', p.image_url, 'price', p.price, 'mrp', p.mrp,
                                                           'brand', v.name, 'in_stock', p.is_available
                                                             and (not st.track_stock or coalesce(p.stock_qty, p.stock_quantity, 1) > 0),
                                                           'category', c.name) order by p.name)
                         from (select * from public.products x where x.vendor_id = v.id and x.is_active and x.price > 0
                                 and not (coalesce(x.category_id, '00000000-0000-0000-0000-000000000000'::uuid) = any (coalesce(st.hidden_category_ids, '{}'::uuid[])))
                                order by x.name limit 5000) p
                         left join public.categories c on c.id = p.category_id), '[]'::jsonb));
end $$;
revoke all on function public.get_storefront_feed(text) from public, anon, authenticated;
grant execute on function public.get_storefront_feed(text) to service_role;

-- ---------------------------------------------------------------- 3. API keys (read only)
create table if not exists public.vendor_api_keys (
  id uuid primary key default gen_random_uuid(),
  vendor_id uuid not null references public.vendors(id) on delete cascade,
  name text not null check (length(name) between 1 and 40),
  -- only the SHA-256 of the key is kept; the key is shown once, when it is made
  key_hash text not null unique,
  prefix text not null,
  created_at timestamptz not null default now(),
  last_used_at timestamptz,
  revoked_at timestamptz
);
create index if not exists vendor_api_keys_vendor_idx on public.vendor_api_keys(vendor_id);
alter table public.vendor_api_keys enable row level security;
revoke all on public.vendor_api_keys from anon, authenticated;

insert into public.api_guard_config(endpoint, enabled, per_subject_cooldown_seconds, per_subject_hourly, per_subject_daily, global_hourly, global_daily, est_cost_paise, blocked_message, note)
values ('vendor_api', true, 1, 600, 5000, 20000, 200000, 0, 'Too many requests. Try again later.', 'Read-only vendor API (website orders and products). Subject = API key id.')
on conflict (endpoint) do nothing;

create or replace function public.vendor_list_api_keys()
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare vid uuid := public.current_vendor_id(); st public.vendor_storefronts;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  select * into st from public.vendor_storefronts where vendor_id = vid;
  return jsonb_build_object('allowed', st.id is not null and public.website_has_feature(st, 'api_access'), 'plan_name', public.website_feature_tier_name('api_access'),
    'keys', coalesce((select jsonb_agg(jsonb_build_object('id', k.id, 'name', k.name, 'prefix', k.prefix, 'created_at', k.created_at, 'last_used_at', k.last_used_at) order by k.created_at desc)
                        from public.vendor_api_keys k where k.vendor_id = vid and k.revoked_at is null), '[]'::jsonb));
end $$;
revoke all on function public.vendor_list_api_keys() from public, anon, authenticated;
grant execute on function public.vendor_list_api_keys() to authenticated;

-- makes a key and gives it back once ('key'); at most 5 open keys
create or replace function public.vendor_create_api_key(p_name text)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare vid uuid := public.current_vendor_id(); st public.vendor_storefronts; v_key text; v_name text := nullif(btrim(coalesce(p_name, '')), '');
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  select * into st from public.vendor_storefronts where vendor_id = vid;
  if st.id is null then raise exception 'Pehle website banayein.'; end if;
  perform public.website_need_feature(st, 'api_access');
  if v_name is null or length(v_name) > 40 then raise exception 'Key ka naam 1 se 40 akshar.'; end if;
  if (select count(*) from public.vendor_api_keys k where k.vendor_id = vid and k.revoked_at is null) >= 5 then raise exception 'Ek saath 5 key tak. Purani key band karein.'; end if;
  v_key := 'snd_live_' || encode(extensions.gen_random_bytes(24), 'hex');
  insert into public.vendor_api_keys(vendor_id, name, key_hash, prefix) values (vid, v_name, encode(extensions.digest(v_key, 'sha256'), 'hex'), left(v_key, 13));
  return public.vendor_list_api_keys() || jsonb_build_object('key', v_key);
end $$;
revoke all on function public.vendor_create_api_key(text) from public, anon, authenticated;
grant execute on function public.vendor_create_api_key(text) to authenticated;

create or replace function public.vendor_revoke_api_key(p_id uuid)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare vid uuid := public.current_vendor_id();
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  update public.vendor_api_keys set revoked_at = now() where id = p_id and vendor_id = vid and revoked_at is null;
  return public.vendor_list_api_keys();
end $$;
revoke all on function public.vendor_revoke_api_key(uuid) from public, anon, authenticated;
grant execute on function public.vendor_revoke_api_key(uuid) to authenticated;

-- only the vendor-api edge function: the key (as its SHA-256) is checked, then orders or products are read. Read only.
create or replace function public.vendor_api_read(p_key_hash text, p_resource text, p_since timestamptz default null, p_limit integer default 100)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare k public.vendor_api_keys; st public.vendor_storefronts; v_limit integer := least(greatest(coalesce(p_limit, 100), 1), 500);
begin
  select * into k from public.vendor_api_keys where key_hash = lower(p_key_hash) and revoked_at is null;
  if k.id is null then return jsonb_build_object('error', 'invalid_key'); end if;
  select * into st from public.vendor_storefronts where vendor_id = k.vendor_id;
  if st.id is null or not public.website_has_feature(st, 'api_access') then return jsonb_build_object('error', 'plan'); end if;
  update public.vendor_api_keys set last_used_at = now() where id = k.id and (last_used_at is null or last_used_at < now() - interval '1 minute');
  if p_resource = 'products' then
    return jsonb_build_object('key_id', k.id, 'data', coalesce((select jsonb_agg(jsonb_build_object('id', p.id, 'name', p.name, 'price', p.price, 'mrp', p.mrp, 'unit', p.unit,
              'stock', coalesce(p.stock_qty, p.stock_quantity), 'available', p.is_available, 'updated_at', p.updated_at) order by p.updated_at desc)
            from (select * from public.products x where x.vendor_id = k.vendor_id and x.is_active and (p_since is null or x.updated_at > p_since) order by x.updated_at desc limit v_limit) p), '[]'::jsonb));
  elsif p_resource = 'orders' then
    -- the customer's phone and address are left out, as in the vendor app for orders Sndmart delivers
    return jsonb_build_object('key_id', k.id, 'data', coalesce((select jsonb_agg(jsonb_build_object('id', o.id, 'order_number', o.order_number, 'channel', coalesce(o.channel, 'app'),
              'status', o.status, 'payment_method', o.payment_method, 'payment_status', o.payment_status, 'subtotal', o.subtotal, 'discount', o.discount_amount,
              'delivery_fee', o.delivery_fee, 'total', o.total_amount, 'your_amount', o.vendor_amount, 'created_at', o.created_at, 'updated_at', o.updated_at,
              'items', (select jsonb_agg(jsonb_build_object('product_id', i.product_id, 'name', i.product_name, 'size', i.variant_label, 'quantity', i.quantity, 'unit_price', i.unit_price))
                          from public.order_items i where i.order_id = o.id)) order by o.updated_at desc)
            from (select * from public.orders x where x.vendor_id = k.vendor_id and (p_since is null or x.updated_at > p_since) order by x.updated_at desc limit v_limit) o), '[]'::jsonb));
  end if;
  return jsonb_build_object('error', 'unknown_resource');
end $$;
revoke all on function public.vendor_api_read(text, text, timestamptz, integer) from public, anon, authenticated;
grant execute on function public.vendor_api_read(text, text, timestamptz, integer) to service_role;

-- the feed switch and its address, for the vendor app
create or replace function public.vendor_get_integrations()
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare vid uuid := public.current_vendor_id(); st public.vendor_storefronts;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  select * into st from public.vendor_storefronts where vendor_id = vid;
  if st.id is null then raise exception 'Pehle website banayein.'; end if;
  return jsonb_build_object('feed_allowed', public.website_has_feature(st, 'integrations'), 'feed_plan_name', public.website_feature_tier_name('integrations'),
    'feed_on', st.feed_on, 'slug', st.slug) || public.vendor_list_api_keys();
end $$;
revoke all on function public.vendor_get_integrations() from public, anon, authenticated;
grant execute on function public.vendor_get_integrations() to authenticated;

create or replace function public.vendor_set_feed(p_on boolean)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare vid uuid := public.current_vendor_id(); st public.vendor_storefronts;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  select * into st from public.vendor_storefronts where vendor_id = vid;
  if st.id is null then raise exception 'Pehle website banayein.'; end if;
  if p_on then perform public.website_need_feature(st, 'integrations'); end if;
  update public.vendor_storefronts set feed_on = coalesce(p_on, false), updated_at = now() where id = st.id;
  return public.vendor_get_integrations();
end $$;
revoke all on function public.vendor_set_feed(boolean) from public, anon, authenticated;
grant execute on function public.vendor_set_feed(boolean) to authenticated;

commit;
