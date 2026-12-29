-- Login with number and OTP in all three apps, and registrations that go on where they stopped.
-- 1. registration_drafts: what a new shop owner or delivery partner has filled in so far, saved on the server after every step. The same number and OTP
--    (also on a new phone) opens the application at the step where it stopped. Sending the application deletes the draft.
-- 2. registration_submit: the server checks the application and makes the vendors / delivery_partners row. A rejected application is corrected and sent
--    again in the same row, so nobody ends up with two rows.
-- 3. One number, three apps: app_session_start ends only the older sessions of the SAME app. A login in the vendor app no longer signs the customer app out.
-- 4. Admin: the list of incomplete applications (super admin: all, city admin: own city), with "contacted", a note and "remove from the list".
-- 5. Closed: a signed-in person could add their own shop as already approved, with their own commission. A self-made row is always pending now.
begin;

-- ---------------------------------------------------------------- tables
create table if not exists public.registration_drafts (
  user_id uuid not null references auth.users(id) on delete cascade,
  kind text not null check (kind in ('vendor', 'partner')),
  step smallint not null default 1 check (step between 1 and 3),
  data jsonb not null default '{}'::jsonb check (jsonb_typeof(data) = 'object'),
  city_id uuid references public.cities(id) on delete set null,
  contacted_at timestamptz,
  contacted_by uuid,
  admin_note text check (length(admin_note) <= 500),
  -- removed from the admin's list; comes back when the person goes on with the application
  hidden_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  primary key (user_id, kind)
);
create index if not exists registration_drafts_city_idx on public.registration_drafts (city_id, updated_at desc);
alter table public.registration_drafts enable row level security;
revoke all on public.registration_drafts from public, anon, authenticated;

-- which session belongs to which app; only app_session_start reads and writes it
create table if not exists public.app_sessions (
  session_id uuid primary key,
  user_id uuid not null references auth.users(id) on delete cascade,
  app text not null check (app in ('customer', 'vendor', 'partner')),
  started_at timestamptz not null default now()
);
create index if not exists app_sessions_user_idx on public.app_sessions (user_id, app);
alter table public.app_sessions enable row level security;
revoke all on public.app_sessions from public, anon, authenticated;

-- ---------------------------------------------------------------- small helpers
create or replace function public.registration_uuid(p text) returns uuid
language sql immutable set search_path to '' as $$
  select case when p ~ '^[0-9a-fA-F]{8}-([0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}$' then p::uuid end $$;

-- A document counts only when it lies in the person's own folder and is really there.
create or replace function public.registration_has_doc(p_user uuid, p_kind text, p_path text) returns boolean
language sql stable security definer set search_path to '' as $$
  select coalesce(p_path like p_user::text || '/%', false)
     and exists (select 1 from storage.objects o where o.name = p_path
                  and o.bucket_id = case p_kind when 'vendor' then 'vendor-kyc-documents' else 'delivery-partner-kyc-documents' end) $$;

-- Only known fields, as short texts; anything else is dropped, so saving never fails because of one odd value.
create or replace function public.registration_clean(p_user uuid, p_kind text, p_data jsonb) returns jsonb
language plpgsql stable security definer set search_path to '' as $$
declare k text; v text; r jsonb := '{}'::jsonb;
  keys text[] := case p_kind
    when 'vendor' then array['owner_name','shop_name','whatsapp','email','vendor_type','store_category_id','city_id','address','latitude','longitude','opening_time','closing_time','license_path','aadhaar_path']
    else array['name','city_id','vehicle_type','vehicle_number','aadhaar_path','licence_path'] end;
