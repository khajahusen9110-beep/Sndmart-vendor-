-- Vendor website, Phase 1 (subdomain MVP): a hotel turns on its own website (slug.sndmart.in) from the vendor app.
--
-- What this adds
--   * orders.channel ('app' | 'website' | 'whatsapp'), orders.storefront_id, orders.vendor_delivery_charge
--   * website_channel_settings  : per-city rules (Rs 50 up to 5 km, then Rs 10 per km, wallet floor -300, alert at -200, 5% plan)
--   * vendor_storefronts        : one website per hotel (slug, plan, theme, customer delivery fee, Sndmart badge)
--   * product_channel_prices    : the hotel's own website price per item / size (falls back to "X% off app price", then app price)
--   * checkout_website_order    : server-side checkout for website orders (website prices, hotel's delivery fee,
--                                 website commission, Sndmart delivery charge, wallet floor check)
--   * a trigger that debits the Sndmart delivery charge from the hotel wallet when a website order is delivered,
--     and alerts the hotel at -200 / when the website stops taking orders
--   * public RPCs for the storefront (get_storefront, get_storefront_menu, get_website_quote)
--   * vendor RPCs for the "My Website" screen (dashboard, settings, customisation, rates, customers), admin RPCs for the panel
--   * hotel's own website settings checked at checkout: order hours, minimum order, delivery distance, cash / UPI
--   * guard_order_money_columns now also locks channel, storefront_id and vendor_delivery_charge
--
-- App orders are untouched: they keep channel = 'app', vendors.commission_percent (15%) and today's checkout RPCs.
-- Everything here is additive except: guard_order_money_columns (three more locked columns), the
-- vendor_wallet_transactions type check (one more allowed type), city_admin_vendor_wallet_reconciliation
-- (counts the new type), vendor_credit_note (website orders show the delivery fee; app note unchanged) and four
-- reward triggers (scratch card, referral, agent commission) that now skip website orders.

begin;

-- ---------------------------------------------------------------------------------------------
-- 1. Settings per city
-- ---------------------------------------------------------------------------------------------
create table if not exists public.website_channel_settings (
  city_id                   uuid primary key references public.cities(id) on delete cascade,
  base_km                   numeric not null default 5    check (base_km >= 0),
  base_charge               numeric not null default 50   check (base_charge >= 0),
  per_km_after              numeric not null default 10   check (per_km_after >= 0),
  wallet_floor              numeric not null default -300 check (wallet_floor <= 0),
  wallet_alert_at           numeric not null default -200,
  commission_percent        numeric not null default 5    check (commission_percent between 0 and 50),
  subscription_plan_enabled boolean not null default false,
  subscription_price        numeric not null default 999  check (subscription_price >= 0),
  updated_at                timestamptz not null default now(),
  updated_by                uuid,
  constraint website_alert_above_floor check (wallet_alert_at >= wallet_floor)
);
comment on table public.website_channel_settings is
  'Vendor website rules per city. Missing row = defaults (Rs 50 up to 5 km, Rs 10 per km after, any part of a km counts as a full km; wallet floor -300; alert at -200; 5% plan).';

-- The settings for a city, with the defaults when the city has no row.
create or replace function public.website_settings(p_city_id uuid)
returns public.website_channel_settings
language plpgsql stable security definer set search_path to 'public' as $$
declare s public.website_channel_settings;
begin
  select * into s from public.website_channel_settings where city_id = p_city_id;
  if s.city_id is null then
    s.city_id := p_city_id; s.base_km := 5; s.base_charge := 50; s.per_km_after := 10;
    s.wallet_floor := -300; s.wallet_alert_at := -200; s.commission_percent := 5;
    s.subscription_plan_enabled := false; s.subscription_price := 999;
  end if;
  return s;
end $$;

-- Which sellers can have a website, and as what: 'hotel' (food) or 'shop' (a Sndmart store category such as Kirana & Grocery,
-- Vegetables & Fruits, Bakery & Cakes, Electronics). Null = no website (for example the parked Medical & Pharmacy category).
create or replace function public.website_vendor_kind(p_vendor public.vendors)
returns text language sql stable security definer set search_path to 'public' as $$
  select case
    when p_vendor.id is null then null
    when p_vendor.vendor_type::text = 'hotel' and p_vendor.store_category_id is null then 'hotel'
    when p_vendor.store_category_id is not null and exists (
           select 1 from public.store_categories c
            where c.id = p_vendor.store_category_id and c.is_active and coalesce(c.template, 'standard') <> 'prescription') then 'shop'
  end
$$;

-- The seller's commission on Sndmart app orders: a hotel's own rate, a shop's city category rate (as checkout_store_order uses).
create or replace function public.vendor_app_commission_percent(p_vendor public.vendors)
returns numeric language sql stable security definer set search_path to 'public' as $$
  select case when public.website_vendor_kind(p_vendor) = 'shop'
              then coalesce((select cc.commission_percent from public.city_store_categories cc
                              where cc.city_id = p_vendor.city_id and cc.category_id = p_vendor.store_category_id), 10)
              else p_vendor.commission_percent end
$$;

-- Sndmart's delivery charge to the hotel for one website order: base charge up to base_km, then per_km_after for every
-- started km (5.5 km = 6 km = Rs 60, 7.2 km = 8 km = Rs 80).
create or replace function public.website_delivery_charge(p_city_id uuid, p_distance_km numeric)
returns numeric language plpgsql stable security definer set search_path to 'public' as $$
declare s public.website_channel_settings := public.website_settings(p_city_id); d numeric;
begin
  d := greatest(coalesce(p_distance_km, 0), 0);
  return s.base_charge + ceil(greatest(d - s.base_km, 0)) * s.per_km_after;
end $$;

-- Sndmart's delivery charge for one website order of this hotel (20261219120000_vendor_own_delivery.sql makes it 0
-- for a hotel that delivers its own orders).
create or replace function public.website_order_delivery_charge(p_vendor public.vendors, p_distance_km numeric)
returns numeric language sql stable security definer set search_path to 'public' as $$
  select public.website_delivery_charge(p_vendor.city_id, p_distance_km)
$$;

create or replace function public.website_base_domain() returns text language sql immutable as $$ select 'sndmart.in'::text $$;

-- ---------------------------------------------------------------------------------------------
-- 2. Storefronts
-- ---------------------------------------------------------------------------------------------
create table if not exists public.vendor_storefronts (
  id                          uuid primary key default gen_random_uuid(),
  vendor_id                   uuid not null unique references public.vendors(id) on delete cascade,
  slug                        text not null unique check (slug ~ '^[a-z0-9]([a-z0-9-]{1,28}[a-z0-9])$' and slug !~ '--'),
  custom_domain               text unique,
  domain_verified             boolean not null default false,
  status                      text not null default 'draft' check (status in ('draft', 'live', 'paused', 'suspended')),
  plan                        text not null default 'commission_5' check (plan in ('commission_5', 'subscription_999')),
  website_commission_percent  numeric not null default 5 check (website_commission_percent between 0 and 50),
  theme                       jsonb not null default '{}'::jsonb,
  tagline                     text check (tagline is null or length(tagline) <= 120),
  website_discount_percent    numeric not null default 0 check (website_discount_percent between 0 and 90),
  customer_delivery_fee_mode  text not null default 'fixed' check (customer_delivery_fee_mode in ('free', 'fixed', 'free_above')),
  customer_delivery_fee       numeric not null default 0 check (customer_delivery_fee between 0 and 200),
  free_delivery_above         numeric check (free_delivery_above is null or free_delivery_above > 0),
  badge_enabled               boolean not null default true,
  -- customisation (shown on the website)
  about                       text check (about is null or length(about) <= 600),
  contact_phone               text check (contact_phone is null or contact_phone ~ '^\+?[0-9]{10,13}$'),
  whatsapp_phone              text check (whatsapp_phone is null or whatsapp_phone ~ '^\+?[0-9]{10,13}$'),
  instagram_url               text check (instagram_url is null or instagram_url ~ '^https://(www\.)?instagram\.com/[A-Za-z0-9_.]+/?$'),
  facebook_url                text check (facebook_url is null or facebook_url ~ '^https://(www\.|m\.)?facebook\.com/[A-Za-z0-9_.\-/]+$'),
  announcement                text check (announcement is null or length(announcement) <= 120),
  seo_title                   text check (seo_title is null or length(seo_title) <= 70),
  seo_description             text check (seo_description is null or length(seo_description) <= 160),
  category_order              uuid[] not null default '{}',
  hidden_category_ids         uuid[] not null default '{}',
  -- settings (checked by the website checkout)
  min_order_amount            numeric not null default 0 check (min_order_amount between 0 and 5000),
  delivery_radius_km          numeric check (delivery_radius_km is null or delivery_radius_km between 1 and 30),
  accept_cash                 boolean not null default true,
  accept_upi                  boolean not null default true,
  website_open_time           time,
  website_close_time          time,
  suspended_reason            text,
  suspended_at                timestamptz,
  suspended_by                uuid,
  went_live_at                timestamptz,
  low_balance_alert_at        timestamptz,
  created_at                  timestamptz not null default now(),
  updated_at                  timestamptz not null default now(),
  -- custom domain only on the Rs 999 plan (Phase 2 turns it on)
  constraint storefront_custom_domain_needs_subscription check (custom_domain is null or plan = 'subscription_999'),
  -- the "Powered by Sndmart" badge stays on every website
  constraint storefront_badge_always_on check (badge_enabled),
  constraint storefront_free_above_needs_amount check (customer_delivery_fee_mode <> 'free_above' or free_delivery_above is not null),
  constraint storefront_one_payment_mode check (accept_cash or accept_upi),
  constraint storefront_hours_both_or_none check ((website_open_time is null) = (website_close_time is null))
);
create index if not exists vendor_storefronts_status_idx on public.vendor_storefronts(status);
comment on table public.vendor_storefronts is 'One website per hotel (slug.sndmart.in). Written only through the vendor_* / admin_* RPCs.';

