-- Own delivery: a vendor chooses "Sndmart delivery" (riders, as today) or "Own delivery" (the vendor delivers).
-- Builds on 20261219100000_vendor_website_phase1.sql.
--
-- With own delivery
--   * no order of that vendor goes to a Sndmart rider: not Sndmart app orders, not the vendor's website orders.
--     orders.delivery_by is fixed when the order is placed ('sndmart' | 'vendor'), so switching later does not strand
--     orders that are already on their way.
--   * the vendor moves its own orders on: ready / preparing -> out for delivery -> delivered.
--   * money when delivered (defaults put to the user, Dec 19):
--       - cash on delivery: the vendor collected the cash, so that cash is taken off the wallet (type own_delivery_cash);
--         with the usual order credit the wallet ends up down by Sndmart's commission and fees
--       - Sndmart app order: the customer's delivery fee goes to the vendor (wallet adjustment)
--       - website order: no Sndmart delivery charge (the vendor delivered)
--   * the customer's phone number and address reach the vendor only for orders it delivers itself and for its website
--     orders (vendor_order_contact). Orders that Sndmart riders deliver never show them.
--
-- Changed production functions (bodies copied from production, small additions marked "own delivery"):
--   trg_auto_assign_on_ready, group_try_dispatch, transition_order_status, guard_order_money_columns,
--   city_admin_vendor_wallet_reconciliation; website_order_delivery_charge from the phase 1 migration.

begin;

-- ---------------------------------------------------------------------------------------------
-- 1. The choice and the order's snapshot of it
-- ---------------------------------------------------------------------------------------------
alter table public.vendors add column if not exists delivery_mode text not null default 'sndmart';
alter table public.vendors add column if not exists delivery_mode_changed_at timestamptz;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'vendors_delivery_mode_check') then
    alter table public.vendors add constraint vendors_delivery_mode_check check (delivery_mode in ('sndmart', 'own'));
  end if;
end $$;
comment on column public.vendors.delivery_mode is 'sndmart = Sndmart riders deliver; own = the vendor delivers every order itself (app and website).';

alter table public.orders add column if not exists delivery_by text not null default 'sndmart';
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'orders_delivery_by_check') then
    alter table public.orders add constraint orders_delivery_by_check check (delivery_by in ('sndmart', 'vendor'));
  end if;
end $$;
comment on column public.orders.delivery_by is 'Who delivers this order, fixed when it is placed from vendors.delivery_mode: sndmart (rider) or vendor.';
create index if not exists orders_vendor_delivery_idx on public.orders(vendor_id, status) where delivery_by = 'vendor';

create or replace function public.trg_order_delivery_by()
returns trigger language plpgsql security definer set search_path to 'public' as $$
begin
  if new.vendor_id is not null and exists (select 1 from public.vendors v where v.id = new.vendor_id and v.delivery_mode = 'own') then
    new.delivery_by := 'vendor';
  else
    new.delivery_by := 'sndmart';
  end if;
  return new;
end $$;
drop trigger if exists trg_order_delivery_by on public.orders;
create trigger trg_order_delivery_by before insert on public.orders for each row execute function public.trg_order_delivery_by();

-- delivery_by is server-only, like the other money and assignment columns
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
     or new.vendor_delivery_charge is distinct from old.vendor_delivery_charge
     or new.delivery_by is distinct from old.delivery_by then
    raise exception 'Order amounts, payment and assignment can only be changed by the server or an admin' using errcode = '42501';
  end if;
  return new;
end;
$function$;

