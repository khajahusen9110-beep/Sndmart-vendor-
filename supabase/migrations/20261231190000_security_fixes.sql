-- Security fixes before the launch.
--   1. Nobody can switch a rider on or off without a login. Rider reviews are not public any more.
--   2. A shop that the admin stopped cannot start itself again, and cannot give itself the verified badge, a cash limit or another category.
--   3. A rider finishes an order only with the customer's OTP: the rider cannot read the code, cannot change the delivery or the order directly,
--      and has 5 tries in 15 minutes. Every delivery gets a code, also one that the City Admin gives to a rider by hand.
--   4. Only the server can use mark_cancelled_order_refund_required, and only the server can build the list of a voice campaign.
-- The customer app, the website and the rider app need no update. No old order, price or money changes.
-- Rollback: rollbacks/20261231190000_security_fixes_rollback.sql
begin;

-- ---------------------------------------------------------------- 1. riders
CREATE OR REPLACE FUNCTION public.set_delivery_partner_availability(p_partner_id uuid, p_online boolean, p_available boolean DEFAULT true)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare d public.delivery_partners;
begin
  select * into d from public.delivery_partners where id = p_partner_id;
  if d.id is null then return false; end if;
  if not (coalesce(auth.role(), 'service_role') = 'service_role'
          or is_admin()
          or d.user_id = auth.uid()
          or (d.city_id is not null and is_city_admin_for(d.city_id))) then
    raise exception 'Not authorized';
  end if;
  update public.delivery_partners
     set is_online = p_online,
         is_available = case when p_online then p_available else false end,
         updated_at = now()
   where id = p_partner_id;
  return found;
end; $function$;
revoke execute on function public.set_delivery_partner_availability(uuid, boolean, boolean) from public, anon;

-- Customers, riders and admins keep their own read rules (reviews_customer_read_own, reviews_partner_read_own, reviews_admin_read).
drop policy if exists delivery_partner_reviews_public_read on public.delivery_partner_reviews;

-- ---------------------------------------------------------------- 2. stopped shops
CREATE OR REPLACE FUNCTION public.guard_vendor_privileged_columns()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public'
AS $function$
begin
  if public.is_privileged_writer() or (old.city_id is not null and public.is_city_admin_for(old.city_id)) then
    return new;
  end if;
  if new.commission_percent is distinct from old.commission_percent
     or new.is_featured is distinct from old.is_featured
     or new.user_id is distinct from old.user_id
     or new.city_id is distinct from old.city_id
     or new.vendor_type is distinct from old.vendor_type
     or (new.approval_status is distinct from old.approval_status and new.approval_status::text <> 'pending')
     -- a shop that the admin stopped cannot start itself again, and cannot give itself a badge or a limit
     or new.is_active is distinct from old.is_active
     or new.store_verified is distinct from old.store_verified
     or new.store_verified_at is distinct from old.store_verified_at
     or new.store_verified_by is distinct from old.store_verified_by
     or new.store_cod_limit is distinct from old.store_cod_limit
     or new.price_tier is distinct from old.price_tier
     or new.price_tier_override is distinct from old.price_tier_override
     or (new.store_category_id is distinct from old.store_category_id and old.approval_status::text = 'approved') then
    raise exception 'Only an admin can change commission, approval, shop on or off, verified badge, limits, category, featured status, city or owner' using errcode = '42501';
  end if;
  return new;
end;
$function$;

-- ---------------------------------------------------------------- 3. the delivery code
-- The code moves out of delivery_assignments, because the rider reads that table.
create table public.delivery_otp_codes (
  assignment_id uuid primary key references public.delivery_assignments(id) on delete cascade,
  code text not null,
  created_at timestamptz not null default now()
);
alter table public.delivery_otp_codes enable row level security;
revoke all on public.delivery_otp_codes from public, anon, authenticated;
grant all on public.delivery_otp_codes to service_role;
insert into public.delivery_otp_codes (assignment_id, code) select id, delivery_otp from public.delivery_assignments where delivery_otp is not null;
alter table public.delivery_assignments drop column delivery_otp;

