-- Vendor websites, phase B: the monthly plan is bought by Razorpay or from the wallet, has an end date, and gates its features
begin;

-- One place decides what a website may do: website_plan_active(). It looks at the end date itself, so an expired plan stops
-- by itself even when no cron job runs. The cron job only sends reminders.
alter table public.vendor_storefronts add column if not exists plan_expires_at timestamptz;
alter table public.vendor_storefronts add column if not exists free_access boolean not null default false;
alter table public.vendor_storefronts add column if not exists plan_reminder text;
comment on column public.vendor_storefronts.free_access is 'Super admin gave this website the paid plan for free (no end date).';
-- a plan given by hand before this migration keeps working for one more month
update public.vendor_storefronts set plan_expires_at = now() + interval '1 month' where plan = 'subscription_999' and plan_expires_at is null;
-- the domain stays saved when a plan ends (it is just not served), and the paid plan may hide the badge
alter table public.vendor_storefronts drop constraint if exists storefront_custom_domain_needs_subscription;
alter table public.vendor_storefronts drop constraint if exists storefront_badge_always_on;

create table if not exists public.website_payments (
  id uuid primary key default gen_random_uuid(),
  storefront_id uuid references public.vendor_storefronts(id) on delete set null,
  vendor_id uuid references public.vendors(id) on delete set null,
  kind text not null check (kind in ('plan', 'ai_credits')),
  months integer check (months between 1 and 12),
  credits integer check (credits between 1 and 10000),
  amount_paise integer not null check (amount_paise >= 0),
  method text not null check (method in ('razorpay', 'wallet', 'admin')),
  status text not null default 'created' check (status in ('created', 'paid', 'refunded')),
  razorpay_order_id text unique,
  razorpay_payment_id text unique,
  period_start timestamptz,
  period_end timestamptz,
  note text,
  created_by uuid,
  created_at timestamptz not null default now(),
  paid_at timestamptz,
  refunded_at timestamptz,
  constraint website_payments_kind_fields check ((kind = 'plan' and months is not null and credits is null) or (kind = 'ai_credits' and credits is not null and months is null))
);
comment on table public.website_payments is 'Payments for the website plan and AI credits. Money is in paise. Only the server functions read and write it.';
create index if not exists website_payments_storefront_idx on public.website_payments(storefront_id, created_at desc);
alter table public.website_payments enable row level security;
revoke all on public.website_payments from anon, authenticated;

alter table public.vendor_wallet_transactions drop constraint if exists vendor_wallet_transactions_type_check;
alter table public.vendor_wallet_transactions add constraint vendor_wallet_transactions_type_check
  check (type = any (array['credit', 'debit', 'adjustment', 'website_delivery_charge', 'own_delivery_cash', 'website_fee']));

create or replace function public.website_plan_active(st public.vendor_storefronts)
returns boolean language sql stable set search_path to '' as $$
  select coalesce(st.free_access, false)
      or (coalesce(st.plan, '') = 'subscription_999' and coalesce(st.plan_expires_at > now(), false))
$$;
revoke all on function public.website_plan_active(public.vendor_storefronts) from public, anon, authenticated;

create or replace function public.website_effective_commission(st public.vendor_storefronts, p_city_id uuid)
returns numeric language sql stable security definer set search_path to '' as $$
  select case when public.website_plan_active(st) then 0::numeric
              -- the plan ended: the normal rate of the city
              when st.plan = 'subscription_999' then (public.website_settings(p_city_id)).commission_percent
              else st.website_commission_percent end
$$;
revoke all on function public.website_effective_commission(public.vendor_storefronts, uuid) from public, anon, authenticated;

-- everything the plan decides, in one answer (vendor app, website, admin panels)
create or replace function public.website_features(st public.vendor_storefronts)
returns jsonb language sql stable security definer set search_path to '' as $$
  select jsonb_build_object(
    'plan_active', public.website_plan_active(st), 'free_access', coalesce(st.free_access, false),
    'plan_expires_at', case when st.plan = 'subscription_999' then st.plan_expires_at end,
    'plan_ended', st.plan = 'subscription_999' and not public.website_plan_active(st),
    'days_left', case when public.website_plan_active(st) and not st.free_access then ceil(extract(epoch from st.plan_expires_at - now()) / 86400)::int end,
    'commission_percent', public.website_effective_commission(st, (select v.city_id from public.vendors v where v.id = st.vendor_id)),
    'custom_domain', public.website_plan_active(st), 'hide_badge', public.website_plan_active(st))
$$;
revoke all on function public.website_features(public.vendor_storefronts) from public, anon, authenticated;