-- ---------------------------------------------------------------------------------------------
-- 2. No rider for an own-delivery order
-- ---------------------------------------------------------------------------------------------
-- Safety net for every way an order can reach a rider (auto, group, re-dispatch, a city admin's manual pick).
create or replace function public.trg_block_rider_for_own_delivery()
returns trigger language plpgsql security definer set search_path to 'public' as $$
begin
  if exists (select 1 from public.orders o where o.id = new.order_id and o.delivery_by = 'vendor') then
    raise exception 'This shop delivers its own orders, so no Sndmart rider can be assigned.' using errcode = 'P0001';
  end if;
  return new;
end $$;
drop trigger if exists trg_block_rider_for_own_delivery on public.delivery_assignments;
create trigger trg_block_rider_for_own_delivery before insert on public.delivery_assignments
  for each row execute function public.trg_block_rider_for_own_delivery();

-- Auto-assign when the vendor starts preparing: skipped for own delivery.
create or replace function public.trg_auto_assign_on_ready()
 returns trigger
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
begin
  if new.status = 'preparing' and (old.status is distinct from 'preparing') and new.vendor_id is not null and new.group_id is null
     and new.delivery_by is distinct from 'vendor' then  -- own delivery: the vendor delivers
    perform public.assign_nearest_delivery_partner(new.id);
  end if;
  return new;
end;
$function$;

-- Multi-shop trips: an own-delivery shop's order is left out of the rider's trip; the rest go as before.
create or replace function public.group_try_dispatch(p_group_id uuid)
 returns boolean
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare g public.order_groups; s public.city_delivery_fee_settings; pending int; active_ids uuid[]; first_id uuid; partner uuid; lead public.delivery_assignments; o uuid; n int;
begin
  perform set_config('sndmart.internal_checkout', 'true', true);
  select * into g from public.order_groups where id = p_group_id for update;
  if g.id is null or g.dispatched or g.status <> 'open' then return coalesce(g.dispatched, false); end if;
  select count(*) into pending from public.orders where group_id = g.id and status::text = 'pending';
  if pending > 0 then return false; end if;
  select coalesce(array_agg(id order by created_at), '{}') into active_ids from public.orders where group_id = g.id and status::text in ('confirmed', 'preparing', 'ready');
  n := cardinality(active_ids);
  if n = 0 then update public.order_groups set status = 'cancelled' where id = g.id; return false; end if;
  -- own delivery: only the orders that Sndmart delivers go on the rider's trip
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
    insert into public.delivery_assignments (order_id, delivery_partner_id, batch_id, status, delivery_otp, expires_at)
    values (o, partner, lead.batch_id, 'assigned', lead.delivery_otp, lead.expires_at);
    update public.orders set delivery_partner_id = partner where id = o;
  end loop;
  perform set_config('sndmart.group_silent', '', true);
  update public.order_groups set dispatched = true, dispatched_at = now() where id = g.id;
  return true;
end $function$;

-- ---------------------------------------------------------------------------------------------
-- 3. The vendor moves its own deliveries on
-- ---------------------------------------------------------------------------------------------
create or replace function public.transition_order_status(p_order_id uuid, p_new_status text, p_actor_id uuid DEFAULT NULL::uuid, p_note text DEFAULT NULL::text)
 returns boolean
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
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
     -- own delivery: the vendor takes the order out and marks it delivered
     or (o.delivery_by='vendor' and (o.status,new_status) in (('preparing','out_for_delivery'),('ready','out_for_delivery'),('out_for_delivery','delivered')))
   ) then raise exception 'Invalid vendor transition from % to %',o.status,new_status; end if;
 elsif exists(select 1 from public.delivery_partners x where x.id=o.delivery_partner_id and x.user_id=actor and x.is_active=true) then
   if not (
        (o.status='ready' and new_status='out_for_delivery')
     or (o.status in ('confirmed','preparing') and new_status='out_for_delivery'
         and exists(select 1 from public.delivery_assignments a
                     where a.order_id=o.id and a.delivery_partner_id=o.delivery_partner_id
                       and a.pickup_photo_url is not null
                       and a.status in ('picked_up','out_for_delivery')))
     or (o.status='out_for_delivery' and new_status='delivered')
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

-- ---------------------------------------------------------------------------------------------
-- 4. Money when an own-delivery order is delivered
-- ---------------------------------------------------------------------------------------------
alter table public.vendor_wallet_transactions drop constraint if exists vendor_wallet_transactions_type_check;
alter table public.vendor_wallet_transactions add constraint vendor_wallet_transactions_type_check
  check (type = any (array['credit'::text, 'debit'::text, 'adjustment'::text, 'website_delivery_charge'::text, 'own_delivery_cash'::text]));

create or replace function public.own_delivery_settle()
returns trigger language plpgsql security definer set search_path to 'public' as $$
declare v_cash numeric;
begin
  if new.delivery_by <> 'vendor' or new.status <> 'delivered' or old.status is not distinct from 'delivered' or new.vendor_id is null then
    return new;
  end if;
  -- cash the vendor collected at the door (same amount rule as trg_record_cash_collected uses for riders)
  if new.payment_method::text = 'cash'
     and (new.advance_state = 'paid' or not exists (select 1 from public.payment_transactions t where t.order_id = new.id and t.status in ('paid', 'captured')))
     and not exists (select 1 from public.vendor_wallet_transactions w where w.order_id = new.id and w.type = 'own_delivery_cash') then
    v_cash := case when new.advance_state = 'paid' then coalesce(new.cod_amount, 0) else new.total_amount end;
    if v_cash > 0 then
      insert into public.vendor_wallet_transactions(vendor_id, order_id, type, amount, description)
      values (new.vendor_id, new.id, 'own_delivery_cash', round(v_cash, 2),
              format('Order #%s: cash Rs %s collected by you on delivery', coalesce(new.order_number, left(new.id::text, 6)), trim_scale(round(v_cash, 2))));
    end if;
  end if;
  -- a Sndmart app order: the customer's delivery fee is the vendor's (a website order already has it in vendor_amount)
  if new.channel = 'app' and coalesce(new.delivery_fee, 0) > 0
     and not exists (select 1 from public.vendor_wallet_transactions w where w.order_id = new.id and w.type = 'adjustment' and w.description like 'Order #% delivery fee (you delivered)%') then
    insert into public.vendor_wallet_transactions(vendor_id, order_id, type, amount, description)
    values (new.vendor_id, new.id, 'adjustment', round(new.delivery_fee, 2),
            format('Order #%s delivery fee (you delivered): Rs %s', coalesce(new.order_number, left(new.id::text, 6)), trim_scale(round(new.delivery_fee, 2))));
  end if;
  return new;
end $$;
drop trigger if exists trg_own_delivery_settle on public.orders;
create trigger trg_own_delivery_settle after update of status on public.orders
  for each row when (new.delivery_by = 'vendor') execute function public.own_delivery_settle();

-- A website order the vendor delivers itself has no Sndmart delivery charge.
create or replace function public.website_order_delivery_charge(p_vendor public.vendors, p_distance_km numeric)
returns numeric language sql stable security definer set search_path to 'public' as $$
  select case when p_vendor.delivery_mode = 'own' then 0::numeric else public.website_delivery_charge(p_vendor.city_id, p_distance_km) end
$$;

-- Reconciliation: the cash a vendor collected itself is money out, like a payout.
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
        'own_delivery_cash', coalesce((select sum(t.amount) from public.vendor_wallet_transactions t where t.vendor_id = v.id and t.type = 'own_delivery_cash'), 0),
        'balance', public.vendor_wallet_balance(v.id),
        'pending_withdrawal', coalesce((select sum(w.amount) from public.vendor_withdrawals w where w.vendor_id = v.id and w.status in ('pending', 'approved')), 0),
        'difference', round(public.vendor_wallet_balance(v.id) - (
            coalesce((select sum(o.vendor_amount) from public.orders o where o.vendor_id = v.id and o.status = 'delivered'), 0)
            - coalesce((select sum(t.amount) from public.vendor_wallet_transactions t where t.vendor_id = v.id and t.type = 'debit' and t.description not like 'Commission on earlier%'), 0)
            + coalesce((select sum(t.amount) from public.vendor_wallet_transactions t where t.vendor_id = v.id and t.type = 'adjustment'), 0)
            - coalesce((select sum(t.amount) from public.vendor_wallet_transactions t where t.vendor_id = v.id and t.type = 'website_delivery_charge'), 0)
            - coalesce((select sum(t.amount) from public.vendor_wallet_transactions t where t.vendor_id = v.id and t.type = 'own_delivery_cash'), 0)), 2)
      ) as row
      from public.vendors v
      where v.city_id = p_city_id
        and exists (select 1 from public.vendor_wallet_transactions t where t.vendor_id = v.id)
    ) x), '[]'::jsonb);