-- Plan rules: Rs 999 plan = 0% website commission; 5% plan = the city's website commission and no custom domain.
create or replace function public.trg_storefront_rules()
returns trigger language plpgsql security definer set search_path to 'public' as $$
declare s public.website_channel_settings; v public.vendors;
begin
  select * into v from public.vendors where id = new.vendor_id;
  s := public.website_settings(v.city_id);
  new.slug := lower(new.slug);
  if new.plan = 'subscription_999' then
    new.website_commission_percent := 0;
  else
    new.custom_domain := null;
    new.domain_verified := false;
    -- only admin_set_storefront_plan may give a hotel a special website commission
    if coalesce(current_setting('sndmart.storefront_admin', true), '') <> 'true'
       and (tg_op = 'INSERT' or old.plan is distinct from new.plan or old.website_commission_percent is distinct from new.website_commission_percent) then
      new.website_commission_percent := s.commission_percent;
    end if;
  end if;
  if new.status = 'live' and (tg_op = 'INSERT' or old.status is distinct from 'live') and new.went_live_at is null then
    new.went_live_at := now();
  end if;
  new.updated_at := now();
  return new;
end $$;
drop trigger if exists trg_storefront_rules on public.vendor_storefronts;
create trigger trg_storefront_rules before insert or update on public.vendor_storefronts
  for each row execute function public.trg_storefront_rules();

-- ---------------------------------------------------------------------------------------------
-- 3. Website prices
-- ---------------------------------------------------------------------------------------------
create table if not exists public.product_channel_prices (
  id            uuid primary key default gen_random_uuid(),
  vendor_id     uuid not null references public.vendors(id) on delete cascade,
  product_id    uuid not null references public.products(id) on delete cascade,
  variant_id    uuid references public.product_variants(id) on delete cascade,
  channel       text not null default 'website' check (channel in ('website')),
  price         numeric check (price is null or price > 0),
  is_available  boolean not null default true,
  updated_at    timestamptz not null default now(),
  constraint product_channel_prices_one unique nulls not distinct (product_id, variant_id, channel),
  constraint product_channel_prices_price_or_hidden check (price is not null or is_available = false)
);
create index if not exists product_channel_prices_vendor_idx on public.product_channel_prices(vendor_id);
comment on table public.product_channel_prices is
  'Hotel''s own website price per item/size. No row = website discount % on the app price (or the app price). is_available=false hides the item on the website only.';

-- The website price of one item (or one size); null = not sold on the website.
create or replace function public.website_unit_price(p_storefront public.vendor_storefronts, p_product public.products, p_variant public.product_variants)
returns numeric language plpgsql stable security definer set search_path to 'public' as $$
declare cp public.product_channel_prices; base numeric;
begin
  base := coalesce(p_variant.price, p_product.price);
  select * into cp from public.product_channel_prices c
   where c.product_id = p_product.id and c.channel = 'website'
     and c.variant_id is not distinct from p_variant.id;
  if cp.id is null and p_variant.id is not null then
    -- a whole-item row also covers its sizes when only "hide" was set for the item
    select * into cp from public.product_channel_prices c
     where c.product_id = p_product.id and c.channel = 'website' and c.variant_id is null and c.is_available = false;
  end if;
  if cp.id is not null then
    if not cp.is_available then return null; end if;
    if cp.price is not null then return cp.price; end if;
  end if;
  if coalesce(p_storefront.website_discount_percent, 0) > 0 then
    return greatest(round(base * (100 - p_storefront.website_discount_percent) / 100), 1);
  end if;
  return base;
end $$;

-- ---------------------------------------------------------------------------------------------
-- 4. Orders: channel, storefront, Sndmart delivery charge
-- ---------------------------------------------------------------------------------------------
alter table public.orders add column if not exists channel text not null default 'app';
alter table public.orders add column if not exists storefront_id uuid references public.vendor_storefronts(id) on delete set null;
alter table public.orders add column if not exists vendor_delivery_charge numeric not null default 0;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'orders_channel_check') then
    alter table public.orders add constraint orders_channel_check check (channel in ('app', 'website', 'whatsapp'));
  end if;
end $$;
create index if not exists orders_storefront_idx on public.orders(storefront_id) where storefront_id is not null;
create index if not exists orders_vendor_channel_idx on public.orders(vendor_id, channel, created_at desc) where channel <> 'app';
comment on column public.orders.channel is 'Where the order came from: app (Sndmart app/web), website (hotel''s own website), whatsapp (later).';
comment on column public.orders.vendor_delivery_charge is 'Website orders: what Sndmart charges the hotel wallet for delivery (debited when delivered).';

-- Money guard: the order's channel, storefront and delivery charge are server-only too, so nobody can move an order
-- between channels after checkout to change its commission.
create or replace function public.guard_order_money_columns()
 returns trigger
 language plpgsql
 set search_path to 'public'
as $function$
begin
  if public.is_privileged_writer()
     or (old.city_id is not null and public.is_city_admin_for(old.city_id))
     or coalesce(current_setting('sndmart.internal_checkout', true), 'false') = 'true' then
    return new;
  end if;
  if new.total_amount is distinct from old.total_amount or new.subtotal is distinct from old.subtotal
     or new.discount_amount is distinct from old.discount_amount or new.delivery_fee is distinct from old.delivery_fee
     or new.handling_fee is distinct from old.handling_fee or new.commission_amount is distinct from old.commission_amount
     or new.vendor_amount is distinct from old.vendor_amount or new.payment_status is distinct from old.payment_status
     or new.payment_method is distinct from old.payment_method or new.vendor_id is distinct from old.vendor_id
     or new.delivery_partner_id is distinct from old.delivery_partner_id or new.city_id is distinct from old.city_id
     or new.address_id is distinct from old.address_id or new.customer_id is distinct from old.customer_id
     or new.wallet_used_amount is distinct from old.wallet_used_amount or new.cashback_amount is distinct from old.cashback_amount
     or new.item_refund_amount is distinct from old.item_refund_amount
     or new.advance_amount is distinct from old.advance_amount or new.advance_total is distinct from old.advance_total or new.advance_state is distinct from old.advance_state or new.cod_amount is distinct from old.cod_amount
     or new.channel is distinct from old.channel or new.storefront_id is distinct from old.storefront_id
     or new.vendor_delivery_charge is distinct from old.vendor_delivery_charge then
    raise exception 'Order amounts, payment and assignment can only be changed by the server or an admin' using errcode = '42501';
  end if;
  return new;
end;
$function$;

-- ---------------------------------------------------------------------------------------------
-- 5. Shared helpers for the storefront, quote and checkout
-- ---------------------------------------------------------------------------------------------
-- The website's own order hours (India time). No hours set = follow the hotel's open/closed switch only.
create or replace function public.storefront_within_hours(p_storefront public.vendor_storefronts, p_at timestamptz default now())
returns boolean language sql stable as $$
  select case
    when p_storefront.website_open_time is null or p_storefront.website_close_time is null then true
    when p_storefront.website_open_time <= p_storefront.website_close_time
      then (p_at at time zone 'Asia/Kolkata')::time between p_storefront.website_open_time and p_storefront.website_close_time
    else (p_at at time zone 'Asia/Kolkata')::time >= p_storefront.website_open_time
      or (p_at at time zone 'Asia/Kolkata')::time <= p_storefront.website_close_time  -- past midnight, e.g. 6 PM to 2 AM
  end
$$;

-- Hotel's own limits for one website order: payment mode, minimum order, delivery distance. Null when fine.
create or replace function public.storefront_order_problem(p_storefront public.vendor_storefronts, p_payment text, p_subtotal numeric, p_distance_km numeric)
returns text language plpgsql stable as $$
begin
  if p_payment = 'cash' and not p_storefront.accept_cash then return 'Is website par cash on delivery nahi hai. UPI se pay karein.'; end if;
  if p_payment = 'upi' and not p_storefront.accept_upi then return 'Is website par sirf cash on delivery hai.'; end if;
  if coalesce(p_subtotal, 0) < p_storefront.min_order_amount then
    return format('Is website par minimum order Rs %s hai.', trim_scale(p_storefront.min_order_amount));
  end if;
  if p_storefront.delivery_radius_km is not null and coalesce(p_distance_km, 0) > p_storefront.delivery_radius_km then
    return format('Ye website %s km tak hi deliver karti hai.', trim_scale(p_storefront.delivery_radius_km));
  end if;
  return null;