-- the plan decides what is served; nothing is erased when it ends
CREATE OR REPLACE FUNCTION public.trg_storefront_rules()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare s public.website_channel_settings; v public.vendors;
begin
  select * into v from public.vendors where id = new.vendor_id;
  s := public.website_settings(v.city_id);
  new.slug := lower(new.slug);
  if new.plan = 'subscription_999' then
    new.website_commission_percent := 0;
  else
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
end $function$;

CREATE OR REPLACE FUNCTION public.storefront_json(st vendor_storefronts)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select case when st.id is null then null else
    to_jsonb(st) - 'suspended_by' || jsonb_build_object('url', 'https://' || st.slug || '.' || public.website_base_domain(), 'features', public.website_features(st)) end
$function$;

CREATE OR REPLACE FUNCTION public.storefront_public_json(st vendor_storefronts, p_draft boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v public.vendors; reason text;
begin
  select * into v from public.vendors where id = st.vendor_id;
  reason := public.storefront_closed_reason(st);
  return jsonb_build_object(
    'id', st.id, 'slug', st.slug, 'status', st.status, 'preview', p_draft,
    'url', case when st.domain_verified and st.custom_domain is not null and public.website_plan_active(st)
                then 'https://' || st.custom_domain else 'https://' || st.slug || '.' || public.website_base_domain() end,
    'tagline', st.tagline, 'theme', st.theme, 'badge_enabled', st.badge_enabled or not public.website_plan_active(st),
    'about', st.about, 'announcement', st.announcement, 'seo_title', st.seo_title, 'seo_description', st.seo_description,
    'contact', jsonb_build_object('phone', st.contact_phone, 'whatsapp', st.whatsapp_phone, 'instagram', st.instagram_url, 'facebook', st.facebook_url),
    'rules', jsonb_build_object('min_order', st.min_order_amount, 'radius_km', st.delivery_radius_km, 'cash', st.accept_cash, 'upi', st.accept_upi,
                                'open_time', st.website_open_time, 'close_time', st.website_close_time),
    'accepting_orders', reason is null and not (p_draft and st.status = 'draft'), 'closed_reason', coalesce(reason, case when p_draft and st.status = 'draft' then 'Ye preview hai. Website abhi live nahi hai.' end),
    'delivery', jsonb_build_object('mode', st.customer_delivery_fee_mode, 'fee', st.customer_delivery_fee, 'free_above', st.free_delivery_above),
    'design', public.storefront_design(st, p_draft),
    'kind', coalesce(public.website_vendor_kind(v), 'hotel'),
    'delivery_by', case when v.delivery_mode = 'own' then 'vendor' else 'sndmart' end,
    'category', (select c.name from public.store_categories c where c.id = v.store_category_id),
    'vendor', jsonb_build_object('id', v.id, 'name', v.name, 'logo_url', v.logo_url, 'banner_url', v.banner_url, 'address', v.address,
                                 'city_id', v.city_id, 'is_open', v.is_open, 'opening_time', v.opening_time, 'closing_time', v.closing_time,
                                 'latitude', v.latitude, 'longitude', v.longitude));
end $function$;

CREATE OR REPLACE FUNCTION public.get_storefront(p_host text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
    select * into st from public.vendor_storefronts s where s.custom_domain = h and s.domain_verified and public.website_plan_active(s);
  end if;
  if st.id is null or st.status in ('draft', 'suspended') then return null; end if;
  return public.storefront_public_json(st, false);
end $function$;

CREATE OR REPLACE FUNCTION public.storefront_domain_json(st vendor_storefronts)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select jsonb_build_object(
    'domain', st.custom_domain, 'status', st.domain_status, 'verified', st.domain_verified, 'note', st.domain_note,
    'allowed', public.website_plan_active(st),
    'records', case when st.custom_domain is null then '[]'::jsonb else jsonb_build_array(
        jsonb_build_object('type', 'CNAME', 'name', st.custom_domain, 'value', public.website_custom_domain_target()),
        jsonb_build_object('type', 'TXT', 'name', '_sndmart.' || st.custom_domain, 'value', 'sndmart-verify=' || st.domain_token)) end)
$function$;

CREATE OR REPLACE FUNCTION public.vendor_set_website_domain(p_domain text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare st public.vendor_storefronts := public.vendor_my_storefront_for_update(); d text;
begin
  if not public.website_plan_active(st) then raise exception 'Apna domain monthly plan ke saath jodte hain. Pehle plan chalu karein.'; end if;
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
end $function$;

CREATE OR REPLACE FUNCTION public.admin_set_website_domain_status(p_storefront_id uuid, p_status text, p_note text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare st public.vendor_storefronts; v public.vendors;
begin
  if p_status not in ('verified', 'failed', 'pending') then raise exception 'Status must be verified, failed or pending'; end if;
  select * into st from public.vendor_storefronts where id = p_storefront_id for update;
  if st.id is null or st.custom_domain is null then raise exception 'This website has no domain'; end if;
  select * into v from public.vendors where id = st.vendor_id;
  if not (public.is_super_admin() or (v.city_id is not null and public.is_city_admin_for(v.city_id))) then raise exception 'Not allowed'; end if;
  if p_status = 'verified' and not public.website_plan_active(st) then raise exception 'Custom domains are only on the monthly plan'; end if;
  update public.vendor_storefronts set domain_status = p_status, domain_verified = (p_status = 'verified'),
         domain_verified_at = case when p_status = 'verified' then now() end, domain_note = left(nullif(trim(p_note), ''), 200)
   where id = st.id returning * into st;
  if v.user_id is not null and p_status <> 'pending' then
    perform public.create_user_notification(v.user_id, 'vendor',
      case when p_status = 'verified' then 'Aapka domain chalu ho gaya' else 'Domain abhi chalu nahi hua' end,
      case when p_status = 'verified' then 'Aapki website ab ' || st.custom_domain || ' par khulti hai.'
           else coalesce('Wajah: ' || st.domain_note, 'DNS records dobara check karein.') end,
      jsonb_build_object('type', 'website_domain', 'status', p_status, 'storefront_id', st.id));
  end if;
  return public.storefront_domain_json(st) || jsonb_build_object('storefront_id', st.id);
end $function$;

CREATE OR REPLACE FUNCTION public.vendor_save_website(p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
  -- the plan changes only by a payment (or by the super admin), never by saving the website
  if coalesce(p->>'plan', 'commission_5') not in ('commission_5', 'subscription_999') then raise exception 'Invalid plan'; end if;
  if p->>'plan' = 'subscription_999' and st.plan is distinct from 'subscription_999' and not coalesce(st.free_access, false) then
    if not s.subscription_plan_enabled then
      raise exception 'Rs % wala plan jaldi aa raha hai. Abhi 5%% plan se website chalu karein.', trim_scale(s.subscription_price);
    end if;
    raise exception 'Rs % wala plan payment ke baad chalu hota hai. "Plan" mein jaakar payment karein.', trim_scale(s.subscription_price);
  end if;
  new_plan := coalesce(st.plan, 'commission_5');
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
    badge_enabled = case when p ? 'badge_enabled' and public.website_plan_active(st) then (p->>'badge_enabled')::boolean else badge_enabled end,
    tagline = case when p ? 'tagline' then nullif(trim(p->>'tagline'), '') else tagline end,
    theme = case when color is null then theme - 'primary_color' else theme || jsonb_build_object('primary_color', lower(color)) end,
    website_discount_percent = coalesce((p->>'website_discount_percent')::numeric, website_discount_percent),
    customer_delivery_fee_mode = coalesce(p->>'customer_delivery_fee_mode', customer_delivery_fee_mode),
    customer_delivery_fee = coalesce((p->>'customer_delivery_fee')::numeric, customer_delivery_fee),
    free_delivery_above = case when p ? 'free_delivery_above' then (p->>'free_delivery_above')::numeric else free_delivery_above end,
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
end $function$;

CREATE OR REPLACE FUNCTION public.checkout_website_order(p_storefront_id uuid, p_address_id uuid, p_payment_method payment_method, p_items jsonb, p_notes text DEFAULT NULL::text)
 RETURNS orders
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
  v_commission := round(v_sub * public.website_effective_commission(st, v.city_id) / 100, 2);
  if p_payment_method = 'cash' and public.website_vendor_kind(v) = 'shop' then
    v_cod_limit := least(coalesce((select cc.cod_limit from public.city_store_categories cc where cc.city_id = v.city_id and cc.category_id = v.store_category_id), 1000000000),
                         coalesce(v.store_cod_limit, 1000000000));
    if v_sub + v_fee > v_cod_limit then
      raise exception 'Cash on delivery is available only for orders up to Rs % here. Please pay with UPI.', trim_scale(v_cod_limit);
    end if;
  end if;
  perform set_config('sndmart.internal_checkout', 'true', true);
  update public.orders set subtotal = v_sub, delivery_fee = v_fee, total_amount = v_sub + v_fee, commission_amount = v_commission,
                           vendor_amount = v_sub - v_commission + v_fee, vendor_delivery_charge = v_charge, updated_at = now()
   where id = o.id returning * into o;
  o := public.apply_cod_advance(o.id);
  perform public.notify_vendor_website_order(o.id);
  return o;
end $function$;

-- plan and credit payments from the wallet are their own line, so the difference stays zero
CREATE OR REPLACE FUNCTION public.city_admin_vendor_wallet_reconciliation(p_city_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
        'own_delivery_cash', coalesce((select sum(t.amount) from public.vendor_wallet_transactions t where t.vendor_id = v.id and t.type = 'own_delivery_cash'), 0),
        'website_fees', coalesce((select sum(t.amount) from public.vendor_wallet_transactions t where t.vendor_id = v.id and t.type = 'website_fee'), 0),
        'balance', public.vendor_wallet_balance(v.id),
        'pending_withdrawal', coalesce((select sum(w.amount) from public.vendor_withdrawals w where w.vendor_id = v.id and w.status in ('pending', 'approved')), 0),
        'difference', round(public.vendor_wallet_balance(v.id) - (
            coalesce((select sum(o.vendor_amount) from public.orders o where o.vendor_id = v.id and o.status = 'delivered'), 0)
            - coalesce((select sum(t.amount) from public.vendor_wallet_transactions t where t.vendor_id = v.id and t.type = 'debit' and t.description not like 'Commission on earlier%'), 0)
            + coalesce((select sum(t.amount) from public.vendor_wallet_transactions t where t.vendor_id = v.id and t.type = 'adjustment'), 0)
            - coalesce((select sum(t.amount) from public.vendor_wallet_transactions t where t.vendor_id = v.id and t.type = 'website_delivery_charge'), 0)
            - coalesce((select sum(t.amount) from public.vendor_wallet_transactions t where t.vendor_id = v.id and t.type = 'website_fee'), 0)
            - coalesce((select sum(t.amount) from public.vendor_wallet_transactions t where t.vendor_id = v.id and t.type = 'own_delivery_cash'), 0)), 2)
      ) as row
      from public.vendors v
      where v.city_id = p_city_id
        and exists (select 1 from public.vendor_wallet_transactions t where t.vendor_id = v.id)
    ) x), '[]'::jsonb);
end; $function$;

-- gives what was paid for, exactly once (the caller holds the lock on the payment row)
create or replace function public.website_payment_apply(p_id uuid)
returns void language plpgsql security definer set search_path to '' as $$
declare pay public.website_payments; st public.vendor_storefronts; v public.vendors; v_from timestamptz; v_to timestamptz;
begin
  select * into pay from public.website_payments where id = p_id;
  select * into st from public.vendor_storefronts where id = pay.storefront_id for update;
  if st.id is null then return; end if;
  select * into v from public.vendors where id = st.vendor_id;
  if pay.kind = 'plan' then
    -- a renewal before the end is added after the days already paid for
    v_from := greatest(now(), case when st.plan = 'subscription_999' then coalesce(st.plan_expires_at, now()) else now() end);
    v_to := v_from + make_interval(months => pay.months);
    update public.vendor_storefronts set plan = 'subscription_999', plan_expires_at = v_to, plan_reminder = null where id = st.id;
    update public.website_payments set period_start = v_from, period_end = v_to where id = pay.id;
    if v.user_id is not null then
      perform public.create_user_notification(v.user_id, 'vendor', 'Website plan chalu hai',
        format('Aapka plan %s tak chalu hai. Website orders par koi commission nahi lagega.', to_char(v_to at time zone 'Asia/Kolkata', 'DD Mon YYYY')),
        jsonb_build_object('type', 'website_plan', 'storefront_id', st.id, 'expires_at', v_to));
    end if;
  end if;
end $$;
revoke all on function public.website_payment_apply(uuid) from public, anon, authenticated;

-- the price always comes from here, never from the app (quantity = months of the plan, or number of AI credits)
create or replace function public.website_payment_price(st public.vendor_storefronts, p_kind text, p_quantity integer)
returns integer language plpgsql stable security definer set search_path to '' as $$
declare s public.website_channel_settings;
begin
  s := public.website_settings((select v.city_id from public.vendors v where v.id = st.vendor_id));
  if p_kind = 'plan' then
    if not s.subscription_plan_enabled then raise exception 'PLAN_NOT_AVAILABLE'; end if;
    if coalesce(st.free_access, false) then raise exception 'ALREADY_FREE'; end if;
    if p_quantity is null or p_quantity not in (1, 3, 6, 12) then raise exception 'INVALID_REQUEST'; end if;
    return round(s.subscription_price * 100)::integer * p_quantity;
  end if;
  raise exception 'INVALID_REQUEST';
end $$;
revoke all on function public.website_payment_price(public.vendor_storefronts, text, integer) from public, anon, authenticated;

create or replace function public.website_payment_storefront(p_user_id uuid)
returns public.vendor_storefronts language plpgsql stable security definer set search_path to '' as $$
declare st public.vendor_storefronts;
begin
  select s.* into st from public.vendor_storefronts s join public.vendors v on v.id = s.vendor_id
   where v.user_id = p_user_id and v.is_active and v.approval_status = 'approved';
  if st.id is null then raise exception 'NO_WEBSITE'; end if;
  if st.status = 'suspended' then raise exception 'WEBSITE_SUSPENDED'; end if;
  return st;
end $$;
revoke all on function public.website_payment_storefront(uuid) from public, anon, authenticated;

-- used by the website-payment edge function
create or replace function public.website_payment_prepare(p_user_id uuid, p_kind text, p_quantity integer default null)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare st public.vendor_storefronts; pay public.website_payments; v_paise integer;
begin
  st := public.website_payment_storefront(p_user_id);
  perform 1 from public.vendor_storefronts where id = st.id for update;
  v_paise := public.website_payment_price(st, p_kind, p_quantity);
  -- tapping "Pay" twice opens the same payment
  select * into pay from public.website_payments where storefront_id = st.id and kind = p_kind and method = 'razorpay' and status = 'created'
     and amount_paise = v_paise and coalesce(months, credits) = p_quantity and created_at > now() - interval '30 minutes' order by created_at desc limit 1;
  if pay.id is null then
    insert into public.website_payments(storefront_id, vendor_id, kind, months, credits, amount_paise, method, created_by)
    values (st.id, st.vendor_id, p_kind, case when p_kind = 'plan' then p_quantity end, case when p_kind = 'ai_credits' then p_quantity end, v_paise, 'razorpay', p_user_id) returning * into pay;
  end if;
  return jsonb_build_object('id', pay.id, 'amount_paise', pay.amount_paise, 'razorpay_order_id', pay.razorpay_order_id, 'status', pay.status);
end $$;
revoke all on function public.website_payment_prepare(uuid, text, integer) from public, anon, authenticated;
grant execute on function public.website_payment_prepare(uuid, text, integer) to service_role;

create or replace function public.website_payment_get(p_user_id uuid, p_id uuid)
returns jsonb language sql stable security definer set search_path to '' as $$
  select jsonb_build_object('id', p.id, 'amount_paise', p.amount_paise, 'razorpay_order_id', p.razorpay_order_id, 'status', p.status)
    from public.website_payments p join public.vendors v on v.id = p.vendor_id
   where p.id = p_id and v.user_id = p_user_id and p.method = 'razorpay'
$$;
revoke all on function public.website_payment_get(uuid, uuid) from public, anon, authenticated;
grant execute on function public.website_payment_get(uuid, uuid) to service_role;

create or replace function public.website_payment_set_order(p_id uuid, p_order_id text)
returns text language plpgsql security definer set search_path to '' as $$
declare v text;
begin
  -- two taps at once: the first Razorpay order wins and both get it
  update public.website_payments set razorpay_order_id = p_order_id where id = p_id and razorpay_order_id is null and status = 'created';
  select razorpay_order_id into v from public.website_payments where id = p_id;
  return v;
end $$;
revoke all on function public.website_payment_set_order(uuid, text) from public, anon, authenticated;
grant execute on function public.website_payment_set_order(uuid, text) to service_role;

-- called by the edge function (after the signature check) and by the Razorpay webhook; safe to call many times
create or replace function public.website_payment_mark_paid(p_order_id text, p_payment_id text, p_amount_paise integer)
returns text language plpgsql security definer set search_path to '' as $$
declare pay public.website_payments;
begin
  if coalesce(p_order_id, '') = '' or coalesce(p_payment_id, '') = '' then return 'not_found'; end if;
  select * into pay from public.website_payments where razorpay_order_id = p_order_id for update;
  if pay.id is null then return 'not_found'; end if;
  if pay.status = 'paid' then return 'already_paid'; end if;
  if pay.status <> 'created' then return pay.status; end if;
  if p_amount_paise is distinct from pay.amount_paise then return 'amount_mismatch'; end if;
  update public.website_payments set status = 'paid', razorpay_payment_id = p_payment_id, paid_at = now() where id = pay.id;
  perform public.website_payment_apply(pay.id);
  return 'paid';
end $$;
revoke all on function public.website_payment_mark_paid(text, text, integer) from public, anon, authenticated;
grant execute on function public.website_payment_mark_paid(text, text, integer) to service_role;

-- wallet money that is free to spend: the balance without withdrawals that are still on their way
create or replace function public.vendor_wallet_available(p_vendor uuid)
returns numeric language sql stable security definer set search_path to '' as $$
  select public.vendor_wallet_balance(p_vendor)
       - coalesce((select sum(w.amount) from public.vendor_withdrawals w where w.vendor_id = p_vendor and w.status in ('pending', 'approved')), 0)
$$;
revoke all on function public.vendor_wallet_available(uuid) from public, anon, authenticated;

create or replace function public.website_payment_error(p_code text)
returns text language sql immutable set search_path to '' as $$
  select case p_code
    when 'NO_WEBSITE' then 'Pehle website ka naam chun kar website banayein.'
    when 'WEBSITE_SUSPENDED' then 'Aapki website abhi band hai. Support se baat karein.'
    when 'PLAN_NOT_AVAILABLE' then 'Ye plan aapke sheher mein abhi chalu nahi hai.'
    when 'ALREADY_FREE' then 'Aapki website par ye plan pehle se free hai.'
    when 'INVALID_REQUEST' then 'Ye chunav sahi nahi hai. Dobara koshish karein.'
    else p_code end
$$;
revoke all on function public.website_payment_error(text) from public, anon, authenticated;

create or replace function public.vendor_pay_website_from_wallet(p_kind text, p_quantity integer default null)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare st public.vendor_storefronts; pay public.website_payments; v_paise integer; v_amount numeric;
begin
  if auth.uid() is null then raise exception 'Please sign in again.'; end if;
  begin
    st := public.website_payment_storefront(auth.uid());
    v_paise := public.website_payment_price(st, p_kind, p_quantity);
  exception when raise_exception then raise exception '%', public.website_payment_error(sqlerrm); end;
  -- same lock as a withdrawal request, so the same money cannot be used twice
  perform 1 from public.vendors where id = st.vendor_id for update;
  -- a double tap does not pay twice
  if exists (select 1 from public.website_payments where storefront_id = st.id and kind = p_kind and method = 'wallet' and status = 'paid' and paid_at > now() - interval '20 seconds') then
    raise exception 'Ye payment abhi ho chuka hai.';
  end if;
  v_amount := v_paise / 100.0;
  if public.vendor_wallet_available(st.vendor_id) < v_amount then
    raise exception 'Wallet mein Rs % chahiye, abhi Rs % hai. UPI se payment karein.', trim_scale(round(v_amount, 2)), trim_scale(round(greatest(public.vendor_wallet_available(st.vendor_id), 0), 2));
  end if;
  insert into public.website_payments(storefront_id, vendor_id, kind, months, credits, amount_paise, method, status, paid_at, created_by)
  values (st.id, st.vendor_id, p_kind, case when p_kind = 'plan' then p_quantity end, case when p_kind = 'ai_credits' then p_quantity end, v_paise, 'wallet', 'paid', now(), auth.uid()) returning * into pay;
  if v_paise > 0 then
    insert into public.vendor_wallet_transactions(vendor_id, type, amount, description)
    values (st.vendor_id, 'website_fee', round(v_amount, 2), format('Website plan, %s month(s): Rs %s', p_quantity, trim_scale(round(v_amount, 2))));
  end if;
  perform public.website_payment_apply(pay.id);
  return public.vendor_get_website_plan();
end $$;
revoke all on function public.vendor_pay_website_from_wallet(text, integer) from public, anon, authenticated;
grant execute on function public.vendor_pay_website_from_wallet(text, integer) to authenticated;

-- the "Plan" page of the vendor app
create or replace function public.vendor_get_website_plan()
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare vid uuid := public.current_vendor_id(); st public.vendor_storefronts; s public.website_channel_settings; v_wallet numeric; v_month record;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  select * into st from public.vendor_storefronts where vendor_id = vid;
  s := public.website_settings((select v.city_id from public.vendors v where v.id = vid));
  v_wallet := public.vendor_wallet_available(vid);
  select count(*) as orders, coalesce(sum(o.subtotal), 0) as sales into v_month from public.orders o
   where o.vendor_id = vid and o.channel = 'website' and o.status = 'delivered' and o.created_at > now() - interval '30 days';
  return jsonb_build_object(
    'has_website', st.id is not null,
    'features', case when st.id is not null then public.website_features(st) end,
    'on_sale', s.subscription_plan_enabled and st.id is not null and not coalesce(st.free_access, false),
    'price', s.subscription_price, 'commission_percent', s.commission_percent,
    'months', jsonb_build_array(1, 3, 6, 12),
    'wallet_available', round(v_wallet, 2),
    -- a payment that was opened in the last 2 days and never confirmed: the app asks Razorpay once more
    'pending_payment_id', (select p.id from public.website_payments p where p.vendor_id = vid and p.method = 'razorpay' and p.status = 'created'
                              and p.razorpay_order_id is not null and p.created_at > now() - interval '2 days' order by p.created_at desc limit 1),
    'orders_30d', v_month.orders, 'sales_30d', v_month.sales,
    -- what the commission plan would have cost on the last 30 days of website sales
    'commission_would_be_30d', round(v_month.sales * s.commission_percent / 100, 2),
    'payments', coalesce((select jsonb_agg(jsonb_build_object('id', p.id, 'kind', p.kind, 'months', p.months, 'credits', p.credits, 'amount', p.amount_paise / 100.0,
                                  'method', p.method, 'status', p.status, 'paid_at', p.paid_at, 'period_end', p.period_end) order by p.paid_at desc)
        from (select * from public.website_payments x where x.vendor_id = vid and x.status in ('paid', 'refunded') order by x.paid_at desc limit 24) p), '[]'::jsonb));
end $$;
revoke all on function public.vendor_get_website_plan() from public, anon, authenticated;
grant execute on function public.vendor_get_website_plan() to authenticated;

CREATE OR REPLACE FUNCTION public.admin_set_storefront_plan(p_storefront_id uuid, p_plan text, p_commission_percent numeric DEFAULT NULL::numeric)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare st public.vendor_storefronts; v_city uuid;
begin
  select v.city_id into v_city from public.vendor_storefronts s join public.vendors v on v.id = s.vendor_id where s.id = p_storefront_id;
  if not (public.is_super_admin() or (v_city is not null and public.is_city_admin_for(v_city))) then raise exception 'Not allowed'; end if;
  if p_plan not in ('commission_5', 'subscription_999') then raise exception 'Invalid plan'; end if;
  if p_commission_percent is not null and (p_commission_percent < 0 or p_commission_percent > 50) then raise exception 'Commission must be 0 to 50'; end if;
  perform set_config('sndmart.storefront_admin', 'true', true);
  update public.vendor_storefronts s set plan = p_plan,
         -- given by hand: one month from now, or one more month after the days that are left
         plan_expires_at = case when p_plan = 'subscription_999' then greatest(now(), case when s.plan = 'subscription_999' then coalesce(s.plan_expires_at, now()) else now() end) + interval '1 month' end,
         plan_reminder = null,
         website_commission_percent = case when p_plan = 'subscription_999' then 0
                                           else coalesce(p_commission_percent,
                                                         case when s.plan = 'subscription_999'
                                                              then (public.website_settings((select v.city_id from public.vendors v where v.id = s.vendor_id))).commission_percent
                                                              else s.website_commission_percent end) end
   where s.id = p_storefront_id returning * into st;
  if st.id is null then raise exception 'Website not found'; end if;
  if p_plan = 'subscription_999' then
    insert into public.website_payments(storefront_id, vendor_id, kind, months, amount_paise, method, status, paid_at, period_start, period_end, note, created_by)
    values (st.id, st.vendor_id, 'plan', 1, 0, 'admin', 'paid', now(), st.plan_expires_at - interval '1 month', st.plan_expires_at, 'Given by the super admin', auth.uid());
  end if;
  return public.storefront_json(st);
end $function$;

create or replace function public.admin_set_storefront_free_access(p_storefront_id uuid, p_free boolean)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare st public.vendor_storefronts;
begin
  if not public.is_super_admin() then raise exception 'Not allowed'; end if;
  update public.vendor_storefronts set free_access = coalesce(p_free, false) where id = p_storefront_id returning * into st;
  if st.id is null then raise exception 'Website not found'; end if;
  return public.storefront_json(st);
end $$;
revoke all on function public.admin_set_storefront_free_access(uuid, boolean) from public, anon, authenticated;
grant execute on function public.admin_set_storefront_free_access(uuid, boolean) to authenticated;

-- gives the money back to the vendor's wallet and takes back the days that were bought
create or replace function public.admin_refund_website_payment(p_id uuid, p_reason text)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare pay public.website_payments; v_user uuid;
begin
  if not public.is_super_admin() then raise exception 'Not allowed'; end if;
  if length(trim(coalesce(p_reason, ''))) < 5 then raise exception 'Please write the reason (at least 5 letters)'; end if;
  select * into pay from public.website_payments where id = p_id for update;
  if pay.id is null then raise exception 'Payment not found'; end if;
  if pay.status <> 'paid' then raise exception 'Only a paid payment can be refunded'; end if;
  if pay.vendor_id is null then raise exception 'This vendor no longer exists'; end if;
  update public.website_payments set status = 'refunded', refunded_at = now(), note = left(trim(p_reason), 200) where id = pay.id;
  if pay.amount_paise > 0 then
    insert into public.vendor_wallet_transactions(vendor_id, type, amount, description)
    values (pay.vendor_id, 'adjustment', round(pay.amount_paise / 100.0, 2), format('Website payment returned: Rs %s. %s', trim_scale(round(pay.amount_paise / 100.0, 2)), left(trim(p_reason), 120)));
  end if;
  if pay.kind = 'plan' then
    update public.vendor_storefronts set plan_expires_at = plan_expires_at - (pay.period_end - pay.period_start) where id = pay.storefront_id and plan_expires_at is not null;
  end if;
  select user_id into v_user from public.vendors where id = pay.vendor_id;
  if v_user is not null then
    perform public.create_user_notification(v_user, 'vendor', 'Website payment wapas aaya',
      format('Rs %s aapke wallet mein aa gaya. Wajah: %s', trim_scale(round(pay.amount_paise / 100.0, 2)), left(trim(p_reason), 120)), jsonb_build_object('type', 'website_plan'));
  end if;
  return jsonb_build_object('ok', true, 'refunded', pay.amount_paise / 100.0);
end $$;
revoke all on function public.admin_refund_website_payment(uuid, text) from public, anon, authenticated;
grant execute on function public.admin_refund_website_payment(uuid, text) to authenticated;

create or replace function public.admin_list_website_payments(p_city_id uuid default null, p_limit integer default 200)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  if not (public.is_super_admin() or (p_city_id is not null and public.is_city_admin_for(p_city_id))) then raise exception 'Not allowed'; end if;
  return coalesce((select jsonb_agg(r order by r.paid_at desc) from (
    select p.id, p.kind, p.months, p.credits, p.amount_paise / 100.0 as amount, p.method, p.status, p.paid_at, p.period_start, p.period_end, p.note,
           p.razorpay_payment_id, v.id as vendor_id, v.name as vendor_name, v.city_id, st.slug
      from public.website_payments p left join public.vendors v on v.id = p.vendor_id left join public.vendor_storefronts st on st.id = p.storefront_id
     where p.status in ('paid', 'refunded') and (p_city_id is null or v.city_id = p_city_id)
     order by p.paid_at desc limit least(greatest(coalesce(p_limit, 200), 1), 1000)) r), '[]'::jsonb);
end $$;
revoke all on function public.admin_list_website_payments(uuid, integer) from public, anon, authenticated;
grant execute on function public.admin_list_website_payments(uuid, integer) to authenticated;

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
end $function$;

-- once a day: "plan ends in 3 days" and "plan ended"
create or replace function public.website_plan_reminders()
returns integer language plpgsql security definer set search_path to '' as $$
declare r record; v_key text; n integer := 0;
begin
  for r in select s.id, s.plan_expires_at, s.plan_reminder, v.user_id, v.city_id, s.plan_expires_at > now() as before
             from public.vendor_storefronts s join public.vendors v on v.id = s.vendor_id
            where s.plan = 'subscription_999' and not s.free_access and s.status <> 'suspended' and v.user_id is not null
              and s.plan_expires_at between now() - interval '7 days' and now() + interval '3 days' loop
    v_key := case when r.before then 'soon ' else 'ended ' end || r.plan_expires_at::date;
    continue when r.plan_reminder is not distinct from v_key;
    perform public.create_user_notification(r.user_id, 'vendor',
      case when r.before then 'Website plan khatam hone wala hai' else 'Website plan khatam ho gaya' end,
      case when r.before then format('Aapka plan %s ko khatam hoga. Abhi renew karein, bache hue din jud jayenge.', to_char(r.plan_expires_at at time zone 'Asia/Kolkata', 'DD Mon'))
           else format('Website chalu hai, par ab har order par %s%% commission lagega aur apna domain nahi khulega. Plan renew karein.', trim_scale((public.website_settings(r.city_id)).commission_percent)) end,
      jsonb_build_object('type', 'website_plan', 'storefront_id', r.id, 'expires_at', r.plan_expires_at));
    update public.vendor_storefronts set plan_reminder = v_key where id = r.id;
    n := n + 1;
  end loop;
  return n;
end $$;
revoke all on function public.website_plan_reminders() from public, anon, authenticated;

select cron.schedule('website-plan-reminders', '37 4 * * *', 'select public.website_plan_reminders()');

commit;