-- Every new delivery gets a code by itself.
create function public.trg_delivery_otp_code() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  insert into public.delivery_otp_codes (assignment_id, code) values (new.id, lpad(floor(random() * 10000)::int::text, 4, '0')) on conflict (assignment_id) do nothing;
  return new;
end $$;
revoke execute on function public.trg_delivery_otp_code() from public, anon, authenticated;
create trigger trg_delivery_otp_code after insert on public.delivery_assignments for each row execute function public.trg_delivery_otp_code();

-- The customer app and the website ask delivery_assignments for "delivery_otp". The API answers with this function, so they work as before:
-- the customer of the order gets the code, a rider or a shop gets nothing.
create function public.delivery_otp(public.delivery_assignments) returns text language sql stable security definer set search_path = '' as $$
  select c.code from public.delivery_otp_codes c
    join public.delivery_assignments a on a.id = c.assignment_id
    join public.orders o on o.id = a.order_id
   where c.assignment_id = ($1).id and (o.customer_id = (select auth.uid()) or (select public.is_admin()) or (select auth.role()) = 'service_role')
$$;
revoke execute on function public.delivery_otp(public.delivery_assignments) from public, anon;
grant execute on function public.delivery_otp(public.delivery_assignments) to authenticated, service_role;

CREATE OR REPLACE FUNCTION public.assign_nearest_delivery_partner(p_order_id uuid)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_pickup_lat numeric;
  v_pickup_lng numeric;
  v_city_id uuid;
  v_vendor_id uuid;
  v_pickup_type text;
  v_partner_id uuid;
  v_batch_id uuid;
  v_tried uuid[];
BEGIN
  PERFORM set_config('sndmart.internal_checkout', 'true', true);

  SELECT o.vendor_id, o.city_id, o.tried_delivery_partner_ids INTO v_vendor_id, v_city_id, v_tried
  FROM public.orders o WHERE o.id = p_order_id;

  v_pickup_type := CASE WHEN v_vendor_id IS NOT NULL THEN 'vendor' ELSE 'warehouse' END;

  IF v_vendor_id IS NOT NULL THEN
    SELECT v.latitude, v.longitude INTO v_pickup_lat, v_pickup_lng FROM public.vendors v WHERE v.id = v_vendor_id;
  ELSE
    SELECT dz.center_latitude, dz.center_longitude INTO v_pickup_lat, v_pickup_lng
    FROM public.delivery_zones dz
    WHERE dz.city_id = v_city_id AND dz.is_active = true
    ORDER BY dz.created_at ASC LIMIT 1;
  END IF;

  IF v_pickup_lat IS NULL OR v_pickup_lng IS NULL THEN
    UPDATE public.orders SET delivery_partner_id = NULL WHERE id = p_order_id;
    RETURN NULL;
  END IF;

  SELECT b.id, b.delivery_partner_id INTO v_batch_id, v_partner_id
  FROM public.delivery_batches b
  JOIN public.delivery_partners dp ON dp.id = b.delivery_partner_id
  WHERE b.city_id = v_city_id
    AND b.pickup_type = v_pickup_type
    AND (b.pickup_reference_id = v_vendor_id OR (b.pickup_reference_id IS NULL AND v_vendor_id IS NULL))
    AND b.status = 'active'
    AND b.created_at > now() - interval '20 minutes'
    AND dp.approval_status = 'approved' AND dp.is_active = true AND dp.is_online = true
    AND dp.last_location_at > now() - interval '15 minutes'
    AND NOT (dp.id = ANY(coalesce(v_tried, '{}')))
    AND (SELECT count(*) FROM public.delivery_assignments da WHERE da.batch_id = b.id AND da.status NOT IN ('cancelled','rejected')) < b.max_orders
  ORDER BY b.created_at ASC
  LIMIT 1
  FOR UPDATE OF b;

  IF v_partner_id IS NULL THEN
    SELECT dp.id INTO v_partner_id
    FROM public.delivery_partners dp
    WHERE dp.city_id = v_city_id
      AND dp.approval_status = 'approved'
      AND dp.is_active = true
      AND dp.is_online = true
      AND dp.is_available = true
      AND dp.last_location_at > now() - interval '15 minutes'
      AND dp.latitude IS NOT NULL
      AND dp.longitude IS NOT NULL
      AND NOT (dp.id = ANY(coalesce(v_tried, '{}')))
      AND NOT EXISTS (
        SELECT 1 FROM public.delivery_assignments da
        WHERE da.delivery_partner_id = dp.id
          AND da.status IN ('assigned','accepted','picked_up','out_for_delivery')
      )
    ORDER BY public.partner_in_shift_now(dp.id) DESC,
             (point(dp.longitude, dp.latitude) <-> point(v_pickup_lng, v_pickup_lat)) ASC
    LIMIT 1;

    IF v_partner_id IS NULL THEN
      UPDATE public.orders SET delivery_partner_id = NULL WHERE id = p_order_id;
      RETURN NULL;
    END IF;

    INSERT INTO public.delivery_batches (delivery_partner_id, city_id, pickup_type, pickup_reference_id)
    VALUES (v_partner_id, v_city_id, v_pickup_type, v_vendor_id)
    RETURNING id INTO v_batch_id;
  END IF;

  INSERT INTO public.delivery_assignments (order_id, delivery_partner_id, batch_id, status, expires_at)
  VALUES (p_order_id, v_partner_id, v_batch_id, 'assigned', now() + interval '120 seconds');

  UPDATE public.orders SET delivery_partner_id = v_partner_id WHERE id = p_order_id;

  IF (SELECT count(*) FROM public.delivery_assignments WHERE batch_id = v_batch_id AND status NOT IN ('cancelled','rejected')) >= (SELECT max_orders FROM public.delivery_batches WHERE id = v_batch_id) THEN
    UPDATE public.delivery_partners SET is_available = false, updated_at = now() WHERE id = v_partner_id;
    UPDATE public.delivery_batches SET status = 'completed', updated_at = now() WHERE id = v_batch_id;
  END IF;

  RETURN v_partner_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.group_try_dispatch(p_group_id uuid)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare g public.order_groups; s public.city_delivery_fee_settings; pending int; active_ids uuid[]; first_id uuid; partner uuid; lead public.delivery_assignments; o uuid; n int; sib uuid;
