-- Server check on order status changes made straight from the vendor app.
--
-- Before: the vendor app changes an order's status with a direct update on public.orders, and the orders_role_update
-- policy lets the order's vendor update the row with no limit on the new status. A vendor could set any status,
-- including 'delivered' on an order a Sndmart rider is still carrying, which credits the vendor wallet early.
--
-- After: when the order's own vendor changes the status directly, only these steps are allowed:
--   pending          -> confirmed, rejected, cancelled     (accept or turn down a new order)
--   confirmed        -> preparing, cancelled, rejected
--   preparing        -> ready
--   and, only on orders the shop delivers itself (orders.delivery_by = 'vendor', 20261219120000_vendor_own_delivery.sql):
--   preparing, ready -> out_for_delivery
--   out_for_delivery -> delivered
-- Server code (security-definer functions such as vendor_update_order_status / transition_order_status, the payment
-- webhooks, triggers), the service role, admins and city admins are not limited by this check. Riders and customers
-- keep their own rules (restrict_customer_order_update for customers).
-- Needs 20261219120000_vendor_own_delivery.sql (orders.delivery_by).
begin;

create or replace function public.vendor_order_status_step_allowed(p_from text, p_to text, p_own_delivery boolean)
returns boolean language sql immutable as $$
  select (p_from, p_to) in (('pending', 'confirmed'), ('pending', 'rejected'), ('pending', 'cancelled'),
                            ('confirmed', 'preparing'), ('confirmed', 'cancelled'), ('confirmed', 'rejected'),
                            ('preparing', 'ready'))
      or (coalesce(p_own_delivery, false)
          and (p_from, p_to) in (('preparing', 'out_for_delivery'), ('ready', 'out_for_delivery'), ('out_for_delivery', 'delivered')))
$$;

create or replace function public.guard_vendor_order_status()
returns trigger language plpgsql security invoker set search_path to 'public' as $$
declare vid uuid;
begin
  if new.status is not distinct from old.status then return new; end if;
  -- server code, admins and city admins: no limit here
  if public.is_privileged_writer()
     or (old.city_id is not null and public.is_city_admin_for(old.city_id))
     or coalesce(current_setting('sndmart.internal_checkout', true), 'false') = 'true' then
    return new;
  end if;
  -- only the order's own vendor is limited; the rider of this order keeps its own path
  vid := public.current_vendor_id();
  if vid is null or vid is distinct from old.vendor_id then return new; end if;
  if old.delivery_partner_id is not null and old.delivery_partner_id = public.current_delivery_partner_id() then return new; end if;
  if not public.vendor_order_status_step_allowed(old.status::text, new.status::text, old.delivery_by = 'vendor') then
    raise exception '%', case
      when new.status::text in ('out_for_delivery', 'delivered') and old.delivery_by is distinct from 'vendor'
        then 'Is order ko Sndmart rider deliver karega. Rider hi ise "out for delivery" aur "delivered" karega.'
      else format('Order ko "%s" se "%s" nahi kar sakte.', old.status, new.status) end
      using errcode = '42501';
  end if;
  return new;
end $$;

drop trigger if exists trg_guard_vendor_order_status on public.orders;
create trigger trg_guard_vendor_order_status before update of status on public.orders
  for each row execute function public.guard_vendor_order_status();

revoke all on function public.guard_vendor_order_status() from public, anon, authenticated;
grant execute on function public.vendor_order_status_step_allowed(text, text, boolean) to authenticated, service_role;

commit;
