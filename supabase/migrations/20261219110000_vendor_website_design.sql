-- Vendor website, design and publishing (builds on 20261219100000_vendor_website_phase1.sql).
--
-- What this adds
--   * website_templates          : templates the Sndmart admin adds (a built-in layout + colours, font, hero, menu style,
--                                  section order). Hotels pick one in the vendor app.
--   * vendor_storefronts.draft_design / published_design : the hotel edits a draft; customers see only what was published
--   * website_design_versions    : the last 10 published designs, so a hotel can go back to an earlier one
--   * preview link               : a secret link that shows the draft (also before the website is live)
--   * custom domain              : only on the Rs 999 plan; the hotel adds it, Sndmart checks DNS and marks it verified
--   * RPCs for the vendor app (design, templates, publish, versions, preview link, domain) and the admin panel
--     (templates, domain verification)
--
-- Nothing here changes app orders or money.

begin;

-- ---------------------------------------------------------------------------------------------
-- 1. Templates
-- ---------------------------------------------------------------------------------------------
create table if not exists public.website_templates (
  id                 uuid primary key default gen_random_uuid(),
  key                text not null unique check (key ~ '^[a-z0-9][a-z0-9-]{1,38}[a-z0-9]$'),
  name               text not null check (length(name) between 2 and 40),
  description        text check (description is null or length(description) <= 200),
  -- the built-in page layout the website draws (new layouts need code in the website app)
  layout             text not null check (layout in ('classic', 'modern', 'minimal', 'bold')),
  preview_image_url  text check (preview_image_url is null or preview_image_url ~ '^https://'),
  -- design defaults a hotel starts from (same shape as a hotel's design, see website_clean_design)
  defaults           jsonb not null default '{}'::jsonb,
  requires_plan      text check (requires_plan is null or requires_plan = 'subscription_999'),
  -- who sees it: every seller, only hotels (food) or only shops (kirana, fruits, bakery, electronics...)
  for_kind           text not null default 'all' check (for_kind in ('all', 'hotel', 'shop')),
  is_active          boolean not null default true,
  sort_order         int not null default 100,
  created_at         timestamptz not null default now(),
  updated_at         timestamptz not null default now(),
  updated_by         uuid
);
comment on table public.website_templates is 'Website templates added by the Sndmart admin. layout = one of the built-in layouts; defaults = starting design.';

alter table public.vendor_storefronts add column if not exists template_id uuid references public.website_templates(id) on delete set null;
alter table public.vendor_storefronts add column if not exists draft_design jsonb;
alter table public.vendor_storefronts add column if not exists published_design jsonb;
alter table public.vendor_storefronts add column if not exists published_at timestamptz;
alter table public.vendor_storefronts add column if not exists design_version int not null default 0;
alter table public.vendor_storefronts add column if not exists preview_token text not null default replace(gen_random_uuid()::text, '-', '');
alter table public.vendor_storefronts add column if not exists domain_status text not null default 'none';
alter table public.vendor_storefronts add column if not exists domain_token text;
alter table public.vendor_storefronts add column if not exists domain_note text;
alter table public.vendor_storefronts add column if not exists domain_added_at timestamptz;
alter table public.vendor_storefronts add column if not exists domain_verified_at timestamptz;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'storefront_domain_status_check') then
    alter table public.vendor_storefronts add constraint storefront_domain_status_check check (domain_status in ('none', 'pending', 'verified', 'failed'));
  end if;
  if not exists (select 1 from pg_constraint where conname = 'storefront_domain_shape_check') then
    alter table public.vendor_storefronts add constraint storefront_domain_shape_check
      check (custom_domain is null or (custom_domain ~ '^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,24}$' and length(custom_domain) <= 253));
  end if;
end $$;

create table if not exists public.website_design_versions (
  id             uuid primary key default gen_random_uuid(),
  storefront_id  uuid not null references public.vendor_storefronts(id) on delete cascade,
  version        int not null,
  template_id    uuid references public.website_templates(id) on delete set null,
  design         jsonb not null,
  published_at   timestamptz not null default now(),
  published_by   uuid,
  unique (storefront_id, version)
);
create index if not exists website_design_versions_sf_idx on public.website_design_versions(storefront_id, version desc);

-- Where a custom domain must point (the Sndmart website app behind Cloudflare). Changing it is a code change on purpose.
create or replace function public.website_custom_domain_target() returns text language sql immutable as $$ select 'stores.sndmart.in'::text $$;