end $$;

-- Can this website take an order right now? Returns null when yes, otherwise the reason (Hinglish, shown to customers).
create or replace function public.storefront_closed_reason(p_storefront public.vendor_storefronts, p_charge numeric default null)
returns text language plpgsql stable security definer set search_path to 'public' as $$
declare v public.vendors; s public.website_channel_settings; bal numeric;
begin
  if p_storefront.id is null or p_storefront.status <> 'live' then return 'Ye website abhi order nahi le rahi.'; end if;
  select * into v from public.vendors where id = p_storefront.vendor_id;
  if v.id is null or not v.is_active or v.approval_status <> 'approved' then return 'Ye website abhi order nahi le rahi.'; end if;
  if not v.is_open then return 'Abhi band hai. Thodi der baad try karein.'; end if;
  if not public.storefront_within_hours(p_storefront) then
    return format('Website par orders %s se %s tak liye jaate hain.', to_char(p_storefront.website_open_time, 'HH12:MI AM'), to_char(p_storefront.website_close_time, 'HH12:MI AM'));
  end if;
  s := public.website_settings(v.city_id);
  bal := public.vendor_wallet_balance(v.id);
  if bal - coalesce(p_charge, public.website_order_delivery_charge(v, 0)) < s.wallet_floor then
    return 'Abhi website par order nahi liye ja rahe. Thodi der baad try karein.';
  end if;
  return null;
end $$;

-- Customer delivery fee the hotel set for its website (this money is the hotel's).
create or replace function public.storefront_customer_delivery_fee(p_storefront public.vendor_storefronts, p_subtotal numeric)
returns numeric language sql stable as $$
  select case p_storefront.customer_delivery_fee_mode
           when 'free' then 0::numeric
           when 'free_above' then case when coalesce(p_subtotal, 0) >= p_storefront.free_delivery_above then 0::numeric else p_storefront.customer_delivery_fee end
           else p_storefront.customer_delivery_fee end
$$;

-- Can this product be ordered on a website at all? Shop items that need a price quote, made-to-order items that need
-- hours of notice (the website has no scheduled delivery yet) and items that need the customer's photo stay app-only.
-- Returns null when it can, otherwise the reason.
create or replace function public.website_item_problem(p public.products)
returns text language sql stable as $$
  select case
    when coalesce(p.needs_quote, false) then format('%s needs a price quote from the shop. Please ask for it in the Sndmart app.', p.name)
    when coalesce(p.is_customizable, false) and coalesce(p.custom_lead_hours, 0) > 0
      then format('%s is made to order and needs %s hour(s) notice. Please order it in the Sndmart app.', p.name, p.custom_lead_hours)
    when coalesce(p.is_customizable, false) and coalesce(p.custom_required, false) and coalesce(p.custom_allow_photo, false)
      then format('%s needs your photo. Please order it in the Sndmart app.', p.name)
  end
$$;

-- Prices a website cart. Raises when an item is not sold on the website.
-- The same item rules as the app's shop checkout: minimum quantity, a size must be chosen, and a message on
-- customisable items (cakes, gifts) with the item's extra charge.
drop function if exists public.website_cart_lines(public.vendor_storefronts, jsonb);
create or replace function public.website_cart_lines(p_storefront public.vendor_storefronts, p_items jsonb)
returns table(product_id uuid, variant_id uuid, product_name text, variant_label text, quantity numeric, unit_price numeric, custom_note text)
language plpgsql stable security definer set search_path to 'public' as $$
declare x jsonb; pr public.products; pv public.product_variants; qty numeric; unit numeric; note text; problem text;
begin
  if jsonb_typeof(p_items) is distinct from 'array' or jsonb_array_length(p_items) = 0 then raise exception 'Cart is empty'; end if;
  if jsonb_array_length(p_items) > 60 then raise exception 'Too many items in one order'; end if;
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
    if pr.category_id is not null and pr.category_id = any (p_storefront.hidden_category_ids) then
      raise exception '% is not sold on this website right now. Please remove it from your cart.', pr.name;
    end if;
    unit := public.website_unit_price(p_storefront, pr, pv);
    if unit is null then raise exception '% is not sold on this website right now. Please remove it from your cart.', pr.name; end if;
    note := nullif(btrim(coalesce(x->>'custom_note', '')), '');
    if nullif(btrim(coalesce(x->>'custom_photo_path', '')), '') is not null then
      raise exception 'Photos cannot be added on the website yet. Please order % in the Sndmart app.', pr.name;
    end if;
    if note is not null and not (coalesce(pr.is_customizable, false) and coalesce(pr.custom_allow_note, false)) then
      raise exception '% does not take a message.', pr.name;
    end if;
    if note is not null and char_length(note) > 300 then raise exception 'The message for % is too long (300 letters at most).', pr.name; end if;
    if coalesce(pr.is_customizable, false) and pr.custom_required and coalesce(pr.custom_allow_note, false) and note is null then
      raise exception 'Please write the message for %.', pr.name;
    end if;
    if note is not null and coalesce(pr.custom_extra_charge, 0) > 0 then unit := unit + pr.custom_extra_charge; end if;
    product_id := pr.id; variant_id := pv.id; product_name := pr.name; variant_label := coalesce(pv.label, '');
    quantity := qty; unit_price := unit; custom_note := note;
    return next;
  end loop;
end $$;

-- ---------------------------------------------------------------------------------------------
-- 6. Public storefront RPCs (anyone can call; nothing private comes back)
-- ---------------------------------------------------------------------------------------------
-- Finds the website for a host name (biryanihouse.sndmart.in) or a bare slug (biryanihouse).
create or replace function public.get_storefront(p_host text)
returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
declare h text; sl text; st public.vendor_storefronts; v public.vendors; reason text;
begin
  h := lower(trim(coalesce(p_host, '')));
  h := regexp_replace(h, '^https?://', '');
  h := split_part(split_part(h, '/', 1), ':', 1);
  h := regexp_replace(h, '^www\.', '');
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
  select * into v from public.vendors where id = st.vendor_id;
  reason := public.storefront_closed_reason(st);
  return jsonb_build_object(
    'id', st.id, 'slug', st.slug, 'status', st.status,
    'url', 'https://' || st.slug || '.' || public.website_base_domain(),
    'tagline', st.tagline, 'theme', st.theme, 'badge_enabled', st.badge_enabled,
    'about', st.about, 'announcement', st.announcement, 'seo_title', st.seo_title, 'seo_description', st.seo_description,
    'contact', jsonb_build_object('phone', st.contact_phone, 'whatsapp', st.whatsapp_phone, 'instagram', st.instagram_url, 'facebook', st.facebook_url),
    'rules', jsonb_build_object('min_order', st.min_order_amount, 'radius_km', st.delivery_radius_km, 'cash', st.accept_cash, 'upi', st.accept_upi,
                                'open_time', st.website_open_time, 'close_time', st.website_close_time),
    'accepting_orders', reason is null, 'closed_reason', reason,
    'delivery', jsonb_build_object('mode', st.customer_delivery_fee_mode, 'fee', st.customer_delivery_fee, 'free_above', st.free_delivery_above),
    'vendor', jsonb_build_object('id', v.id, 'name', v.name, 'logo_url', v.logo_url, 'banner_url', v.banner_url, 'address', v.address,
                                 'city_id', v.city_id, 'is_open', v.is_open, 'opening_time', v.opening_time, 'closing_time', v.closing_time,
                                 'latitude', v.latitude, 'longitude', v.longitude));
end $$;

-- The website menu at website prices, by category.
create or replace function public.get_storefront_menu(p_storefront_id uuid)
returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
declare st public.vendor_storefronts; res jsonb;
begin
  select * into st from public.vendor_storefronts where id = p_storefront_id and status in ('live', 'paused');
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
  ), sellable as (
    select * from items i where (i.has_variants and jsonb_array_length(i.variants) > 0) or (not i.has_variants and i.web_price is not null)
  )
  select coalesce(jsonb_agg(cat order by cat_pos, cat_sort, cat_name), '[]'::jsonb) into res from (
    select coalesce(array_position(st.category_order, c.id), 100000) cat_pos, coalesce(c.sort_order, 9999) cat_sort, coalesce(c.name, 'Menu') cat_name,
           jsonb_build_object('category_id', c.id, 'category', coalesce(c.name, 'Menu'),
             'items', jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name, 'description', s.description, 'image_url', s.image_url,
                                                   'is_veg', s.is_veg, 'food_type', s.food_type, 'price', s.web_price, 'variants', s.variants)
                                order by s.name)) cat
      from sellable s left join public.categories c on c.id = s.category_id
     group by c.id, c.sort_order, c.name
  ) q;
  return res;
end $$;

