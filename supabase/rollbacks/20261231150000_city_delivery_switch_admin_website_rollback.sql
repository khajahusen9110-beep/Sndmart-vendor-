-- Takes 20261231150000_city_delivery_switch_admin_website.sql back. A city that is off gets Sndmart delivery again and its shops what they had before.
-- Websites that the City Admin made stay. Slots that were cancelled stay cancelled.
begin;
drop trigger if exists trg_vendor_follow_city_delivery on public.vendors;
drop trigger if exists trg_guard_slot_city_delivery on public.partner_shift_bookings;
do $$ begin
  if to_regclass('public.city_delivery_off_vendors') is not null then
    update public.vendors v set delivery_mode = coalesce(o.was_mode, 'sndmart'), own_delivery_allowed = coalesce(o.was_allowed, false), own_delivery_allowed_at = o.was_allowed_at,
           own_delivery_allowed_by = o.was_allowed_by, delivery_mode_changed_at = now()
      from public.vendors x join public.cities c on c.id = x.city_id and not c.sndmart_delivery left join public.city_delivery_off_vendors o on o.vendor_id = x.id
     where v.id = x.id;
  end if;
end $$;
CREATE OR REPLACE FUNCTION public.trg_order_delivery_by()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if new.fulfilment = 'pickup' and new.vendor_id is not null then
    -- the customer collects it: no rider, and the shop finishes it with the customer's OTP
    new.delivery_by := 'vendor';
  elsif new.vendor_id is not null and exists (select 1 from public.vendors v where v.id = new.vendor_id and v.delivery_mode = 'own'
                                                                      and v.own_delivery_allowed) then
    new.delivery_by := 'vendor';
  else
    new.delivery_by := 'sndmart';
  end if;
  return new;
end $function$;
CREATE OR REPLACE FUNCTION public.vendor_get_delivery_mode()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare vid uuid := public.current_vendor_id(); v public.vendors;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  select * into v from public.vendors where id = vid;
  return jsonb_build_object(
    'mode', v.delivery_mode, 'changed_at', v.delivery_mode_changed_at,
    'allowed', v.own_delivery_allowed,                                                     -- approval
    'open_own_deliveries', (select count(*) from public.orders o where o.vendor_id = vid and o.delivery_by = 'vendor'
                              and o.status in ('confirmed', 'preparing', 'ready', 'out_for_delivery')),
    'open_rider_deliveries', (select count(*) from public.orders o where o.vendor_id = vid and o.delivery_by = 'sndmart'
                                and o.status in ('confirmed', 'preparing', 'ready', 'out_for_delivery')));
