-- Websites for every kind of shop (all active store categories).
--  1. A shop can open its website in every category, also where the Sndmart app has not opened that category in its city yet.
--  2. Every category has its own ready design, plus designs shared by similar shops; four new page layouts.
--  3. New page parts: category tiles, promises the shop picks from a list, "how to order".
--  4. More photos and details per product (size, material, warranty ...).
--  5. Made-to-order items work on the website: the customer adds a photo and books a day and time.
--  6. Items without a fixed price are shown with "ask the shop".
-- Safe to run twice. Undo: rollbacks/20261229100000_website_categories_rollback.sql

-- ---------------------------------------------------------------- 1. the shop's category
create or replace function public.website_category_id(v public.vendors)
returns uuid language sql immutable set search_path = '' as $$
  -- the category the City Admin confirmed, else the one the shop registered with
  select coalesce(v.store_category_id, case when v.vendor_type::text <> 'hotel' then v.requested_store_category_id end)
$$;
revoke all on function public.website_category_id(public.vendors) from public, anon, authenticated;

CREATE OR REPLACE FUNCTION public.website_vendor_kind(p_vendor vendors)
 RETURNS text
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select case
    when p_vendor.id is null then null
    when p_vendor.vendor_type::text = 'hotel' and p_vendor.store_category_id is null then 'hotel'
    when exists (
           select 1 from public.store_categories c
            where c.id = public.website_category_id(p_vendor) and c.is_active and coalesce(c.template, 'standard') <> 'prescription') then 'shop'
  end
$function$;

CREATE OR REPLACE FUNCTION public.register_my_vendor_device_token(p_token text, p_email text DEFAULT NULL::text, p_device_id text DEFAULT NULL::text)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_vendor_id uuid; v_type text;
  v_old public.vendor_fcm_tokens;
begin
  if nullif(trim(p_token), '') is null then
    raise exception 'FCM token required';
  end if;

  select id, vendor_type::text into v_vendor_id, v_type
  from public.vendors
  where user_id = auth.uid() and is_active = true
    and (vendor_type = 'hotel'::public.vendor_type or store_category_id is not null
         or exists (select 1 from public.vendor_storefronts s where s.vendor_id = vendors.id))
  order by (vendor_type = 'hotel'::public.vendor_type) desc
  limit 1;
  if v_vendor_id is null then
    raise exception 'Vendor not found';
  end if;

  select * into v_old from public.vendor_fcm_tokens where vendor_id = v_vendor_id::text;

  delete from public.vendor_fcm_tokens
  where fcm_token = p_token and vendor_id <> v_vendor_id::text;

  insert into public.vendor_fcm_tokens (vendor_id, vendor_type, vendor_email, fcm_token, platform, is_active, firebase_project, device_id, updated_at)
  values (v_vendor_id::text, v_type, p_email, p_token, 'android', true, 'native_vendor', p_device_id, now())
  on conflict (vendor_id) do update
    set fcm_token = excluded.fcm_token,
        vendor_type = excluded.vendor_type,
        vendor_email = coalesce(excluded.vendor_email, public.vendor_fcm_tokens.vendor_email),
        platform = 'android',
        is_active = true,
        firebase_project = 'native_vendor',
        device_id = excluded.device_id,
        updated_at = now();

  if v_old.id is not null
     and v_old.is_active
     and v_old.fcm_token <> p_token
     and v_old.firebase_project = 'native_vendor'
     and v_old.device_id is distinct from p_device_id then
    begin
      perform net.http_post(
        url := 'https://zennmoughfhennwgecgo.supabase.co/functions/v1/send-fcm-vendor-native',
        headers := public.internal_push_headers(),
        body := jsonb_build_object(
          'token', v_old.fcm_token,
          'order_id', 'force_logout',
          'title', 'Logged out',
          'message', 'Your Sndmart Vendor account was opened on another phone.'
        )
      );
    exception when others then
      raise warning 'force logout push failed: %', sqlerrm;
    end;
  end if;

  return true;
end;
$function$;

-- ---------------------------------------------------------------- 2. designs per category
alter table public.website_templates add column if not exists categories text[];
alter table public.website_templates drop constraint if exists website_templates_categories_check;
alter table public.website_templates add constraint website_templates_categories_check check (categories is null or (cardinality(categories) between 1 and 40 and for_kind = 'shop'));
alter table public.website_templates drop constraint if exists website_templates_layout_check;
alter table public.website_templates add constraint website_templates_layout_check check (layout in ('classic', 'modern', 'minimal', 'bold', 'market', 'boutique', 'catalog', 'studio'));
comment on column public.website_templates.categories is 'store_categories.key list this design is made for; null = every shop (or hotel) of its kind';

create or replace function public.website_template_fits(t public.website_templates, v public.vendors)
returns boolean language sql stable security definer set search_path = '' as $$
  select t.is_active and t.for_kind in ('all', coalesce(public.website_vendor_kind(v), 'hotel'))
     and (t.categories is null or exists (select 1 from public.store_categories c where c.id = public.website_category_id(v) and c.key = any (t.categories)))
$$;
revoke all on function public.website_template_fits(public.website_templates, public.vendors) from public, anon, authenticated;