end; $function$;

-- ---------------------------------------------------------------------------------------------
-- 5. Vendor RPCs
-- ---------------------------------------------------------------------------------------------
create or replace function public.vendor_get_delivery_mode()
returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
declare vid uuid := public.current_vendor_id(); v public.vendors;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  select * into v from public.vendors where id = vid;
  return jsonb_build_object(
    'mode', v.delivery_mode, 'changed_at', v.delivery_mode_changed_at,
    -- orders still on their way under each mode (a switch only changes new orders)
    'open_own_deliveries', (select count(*) from public.orders o where o.vendor_id = vid and o.delivery_by = 'vendor'
                              and o.status in ('confirmed', 'preparing', 'ready', 'out_for_delivery')),
    'open_rider_deliveries', (select count(*) from public.orders o where o.vendor_id = vid and o.delivery_by = 'sndmart'
                                and o.status in ('confirmed', 'preparing', 'ready', 'out_for_delivery')));
end $$;

create or replace function public.vendor_set_delivery_mode(p_mode text)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare vid uuid := public.current_vendor_id(); v public.vendors;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  if p_mode not in ('sndmart', 'own') then raise exception 'Delivery: sndmart ya own chunein.'; end if;
  select * into v from public.vendors where id = vid for update;
  if v.approval_status <> 'approved' or not v.is_active then raise exception 'Aapka account approve hone ke baad ye badal sakte hain.'; end if;
  if v.delivery_mode is distinct from p_mode then
    update public.vendors set delivery_mode = p_mode, delivery_mode_changed_at = now() where id = vid;
  end if;
  return public.vendor_get_delivery_mode();