-- Totals for the website checkout page (same maths as checkout_website_order).
create or replace function public.get_website_quote(p_storefront_id uuid, p_address_id uuid, p_items jsonb)
returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
declare st public.vendor_storefronts; v public.vendors; a public.customer_addresses; sub numeric := 0; d numeric := 0; fee numeric; charge numeric; lines jsonb;
begin
  if auth.uid() is null then raise exception 'Authentication required'; end if;
  select * into st from public.vendor_storefronts where id = p_storefront_id;
  if st.id is null then raise exception 'Website not found'; end if;
  select * into v from public.vendors where id = st.vendor_id;
  select coalesce(jsonb_agg(to_jsonb(l)), '[]'::jsonb), coalesce(sum(l.quantity * l.unit_price), 0) into lines, sub from public.website_cart_lines(st, p_items) l;
  if p_address_id is not null then
    select * into a from public.customer_addresses where id = p_address_id and user_id = auth.uid();
    if a.id is not null and v.latitude is not null and a.lat is not null then d := public.fee_distance_km(a.lng, a.lat, v.longitude, v.latitude); end if;
  end if;
  fee := public.storefront_customer_delivery_fee(st, sub);
  charge := public.website_order_delivery_charge(v, d);
  return jsonb_build_object('lines', lines, 'subtotal', sub, 'delivery_fee', fee, 'total', sub + fee, 'distance_km', d,
                            'problem', public.storefront_order_problem(st, null, sub, d),
                            'min_order', st.min_order_amount, 'cash', st.accept_cash, 'upi', st.accept_upi,
                            'accepting_orders', public.storefront_closed_reason(st, charge) is null,
                            'closed_reason', public.storefront_closed_reason(st, charge));
end $$;

-- ---------------------------------------------------------------------------------------------
-- 7. Website checkout
-- ---------------------------------------------------------------------------------------------
create or replace function public.checkout_website_order(
  p_storefront_id uuid, p_address_id uuid, p_payment_method public.payment_method, p_items jsonb, p_notes text default null)
returns public.orders
language plpgsql security definer set search_path to 'public' as $$
declare
  o public.orders; st public.vendor_storefronts; v public.vendors; a public.customer_addresses; me public.profiles; l record;
  v_sub numeric := 0; v_fee numeric; v_charge numeric; v_commission numeric; v_distance numeric := 0; v_reason text; v_sig text; v_dup uuid;
  v_cod_limit numeric;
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
  select * into a from public.customer_addresses where id = p_address_id and user_id = auth.uid();
  if a.id is null then raise exception 'Please choose a delivery address'; end if;
  if a.city_id is not null and a.city_id <> v.city_id then raise exception 'This website does not deliver to the selected address'; end if;

  -- same duplicate-order guard as the app checkout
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
  v_charge := public.website_order_delivery_charge(v, v_distance);
  -- the hotel wallet may go down to the floor (-300), never below it
  v_reason := public.storefront_closed_reason(st, v_charge);
  if v_reason is not null then raise exception '%', v_reason; end if;

  perform public.advance_hold_begin(p_payment_method::text);
  insert into public.orders(customer_id, vendor_id, address_id, city_id, city_name_snapshot, payment_method, payment_status, subtotal, discount_amount,
                            delivery_fee, handling_fee, platform_fee, total_amount, commission_amount, vendor_amount, notes, placed_at,
                            channel, storefront_id, brand, delivery_distance_km)
  values (auth.uid(), v.id, a.id, v.city_id, (select name from public.cities where id = v.city_id), p_payment_method, 'pending', 0, 0,
          0, 0, 0, 0, 0, 0, p_notes, now(), 'website', st.id, 'sndmart', v_distance)
  returning * into o;

  for l in select * from public.website_cart_lines(st, p_items) loop
    insert into public.order_items(order_id, product_id, variant_id, product_name, variant_label, quantity, unit_price, total_price, vendor_id, custom_note)
    values (o.id, l.product_id, l.variant_id, l.product_name, l.variant_label, l.quantity, l.unit_price, l.quantity * l.unit_price, v.id, l.custom_note);
    v_sub := v_sub + l.quantity * l.unit_price;
  end loop;

  perform public.assert_delivery_allowed(v.city_id, v_distance, v_sub);
  v_reason := public.storefront_order_problem(st, p_payment_method::text, v_sub, v_distance);
  if v_reason is not null then raise exception '%', v_reason; end if;
  v_fee := public.storefront_customer_delivery_fee(st, v_sub);
  v_commission := round(v_sub * st.website_commission_percent / 100, 2);
  -- a shop keeps the same cash on delivery limit as on the app (its category's city limit and its own limit)
  if p_payment_method = 'cash' and public.website_vendor_kind(v) = 'shop' then
    v_cod_limit := least(coalesce((select cc.cod_limit from public.city_store_categories cc where cc.city_id = v.city_id and cc.category_id = v.store_category_id), 1000000000),
                         coalesce(v.store_cod_limit, 1000000000));
    if v_sub + v_fee > v_cod_limit then
      raise exception 'Cash on delivery is available only for orders up to Rs % here. Please pay with UPI.', trim_scale(v_cod_limit);
    end if;
  end if;

  perform set_config('sndmart.internal_checkout', 'true', true);
  -- vendor_amount = items - website commission + the delivery fee the hotel's customer paid (that fee is the hotel's).
  -- Sndmart's delivery charge (vendor_delivery_charge) is debited from the hotel wallet separately when the order is delivered.
  update public.orders set subtotal = v_sub, delivery_fee = v_fee, total_amount = v_sub + v_fee, commission_amount = v_commission,
                           vendor_amount = v_sub - v_commission + v_fee, vendor_delivery_charge = v_charge, updated_at = now()
   where id = o.id returning * into o;
  o := public.apply_cod_advance(o.id);
  return o;
end $$;

-- ---------------------------------------------------------------------------------------------
-- 8. Delivery charge debit + low balance alerts
-- ---------------------------------------------------------------------------------------------
-- A new wallet row type for the delivery charge (vendor_wallet_signed already counts any type other than
-- credit / order_credit / adjustment as money out, so vendor_wallet_balance needs no change).
alter table public.vendor_wallet_transactions drop constraint if exists vendor_wallet_transactions_type_check;
alter table public.vendor_wallet_transactions add constraint vendor_wallet_transactions_type_check
  check (type = any (array['credit'::text, 'debit'::text, 'adjustment'::text, 'website_delivery_charge'::text]));

-- The city admin's wallet reconciliation: same as before, plus the website delivery charges, so they do not show up as a difference.
create or replace function public.city_admin_vendor_wallet_reconciliation(p_city_id uuid)
 returns jsonb
 language plpgsql
 stable security definer
 set search_path to 'public'
as $function$
begin
  if not (public.is_super_admin() or public.is_city_admin_for(p_city_id)) then raise exception 'Not allowed'; end if;
  return coalesce((
    select jsonb_agg(row order by abs((row->>'difference')::numeric) desc) from (
      select jsonb_build_object(
        'vendor_id', v.id, 'vendor_name', v.name,
        'delivered_orders', (select count(*) from public.orders o where o.vendor_id = v.id and o.status = 'delivered'),
        'orders_without_credit', (select count(*) from public.orders o where o.vendor_id = v.id and o.status = 'delivered'
                                    and not exists (select 1 from public.vendor_wallet_transactions t where t.order_id = o.id and t.type in ('credit', 'order_credit'))),
        'net_expected', coalesce((select sum(o.vendor_amount) from public.orders o where o.vendor_id = v.id and o.status = 'delivered'), 0),
        'credited', coalesce((select sum(t.amount) from public.vendor_wallet_transactions t where t.vendor_id = v.id and t.type in ('credit', 'order_credit')), 0),
        'commission_corrections', coalesce((select sum(t.amount) from public.vendor_wallet_transactions t where t.vendor_id = v.id and t.type = 'debit' and t.description like 'Commission on earlier%'), 0),
        'paid_out', coalesce((select sum(t.amount) from public.vendor_wallet_transactions t where t.vendor_id = v.id and t.type = 'debit' and t.description not like 'Commission on earlier%'), 0),
        'adjustments', coalesce((select sum(t.amount) from public.vendor_wallet_transactions t where t.vendor_id = v.id and t.type = 'adjustment'), 0),
        'website_delivery_charges', coalesce((select sum(t.amount) from public.vendor_wallet_transactions t where t.vendor_id = v.id and t.type = 'website_delivery_charge'), 0),
        'balance', public.vendor_wallet_balance(v.id),
        'pending_withdrawal', coalesce((select sum(w.amount) from public.vendor_withdrawals w where w.vendor_id = v.id and w.status in ('pending', 'approved')), 0),
        'difference', round(public.vendor_wallet_balance(v.id) - (
            coalesce((select sum(o.vendor_amount) from public.orders o where o.vendor_id = v.id and o.status = 'delivered'), 0)
            - coalesce((select sum(t.amount) from public.vendor_wallet_transactions t where t.vendor_id = v.id and t.type = 'debit' and t.description not like 'Commission on earlier%'), 0)
            + coalesce((select sum(t.amount) from public.vendor_wallet_transactions t where t.vendor_id = v.id and t.type = 'adjustment'), 0)
            - coalesce((select sum(t.amount) from public.vendor_wallet_transactions t where t.vendor_id = v.id and t.type = 'website_delivery_charge'), 0)), 2)
      ) as row
      from public.vendors v
      where v.city_id = p_city_id
        and exists (select 1 from public.vendor_wallet_transactions t where t.vendor_id = v.id)
    ) x), '[]'::jsonb);