end $function$;
CREATE OR REPLACE FUNCTION public.vendor_set_delivery_mode(p_mode text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare vid uuid := public.current_vendor_id(); v public.vendors;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  if p_mode not in ('sndmart', 'own') then raise exception 'Delivery: choose sndmart or own.'; end if;
  select * into v from public.vendors where id = vid for update;
  if v.approval_status <> 'approved' or not v.is_active then raise exception 'You can change this after your account is approved.'; end if;
  if p_mode = 'own' and not v.own_delivery_allowed then                                    -- approval
    raise exception 'Own delivery is off now. Ask the City Admin to turn it on.';
  end if;
  if v.delivery_mode is distinct from p_mode then
    update public.vendors set delivery_mode = p_mode, delivery_mode_changed_at = now() where id = vid;
  end if;
  return public.vendor_get_delivery_mode();
end $function$;
CREATE OR REPLACE FUNCTION public.push_tick()
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare lt timestamp := (now() at time zone 'Asia/Kolkata'); p record; d record; q record; today text := to_char(lt, 'YYYY-MM-DD'); txt text; slabs text;
begin
  for p in
    select pk.* from public.incentive_peaks pk join public.city_incentive_settings s on s.city_id = pk.city_id and s.enabled
     where pk.is_active and extract(dow from lt)::int = any (pk.days)
       and lt::time >= pk.start_time and lt::time < pk.start_time + interval '5 minutes'
  loop
    for d in select du.user_id, du.id from public.delivery_partners du where du.city_id = p.city_id and du.is_active and du.is_online and du.approval_status::text = 'approved' and du.user_id is not null loop
      if not exists (select 1 from public.push_dedupe where kind = 'peak' and key = p.id || ':' || today || ':' || d.id) then
        insert into public.push_dedupe(kind, key) values ('peak', p.id || ':' || today || ':' || d.id);
        perform public.create_user_notification(d.user_id, 'delivery_partner', p.name || ' started: +₹' || trim_scale(p.extra_amount) || ' per order',
          'Extra on every delivery till ' || to_char(p.end_time, 'HH24:MI') || '. Go online and earn more.', jsonb_build_object('type', 'incentive_peak_start'));
      end if;
    end loop;
  end loop;

  if lt::time >= '07:00' and lt::time < '07:05' then
    for p in select s.city_id from public.city_incentive_settings s where s.enabled and exists (select 1 from public.incentive_slabs sl where sl.city_id = s.city_id) loop
      select string_agg(sl.min_deliveries || ' orders = ₹' || trim_scale(sl.bonus), ', ' order by sl.min_deliveries) into slabs from public.incentive_slabs sl where sl.city_id = p.city_id;
      for d in select du.user_id, du.id from public.delivery_partners du where du.city_id = p.city_id and du.is_active and du.approval_status::text = 'approved' and du.user_id is not null loop
        if not exists (select 1 from public.push_dedupe where kind = 'day' and key = today || ':' || d.id) then
          insert into public.push_dedupe(kind, key) values ('day', today || ':' || d.id);
          perform public.create_user_notification(d.user_id, 'delivery_partner', 'Today''s incentive targets are live', slabs || '. Complete orders today to earn.', jsonb_build_object('type', 'incentive_day'));
        end if;
      end loop;
    end loop;
  end if;

  for q in select sq.id, sq.customer_id, sq.product_id from public.store_quotes sq
            where sq.status in ('quoted','accepted') and sq.valid_until between now() and now() + interval '2 hours' loop
    if not exists (select 1 from public.push_dedupe where kind = 'quote_exp' and key = q.id::text) then
      insert into public.push_dedupe(kind, key) values ('quote_exp', q.id::text);
      perform public.create_user_notification(q.customer_id, 'customer', 'Your price quote expires soon',
        'Order ' || coalesce((select name from public.products where id = q.product_id), 'your item') || ' within 2 hours at the quoted price.',
        jsonb_build_object('type', 'store_quote', 'event', 'expiring', 'quote_id', q.id));
    end if;
  end loop;

  delete from public.push_dedupe where created_at < now() - interval '3 days';
end $function$;
CREATE OR REPLACE FUNCTION public.push_tick_weekly()
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare lt timestamp := (now() at time zone 'Asia/Kolkata'); c record; d record; txt text; wkd text := to_char(date_trunc('week', (now() at time zone 'Asia/Kolkata')), 'YYYY-MM-DD');
        wk_start timestamptz := (date_trunc('week', (now() at time zone 'Asia/Kolkata')) at time zone 'Asia/Kolkata'); cnt int; nxt record;
begin
  if extract(dow from lt)::int = 1 and lt::time >= '07:00' and lt::time < '07:05' then
    for c in select s.city_id from public.city_weekly_incentive_settings s where s.enabled and exists (select 1 from public.weekly_incentive_slabs sl where sl.city_id = s.city_id) loop
      select string_agg(sl.min_deliveries || ' orders = ₹' || trim_scale(sl.bonus), ', ' order by sl.min_deliveries) into txt from public.weekly_incentive_slabs sl where sl.city_id = c.city_id;
      for d in select du.user_id, du.id from public.delivery_partners du where du.city_id = c.city_id and du.is_active and du.approval_status::text = 'approved' and du.user_id is not null loop
        if not exists (select 1 from public.push_dedupe where kind = 'wk_start' and key = wkd || ':' || d.id) then
          insert into public.push_dedupe(kind, key) values ('wk_start', wkd || ':' || d.id);
          perform public.create_user_notification(d.user_id, 'delivery_partner', 'This week''s bonus targets are live', txt || '. Complete orders this week (Mon to Sun) to earn.', jsonb_build_object('type', 'incentive_weekly_start'));
        end if;
      end loop;
    end loop;
  end if;
  if extract(dow from lt)::int = 0 and lt::time >= '18:00' and lt::time < '18:05' then
    for c in select s.city_id from public.city_weekly_incentive_settings s where s.enabled loop
      for d in select du.user_id, du.id from public.delivery_partners du where du.city_id = c.city_id and du.is_active and du.approval_status::text = 'approved' and du.user_id is not null loop
        select count(*) into cnt from public.delivery_partner_earnings e where e.delivery_partner_id = d.id and e.created_at >= wk_start and e.order_id is not null and coalesce(e.source, 'delivery') = 'delivery';
        select sl.min_deliveries, sl.bonus into nxt from public.weekly_incentive_slabs sl where sl.city_id = c.city_id and sl.min_deliveries > cnt order by sl.min_deliveries limit 1;
        if nxt.min_deliveries is not null and nxt.min_deliveries - cnt <= 10 and not exists (select 1 from public.push_dedupe where kind = 'wk_end' and key = wkd || ':' || d.id) then
          insert into public.push_dedupe(kind, key) values ('wk_end', wkd || ':' || d.id);
          perform public.create_user_notification(d.user_id, 'delivery_partner', 'Last day of the week: ' || (nxt.min_deliveries - cnt) || ' more orders',
            'Complete ' || (nxt.min_deliveries - cnt) || ' more orders today to reach the weekly target (total ₹' || trim_scale(nxt.bonus) || ').', jsonb_build_object('type', 'incentive_weekly_end'));
        end if;
      end loop;
    end loop;
  end if;
end $function$;
drop function if exists public.admin_make_website(uuid, text, numeric, numeric, boolean), public.admin_check_website_name(uuid, text), public.admin_shops_without_website(uuid),
  public.admin_set_city_delivery(uuid, boolean), public.admin_get_city_delivery(uuid), public.vendor_follow_city_delivery(), public.guard_slot_city_delivery(), public.city_delivery_on(uuid);
drop table if exists public.city_delivery_off_vendors;
alter table public.cities drop column if exists sndmart_delivery_changed_at, drop column if exists sndmart_delivery;
notify pgrst, 'reload schema';
commit;