begin
  if p_data is null or jsonb_typeof(p_data) <> 'object' then return r; end if;
  foreach k in array keys loop
    if jsonb_typeof(p_data->k) not in ('string', 'number') then continue; end if;
    v := nullif(btrim(regexp_replace(p_data->>k, '[[:cntrl:]]+', ' ', 'g')), '');
    if v is null then continue; end if;
    v := left(v, case k when 'address' then 400 when 'license_path' then 300 when 'aadhaar_path' then 300 when 'licence_path' then 300 else 120 end);
    if k in ('city_id', 'store_category_id') and public.registration_uuid(v) is null then continue; end if;
    if k = 'city_id' and not exists (select 1 from public.cities c where c.id = v::uuid) then continue; end if;
    if k = 'store_category_id' and not exists (select 1 from public.store_categories c where c.id = v::uuid) then continue; end if;
    if k = 'vendor_type' and v not in ('hotel', 'grocery') then continue; end if;
    if k = 'vehicle_type' and v not in ('bike', 'scooter', 'ev', 'cycle') then continue; end if;
    if k in ('latitude', 'longitude') and (v !~ '^-?[0-9]{1,3}(\.[0-9]{1,15})?$' or abs(v::numeric) > case k when 'latitude' then 90 else 180 end) then continue; end if;
    if k in ('opening_time', 'closing_time') then
      v := (regexp_match(v, '^((?:[01]?[0-9]|2[0-3]):[0-5][0-9])'))[1];
      if v is null then continue; end if;
    end if;
    if k like '%\_path' and not public.registration_has_doc(p_user, p_kind, v) then continue; end if;
    r := r || jsonb_build_object(k, v);
  end loop;
  return r;
end $$;

-- What is still missing, in words for the applicant and for the admin.
create or replace function public.registration_missing(p_kind text, d jsonb) returns text[]
language sql immutable set search_path to '' as $$
  select coalesce(array_agg(label order by n), '{}'::text[]) from (
    select 1 n, 'Owner name' label where p_kind = 'vendor' and length(coalesce(d->>'owner_name', '')) < 2
    union all select 2, case when d->>'vendor_type' = 'grocery' then 'Shop name' else 'Hotel or shop name' end where p_kind = 'vendor' and length(coalesce(d->>'shop_name', '')) < 2
    union all select 3, 'Shop category' where p_kind = 'vendor' and d->>'vendor_type' = 'grocery' and d->>'store_category_id' is null
    union all select 4, 'Full name' where p_kind = 'partner' and length(coalesce(d->>'name', '')) < 2
    union all select 5, 'City' where d->>'city_id' is null
    union all select 6, 'Address' where p_kind = 'vendor' and length(coalesce(d->>'address', '')) < 5
    union all select 7, 'Location on the map' where p_kind = 'vendor' and (d->>'latitude' is null or d->>'longitude' is null)
    union all select 8, 'Vehicle type' where p_kind = 'partner' and d->>'vehicle_type' is null
    union all select 9, 'Vehicle number' where p_kind = 'partner' and coalesce(d->>'vehicle_type', '') <> 'cycle' and length(regexp_replace(coalesce(d->>'vehicle_number', ''), '[^A-Za-z0-9]', '', 'g')) not between 5 and 13
    union all select 10, case when d->>'vendor_type' = 'grocery' then 'Shop licence' else 'Food licence' end where p_kind = 'vendor' and d->>'license_path' is null
    union all select 11, 'Aadhaar card' where d->>'aadhaar_path' is null
    union all select 12, 'Driving licence' where p_kind = 'partner' and coalesce(d->>'vehicle_type', '') <> 'cycle' and d->>'licence_path' is null
  ) x $$;

create or replace function public.registration_kind_ok(p_kind text) returns text
language plpgsql immutable set search_path to '' as $$
begin
  if p_kind in ('vendor', 'partner') then return p_kind; end if;
  raise exception 'Unknown application type.';
end $$;

-- The row a person already has: an approved one first, then the newest.
create or replace function public.registration_vendor_row(p_user uuid) returns public.vendors
language sql stable security definer set search_path to '' as $$
  select v from public.vendors v where v.user_id = p_user order by (v.approval_status::text = 'approved') desc, v.is_active desc, v.created_at desc limit 1 $$;
create or replace function public.registration_partner_row(p_user uuid) returns public.delivery_partners
language sql stable security definer set search_path to '' as $$
  select d from public.delivery_partners d where d.user_id = p_user order by (d.approval_status::text = 'approved') desc, d.is_active desc, d.created_at desc limit 1 $$;