end; $function$;

create or replace function public.website_order_delivered_charge()
returns trigger language plpgsql security definer set search_path to 'public' as $$
declare v public.vendors; st public.vendor_storefronts; s public.website_channel_settings; bal numeric;
begin
  if new.channel <> 'website' or new.status <> 'delivered' or old.status is not distinct from 'delivered' or new.vendor_id is null then
    return new;
  end if;
  if coalesce(new.vendor_delivery_charge, 0) > 0
     and not exists (select 1 from public.vendor_wallet_transactions where order_id = new.id and type = 'website_delivery_charge') then
    insert into public.vendor_wallet_transactions(vendor_id, order_id, type, amount, description)
    values (new.vendor_id, new.id, 'website_delivery_charge', round(new.vendor_delivery_charge, 2),
            format('Order #%s: website delivery by Sndmart (%s km) Rs %s', coalesce(new.order_number, left(new.id::text, 6)),
                   trim_scale(round(coalesce(new.delivery_distance_km, 0), 1)), trim_scale(round(new.vendor_delivery_charge, 2))));
  end if;
  select * into v from public.vendors where id = new.vendor_id;
  select * into st from public.vendor_storefronts where id = new.storefront_id;
  s := public.website_settings(v.city_id);
  bal := public.vendor_wallet_balance(v.id);
  if bal <= s.wallet_alert_at and v.user_id is not null and st.id is not null
     and (st.low_balance_alert_at is null or st.low_balance_alert_at < now() - interval '12 hours') then
    perform public.create_user_notification(v.user_id, 'vendor',
      case when bal - s.base_charge < s.wallet_floor then 'Website ne order lena band kar diya' else 'Wallet balance kam hai' end,
      format('Aapka wallet Rs %s hai. Rs %s tak website chalti rahegi. Naye orders ki kamai se balance apne aap theek ho jayega.',
             trim_scale(round(bal, 2)), trim_scale(s.wallet_floor)),
      jsonb_build_object('type', 'website_wallet_low', 'balance', round(bal, 2), 'floor', s.wallet_floor));
    update public.vendor_storefronts set low_balance_alert_at = now() where id = st.id;
  end if;
  return new;
end $$;
drop trigger if exists trg_website_order_delivered_charge on public.orders;
create trigger trg_website_order_delivered_charge after update of status on public.orders
  for each row when (new.channel = 'website') execute function public.website_order_delivered_charge();

-- The wallet note for a website order also shows the delivery fee the hotel's customer paid (it is part of vendor_amount).
-- App orders keep today's note word for word.
create or replace function public.vendor_credit_note(o public.orders)
 returns text
 language sql
 immutable
as $function$
  select case when o.channel = 'website' then
    format('Order #%s (website): items Rs %s - commission Rs %s (%s%%) + delivery fee Rs %s = Rs %s credited to wallet',
           coalesce(o.order_number, left(o.id::text, 6)),
           trim_scale(round(coalesce(o.subtotal, 0), 2)),
           trim_scale(round(coalesce(o.commission_amount, 0), 2)),
           trim_scale(round(case when coalesce(o.subtotal, 0) > 0 then coalesce(o.commission_amount, 0) * 100 / o.subtotal else 0 end, 1)),
           trim_scale(round(coalesce(o.delivery_fee, 0), 2)),
           trim_scale(round(public.vendor_credit_for_order(o), 2)))
  else
    format('Order #%s: items Rs %s - commission Rs %s (%s%%) = Rs %s credited to wallet',
           coalesce(o.order_number, left(o.id::text, 6)),
           trim_scale(round(coalesce(o.subtotal, 0), 2)),
           trim_scale(round(coalesce(o.commission_amount, 0), 2)),
           trim_scale(round(case when coalesce(o.subtotal, 0) > 0 then coalesce(o.commission_amount, 0) * 100 / o.subtotal else 0 end, 1)),
           trim_scale(round(public.vendor_credit_for_order(o), 2)))
  end
$function$;

-- Sndmart-paid rewards (scratch cards, referral bonus, agent commission) are for Sndmart app orders. A website order is
-- the hotel's own customer and Sndmart keeps only 5% (0% on the Rs 999 plan), so a 10% agent commission or a scratch card
-- would cost Sndmart more than it earns. The triggers stay the same and skip website orders.
do $$
begin
  if exists (select 1 from pg_trigger where tgname = 'scratch_card_on_order_placed_trg' and tgrelid = 'public.orders'::regclass) then
    drop trigger scratch_card_on_order_placed_trg on public.orders;
    create trigger scratch_card_on_order_placed_trg after insert on public.orders for each row
      when (new.channel is distinct from 'website') execute function public.scratch_card_on_order_placed();
  end if;
  if exists (select 1 from pg_trigger where tgname = 'scratch_card_on_order_total_set_trg' and tgrelid = 'public.orders'::regclass) then
    drop trigger scratch_card_on_order_total_set_trg on public.orders;
    create trigger scratch_card_on_order_total_set_trg after update of total_amount on public.orders for each row
      when (old.total_amount = 0 and new.total_amount > 0 and new.channel is distinct from 'website') execute function public.scratch_card_on_order_placed();
  end if;
  if exists (select 1 from pg_trigger where tgname = 'referral_on_order_delivered_trg' and tgrelid = 'public.orders'::regclass) then
    drop trigger referral_on_order_delivered_trg on public.orders;
    create trigger referral_on_order_delivered_trg after update of status on public.orders for each row
      when (new.channel is distinct from 'website') execute function public.referral_on_order_delivered();
  end if;
  if exists (select 1 from pg_trigger where tgname = 'agent_commission_on_order_delivered_trg' and tgrelid = 'public.orders'::regclass) then
    drop trigger agent_commission_on_order_delivered_trg on public.orders;
    create trigger agent_commission_on_order_delivered_trg after update of status on public.orders for each row
      when (new.channel is distinct from 'website') execute function public.agent_commission_on_order_delivered();
  end if;
end $$;

-- ---------------------------------------------------------------------------------------------
-- 9. Vendor RPCs ("Meri Website" screen)
-- ---------------------------------------------------------------------------------------------
create or replace function public.website_slug_problem(p_slug text, p_vendor_id uuid)
returns text language plpgsql stable security definer set search_path to 'public' as $$
declare s text := lower(trim(coalesce(p_slug, '')));
begin
  if s !~ '^[a-z0-9]([a-z0-9-]{1,28}[a-z0-9])$' or s ~ '--' then
    return 'Naam 3 se 30 akshar ka ho: sirf a-z, 0-9 aur beech mein "-".';
  end if;
  if s = any (array['www','app','api','admin','mail','m','shop','store','stores','help','support','blog','cdn','static','assets','dashboard',
                    'partner','partners','vendor','vendors','rider','riders','delivery','login','signup','pay','payment','payments','order','orders',
                    'city','cityadmin','superadmin','status','docs','test','demo','dev','staging','web','site','official','home','menu','food']) then
    return 'Ye naam rakha nahi ja sakta. Koi aur naam chunein.';
  end if;
  if s ~ '(sndmart|swiggy|zomato|zepto|blinkit|dunzo|ondc|uber|ola|magicpin|dominos|mcdonald|kfc|pizzahut|starbucks)' then
    return 'Kisi doosri company ka naam nahi rakh sakte. Apne hotel ka naam chunein.';
  end if;
  if exists (select 1 from public.vendor_storefronts where slug = s and vendor_id is distinct from p_vendor_id) then
    return 'Ye naam pehle se kisi aur ka hai.';
  end if;
  return null;
end $$;

create or replace function public.website_slug_suggestion(p_vendor_id uuid)
returns text language plpgsql stable security definer set search_path to 'public' as $$
declare v public.vendors; base text; cand text; i int := 1;
begin
  select * into v from public.vendors where id = p_vendor_id;
  base := trim(both '-' from regexp_replace(lower(coalesce(v.name, 'store')), '[^a-z0-9]+', '-', 'g'));
  base := regexp_replace(base, '(sndmart|swiggy|zomato)', '', 'g');
  base := trim(both '-' from regexp_replace(base, '-+', '-', 'g'));
  if length(base) < 3 then base := base || case when public.website_vendor_kind(v) = 'shop' then '-store' else '-hotel' end; base := trim(both '-' from base); end if;
  base := trim(both '-' from left(base, 26));
  cand := base;
  while public.website_slug_problem(cand, p_vendor_id) is not null and i < 50 loop
    i := i + 1; cand := base || '-' || i;
  end loop;
  return cand;
end $$;

create or replace function public.vendor_check_website_slug(p_slug text)
returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
declare vid uuid := public.current_vendor_id(); problem text;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  problem := public.website_slug_problem(p_slug, vid);
  return jsonb_build_object('slug', lower(trim(coalesce(p_slug, ''))), 'available', problem is null, 'reason', problem,
                            'url', case when problem is null then 'https://' || lower(trim(p_slug)) || '.' || public.website_base_domain() end);
end $$;