-- Starter templates, one per built-in layout. The admin can edit them or add more.
insert into public.website_templates(key, name, description, layout, defaults, sort_order, for_kind) values
  ('classic', 'Classic', 'Logo, offer line and everything you sell in a list. Simple and fast.', 'classic',
   '{"colors":{"primary":"#e23744","accent":"#16a34a","background":"#ffffff","text":"#1e293b"},"font":"system","button_style":"rounded",
     "hero":{"style":"compact"},"menu_style":"list",
     "sections":[{"type":"announcement","visible":true},{"type":"hero","visible":true},{"type":"featured","visible":true},{"type":"menu","visible":true},
                 {"type":"about","visible":true},{"type":"hours","visible":true},{"type":"contact","visible":true},{"type":"gallery","visible":false},{"type":"map","visible":false}]}', 10, 'all'),
  ('modern', 'Modern', 'Big photo banner, items as cards with photos.', 'modern',
   '{"colors":{"primary":"#2563eb","accent":"#f97316","background":"#f8fafc","text":"#0f172a"},"font":"poppins","button_style":"pill",
     "hero":{"style":"banner"},"menu_style":"grid",
     "sections":[{"type":"hero","visible":true},{"type":"announcement","visible":true},{"type":"featured","visible":true},{"type":"menu","visible":true},
                 {"type":"gallery","visible":true},{"type":"about","visible":true},{"type":"hours","visible":true},{"type":"contact","visible":true},{"type":"map","visible":true}]}', 20, 'all'),
  ('minimal', 'Minimal', 'Clean text-first list with lots of white space.', 'minimal',
   '{"colors":{"primary":"#111827","accent":"#059669","background":"#ffffff","text":"#111827"},"font":"lora","button_style":"square",
     "hero":{"style":"none"},"menu_style":"compact",
     "sections":[{"type":"announcement","visible":true},{"type":"menu","visible":true},{"type":"about","visible":true},{"type":"hours","visible":true},
                 {"type":"contact","visible":true},{"type":"hero","visible":false},{"type":"featured","visible":false},{"type":"gallery","visible":false},{"type":"map","visible":false}]}', 30, 'all'),
  ('bold', 'Bold', 'Dark colours, large headings and a split banner. Good for restaurants and cafes.', 'bold',
   '{"colors":{"primary":"#facc15","accent":"#f97316","background":"#0f172a","text":"#f8fafc"},"font":"montserrat","button_style":"pill",
     "hero":{"style":"split"},"menu_style":"grid",
     "sections":[{"type":"hero","visible":true},{"type":"featured","visible":true},{"type":"announcement","visible":true},{"type":"menu","visible":true},
                 {"type":"gallery","visible":true},{"type":"about","visible":true},{"type":"hours","visible":true},{"type":"contact","visible":true},{"type":"map","visible":true}]}', 40, 'hotel'),
  ('daily-needs', 'Daily Needs', 'Fresh green look, product photos in a grid with offers on top. Good for kirana, fruits & vegetables, dairy.', 'modern',
   '{"colors":{"primary":"#16a34a","accent":"#f59e0b","background":"#f7fdf8","text":"#14532d"},"font":"poppins","button_style":"rounded",
     "hero":{"style":"compact"},"menu_style":"grid",
     "sections":[{"type":"announcement","visible":true},{"type":"hero","visible":true},{"type":"featured","visible":true},{"type":"menu","visible":true},
                 {"type":"hours","visible":true},{"type":"contact","visible":true},{"type":"about","visible":false},{"type":"gallery","visible":false},{"type":"map","visible":true}]}', 50, 'shop'),
  ('showroom', 'Showroom', 'Large banner and big product cards. Good for electronics, gifts, jewellery, footwear and home decor.', 'bold',
   '{"colors":{"primary":"#6366f1","accent":"#ec4899","background":"#ffffff","text":"#111827"},"font":"montserrat","button_style":"pill",
     "hero":{"style":"split"},"menu_style":"grid",
     "sections":[{"type":"hero","visible":true},{"type":"featured","visible":true},{"type":"announcement","visible":true},{"type":"menu","visible":true},
                 {"type":"gallery","visible":true},{"type":"about","visible":true},{"type":"hours","visible":true},{"type":"contact","visible":true},{"type":"map","visible":true}]}', 60, 'shop')
on conflict (key) do nothing;

-- ---------------------------------------------------------------------------------------------
-- 2. Design: one shape for templates and hotels, cleaned on the server
-- ---------------------------------------------------------------------------------------------
-- An image on the website must be a public Sndmart storage file (what the vendor app uploads), never any outside link.
create or replace function public.website_image_ok(p_url text) returns boolean language sql immutable as $$
  select p_url ~ '^https://[a-z0-9]+\.supabase\.co/storage/v1/object/public/(restaurant-images|product-images)/[A-Za-z0-9/_.-]+$'
$$;

-- Cleans a design: keeps only known keys and allowed values, fills what is missing from p_base (the template defaults).
-- p_vendor_id checks featured items belong to that hotel (null for a template). Raises a Hinglish message on bad input.
create or replace function public.website_clean_design(p jsonb, p_base jsonb default '{}'::jsonb, p_vendor_id uuid default null)
returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
declare
  d jsonb := coalesce(p, '{}'::jsonb); b jsonb := coalesce(p_base, '{}'::jsonb); res jsonb := '{}'::jsonb;
  colors jsonb := '{}'::jsonb; k text; v text; hero jsonb := '{}'::jsonb; secs jsonb := '[]'::jsonb; s jsonb; t text;
  seen text[] := '{}'; all_types text[] := array['announcement','hero','featured','menu','gallery','about','hours','contact','map'];
  feat uuid[] := '{}'; gal text[] := '{}'; x text;