insert into public.website_templates(key, name, description, layout, for_kind, categories, sort_order, defaults) values
  ('kirana', 'Roz Ka Kirana', 'Rozana ka saaman jaldi milta hai: bade tiles, chhote cards, MRP aur bachat saaf', 'market', 'shop', '{kirana}', 101, '{"colors": {"primary": "#15803d", "accent": "#f59e0b", "background": "#f6fbf4", "text": "#14311f"}, "font": "poppins", "button_style": "rounded", "menu_style": "grid", "show_search": true, "show_veg_filter": false, "hero": {"style": "split"}, "look": {"cards": "border", "tiles": "icon", "photo_shape": "square", "photo_fit": "contain", "spacing": "compact", "headings": "normal"}, "sections": [{"type": "announcement", "visible": true}, {"type": "hero", "visible": true}, {"type": "categories", "visible": true}, {"type": "featured", "visible": true}, {"type": "highlights", "visible": true}, {"type": "menu", "visible": true}, {"type": "about", "visible": true}, {"type": "gallery", "visible": true}, {"type": "hours", "visible": true}, {"type": "contact", "visible": true}, {"type": "map", "visible": true}, {"type": "steps", "visible": false}]}'::jsonb),
  ('dairy', 'Subah Ka Doodh', 'Neela aur safed, thanda aur saaf: doodh, dahi, paneer', 'market', 'shop', '{dairy}', 102, '{"colors": {"primary": "#1d6fd1", "accent": "#38bdf8", "background": "#f3f9ff", "text": "#10294a"}, "font": "nunito", "button_style": "pill", "menu_style": "grid", "show_search": true, "show_veg_filter": false, "hero": {"style": "split"}, "look": {"cards": "shadow", "tiles": "photo", "photo_shape": "square", "photo_fit": "contain", "bands": "soft"}, "sections": [{"type": "announcement", "visible": true}, {"type": "hero", "visible": true}, {"type": "categories", "visible": true}, {"type": "featured", "visible": true}, {"type": "highlights", "visible": true}, {"type": "menu", "visible": true}, {"type": "about", "visible": true}, {"type": "gallery", "visible": true}, {"type": "hours", "visible": true}, {"type": "contact", "visible": true}, {"type": "map", "visible": true}, {"type": "steps", "visible": false}]}'::jsonb),
  ('vegetables-fruits', 'Taaza Mandi', 'Hare rang mein taazi sabzi aur phal, bade photo cards', 'market', 'shop', '{vegetables_fruits}', 103, '{"colors": {"primary": "#2f9e44", "accent": "#ff922b", "background": "#f7fdf2", "text": "#1b3a1f"}, "font": "nunito", "button_style": "rounded", "menu_style": "grid", "show_search": true, "show_veg_filter": false, "hero": {"style": "split"}, "look": {"cards": "shadow", "tiles": "photo", "photo_shape": "square", "spacing": "normal", "photos": "round"}, "sections": [{"type": "announcement", "visible": true}, {"type": "hero", "visible": true}, {"type": "categories", "visible": true}, {"type": "featured", "visible": true}, {"type": "highlights", "visible": true}, {"type": "menu", "visible": true}, {"type": "about", "visible": true}, {"type": "gallery", "visible": true}, {"type": "hours", "visible": true}, {"type": "contact", "visible": true}, {"type": "map", "visible": true}, {"type": "steps", "visible": false}]}'::jsonb),
  ('dry-fruits', 'Mewa Shahi', 'Kesari aur bhoora, mewa aur gift box ke liye premium look', 'boutique', 'shop', '{dry_fruits}', 104, '{"colors": {"primary": "#8a4b12", "accent": "#d99a2b", "background": "#fdf8ef", "text": "#3a2411"}, "font": "playfair", "button_style": "rounded", "menu_style": "grid", "show_search": true, "show_veg_filter": false, "hero": {"style": "split"}, "look": {"cards": "shadow", "tiles": "photo", "photo_shape": "square", "headings": "underline", "hero_align": "center", "header": "centered"}, "sections": [{"type": "announcement", "visible": true}, {"type": "hero", "visible": true}, {"type": "categories", "visible": true}, {"type": "featured", "visible": true}, {"type": "menu", "visible": true}, {"type": "highlights", "visible": true}, {"type": "gallery", "visible": true}, {"type": "about", "visible": true}, {"type": "hours", "visible": true}, {"type": "contact", "visible": true}, {"type": "map", "visible": true}, {"type": "steps", "visible": false}]}'::jsonb),
  ('meat-fish', 'Fresh Cut', 'Laal aur safed, saaf aur seedha: meat, chicken, machhli', 'market', 'shop', '{meat_fish}', 105, '{"colors": {"primary": "#c2272d", "accent": "#0f766e", "background": "#fffafa", "text": "#2b1416"}, "font": "montserrat", "button_style": "rounded", "menu_style": "grid", "show_search": true, "show_veg_filter": false, "hero": {"style": "split"}, "look": {"cards": "border", "tiles": "photo", "photo_shape": "wide", "headings": "uppercase"}, "sections": [{"type": "announcement", "visible": true}, {"type": "hero", "visible": true}, {"type": "categories", "visible": true}, {"type": "featured", "visible": true}, {"type": "highlights", "visible": true}, {"type": "menu", "visible": true}, {"type": "about", "visible": true}, {"type": "gallery", "visible": true}, {"type": "hours", "visible": true}, {"type": "contact", "visible": true}, {"type": "map", "visible": true}, {"type": "steps", "visible": false}]}'::jsonb),
  ('bakery-sweets', 'Cake Corner', 'Gulabi aur chocolate: bade cake photos, order kaise karein bhi dikhata hai', 'studio', 'shop', '{bakery_sweets}', 106, '{"colors": {"primary": "#c2417a", "accent": "#7b3f1d", "background": "#fff6f8", "text": "#42202f"}, "font": "playfair", "button_style": "pill", "menu_style": "grid", "show_search": true, "show_veg_filter": false, "hero": {"style": "split"}, "look": {"cards": "shadow", "tiles": "photo", "photo_shape": "square", "photos": "round", "hero_align": "left"}, "sections": [{"type": "announcement", "visible": true}, {"type": "hero", "visible": true}, {"type": "highlights", "visible": true}, {"type": "categories", "visible": true}, {"type": "featured", "visible": true}, {"type": "steps", "visible": true}, {"type": "menu", "visible": true}, {"type": "gallery", "visible": true}, {"type": "about", "visible": true}, {"type": "hours", "visible": true}, {"type": "contact", "visible": true}, {"type": "map", "visible": true}]}'::jsonb),
  ('stationery', 'School Bell', 'Peela aur neela: kitaab, copy, pen, brand se dhoondhein', 'catalog', 'shop', '{stationery}', 107, '{"colors": {"primary": "#2447c6", "accent": "#facc15", "background": "#fbfcff", "text": "#17214a"}, "font": "nunito", "button_style": "rounded", "menu_style": "grid", "show_search": true, "show_veg_filter": false, "hero": {"style": "split"}, "look": {"cards": "border", "tiles": "icon", "photo_shape": "square", "photo_fit": "contain", "headings": "underline"}, "sections": [{"type": "announcement", "visible": true}, {"type": "hero", "visible": true}, {"type": "highlights", "visible": true}, {"type": "categories", "visible": true}, {"type": "featured", "visible": true}, {"type": "menu", "visible": true}, {"type": "about", "visible": true}, {"type": "gallery", "visible": true}, {"type": "hours", "visible": true}, {"type": "contact", "visible": true}, {"type": "map", "visible": true}, {"type": "steps", "visible": false}]}'::jsonb),
  ('baby-kids', 'Nanhe Kadam', 'Halke rang, gol kone: bachchon ke kapde, toys, care', 'studio', 'shop', '{baby_kids}', 108, '{"colors": {"primary": "#e0628f", "accent": "#4fb3d9", "background": "#fffafc", "text": "#42324a"}, "font": "nunito", "button_style": "pill", "menu_style": "grid", "show_search": true, "show_veg_filter": false, "hero": {"style": "split"}, "look": {"cards": "shadow", "tiles": "photo", "photo_shape": "square", "photos": "round", "bands": "soft"}, "sections": [{"type": "announcement", "visible": true}, {"type": "hero", "visible": true}, {"type": "highlights", "visible": true}, {"type": "categories", "visible": true}, {"type": "featured", "visible": true}, {"type": "steps", "visible": true}, {"type": "menu", "visible": true}, {"type": "gallery", "visible": true}, {"type": "about", "visible": true}, {"type": "hours", "visible": true}, {"type": "contact", "visible": true}, {"type": "map", "visible": true}]}'::jsonb),
  ('pets', 'Happy Paws', 'Narangi aur teal, khush mizaaj: pet food aur saaman', 'studio', 'shop', '{pets}', 109, '{"colors": {"primary": "#e8712b", "accent": "#0f8b8d", "background": "#fff9f3", "text": "#3a2618"}, "font": "nunito", "button_style": "pill", "menu_style": "grid", "show_search": true, "show_veg_filter": false, "hero": {"style": "split"}, "look": {"cards": "shadow", "tiles": "icon", "photo_shape": "square", "photo_fit": "contain", "photos": "round"}, "sections": [{"type": "announcement", "visible": true}, {"type": "hero", "visible": true}, {"type": "highlights", "visible": true}, {"type": "categories", "visible": true}, {"type": "featured", "visible": true}, {"type": "steps", "visible": true}, {"type": "menu", "visible": true}, {"type": "gallery", "visible": true}, {"type": "about", "visible": true}, {"type": "hours", "visible": true}, {"type": "contact", "visible": true}, {"type": "map", "visible": true}]}'::jsonb),
  ('beauty', 'Glow Studio', 'Halka gulabi, patla font, bada photo: beauty aur cosmetics', 'boutique', 'shop', '{beauty}', 110, '{"colors": {"primary": "#b03a6b", "accent": "#d4a373", "background": "#fff8f6", "text": "#3c1f2d"}, "font": "playfair", "button_style": "pill", "menu_style": "grid", "show_search": true, "show_veg_filter": false, "hero": {"style": "split"}, "look": {"cards": "flat", "tiles": "photo", "photo_shape": "tall", "header": "centered", "hero_align": "center", "spacing": "airy"}, "sections": [{"type": "announcement", "visible": true}, {"type": "hero", "visible": true}, {"type": "categories", "visible": true}, {"type": "featured", "visible": true}, {"type": "menu", "visible": true}, {"type": "highlights", "visible": true}, {"type": "gallery", "visible": true}, {"type": "about", "visible": true}, {"type": "hours", "visible": true}, {"type": "contact", "visible": true}, {"type": "map", "visible": true}, {"type": "steps", "visible": false}]}'::jsonb),
  ('home-kitchen', 'Ghar Rasoi', 'Mitti jaisa garam rang: bartan, storage, kitchen ka saaman', 'boutique', 'shop', '{home_kitchen}', 111, '{"colors": {"primary": "#b4532a", "accent": "#5b7f5a", "background": "#fdf9f4", "text": "#3a271c"}, "font": "lora", "button_style": "rounded", "menu_style": "grid", "show_search": true, "show_veg_filter": false, "hero": {"style": "split"}, "look": {"cards": "shadow", "tiles": "photo", "photo_shape": "square", "photo_fit": "contain", "headings": "underline"}, "sections": [{"type": "announcement", "visible": true}, {"type": "hero", "visible": true}, {"type": "categories", "visible": true}, {"type": "featured", "visible": true}, {"type": "menu", "visible": true}, {"type": "highlights", "visible": true}, {"type": "gallery", "visible": true}, {"type": "about", "visible": true}, {"type": "hours", "visible": true}, {"type": "contact", "visible": true}, {"type": "map", "visible": true}, {"type": "steps", "visible": false}]}'::jsonb),
  ('hardware', 'Mistri Tools', 'Kaala aur peela, mazboot look: size, brand, specs saaf', 'catalog', 'shop', '{hardware}', 112, '{"colors": {"primary": "#d97706", "accent": "#1f2937", "background": "#fafaf9", "text": "#1c1917"}, "font": "montserrat", "button_style": "square", "menu_style": "list", "show_search": true, "show_veg_filter": false, "hero": {"style": "split"}, "look": {"cards": "border", "tiles": "icon", "photo_shape": "square", "photo_fit": "contain", "headings": "uppercase", "header": "brand"}, "sections": [{"type": "announcement", "visible": true}, {"type": "hero", "visible": true}, {"type": "highlights", "visible": true}, {"type": "categories", "visible": true}, {"type": "featured", "visible": true}, {"type": "menu", "visible": true}, {"type": "about", "visible": true}, {"type": "gallery", "visible": true}, {"type": "hours", "visible": true}, {"type": "contact", "visible": true}, {"type": "map", "visible": true}, {"type": "steps", "visible": false}]}'::jsonb),
  ('electrical', 'Bright Volt', 'Gehra neela aur bijli wala peela: watt, warranty, brand', 'catalog', 'shop', '{electrical}', 113, '{"colors": {"primary": "#1e40af", "accent": "#eab308", "background": "#f8fafc", "text": "#111c3d"}, "font": "montserrat", "button_style": "rounded", "menu_style": "list", "show_search": true, "show_veg_filter": false, "hero": {"style": "split"}, "look": {"cards": "border", "tiles": "icon", "photo_shape": "square", "photo_fit": "contain", "headings": "uppercase"}, "sections": [{"type": "announcement", "visible": true}, {"type": "hero", "visible": true}, {"type": "highlights", "visible": true}, {"type": "categories", "visible": true}, {"type": "featured", "visible": true}, {"type": "menu", "visible": true}, {"type": "about", "visible": true}, {"type": "gallery", "visible": true}, {"type": "hours", "visible": true}, {"type": "contact", "visible": true}, {"type": "map", "visible": true}, {"type": "steps", "visible": false}]}'::jsonb),
  ('plumbing', 'Aqua Fit', 'Paani jaisa teal: pipe, nal, sanitary, size ke saath', 'catalog', 'shop', '{plumbing}', 114, '{"colors": {"primary": "#0e7490", "accent": "#06b6d4", "background": "#f4fbfd", "text": "#0f2f3a"}, "font": "poppins", "button_style": "rounded", "menu_style": "list", "show_search": true, "show_veg_filter": false, "hero": {"style": "split"}, "look": {"cards": "border", "tiles": "icon", "photo_shape": "square", "photo_fit": "contain"}, "sections": [{"type": "announcement", "visible": true}, {"type": "hero", "visible": true}, {"type": "highlights", "visible": true}, {"type": "categories", "visible": true}, {"type": "featured", "visible": true}, {"type": "menu", "visible": true}, {"type": "about", "visible": true}, {"type": "gallery", "visible": true}, {"type": "hours", "visible": true}, {"type": "contact", "visible": true}, {"type": "map", "visible": true}, {"type": "steps", "visible": false}]}'::jsonb),
  ('sports-toys', 'Game On', 'Tez laal aur neela: khel, fitness, khilone', 'studio', 'shop', '{sports_toys}', 115, '{"colors": {"primary": "#dc2f45", "accent": "#2563eb", "background": "#fffdf9", "text": "#1f2233"}, "font": "montserrat", "button_style": "pill", "menu_style": "grid", "show_search": true, "show_veg_filter": false, "hero": {"style": "split"}, "look": {"cards": "shadow", "tiles": "photo", "photo_shape": "square", "photo_fit": "contain", "headings": "uppercase"}, "sections": [{"type": "announcement", "visible": true}, {"type": "hero", "visible": true}, {"type": "highlights", "visible": true}, {"type": "categories", "visible": true}, {"type": "featured", "visible": true}, {"type": "steps", "visible": true}, {"type": "menu", "visible": true}, {"type": "gallery", "visible": true}, {"type": "about", "visible": true}, {"type": "hours", "visible": true}, {"type": "contact", "visible": true}, {"type": "map", "visible": true}]}'::jsonb),
  ('automobile', 'Auto Garage', 'Kaala aur laal: gaadi ke parts, model aur specs ke saath', 'catalog', 'shop', '{automobile}', 116, '{"colors": {"primary": "#e02d2d", "accent": "#f59e0b", "background": "#101216", "text": "#f3f4f6"}, "font": "montserrat", "button_style": "square", "menu_style": "list", "show_search": true, "show_veg_filter": false, "hero": {"style": "split"}, "look": {"cards": "flat", "tiles": "icon", "photo_shape": "square", "photo_fit": "contain", "headings": "uppercase"}, "sections": [{"type": "announcement", "visible": true}, {"type": "hero", "visible": true}, {"type": "highlights", "visible": true}, {"type": "categories", "visible": true}, {"type": "featured", "visible": true}, {"type": "menu", "visible": true}, {"type": "about", "visible": true}, {"type": "gallery", "visible": true}, {"type": "hours", "visible": true}, {"type": "contact", "visible": true}, {"type": "map", "visible": true}, {"type": "steps", "visible": false}]}'::jsonb),
  ('agri', 'Kisan Seva', 'Kheti ka hara aur mitti: beej, khaad, tools', 'catalog', 'shop', '{agri}', 117, '{"colors": {"primary": "#3f7d20", "accent": "#b7791f", "background": "#fbfaf3", "text": "#26331a"}, "font": "nunito", "button_style": "rounded", "menu_style": "list", "show_search": true, "show_veg_filter": false, "hero": {"style": "split"}, "look": {"cards": "border", "tiles": "icon", "photo_shape": "square", "photo_fit": "contain", "headings": "underline", "header": "brand"}, "sections": [{"type": "announcement", "visible": true}, {"type": "hero", "visible": true}, {"type": "highlights", "visible": true}, {"type": "categories", "visible": true}, {"type": "featured", "visible": true}, {"type": "menu", "visible": true}, {"type": "about", "visible": true}, {"type": "gallery", "visible": true}, {"type": "hours", "visible": true}, {"type": "contact", "visible": true}, {"type": "map", "visible": true}, {"type": "steps", "visible": false}]}'::jsonb),
  ('pooja', 'Shubh Aarambh', 'Kesari aur kumkum: pooja saamagri, kit, murti', 'market', 'shop', '{pooja}', 118, '{"colors": {"primary": "#b91c1c", "accent": "#f59e0b", "background": "#fff9ec", "text": "#451a0a"}, "font": "lora", "button_style": "rounded", "menu_style": "grid", "show_search": true, "show_veg_filter": false, "hero": {"style": "split"}, "look": {"cards": "shadow", "tiles": "photo", "photo_shape": "square", "headings": "underline", "hero_align": "center", "header": "centered", "bands": "soft"}, "sections": [{"type": "announcement", "visible": true}, {"type": "hero", "visible": true}, {"type": "categories", "visible": true}, {"type": "featured", "visible": true}, {"type": "highlights", "visible": true}, {"type": "menu", "visible": true}, {"type": "about", "visible": true}, {"type": "gallery", "visible": true}, {"type": "hours", "visible": true}, {"type": "contact", "visible": true}, {"type": "map", "visible": true}, {"type": "steps", "visible": false}]}'::jsonb),
  ('cleaning', 'Chamak', 'Neela aur nimbu: saaf suthra, jaldi khareedne wala', 'market', 'shop', '{cleaning}', 119, '{"colors": {"primary": "#0284c7", "accent": "#84cc16", "background": "#f5fbff", "text": "#0f2c40"}, "font": "poppins", "button_style": "rounded", "menu_style": "grid", "show_search": true, "show_veg_filter": false, "hero": {"style": "split"}, "look": {"cards": "border", "tiles": "icon", "photo_shape": "square", "photo_fit": "contain", "spacing": "compact"}, "sections": [{"type": "announcement", "visible": true}, {"type": "hero", "visible": true}, {"type": "categories", "visible": true}, {"type": "featured", "visible": true}, {"type": "highlights", "visible": true}, {"type": "menu", "visible": true}, {"type": "about", "visible": true}, {"type": "gallery", "visible": true}, {"type": "hours", "visible": true}, {"type": "contact", "visible": true}, {"type": "map", "visible": true}, {"type": "steps", "visible": false}]}'::jsonb),
  ('ice-cream', 'Thanda Scoop', 'Candy rang, gol photos: ice cream aur frozen', 'studio', 'shop', '{ice_cream}', 120, '{"colors": {"primary": "#d6409f", "accent": "#22b8cf", "background": "#fff7fc", "text": "#3f1d45"}, "font": "nunito", "button_style": "pill", "menu_style": "grid", "show_search": true, "show_veg_filter": false, "hero": {"style": "split"}, "look": {"cards": "shadow", "tiles": "photo", "photo_shape": "square", "photos": "round", "bands": "strong"}, "sections": [{"type": "announcement", "visible": true}, {"type": "hero", "visible": true}, {"type": "highlights", "visible": true}, {"type": "categories", "visible": true}, {"type": "featured", "visible": true}, {"type": "steps", "visible": true}, {"type": "menu", "visible": true}, {"type": "gallery", "visible": true}, {"type": "about", "visible": true}, {"type": "hours", "visible": true}, {"type": "contact", "visible": true}, {"type": "map", "visible": true}]}'::jsonb),
  ('gifts-flowers', 'Phool Aur Pyaar', 'Gulab aur patti hara: bouquet, gift, message ke saath', 'studio', 'shop', '{gifts_flowers}', 121, '{"colors": {"primary": "#be3455", "accent": "#3f7d58", "background": "#fff8f7", "text": "#3f1a26"}, "font": "playfair", "button_style": "pill", "menu_style": "grid", "show_search": true, "show_veg_filter": false, "hero": {"style": "split"}, "look": {"cards": "shadow", "tiles": "photo", "photo_shape": "tall", "photos": "round", "hero_align": "left"}, "sections": [{"type": "announcement", "visible": true}, {"type": "hero", "visible": true}, {"type": "highlights", "visible": true}, {"type": "categories", "visible": true}, {"type": "featured", "visible": true}, {"type": "steps", "visible": true}, {"type": "menu", "visible": true}, {"type": "gallery", "visible": true}, {"type": "about", "visible": true}, {"type": "hours", "visible": true}, {"type": "contact", "visible": true}, {"type": "map", "visible": true}]}'::jsonb),
  ('personalised', 'Yaadein Frame', 'Lakdi aur cream: photo frame, mug, naam wale gifts', 'studio', 'shop', '{personalised}', 122, '{"colors": {"primary": "#7a5230", "accent": "#c98b3b", "background": "#fbf6ef", "text": "#33251a"}, "font": "lora", "button_style": "rounded", "menu_style": "grid", "show_search": true, "show_veg_filter": false, "hero": {"style": "split"}, "look": {"cards": "shadow", "tiles": "photo", "photo_shape": "square", "headings": "underline"}, "sections": [{"type": "announcement", "visible": true}, {"type": "hero", "visible": true}, {"type": "highlights", "visible": true}, {"type": "categories", "visible": true}, {"type": "featured", "visible": true}, {"type": "steps", "visible": true}, {"type": "menu", "visible": true}, {"type": "gallery", "visible": true}, {"type": "about", "visible": true}, {"type": "hours", "visible": true}, {"type": "contact", "visible": true}, {"type": "map", "visible": true}]}'::jsonb),
  ('printing', 'Print Point', 'CMYK jaise tez rang: card, banner, sticker, photo print', 'studio', 'shop', '{printing}', 123, '{"colors": {"primary": "#6d28d9", "accent": "#f43f8e", "background": "#fbfaff", "text": "#221a3d"}, "font": "montserrat", "button_style": "rounded", "menu_style": "grid", "show_search": true, "show_veg_filter": false, "hero": {"style": "split"}, "look": {"cards": "shadow", "tiles": "icon", "photo_shape": "wide", "headings": "uppercase"}, "sections": [{"type": "announcement", "visible": true}, {"type": "hero", "visible": true}, {"type": "highlights", "visible": true}, {"type": "categories", "visible": true}, {"type": "featured", "visible": true}, {"type": "steps", "visible": true}, {"type": "menu", "visible": true}, {"type": "gallery", "visible": true}, {"type": "about", "visible": true}, {"type": "hours", "visible": true}, {"type": "contact", "visible": true}, {"type": "map", "visible": true}]}'::jsonb),
  ('electronics', 'Tech Zone', 'Saaf neela, specs aur warranty upar: mobile, TV, gadgets', 'catalog', 'shop', '{electronics}', 124, '{"colors": {"primary": "#2563eb", "accent": "#06b6d4", "background": "#f7f9fc", "text": "#0f172a"}, "font": "poppins", "button_style": "rounded", "menu_style": "grid", "show_search": true, "show_veg_filter": false, "hero": {"style": "split"}, "look": {"cards": "shadow", "tiles": "photo", "photo_shape": "square", "photo_fit": "contain"}, "sections": [{"type": "announcement", "visible": true}, {"type": "hero", "visible": true}, {"type": "highlights", "visible": true}, {"type": "categories", "visible": true}, {"type": "featured", "visible": true}, {"type": "menu", "visible": true}, {"type": "about", "visible": true}, {"type": "gallery", "visible": true}, {"type": "hours", "visible": true}, {"type": "contact", "visible": true}, {"type": "map", "visible": true}, {"type": "steps", "visible": false}]}'::jsonb),
  ('footwear', 'Step Up', 'Kaala, safed aur narangi: size chunna aasaan, bade joote photos', 'boutique', 'shop', '{footwear}', 125, '{"colors": {"primary": "#111827", "accent": "#f97316", "background": "#ffffff", "text": "#111827"}, "font": "montserrat", "button_style": "square", "menu_style": "grid", "show_search": true, "show_veg_filter": false, "hero": {"style": "split"}, "look": {"cards": "flat", "tiles": "photo", "photo_shape": "square", "photo_fit": "contain", "headings": "uppercase"}, "sections": [{"type": "announcement", "visible": true}, {"type": "hero", "visible": true}, {"type": "categories", "visible": true}, {"type": "featured", "visible": true}, {"type": "menu", "visible": true}, {"type": "highlights", "visible": true}, {"type": "gallery", "visible": true}, {"type": "about", "visible": true}, {"type": "hours", "visible": true}, {"type": "contact", "visible": true}, {"type": "map", "visible": true}, {"type": "steps", "visible": false}]}'::jsonb),
  ('jewellery', 'Swarna', 'Gehra maroon aur sona: haar, bangles, rings ka shahi look', 'boutique', 'shop', '{jewellery}', 126, '{"colors": {"primary": "#d4a437", "accent": "#f3d58a", "background": "#2a0d16", "text": "#fbf1df"}, "font": "playfair", "button_style": "square", "menu_style": "grid", "show_search": true, "show_veg_filter": false, "hero": {"style": "split"}, "look": {"cards": "flat", "tiles": "photo", "photo_shape": "tall", "header": "centered", "hero_align": "center", "spacing": "airy", "headings": "underline"}, "sections": [{"type": "announcement", "visible": true}, {"type": "hero", "visible": true}, {"type": "categories", "visible": true}, {"type": "featured", "visible": true}, {"type": "menu", "visible": true}, {"type": "highlights", "visible": true}, {"type": "gallery", "visible": true}, {"type": "about", "visible": true}, {"type": "hours", "visible": true}, {"type": "contact", "visible": true}, {"type": "map", "visible": true}, {"type": "steps", "visible": false}]}'::jsonb),
  ('watches', 'Time House', 'Raat jaisa neela aur copper: ghadi aur accessories', 'boutique', 'shop', '{watches}', 127, '{"colors": {"primary": "#c58b5a", "accent": "#e7c7a3", "background": "#0f1b2d", "text": "#f1f5f9"}, "font": "playfair", "button_style": "square", "menu_style": "grid", "show_search": true, "show_veg_filter": false, "hero": {"style": "split"}, "look": {"cards": "flat", "tiles": "photo", "photo_shape": "square", "photo_fit": "contain", "header": "centered", "spacing": "airy"}, "sections": [{"type": "announcement", "visible": true}, {"type": "hero", "visible": true}, {"type": "categories", "visible": true}, {"type": "featured", "visible": true}, {"type": "menu", "visible": true}, {"type": "highlights", "visible": true}, {"type": "gallery", "visible": true}, {"type": "about", "visible": true}, {"type": "hours", "visible": true}, {"type": "contact", "visible": true}, {"type": "map", "visible": true}, {"type": "steps", "visible": false}]}'::jsonb),
  ('bags', 'Travel Tan', 'Leather jaisa bhoora: bag, purse, trolley', 'boutique', 'shop', '{bags}', 128, '{"colors": {"primary": "#8b5e34", "accent": "#2f5d62", "background": "#fcf8f3", "text": "#2e2118"}, "font": "lora", "button_style": "rounded", "menu_style": "grid", "show_search": true, "show_veg_filter": false, "hero": {"style": "split"}, "look": {"cards": "flat", "tiles": "photo", "photo_shape": "tall", "spacing": "airy", "headings": "normal"}, "sections": [{"type": "announcement", "visible": true}, {"type": "hero", "visible": true}, {"type": "categories", "visible": true}, {"type": "featured", "visible": true}, {"type": "menu", "visible": true}, {"type": "highlights", "visible": true}, {"type": "gallery", "visible": true}, {"type": "about", "visible": true}, {"type": "hours", "visible": true}, {"type": "contact", "visible": true}, {"type": "map", "visible": true}, {"type": "steps", "visible": false}]}'::jsonb),
  ('furniture', 'Lakdi Ghar', 'Sage aur lakdi: sofa, bed, decor, bade photos aur naap', 'boutique', 'shop', '{furniture}', 129, '{"colors": {"primary": "#5f6f52", "accent": "#a9714b", "background": "#faf8f3", "text": "#2c2f26"}, "font": "lora", "button_style": "square", "menu_style": "grid", "show_search": true, "show_veg_filter": false, "hero": {"style": "banner"}, "look": {"cards": "flat", "tiles": "photo", "photo_shape": "wide", "spacing": "airy", "headings": "underline", "hero_tone": "light"}, "sections": [{"type": "announcement", "visible": true}, {"type": "hero", "visible": true}, {"type": "categories", "visible": true}, {"type": "featured", "visible": true}, {"type": "menu", "visible": true}, {"type": "highlights", "visible": true}, {"type": "gallery", "visible": true}, {"type": "about", "visible": true}, {"type": "hours", "visible": true}, {"type": "contact", "visible": true}, {"type": "map", "visible": true}, {"type": "steps", "visible": false}]}'::jsonb),
  ('quick-shop', 'Quick Shop', 'Peela aur kaala, 10 second mein cart: roz ki dukaan ke liye', 'market', 'shop', '{kirana,dairy,ice_cream,cleaning,bakery_sweets,vegetables_fruits,meat_fish,stationery,pets}', 201, '{"colors": {"primary": "#facc15", "accent": "#16a34a", "background": "#ffffff", "text": "#18181b"}, "font": "poppins", "button_style": "rounded", "menu_style": "grid", "show_search": true, "show_veg_filter": false, "hero": {"style": "split"}, "look": {"cards": "border", "tiles": "icon", "photo_shape": "square", "photo_fit": "contain", "spacing": "compact", "header": "brand"}, "sections": [{"type": "announcement", "visible": true}, {"type": "hero", "visible": true}, {"type": "categories", "visible": true}, {"type": "featured", "visible": true}, {"type": "highlights", "visible": true}, {"type": "menu", "visible": true}, {"type": "about", "visible": true}, {"type": "gallery", "visible": true}, {"type": "hours", "visible": true}, {"type": "contact", "visible": true}, {"type": "map", "visible": true}, {"type": "steps", "visible": false}]}'::jsonb),
  ('fresh-farm', 'Fresh Farm', 'Khet jaisa halka hara aur mitti: taaza cheezon ke liye', 'market', 'shop', '{vegetables_fruits,kirana,dairy,dry_fruits,meat_fish,agri}', 202, '{"colors": {"primary": "#4d7c0f", "accent": "#d97706", "background": "#fdfcf4", "text": "#29320f"}, "font": "lora", "button_style": "rounded", "menu_style": "grid", "show_search": true, "show_veg_filter": false, "hero": {"style": "split"}, "look": {"cards": "flat", "tiles": "photo", "photo_shape": "square", "photos": "round", "headings": "underline"}, "sections": [{"type": "announcement", "visible": true}, {"type": "hero", "visible": true}, {"type": "categories", "visible": true}, {"type": "featured", "visible": true}, {"type": "highlights", "visible": true}, {"type": "menu", "visible": true}, {"type": "about", "visible": true}, {"type": "gallery", "visible": true}, {"type": "hours", "visible": true}, {"type": "contact", "visible": true}, {"type": "map", "visible": true}, {"type": "steps", "visible": false}]}'::jsonb),
  ('clean-home', 'Clean Home', 'Halka neela, khula khula: ghar ke saaman ke liye', 'market', 'shop', '{cleaning,home_kitchen,plumbing,pets,electrical,baby_kids,dairy}', 203, '{"colors": {"primary": "#0369a1", "accent": "#14b8a6", "background": "#ffffff", "text": "#0c2a3f"}, "font": "nunito", "button_style": "rounded", "menu_style": "grid", "show_search": true, "show_veg_filter": false, "hero": {"style": "split"}, "look": {"cards": "shadow", "tiles": "icon", "photo_shape": "square", "photo_fit": "contain", "bands": "soft"}, "sections": [{"type": "announcement", "visible": true}, {"type": "hero", "visible": true}, {"type": "categories", "visible": true}, {"type": "featured", "visible": true}, {"type": "highlights", "visible": true}, {"type": "menu", "visible": true}, {"type": "about", "visible": true}, {"type": "gallery", "visible": true}, {"type": "hours", "visible": true}, {"type": "contact", "visible": true}, {"type": "map", "visible": true}, {"type": "steps", "visible": false}]}'::jsonb),
  ('royal-gold', 'Royal Gold', 'Kaala aur sona, tyohaar aur shaadi jaisa', 'boutique', 'shop', '{jewellery,watches,dry_fruits,gifts_flowers,pooja,furniture,bags,bakery_sweets}', 204, '{"colors": {"primary": "#d4af37", "accent": "#b45309", "background": "#14110f", "text": "#f7efe0"}, "font": "playfair", "button_style": "square", "menu_style": "grid", "show_search": true, "show_veg_filter": false, "hero": {"style": "split"}, "look": {"cards": "flat", "tiles": "photo", "photo_shape": "square", "header": "centered", "hero_align": "center", "spacing": "airy", "headings": "uppercase"}, "sections": [{"type": "announcement", "visible": true}, {"type": "hero", "visible": true}, {"type": "categories", "visible": true}, {"type": "featured", "visible": true}, {"type": "menu", "visible": true}, {"type": "highlights", "visible": true}, {"type": "gallery", "visible": true}, {"type": "about", "visible": true}, {"type": "hours", "visible": true}, {"type": "contact", "visible": true}, {"type": "map", "visible": true}, {"type": "steps", "visible": false}]}'::jsonb),
  ('soft-blush', 'Soft Blush', 'Halka peach aur gulabi, fashion page jaisa', 'boutique', 'shop', '{beauty,baby_kids,bags,footwear,gifts_flowers,jewellery,bakery_sweets,personalised}', 205, '{"colors": {"primary": "#c15b6c", "accent": "#8fa998", "background": "#fff9f6", "text": "#402a2e"}, "font": "lora", "button_style": "pill", "menu_style": "grid", "show_search": true, "show_veg_filter": false, "hero": {"style": "split"}, "look": {"cards": "flat", "tiles": "photo", "photo_shape": "tall", "header": "centered", "spacing": "airy"}, "sections": [{"type": "announcement", "visible": true}, {"type": "hero", "visible": true}, {"type": "categories", "visible": true}, {"type": "featured", "visible": true}, {"type": "menu", "visible": true}, {"type": "highlights", "visible": true}, {"type": "gallery", "visible": true}, {"type": "about", "visible": true}, {"type": "hours", "visible": true}, {"type": "contact", "visible": true}, {"type": "map", "visible": true}, {"type": "steps", "visible": false}]}'::jsonb),
  ('street-style', 'Street Style', 'Kaala aur neon hara, bold aur young', 'boutique', 'shop', '{footwear,bags,watches,sports_toys,electronics,beauty}', 206, '{"colors": {"primary": "#a3e635", "accent": "#22d3ee", "background": "#0b0d0c", "text": "#f4f7f2"}, "font": "montserrat", "button_style": "pill", "menu_style": "grid", "show_search": true, "show_veg_filter": false, "hero": {"style": "split"}, "look": {"cards": "flat", "tiles": "photo", "photo_shape": "square", "photo_fit": "contain", "headings": "uppercase"}, "sections": [{"type": "announcement", "visible": true}, {"type": "hero", "visible": true}, {"type": "categories", "visible": true}, {"type": "featured", "visible": true}, {"type": "menu", "visible": true}, {"type": "highlights", "visible": true}, {"type": "gallery", "visible": true}, {"type": "about", "visible": true}, {"type": "hours", "visible": true}, {"type": "contact", "visible": true}, {"type": "map", "visible": true}, {"type": "steps", "visible": false}]}'::jsonb),
  ('tech-night', 'Tech Night', 'Gehra navy aur cyan, gadgets aur gaadi ke liye', 'catalog', 'shop', '{electronics,automobile,electrical,hardware,watches,sports_toys,printing}', 207, '{"colors": {"primary": "#22d3ee", "accent": "#a78bfa", "background": "#0b1220", "text": "#e8eef8"}, "font": "poppins", "button_style": "rounded", "menu_style": "grid", "show_search": true, "show_veg_filter": false, "hero": {"style": "split"}, "look": {"cards": "flat", "tiles": "icon", "photo_shape": "square", "photo_fit": "contain"}, "sections": [{"type": "announcement", "visible": true}, {"type": "hero", "visible": true}, {"type": "highlights", "visible": true}, {"type": "categories", "visible": true}, {"type": "featured", "visible": true}, {"type": "menu", "visible": true}, {"type": "about", "visible": true}, {"type": "gallery", "visible": true}, {"type": "hours", "visible": true}, {"type": "contact", "visible": true}, {"type": "map", "visible": true}, {"type": "steps", "visible": false}]}'::jsonb),
  ('pro-tools', 'Pro Supply', 'Safed aur steel, dealer jaisa: size, specs aur bulk order', 'catalog', 'shop', '{hardware,plumbing,electrical,automobile,agri,home_kitchen,furniture,cleaning}', 208, '{"colors": {"primary": "#334155", "accent": "#ea580c", "background": "#ffffff", "text": "#0f172a"}, "font": "system", "button_style": "square", "menu_style": "list", "show_search": true, "show_veg_filter": false, "hero": {"style": "split"}, "look": {"cards": "border", "tiles": "icon", "photo_shape": "square", "photo_fit": "contain", "spacing": "compact"}, "sections": [{"type": "announcement", "visible": true}, {"type": "hero", "visible": true}, {"type": "highlights", "visible": true}, {"type": "categories", "visible": true}, {"type": "featured", "visible": true}, {"type": "menu", "visible": true}, {"type": "about", "visible": true}, {"type": "gallery", "visible": true}, {"type": "hours", "visible": true}, {"type": "contact", "visible": true}, {"type": "map", "visible": true}, {"type": "steps", "visible": false}]}'::jsonb),
  ('happy-play', 'Happy Play', 'Rang birange, gol aur mazedaar', 'studio', 'shop', '{sports_toys,baby_kids,stationery,pets,ice_cream,personalised}', 209, '{"colors": {"primary": "#7c3aed", "accent": "#f59e0b", "background": "#fffdf5", "text": "#2e1f4d"}, "font": "nunito", "button_style": "pill", "menu_style": "grid", "show_search": true, "show_veg_filter": false, "hero": {"style": "split"}, "look": {"cards": "shadow", "tiles": "photo", "photo_shape": "square", "photos": "round", "bands": "soft", "headings": "underline"}, "sections": [{"type": "announcement", "visible": true}, {"type": "hero", "visible": true}, {"type": "highlights", "visible": true}, {"type": "categories", "visible": true}, {"type": "featured", "visible": true}, {"type": "steps", "visible": true}, {"type": "menu", "visible": true}, {"type": "gallery", "visible": true}, {"type": "about", "visible": true}, {"type": "hours", "visible": true}, {"type": "contact", "visible": true}, {"type": "map", "visible": true}]}'::jsonb),
  ('craft-studio', 'Craft Studio', 'Kraft paper jaisa, haath se bani cheezon ke liye', 'studio', 'shop', '{personalised,printing,gifts_flowers,stationery,home_kitchen,furniture,pooja,agri}', 210, '{"colors": {"primary": "#9a3412", "accent": "#4d7c0f", "background": "#fbf5ea", "text": "#3b2a1a"}, "font": "lora", "button_style": "rounded", "menu_style": "grid", "show_search": true, "show_veg_filter": false, "hero": {"style": "split"}, "look": {"cards": "border", "tiles": "photo", "photo_shape": "square", "headings": "underline"}, "sections": [{"type": "announcement", "visible": true}, {"type": "hero", "visible": true}, {"type": "highlights", "visible": true}, {"type": "categories", "visible": true}, {"type": "featured", "visible": true}, {"type": "steps", "visible": true}, {"type": "menu", "visible": true}, {"type": "gallery", "visible": true}, {"type": "about", "visible": true}, {"type": "hours", "visible": true}, {"type": "contact", "visible": true}, {"type": "map", "visible": true}]}'::jsonb)