begin
  perform set_config('sndmart.internal_checkout', 'true', true);
  select * into g from public.order_groups where id = p_group_id for update;
  if g.id is null or g.dispatched or g.status <> 'open' then return coalesce(g.dispatched, false); end if;
  select count(*) into pending from public.orders where group_id = g.id and status::text = 'pending';
  if pending > 0 then return false; end if;
  select coalesce(array_agg(id order by created_at), '{}') into active_ids from public.orders where group_id = g.id and status::text in ('confirmed', 'preparing', 'ready');
  n := cardinality(active_ids);
  if n = 0 then update public.order_groups set status = 'cancelled' where id = g.id; return false; end if;
  select coalesce(array_agg(id order by created_at), '{}') into active_ids from public.orders
   where group_id = g.id and status::text in ('confirmed', 'preparing', 'ready') and delivery_by is distinct from 'vendor';
  n := cardinality(active_ids);
  if n = 0 then update public.order_groups set dispatched = true, dispatched_at = now() where id = g.id; return true; end if;
  select * into s from public.city_delivery_fee_settings where city_id = g.city_id;
  update public.order_groups set eta_minutes = coalesce(s.base_eta_minutes, 20) + coalesce(s.per_store_eta_minutes, 10) * n where id = g.id;
  first_id := active_ids[1];
  partner := public.assign_nearest_delivery_partner(first_id);
  if partner is null then return false; end if;
  select * into lead from public.delivery_assignments where order_id = first_id and delivery_partner_id = partner and status = 'assigned' order by created_at desc limit 1;
  perform set_config('sndmart.group_silent', 'true', true);
  foreach o in array active_ids[2:n] loop
    insert into public.delivery_assignments (order_id, delivery_partner_id, batch_id, status, expires_at)
    values (o, partner, lead.batch_id, 'assigned', lead.expires_at) returning id into sib;
    -- one code for the whole trip
    update public.delivery_otp_codes c set code = l.code from public.delivery_otp_codes l where c.assignment_id = sib and l.assignment_id = lead.id;
    update public.orders set delivery_partner_id = partner where id = o;
  end loop;
  perform set_config('sndmart.group_silent', '', true);
  update public.order_groups set dispatched = true, dispatched_at = now() where id = g.id;
  return true;