begin
  -- colours
  foreach k in array array['primary','accent','background','text'] loop
    v := lower(trim(coalesce(d #>> array['colors', k], b #>> array['colors', k], '')));
    if v <> '' then
      if v !~ '^#[0-9a-f]{6}$' then raise exception 'Rang #RRGGBB format mein ho (jaise #E23744).'; end if;
      colors := colors || jsonb_build_object(k, v);
    end if;
  end loop;
  res := res || jsonb_build_object('colors', colors);

  v := coalesce(d->>'font', b->>'font', 'system');
  if v not in ('system', 'poppins', 'playfair', 'lora', 'montserrat', 'nunito') then raise exception 'Ye font nahi hai.'; end if;
  res := res || jsonb_build_object('font', v);

  v := coalesce(d->>'button_style', b->>'button_style', 'rounded');
  if v not in ('rounded', 'pill', 'square') then raise exception 'Button style rounded, pill ya square ho.'; end if;
  res := res || jsonb_build_object('button_style', v);

  v := coalesce(d->>'menu_style', b->>'menu_style', 'list');
  if v not in ('list', 'grid', 'compact') then raise exception 'Menu style list, grid ya compact ho.'; end if;
  res := res || jsonb_build_object('menu_style', v);

  res := res || jsonb_build_object('show_search', coalesce((d->>'show_search')::boolean, (b->>'show_search')::boolean, true),
                                   'show_veg_filter', coalesce((d->>'show_veg_filter')::boolean, (b->>'show_veg_filter')::boolean, true));

  -- banner
  v := coalesce(d #>> '{hero,style}', b #>> '{hero,style}', 'compact');
  if v not in ('banner', 'split', 'compact', 'none') then raise exception 'Banner style sahi nahi hai.'; end if;
  hero := jsonb_build_object('style', v);
  foreach k in array array['title','subtitle','button_text','image_url'] loop
    v := nullif(trim(coalesce(d #>> array['hero', k], b #>> array['hero', k], '')), '');
    if v is not null then
      if k = 'title' and length(v) > 60 then raise exception 'Banner ki heading 60 akshar tak ho.'; end if;
      if k = 'subtitle' and length(v) > 140 then raise exception 'Banner ki line 140 akshar tak ho.'; end if;
      if k = 'button_text' and length(v) > 24 then raise exception 'Button ka text 24 akshar tak ho.'; end if;
      if k = 'image_url' and not public.website_image_ok(v) then raise exception 'Banner photo app se upload karein.'; end if;
      hero := hero || jsonb_build_object(k, v);
    end if;
  end loop;
  res := res || jsonb_build_object('hero', hero);

  -- sections: known types once each, in the given order; missing ones are added hidden; the menu is always shown
  for s in select * from jsonb_array_elements(case when jsonb_typeof(d->'sections') = 'array' then d->'sections'
                                                    when jsonb_typeof(b->'sections') = 'array' then b->'sections' else '[]'::jsonb end) loop
    t := s->>'type';
    if t = any (all_types) and not (t = any (seen)) then
      secs := secs || jsonb_build_array(jsonb_build_object('type', t, 'visible', t = 'menu' or coalesce((s->>'visible')::boolean, true)));
      seen := seen || t;
    end if;
  end loop;
  foreach t in array all_types loop
    if not (t = any (seen)) then secs := secs || jsonb_build_array(jsonb_build_object('type', t, 'visible', t = 'menu')); end if;
  end loop;
  res := res || jsonb_build_object('sections', secs);

  -- featured dishes (up to 8, this hotel's own active items)
  if jsonb_typeof(d->'featured_product_ids') = 'array' then
    if jsonb_array_length(d->'featured_product_ids') > 8 then raise exception 'Khaas dishes 8 tak chun sakte hain.'; end if;
    for x in select * from jsonb_array_elements_text(d->'featured_product_ids') loop
      if p_vendor_id is not null and exists (select 1 from public.products p where p.id::text = x and p.vendor_id = p_vendor_id and p.is_active)
         and not (x::uuid = any (feat)) then
        feat := feat || x::uuid;
      end if;
    end loop;
  end if;
  res := res || jsonb_build_object('featured_product_ids', to_jsonb(feat));

  -- gallery (up to 12 uploaded photos)
  if jsonb_typeof(d->'gallery') = 'array' then
    if jsonb_array_length(d->'gallery') > 12 then raise exception 'Gallery mein 12 photo tak rakh sakte hain.'; end if;
    for x in select * from jsonb_array_elements_text(d->'gallery') loop
      if not public.website_image_ok(x) then raise exception 'Gallery ki photo app se upload karein.'; end if;
      if not (x = any (gal)) then gal := gal || x; end if;
    end loop;
  end if;
  res := res || jsonb_build_object('gallery', to_jsonb(gal));
  return res;
exception
  when invalid_text_representation then raise exception 'Design mein kuch value sahi format mein nahi hai.';
end $$;

-- The template a design starts from: the storefront's own, else the first active one.
create or replace function public.website_template_for(st public.vendor_storefronts)
returns public.website_templates language sql stable security definer set search_path to 'public' as $$
  select coalesce(
    (select t from public.website_templates t where t.id = st.template_id),
    (select t from public.website_templates t where t.is_active order by t.sort_order, t.name limit 1))
$$;

-- What the website draws: the published design (or, for preview, the draft), with the template's layout.
-- A website that never published shows its template's defaults with the hotel's colour.
create or replace function public.storefront_design(st public.vendor_storefronts, p_draft boolean default false)
returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
declare t public.website_templates := public.website_template_for(st); d jsonb;
begin
  d := case when p_draft then coalesce(st.draft_design, st.published_design) else st.published_design end;
  if d is null then
    d := public.website_clean_design(
           case when st.theme ? 'primary_color' then jsonb_build_object('colors', jsonb_build_object('primary', st.theme->>'primary_color')) else '{}'::jsonb end,
           coalesce(t.defaults, '{}'::jsonb), st.vendor_id);
  end if;
  return d || jsonb_build_object('layout', coalesce(t.layout, 'classic'), 'template', t.key);
end $$;

-- ---------------------------------------------------------------------------------------------
-- 3. Public storefront: design, preview and custom domains
-- ---------------------------------------------------------------------------------------------
create or replace function public.storefront_public_json(st public.vendor_storefronts, p_draft boolean)
returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
declare v public.vendors; reason text;
begin
  select * into v from public.vendors where id = st.vendor_id;
  reason := public.storefront_closed_reason(st);
  return jsonb_build_object(
    'id', st.id, 'slug', st.slug, 'status', st.status, 'preview', p_draft,
    'url', case when st.domain_verified and st.custom_domain is not null and st.plan = 'subscription_999'
                then 'https://' || st.custom_domain else 'https://' || st.slug || '.' || public.website_base_domain() end,
    'tagline', st.tagline, 'theme', st.theme, 'badge_enabled', st.badge_enabled,
    'about', st.about, 'announcement', st.announcement, 'seo_title', st.seo_title, 'seo_description', st.seo_description,
    'contact', jsonb_build_object('phone', st.contact_phone, 'whatsapp', st.whatsapp_phone, 'instagram', st.instagram_url, 'facebook', st.facebook_url),
    'rules', jsonb_build_object('min_order', st.min_order_amount, 'radius_km', st.delivery_radius_km, 'cash', st.accept_cash, 'upi', st.accept_upi,
                                'open_time', st.website_open_time, 'close_time', st.website_close_time),
    'accepting_orders', reason is null and not (p_draft and st.status = 'draft'), 'closed_reason', coalesce(reason, case when p_draft and st.status = 'draft' then 'Ye preview hai. Website abhi live nahi hai.' end),
    'delivery', jsonb_build_object('mode', st.customer_delivery_fee_mode, 'fee', st.customer_delivery_fee, 'free_above', st.free_delivery_above),
    'design', public.storefront_design(st, p_draft),
    -- 'hotel' sells food (menu, veg marks); 'shop' sells products (MRP, pack size, brand)
    'kind', coalesce(public.website_vendor_kind(v), 'hotel'),
    'category', (select c.name from public.store_categories c where c.id = v.store_category_id),
    'vendor', jsonb_build_object('id', v.id, 'name', v.name, 'logo_url', v.logo_url, 'banner_url', v.banner_url, 'address', v.address,
                                 'city_id', v.city_id, 'is_open', v.is_open, 'opening_time', v.opening_time, 'closing_time', v.closing_time,
                                 'latitude', v.latitude, 'longitude', v.longitude));
end $$;

-- Finds the website for a host name (biryanihouse.sndmart.in, a verified custom domain) or a bare slug.
create or replace function public.get_storefront(p_host text)
returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
declare h text; sl text; st public.vendor_storefronts;
begin
  h := lower(trim(coalesce(p_host, '')));
  h := regexp_replace(h, '^https?://', '');
  h := split_part(split_part(h, '/', 1), ':', 1);
  h := regexp_replace(h, '^www\.', '');
  h := regexp_replace(h, '\.$', '');
  if h = '' then return null; end if;
  if h like '%.' || public.website_base_domain() then
    sl := left(h, length(h) - length(public.website_base_domain()) - 1);
    select * into st from public.vendor_storefronts where slug = sl;
  elsif position('.' in h) = 0 then
    select * into st from public.vendor_storefronts where slug = h;
  else
    select * into st from public.vendor_storefronts where custom_domain = h and domain_verified and plan = 'subscription_999';
  end if;
  if st.id is null or st.status in ('draft', 'suspended') then return null; end if;
  return public.storefront_public_json(st, false);
end $$;

-- The draft of a website, for the hotel's preview link (works before the website goes live; never when suspended).
create or replace function public.get_storefront_preview(p_slug text, p_token text)
returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
declare st public.vendor_storefronts;
begin
  if p_token is null or length(p_token) < 16 then return null; end if;
  select * into st from public.vendor_storefronts where slug = lower(trim(coalesce(p_slug, ''))) and preview_token = p_token;
  if st.id is null or st.status = 'suspended' then return null; end if;
  return public.storefront_public_json(st, true);
end $$;

-- The menu: open to anyone for a live or paused website; a draft website's menu needs its preview token.
drop function if exists public.get_storefront_menu(uuid);
create or replace function public.get_storefront_menu(p_storefront_id uuid, p_preview_token text default null)
returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
declare st public.vendor_storefronts; res jsonb;
begin
  select * into st from public.vendor_storefronts where id = p_storefront_id
     and (status in ('live', 'paused') or (status = 'draft' and p_preview_token is not null and preview_token = p_preview_token));
  if st.id is null then return '[]'::jsonb; end if;
  with items as (
    select p.*, public.website_unit_price(st, p, null::public.product_variants) as web_price,
           coalesce((select jsonb_agg(jsonb_build_object('id', pv.id, 'label', pv.label, 'price', wp.price) order by pv.price)
                       from public.product_variants pv
                       cross join lateral (select public.website_unit_price(st, p, pv) as price) wp
                      where pv.product_id = p.id and pv.is_active and pv.is_available and wp.price is not null), '[]'::jsonb) as variants,
           exists (select 1 from public.product_variants pv where pv.product_id = p.id and pv.is_active and pv.is_available) as has_variants
      from public.products p
     where p.vendor_id = st.vendor_id and p.is_active and p.is_available
       and (p.category_id is null or not (p.category_id = any (st.hidden_category_ids)))
       and public.website_item_problem(p) is null
  ), sellable as (
    select * from items i where (i.has_variants and jsonb_array_length(i.variants) > 0) or (not i.has_variants and i.web_price is not null)
  )
  select coalesce(jsonb_agg(cat order by cat_pos, cat_sort, cat_name), '[]'::jsonb) into res from (
    select coalesce(array_position(st.category_order, c.id), 100000) cat_pos, coalesce(c.sort_order, 9999) cat_sort, coalesce(c.name, 'Menu') cat_name,
           jsonb_build_object('category_id', c.id, 'category', coalesce(c.name, 'Menu'),
             'items', jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name, 'description', s.description, 'image_url', s.image_url,
                                                   'is_veg', s.is_veg, 'food_type', s.food_type, 'price', s.web_price, 'variants', s.variants,
                                                   -- shop items: MRP shown struck out only when it is above the website price
                                                   'mrp', case when s.mrp > coalesce(s.web_price, 0) then s.mrp end,
                                                   'unit', nullif(trim(s.unit), ''), 'brand', nullif(trim(s.brand), ''),
                                                   'min_qty', greatest(coalesce(s.min_order_qty, 1), 1),
                                                   'custom', case when coalesce(s.is_customizable, false) and coalesce(s.custom_allow_note, false) then
                                                     jsonb_build_object('note_label', coalesce(nullif(trim(s.custom_note_label), ''), 'Message'),
                                                                        'required', coalesce(s.custom_required, false),
                                                                        'extra_charge', coalesce(s.custom_extra_charge, 0)) end)
                                order by s.name)) cat
      from sellable s left join public.categories c on c.id = s.category_id
     group by c.id, c.sort_order, c.name
  ) q;
  return res;
end $$;

-- ---------------------------------------------------------------------------------------------
-- 4. Vendor RPCs: design, templates, publish, versions, preview link
-- ---------------------------------------------------------------------------------------------
create or replace function public.vendor_my_storefront_for_update() returns public.vendor_storefronts
language plpgsql security definer set search_path to 'public' as $$
declare vid uuid := public.current_vendor_id(); st public.vendor_storefronts;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  select * into st from public.vendor_storefronts where vendor_id = vid for update;
  if st.id is null then raise exception 'Pehle website ka naam chun kar website banayein.'; end if;
  if st.status = 'suspended' then raise exception 'Sndmart ne aapki website band ki hai: %. Support se baat karein.', coalesce(st.suspended_reason, 'reason not given'); end if;
  return st;
end $$;

create or replace function public.vendor_list_website_templates()
returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
declare vid uuid := public.current_vendor_id(); st public.vendor_storefronts;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  select * into st from public.vendor_storefronts where vendor_id = vid;
  return coalesce((select jsonb_agg(jsonb_build_object('id', t.id, 'key', t.key, 'name', t.name, 'description', t.description, 'layout', t.layout,
                                                       'preview_image_url', t.preview_image_url, 'defaults', t.defaults,
                                                       'locked', t.requires_plan is not null and coalesce(st.plan, 'commission_5') <> t.requires_plan,
                                                       'selected', t.id = st.template_id, 'for_kind', t.for_kind)
                                     order by t.sort_order, t.name)
                     from public.website_templates t
                    where t.is_active and t.for_kind in ('all', coalesce(public.website_vendor_kind((select v from public.vendors v where v.id = vid)), 'hotel'))), '[]'::jsonb);
end $$;

-- Everything the Design tab needs.
create or replace function public.vendor_get_website_design()
returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
declare vid uuid := public.current_vendor_id(); st public.vendor_storefronts; draft jsonb;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  select * into st from public.vendor_storefronts where vendor_id = vid;
  if st.id is null then return null; end if;
  draft := public.storefront_design(st, true);
  return jsonb_build_object(
    'draft', draft,
    'published', case when st.published_design is not null then public.storefront_design(st, false) end,
    'has_unpublished_changes', st.draft_design is not null and st.draft_design is distinct from st.published_design,
    'design_version', st.design_version, 'published_at', st.published_at,
    'preview_url', 'https://' || st.slug || '.' || public.website_base_domain() || '/?preview=' || st.preview_token,
    'templates', public.vendor_list_website_templates(),
    'versions', coalesce((select jsonb_agg(jsonb_build_object('version', w.version, 'published_at', w.published_at) order by w.version desc)
                            from public.website_design_versions w where w.storefront_id = st.id), '[]'::jsonb));
end $$;

-- Saves the draft (customers do not see it until it is published).
create or replace function public.vendor_save_website_design(p_design jsonb)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare st public.vendor_storefronts := public.vendor_my_storefront_for_update(); t public.website_templates;
begin
  t := public.website_template_for(st);
  update public.vendor_storefronts set draft_design = public.website_clean_design(p_design, coalesce(draft_design, t.defaults), st.vendor_id)
   where id = st.id;
  return public.vendor_get_website_design();
end $$;

-- Switches the draft to another template. p_keep_content keeps the hotel's banner text and photo, khaas dishes and gallery.
create or replace function public.vendor_apply_website_template(p_template_key text, p_keep_content boolean default true)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare st public.vendor_storefronts := public.vendor_my_storefront_for_update(); t public.website_templates; cur jsonb; d jsonb;
begin
  select * into t from public.website_templates where key = p_template_key and is_active;
  if t.id is null then raise exception 'Ye template ab nahi hai.'; end if;
  if t.for_kind <> 'all' and t.for_kind is distinct from public.website_vendor_kind((select v from public.vendors v where v.id = st.vendor_id)) then
    raise exception 'Ye template aapki category ke liye nahi hai.';
  end if;
  if t.requires_plan is not null and st.plan <> t.requires_plan then raise exception 'Ye template Rs 999 wale plan ke saath milta hai.'; end if;
  cur := coalesce(st.draft_design, st.published_design, '{}'::jsonb);
  d := t.defaults;
  if p_keep_content then
    d := d || jsonb_build_object('featured_product_ids', coalesce(cur->'featured_product_ids', '[]'::jsonb), 'gallery', coalesce(cur->'gallery', '[]'::jsonb))
           || jsonb_build_object('hero', coalesce(t.defaults->'hero', '{}'::jsonb)
                                        || coalesce((select jsonb_object_agg(e.key, e.value) from jsonb_each(coalesce(cur->'hero', '{}'::jsonb)) e
                                                      where e.key in ('title', 'subtitle', 'button_text', 'image_url')), '{}'::jsonb));
  end if;
  update public.vendor_storefronts set template_id = t.id, draft_design = public.website_clean_design(d, t.defaults, st.vendor_id) where id = st.id;
  return public.vendor_get_website_design();
end $$;

-- Publishes the draft: customers see it from now on. Keeps the last 10 published versions.
create or replace function public.vendor_publish_website_design()
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare st public.vendor_storefronts := public.vendor_my_storefront_for_update(); d jsonb; nv int;
begin
  d := coalesce(st.draft_design, public.website_clean_design('{}'::jsonb, (public.website_template_for(st)).defaults, st.vendor_id));
  if st.template_id is null then
    update public.vendor_storefronts set template_id = (public.website_template_for(st)).id where id = st.id;
  end if;
  nv := st.design_version + 1;
  update public.vendor_storefronts set published_design = d, draft_design = d, published_at = now(), design_version = nv where id = st.id
   returning * into st;
  insert into public.website_design_versions(storefront_id, version, template_id, design, published_by) values (st.id, nv, st.template_id, d, auth.uid());
  delete from public.website_design_versions where storefront_id = st.id and version <= nv - 10;
  return public.vendor_get_website_design();
end $$;

-- Puts an earlier published version back into the draft (publish it to show it to customers).
create or replace function public.vendor_restore_website_version(p_version int)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare st public.vendor_storefronts := public.vendor_my_storefront_for_update(); w public.website_design_versions;
begin
  select * into w from public.website_design_versions where storefront_id = st.id and version = p_version;
  if w.id is null then raise exception 'Ye version nahi mila.'; end if;
  -- the version's template comes back too (its layout), unless that template was deleted
  update public.vendor_storefronts set draft_design = public.website_clean_design(w.design, '{}'::jsonb, st.vendor_id),
         template_id = coalesce((select t.id from public.website_templates t where t.id = w.template_id), template_id)
   where id = st.id;
  return public.vendor_get_website_design();
end $$;

-- Throws away unpublished changes.
create or replace function public.vendor_discard_website_draft()
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare st public.vendor_storefronts := public.vendor_my_storefront_for_update();
begin
  update public.vendor_storefronts set draft_design = published_design where id = st.id;
  return public.vendor_get_website_design();
end $$;

-- A new secret preview link (the old one stops working).
create or replace function public.vendor_reset_website_preview_link()
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare st public.vendor_storefronts := public.vendor_my_storefront_for_update();
begin
  update public.vendor_storefronts set preview_token = replace(gen_random_uuid()::text, '-', '') where id = st.id;
  return public.vendor_get_website_design();
end $$;

-- ---------------------------------------------------------------------------------------------
-- 5. Custom domain (Rs 999 plan only)
-- ---------------------------------------------------------------------------------------------
create or replace function public.storefront_domain_json(st public.vendor_storefronts)
returns jsonb language sql stable security definer set search_path to 'public' as $$
  select jsonb_build_object(
    'domain', st.custom_domain, 'status', st.domain_status, 'verified', st.domain_verified, 'note', st.domain_note,
    'allowed', st.plan = 'subscription_999',
    'records', case when st.custom_domain is null then '[]'::jsonb else jsonb_build_array(
        jsonb_build_object('type', 'CNAME', 'name', st.custom_domain, 'value', public.website_custom_domain_target()),
        jsonb_build_object('type', 'TXT', 'name', '_sndmart.' || st.custom_domain, 'value', 'sndmart-verify=' || st.domain_token)) end)
$$;

create or replace function public.vendor_get_website_domain()
returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
declare vid uuid := public.current_vendor_id(); st public.vendor_storefronts;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  select * into st from public.vendor_storefronts where vendor_id = vid;
  if st.id is null then return null; end if;
  return public.storefront_domain_json(st);
end $$;

create or replace function public.vendor_set_website_domain(p_domain text)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare st public.vendor_storefronts := public.vendor_my_storefront_for_update(); d text;
begin
  if st.plan <> 'subscription_999' then raise exception 'Apna domain Rs 999 wale plan ke saath jodte hain.'; end if;
  d := lower(trim(coalesce(p_domain, '')));
  d := regexp_replace(d, '^https?://', '');
  d := regexp_replace(split_part(d, '/', 1), '^www\.', '');
  d := regexp_replace(d, '\.$', '');
  if d !~ '^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,24}$' or length(d) > 253 then
    raise exception 'Domain aise likhein: biryanihouse.in';
  end if;
  if d = public.website_base_domain() or d like '%.' || public.website_base_domain() or d ~ '(^|\.)(sndmart|swiggy|zomato)\.' then
    raise exception 'Ye domain nahi jod sakte. Apne hotel ka domain daalein.';
  end if;
  if exists (select 1 from public.vendor_storefronts where custom_domain = d and id <> st.id) then
    raise exception 'Ye domain kisi aur website par juda hai.';
  end if;
  if st.custom_domain is distinct from d then
    update public.vendor_storefronts set custom_domain = d, domain_verified = false, domain_status = 'pending', domain_note = null,
           domain_token = left(replace(gen_random_uuid()::text, '-', ''), 20), domain_added_at = now(), domain_verified_at = null
     where id = st.id returning * into st;
  end if;
  return public.storefront_domain_json(st);
end $$;

create or replace function public.vendor_remove_website_domain()
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare st public.vendor_storefronts := public.vendor_my_storefront_for_update();
begin
  update public.vendor_storefronts set custom_domain = null, domain_verified = false, domain_status = 'none', domain_note = null,
         domain_token = null, domain_added_at = null, domain_verified_at = null
   where id = st.id returning * into st;
  return public.storefront_domain_json(st);
end $$;

-- Back to the 5% plan: the plan rules already clear the domain; keep its status in step.
create or replace function public.trg_storefront_domain_rules()
returns trigger language plpgsql set search_path to 'public' as $$
begin
  if new.custom_domain is null then
    new.domain_verified := false; new.domain_status := 'none'; new.domain_token := null; new.domain_note := null;
    new.domain_added_at := null; new.domain_verified_at := null;
  end if;
  return new;
end $$;
drop trigger if exists trg_storefront_zz_domain_rules on public.vendor_storefronts;
-- named to run after trg_storefront_rules (triggers fire in name order)
create trigger trg_storefront_zz_domain_rules before insert or update on public.vendor_storefronts
  for each row execute function public.trg_storefront_domain_rules();

-- ---------------------------------------------------------------------------------------------
-- 6. Admin RPCs: templates and domain checks
-- ---------------------------------------------------------------------------------------------
create or replace function public.admin_list_website_templates()
returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
begin
  if not public.is_super_admin() then raise exception 'Not allowed'; end if;
  return coalesce((select jsonb_agg(to_jsonb(t) || jsonb_build_object('used_by', (select count(*) from public.vendor_storefronts s where s.template_id = t.id))
                                    order by t.sort_order, t.name) from public.website_templates t), '[]'::jsonb);
end $$;

-- p: key (new or existing), name, description, layout, preview_image_url, defaults, requires_plan, for_kind, is_active, sort_order.
create or replace function public.admin_save_website_template(p jsonb)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare t public.website_templates; k text := lower(trim(coalesce(p->>'key', ''))); clean jsonb;
begin
  if not public.is_super_admin() then raise exception 'Not allowed'; end if;
  select * into t from public.website_templates where key = k;
  clean := public.website_clean_design(coalesce(p->'defaults', t.defaults, '{}'::jsonb), '{}'::jsonb, null) - 'featured_product_ids' - 'gallery';
  insert into public.website_templates as w(key, name, description, layout, preview_image_url, defaults, requires_plan, for_kind, is_active, sort_order, updated_at, updated_by)
  values (k, coalesce(nullif(trim(p->>'name'), ''), t.name), coalesce(nullif(trim(p->>'description'), ''), t.description),
          coalesce(p->>'layout', t.layout), coalesce(nullif(trim(p->>'preview_image_url'), ''), t.preview_image_url), clean,
          case when p ? 'requires_plan' then nullif(p->>'requires_plan', '') else t.requires_plan end,
          coalesce(nullif(p->>'for_kind', ''), t.for_kind, 'all'),
          coalesce((p->>'is_active')::boolean, t.is_active, true), coalesce((p->>'sort_order')::int, t.sort_order, 100), now(), auth.uid())
  on conflict (key) do update set name = excluded.name, description = excluded.description, layout = excluded.layout,
     preview_image_url = excluded.preview_image_url, defaults = excluded.defaults, requires_plan = excluded.requires_plan, for_kind = excluded.for_kind,
     is_active = excluded.is_active, sort_order = excluded.sort_order, updated_at = now(), updated_by = auth.uid()
  returning * into t;
  return to_jsonb(t);
exception
  when check_violation then raise exception 'Template sahi nahi hai: key (a-z, 0-9, -), naam 2-40 akshar, layout classic/modern/minimal/bold, kiske liye all/hotel/shop, photo link https se.';
  when not_null_violation then raise exception 'Naye template ke liye key, naam aur layout zaroori hain.';
end $$;

create or replace function public.admin_list_website_domains()
returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
begin
  if not public.is_super_admin() then raise exception 'Not allowed'; end if;
  return coalesce((select jsonb_agg(public.storefront_domain_json(s) || jsonb_build_object('storefront_id', s.id, 'slug', s.slug, 'vendor_name', v.name,
                                                                                          'added_at', s.domain_added_at, 'verified_at', s.domain_verified_at)
                                    order by s.domain_added_at desc nulls last)
                     from public.vendor_storefronts s join public.vendors v on v.id = s.vendor_id
                    where s.custom_domain is not null), '[]'::jsonb);
end $$;

-- After checking the DNS records (and adding the domain in Cloudflare), the super admin marks it verified or failed.
create or replace function public.admin_set_website_domain_status(p_storefront_id uuid, p_status text, p_note text default null)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare st public.vendor_storefronts; v public.vendors;
begin
  if not public.is_super_admin() then raise exception 'Not allowed'; end if;
  if p_status not in ('verified', 'failed', 'pending') then raise exception 'Status must be verified, failed or pending'; end if;
  select * into st from public.vendor_storefronts where id = p_storefront_id for update;
  if st.id is null or st.custom_domain is null then raise exception 'This website has no domain'; end if;
  if p_status = 'verified' and st.plan <> 'subscription_999' then raise exception 'Custom domains are only on the monthly plan'; end if;
  update public.vendor_storefronts set domain_status = p_status, domain_verified = (p_status = 'verified'),
         domain_verified_at = case when p_status = 'verified' then now() end, domain_note = left(nullif(trim(p_note), ''), 200)
   where id = st.id returning * into st;
  select * into v from public.vendors where id = st.vendor_id;
  if v.user_id is not null and p_status <> 'pending' then
    perform public.create_user_notification(v.user_id, 'vendor',
      case when p_status = 'verified' then 'Aapka domain chalu ho gaya' else 'Domain abhi chalu nahi hua' end,
      case when p_status = 'verified' then 'Aapki website ab ' || st.custom_domain || ' par khulti hai.'
           else coalesce('Wajah: ' || st.domain_note, 'DNS records dobara check karein.') end,
      jsonb_build_object('type', 'website_domain', 'status', p_status, 'storefront_id', st.id));
  end if;
  return public.storefront_domain_json(st) || jsonb_build_object('storefront_id', st.id);
end $$;

-- ---------------------------------------------------------------------------------------------
-- 7. Row level security and grants
-- ---------------------------------------------------------------------------------------------
alter table public.website_templates enable row level security;
alter table public.website_design_versions enable row level security;
drop policy if exists website_templates_read on public.website_templates;
create policy website_templates_read on public.website_templates for select to authenticated using (is_active or public.is_super_admin());
drop policy if exists website_versions_read on public.website_design_versions;
create policy website_versions_read on public.website_design_versions for select to authenticated
  using (exists (select 1 from public.vendor_storefronts s where s.id = storefront_id and (s.vendor_id = public.current_vendor_id() or public.is_super_admin())));
revoke all on public.website_templates, public.website_design_versions from anon, authenticated, public;
grant select on public.website_templates, public.website_design_versions to authenticated;
grant all on public.website_templates, public.website_design_versions to service_role;

do $$
declare f text;
begin
  foreach f in array array[
    'public.website_custom_domain_target()', 'public.website_image_ok(text)', 'public.website_clean_design(jsonb, jsonb, uuid)',
    'public.website_template_for(public.vendor_storefronts)', 'public.storefront_design(public.vendor_storefronts, boolean)',
    'public.storefront_public_json(public.vendor_storefronts, boolean)', 'public.vendor_my_storefront_for_update()',
    'public.storefront_domain_json(public.vendor_storefronts)', 'public.trg_storefront_domain_rules()'] loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
    execute format('grant execute on function %s to service_role', f);
  end loop;
  foreach f in array array['public.get_storefront(text)', 'public.get_storefront_preview(text, text)', 'public.get_storefront_menu(uuid, text)'] loop
    execute format('revoke all on function %s from public', f);
    execute format('grant execute on function %s to anon, authenticated, service_role', f);
  end loop;
  foreach f in array array[
    'public.vendor_list_website_templates()', 'public.vendor_get_website_design()', 'public.vendor_save_website_design(jsonb)',
    'public.vendor_apply_website_template(text, boolean)', 'public.vendor_publish_website_design()', 'public.vendor_restore_website_version(integer)',
    'public.vendor_discard_website_draft()', 'public.vendor_reset_website_preview_link()',
    'public.vendor_get_website_domain()', 'public.vendor_set_website_domain(text)', 'public.vendor_remove_website_domain()',
    'public.admin_list_website_templates()', 'public.admin_save_website_template(jsonb)', 'public.admin_list_website_domains()',
    'public.admin_set_website_domain_status(uuid, text, text)'] loop
    execute format('revoke all on function %s from public, anon', f);
    execute format('grant execute on function %s to authenticated, service_role', f);
  end loop;
end $$;

commit;
