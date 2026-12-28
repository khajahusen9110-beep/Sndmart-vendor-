-- Vendor websites, phase D: a vendor connects its own domain with one DNS record; Cloudflare checks it by itself
begin;

-- the domain is written as biryanihouse.in; the address that is connected is www.biryanihouse.in, because most
-- domain companies cannot point the bare name anywhere
alter table public.vendor_storefronts add column if not exists domain_host text;
alter table public.vendor_storefronts add column if not exists cf_hostname_id text;
alter table public.vendor_storefronts add column if not exists domain_checked_at timestamptz;

-- registrations at Cloudflare that no website uses any more; the sweep removes them there
create table if not exists public.website_domain_cleanup (
  cf_hostname_id text primary key,
  added_at timestamptz not null default now()
);
alter table public.website_domain_cleanup enable row level security;
revoke all on public.website_domain_cleanup from anon, authenticated;

-- biryanihouse.in -> www.biryanihouse.in, biryanihouse.co.in -> www.biryanihouse.co.in, order.biryanihouse.in stays
create or replace function public.website_domain_host(p_domain text)
returns text language sql immutable set search_path to '' as $$
  select case when p_domain is null then null
              when p_domain ~ '^[^.]+\.[^.]+$' or p_domain ~ '^[^.]+\.(co|net|org|firm|gen|ind|com|ac|edu)\.[a-z]{2}$' then 'www.' || p_domain
              else p_domain end
$$;
revoke all on function public.website_domain_host(text) from public, anon, authenticated;

CREATE OR REPLACE FUNCTION public.trg_storefront_domain_rules()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  -- another domain, or none: the old registration at Cloudflare is not needed any more
  if tg_op = 'UPDATE' and new.custom_domain is distinct from old.custom_domain then
    if old.cf_hostname_id is not null then
      insert into public.website_domain_cleanup(cf_hostname_id) values (old.cf_hostname_id) on conflict do nothing;
    end if;
    new.cf_hostname_id := null; new.domain_checked_at := null;
  end if;
  new.domain_host := public.website_domain_host(new.custom_domain);
  if new.custom_domain is null then
    new.domain_verified := false; new.domain_status := 'none'; new.domain_token := null; new.domain_note := null;
    new.domain_added_at := null; new.domain_verified_at := null;
  end if;
  return new;
end $function$;

create or replace function public.trg_storefront_domain_deleted()
returns trigger language plpgsql security definer set search_path to '' as $$
begin
  insert into public.website_domain_cleanup(cf_hostname_id) values (old.cf_hostname_id) on conflict do nothing;
  return old;
end $$;
revoke all on function public.trg_storefront_domain_deleted() from public, anon, authenticated;

drop trigger if exists trg_storefront_domain_deleted on public.vendor_storefronts;
create trigger trg_storefront_domain_deleted after delete on public.vendor_storefronts for each row
  when (old.cf_hostname_id is not null) execute function public.trg_storefront_domain_deleted();
update public.vendor_storefronts set domain_host = public.website_domain_host(custom_domain) where custom_domain is not null and domain_host is null;

-- one record; Cloudflare proves the domain itself
CREATE OR REPLACE FUNCTION public.storefront_domain_json(st vendor_storefronts)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select jsonb_build_object(
    'domain', st.custom_domain, 'status', st.domain_status, 'verified', st.domain_verified, 'note', st.domain_note,
    'allowed', public.website_plan_active(st),
    'host', st.domain_host, 'automatic', st.cf_hostname_id is not null, 'checked_at', st.domain_checked_at,
    -- optional: the bare name can be forwarded to the www address at the domain company
    'forward_from', case when st.domain_host = 'www.' || st.custom_domain then st.custom_domain end,
    'records', case when st.custom_domain is null then '[]'::jsonb else jsonb_build_array(
        jsonb_build_object('type', 'CNAME', 'value', public.website_custom_domain_target(),
                           'name', split_part(st.domain_host, '.', 1))) end)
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
    to_jsonb(st) - 'suspended_by' || jsonb_build_object('url', case when st.domain_verified and st.custom_domain is not null and public.website_plan_active(st)
                                       then 'https://' || coalesce(st.domain_host, st.custom_domain) else 'https://' || st.slug || '.' || public.website_base_domain() end, 'features', public.website_features(st)) end
$function$;

-- only the website-domain edge function: what Cloudflare says about this domain
create or replace function public.website_domain_cf_set(p_storefront_id uuid, p_host text, p_cf_id text, p_status text, p_note text)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare st public.vendor_storefronts; v public.vendors; v_was text;
begin
  if p_status not in ('verified', 'failed', 'pending') then raise exception 'INVALID_STATUS'; end if;
  select * into st from public.vendor_storefronts where id = p_storefront_id for update;
  -- the vendor changed or removed the domain while Cloudflare was answering
  if st.id is null or st.domain_host is distinct from p_host then return null; end if;
  v_was := st.domain_status;
  update public.vendor_storefronts set domain_status = p_status, domain_verified = (p_status = 'verified'), cf_hostname_id = coalesce(p_cf_id, cf_hostname_id),
         domain_verified_at = case when p_status = 'verified' then coalesce(domain_verified_at, now()) end,
         domain_note = left(nullif(btrim(p_note), ''), 200), domain_checked_at = now()
   where id = st.id returning * into st;
  if p_status = 'verified' and v_was is distinct from 'verified' then
    select * into v from public.vendors where id = st.vendor_id;
    if v.user_id is not null then
      perform public.create_user_notification(v.user_id, 'vendor', 'Aapka domain chalu ho gaya', 'Aapki website ab ' || st.domain_host || ' par khulti hai.',
        jsonb_build_object('type', 'website_domain', 'status', 'verified', 'storefront_id', st.id));
    end if;
  end if;
  return public.storefront_domain_json(st);