end $$;

-- The customer's name, number and address for one order: only for orders the vendor delivers itself, and for its own
-- website's orders. Orders that Sndmart riders deliver never show them.
create or replace function public.vendor_order_contact(p_order_id uuid)
returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
declare vid uuid := public.current_vendor_id(); o public.orders; a public.customer_addresses; pf public.profiles;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  select * into o from public.orders where id = p_order_id and vendor_id = vid;
  if o.id is null then raise exception 'Order not found'; end if;
  if o.delivery_by <> 'vendor' and o.channel <> 'website' then
    raise exception 'Is order ko Sndmart rider deliver karega, isliye customer ka number nahi dikhaya jata.';
  end if;
  select * into a from public.customer_addresses where id = o.address_id;
  select * into pf from public.profiles where id = o.customer_id;
  return jsonb_build_object(
    'name', coalesce(nullif(a.recipient_name, ''), pf.full_name),
    'phone', coalesce(nullif(a.phone, ''), pf.phone),
    'address', a.address_line, 'landmark', a.landmark, 'lat', a.lat, 'lng', a.lng,
    'delivery_by', o.delivery_by, 'channel', o.channel);
end $$;

-- Super admin can switch a vendor back (for example after complaints about late own deliveries).
create or replace function public.admin_set_vendor_delivery_mode(p_vendor_id uuid, p_mode text)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
begin
  if not public.is_super_admin() then raise exception 'Not allowed'; end if;
  if p_mode not in ('sndmart', 'own') then raise exception 'Mode must be sndmart or own'; end if;
  update public.vendors set delivery_mode = p_mode, delivery_mode_changed_at = now() where id = p_vendor_id;
  if not found then raise exception 'Vendor not found'; end if;
  return jsonb_build_object('vendor_id', p_vendor_id, 'mode', p_mode);
end $$;

do $$
declare f text;
begin
  foreach f in array array['public.trg_order_delivery_by()', 'public.trg_block_rider_for_own_delivery()', 'public.own_delivery_settle()'] loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
    execute format('grant execute on function %s to service_role', f);
  end loop;
  foreach f in array array['public.vendor_get_delivery_mode()', 'public.vendor_set_delivery_mode(text)', 'public.vendor_order_contact(uuid)',
                           'public.admin_set_vendor_delivery_mode(uuid, text)'] loop
    execute format('revoke all on function %s from public, anon', f);
    execute format('grant execute on function %s to authenticated, service_role', f);
  end loop;
end $$;

commit;