-- ---------------------------------------------------------------- the applicant
-- Where is my application? {status: none | draft | pending | rejected | approved, reason, step, data, missing, phone, other_login}
-- p_start = true begins an application, so that the admin sees it from the first minute.
create or replace function public.registration_get(p_kind text, p_start boolean default false) returns jsonb
language plpgsql security definer set search_path to '' as $$
declare uid uuid := auth.uid(); k text := public.registration_kind_ok(p_kind); v_phone text; me public.profiles;
  v public.vendors; d public.delivery_partners; dr public.registration_drafts; r jsonb; st text; why text; stp int := 1; other text;
begin
  if uid is null then raise exception 'Log in first, please.'; end if;
  select public.staff_phone(u.phone) into v_phone from auth.users u where u.id = uid;
  if k = 'vendor' then
    v := public.registration_vendor_row(uid);
    if v.id is not null then
      st := v.approval_status::text; why := v.rejection_reason;
      r := public.registration_clean(uid, k, jsonb_build_object('owner_name', v.owner_name, 'shop_name', v.name, 'whatsapp', v.phone, 'email', v.email,
        'vendor_type', case when v.vendor_type::text = 'hotel' then 'hotel' else 'grocery' end, 'store_category_id', coalesce(v.requested_store_category_id, v.store_category_id), 'city_id', v.city_id,
        'address', v.address, 'latitude', v.latitude, 'longitude', v.longitude, 'opening_time', to_char(v.opening_time, 'HH24:MI'), 'closing_time', to_char(v.closing_time, 'HH24:MI'),
        'license_path', v.food_license_url, 'aadhaar_path', v.aadhar_document_url));
    end if;
  else
    d := public.registration_partner_row(uid);
    if d.id is not null then
      st := d.approval_status::text; why := d.rejection_reason;
      r := public.registration_clean(uid, k, jsonb_build_object('name', d.name, 'city_id', d.city_id, 'vehicle_type', d.vehicle_type, 'vehicle_number', nullif(d.vehicle_number, 'CYCLE'),
        'aadhaar_path', d.aadhar_document_url, 'licence_path', d.driving_licence_url));
    end if;
  end if;
  if st is null then
    select * into dr from public.registration_drafts where user_id = uid and kind = k;
    if dr.user_id is null then
      select * into me from public.profiles where id = uid;
      r := public.registration_clean(uid, k, jsonb_build_object(case k when 'vendor' then 'owner_name' else 'name' end, me.full_name, 'city_id', me.city_id));
      if coalesce(p_start, false) then
        insert into public.registration_drafts (user_id, kind, data, city_id) values (uid, k, r, me.city_id) on conflict do nothing;
        st := 'draft';
      else
        st := 'none';
        -- this number is only the contact number of a shop / partner that logs in with another number: say which one (last 4 digits)
        select right(u.phone, 4) into other from auth.users u where v_phone is not null and u.id <> uid and public.staff_phone(u.phone) <> v_phone and case k
          when 'vendor' then exists (select 1 from public.vendors z where z.user_id = u.id and public.staff_phone(z.phone) = v_phone)
          else exists (select 1 from public.delivery_partners z where z.user_id = u.id and public.staff_phone(z.phone) = v_phone) end limit 1;
      end if;
    else st := 'draft'; r := dr.data; stp := dr.step; end if;
  end if;
  return jsonb_build_object('status', st, 'reason', why, 'step', stp, 'data', coalesce(r, '{}'::jsonb), 'missing', to_jsonb(public.registration_missing(k, coalesce(r, '{}'::jsonb))), 'phone', v_phone, 'other_login', other);
end $$;

-- Saves the whole form. Does nothing once the application is sent.
create or replace function public.registration_save(p_kind text, p_step integer, p_data jsonb) returns jsonb
language plpgsql security definer set search_path to '' as $$
declare uid uuid := auth.uid(); k text := public.registration_kind_ok(p_kind); r jsonb; stp int := least(greatest(coalesce(p_step, 1), 1), 3);
begin
  if uid is null then raise exception 'Log in first, please.'; end if;
  if (k = 'vendor' and exists (select 1 from public.vendors where user_id = uid)) or (k = 'partner' and exists (select 1 from public.delivery_partners where user_id = uid)) then
    delete from public.registration_drafts where user_id = uid and kind = k;
    return jsonb_build_object('saved', false);
  end if;
  r := public.registration_clean(uid, k, p_data);
  insert into public.registration_drafts as x (user_id, kind, step, data, city_id)
  values (uid, k, stp, r, coalesce(public.registration_uuid(r->>'city_id'), (select city_id from public.profiles where id = uid)))
  on conflict (user_id, kind) do update set step = excluded.step, data = excluded.data, city_id = excluded.city_id, hidden_at = null, updated_at = now();
  -- half a year without a word: the application is given up
  if random() < 0.02 then delete from public.registration_drafts where updated_at < now() - interval '180 days'; end if;
  return jsonb_build_object('saved', true, 'missing', to_jsonb(public.registration_missing(k, r)));