on conflict (key) do nothing;

-- ---------------------------------------------------------------- 3. promises a shop can show; it picks them itself, nothing is promised for it
create or replace function public.website_highlight_list()
returns table(pos int, key text, text text, categories text[]) language sql immutable set search_path = '' as $$
  values
    (1, 'fresh_daily', 'Fresh stock every day', '{vegetables_fruits,dairy,bakery_sweets,meat_fish,gifts_flowers,kirana,pooja}'::text[]),
    (2, 'hand_picked', 'Hand-picked quality', '{vegetables_fruits,dry_fruits,gifts_flowers,jewellery,furniture}'::text[]),
    (3, 'exact_weight', 'Correct weight, every time', '{kirana,vegetables_fruits,dry_fruits,meat_fish}'::text[]),
    (4, 'cut_clean', 'Cleaned and cut for you', '{vegetables_fruits,meat_fish}'::text[]),
    (5, 'kept_cold', 'Kept cold until delivery', '{dairy,ice_cream,meat_fish}'::text[]),
    (6, 'fssai', 'FSSAI registered', '{kirana,dairy,bakery_sweets,meat_fish,ice_cream,dry_fruits}'::text[]),
    (7, 'own_kitchen', 'Made in our own kitchen', '{bakery_sweets}'::text[]),
    (8, 'eggless', 'Eggless options', '{bakery_sweets}'::text[]),
    (9, 'all_veg', 'Only vegetarian', '{bakery_sweets,kirana,ice_cream}'::text[]),
    (10, 'made_to_order', 'Made to order', '{bakery_sweets,gifts_flowers,personalised,printing,jewellery,furniture}'::text[]),
    (11, 'custom_design', 'Your own design', '{personalised,printing,jewellery,gifts_flowers,furniture,bakery_sweets}'::text[]),
    (12, 'proof_first', 'You see it before we print', '{printing,personalised}'::text[]),
    (13, 'gift_wrap', 'Gift wrapping', '{gifts_flowers,personalised,dry_fruits,watches,jewellery,sports_toys,beauty,baby_kids}'::text[]),
    (14, 'same_day', 'Same-day delivery', '{gifts_flowers,bakery_sweets,kirana,printing,cleaning,pets,ice_cream,dairy,pooja}'::text[]),
    (15, 'original_brands', 'Original brands only', '{electronics,beauty,footwear,watches,bags,electrical,automobile,sports_toys,pets,cleaning,kirana}'::text[]),
    (16, 'warranty', 'Brand warranty', '{electronics,electrical,watches,plumbing,hardware,home_kitchen,automobile,furniture,bags}'::text[]),
    (17, 'gst_bill', 'GST bill', '{electronics,hardware,electrical,plumbing,automobile,furniture,printing,agri,stationery,home_kitchen,cleaning}'::text[]),
    (18, 'easy_exchange', 'Easy exchange', '{footwear,bags,baby_kids,sports_toys,home_kitchen,watches,stationery,beauty,pets,hardware,electrical}'::text[]),
    (19, 'size_help', 'Help with the right size', '{footwear,baby_kids,jewellery,plumbing,hardware}'::text[]),
    (20, 'installation', 'Fitting and installation', '{electronics,electrical,plumbing,furniture,automobile,hardware}'::text[]),
    (21, 'repair', 'Repair and service', '{electronics,watches,automobile,footwear,electrical,bags,jewellery}'::text[]),
    (22, 'expert_help', 'Expert advice', '{agri,pets,beauty,electronics,hardware,electrical,plumbing,sports_toys,automobile}'::text[]),
    (23, 'bulk_rates', 'Bulk and wholesale rates', '{kirana,hardware,electrical,plumbing,agri,stationery,printing,cleaning,dry_fruits,pooja,home_kitchen}'::text[]),
    (24, 'hallmark', 'BIS hallmarked gold', '{jewellery}'::text[]),
    (25, 'certificate', 'Certificate with every piece', '{jewellery}'::text[]),
    (26, 'licensed', 'Licensed dealer', '{agri,automobile,electronics}'::text[]),
    (27, 'safe_kids', 'Safe for children', '{baby_kids,sports_toys,stationery}'::text[]),
    (28, 'book_lists', 'School book lists packed', '{stationery}'::text[]),
    (29, 'pooja_kits', 'Complete pooja kits', '{pooja}'::text[]),
    (30, 'party_orders', 'Party and event orders', '{bakery_sweets,ice_cream,gifts_flowers,dry_fruits,printing,pooja,dairy,vegetables_fruits,meat_fish}'::text[]),
    (31, 'home_try', 'See it at home before you pay', '{furniture,bags,beauty}'::text[])