create or replace function public.storefront_json(st public.vendor_storefronts)
returns jsonb language sql stable security definer set search_path to 'public' as $$
  select case when st.id is null then null else
    to_jsonb(st) - 'suspended_by' || jsonb_build_object('url', 'https://' || st.slug || '.' || public.website_base_domain()) end
$$;

create or replace function public.vendor_get_my_website()
returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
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
    -- orders per month above which the Rs 999 plan costs less than 5% per order
    'avg_order_value', avg_order,
    'break_even_orders', case when s.commission_percent > 0 then ceil(s.subscription_price / (avg_order * s.commission_percent / 100)) end,
    'stats', stats);
end $$;

-- Saves the website. p: slug, status ('live' | 'paused'), plan, tagline, theme_color, website_discount_percent,
-- customer_delivery_fee_mode, customer_delivery_fee, free_delivery_above. Keys left out keep their value.
create or replace function public.vendor_save_website(p jsonb)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare vid uuid := public.current_vendor_id(); v public.vendors; st public.vendor_storefronts; s public.website_channel_settings;
        problem text; new_slug text; new_plan text; new_status text; color text;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  select * into v from public.vendors where id = vid;
  if public.website_vendor_kind(v) is null then raise exception 'Is category ke liye website abhi nahi hai.'; end if;
  if v.approval_status <> 'approved' or not v.is_active then raise exception 'Aapka account approve hone ke baad website chalu kar sakte hain.'; end if;
  s := public.website_settings(v.city_id);
  select * into st from public.vendor_storefronts where vendor_id = vid for update;

  new_slug := lower(trim(coalesce(p->>'slug', st.slug, public.website_slug_suggestion(vid))));
  problem := public.website_slug_problem(new_slug, vid);
  if problem is not null then raise exception '%', problem; end if;

  new_plan := coalesce(p->>'plan', st.plan, 'commission_5');
  if new_plan not in ('commission_5', 'subscription_999') then raise exception 'Invalid plan'; end if;
  if new_plan = 'subscription_999' and st.plan is distinct from 'subscription_999' and not s.subscription_plan_enabled then
    raise exception 'Rs % wala plan jaldi aa raha hai. Abhi 5%% plan se website chalu karein.', trim_scale(s.subscription_price);
  end if;

  new_status := coalesce(p->>'status', st.status, 'draft');
  if new_status not in ('draft', 'live', 'paused') then raise exception 'Invalid status'; end if;
  if st.status = 'suspended' then raise exception 'Sndmart ne aapki website band ki hai: %. Support se baat karein.', coalesce(st.suspended_reason, 'reason not given'); end if;

  color := nullif(trim(coalesce(p->>'theme_color', st.theme->>'primary_color', '')), '');
  if color is not null and color !~ '^#[0-9a-fA-F]{6}$' then raise exception 'Rang #RRGGBB format mein ho (jaise #E23744).'; end if;

  if st.id is null then
    insert into public.vendor_storefronts(vendor_id, slug, status, plan) values (vid, new_slug, 'draft', new_plan) returning * into st;
  end if;
  begin
  update public.vendor_storefronts set
    slug = new_slug,
    plan = new_plan,
    status = new_status,
    tagline = case when p ? 'tagline' then nullif(trim(p->>'tagline'), '') else tagline end,
    theme = case when color is null then theme - 'primary_color' else theme || jsonb_build_object('primary_color', lower(color)) end,
    website_discount_percent = coalesce((p->>'website_discount_percent')::numeric, website_discount_percent),
    customer_delivery_fee_mode = coalesce(p->>'customer_delivery_fee_mode', customer_delivery_fee_mode),
    customer_delivery_fee = coalesce((p->>'customer_delivery_fee')::numeric, customer_delivery_fee),
    free_delivery_above = case when p ? 'free_delivery_above' then (p->>'free_delivery_above')::numeric else free_delivery_above end,
    -- customisation ("" clears a text)
    about = case when p ? 'about' then nullif(trim(p->>'about'), '') else about end,
    announcement = case when p ? 'announcement' then nullif(trim(p->>'announcement'), '') else announcement end,
    seo_title = case when p ? 'seo_title' then nullif(trim(p->>'seo_title'), '') else seo_title end,
    seo_description = case when p ? 'seo_description' then nullif(trim(p->>'seo_description'), '') else seo_description end,
    contact_phone = case when p ? 'contact_phone' then nullif(regexp_replace(p->>'contact_phone', '[\s-]', '', 'g'), '') else contact_phone end,
    whatsapp_phone = case when p ? 'whatsapp_phone' then nullif(regexp_replace(p->>'whatsapp_phone', '[\s-]', '', 'g'), '') else whatsapp_phone end,
    instagram_url = case when p ? 'instagram_url' then nullif(trim(p->>'instagram_url'), '') else instagram_url end,
    facebook_url = case when p ? 'facebook_url' then nullif(trim(p->>'facebook_url'), '') else facebook_url end,
    category_order = case when jsonb_typeof(p->'category_order') = 'array'
                          then array(select (e)::uuid from jsonb_array_elements_text(p->'category_order') e
                                      where (e)::uuid in (select c.id from public.categories c where c.vendor_id = vid))
                          else category_order end,
    hidden_category_ids = case when jsonb_typeof(p->'hidden_category_ids') = 'array'
                          then array(select (e)::uuid from jsonb_array_elements_text(p->'hidden_category_ids') e
                                      where (e)::uuid in (select c.id from public.categories c where c.vendor_id = vid))
                          else hidden_category_ids end,
    -- settings (0 / "" clears a limit)
    min_order_amount = coalesce((p->>'min_order_amount')::numeric, min_order_amount),
    delivery_radius_km = case when p ? 'delivery_radius_km' then nullif((p->>'delivery_radius_km')::numeric, 0) else delivery_radius_km end,
    accept_cash = coalesce((p->>'accept_cash')::boolean, accept_cash),
    accept_upi = coalesce((p->>'accept_upi')::boolean, accept_upi),
    website_open_time = case when p ? 'website_open_time' then nullif(p->>'website_open_time', '')::time else website_open_time end,
    website_close_time = case when p ? 'website_close_time' then nullif(p->>'website_close_time', '')::time else website_close_time end
   where id = st.id returning * into st;
  exception
    when check_violation then
      get stacked diagnostics problem = constraint_name;
      raise exception '%', case
        when problem like '%about%' then '"About us" 600 akshar tak ho.'
        when problem like '%contact_phone%' or problem like '%whatsapp_phone%' then 'Mobile number 10 digit ka ho (jaise 9876543210).'
        when problem like '%instagram%' then 'Instagram link aise ho: https://instagram.com/aapka_naam'
        when problem like '%facebook%' then 'Facebook link aise ho: https://facebook.com/aapka_page'
        when problem like '%announcement%' then 'Offer line 120 akshar tak ho.'
        when problem like '%seo_title%' then 'Google title 70 akshar tak ho.'
        when problem like '%seo_description%' then 'Google description 160 akshar tak ho.'
        when problem like '%min_order%' then 'Minimum order Rs 0 se Rs 5000 tak ho.'
        when problem like '%radius%' then 'Delivery doori 1 se 30 km tak ho.'
        when problem like '%payment_mode%' then 'Cash ya UPI mein se kam se kam ek chalu rakhein.'
        when problem like '%hours%' then 'Khulne aur band hone ka time dono daalein, ya dono khali chhodein.'
        when problem like '%delivery_fee%' then 'Delivery fee Rs 0 se Rs 200 tak ho.'
        when problem like '%free_above%' then '"Free above" ke liye amount daalein.'
        when problem like '%discount%' then 'Discount 0 se 90% tak ho.'
        else 'Kuch value sahi nahi hai. Dobara check karein.' end;
    when invalid_datetime_format or invalid_text_representation then
      raise exception 'Time ya number sahi format mein daalein.';
  end;
  return public.vendor_get_my_website();
end $$;

-- Items with app price and website price, for the "Website rates" screen.
create or replace function public.vendor_list_website_prices()
returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
declare vid uuid := public.current_vendor_id(); st public.vendor_storefronts; res jsonb;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  select * into st from public.vendor_storefronts where vendor_id = vid;
  if st.id is null then st.vendor_id := vid; st.website_discount_percent := 0; end if;
  select coalesce(jsonb_agg(jsonb_build_object(
           'product_id', p.id, 'name', p.name, 'category', c.name, 'app_price', p.price,
           'website_price', public.website_unit_price(st, p, null::public.product_variants),
           'custom_price', cp.price, 'website_available', coalesce(cp.is_available, true),
           'variants', coalesce((select jsonb_agg(jsonb_build_object(
                        'variant_id', pv.id, 'label', pv.label, 'app_price', pv.price,
                        'website_price', public.website_unit_price(st, p, pv),
                        'custom_price', vp.price, 'website_available', coalesce(vp.is_available, true)) order by pv.price)
                      from public.product_variants pv
                      left join public.product_channel_prices vp on vp.product_id = p.id and vp.variant_id = pv.id and vp.channel = 'website'
                     where pv.product_id = p.id and pv.is_active), '[]'::jsonb))
         order by c.sort_order nulls last, c.name, p.name), '[]'::jsonb) into res
    from public.products p
    left join public.categories c on c.id = p.category_id
    left join public.product_channel_prices cp on cp.product_id = p.id and cp.variant_id is null and cp.channel = 'website'
   where p.vendor_id = vid and p.is_active;
  return jsonb_build_object('discount_percent', st.website_discount_percent, 'items', res);