end $$;

-- Sends the application: a new row, or the corrected row of a pending / rejected application. Gives the row back.
create or replace function public.registration_submit(p_kind text, p_data jsonb) returns jsonb
language plpgsql security definer set search_path to '' as $$
declare uid uuid := auth.uid(); k text := public.registration_kind_ok(p_kind); r jsonb; miss text[]; v_phone text; v_contact text; v_city uuid; v_cat uuid; again boolean := false;
  v public.vendors; d public.delivery_partners; cycle boolean;
begin
  if uid is null then raise exception 'Log in first, please.'; end if;
  perform pg_advisory_xact_lock(hashtext('registration:' || k || uid::text));
  select public.staff_phone(u.phone) into v_phone from auth.users u where u.id = uid and u.phone_confirmed_at is not null;
  if v_phone is null then raise exception 'Verify your mobile number with the OTP first.'; end if;
  if k = 'vendor' then v := public.registration_vendor_row(uid); else d := public.registration_partner_row(uid); end if;
  -- already approved, for example when the answer to the first try got lost
  if v.approval_status::text = 'approved' then return to_jsonb(v); end if;
  if d.approval_status::text = 'approved' then return to_jsonb(d); end if;

  r := public.registration_clean(uid, k, p_data);
  miss := public.registration_missing(k, r);
  if cardinality(miss) > 0 then raise exception 'Still missing: %.', array_to_string(miss, ', '); end if;
  v_city := (r->>'city_id')::uuid;
  if not exists (select 1 from public.cities c where c.id = v_city and c.is_active) then raise exception 'Sndmart is not open in this city yet. Choose another city.'; end if;

  if k = 'vendor' then
    v_contact := coalesce(public.staff_phone(r->>'whatsapp'), case when r->>'whatsapp' is null then v_phone end);
    if v_contact is null then raise exception 'Enter a 10-digit WhatsApp number.'; end if;
    if r->>'vendor_type' = 'grocery' then
      v_cat := (r->>'store_category_id')::uuid;
      if not exists (select 1 from public.store_categories c where c.id = v_cat and c.is_active) then raise exception 'Choose a shop category from the list.'; end if;
    end if;
    if v.id is null then
      insert into public.vendors (user_id, name, owner_name, phone, email, vendor_type, city_id, address, latitude, longitude, opening_time, closing_time, food_license_url, aadhar_document_url, requested_store_category_id, approval_status)
      values (uid, r->>'shop_name', r->>'owner_name', v_contact, r->>'email', coalesce(r->>'vendor_type', 'hotel')::public.vendor_type, v_city, r->>'address', (r->>'latitude')::numeric, (r->>'longitude')::numeric,
        coalesce(r->>'opening_time', '09:00')::time, coalesce(r->>'closing_time', '22:00')::time, r->>'license_path', r->>'aadhaar_path', v_cat, 'pending') returning * into v;
    else
      again := v.approval_status::text = 'rejected';
      update public.vendors set name = r->>'shop_name', owner_name = r->>'owner_name', phone = v_contact, email = coalesce(r->>'email', email), vendor_type = coalesce(r->>'vendor_type', 'hotel')::public.vendor_type, city_id = v_city,
        address = r->>'address', latitude = (r->>'latitude')::numeric, longitude = (r->>'longitude')::numeric, opening_time = coalesce(r->>'opening_time', '09:00')::time, closing_time = coalesce(r->>'closing_time', '22:00')::time,
        food_license_url = r->>'license_path', aadhar_document_url = r->>'aadhaar_path', requested_store_category_id = v_cat, approval_status = 'pending', rejection_reason = null, is_active = true
      where id = v.id returning * into v;
    end if;
    if again then perform public.notify_city_admins(v_city, 'Vendor Applied Again', v.name || ' corrected the application.', jsonb_build_object('vendor_id', v.id, 'type', 'vendor_application')); end if;
    return to_jsonb(v);
  end if;

  cycle := r->>'vehicle_type' = 'cycle';
  if d.id is null then
    insert into public.delivery_partners (user_id, name, phone, city_id, vehicle_type, vehicle_number, aadhar_document_url, driving_licence_url)
    values (uid, r->>'name', v_phone, v_city, r->>'vehicle_type', case when cycle then 'CYCLE' else upper(regexp_replace(r->>'vehicle_number', '[^A-Za-z0-9]', '', 'g')) end, r->>'aadhaar_path',
      coalesce(r->>'licence_path', 'cycle_exempt')) returning * into d;
  else
    again := d.approval_status::text = 'rejected';
    update public.delivery_partners set name = r->>'name', phone = v_phone, city_id = v_city, vehicle_type = r->>'vehicle_type',
      vehicle_number = case when cycle then 'CYCLE' else upper(regexp_replace(r->>'vehicle_number', '[^A-Za-z0-9]', '', 'g')) end, aadhar_document_url = r->>'aadhaar_path',
      driving_licence_url = coalesce(r->>'licence_path', 'cycle_exempt'), approval_status = 'pending', rejection_reason = null, is_active = true
    where id = d.id returning * into d;
  end if;
  if again then perform public.notify_city_admins(v_city, 'Delivery Partner Applied Again', d.name || ' corrected the application.', jsonb_build_object('delivery_partner_id', d.id, 'type', 'partner_application')); end if;
  return to_jsonb(d);