$$;
revoke all on function public.website_highlight_list() from public, anon, authenticated;

CREATE OR REPLACE FUNCTION public.website_clean_design(p jsonb, p_base jsonb DEFAULT '{}'::jsonb, p_vendor_id uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  d jsonb := coalesce(p, '{}'::jsonb); b jsonb := coalesce(p_base, '{}'::jsonb); res jsonb := '{}'::jsonb;
  colors jsonb := '{}'::jsonb; k text; v text; hero jsonb := '{}'::jsonb; secs jsonb := '[]'::jsonb; s jsonb; t text;
  look jsonb := '{}'::jsonb; labels jsonb := '{}'::jsonb; opts jsonb := '{"header": ["bar", "centered", "brand"], "cards": ["border", "shadow", "flat"], "headings": ["normal", "uppercase", "underline"], "bands": ["plain", "soft", "strong"], "spacing": ["normal", "airy", "compact"], "hero_align": ["left", "center"], "hero_tone": ["dark", "brand", "light"], "photos": ["soft", "square", "round"], "motion": ["none", "fade", "rise"], "tiles": ["photo", "icon", "chip"], "photo_shape": ["wide", "square", "tall"], "photo_fit": ["cover", "contain"]}';
  seen text[] := '{}'; all_types text[] := array['announcement','hero','featured','menu','gallery','about','hours','contact','map','categories','highlights','steps'];
  feat uuid[] := '{}'; gal text[] := '{}'; x text; high text[] := '{}';
begin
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
  -- the finer look: every choice comes from a fixed list; what was never chosen stays out and the website looks as before
  for k in select jsonb_object_keys(opts) loop
    v := coalesce(d #>> array['look', k], b #>> array['look', k]);
    if v is not null then
      if not (opts->k ? v) then raise exception 'Look mein ye chunav nahi hai: %', k; end if;
      look := look || jsonb_build_object(k, v);
    end if;
  end loop;
  if look <> '{}'::jsonb then res := res || jsonb_build_object('look', look); end if;
  foreach k in array array['featured','menu','gallery','about','hours','contact','map','categories','highlights','steps'] loop
    v := nullif(trim(regexp_replace(coalesce(d #>> array['labels', k], b #>> array['labels', k], ''), '[<>{}]', '', 'g')), '');
    if v is not null then
      if length(v) > 32 then raise exception 'Heading 32 akshar tak ho.'; end if;
      labels := labels || jsonb_build_object(k, v);
    end if;
  end loop;
  if labels <> '{}'::jsonb then res := res || jsonb_build_object('labels', labels); end if;
  -- specials and gallery that were not sent stay as they are
  if not d ? 'featured_product_ids' then d := d || jsonb_build_object('featured_product_ids', b->'featured_product_ids'); end if;
  if not d ? 'gallery' then d := d || jsonb_build_object('gallery', b->'gallery'); end if;
  if not d ? 'highlights' then d := d || jsonb_build_object('highlights', b->'highlights'); end if;
  if jsonb_typeof(d->'highlights') = 'array' then
    if jsonb_array_length(d->'highlights') > 6 then raise exception 'Khaas baatein 6 tak chun sakte hain.'; end if;
    for x in select * from jsonb_array_elements_text(d->'highlights') loop
      if exists (select 1 from public.website_highlight_list() h where h.key = x) and not (x = any (high)) then high := high || x; end if;
    end loop;
  end if;
  res := res || jsonb_build_object('highlights', to_jsonb(high));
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
end $function$;

create or replace function public.website_template_for(st public.vendor_storefronts)
returns public.website_templates language sql stable security definer set search_path = '' as $$
  select coalesce(
    (select t from public.website_templates t where t.id = st.template_id),
    -- nothing chosen yet: the design made for the shop's own category comes first
    (select t from public.website_templates t
       join public.vendors v on v.id = st.vendor_id
      where public.website_template_fits(t, v) and t.requires_plan is null
      order by (t.categories is null), cardinality(t.categories), t.sort_order, t.name limit 1),
    (select t from public.website_templates t where t.is_active order by t.sort_order, t.name limit 1))
$$;

CREATE OR REPLACE FUNCTION public.vendor_save_website_design(p_design jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare st public.vendor_storefronts := public.vendor_my_storefront_for_update(); t public.website_templates;
begin
  t := public.website_template_for(st);
  -- an AI design brings its template along
  if p_design ? 'template' and p_design->>'template' is distinct from t.key then
    select * into t from public.website_templates x where x.key = p_design->>'template' and public.website_template_open(x, st)
       and public.website_template_fits(x, (select v from public.vendors v where v.id = st.vendor_id));
    if t.id is null then raise exception 'Ye template ab nahi hai.'; end if;
    update public.vendor_storefronts set template_id = t.id where id = st.id;
  end if;
  update public.vendor_storefronts set draft_design = public.website_clean_design(p_design, coalesce(draft_design, t.defaults), st.vendor_id)
   where id = st.id;
  return public.vendor_get_website_design();
end $function$;

CREATE OR REPLACE FUNCTION public.vendor_apply_website_template(p_template_key text, p_keep_content boolean DEFAULT true)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare st public.vendor_storefronts := public.vendor_my_storefront_for_update(); t public.website_templates; old public.website_templates; cur jsonb; d jsonb;
begin
  select * into t from public.website_templates where key = p_template_key and is_active;
  if t.id is null then raise exception 'Ye template ab nahi hai.'; end if;
  if not public.website_template_fits(t, (select v from public.vendors v where v.id = st.vendor_id)) then
    raise exception 'Ye template aapki category ke liye nahi hai.';
  end if;
  if not public.website_template_open(t, st) then raise exception 'Ye template Rs 999 wale plan ke saath milta hai.'; end if;
  cur := coalesce(st.draft_design, st.published_design, '{}'::jsonb);
  d := t.defaults; old := public.website_template_for(st);
  if p_keep_content then
    d := d || jsonb_build_object('featured_product_ids', coalesce(cur->'featured_product_ids', '[]'::jsonb), 'gallery', coalesce(cur->'gallery', '[]'::jsonb),
                                 'highlights', coalesce(cur->'highlights', '[]'::jsonb))
           || jsonb_build_object('hero', coalesce(t.defaults->'hero', '{}'::jsonb)
                                        || coalesce((select jsonb_object_agg(e.key, e.value) from jsonb_each(coalesce(cur->'hero', '{}'::jsonb)) e
                                                      where e.key in ('title', 'subtitle', 'button_text', 'image_url')
                                                        -- a text that only came from the old template does not move along
                                                        and e.value is distinct from old.defaults #> array['hero', e.key]), '{}'::jsonb))
           || jsonb_build_object('labels', coalesce(t.defaults->'labels', '{}'::jsonb)
                                          || coalesce((select jsonb_object_agg(e.key, e.value) from jsonb_each(coalesce(cur->'labels', '{}'::jsonb)) e
                                                        where e.value is distinct from old.defaults #> array['labels', e.key]), '{}'::jsonb));
  end if;
  update public.vendor_storefronts set template_id = t.id, draft_design = public.website_clean_design(d, t.defaults, st.vendor_id) where id = st.id;
  return public.vendor_get_website_design();
end $function$;

create or replace function public.vendor_list_website_templates()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare vid uuid := public.current_vendor_id(); st public.vendor_storefronts; v public.vendors; cur uuid;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  select * into v from public.vendors where id = vid;
  select * into st from public.vendor_storefronts where vendor_id = vid;
  if st.id is not null then cur := (public.website_template_for(st)).id; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', t.id, 'key', t.key, 'name', t.name, 'description', t.description, 'layout', t.layout,
                                                       'preview_image_url', t.preview_image_url, 'defaults', t.defaults,
                                                       'locked', case when st.id is null then t.requires_plan is not null else not public.website_template_open(t, st) end,
                                                       'selected', t.id is not distinct from cur, 'for_kind', t.for_kind, 'recommended', t.categories is not null)
                                     order by (t.categories is null), cardinality(t.categories), t.sort_order, t.name)
                     from public.website_templates t where public.website_template_fits(t, v)), '[]'::jsonb);
end $$;

CREATE OR REPLACE FUNCTION public.vendor_get_website_design()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
    'highlight_options', (select jsonb_agg(jsonb_build_object('key', h.key, 'text', h.text, 'suggested', coalesce(c.key = any (h.categories), false))
                                           order by not coalesce(c.key = any (h.categories), false), h.pos)
                            from public.website_highlight_list() h
                            left join public.store_categories c on c.id = public.website_category_id((select v from public.vendors v where v.id = vid))),
    'versions', coalesce((select jsonb_agg(jsonb_build_object('version', w.version, 'published_at', w.published_at) order by w.version desc)
                            from public.website_design_versions w where w.storefront_id = st.id), '[]'::jsonb));
end $function$;

CREATE OR REPLACE FUNCTION public.admin_save_website_template(p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare t public.website_templates; k text := lower(trim(coalesce(p->>'key', ''))); clean jsonb; cats text[]; bad text;
begin
  if not public.is_super_admin() then raise exception 'Not allowed'; end if;
  select * into t from public.website_templates where key = k;
  cats := t.categories;
  if jsonb_typeof(p->'categories') = 'array' then
    select array_agg(distinct x) into cats from jsonb_array_elements_text(p->'categories') x;
    select string_agg(x, ', ') into bad from unnest(cats) x where not exists (select 1 from public.store_categories c where c.key = x);
    if bad is not null then raise exception 'Ye category nahi hai: %', bad; end if;
  elsif p ? 'categories' then cats := null;
  end if;
  clean := public.website_clean_design(coalesce(p->'defaults', t.defaults, '{}'::jsonb), '{}'::jsonb, null) - 'featured_product_ids' - 'gallery' - 'highlights';
  insert into public.website_templates as w(key, name, description, layout, preview_image_url, defaults, requires_plan, for_kind, categories, is_active, sort_order, updated_at, updated_by)
  values (k, coalesce(nullif(trim(p->>'name'), ''), t.name), coalesce(nullif(trim(p->>'description'), ''), t.description),
          coalesce(p->>'layout', t.layout), coalesce(nullif(trim(p->>'preview_image_url'), ''), t.preview_image_url), clean,
          case when p ? 'requires_plan' then nullif(p->>'requires_plan', '') else t.requires_plan end,
          case when cats is not null then 'shop' else coalesce(nullif(p->>'for_kind', ''), t.for_kind, 'all') end, cats,
          coalesce((p->>'is_active')::boolean, t.is_active, true), coalesce((p->>'sort_order')::int, t.sort_order, 100), now(), auth.uid())
  on conflict (key) do update set name = excluded.name, description = excluded.description, layout = excluded.layout,
     preview_image_url = excluded.preview_image_url, defaults = excluded.defaults, requires_plan = excluded.requires_plan, for_kind = excluded.for_kind, categories = excluded.categories,
     is_active = excluded.is_active, sort_order = excluded.sort_order, updated_at = now(), updated_by = auth.uid()
  returning * into t;
  return to_jsonb(t);
exception
  when check_violation then raise exception 'Template sahi nahi hai: key (a-z, 0-9, -), naam 2-40 akshar, layout classic/modern/minimal/bold/market/boutique/catalog/studio, kiske liye all/hotel/shop, photo link https se.';
  when not_null_violation then raise exception 'Naye template ke liye key, naam aur layout zaroori hain.';
end $function$;

-- ---------------------------------------------------------------- 4. more photos and details per product
create table if not exists public.product_details (
  product_id uuid primary key references public.products(id) on delete cascade,
  photos text[] not null default '{}' check (cardinality(photos) <= 5),
  specs jsonb not null default '[]'::jsonb check (jsonb_typeof(specs) = 'array' and jsonb_array_length(specs) <= 15),
  updated_at timestamptz not null default now()
);
alter table public.product_details enable row level security;
revoke all on table public.product_details from public, anon, authenticated;
comment on table public.product_details is 'Extra photos and a details list per product for the vendor''s website. Read and written only through functions.';

create or replace function public.vendor_get_product_details(p_product_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare vid uuid := public.current_vendor_id();
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  if not exists (select 1 from public.products p where p.id = p_product_id and p.vendor_id = vid) then raise exception 'Ye product nahi mila.'; end if;
  return coalesce((select jsonb_build_object('photos', to_jsonb(d.photos), 'specs', d.specs) from public.product_details d where d.product_id = p_product_id),
                  '{"photos": [], "specs": []}'::jsonb);
end $$;

create or replace function public.vendor_save_product_details(p_product_id uuid, p_photos text[] default null, p_specs jsonb default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare vid uuid := public.current_vendor_id(); v_photos text[]; v_specs jsonb := '[]'::jsonb; x jsonb; k text; t text; u text;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  if not exists (select 1 from public.products p where p.id = p_product_id and p.vendor_id = vid) then raise exception 'Ye product nahi mila.'; end if;
  if p_photos is not null then
    if cardinality(p_photos) > 5 then raise exception 'Ek product ki 5 aur photo tak rakh sakte hain.'; end if;
    foreach u in array p_photos loop
      if u is null or not public.website_image_ok(u) then raise exception 'Photo app se upload karein.'; end if;
      if not (u = any (coalesce(v_photos, '{}'))) then v_photos := coalesce(v_photos, '{}') || u; end if;
    end loop;
    v_photos := coalesce(v_photos, '{}');
  end if;
  if p_specs is not null then
    if jsonb_typeof(p_specs) <> 'array' or jsonb_array_length(p_specs) > 15 then raise exception 'Details 15 line tak likh sakte hain.'; end if;
    for x in select * from jsonb_array_elements(p_specs) loop
      k := btrim(regexp_replace(coalesce(x->>'k', ''), '[<>{}]', '', 'g')); t := btrim(regexp_replace(coalesce(x->>'v', ''), '[<>{}]', '', 'g'));
      continue when k = '' or t = '';
      if length(k) > 30 or length(t) > 80 then raise exception 'Detail ka naam 30 aur jawab 80 akshar tak ho.'; end if;
      v_specs := v_specs || jsonb_build_array(jsonb_build_object('k', k, 'v', t));
    end loop;
  end if;
  insert into public.product_details as d(product_id, photos, specs) values (p_product_id, coalesce(v_photos, '{}'), v_specs)
  on conflict (product_id) do update set photos = coalesce(v_photos, d.photos), specs = case when p_specs is null then d.specs else excluded.specs end, updated_at = now();
  return public.vendor_get_product_details(p_product_id);
end $$;
revoke all on function public.vendor_get_product_details(uuid), public.vendor_save_product_details(uuid, text[], jsonb) from public, anon;
grant execute on function public.vendor_get_product_details(uuid), public.vendor_save_product_details(uuid, text[], jsonb) to authenticated;

-- ---------------------------------------------------------------- 5. photo and booked time on website orders; 6. "ask the shop" items
-- photos and advance orders work on the website now; only a price that the shop must name itself cannot be ordered there
create or replace function public.website_item_problem(p public.products)
returns text language sql stable set search_path = '' as $$
  select case when coalesce(p.needs_quote, false) then format('The shop tells you the price of %s. Please ask the shop first.', p.name) end
$$;

create or replace function public.website_schedule_problem(st public.vendor_storefronts, p_lead_hours integer, p_for timestamptz)
returns text language plpgsql stable security definer set search_path = '' as $$
declare v public.vendors; t timestamp; o time; c time;
begin
  if p_for is null then
    return case when p_lead_hours > 0 then format('An item in your cart is made to order and needs %s hour(s) notice. Please choose a day and time.', p_lead_hours) end;
  end if;
  select * into v from public.vendors where id = st.vendor_id;
  if public.website_vendor_kind(v) is distinct from 'shop' then return 'A day and time cannot be chosen on this website.'; end if;
  if p_for < now() + make_interval(hours => greatest(p_lead_hours, 1)) - interval '10 minutes' then
    return format('Please choose a time at least %s hour(s) from now.', greatest(p_lead_hours, 1));
  end if;
  if p_for > now() + make_interval(hours => p_lead_hours) + interval '15 days' then return 'You can book up to 14 days ahead.'; end if;
  t := p_for at time zone 'Asia/Kolkata';
  o := coalesce(st.website_open_time, v.opening_time, '09:00'::time); c := coalesce(st.website_close_time, v.closing_time, '21:00'::time);
  if extract(minute from t) <> 0 or extract(second from t) <> 0 or not public.is_time_in_window(t::time, o, c) then
    return format('Please choose a time between %s and %s.', to_char(o, 'HH12:MI AM'), to_char(c, 'HH12:MI AM'));
  end if;
  return null;
end $$;
revoke all on function public.website_schedule_problem(public.vendor_storefronts, integer, timestamptz) from public, anon, authenticated;

drop function if exists public.website_cart_lines(public.vendor_storefronts, jsonb);
CREATE OR REPLACE FUNCTION public.website_cart_lines(p_storefront vendor_storefronts, p_items jsonb, p_final boolean DEFAULT true)
 RETURNS TABLE(product_id uuid, variant_id uuid, product_name text, variant_label text, quantity numeric, unit_price numeric, custom_note text, custom_photo_path text, lead_hours integer, missing text)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare x jsonb; v_left numeric; v_vendor public.vendors; pr public.products; pv public.product_variants; qty numeric; unit numeric; note text; problem text; photo text; lacks text;
begin
  if jsonb_typeof(p_items) is distinct from 'array' or jsonb_array_length(p_items) = 0 then raise exception 'Cart is empty'; end if;
  if jsonb_array_length(p_items) > 60 then raise exception 'Too many items in one order'; end if;
  select * into v_vendor from public.vendors where id = p_storefront.vendor_id;
  for x in select * from jsonb_array_elements(p_items) loop
    qty := coalesce((x->>'quantity')::numeric, 0);
    if qty <= 0 or qty > 50 or qty <> trunc(qty) then raise exception 'Invalid quantity'; end if;
    pr := null; pv := null;
    select * into pr from public.products p where p.id = (x->>'product_id')::uuid and p.vendor_id = p_storefront.vendor_id and p.is_active and p.is_available;
    if pr.id is null then
      raise exception '% is no longer available. Please remove it from your cart.', coalesce((select p.name from public.products p where p.id = (x->>'product_id')::uuid), 'An item');
    end if;
    problem := public.website_item_problem(pr);
    if problem is not null then raise exception '%', problem; end if;
    if qty < coalesce(pr.min_order_qty, 1) then
      raise exception 'The minimum order for % is % (you chose %).', pr.name, pr.min_order_qty, trim_scale(qty);
    end if;
    if nullif(x->>'variant_id', '') is not null then
      select * into pv from public.product_variants v where v.id = (x->>'variant_id')::uuid and v.product_id = pr.id and v.is_active and v.is_available;
      if pv.id is null then raise exception '% (selected size) is no longer available. Please remove it from your cart.', pr.name; end if;
    elsif exists (select 1 from public.product_variants v where v.product_id = pr.id and v.is_active) then
      raise exception 'Please choose a size / option for %.', pr.name;
    end if;
    v_left := public.website_stock_limit(v_vendor, pr, pv.id is not null);
    if v_left is not null then
      if v_left < greatest(coalesce(pr.min_order_qty, 1), 1) then raise exception '% is sold out. Please remove it from your cart.', pr.name; end if;
      if qty > v_left then raise exception 'Only % left of %.', trim_scale(v_left), pr.name; end if;
    end if;
    if pr.category_id is not null and pr.category_id = any (p_storefront.hidden_category_ids) then
      raise exception '% is not sold on this website right now. Please remove it from your cart.', pr.name;
    end if;
    unit := public.website_unit_price(p_storefront, pr, pv);
    if unit is null then raise exception '% is not sold on this website right now. Please remove it from your cart.', pr.name; end if;
    note := nullif(btrim(coalesce(x->>'custom_note', '')), '');
    photo := nullif(btrim(coalesce(x->>'custom_photo_path', '')), ''); lacks := null;
    if photo is not null then
      if not (coalesce(pr.is_customizable, false) and coalesce(pr.custom_allow_photo, false)) then raise exception '% does not take a photo.', pr.name; end if;
      -- only a photo from the customer's own folder
      if photo !~ '^[A-Za-z0-9/_.-]{38,120}$' or left(photo, 37) is distinct from auth.uid()::text || '/' or photo like '%..%' then raise exception 'Invalid photo for %.', pr.name; end if;
    end if;
    if note is not null and not (coalesce(pr.is_customizable, false) and coalesce(pr.custom_allow_note, false)) then
      raise exception '% does not take a message.', pr.name;
    end if;
    if note is not null and char_length(note) > 300 then raise exception 'The message for % is too long (300 letters at most).', pr.name; end if;
    if coalesce(pr.is_customizable, false) and pr.custom_required then
      lacks := case when coalesce(pr.custom_allow_note, false) and note is null then format('Please write the message for %s.', pr.name)
                    when coalesce(pr.custom_allow_photo, false) and photo is null then format('Please add the photo for %s.', pr.name) end;
      if lacks is not null and p_final then raise exception '%', lacks; end if;
    end if;
    if (note is not null or photo is not null) and coalesce(pr.custom_extra_charge, 0) > 0 then unit := unit + pr.custom_extra_charge; end if;
    product_id := pr.id; variant_id := pv.id; product_name := pr.name; variant_label := coalesce(pv.label, '');
    quantity := qty; unit_price := unit; custom_note := note; custom_photo_path := photo; missing := lacks;
    lead_hours := case when coalesce(pr.is_customizable, false) then coalesce(pr.custom_lead_hours, 0) else 0 end;
    return next;
  end loop;
end $function$;
revoke all on function public.website_cart_lines(public.vendor_storefronts, jsonb, boolean) from public, anon, authenticated, service_role;
grant execute on function public.website_cart_lines(public.vendor_storefronts, jsonb, boolean) to service_role;

CREATE OR REPLACE FUNCTION public.get_website_quote(p_storefront_id uuid, p_address_id uuid, p_items jsonb, p_fulfilment text DEFAULT 'delivery'::text, p_coupon text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare st public.vendor_storefronts; v public.vendors; a public.customer_addresses; sub numeric := 0; d numeric := 0; fee numeric; charge numeric; lines jsonb; v_pickup boolean := coalesce(p_fulfilment, 'delivery') = 'pickup'; cp jsonb; disc numeric; reason text; v_lead int; v_missing text;
begin
  if auth.uid() is null then raise exception 'Authentication required'; end if;
  select * into st from public.vendor_storefronts where id = p_storefront_id;
  if st.id is null then raise exception 'Website not found'; end if;
  select * into v from public.vendors where id = st.vendor_id;
  select coalesce(jsonb_agg(to_jsonb(l)), '[]'::jsonb), coalesce(sum(l.quantity * l.unit_price), 0), coalesce(max(l.lead_hours), 0), min(l.missing)
    into lines, sub, v_lead, v_missing from public.website_cart_lines(st, p_items, false) l;
  if p_address_id is not null and not v_pickup then
    select * into a from public.customer_addresses where id = p_address_id and user_id = auth.uid();
    if a.id is not null and v.latitude is not null and a.lat is not null then d := public.fee_distance_km(a.lng, a.lat, v.longitude, v.latitude); end if;
  end if;
  fee := case when v_pickup then 0 else public.storefront_customer_delivery_fee(st, sub) end;
  charge := case when v_pickup then 0 else public.website_order_delivery_charge(v, d) end;
  cp := public.website_coupon_check(st, p_coupon, auth.uid(), sub);
  disc := coalesce((cp->>'discount')::numeric, 0);
  reason := public.storefront_closed_reason(st, charge);
  return jsonb_build_object('lines', lines, 'subtotal', sub, 'delivery_fee', fee, 'discount', disc, 'coupon', cp - 'id', 'total', sub - disc + fee, 'fulfilment', case when v_pickup then 'pickup' else 'delivery' end, 'distance_km', d,
                            'problem', coalesce(public.storefront_fulfilment_problem(st, p_fulfilment), public.storefront_order_problem(st, null, sub, d), v_missing),
                            'lead_hours', v_lead,
                            'min_order', st.min_order_amount, 'cash', st.accept_cash, 'upi', st.accept_upi,
                            'accepting_orders', reason is null,
                            'closed_reason', reason);
end $function$;

drop function if exists public.checkout_website_order(uuid, uuid, public.payment_method, jsonb, text, text, text);
CREATE OR REPLACE FUNCTION public.checkout_website_order(p_storefront_id uuid, p_address_id uuid, p_payment_method payment_method, p_items jsonb, p_notes text DEFAULT NULL::text, p_fulfilment text DEFAULT 'delivery'::text, p_coupon text DEFAULT NULL::text, p_scheduled_for timestamp with time zone DEFAULT NULL::timestamp with time zone)
 RETURNS orders
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  o public.orders; st public.vendor_storefronts; v public.vendors; a public.customer_addresses; me public.profiles; l record;
  v_sub numeric := 0; v_fee numeric; v_charge numeric; v_commission numeric; v_distance numeric := 0; v_reason text; v_sig text; v_dup uuid;
  v_cod_limit numeric; v_pickup boolean := coalesce(p_fulfilment, 'delivery') = 'pickup'; v_coupon jsonb; v_disc numeric := 0; v_lead int := 0;
begin
  if public.is_maintenance_mode() then raise exception 'Service is temporarily unavailable for maintenance. Please try again shortly.'; end if;
  if auth.uid() is null then raise exception 'Authentication required'; end if;
  if p_payment_method not in ('cash', 'upi') then raise exception 'Please choose UPI or Cash on Delivery.'; end if;
  if not public.check_rate_limit(auth.uid()::text, 'checkout', 8, 120) then
    raise exception 'Too many checkout attempts — please wait a moment and try again';
  end if;
  select * into me from public.profiles where id = auth.uid() and is_active = true;
  if me.id is null or not public.has_app_role('customer'::public.app_role) then raise exception 'Customer access required'; end if;
  select * into st from public.vendor_storefronts where id = p_storefront_id for share;
  if st.id is null then raise exception 'Website not found'; end if;
  select * into v from public.vendors where id = st.vendor_id;
  v_reason := public.storefront_fulfilment_problem(st, p_fulfilment);
  if v_reason is not null then raise exception '%', v_reason; end if;
  if not v_pickup then
    select * into a from public.customer_addresses where id = p_address_id and user_id = auth.uid();
    if a.id is null then raise exception 'Please choose a delivery address'; end if;
    if a.city_id is not null and a.city_id <> v.city_id then raise exception 'This website does not deliver to the selected address'; end if;
  end if;
  select string_agg(distinct (x->>'product_id'), ',' order by (x->>'product_id')) into v_sig from jsonb_array_elements(p_items) x;
  if v_sig is not null then
    select o2.id into v_dup from public.orders o2
     where o2.customer_id = auth.uid() and o2.vendor_id = v.id and o2.created_at > now() - interval '60 seconds'
       and o2.status not in ('cancelled', 'rejected')
       and (select string_agg(distinct oi.product_id::text, ',' order by oi.product_id::text) from public.order_items oi where oi.order_id = o2.id) = v_sig
     order by o2.created_at desc limit 1;
    if v_dup is not null then raise exception 'Yeh order abhi-abhi place ho chuka hai. Dobara order karne se pehle "My Orders" me check karein.'; end if;
  end if;
  if p_payment_method = 'cash' and not public.customer_cod_allowed(auth.uid()) then
    raise exception 'Cash on Delivery is not available on your account due to repeated cancelled orders. Please pay online with UPI.';
  end if;
  if v.latitude is not null and a.lat is not null then v_distance := public.fee_distance_km(a.lng, a.lat, v.longitude, v.latitude); end if;
  v_charge := case when v_pickup then 0 else public.website_order_delivery_charge(v, v_distance) end;
  v_reason := public.storefront_closed_reason(st, v_charge);
  if v_reason is not null then raise exception '%', v_reason; end if;
  perform public.advance_hold_begin(p_payment_method::text);
  insert into public.orders(customer_id, vendor_id, address_id, city_id, city_name_snapshot, payment_method, payment_status, subtotal, discount_amount,
                            delivery_fee, handling_fee, platform_fee, total_amount, commission_amount, vendor_amount, notes, placed_at,
                            channel, storefront_id, brand, delivery_distance_km, fulfilment)
  values (auth.uid(), v.id, a.id, v.city_id, (select name from public.cities where id = v.city_id), p_payment_method, 'pending', 0, 0,
          0, 0, 0, 0, 0, 0, p_notes, now(), 'website', st.id, 'sndmart', v_distance, case when v_pickup then 'pickup' else 'delivery' end)
  returning * into o;
  for l in select * from public.website_cart_lines(st, p_items) loop
    insert into public.order_items(order_id, product_id, variant_id, product_name, variant_label, quantity, unit_price, total_price, vendor_id, custom_note, custom_photo_path)
    values (o.id, l.product_id, l.variant_id, l.product_name, l.variant_label, l.quantity, l.unit_price, l.quantity * l.unit_price, v.id, l.custom_note, l.custom_photo_path);
    v_sub := v_sub + l.quantity * l.unit_price; v_lead := greatest(v_lead, l.lead_hours);
  end loop;
  v_reason := public.website_schedule_problem(st, v_lead, p_scheduled_for);
  if v_reason is not null then raise exception '%', v_reason; end if;
  if not v_pickup then perform public.assert_delivery_allowed(v.city_id, v_distance, v_sub); end if;
  v_reason := public.storefront_order_problem(st, p_payment_method::text, v_sub, v_distance);
  if v_reason is not null then raise exception '%', v_reason; end if;
  v_fee := case when v_pickup then 0 else public.storefront_customer_delivery_fee(st, v_sub) end;
  if nullif(btrim(coalesce(p_coupon, '')), '') is not null then
    -- one checkout at a time per coupon, so a limit cannot be passed by two orders at once
    perform 1 from public.website_coupons c where c.storefront_id = st.id and c.code = upper(regexp_replace(p_coupon, '\s', '', 'g')) for update;
    v_coupon := public.website_coupon_check(st, p_coupon, auth.uid(), v_sub, o.id);
    if v_coupon->>'problem' is not null then raise exception '%', v_coupon->>'problem'; end if;
    v_disc := coalesce((v_coupon->>'discount')::numeric, 0);
  end if;
  -- the coupon is the shop's money: commission is taken on what the customer really paid for the items
  v_commission := round((v_sub - v_disc) * public.website_effective_commission(st, v.city_id) / 100, 2);
  if p_payment_method = 'cash' and public.website_vendor_kind(v) = 'shop' then
    v_cod_limit := least(coalesce((select cc.cod_limit from public.city_store_categories cc where cc.city_id = v.city_id and cc.category_id = public.website_category_id(v)), 1000000000),
                         coalesce(v.store_cod_limit, 1000000000));
    if v_sub - v_disc + v_fee > v_cod_limit then
      raise exception 'Cash on delivery is available only for orders up to Rs % here. Please pay with UPI.', trim_scale(v_cod_limit);
    end if;
  end if;
  perform set_config('sndmart.internal_checkout', 'true', true);
  update public.orders set subtotal = v_sub, discount_amount = v_disc, delivery_fee = v_fee, total_amount = v_sub - v_disc + v_fee, commission_amount = v_commission,
                           vendor_amount = v_sub - v_disc - v_commission + v_fee, vendor_delivery_charge = v_charge, updated_at = now(),
                           -- a booked order: the shop is asked to start when the notice it wanted begins, never earlier than now
                           delivery_type = case when p_scheduled_for is null then delivery_type else 'scheduled' end,
                           scheduled_for = p_scheduled_for, scheduled_until = p_scheduled_for + interval '1 hour',
                           prepare_from = case when p_scheduled_for is not null then greatest(now(), p_scheduled_for - make_interval(hours => greatest(v_lead, 1))) end,
                           delivery_option_snapshot = case when p_scheduled_for is null then delivery_option_snapshot
                             else jsonb_build_object('type', 'scheduled', 'scheduled_for', p_scheduled_for, 'scheduled_until', p_scheduled_for + interval '1 hour') end
   where id = o.id returning * into o;
  if v_disc > 0 then
    insert into public.website_coupon_uses(order_id, coupon_id, customer_id, discount) values (o.id, (v_coupon->>'id')::uuid, auth.uid(), v_disc);
  end if;
  o := public.apply_cod_advance(o.id);
  perform public.notify_vendor_website_order(o.id);
  return o;
end $function$;
revoke all on function public.checkout_website_order(uuid, uuid, public.payment_method, jsonb, text, text, text, timestamptz) from public, anon, authenticated, service_role;
grant execute on function public.checkout_website_order(uuid, uuid, public.payment_method, jsonb, text, text, text, timestamptz) to authenticated, service_role;

CREATE OR REPLACE FUNCTION public.get_storefront_menu(p_storefront_id uuid, p_preview_token text DEFAULT NULL::text)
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
end $function$;

CREATE OR REPLACE FUNCTION public.storefront_public_json(st vendor_storefronts, p_draft boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v public.vendors; reason text; d jsonb;
begin
  select * into v from public.vendors where id = st.vendor_id;
  reason := public.storefront_closed_reason(st);
  d := public.storefront_design(st, p_draft);
  return jsonb_build_object(
    'id', st.id, 'slug', st.slug, 'status', st.status, 'preview', p_draft,
    'home_url', 'https://' || st.slug || '.' || public.website_base_domain(),
    'url', case when st.domain_verified and st.custom_domain is not null and public.website_plan_active(st)
                then 'https://' || coalesce(st.domain_host, st.custom_domain) else 'https://' || st.slug || '.' || public.website_base_domain() end,
    'tagline', st.tagline, 'theme', st.theme, 'badge_enabled', st.badge_enabled or not public.website_plan_active(st),
    'about', st.about, 'announcement', st.announcement, 'seo_title', st.seo_title, 'seo_description', st.seo_description,
    'contact', jsonb_build_object('phone', st.contact_phone, 'whatsapp', st.whatsapp_phone, 'instagram', st.instagram_url, 'facebook', st.facebook_url),
    'rules', jsonb_build_object('min_order', st.min_order_amount, 'radius_km', st.delivery_radius_km, 'cash', st.accept_cash, 'upi', st.accept_upi,
                                'open_time', st.website_open_time, 'close_time', st.website_close_time),
    'accepting_orders', reason is null and not (p_draft and st.status = 'draft'), 'closed_reason', coalesce(reason, case when p_draft and st.status = 'draft' then 'Ye preview hai. Website abhi live nahi hai.' end),
    'delivery', jsonb_build_object('mode', st.customer_delivery_fee_mode, 'fee', st.customer_delivery_fee, 'free_above', st.free_delivery_above),
    'fulfilment', jsonb_build_object('delivery', st.delivery_enabled, 'pickup', st.pickup_enabled, 'pickup_note', st.pickup_note,
                                     'schedule', public.website_vendor_kind(v) = 'shop' and exists (select 1 from public.store_categories c where c.id = public.website_category_id(v) and c.template = 'custom')),
    'offers', public.website_public_offers(st.id),
    'design', d,
    'kind', coalesce(public.website_vendor_kind(v), 'hotel'),
    'delivery_by', case when v.delivery_mode = 'own' then 'vendor' else 'sndmart' end,
    'category', (select c.name from public.store_categories c where c.id = public.website_category_id(v)),
    'category_key', (select c.key from public.store_categories c where c.id = public.website_category_id(v)),
    'highlights', coalesce((select jsonb_agg(jsonb_build_object('key', h.key, 'text', h.text) order by x.n)
                              from jsonb_array_elements_text(case when jsonb_typeof(d->'highlights') = 'array' then d->'highlights' else '[]'::jsonb end) with ordinality x(k, n)
                              join public.website_highlight_list() h on h.key = x.k), '[]'::jsonb),
    'vendor', jsonb_build_object('id', v.id, 'name', v.name, 'logo_url', v.logo_url, 'banner_url', v.banner_url, 'address', v.address,
                                 'city_id', v.city_id, 'is_open', v.is_open, 'opening_time', v.opening_time, 'closing_time', v.closing_time,
                                 'latitude', v.latitude, 'longitude', v.longitude));
end $function$;

CREATE OR REPLACE FUNCTION public.vendor_get_my_website()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare vid uuid := public.current_vendor_id(); v public.vendors; st public.vendor_storefronts; s public.website_channel_settings;
        bal numeric; avg_order numeric; stats jsonb;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  select * into v from public.vendors where id = vid;
  select * into st from public.vendor_storefronts where vendor_id = vid;
  s := public.website_settings(v.city_id);
  bal := public.vendor_wallet_balance(vid);
  select round(avg(subtotal)) into avg_order from public.orders
   where vendor_id = vid and status = 'delivered' and created_at > now() - interval '60 days';
  avg_order := coalesce(nullif(avg_order, 0), 272);
  select jsonb_build_object(
           'orders_30d', count(*) filter (where o.status = 'delivered'),
           'sales_30d', coalesce(sum(o.subtotal) filter (where o.status = 'delivered'), 0),
           'commission_30d', coalesce(sum(o.commission_amount) filter (where o.status = 'delivered'), 0),
           'delivery_charges_30d', coalesce(sum(o.vendor_delivery_charge) filter (where o.status = 'delivered'), 0),
           'customers_30d', count(distinct o.customer_id) filter (where o.status = 'delivered'),
           'open_orders', count(*) filter (where o.status in ('pending', 'confirmed', 'preparing', 'ready', 'out_for_delivery')))
    into stats
    from public.orders o where o.vendor_id = vid and o.channel = 'website' and o.created_at > now() - interval '30 days';
  return jsonb_build_object(
    'eligible', public.website_vendor_kind(v) is not null and v.approval_status = 'approved' and v.is_active,
    'kind', public.website_vendor_kind(v),
    'category', (select jsonb_build_object('key', c.key, 'name', c.name) from public.store_categories c where c.id = public.website_category_id(v)),
    -- a website works in every category; the Sndmart app shows a shop only where the city has opened its category
    'in_app', v.vendor_type::text = 'hotel' or exists (select 1 from public.city_store_categories cc
                                                        where cc.city_id = v.city_id and cc.category_id = v.store_category_id and cc.is_enabled),
    'storefront', public.storefront_json(st),
    'suggested_slug', case when st.id is null then public.website_slug_suggestion(vid) end,
    'base_domain', public.website_base_domain(),
    'wallet_balance', bal,
    'accepting_orders', st.id is not null and public.storefront_closed_reason(st) is null,
    'closed_reason', case when st.id is not null then public.storefront_closed_reason(st) end,
    'rules', jsonb_build_object('base_km', s.base_km, 'base_charge', s.base_charge, 'per_km_after', s.per_km_after,
                                'wallet_floor', s.wallet_floor, 'wallet_alert_at', s.wallet_alert_at,
                                'commission_percent', s.commission_percent, 'app_commission_percent', public.vendor_app_commission_percent(v),
                                'subscription_plan_enabled', s.subscription_plan_enabled, 'subscription_price', s.subscription_price),
    'avg_order_value', avg_order,
    'break_even_orders', case when s.commission_percent > 0 then ceil(s.subscription_price / (avg_order * s.commission_percent / 100)) end,
    'stats', stats);
end $function$;

CREATE OR REPLACE FUNCTION public.admin_list_storefronts(p_city_id uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare res jsonb;
begin
  if not (public.is_super_admin() or (p_city_id is not null and public.is_city_admin_for(p_city_id))) then raise exception 'Not allowed'; end if;
  select coalesce(jsonb_agg(r order by r.orders_30d desc, r.vendor_name), '[]'::jsonb) into res from (
    select st.id, st.slug, 'https://' || st.slug || '.' || public.website_base_domain() as url, st.status, st.plan, st.website_commission_percent,
           st.website_discount_percent, st.customer_delivery_fee_mode, st.customer_delivery_fee, st.free_delivery_above,
           st.suspended_reason, st.went_live_at, st.created_at, st.free_access, st.plan_expires_at, public.website_plan_active(st) as plan_active,
           st.custom_domain, st.domain_status,
           v.id as vendor_id, v.name as vendor_name, v.city_id, ci.name as city_name, public.vendor_wallet_balance(v.id) as wallet_balance,
           public.website_vendor_kind(v) as kind, (select c.name from public.store_categories c where c.id = public.website_category_id(v)) as category,
           coalesce(o.orders_30d, 0) as orders_30d, coalesce(o.sales_30d, 0) as sales_30d,
           coalesce(o.commission_30d, 0) as commission_30d, coalesce(o.delivery_charges_30d, 0) as delivery_charges_30d
      from public.vendor_storefronts st
      join public.vendors v on v.id = st.vendor_id
      left join public.cities ci on ci.id = v.city_id
      left join lateral (
        select count(*) filter (where x.status = 'delivered') orders_30d, sum(x.subtotal) filter (where x.status = 'delivered') sales_30d,
               sum(x.commission_amount) filter (where x.status = 'delivered') commission_30d,
               sum(x.vendor_delivery_charge) filter (where x.status = 'delivered') delivery_charges_30d
          from public.orders x where x.storefront_id = st.id and x.created_at > now() - interval '30 days') o on true
     where p_city_id is null or v.city_id = p_city_id) r;
  return res;
end $function$;

CREATE OR REPLACE FUNCTION public.website_ai_facts(p_user_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare st public.vendor_storefronts; v public.vendors; v_kind text;
begin
  st := public.website_payment_storefront(p_user_id);
  select * into v from public.vendors where id = st.vendor_id;
  v_kind := coalesce(public.website_vendor_kind(v), 'hotel');
  return jsonb_build_object('name', v.name, 'kind', v_kind,
    'category', (select c.name from public.store_categories c where c.id = public.website_category_id(v)),
    'category_key', (select c.key from public.store_categories c where c.id = public.website_category_id(v)),
    'address', left(v.address, 160), 'city', (select c.name from public.cities c where c.id = v.city_id),
    'tagline', st.tagline, 'about', st.about, 'announcement', st.announcement,
    'items', coalesce((select jsonb_agg(x.line) from (select p.name || coalesce(' (' || c.name || ')', '') as line from public.products p
                          left join public.categories c on c.id = p.category_id
                         where p.vendor_id = v.id and p.is_active and p.is_available order by p.is_featured desc nulls last, p.name limit 25) x), '[]'::jsonb),
    'all_veg', v_kind = 'hotel' and exists (select 1 from public.products p where p.vendor_id = v.id and p.is_active)
               and not exists (select 1 from public.products p where p.vendor_id = v.id and p.is_active and p.is_veg is not true),
    'delivery', st.delivery_enabled, 'pickup', st.pickup_enabled,
    'offers', public.website_public_offers(st.id),
    'has_gallery', jsonb_array_length(coalesce(st.draft_design, st.published_design, '{}'::jsonb)->'gallery') > 0,
    'design', public.storefront_design(st, true),
    'templates', (select jsonb_agg(jsonb_build_object('key', t.key, 'name', t.name, 'layout', t.layout, 'description', t.description, 'colors', t.defaults->'colors', 'recommended', t.categories is not null)
                       order by (t.categories is null), cardinality(t.categories), t.sort_order, t.name)
                    from public.website_templates t where public.website_template_fits(t, v) and public.website_template_open(t, st)));
end $function$;

notify pgrst, 'reload schema';