end $$;

-- p_items: [{product_id, variant_id?, price?, website_available?}]. price null and website_available true = back to the default.
create or replace function public.vendor_set_website_prices(p_items jsonb)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare vid uuid := public.current_vendor_id(); x jsonb; pid uuid; vrid uuid; pr numeric; avail boolean; n int := 0;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  if jsonb_typeof(p_items) is distinct from 'array' then raise exception 'Invalid items'; end if;
  if jsonb_array_length(p_items) > 1000 then raise exception 'Too many items at once'; end if;
  for x in select * from jsonb_array_elements(p_items) loop
    pid := (x->>'product_id')::uuid;
    vrid := nullif(x->>'variant_id', '')::uuid;
    pr := nullif(x->>'price', '')::numeric;
    avail := coalesce((x->>'website_available')::boolean, true);
    if not exists (select 1 from public.products where id = pid and vendor_id = vid) then raise exception 'Item not found in your menu'; end if;
    if vrid is not null and not exists (select 1 from public.product_variants where id = vrid and product_id = pid) then raise exception 'Size not found'; end if;
    if pr is not null and (pr <= 0 or pr > 100000) then raise exception 'Website rate sahi daalein'; end if;
    if pr is null and avail then
      delete from public.product_channel_prices where product_id = pid and variant_id is not distinct from vrid and channel = 'website';
    else
      insert into public.product_channel_prices(vendor_id, product_id, variant_id, channel, price, is_available, updated_at)
      values (vid, pid, vrid, 'website', round(pr, 2), avail, now())
      on conflict (product_id, variant_id, channel) do update set price = excluded.price, is_available = excluded.is_available, updated_at = now();
    end if;
    n := n + 1;
  end loop;
  return jsonb_build_object('saved', n);
end $$;

-- Customers who ordered from this hotel's own website (never the Sndmart app's customers).
create or replace function public.vendor_get_website_customers(p_limit int default 200)
returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
declare vid uuid := public.current_vendor_id(); res jsonb;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  select coalesce(jsonb_agg(r order by r.last_order_at desc), '[]'::jsonb) into res from (
    select o.customer_id,
           coalesce(nullif(pf.full_name, ''), max(ca.recipient_name)) as name,
           coalesce(nullif(pf.phone, ''), max(ca.phone)) as phone,
           count(*) filter (where o.status = 'delivered') as orders,
           coalesce(sum(o.subtotal) filter (where o.status = 'delivered'), 0) as spent,
           max(o.created_at) as last_order_at
      from public.orders o
      left join public.profiles pf on pf.id = o.customer_id
      left join public.customer_addresses ca on ca.id = o.address_id
     where o.vendor_id = vid and o.channel = 'website' and o.status not in ('cancelled', 'rejected')
     group by o.customer_id, pf.full_name, pf.phone
     order by max(o.created_at) desc
     limit least(greatest(coalesce(p_limit, 200), 1), 500)) r;
  return res;
end $$;

-- Sndmart delivery charges taken from the wallet for website orders.
create or replace function public.vendor_website_delivery_charges(p_limit int default 50)
returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
declare vid uuid := public.current_vendor_id(); res jsonb;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  select coalesce(jsonb_agg(r order by r.created_at desc), '[]'::jsonb) into res from (
    select t.id, t.order_id, o.order_number, t.amount, o.delivery_distance_km as distance_km, t.description, t.created_at
      from public.vendor_wallet_transactions t left join public.orders o on o.id = t.order_id
     where t.vendor_id = vid and t.type = 'website_delivery_charge'
     order by t.created_at desc limit least(greatest(coalesce(p_limit, 50), 1), 200)) r;
  return res;
end $$;

-- The "Dashboard" tab: website orders, money, customers, top items and a day-by-day graph for the last p_days days.
create or replace function public.vendor_website_dashboard(p_days int default 30)
returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
declare vid uuid := public.current_vendor_id(); st public.vendor_storefronts; d int; since timestamptz; res jsonb;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  d := least(greatest(coalesce(p_days, 30), 1), 90);
  since := date_trunc('day', now() at time zone 'Asia/Kolkata') at time zone 'Asia/Kolkata' - make_interval(days => d - 1);
  select * into st from public.vendor_storefronts where vendor_id = vid;
  with o as (
    select * from public.orders where vendor_id = vid and channel = 'website' and created_at >= since
  ), del as (select * from o where status = 'delivered'),
  firsts as (
    select customer_id, min(created_at) first_at from public.orders
     where vendor_id = vid and channel = 'website' and status = 'delivered' group by customer_id
  )
  select jsonb_build_object(
    'days', d,
    'orders', (select count(*) from del),
    'sales', coalesce((select sum(subtotal) from del), 0),
    'delivery_fees_collected', coalesce((select sum(delivery_fee) from del), 0),
    'commission', coalesce((select sum(commission_amount) from del), 0),
    'delivery_charges', coalesce((select sum(vendor_delivery_charge) from del), 0),
    'net_earning', coalesce((select sum(vendor_amount - vendor_delivery_charge) from del), 0),
    'avg_order', coalesce((select round(avg(subtotal), 2) from del), 0),
    'cancelled', (select count(*) from o where status in ('cancelled', 'rejected')),
    'open_orders', (select count(*) from o where status in ('pending', 'confirmed', 'preparing', 'ready', 'out_for_delivery')),
    'customers', (select count(distinct customer_id) from del),
    'new_customers', (select count(*) from firsts f where f.first_at >= since),
    'repeat_customers', (select count(*) from (select customer_id from del group by customer_id having count(*) > 1) r),
    'top_items', coalesce((select jsonb_agg(t order by t.qty desc, t.sales desc) from (
        select oi.product_name as name, sum(oi.quantity) as qty, sum(oi.total_price) as sales
          from public.order_items oi join del on del.id = oi.order_id
         where oi.item_status is distinct from 'rejected'
         group by oi.product_name order by sum(oi.quantity) desc, sum(oi.total_price) desc limit 5) t), '[]'::jsonb),
    'daily', coalesce((select jsonb_agg(jsonb_build_object('date', g.day, 'orders', coalesce(x.n, 0), 'sales', coalesce(x.sales, 0)) order by g.day)
        from generate_series((since at time zone 'Asia/Kolkata')::date, (now() at time zone 'Asia/Kolkata')::date, interval '1 day') g(day)
        left join (select (created_at at time zone 'Asia/Kolkata')::date as day, count(*) n, sum(subtotal) sales from del group by 1) x on x.day = g.day::date), '[]'::jsonb),
    'wallet_balance', public.vendor_wallet_balance(vid),
    'accepting_orders', st.id is not null and public.storefront_closed_reason(st) is null,
    'closed_reason', case when st.id is not null then public.storefront_closed_reason(st) end
  ) into res;
  return res;
end $$;

-- Menu categories for the "Look" tab: their order on the website and whether they are hidden there.
create or replace function public.vendor_list_website_categories()
returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
declare vid uuid := public.current_vendor_id(); st public.vendor_storefronts; res jsonb;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  select * into st from public.vendor_storefronts where vendor_id = vid;
  select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name,
           'items', (select count(*) from public.products p where p.category_id = c.id and p.vendor_id = vid and p.is_active),
           'hidden', coalesce(c.id = any (st.hidden_category_ids), false))
         order by coalesce(array_position(st.category_order, c.id), 100000), c.sort_order nulls last, c.name), '[]'::jsonb) into res
    from public.categories c where c.vendor_id = vid and coalesce(c.is_active, true);
  return res;
end $$;