end $$;

-- ---------------------------------------------------------------- rows people make themselves
-- A shop somebody adds for themselves is an application: pending, normal commission, nothing special switched on.
create or replace function public.guard_vendor_self_insert() returns trigger
language plpgsql security definer set search_path to '' as $$
begin
  if auth.uid() is null or auth.uid() is distinct from new.user_id or public.is_super_admin() or public.is_city_admin_for(new.city_id) then return new; end if;
  if exists (select 1 from public.vendors v where v.user_id = new.user_id) then raise exception 'You already have a shop or an application on this number.'; end if;
  if not exists (select 1 from auth.users u where u.id = new.user_id and (u.phone_confirmed_at is not null or u.email_confirmed_at is not null)) then
    raise exception 'Verify your mobile number with the OTP first.';
  end if;
  new.approval_status := 'pending'; new.rejection_reason := null; new.is_active := true; new.is_featured := false; new.commission_percent := 15;
  new.store_category_id := null; new.store_cod_limit := null; new.price_tier := 'low_budget'; new.price_tier_override := null;
  new.store_verified := false; new.store_verified_at := null; new.store_verified_by := null;
  return new;
end $$;
drop trigger if exists trg_guard_vendor_self_insert on public.vendors;
create trigger trg_guard_vendor_self_insert before insert on public.vendors for each row execute function public.guard_vendor_self_insert();

create or replace function public.force_pending_on_self_insert() returns trigger
language plpgsql security definer set search_path to 'public' as $function$
DECLARE v_email_confirmed timestamptz; v_phone_confirmed timestamptz; v_email text; v_phone text;
BEGIN
  IF auth.uid() = NEW.user_id THEN
    SELECT email_confirmed_at, phone_confirmed_at, email, phone
    INTO v_email_confirmed, v_phone_confirmed, v_email, v_phone
    FROM auth.users WHERE id = NEW.user_id;

    IF v_email_confirmed IS NULL AND v_phone_confirmed IS NULL THEN
      RAISE EXCEPTION 'Please verify your email or mobile number (OTP) before submitting your delivery partner application';
    END IF;
    IF EXISTS (SELECT 1 FROM public.delivery_partners d WHERE d.user_id = NEW.user_id AND d.approval_status = 'approved') THEN
      RAISE EXCEPTION 'You are already a Sndmart delivery partner. Close the app and open it again.';
    END IF;

    NEW.approval_status := 'pending';
    NEW.rejection_reason := null;
    NEW.is_active := true; NEW.is_online := false; NEW.total_deliveries := 0; NEW.avg_rating := 0; NEW.total_ratings := 0;
    NEW.email := coalesce(NEW.email, v_email);
    NEW.phone := coalesce(NEW.phone, v_phone);
  END IF;
  RETURN NEW;
