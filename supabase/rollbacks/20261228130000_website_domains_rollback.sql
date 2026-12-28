-- Rollback for 20261228130000_website_domains.sql: puts back the exact functions that were there before.
begin;

delete from public.api_guard_config where endpoint = 'website_domain';
do $$ begin perform cron.unschedule('website-domain-sweep'); exception when others then null; end $$;
drop trigger if exists trg_storefront_domain_deleted on public.vendor_storefronts;

CREATE OR REPLACE FUNCTION public.trg_storefront_domain_rules()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public'
AS $function$
begin
  if new.custom_domain is null then
    new.domain_verified := false; new.domain_status := 'none'; new.domain_token := null; new.domain_note := null;
    new.domain_added_at := null; new.domain_verified_at := null;
  end if;
  return new;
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
    'fulfilment', jsonb_build_object('delivery', st.delivery_enabled, 'pickup', st.pickup_enabled, 'pickup_note', st.pickup_note),
    'offers', public.website_public_offers(st.id),
    'design', public.storefront_design(st, p_draft),
    'kind', coalesce(public.website_vendor_kind(v), 'hotel'),
    'delivery_by', case when v.delivery_mode = 'own' then 'vendor' else 'sndmart' end,
    'category', (select c.name from public.store_categories c where c.id = v.store_category_id),
    'vendor', jsonb_build_object('id', v.id, 'name', v.name, 'logo_url', v.logo_url, 'banner_url', v.banner_url, 'address', v.address,
                                 'city_id', v.city_id, 'is_open', v.is_open, 'opening_time', v.opening_time, 'closing_time', v.closing_time,
                                 'latitude', v.latitude, 'longitude', v.longitude));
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

drop function if exists public.website_domain_sweep();
drop function if exists public.website_domain_cleaned(text);
drop function if exists public.website_domain_work();
drop function if exists public.website_domain_my();
drop function if exists public.website_domain_cf_set(uuid, text, text, text, text);
drop function if exists public.trg_storefront_domain_deleted();
drop function if exists public.website_domain_host(text);
drop table if exists public.website_domain_cleanup;
alter table public.vendor_storefronts drop column if exists domain_host, drop column if exists cf_hostname_id, drop column if exists domain_checked_at;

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

commit;