end $$;
revoke all on function public.website_domain_cf_set(uuid, text, text, text, text) from public, anon, authenticated;
grant execute on function public.website_domain_cf_set(uuid, text, text, text, text) to service_role;

-- the signed-in vendor's website, for the website-domain edge function
create or replace function public.website_domain_my()
returns jsonb language sql stable security definer set search_path to '' as $$
  select jsonb_build_object('id', st.id, 'host', st.domain_host, 'cf_id', st.cf_hostname_id, 'status', st.domain_status, 'allowed', public.website_plan_active(st))
    from public.vendor_storefronts st where st.vendor_id = public.current_vendor_id()
$$;
revoke all on function public.website_domain_my() from public, anon, authenticated;
grant execute on function public.website_domain_my() to authenticated;

-- what the sweep has to do now: new domains still waiting for their DNS record, and old registrations to remove
create or replace function public.website_domain_work()
returns jsonb language sql stable security definer set search_path to '' as $$
  select jsonb_build_object(
    'check', coalesce((select jsonb_agg(jsonb_build_object('id', x.id, 'host', x.domain_host, 'cf_id', x.cf_hostname_id)) from (
        select st.id, st.domain_host, st.cf_hostname_id from public.vendor_storefronts st
         where st.domain_host is not null and st.domain_status = 'pending' and public.website_plan_active(st)
           and st.domain_added_at > now() - interval '14 days' and (st.domain_checked_at is null or st.domain_checked_at < now() - interval '90 seconds')
         order by st.domain_checked_at nulls first limit 20) x), '[]'::jsonb),
    'remove', coalesce((select jsonb_agg(c.cf_hostname_id) from (select cf_hostname_id from public.website_domain_cleanup order by added_at limit 20) c), '[]'::jsonb))
$$;
revoke all on function public.website_domain_work() from public, anon, authenticated;
grant execute on function public.website_domain_work() to service_role;

create or replace function public.website_domain_cleaned(p_cf_id text)
returns void language sql security definer set search_path to '' as $$ delete from public.website_domain_cleanup where cf_hostname_id = p_cf_id $$;
revoke all on function public.website_domain_cleaned(text) from public, anon, authenticated;
grant execute on function public.website_domain_cleaned(text) to service_role;

-- every 3 minutes, but the edge function is called only when there is something to do
create or replace function public.website_domain_sweep()
returns boolean language plpgsql security definer set search_path to '' as $$
declare w jsonb := public.website_domain_work();
begin
  if jsonb_array_length(w->'check') = 0 and jsonb_array_length(w->'remove') = 0 then return false; end if;
  perform net.http_post(url := 'https://zennmoughfhennwgecgo.supabase.co/functions/v1/website-domain', headers := public.internal_push_headers(), body := '{"action":"sweep"}'::jsonb);
  return true;
end $$;
revoke all on function public.website_domain_sweep() from public, anon, authenticated;

do $$ begin perform cron.unschedule('website-domain-sweep'); exception when others then null; end $$;
select cron.schedule('website-domain-sweep', '*/3 * * * *', $c$select public.website_domain_sweep()$c$);

insert into public.api_guard_config(endpoint, enabled, per_subject_cooldown_seconds, per_subject_hourly, per_subject_daily, global_hourly, global_daily, est_cost_paise, blocked_message, note)
values ('website_domain', true, 2, 30, 100, 600, 3000, 0, 'Bahut baar check ho gaya. Thodi der baad dobara koshish karein.', 'Vendor website: own domain at Cloudflare. Subject = user id.')
on conflict (endpoint) do nothing;

-- names of websites: "ola" and "uber" are only refused as a word of their own (kolar, chola-bhature and chocolate are fine),
-- and the names Sndmart uses itself (agent.sndmart.in ...) cannot be taken
create or replace function public.website_slug_problem(p_slug text, p_vendor_id uuid)
returns text language plpgsql stable security definer set search_path to 'public' as $$
declare s text := lower(trim(coalesce(p_slug, '')));
begin
  if s !~ '^[a-z0-9]([a-z0-9-]{1,28}[a-z0-9])$' or s ~ '--' then
    return 'Naam 3 se 30 akshar ka ho: sirf a-z, 0-9 aur beech mein "-".';
  end if;
  if s = any (array['www','app','api','admin','mail','m','shop','store','stores','help','support','blog','cdn','static','assets','dashboard',
                    'partner','partners','vendor','vendors','rider','riders','delivery','login','signup','pay','payment','payments','order','orders',
                    'city','cityadmin','superadmin','status','docs','test','demo','dev','staging','web','site','official','home','menu','food',
                    'agent','agents','telecaller','crm','customer','customers','proxy','origin','fallback','email','smtp','ftp','deals','market','tiffin','voice','call']) then
    return 'Ye naam rakha nahi ja sakta. Koi aur naam chunein.';
  end if;
  if s ~ '(sndmart|swiggy|zomato|zepto|blinkit|dunzo|ondc|magicpin|dominos|mcdonald|kfc|pizzahut|starbucks)' or s ~ '(^|-)(uber|ola)(-|$)' then
    return 'Kisi doosri company ka naam nahi rakh sakte. Apne hotel ka naam chunein.';
  end if;
  if exists (select 1 from public.vendor_storefronts where slug = s and vendor_id is distinct from p_vendor_id) then
    return 'Ye naam pehle se kisi aur ka hai.';
  end if;
  return null;
end $$;

commit;