END;
$function$;

-- The application is in: the draft goes, and the person gets the new role next to the ones they have. Somebody who is only a customer until now
-- becomes vendor / delivery partner; an admin, a shop owner or a delivery partner keeps the main role and gets the second one as a membership.
create or replace function public.registration_after_insert() returns trigger
language plpgsql security definer set search_path to '' as $$
declare k text := tg_argv[0]; ro public.app_role := (case k when 'vendor' then 'vendor' else 'delivery_partner' end)::public.app_role; nm text;
begin
  if new.user_id is null then return new; end if;
  delete from public.registration_drafts where user_id = new.user_id and kind = k;
  if auth.uid() = new.user_id then
    nm := case k when 'vendor' then to_jsonb(new)->>'owner_name' else to_jsonb(new)->>'name' end;
    update public.profiles set role = ro, city_id = new.city_id, updated_at = now() where id = new.user_id and role = 'customer';
    update public.profiles set full_name = nm, updated_at = now() where id = new.user_id and coalesce(btrim(full_name), '') = '' and nm is not null;
    perform public.attach_role_membership(new.user_id, ro, new.city_id);
  end if;
  return new;
end $$;
drop trigger if exists trg_registration_after_insert on public.vendors;
create trigger trg_registration_after_insert after insert on public.vendors for each row execute function public.registration_after_insert('vendor');
drop trigger if exists trg_registration_after_insert on public.delivery_partners;
create trigger trg_registration_after_insert after insert on public.delivery_partners for each row execute function public.registration_after_insert('partner');

-- An application that is not approved yet may be corrected by the applicant: the city can change, and "rejected" can only go back to "pending".
create or replace function public.guard_delivery_partner_self_update() returns trigger
language plpgsql security definer set search_path to 'public' as $function$
declare fix boolean;
begin
  if auth.uid() = old.user_id and pg_trigger_depth() = 1 then
    fix := old.approval_status::text = 'pending' or (old.approval_status::text = 'rejected' and new.approval_status::text = 'pending');
    if not fix then
      new.approval_status := old.approval_status;
      new.rejection_reason := old.rejection_reason;
      new.city_id := old.city_id;
      new.is_active := old.is_active;
    else
      new.approval_status := 'pending';
      new.rejection_reason := null;
      new.is_active := case when old.approval_status::text = 'rejected' then true else old.is_active end;
    end if;
    new.total_deliveries := old.total_deliveries;
    new.avg_rating := old.avg_rating;
    new.total_ratings := old.total_ratings;
    new.user_id := old.user_id;
  end if;
  return new;
end; $function$;

-- ---------------------------------------------------------------- one number, three apps
-- Called right after a login. The app stays signed in on one phone only, as before, but the other Sndmart apps are left alone.
create or replace function public.app_session_start(p_app text) returns jsonb
language plpgsql security definer set search_path to '' as $$
declare uid uuid := auth.uid(); sid uuid := public.registration_uuid(auth.jwt()->>'session_id'); n int := 0;
begin
  if uid is null then raise exception 'Log in first, please.'; end if;
  if p_app is null or p_app not in ('customer', 'vendor', 'partner') then raise exception 'Unknown app.'; end if;
  if sid is null or not exists (select 1 from auth.sessions s where s.id = sid and s.user_id = uid) then return jsonb_build_object('closed', 0); end if;
  insert into public.app_sessions (session_id, user_id, app) values (sid, uid, p_app)
  on conflict (session_id) do update set app = excluded.app, started_at = now() where app_sessions.user_id = excluded.user_id;
  delete from auth.sessions s using public.app_sessions a where a.user_id = uid and a.app = p_app and a.session_id <> sid and s.id = a.session_id and s.user_id = uid;
  get diagnostics n = row_count;
  delete from public.app_sessions a where a.user_id = uid and a.session_id <> sid and not exists (select 1 from auth.sessions s where s.id = a.session_id);
  return jsonb_build_object('closed', n);
end $$;