end $function$;

CREATE OR REPLACE FUNCTION public.get_delivery_assignment_details(p_assignment_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_assignment public.delivery_assignments;
  v_order public.orders;
  v_result jsonb;
BEGIN
  SELECT * INTO v_assignment FROM public.delivery_assignments WHERE id = p_assignment_id;
  IF v_assignment.id IS NULL THEN RAISE EXCEPTION 'Assignment not found'; END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.delivery_partners d
    WHERE d.id = v_assignment.delivery_partner_id AND d.user_id = auth.uid()
  ) THEN
    RAISE EXCEPTION 'Not authorized to view this assignment';
  END IF;

  SELECT * INTO v_order FROM public.orders WHERE id = v_assignment.order_id;

  SELECT jsonb_build_object(
    'assignment_id', v_assignment.id,
    'assignment_status', v_assignment.status,
    'expires_at', v_assignment.expires_at,
    'delivery_otp', NULL, -- only the customer sees the code

    'order_number', v_order.order_number,
    'total_amount', v_order.total_amount,
    'delivery_fee', v_order.delivery_fee,
    'payment_method', v_order.payment_method,
    'payment_status', v_order.payment_status,
    'notes', v_order.notes,

    'customer', jsonb_build_object(
      'name', coalesce(ca.recipient_name, p.full_name),
      'phone', null
    ),

    'drop_address', jsonb_build_object(
      'address_line', ca.address_line,
      'landmark', ca.landmark,
      'city', ca.city,
      'pincode', ca.pincode,
      'latitude', ca.lat,
      'longitude', ca.lng,
      'maps_link', CASE WHEN ca.lat IS NOT NULL THEN 'https://www.google.com/maps/search/?api=1&query='||ca.lat||','||ca.lng ELSE NULL END
    ),

    'pickup', CASE WHEN v_order.vendor_id IS NOT NULL THEN
      jsonb_build_object(
        'type', 'vendor',
        'name', v.name,
        'phone', v.phone,
        'address', v.address,
        'latitude', v.latitude,
        'longitude', v.longitude,
        'maps_link', CASE WHEN v.latitude IS NOT NULL THEN 'https://www.google.com/maps/search/?api=1&query='||v.latitude||','||v.longitude ELSE NULL END
      )
    ELSE
      jsonb_build_object(
        'type', 'warehouse',
        'name', dz.name,
        'latitude', dz.center_latitude,
        'longitude', dz.center_longitude,
        'maps_link', CASE WHEN dz.center_latitude IS NOT NULL THEN 'https://www.google.com/maps/search/?api=1&query='||dz.center_latitude||','||dz.center_longitude ELSE NULL END
      )
    END,

    'items', (
      SELECT jsonb_agg(jsonb_build_object(
        'product_name', oi.product_name,
        'variant', oi.variant_label,
        'quantity', oi.quantity,
        'unit_price', oi.unit_price,
        'total_price', oi.total_price,
        'image_url', pr.image_url
      ))
      FROM public.order_items oi
      LEFT JOIN public.products pr ON pr.id = oi.product_id
      WHERE oi.order_id = v_order.id
    )
  ) INTO v_result
  FROM public.orders o
  LEFT JOIN public.customer_addresses ca ON ca.id = v_order.address_id
  LEFT JOIN public.profiles p ON p.id = v_order.customer_id
  LEFT JOIN public.vendors v ON v.id = v_order.vendor_id
  LEFT JOIN public.delivery_zones dz ON dz.city_id = v_order.city_id AND dz.is_active = true
  WHERE o.id = v_order.id
  ORDER BY dz.created_at ASC
  LIMIT 1;

  RETURN v_result;
END;
$function$;