-- ---------------------------------------------------------------------------------------------
-- 10. Admin RPCs
-- ---------------------------------------------------------------------------------------------
create or replace function public.admin_list_storefronts(p_city_id uuid default null)
returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
declare res jsonb;
begin
  if not (public.is_super_admin() or (p_city_id is not null and public.is_city_admin_for(p_city_id))) then raise exception 'Not allowed'; end if;
  select coalesce(jsonb_agg(r order by r.orders_30d desc, r.vendor_name), '[]'::jsonb) into res from (
    select st.id, st.slug, 'https://' || st.slug || '.' || public.website_base_domain() as url, st.status, st.plan, st.website_commission_percent,
           st.website_discount_percent, st.customer_delivery_fee_mode, st.customer_delivery_fee, st.free_delivery_above,
           st.suspended_reason, st.went_live_at, st.created_at,
           v.id as vendor_id, v.name as vendor_name, v.city_id, ci.name as city_name, public.vendor_wallet_balance(v.id) as wallet_balance,
           public.website_vendor_kind(v) as kind, (select c.name from public.store_categories c where c.id = v.store_category_id) as category,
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
end $$;

-- Sndmart can switch a website off (suspended) or back on (live). No approval is needed to go live.
create or replace function public.admin_set_storefront_status(p_storefront_id uuid, p_status text, p_reason text default null)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare st public.vendor_storefronts; v public.vendors;
begin
  select * into st from public.vendor_storefronts where id = p_storefront_id for update;
  if st.id is null then raise exception 'Website not found'; end if;
  select * into v from public.vendors where id = st.vendor_id;
  if not (public.is_super_admin() or public.is_city_admin_for(v.city_id)) then raise exception 'Not allowed'; end if;
  if p_status = 'suspended' then
    if p_reason is null or length(trim(p_reason)) < 5 then raise exception 'Please write the reason (at least 5 letters)'; end if;
    update public.vendor_storefronts set status = 'suspended', suspended_reason = left(trim(p_reason), 300), suspended_at = now(), suspended_by = auth.uid()
     where id = st.id returning * into st;
    if v.user_id is not null then
      perform public.create_user_notification(v.user_id, 'vendor', 'Aapki website band ki gayi', 'Reason: ' || left(trim(p_reason), 200),
                                              jsonb_build_object('type', 'website_suspended', 'storefront_id', st.id));
    end if;
  elsif p_status = 'live' then
    update public.vendor_storefronts set status = 'live', suspended_reason = null, suspended_at = null, suspended_by = null
     where id = st.id returning * into st;
  else
    raise exception 'Status must be live or suspended';
  end if;
  return public.storefront_json(st);
end $$;

-- Admin can move a hotel to the Rs 999 plan or give a special website commission.
create or replace function public.admin_set_storefront_plan(p_storefront_id uuid, p_plan text, p_commission_percent numeric default null)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare st public.vendor_storefronts;
begin
  if not public.is_super_admin() then raise exception 'Not allowed'; end if;
  if p_plan not in ('commission_5', 'subscription_999') then raise exception 'Invalid plan'; end if;
  if p_commission_percent is not null and (p_commission_percent < 0 or p_commission_percent > 50) then raise exception 'Commission must be 0 to 50'; end if;
  perform set_config('sndmart.storefront_admin', 'true', true);
  -- Back on the commission plan without a special rate = the city's website commission (not the 0% of the Rs 999 plan).
  update public.vendor_storefronts s set plan = p_plan,
         website_commission_percent = case when p_plan = 'subscription_999' then 0
                                           else coalesce(p_commission_percent,
                                                         case when s.plan = 'subscription_999'
                                                              then (public.website_settings((select v.city_id from public.vendors v where v.id = s.vendor_id))).commission_percent
                                                              else s.website_commission_percent end) end
   where s.id = p_storefront_id returning * into st;
  if st.id is null then raise exception 'Website not found'; end if;
  return public.storefront_json(st);
end $$;

create or replace function public.admin_get_website_settings(p_city_id uuid)
returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
begin
  if not (public.is_super_admin() or public.is_city_admin_for(p_city_id)) then raise exception 'Not allowed'; end if;
  return to_jsonb(public.website_settings(p_city_id));
end $$;

create or replace function public.admin_save_website_settings(p_city_id uuid, p jsonb)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare cur public.website_channel_settings;
begin
  if not public.is_super_admin() then raise exception 'Only the super admin can change website rates'; end if;
  cur := public.website_settings(p_city_id);
  insert into public.website_channel_settings as w(city_id, base_km, base_charge, per_km_after, wallet_floor, wallet_alert_at,
                                                   commission_percent, subscription_plan_enabled, subscription_price, updated_at, updated_by)
  values (p_city_id,
          coalesce((p->>'base_km')::numeric, cur.base_km), coalesce((p->>'base_charge')::numeric, cur.base_charge),
          coalesce((p->>'per_km_after')::numeric, cur.per_km_after), coalesce((p->>'wallet_floor')::numeric, cur.wallet_floor),
          coalesce((p->>'wallet_alert_at')::numeric, cur.wallet_alert_at), coalesce((p->>'commission_percent')::numeric, cur.commission_percent),
          coalesce((p->>'subscription_plan_enabled')::boolean, cur.subscription_plan_enabled), coalesce((p->>'subscription_price')::numeric, cur.subscription_price),
          now(), auth.uid())
  on conflict (city_id) do update set base_km = excluded.base_km, base_charge = excluded.base_charge, per_km_after = excluded.per_km_after,
     wallet_floor = excluded.wallet_floor, wallet_alert_at = excluded.wallet_alert_at, commission_percent = excluded.commission_percent,
     subscription_plan_enabled = excluded.subscription_plan_enabled, subscription_price = excluded.subscription_price,
     updated_at = now(), updated_by = auth.uid();
  return to_jsonb(public.website_settings(p_city_id));
end $$;

-- ---------------------------------------------------------------------------------------------
-- 11. Row level security and grants
-- ---------------------------------------------------------------------------------------------
alter table public.website_channel_settings enable row level security;
alter table public.vendor_storefronts enable row level security;
alter table public.product_channel_prices enable row level security;

drop policy if exists website_settings_read on public.website_channel_settings;
create policy website_settings_read on public.website_channel_settings for select to authenticated
  using (public.is_super_admin() or public.is_city_admin_for(city_id)
         or city_id = (select v.city_id from public.vendors v where v.id = public.current_vendor_id()));
drop policy if exists website_settings_super_admin_write on public.website_channel_settings;
create policy website_settings_super_admin_write on public.website_channel_settings for all to authenticated
  using (public.is_super_admin()) with check (public.is_super_admin());

drop policy if exists storefronts_read on public.vendor_storefronts;
create policy storefronts_read on public.vendor_storefronts for select to authenticated
  using (vendor_id = public.current_vendor_id() or public.is_super_admin()
         or exists (select 1 from public.vendors v where v.id = vendor_storefronts.vendor_id and public.is_city_admin_for(v.city_id)));

drop policy if exists channel_prices_read on public.product_channel_prices;
create policy channel_prices_read on public.product_channel_prices for select to authenticated
  using (vendor_id = public.current_vendor_id() or public.is_super_admin()
         or exists (select 1 from public.vendors v where v.id = product_channel_prices.vendor_id and public.is_city_admin_for(v.city_id)));

-- Storefronts and website prices are written only through the RPCs above (no direct writes, no truncate).
revoke all on public.website_channel_settings, public.vendor_storefronts, public.product_channel_prices from anon, authenticated, public;
grant select on public.website_channel_settings, public.vendor_storefronts, public.product_channel_prices to authenticated;
grant insert, update, delete on public.website_channel_settings to authenticated;
grant all on public.website_channel_settings, public.vendor_storefronts, public.product_channel_prices to service_role;

do $$
declare f text;
begin
  -- internal helpers: server only
  foreach f in array array[
    'public.website_settings(uuid)', 'public.website_delivery_charge(uuid, numeric)', 'public.website_order_delivery_charge(public.vendors, numeric)',
    'public.trg_storefront_rules()', 'public.website_unit_price(public.vendor_storefronts, public.products, public.product_variants)',
    'public.storefront_closed_reason(public.vendor_storefronts, numeric)', 'public.storefront_customer_delivery_fee(public.vendor_storefronts, numeric)',
    'public.website_cart_lines(public.vendor_storefronts, jsonb)', 'public.website_order_delivered_charge()',
    'public.website_slug_problem(text, uuid)', 'public.website_slug_suggestion(uuid)', 'public.storefront_json(public.vendor_storefronts)',
    'public.storefront_within_hours(public.vendor_storefronts, timestamp with time zone)',
    'public.storefront_order_problem(public.vendor_storefronts, text, numeric, numeric)',
    'public.website_vendor_kind(public.vendors)', 'public.vendor_app_commission_percent(public.vendors)', 'public.website_item_problem(public.products)'] loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
    execute format('grant execute on function %s to service_role', f);
  end loop;
  -- storefront pages (no login needed)
  foreach f in array array['public.get_storefront(text)', 'public.get_storefront_menu(uuid)', 'public.website_base_domain()'] loop
    execute format('revoke all on function %s from public', f);
    execute format('grant execute on function %s to anon, authenticated, service_role', f);
  end loop;
  -- signed-in users (each function checks the caller itself)
  foreach f in array array[
    'public.get_website_quote(uuid, uuid, jsonb)',
    'public.checkout_website_order(uuid, uuid, public.payment_method, jsonb, text)',
    'public.vendor_check_website_slug(text)', 'public.vendor_get_my_website()', 'public.vendor_save_website(jsonb)',
    'public.vendor_list_website_prices()', 'public.vendor_set_website_prices(jsonb)',
    'public.vendor_get_website_customers(integer)', 'public.vendor_website_delivery_charges(integer)',
    'public.vendor_website_dashboard(integer)', 'public.vendor_list_website_categories()',
    'public.admin_list_storefronts(uuid)', 'public.admin_set_storefront_status(uuid, text, text)',
    'public.admin_set_storefront_plan(uuid, text, numeric)', 'public.admin_get_website_settings(uuid)',
    'public.admin_save_website_settings(uuid, jsonb)'] loop
    execute format('revoke all on function %s from public, anon', f);
    execute format('grant execute on function %s to authenticated, service_role', f);
  end loop;
end $$;

commit;