-- ---------------------------------------------------------------- the admin
-- May the signed-in admin see this draft? A draft without a city belongs to the city admin only while Sndmart works in one city.
create or replace function public.registration_admin_sees(p_city uuid) returns boolean
language sql stable security definer set search_path to '' as $$
  select public.is_super_admin()
      or coalesce(p_city = any (public.rls_city_admin_city_ids()), false)
      or (p_city is null and (select count(*) from public.cities c where c.is_active) = 1
          and exists (select 1 from public.cities c where c.is_active and c.id = any (public.rls_city_admin_city_ids()))) $$;

create or replace function public.admin_incomplete_applications(p_city_id uuid default null, p_kind text default null, p_search text default null, p_removed boolean default false, p_limit integer default 50, p_offset integer default 0) returns jsonb
language plpgsql stable security definer set search_path to '' as $$
declare q text := nullif(btrim(coalesce(p_search, '')), ''); digits text := regexp_replace(coalesce(p_search, ''), '[^0-9]', '', 'g'); r jsonb;
begin
  if not (public.is_super_admin() or cardinality(public.rls_city_admin_city_ids()) > 0) then raise exception 'Only an admin can see this list.' using errcode = '42501'; end if;
  with x as (
    select d.*, coalesce(public.staff_phone(u.phone), u.phone) as phone, u.email, p.full_name, c.name as city_name,
      coalesce(d.data->>'owner_name', d.data->>'name', nullif(btrim(p.full_name), '')) as person, d.data->>'shop_name' as shop,
      case when d.data->>'vendor_type' = 'hotel' then 'Hotel / Restaurant' when d.data->>'vendor_type' = 'grocery' then coalesce((select sc.name from public.store_categories sc where sc.id = public.registration_uuid(d.data->>'store_category_id')), 'Shop') end as shop_type
    from public.registration_drafts d join auth.users u on u.id = d.user_id left join public.profiles p on p.id = d.user_id left join public.cities c on c.id = d.city_id
    where public.registration_admin_sees(d.city_id) and (d.hidden_at is not null) = coalesce(p_removed, false)
      and (p_city_id is null or d.city_id = p_city_id or (d.city_id is null and not public.is_super_admin()))
  ), f as (
    select * from x where q is null or person ilike '%' || q || '%' or shop ilike '%' || q || '%' or (length(digits) >= 3 and phone like '%' || digits || '%')
  ), page as (
    select * from f where p_kind is null or kind = p_kind order by updated_at desc, user_id limit least(greatest(coalesce(p_limit, 50), 1), 200) offset greatest(coalesce(p_offset, 0), 0)
  )
  select jsonb_build_object(
    'vendors', (select count(*) from f where kind = 'vendor'), 'partners', (select count(*) from f where kind = 'partner'),
    'rows', coalesce((select jsonb_agg(jsonb_build_object('user_id', user_id, 'kind', kind, 'name', person, 'shop_name', shop, 'shop_type', shop_type, 'phone', phone, 'email', email, 'whatsapp', data->>'whatsapp',
      'city_id', city_id, 'city', city_name, 'address', data->>'address', 'vehicle_type', data->>'vehicle_type', 'vehicle_number', data->>'vehicle_number',
      'step', step, 'missing', to_jsonb(public.registration_missing(kind, data)),
      'documents', (case when data->>'aadhaar_path' is not null then 1 else 0 end) + (case when coalesce(data->>'license_path', data->>'licence_path') is not null then 1 else 0 end),
      'contacted_at', contacted_at, 'contacted_by', (select a.full_name from public.profiles a where a.id = contacted_by), 'note', admin_note, 'removed', hidden_at is not null,
      'created_at', created_at, 'updated_at', updated_at) order by updated_at desc, user_id) from page), '[]'::jsonb)) into r;
  return r;
end $$;