CREATE OR REPLACE FUNCTION public.delivery_partner_send_delivery_otp(p_assignment_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare dp public.delivery_partners; v_code text; a public.delivery_assignments; o public.orders; prof record; ph text; t record;
        recent int; last_at timestamptz; win boolean; ch text; new_id uuid;
begin
  select * into dp from public.delivery_partners where user_id = auth.uid() and is_active = true limit 1;
  if dp.id is null then raise exception 'Delivery partner not found or inactive'; end if;
  select * into a from public.delivery_assignments where id = p_assignment_id and delivery_partner_id = dp.id;
  if a.id is null then raise exception 'This is not your delivery'; end if;
  if a.status::text not in ('picked_up','out_for_delivery','arrived_drop') then return jsonb_build_object('ok', false, 'reason', 'not_ready'); end if;
  select c.code into v_code from public.delivery_otp_codes c where c.assignment_id = a.id;
  if v_code is null then return jsonb_build_object('ok', false, 'reason', 'no_otp'); end if;
  select * into o from public.orders where id = a.order_id;
  select phone into prof from public.profiles where id = o.customer_id;
  ph := public.wa_digits(prof.phone);
  if ph !~ '^91[6-9][0-9]{9}$' then return jsonb_build_object('ok', false, 'reason', 'no_whatsapp_number'); end if;
  select count(*), max(created_at) into recent, last_at from public.wa_outbox
   where phone = ph and template_key = 'delivery_otp' and created_at > now() - interval '1 hour';
  if last_at is not null and last_at > now() - interval '60 seconds' then
    return jsonb_build_object('ok', false, 'reason', 'wait', 'seconds', ceil(60 - extract(epoch from now() - last_at))::int);
  end if;
  if recent >= 3 then return jsonb_build_object('ok', false, 'reason', 'limit'); end if;
  select * into t from public.wa_notify_templates where key = 'delivery_otp' and enabled;
  if found then
    insert into public.wa_outbox (kind, phone, template_key, params) values ('template', ph, 'delivery_otp', jsonb_build_array(o.order_number, v_code)) returning id into new_id;
    ch := 'template';
  else
    -- no approved template yet: free text works only while the customer has written to us in the last 24 hours
    select exists (select 1 from public.whatsapp_events e where e.direction = 'inbound' and e.from_number = ph and e.received_at > now() - interval '24 hours') into win;
    if not win then return jsonb_build_object('ok', false, 'reason', 'template_pending'); end if;
    insert into public.wa_outbox (kind, phone, template_key, body) values ('text', ph, 'delivery_otp',
      'Sndmart delivery code for order ' || o.order_number || ': ' || v_code || '. Share it only with the delivery partner when you receive your order.') returning id into new_id;
    ch := 'text';
  end if;
  begin
    perform net.http_post(url := 'https://zennmoughfhennwgecgo.supabase.co/functions/v1/whatsapp-notify', headers := public.internal_push_headers(), body := '{}'::jsonb);
  exception when others then null; end;
  return jsonb_build_object('ok', true, 'channel', ch);
end $function$;

create or replace function public.generate_delivery_otp(p_assignment_id uuid) returns text language plpgsql security definer set search_path = '' as $$
declare v_otp text := lpad(floor(random() * 10000)::int::text, 4, '0');
begin
  insert into public.delivery_otp_codes (assignment_id, code) values (p_assignment_id, v_otp) on conflict (assignment_id) do update set code = excluded.code;
  return v_otp;
end $$;

-- No app uses this one: only the server keeps it.
CREATE OR REPLACE FUNCTION public.verify_delivery_otp(p_assignment_id uuid, p_otp text, p_attempted_by uuid DEFAULT NULL::uuid)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_expected text;
  v_ok boolean;
  v_fails int;
begin
  -- Row lock: one try at a time for one delivery
  perform 1 from public.delivery_assignments where id = p_assignment_id for update;
  select code into v_expected from public.delivery_otp_codes where assignment_id = p_assignment_id;

  -- After 5 wrong tries in 15 minutes it is locked
  select count(*) into v_fails
  from public.delivery_otp_attempts
  where assignment_id = p_assignment_id
    and success = false
    and attempted_at > now() - interval '15 minutes';
  if v_fails >= 5 then
    raise exception 'Too many wrong OTPs. Please try again after 15 minutes.' using errcode = 'P0001';
  end if;

  v_ok = (v_expected is not null and p_otp = v_expected);
  insert into public.delivery_otp_attempts(assignment_id, attempted_by, success) values (p_assignment_id, p_attempted_by, v_ok);
  if v_ok then
    update public.delivery_assignments set status = 'delivered', delivered_at = now(), updated_at = now() where id = p_assignment_id;
    perform public.log_order_event((select order_id from public.delivery_assignments where id = p_assignment_id),
      'delivery_completed', 'delivery_partner', p_attempted_by, jsonb_build_object('otp_verified', true));
  end if;
  return v_ok;
end;
$function$;
revoke execute on function public.verify_delivery_otp(uuid, text, uuid) from public, anon, authenticated;

-- The old work of the two "finish" calls stays the same, in functions that only the server can call.
CREATE OR REPLACE FUNCTION public.delivery_partner_complete_delivery_impl(p_assignment_id uuid, p_otp text, p_delivered_photo_url text)
 RETURNS delivery_assignments
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare a public.delivery_assignments; o public.orders; v_photo text := nullif(trim(coalesce(p_delivered_photo_url, '')), '');
begin
  select * into a from public.delivery_assignments where id = p_assignment_id for update;
  if a.id is null or not exists(select 1 from public.delivery_partners d where d.id = a.delivery_partner_id and d.user_id = auth.uid() and d.is_active = true) then
    raise exception 'Assignment not found';
  end if;
  if v_photo is null and public.partner_requires_proof_photos(a.delivery_partner_id) then raise exception 'Delivery proof photo is required'; end if;
  if v_photo is not null and split_part(v_photo, '/', 1) <> a.id::text and coalesce(current_setting('sndmart.group_photo', true), '') <> 'on' then
    raise exception 'Invalid delivery proof photo';
  end if;
  if a.status not in ('picked_up', 'out_for_delivery') then raise exception 'Order must be picked up first'; end if;
  if not exists (select 1 from public.delivery_otp_codes c where c.assignment_id = a.id and c.code = trim(p_otp)) then raise exception 'Invalid delivery OTP'; end if;
  update public.delivery_assignments
     set status = 'delivered', delivered_at = now(), delivered_photo_url = v_photo, updated_at = now()
   where id = a.id
  returning * into a;
  perform public.transition_order_status(a.order_id, 'delivered', auth.uid(), 'Delivery completed with OTP');
  perform public.settle_delivered_order_earnings(a.order_id);
  select * into o from public.orders where id = a.order_id;
  if o.payment_method = 'cash'
     and not exists (select 1 from public.payment_transactions t where t.order_id = o.id and t.status in ('paid','captured'))
     and not exists (select 1 from public.delivery_partner_cash_ledger where order_id = o.id and entry_type = 'collected') then
    insert into public.delivery_partner_cash_ledger(delivery_partner_id, order_id, entry_type, amount, status)
    values (a.delivery_partner_id, o.id, 'collected', o.total_amount, 'confirmed');
  end if;
  return a;
end $function$;
revoke execute on function public.delivery_partner_complete_delivery_impl(uuid, text, text) from public, anon, authenticated;

CREATE OR REPLACE FUNCTION public.delivery_partner_deliver_group_impl(p_assignment_id uuid, p_otp text, p_delivered_photo_url text)
 RETURNS SETOF delivery_assignments
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare a public.delivery_assignments; s public.delivery_assignments; gid uuid;
begin
  select * into a from public.delivery_assignments where id = p_assignment_id;
  if a.id is null or not exists(select 1 from public.delivery_partners d where d.id = a.delivery_partner_id and d.user_id = auth.uid() and d.is_active = true) then
    raise exception 'Assignment not found';
  end if;
  select group_id into gid from public.orders where id = a.order_id;
  if gid is not null then
    if exists (
      select 1 from public.delivery_assignments x join public.orders ox on ox.id = x.order_id
       where ox.group_id = gid and x.delivery_partner_id = a.delivery_partner_id and x.id <> a.id
         and x.status not in ('picked_up','out_for_delivery','delivered','cancelled','rejected')
    ) then raise exception 'Pick up all shops first'; end if;
  end if;
  return next public.delivery_partner_complete_delivery_impl(a.id, p_otp, p_delivered_photo_url);
  if gid is not null then
    perform set_config('sndmart.group_photo', 'on', true);
    for s in
      select x.* from public.delivery_assignments x join public.orders ox on ox.id = x.order_id
       where ox.group_id = gid and x.delivery_partner_id = a.delivery_partner_id and x.id <> a.id
         and x.status in ('picked_up','out_for_delivery')
    loop
      return next public.delivery_partner_complete_delivery_impl(s.id, p_otp, p_delivered_photo_url);
    end loop;
    perform set_config('sndmart.group_photo', 'off', true);
  end if;
  return;
end $function$;
revoke execute on function public.delivery_partner_deliver_group_impl(uuid, text, text) from public, anon, authenticated;

drop function public.delivery_partner_deliver(uuid, text, text); -- not used by any app and not open to riders
drop function public.delivery_partner_deliver_group(uuid, text, text);
drop function public.delivery_partner_complete_delivery(uuid, text, text);

-- Counts wrong codes. A wrong code answers with status 400 and does not raise: an error would undo the count too.
create function public.delivery_partner_finish(p_assignment_id uuid, p_otp text, p_photo text, p_group boolean) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare a public.delivery_assignments; trip uuid[]; res jsonb; msg text;
begin
  select x.* into a from public.delivery_assignments x join public.delivery_partners d on d.id = x.delivery_partner_id
   where x.id = p_assignment_id and d.user_id = auth.uid();
  if a.id is null then raise exception 'Assignment not found'; end if;
  -- all shops of one trip have the same code, so their wrong tries count together
  select array_agg(x.id) into trip from public.delivery_assignments x join public.orders o on o.id = x.order_id
   where x.delivery_partner_id = a.delivery_partner_id
     and (x.id = a.id or o.group_id = (select g.group_id from public.orders g where g.id = a.order_id));
  perform 1 from public.delivery_assignments x where x.id = any(trip) order by x.id for update;
  if (select count(*) from public.delivery_otp_attempts t where t.assignment_id = any(trip) and not t.success and t.attempted_at > now() - interval '15 minutes') >= 5 then
    raise exception 'Too many wrong OTPs. Please try again after 15 minutes.';
  end if;
  begin
    if p_group then select jsonb_agg(to_jsonb(r)) into res from public.delivery_partner_deliver_group_impl(p_assignment_id, p_otp, p_photo) r;
    else res := to_jsonb(public.delivery_partner_complete_delivery_impl(p_assignment_id, p_otp, p_photo)); end if;
  exception when raise_exception then
    msg := sqlerrm;
    if msg <> 'Invalid delivery OTP' then raise; end if;
  end;
  insert into public.delivery_otp_attempts (assignment_id, attempted_by, success) values (a.id, auth.uid(), msg is null);
  if msg is not null then
    perform set_config('response.status', '400', true);
    return jsonb_build_object('code', 'P0001', 'details', null, 'hint', null, 'message', msg);
  end if;
  return res;
end $$;
revoke execute on function public.delivery_partner_finish(uuid, text, text, boolean) from public, anon, authenticated;

create function public.delivery_partner_complete_delivery(p_assignment_id uuid, p_otp text, p_delivered_photo_url text) returns jsonb
language sql security definer set search_path = '' as $$ select public.delivery_partner_finish(p_assignment_id, p_otp, p_delivered_photo_url, false) $$;
create function public.delivery_partner_deliver_group(p_assignment_id uuid, p_otp text, p_delivered_photo_url text) returns jsonb
language sql security definer set search_path = '' as $$ select public.delivery_partner_finish(p_assignment_id, p_otp, p_delivered_photo_url, true) $$;
revoke execute on function public.delivery_partner_complete_delivery(uuid, text, text), public.delivery_partner_deliver_group(uuid, text, text) from public, anon;
grant execute on function public.delivery_partner_complete_delivery(uuid, text, text), public.delivery_partner_deliver_group(uuid, text, text) to authenticated, service_role;

CREATE OR REPLACE FUNCTION public.transition_order_status(p_order_id uuid, p_new_status text, p_actor_id uuid DEFAULT NULL::uuid, p_note text DEFAULT NULL::text)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
 o public.orders; actor uuid:=coalesce(p_actor_id,auth.uid()); new_status public.order_status;
begin
 if actor is null or auth.uid() is distinct from actor then raise exception 'Invalid actor'; end if;
 begin new_status:=p_new_status::public.order_status; exception when invalid_text_representation then raise exception 'Invalid order status'; end;
 select * into o from public.orders where id=p_order_id for update;
 if o.id is null then raise exception 'Order not found'; end if;
 if new_status=o.status then raise exception 'Order is already %',new_status; end if;
 if is_super_admin() or is_city_admin_for(o.city_id) then
   if new_status not in ('pending','confirmed','preparing','ready','out_for_delivery','delivered','cancelled','rejected') then raise exception 'Invalid admin transition'; end if;
 elsif exists(select 1 from public.vendors x where x.id=o.vendor_id and x.user_id=actor and x.is_active=true) then
   if not (
        (o.status,new_status) in (('confirmed','preparing'),('preparing','ready'))
     -- its own website order that it delivers itself: the shop accepts or rejects it
     or (o.channel='website' and o.delivery_by='vendor' and (o.status,new_status) in (('pending','confirmed'),('pending','rejected')))
     or (o.delivery_by='vendor' and o.fulfilment<>'pickup' and (o.status,new_status) in (('preparing','out_for_delivery'),('ready','out_for_delivery')))
     -- a table order is finished without an OTP: the customer sits in the hotel
     or (o.channel='website' and o.table_name is not null and o.status in ('confirmed','preparing','ready') and new_status='delivered')
     -- otp: delivered only after vendor_complete_own_delivery checked the customer's OTP
     or (o.delivery_by='vendor' and (o.status='out_for_delivery' or (o.fulfilment='pickup' and o.status='ready')) and new_status='delivered'
         and exists(select 1 from public.own_delivery_otps d where d.order_id=o.id and d.verified_at is not null))
   ) then raise exception 'Invalid vendor transition from % to %',o.status,new_status; end if;
 elsif exists(select 1 from public.delivery_partners x where x.id=o.delivery_partner_id and x.user_id=actor and x.is_active=true) then
   if not (
        (o.status='ready' and new_status='out_for_delivery')
     or (o.status in ('confirmed','preparing') and new_status='out_for_delivery'
         and exists(select 1 from public.delivery_assignments a
                     where a.order_id=o.id and a.delivery_partner_id=o.delivery_partner_id
                       and a.pickup_photo_url is not null
                       and a.status in ('picked_up','out_for_delivery')))
     -- delivered only after the customer's OTP was checked (delivery_partner_complete_delivery closes the assignment first)
   or (o.status='out_for_delivery' and new_status='delivered' and exists(select 1 from public.delivery_assignments a where a.order_id=o.id and a.delivery_partner_id=o.delivery_partner_id and a.status='delivered'))
   ) then raise exception 'Invalid delivery transition from % to %',o.status,new_status; end if;
 else
   raise exception 'Not authorized to transition this order';
 end if;
 update public.orders set status=new_status,
   confirmed_at=case when new_status='confirmed' then coalesce(confirmed_at,now()) else confirmed_at end,
   delivered_at=case when new_status='delivered' then coalesce(delivered_at,now()) else delivered_at end,
   cancelled_at=case when new_status in ('cancelled','rejected') then coalesce(cancelled_at,now()) else cancelled_at end,
   updated_at=now()
 where id=o.id;
 insert into public.order_status_history(order_id,status,changed_by,note) values(o.id,new_status,actor,p_note);
 perform public.log_order_event(o.id,'status_changed',o.status::text,actor,jsonb_build_object('status',new_status::text,'note',p_note));
 return true;
end; $function$;

-- The rider app works only with functions. A direct change of a delivery or an order by a rider is closed.
alter policy assignments_partner_update on public.delivery_assignments using ((select public.is_admin())) with check ((select public.is_admin()));
alter policy orders_role_update on public.orders using (
  (select public.is_admin())
  or customer_id = (select auth.uid())
  or (vendor_id = (select public.current_vendor_id()) and (payment_method <> 'upi'::public.payment_method or payment_status = 'paid'::public.payment_status)));

-- ---------------------------------------------------------------- 4. server only
revoke execute on function public.mark_cancelled_order_refund_required(uuid) from public, anon, authenticated;
revoke execute on function public.voice_campaign_build_targets(uuid) from public, anon, authenticated;

notify pgrst, 'reload schema';
commit;