-- p_action: contacted | not_contacted | note | remove | restore
create or replace function public.admin_incomplete_application_mark(p_user_id uuid, p_kind text, p_action text, p_note text default null) returns jsonb
language plpgsql security definer set search_path to '' as $$
declare d public.registration_drafts;
begin
  select * into d from public.registration_drafts where user_id = p_user_id and kind = p_kind for update;
  if not (public.is_super_admin() or cardinality(public.rls_city_admin_city_ids()) > 0) or (d.user_id is not null and not public.registration_admin_sees(d.city_id)) then
    raise exception 'You cannot change this application.' using errcode = '42501';
  end if;
  if d.user_id is null then raise exception 'This application is no longer open. Refresh the list.'; end if;
  if p_action not in ('contacted', 'not_contacted', 'note', 'remove', 'restore') then raise exception 'Unknown action.'; end if;
  update public.registration_drafts set
    contacted_at = case p_action when 'contacted' then now() when 'not_contacted' then null else contacted_at end,
    contacted_by = case p_action when 'contacted' then auth.uid() when 'not_contacted' then null else contacted_by end,
    admin_note = case when p_note is not null then nullif(left(btrim(p_note), 500), '') else admin_note end,
    hidden_at = case p_action when 'remove' then now() when 'restore' then null else hidden_at end
  where user_id = p_user_id and kind = p_kind;
  return jsonb_build_object('ok', true);
end $$;

-- ---------------------------------------------------------------- what is there today
-- Shop owners who registered in the app kept the role "customer", so the app could not read their notifications.
update public.profiles p set role = 'vendor', updated_at = now() where p.role = 'customer' and exists (select 1 from public.vendors v where v.user_id = p.id and v.approval_status = 'approved');
update public.profiles p set role = 'delivery_partner', updated_at = now() where p.role = 'customer' and exists (select 1 from public.delivery_partners d where d.user_id = p.id and d.approval_status = 'approved');

-- People who sent their documents in the past and stopped there.
insert into public.registration_drafts (user_id, kind, step, data, city_id, created_at, updated_at)
select u.id, x.kind, 1, public.registration_clean(u.id, x.kind, jsonb_build_object(case x.kind when 'vendor' then 'owner_name' else 'name' end, p.full_name, 'city_id', p.city_id, 'aadhaar_path', x.aadhaar,
    case x.kind when 'vendor' then 'license_path' else 'licence_path' end, x.lic)), p.city_id, x.first_at, x.last_at
from (select o.kind, o.uid, max(o.name) filter (where o.name like '%/aadhar-%') aadhaar, max(o.name) filter (where o.name not like '%/aadhar-%') lic, min(o.created_at) first_at, max(o.created_at) last_at
        from (select case bucket_id when 'vendor-kyc-documents' then 'vendor' else 'partner' end kind, split_part(name, '/', 1) uid, name, created_at from storage.objects
               where bucket_id in ('vendor-kyc-documents', 'delivery-partner-kyc-documents')) o group by 1, 2) x
join auth.users u on u.id::text = x.uid left join public.profiles p on p.id = u.id
where not exists (select 1 from public.vendors v where x.kind = 'vendor' and v.user_id = u.id) and not exists (select 1 from public.delivery_partners d where x.kind = 'partner' and d.user_id = u.id)
on conflict do nothing;

-- ---------------------------------------------------------------- who may call what
do $$ declare f text; begin
  foreach f in array array['registration_uuid(text)', 'registration_has_doc(uuid,text,text)', 'registration_clean(uuid,text,jsonb)', 'registration_missing(text,jsonb)', 'registration_kind_ok(text)',
    'registration_vendor_row(uuid)', 'registration_partner_row(uuid)', 'registration_admin_sees(uuid)', 'guard_vendor_self_insert()', 'registration_after_insert()',
    'registration_get(text,boolean)', 'registration_save(text,integer,jsonb)', 'registration_submit(text,jsonb)', 'app_session_start(text)',
    'admin_incomplete_applications(uuid,text,text,boolean,integer,integer)', 'admin_incomplete_application_mark(uuid,text,text,text)'] loop
    execute 'revoke all on function public.' || f || ' from public, anon, authenticated';
  end loop;
  foreach f in array array['registration_get(text,boolean)', 'registration_save(text,integer,jsonb)', 'registration_submit(text,jsonb)', 'app_session_start(text)',
    'admin_incomplete_applications(uuid,text,text,boolean,integer,integer)', 'admin_incomplete_application_mark(uuid,text,text,text)'] loop
    execute 'grant execute on function public.' || f || ' to authenticated, service_role';
  end loop;
end $$;
notify pgrst, 'reload schema';
commit;
