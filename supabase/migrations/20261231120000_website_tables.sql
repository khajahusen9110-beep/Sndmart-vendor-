-- Table ordering (QR on every table) on the hotel's own website.
-- The menu, prices, payment, plans and order steps are the ones the website already has. New: tables with their own QR code,
-- orders that carry the table's name (no address, no rider, no OTP), "call the waiter / ask for the bill", and closing a table.
-- A table order is a "pickup" order (nobody delivers it) with orders.table_name set.
begin;

create table if not exists public.website_tables (
  id uuid primary key default gen_random_uuid(),
  storefront_id uuid not null references public.vendor_storefronts(id) on delete cascade,
  name text not null check (char_length(name) between 1 and 20),
  -- in the QR link; not guessable, and the hotel can change it
  code text not null unique default left(replace(gen_random_uuid()::text, '-', ''), 12),
  sort integer not null default 0,
  created_at timestamptz not null default now()
);
create unique index if not exists website_tables_name on public.website_tables(storefront_id, lower(name));

create table if not exists public.website_table_settings (
  storefront_id uuid primary key references public.vendor_storefronts(id) on delete cascade,
  enabled boolean not null default false,
  -- "pay at the counter"; off = every table order is paid by UPI first
  counter_pay boolean not null default true,
  updated_at timestamptz not null default now()
);

create table if not exists public.website_table_calls (
  id uuid primary key default gen_random_uuid(),
  table_id uuid not null references public.website_tables(id) on delete cascade,
  kind text not null check (kind in ('waiter', 'bill')),
  created_at timestamptz not null default now(),
  done_at timestamptz,
  done_by uuid
);
create unique index if not exists website_table_calls_open on public.website_table_calls(table_id, kind) where done_at is null;

alter table public.website_tables enable row level security;
alter table public.website_table_settings enable row level security;
alter table public.website_table_calls enable row level security;
revoke all on public.website_tables, public.website_table_settings, public.website_table_calls from public, anon, authenticated;
grant all on public.website_tables, public.website_table_settings, public.website_table_calls to service_role;

alter table public.orders add column if not exists table_id uuid references public.website_tables(id) on delete set null;
alter table public.orders add column if not exists table_name text;
create index if not exists orders_table_open on public.orders(table_id) where table_id is not null;

update public.website_plan_tiers set features = features || '{table_ordering}'::text[] where tier in ('growth', 'pro', 'enterprise') and not ('table_ordering' = any (features));

-- ---------------------------------------------------------------- the tables
-- hotels, bakeries and ice-cream parlours have tables; other shops do not see this
create or replace function public.website_tables_fit(v public.vendors)
returns boolean language sql stable security definer set search_path = '' as $$
  select coalesce(public.website_vendor_kind(v) = 'hotel'
      or exists (select 1 from public.store_categories c where c.id = public.website_category_id(v) and c.key in ('bakery_sweets', 'ice_cream')), false)
$$;

create or replace function public.website_tables_on(st public.vendor_storefronts)
returns boolean language sql stable security definer set search_path = '' as $$
  select public.website_has_feature(st, 'table_ordering')
     and coalesce((select s.enabled from public.website_table_settings s where s.storefront_id = st.id), false)
     and coalesce((select public.website_tables_fit(v) from public.vendors v where v.id = st.vendor_id), false)
$$;

create or replace function public.website_table_find(st public.vendor_storefronts, p_code text)
returns public.website_tables language sql stable security definer set search_path = '' as $$
  select t from public.website_tables t where t.storefront_id = st.id and t.code = lower(btrim(coalesce(p_code, '')))
$$;

-- why this table order cannot be taken, or null (payment, time and notice are null while the customer is still choosing)
create or replace function public.website_table_problem(st public.vendor_storefronts, t public.website_tables, p_payment text, p_lead_hours integer, p_for timestamptz)
returns text language sql stable security definer set search_path = '' as $$
  select case
    when t.id is null or not public.website_tables_on(st) then 'Ordering from this table is off now. Please order at the counter.'
    when p_payment = 'upi' and not st.accept_upi then 'Please pay at the counter.'
    when p_payment = 'cash' and not coalesce((select s.counter_pay from public.website_table_settings s where s.storefront_id = st.id), true) then 'Please pay by UPI to order from this table.'
    when p_for is not null then 'An order from the table is for now. A time cannot be chosen.'
    when coalesce(p_lead_hours, 0) > 0 then 'An item in your cart is made to order and cannot be ordered at the table.' end
$$;

-- orders that are still on the table: not finished, and a UPI order only once it is paid
create or replace function public.website_table_open_orders(p_table_id uuid)
returns setof public.orders language sql stable security definer set search_path = '' as $$
  select * from public.orders o where o.table_id = p_table_id and o.status::text in ('pending', 'confirmed', 'preparing', 'ready')
     and (o.payment_method::text <> 'upi' or o.payment_status::text = 'paid')
$$;

-- ---------------------------------------------------------------- the customer at the table
create or replace function public.get_storefront_table(p_storefront_id uuid, p_code text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare st public.vendor_storefronts; t public.website_tables; v_problem text;
begin
  select * into st from public.vendor_storefronts where id = p_storefront_id and status = 'live';
  t := public.website_table_find(st, p_code);
  if t.id is null then return null; end if;
  v_problem := public.website_table_problem(st, t, null, 0, null);
  return jsonb_build_object('name', t.name, 'on', v_problem is null, 'problem', v_problem, 'upi', st.accept_upi,
    'counter', coalesce((select s.counter_pay from public.website_table_settings s where s.storefront_id = st.id), true),
    'calls', coalesce((select jsonb_agg(c.kind order by c.kind) from public.website_table_calls c where c.table_id = t.id and c.done_at is null), '[]'::jsonb));
end $$;

-- "call the waiter" or "ask for the bill": works before signing in; one open call of each kind per table
create or replace function public.storefront_table_call(p_storefront_id uuid, p_code text, p_kind text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare st public.vendor_storefronts; t public.website_tables; v_id uuid; v_user uuid;
begin
  if p_kind is null or p_kind not in ('waiter', 'bill') then raise exception 'Choose the waiter or the bill.'; end if;
  select * into st from public.vendor_storefronts where id = p_storefront_id and status = 'live';
  t := public.website_table_find(st, p_code);
  if public.website_table_problem(st, t, null, 0, null) is not null then raise exception 'This table is off now. Please talk to the staff.'; end if;
  if not exists (select 1 from public.website_table_calls c where c.table_id = t.id and c.kind = p_kind and c.done_at is null) then
    if not public.check_rate_limit('table:' || t.id::text, 'table_call', 6, 600) then
      raise exception 'You called several times. Please wait a few minutes or talk to the staff.';
    end if;
    insert into public.website_table_calls(table_id, kind) values (t.id, p_kind) on conflict do nothing returning id into v_id;
    if v_id is not null then
      select v.user_id into v_user from public.vendors v where v.id = st.vendor_id;
      if v_user is not null then
        perform public.create_user_notification(v_user, 'vendor', case when p_kind = 'bill' then t.name || ': bill please' else t.name || ' is calling' end,
          case when p_kind = 'bill' then format('%s asks for the bill.', t.name) else format('%s asks for the waiter.', t.name) end,
          jsonb_build_object('type', 'table_call', 'table_id', t.id, 'kind', p_kind));
      end if;
    end if;
  end if;
  return public.get_storefront_table(p_storefront_id, p_code);
end $$;

-- ---------------------------------------------------------------- the hotel
create or replace function public.vendor_website_tables()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare vid uuid := public.current_vendor_id(); st public.vendor_storefronts; v public.vendors; s public.website_table_settings;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  select * into v from public.vendors where id = vid;
  select * into st from public.vendor_storefronts where vendor_id = vid;
  select * into s from public.website_table_settings where storefront_id = st.id;
  return jsonb_build_object(
    'fits', st.id is not null and public.website_tables_fit(v), 'live', coalesce(st.status = 'live', false),
    'allowed', st.id is not null and public.website_has_feature(st, 'table_ordering'), 'plan_name', public.website_feature_tier_name('table_ordering'),
    'enabled', coalesce(s.enabled, false), 'counter_pay', coalesce(s.counter_pay, true), 'upi', coalesce(st.accept_upi, false),
    'order_fee_percent', case when st.id is not null then public.website_effective_commission(st, v.city_id) end,
    -- the QR always opens the website's Sndmart address: sign-in and UPI work there
    'home_url', case when st.id is not null then 'https://' || st.slug || '.' || public.website_base_domain() end,
    'tables', coalesce((select jsonb_agg(jsonb_build_object('id', t.id, 'name', t.name, 'code', t.code,
        'calls', coalesce((select jsonb_agg(jsonb_build_object('id', c.id, 'kind', c.kind, 'at', c.created_at) order by c.created_at)
                             from public.website_table_calls c where c.table_id = t.id and c.done_at is null), '[]'::jsonb),
        'due', coalesce((select sum(o.total_amount) from public.website_table_open_orders(t.id) o where o.payment_method::text = 'cash' and o.status::text <> 'pending'), 0),
        'paid', coalesce((select sum(o.total_amount) from public.website_table_open_orders(t.id) o where o.payment_method::text <> 'cash'), 0),
        'orders', coalesce((select jsonb_agg(jsonb_build_object('id', o.id, 'number', o.order_number, 'status', o.status, 'total', o.total_amount,
              'paid', o.payment_method::text <> 'cash', 'at', o.created_at, 'note', o.notes,
              'customer', coalesce(nullif(split_part(btrim((select p.full_name from public.profiles p where p.id = o.customer_id)), ' ', 1), ''), 'Customer'),
              'items', (select jsonb_agg(jsonb_build_object('name', i.product_name, 'size', nullif(i.variant_label, ''), 'quantity', i.quantity, 'note', i.custom_note) order by i.created_at, i.product_name)
                          from public.order_items i where i.order_id = o.id)) order by o.created_at)
            from public.website_table_open_orders(t.id) o), '[]'::jsonb)) order by t.sort, t.created_at)
      from public.website_tables t where t.storefront_id = st.id), '[]'::jsonb));
end $$;

-- the signed-in owner's website; p_edit: the plan must have table ordering
create or replace function public.vendor_tables_site(p_edit boolean)
returns public.vendor_storefronts language plpgsql stable security definer set search_path = '' as $$
declare vid uuid := public.current_vendor_id(); st public.vendor_storefronts;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  select * into st from public.vendor_storefronts where vendor_id = vid;
  if st.id is null then raise exception 'Create your website first.'; end if;
  if p_edit then
    if not public.website_tables_fit((select v from public.vendors v where v.id = vid)) then raise exception 'Table ordering is for hotels, bakeries and ice-cream parlours.'; end if;
    perform public.website_need_feature(st, 'table_ordering');
  end if;
  return st;
end $$;

create or replace function public.vendor_save_table_settings(p_enabled boolean, p_counter_pay boolean)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare st public.vendor_storefronts := public.vendor_tables_site(coalesce(p_enabled, false));
begin
  if coalesce(p_enabled, false) and not exists (select 1 from public.website_tables t where t.storefront_id = st.id) then raise exception 'Add your tables first.'; end if;
  if not coalesce(p_counter_pay, true) and not st.accept_upi then raise exception 'Turn on UPI in the website settings first, or keep "pay at the counter" on.'; end if;
  insert into public.website_table_settings(storefront_id, enabled, counter_pay) values (st.id, coalesce(p_enabled, false), coalesce(p_counter_pay, true))
  on conflict (storefront_id) do update set enabled = excluded.enabled, counter_pay = excluded.counter_pay, updated_at = now();
  return public.vendor_website_tables();
end $$;

-- "I have 12 tables": Table 1 ... Table 12 (numbers that exist are skipped)
create or replace function public.vendor_add_tables(p_count integer)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare st public.vendor_storefronts := public.vendor_tables_site(true); n int := 0; i int := 0; v_have int;
begin
  if p_count is null or p_count not between 1 and 100 then raise exception 'Enter a number from 1 to 100.'; end if;
  perform 1 from public.vendor_storefronts where id = st.id for update;
  select count(*) into v_have from public.website_tables where storefront_id = st.id;
  if v_have + p_count > 100 then raise exception 'Up to 100 tables in one website.'; end if;
  while n < p_count loop
    i := i + 1;
    if not exists (select 1 from public.website_tables t where t.storefront_id = st.id and lower(t.name) = 'table ' || i) then
      insert into public.website_tables(storefront_id, name, sort) values (st.id, 'Table ' || i, i);
      n := n + 1;
    end if;
  end loop;
  return public.vendor_website_tables();
end $$;

-- p_id null: one more table with its own name (for example "Family room")
create or replace function public.vendor_save_table(p_id uuid, p_name text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare st public.vendor_storefronts := public.vendor_tables_site(true); v_name text := btrim(regexp_replace(coalesce(p_name, ''), '\s+', ' ', 'g'));
begin
  if char_length(v_name) not between 1 and 20 then raise exception 'The name must have 1 to 20 characters.'; end if;
  perform 1 from public.vendor_storefronts where id = st.id for update;
  if exists (select 1 from public.website_tables t where t.storefront_id = st.id and lower(t.name) = lower(v_name) and t.id is distinct from p_id) then
    raise exception 'You already have a table with this name.';
  end if;
  if p_id is null then
    if (select count(*) from public.website_tables where storefront_id = st.id) >= 100 then raise exception 'Up to 100 tables in one website.'; end if;
    insert into public.website_tables(storefront_id, name, sort) values (st.id, v_name, 1000);
  else
    update public.website_tables set name = v_name where id = p_id and storefront_id = st.id;
    if not found then raise exception 'Table not found.'; end if;
  end if;
  return public.vendor_website_tables();
end $$;

-- the old QR stops working; print the new one
create or replace function public.vendor_new_table_code(p_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare st public.vendor_storefronts := public.vendor_tables_site(true);
begin
  update public.website_tables set code = left(replace(gen_random_uuid()::text, '-', ''), 12) where id = p_id and storefront_id = st.id;
  if not found then raise exception 'Table not found.'; end if;
  return public.vendor_website_tables();
end $$;

create or replace function public.vendor_remove_table(p_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare st public.vendor_storefronts := public.vendor_tables_site(false);
begin
  if not exists (select 1 from public.website_tables where id = p_id and storefront_id = st.id) then raise exception 'Table not found.'; end if;
  if exists (select 1 from public.website_table_open_orders(p_id)) then raise exception 'This table has open orders. Close its bill first.'; end if;
  delete from public.website_tables where id = p_id;
  update public.website_table_settings s set enabled = false, updated_at = now()
   where s.storefront_id = st.id and not exists (select 1 from public.website_tables t where t.storefront_id = st.id);
  return public.vendor_website_tables();
end $$;

create or replace function public.vendor_table_call_done(p_call_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare st public.vendor_storefronts := public.vendor_tables_site(false);
begin
  update public.website_table_calls c set done_at = now(), done_by = auth.uid()
    from public.website_tables t where c.id = p_call_id and t.id = c.table_id and t.storefront_id = st.id and c.done_at is null;
  return public.vendor_website_tables();
end $$;

-- "bill paid": every accepted order of the table is finished, and the table is free. Works also after the plan has ended.
-- p_due: the amount the owner saw and collected; when another order came in meanwhile, nothing is closed.
create or replace function public.vendor_close_table(p_table_id uuid, p_due numeric default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare st public.vendor_storefronts := public.vendor_tables_site(false); o record; n int := 0; v_due numeric;
begin
  perform 1 from public.website_tables where id = p_table_id and storefront_id = st.id for update;
  if not found then raise exception 'Table not found.'; end if;
  if exists (select 1 from public.website_table_open_orders(p_table_id) x where x.status::text = 'pending') then
    raise exception 'This table has a new order. Accept or reject it first.';
  end if;
  select coalesce(sum(x.total_amount), 0) into v_due from public.website_table_open_orders(p_table_id) x where x.payment_method::text = 'cash';
  if p_due is not null and p_due <> v_due then raise exception 'The bill is now Rs %. Please check it again.', trim_scale(v_due); end if;
  for o in select x.id, x.table_name from public.website_table_open_orders(p_table_id) x order by x.created_at loop
    perform public.transition_order_status(o.id, 'delivered', auth.uid(), 'Served at ' || o.table_name || ', bill closed');
    n := n + 1;
  end loop;
  update public.website_table_calls set done_at = now(), done_by = auth.uid() where table_id = p_table_id and done_at is null;
  return public.vendor_website_tables() || jsonb_build_object('closed', n);
end $$;

-- one table order from the orders screen
create or replace function public.vendor_finish_table_order(p_order_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare vid uuid := public.current_vendor_id(); o public.orders;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  select * into o from public.orders where id = p_order_id and vendor_id = vid for update;
  if o.id is null then raise exception 'Order not found'; end if;
  if o.table_name is null then raise exception 'This is not a table order.'; end if;
  if o.status::text = 'delivered' then return jsonb_build_object('ok', true, 'already', true); end if;
  perform public.transition_order_status(o.id, 'delivered', auth.uid(), 'Served at ' || o.table_name);
  return jsonb_build_object('ok', true);
end $$;

-- ---------------------------------------------------------------- staff (orders and manager roles): who is calling
create or replace function public.staff_table_calls()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare s public.vendor_staff := public.staff_need('orders');
begin
  return coalesce((select jsonb_agg(jsonb_build_object('id', c.id, 'table', t.name, 'kind', c.kind, 'at', c.created_at) order by c.created_at)
    from public.website_table_calls c join public.website_tables t on t.id = c.table_id join public.vendor_storefronts st on st.id = t.storefront_id
   where st.vendor_id = s.vendor_id and c.done_at is null), '[]'::jsonb);
end $$;

create or replace function public.staff_table_call_done(p_call_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare s public.vendor_staff := public.staff_need('orders');
begin
  update public.website_table_calls c set done_at = now(), done_by = auth.uid()
    from public.website_tables t join public.vendor_storefronts st on st.id = t.storefront_id
   where c.id = p_call_id and t.id = c.table_id and st.vendor_id = s.vendor_id and c.done_at is null;
  return public.staff_table_calls();
end $$;

revoke all on function public.website_tables_fit(public.vendors), public.website_tables_on(public.vendor_storefronts), public.website_table_find(public.vendor_storefronts, text),
  public.website_table_problem(public.vendor_storefronts, public.website_tables, text, integer, timestamptz), public.website_table_open_orders(uuid),
  public.vendor_tables_site(boolean) from public, anon, authenticated;
revoke all on function public.get_storefront_table(uuid, text), public.storefront_table_call(uuid, text, text), public.vendor_website_tables(),
  public.vendor_save_table_settings(boolean, boolean), public.vendor_add_tables(integer), public.vendor_save_table(uuid, text), public.vendor_new_table_code(uuid),
  public.vendor_remove_table(uuid), public.vendor_table_call_done(uuid), public.vendor_close_table(uuid, numeric), public.vendor_finish_table_order(uuid),
  public.staff_table_calls(), public.staff_table_call_done(uuid) from public, anon, authenticated;
grant execute on function public.get_storefront_table(uuid, text), public.storefront_table_call(uuid, text, text) to anon, authenticated;
grant execute on function public.vendor_website_tables(), public.vendor_save_table_settings(boolean, boolean), public.vendor_add_tables(integer),
  public.vendor_save_table(uuid, text), public.vendor_new_table_code(uuid), public.vendor_remove_table(uuid), public.vendor_table_call_done(uuid),
  public.vendor_close_table(uuid, numeric), public.vendor_finish_table_order(uuid), public.staff_table_calls(), public.staff_table_call_done(uuid) to authenticated;

-- ---------------------------------------------------------------- existing functions, changed only where a table order differs

-- p_table: the code from the tables QR
drop function if exists public.checkout_website_order(uuid, uuid, public.payment_method, jsonb, text, text, text, timestamp with time zone, boolean, text);
CREATE OR REPLACE FUNCTION public.checkout_website_order(p_storefront_id uuid, p_address_id uuid, p_payment_method payment_method, p_items jsonb, p_notes text DEFAULT NULL::text, p_fulfilment text DEFAULT 'delivery'::text, p_coupon text DEFAULT NULL::text, p_scheduled_for timestamp with time zone DEFAULT NULL::timestamp with time zone, p_use_points boolean DEFAULT false, p_referral text DEFAULT NULL::text, p_table text DEFAULT NULL::text)
 RETURNS orders
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  o public.orders; st public.vendor_storefronts; v public.vendors; a public.customer_addresses; me public.profiles; l record;
  v_sub numeric := 0; v_gateway numeric := 0; v_fee numeric; v_charge numeric; v_commission numeric; v_distance numeric := 0; v_reason text; v_sig text; v_dup uuid;
  v_cod_limit numeric; v_pickup boolean := coalesce(p_fulfilment, 'delivery') = 'pickup' or p_table is not null; v_tbl public.website_tables; v_money jsonb; v_disc numeric := 0; v_lead int := 0; v_lines jsonb := '[]'::jsonb;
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
  if p_table is not null then
    v_tbl := public.website_table_find(st, p_table);
    v_reason := public.website_table_problem(st, v_tbl, p_payment_method::text, 0, p_scheduled_for);
  else
    v_reason := public.storefront_fulfilment_problem(st, p_fulfilment);
  end if;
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
    if v_dup is not null then raise exception 'This order was placed just now. Check "My Orders" before you order again.'; end if;
  end if;
  -- at a table the hotel sees the customer and accepts each order itself
  if p_payment_method = 'cash' and v_tbl.id is null and not public.customer_cod_allowed(auth.uid()) then
    raise exception 'Cash on Delivery is not available on your account due to repeated cancelled orders. Please pay online with UPI.';
  end if;
  if v.latitude is not null and a.lat is not null then v_distance := public.fee_distance_km(a.lng, a.lat, v.longitude, v.latitude); end if;
  v_charge := case when v_pickup then 0 else public.website_order_delivery_charge(v, v_distance) end;
  v_reason := public.storefront_closed_reason(st, v_charge);
  if v_reason is not null then raise exception '%', v_reason; end if;
  perform public.advance_hold_begin(p_payment_method::text);
  insert into public.orders(customer_id, vendor_id, address_id, city_id, city_name_snapshot, payment_method, payment_status, subtotal, discount_amount,
                            delivery_fee, handling_fee, platform_fee, total_amount, commission_amount, vendor_amount, notes, placed_at,
                            channel, storefront_id, brand, delivery_distance_km, fulfilment, table_id, table_name)
  values (auth.uid(), v.id, a.id, v.city_id, (select name from public.cities where id = v.city_id), p_payment_method, 'pending', 0, 0,
          0, 0, 0, 0, 0, 0, p_notes, now(), 'website', st.id, 'sndmart', v_distance, case when v_pickup then 'pickup' else 'delivery' end, v_tbl.id, v_tbl.name)
  returning * into o;
  for l in select * from public.website_cart_lines(st, p_items) loop
    insert into public.order_items(order_id, product_id, variant_id, product_name, variant_label, quantity, unit_price, total_price, vendor_id, custom_note, custom_photo_path)
    values (o.id, l.product_id, l.variant_id, l.product_name, l.variant_label, l.quantity, l.unit_price, l.quantity * l.unit_price, v.id, l.custom_note, l.custom_photo_path);
    v_sub := v_sub + l.quantity * l.unit_price; v_lead := greatest(v_lead, l.lead_hours);
    v_lines := v_lines || jsonb_build_object('product_id', l.product_id, 'variant_id', l.variant_id, 'quantity', l.quantity, 'unit_price', l.unit_price);
  end loop;
  v_reason := case when v_tbl.id is not null then public.website_table_problem(st, v_tbl, null, v_lead, null) else public.website_schedule_problem(st, v_lead, p_scheduled_for) end;
  if v_reason is not null then raise exception '%', v_reason; end if;
  if not v_pickup then perform public.assert_delivery_allowed(v.city_id, v_distance, v_sub); end if;
  -- the minimum order, the km limit and the cash switch are about deliveries
  v_reason := case when v_tbl.id is null then public.storefront_order_problem(st, p_payment_method::text, v_sub, v_distance) end;
  if v_reason is not null then raise exception '%', v_reason; end if;
  v_fee := case when v_pickup then 0 else public.storefront_customer_delivery_fee(st, v_sub) end;
  -- one customer's points and first-order referral are taken by one checkout at a time
  perform pg_advisory_xact_lock(hashtext('website_money:' || st.id::text || ':' || auth.uid()::text));
  if nullif(btrim(coalesce(p_coupon, '')), '') is not null then
    perform 1 from public.website_coupons c where c.storefront_id = st.id and c.code = upper(regexp_replace(p_coupon, '\s', '', 'g')) for update;
  end if;
  v_money := public.website_cart_money(st, v_lines, auth.uid(), p_coupon, p_use_points, p_referral, o.id);
  if v_money->>'problem' is not null then raise exception '%', v_money->>'problem'; end if;
  if coalesce(p_use_points, false) and (v_money->>'points_used')::int = 0 then raise exception 'Points cannot be used on this order.'; end if;
  v_disc := (v_money->>'discount')::numeric;
  v_commission := round((v_sub - v_disc) * public.website_effective_commission(st, v.city_id) / 100, 2);
  -- paid online: the payment gateway keeps its fee from the whole amount, so it is the shop's cost and not Sndmart's
  if p_payment_method <> 'cash' then
    v_gateway := least(round((v_sub - v_disc + v_fee) * (public.website_settings_of(st)).online_fee_percent / 100, 2), v_sub - v_disc - v_commission + v_fee);
    v_commission := v_commission + v_gateway;
  end if;
  if p_payment_method = 'cash' and v_tbl.id is null and public.website_vendor_kind(v) = 'shop' then
    v_cod_limit := least(coalesce((select cc.cod_limit from public.city_store_categories cc where cc.city_id = v.city_id and cc.category_id = public.website_category_id(v)), 1000000000),
                         coalesce(v.store_cod_limit, 1000000000));
    if v_sub - v_disc + v_fee > v_cod_limit then
      raise exception 'Cash on delivery is available only for orders up to Rs % here. Please pay with UPI.', trim_scale(v_cod_limit);
    end if;
  end if;
  perform set_config('sndmart.internal_checkout', 'true', true);
  update public.orders set subtotal = v_sub, discount_amount = v_disc, delivery_fee = v_fee, total_amount = v_sub - v_disc + v_fee, commission_amount = v_commission,
                           vendor_amount = v_sub - v_disc - v_commission + v_fee, vendor_delivery_charge = v_charge, updated_at = now(),
                           delivery_type = case when p_scheduled_for is null then delivery_type else 'scheduled' end,
                           scheduled_for = p_scheduled_for, scheduled_until = p_scheduled_for + interval '1 hour',
                           prepare_from = case when p_scheduled_for is not null then greatest(now(), p_scheduled_for - make_interval(hours => greatest(v_lead, 1))) end,
                           delivery_option_snapshot = case when p_scheduled_for is null then delivery_option_snapshot
                             else jsonb_build_object('type', 'scheduled', 'scheduled_for', p_scheduled_for, 'scheduled_until', p_scheduled_for + interval '1 hour') end
   where id = o.id returning * into o;
  if (v_money->>'coupon_discount')::numeric > 0 then
    insert into public.website_coupon_uses(order_id, coupon_id, customer_id, discount) values (o.id, (v_money->>'coupon_id')::uuid, auth.uid(), (v_money->>'coupon_discount')::numeric);
  end if;
  if (v_money->>'referral_discount')::numeric > 0 then
    insert into public.website_referral_uses(order_id, storefront_id, referrer_id, referee_id, discount)
    values (o.id, st.id, (v_money->>'referrer_id')::uuid, auth.uid(), (v_money->>'referral_discount')::numeric);
  end if;
  if (v_money->>'points_used')::int > 0 then
    insert into public.website_loyalty_ledger(storefront_id, customer_id, order_id, kind, points, note)
    values (st.id, auth.uid(), o.id, 'redeem', -(v_money->>'points_used')::int, format('Rs %s off', trim_scale((v_money->>'points_discount')::numeric)));
  end if;
  insert into public.website_order_discounts(order_id, offer_discount, coupon_discount, referral_discount, points_discount, details)
  values (o.id, (v_money->>'offer_discount')::numeric, (v_money->>'coupon_discount')::numeric, (v_money->>'referral_discount')::numeric,
          (v_money->>'points_discount')::numeric, jsonb_build_object('offers', v_money->'offers', 'points_used', (v_money->>'points_used')::int, 'payment_fee', v_gateway));
  delete from public.website_saved_carts where storefront_id = st.id and customer_id = auth.uid();
  if v_tbl.id is not null and p_payment_method = 'cash' then
    -- paid at the counter: no advance, so the new-order alerts go out now
    perform set_config('sndmart.advance_hold', 'false', true);
    perform public.notify_new_order_alerts(o.id);
  else
    o := public.apply_cod_advance(o.id);
  end if;
  perform public.notify_vendor_website_order(o.id);
  return o;
end $function$;
revoke all on function public.checkout_website_order(uuid, uuid, public.payment_method, jsonb, text, text, text, timestamp with time zone, boolean, text, text) from public, anon;
grant execute on function public.checkout_website_order(uuid, uuid, public.payment_method, jsonb, text, text, text, timestamp with time zone, boolean, text, text) to authenticated, service_role;

-- the total for a table order: no address, no delivery fee, no minimum
drop function if exists public.get_website_quote(uuid, uuid, jsonb, text, text, boolean, text);
CREATE OR REPLACE FUNCTION public.get_website_quote(p_storefront_id uuid, p_address_id uuid, p_items jsonb, p_fulfilment text DEFAULT 'delivery'::text, p_coupon text DEFAULT NULL::text, p_use_points boolean DEFAULT false, p_referral text DEFAULT NULL::text, p_table text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare st public.vendor_storefronts; v public.vendors; a public.customer_addresses; sub numeric := 0; d numeric := 0; fee numeric; charge numeric; lines jsonb;
        v_pickup boolean := coalesce(p_fulfilment, 'delivery') = 'pickup' or p_table is not null; v_tbl public.website_tables; money jsonb; disc numeric; reason text; v_lead int; v_missing text;
begin
  if auth.uid() is null then raise exception 'Authentication required'; end if;
  select * into st from public.vendor_storefronts where id = p_storefront_id;
  if st.id is null then raise exception 'Website not found'; end if;
  select * into v from public.vendors where id = st.vendor_id;
  if p_table is not null then v_tbl := public.website_table_find(st, p_table); end if;
  select coalesce(jsonb_agg(to_jsonb(l)), '[]'::jsonb), coalesce(sum(l.quantity * l.unit_price), 0), coalesce(max(l.lead_hours), 0), min(l.missing)
    into lines, sub, v_lead, v_missing from public.website_cart_lines(st, p_items, false) l;
  if p_address_id is not null and not v_pickup then
    select * into a from public.customer_addresses where id = p_address_id and user_id = auth.uid();
    if a.id is not null and v.latitude is not null and a.lat is not null then d := public.fee_distance_km(a.lng, a.lat, v.longitude, v.latitude); end if;
  end if;
  fee := case when v_pickup then 0 else public.storefront_customer_delivery_fee(st, sub) end;
  charge := case when v_pickup then 0 else public.website_order_delivery_charge(v, d) end;
  money := public.website_cart_money(st, lines, auth.uid(), p_coupon, p_use_points, p_referral);
  disc := (money->>'discount')::numeric;
  reason := public.storefront_closed_reason(st, charge);
  return jsonb_build_object('lines', lines, 'subtotal', sub, 'delivery_fee', fee, 'discount', disc, 'coupon', money->'coupon', 'total', sub - disc + fee,
                            'offer_discount', money->'offer_discount', 'offers', money->'offers', 'points', money->'points', 'referral', money->'referral',
                            'fulfilment', case when v_pickup then 'pickup' else 'delivery' end, 'distance_km', d,
                            'table', v_tbl.name,
                            'problem', coalesce(case when p_table is not null then public.website_table_problem(st, v_tbl, null, v_lead, null)
                                                     else coalesce(public.storefront_fulfilment_problem(st, p_fulfilment), public.storefront_order_problem(st, null, sub, d)) end, v_missing,
                                                case when money->'referral'->>'problem' is not null or (money->'points'->>'used')::int = 0 and coalesce(p_use_points, false) then money->>'problem' end),
                            'lead_hours', v_lead,
                            'min_order', case when p_table is null then st.min_order_amount else 0 end,
                            'cash', case when p_table is null then st.accept_cash else coalesce((select s.counter_pay from public.website_table_settings s where s.storefront_id = st.id), true) end, 'upi', st.accept_upi,
                            'accepting_orders', reason is null,
                            'closed_reason', reason);
end $function$;
revoke all on function public.get_website_quote(uuid, uuid, jsonb, text, text, boolean, text, text) from public, anon;
grant execute on function public.get_website_quote(uuid, uuid, jsonb, text, text, boolean, text, text) to authenticated, service_role;

-- nobody moves an order to another table by hand (table_id becomes null when the hotel removes the table)
CREATE OR REPLACE FUNCTION public.guard_order_money_columns()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public'
AS $function$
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
     or new.fulfilment is distinct from old.fulfilment
     or new.table_name is distinct from old.table_name or (new.table_id is distinct from old.table_id and new.table_id is not null)
     or new.delivery_by is distinct from old.delivery_by then
    raise exception 'Order amounts, payment and assignment can only be changed by the server or an admin' using errcode = '42501';
  end if;
  return new;
end;
$function$;

-- the hotel finishes a table order when the bill is paid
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

-- words for the table
CREATE OR REPLACE FUNCTION public.notify_order_status_change()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare vendor_user uuid; v_vendor_id uuid; v_hide_from_vendor boolean;
begin
  if new.status is not distinct from old.status then return new; end if;
  v_hide_from_vendor := (new.payment_method = 'upi' and new.payment_status is distinct from 'paid');

  v_vendor_id := new.vendor_id;
  IF v_vendor_id IS NULL THEN
    SELECT vendor_id INTO v_vendor_id FROM public.order_items WHERE order_id = new.id AND vendor_id IS NOT NULL LIMIT 1;
  END IF;
  select user_id into vendor_user from public.vendors where id=v_vendor_id;

  if vendor_user is not null and new.status != 'preparing' and not v_hide_from_vendor
     -- the shop accepted its own website order: no need to tell it again
     and not (new.channel = 'website' and new.status = 'confirmed' and auth.uid() is not distinct from vendor_user) then
    perform public.notify_vendor_order_event(new.id, vendor_user);
  end if;
  if new.customer_id is not null and new.status::text <> 'pending' then
    perform public.notify_customer_order_event(new.id,
      case when new.table_name is not null and new.status::text in ('ready', 'delivered') then new.status::text || '_table'
           when new.fulfilment = 'pickup' and new.status::text in ('ready', 'delivered') then new.status::text || '_pickup'
           when new.delivery_by = 'vendor' and new.status::text in ('ready', 'out_for_delivery')
           then new.status::text || '_own' else new.status::text end);
  end if;
  return new;
end; $function$;

-- words for the table
CREATE OR REPLACE FUNCTION public.default_customer_notification(p_event text)
 RETURNS TABLE(title text, body text)
 LANGUAGE sql
 IMMUTABLE
AS $function$
  select t.title, t.body from (values
    ('confirmed',        'Order confirmed ✅',          'Your order {order_number} is confirmed. We are getting it ready.'),
    ('preparing',        'Preparing your order 👨‍🍳',   'Your order {order_number} is being prepared.'),
    ('ready',            'Order packed 📦',             'Your order {order_number} is packed and waiting for the delivery partner.'),
    ('out_for_delivery', 'On the way 🛵',               'Your order {order_number} is out for delivery. Keep your delivery OTP ready.'),
    ('delivered',        'Delivered 🎉',                'Your order {order_number} was delivered. Enjoy, and rate it in the app!'),
    ('cancelled',        'Order cancelled',             'Your order {order_number} was cancelled. Any amount paid will be refunded.'),
    ('rejected',         'Order could not be accepted', 'Sorry, your order {order_number} could not be accepted. Any amount paid will be refunded.'),
    ('partner_assigned', 'Delivery partner assigned 🧑', 'A delivery partner has been assigned to your order {order_number}.'),
    -- the shop delivers these orders itself
    ('ready_own',            'Order packed 📦', 'Your order {order_number} is packed. The shop will deliver it to you.'),
    ('ready_pickup',         'Ready to collect 🛍️', 'Your order {order_number} is ready. Collect it at the shop and show the OTP in your order.'),
    ('ready_table',          'Your food is ready 🍽️', 'Your order {order_number} is ready. It comes to your table now.'),
    ('delivered_table',      'Thank you 🙏',        'Your order {order_number} is complete. Please visit us again!'),
    ('delivered_pickup',     'Collected 🎉',        'You collected your order {order_number}. Enjoy!'),
    ('out_for_delivery_own', 'On the way 🛵',   'Your order {order_number} is on the way with the shop''s delivery person. Give them the delivery OTP shown in your order.')
  ) as t(event_key, title, body)
  where t.event_key = p_event;
$function$;

-- the table is in the alert (the vendor app rings loudly for titles that start with "New Order - Please Prepare")
CREATE OR REPLACE FUNCTION public.notify_vendor_website_order(p_order_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare o public.orders; v_user uuid;
begin
  select * into o from public.orders where id = p_order_id;
  if o.id is null or o.channel is distinct from 'website' or o.delivery_by is distinct from 'vendor' or o.status::text <> 'pending' then return; end if;
  -- not yet a real order: waiting for the UPI payment or for the advance
  if o.advance_state = 'awaiting' or (o.payment_method::text = 'upi' and o.payment_status::text is distinct from 'paid') then return; end if;
  select v.user_id into v_user from public.vendors v where v.id = o.vendor_id;
  if v_user is null or exists (select 1 from public.notifications n where n.user_id = v_user and n.data->>'event' = 'vendor_new_website_order' and n.data->>'order_id' = o.id::text) then return; end if;
  perform public.create_user_notification(v_user, 'vendor', 'New Order - Please Prepare (' || coalesce(o.table_name, 'your website') || ')',
    format(case when o.table_name is not null then 'Order #%s, Rs %s. The customer is at the table: accept it now.' else 'Order #%s from your website, Rs %s. Accept it within 15 minutes.' end,
           coalesce(o.order_number, left(o.id::text, 6)), trim_scale(round(o.total_amount, 2))),
    jsonb_build_object('type', 'new_order', 'event', 'vendor_new_website_order', 'order_id', o.id, 'status', o.status, 'city_id', o.city_id));
end $function$;

-- no "please confirm your order" WhatsApp to a customer who sits in the hotel
CREATE OR REPLACE FUNCTION public.wa_enqueue_order_confirm_request()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare t record; raw_phone text; ph text;
begin
  if not (new.status::text = 'pending' and new.payment_method::text = 'cash') or new.table_name is not null then return new; end if;
  select * into t from wa_notify_templates where key = 'order_confirm_request' and enabled;
  if not found then return new; end if;
  select a.phone into raw_phone from customer_addresses a where a.id = new.address_id;
  if raw_phone is null then select p.phone into raw_phone from profiles p where p.id = new.customer_id; end if;
  ph := wa_digits(raw_phone);
  if ph !~ '^91[6-9][0-9]{9}$' then return new; end if;
  insert into wa_outbox (kind, phone, template_key, params, order_id, run_after)
  values ('template', ph, 'order_confirm_request', '[]'::jsonb, new.id, now() + interval '45 seconds')
  on conflict do nothing;
  return new;
end $function$;

-- and no confirmation call
CREATE OR REPLACE FUNCTION public.enqueue_order_confirmation_call()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_enabled boolean; v_agent text; v_raw_phone text; v_phone text; v_name text;
begin
  select order_confirmation_enabled, order_confirmation_agent_id into v_enabled, v_agent
  from public.voice_automation_settings where id = true;
  if coalesce(v_enabled, false) is false then return new; end if;

  if not (tg_op = 'INSERT' and new.status::text = 'pending' and new.payment_method::text = 'cash') or new.table_name is not null then return new; end if;

  select a.phone into v_raw_phone from public.customer_addresses a where a.id = new.address_id;
  if v_raw_phone is null then select p.phone into v_raw_phone from public.profiles p where p.id = new.customer_id; end if;
  v_phone := public.normalize_in_phone(v_raw_phone);
  if v_phone is null then return new; end if;
  select coalesce(nullif(trim(full_name), ''), 'Customer') into v_name from public.profiles where id = new.customer_id;

  insert into public.voice_call_queue (kind, order_id, customer_id, customer_name, phone, agent_id, call_context, metadata)
  values ('order_confirmation', new.id, new.customer_id, v_name, v_phone, v_agent,
          public.build_voice_call_context(new.id, 'order_confirmation') || jsonb_build_object('customer_name', v_name),
          jsonb_build_object('call_type', 'order_confirmation', 'order_id', new.id, 'cod_auto_confirm', true))
  on conflict (order_id, kind) do nothing;
  return new;
end;
$function$;

-- and no "how was the delivery" call
CREATE OR REPLACE FUNCTION public.enqueue_delivery_feedback_call()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_enabled boolean; v_agent text; v_delay int;
  w record;
  v_phone text; v_name text; v_raw_phone text;
begin
  if new.status <> 'delivered' or old.status is not distinct from 'delivered' or new.table_name is not null then return new; end if;
  if exists (select 1 from public.voice_call_optouts where customer_id = new.customer_id) then return new; end if;

  select a.phone into v_raw_phone from public.customer_addresses a where a.id = new.address_id;
  if v_raw_phone is null then
    select p.phone into v_raw_phone from public.profiles p where p.id = new.customer_id;
  end if;
  v_phone := public.normalize_in_phone(v_raw_phone);
  if v_phone is null then return new; end if;
  select coalesce(nullif(trim(full_name), ''), 'Customer') into v_name from public.profiles where id = new.customer_id;

  select * into w from public.voice_automation_categories where kind = 'new_customer_welcome';
  if coalesce(w.enabled, false)
     and not exists (select 1 from public.orders x where x.customer_id = new.customer_id and x.status = 'delivered' and x.id <> new.id)
     and not exists (select 1 from public.voice_call_queue q where q.customer_id = new.customer_id and q.kind = 'new_customer_welcome') then
    insert into public.voice_call_queue (kind, order_id, customer_id, customer_name, phone, agent_id, call_context, metadata, not_before)
    values ('new_customer_welcome', new.id, new.customer_id, v_name, v_phone, w.agent_id,
            public.build_voice_call_context(new.id, 'new_customer_welcome') || jsonb_build_object('customer_name', v_name),
            jsonb_build_object('call_type', 'new_customer_welcome', 'order_id', new.id),
            public.voice_push_out_of_night(coalesce(new.delivered_at, now()) + make_interval(mins => w.delay_minutes)))
    on conflict (order_id, kind) do nothing;
    return new;
  end if;

  select delivery_feedback_enabled, delivery_feedback_agent_id, delivery_feedback_delay_minutes
    into v_enabled, v_agent, v_delay from public.voice_automation_settings where id = true;
  if coalesce(v_enabled, false) is false then return new; end if;

  insert into public.voice_call_queue (kind, order_id, customer_id, customer_name, phone, agent_id, call_context, metadata, not_before)
  values ('delivery_feedback', new.id, new.customer_id, v_name, v_phone, v_agent,
          public.build_voice_call_context(new.id, 'delivery_feedback') || jsonb_build_object('customer_name', v_name),
          jsonb_build_object('call_type', 'delivery_feedback', 'order_id', new.id),
          public.voice_push_out_of_night(coalesce(new.delivered_at, now()) + make_interval(mins => v_delay)))
  on conflict (order_id, kind) do nothing;
  return new;
end;
$function$;

-- staff see the table
CREATE OR REPLACE FUNCTION public.staff_list_orders()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare s public.vendor_staff := public.staff_need('orders');
begin
  return coalesce((select jsonb_agg(jsonb_build_object('id', o.id, 'order_number', o.order_number, 'status', o.status, 'channel', coalesce(o.channel, 'app'),
      'fulfilment', o.fulfilment, 'table', o.table_name, 'created_at', o.created_at, 'scheduled_for', o.scheduled_for, 'total', o.total_amount, 'payment_method', o.payment_method,
      'note', coalesce(o.cooking_instructions, o.notes),
      'items', (select jsonb_agg(jsonb_build_object('name', i.product_name, 'size', i.variant_label, 'quantity', i.quantity, 'note', i.custom_note) order by i.created_at)
                  from public.order_items i where i.order_id = o.id)) order by o.created_at desc)
    from (select * from public.orders x where x.vendor_id = s.vendor_id
            and (x.created_at >= date_trunc('day', now() at time zone 'Asia/Kolkata') at time zone 'Asia/Kolkata'
                 or x.status in ('pending', 'confirmed', 'preparing', 'ready'))
          order by x.created_at desc limit 150) o), '[]'::jsonb);
end $function$;

-- the table instead of an address
CREATE OR REPLACE FUNCTION public.vendor_order_contact(p_order_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare vid uuid := public.current_vendor_id(); o public.orders; a public.customer_addresses; pf public.profiles;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  select * into o from public.orders where id = p_order_id and vendor_id = vid;
  if o.id is null then raise exception 'Order not found'; end if;
  if o.delivery_by is distinct from 'vendor' then
    raise exception 'A Sndmart rider delivers this order, so the customer''s number is not shown.';
  end if;
  select * into a from public.customer_addresses where id = o.address_id;
  select * into pf from public.profiles where id = o.customer_id;
  return jsonb_build_object(
    'name', coalesce(nullif(a.recipient_name, ''), pf.full_name),
    'phone', coalesce(nullif(a.phone, ''), pf.phone),
    'address', a.address_line, 'landmark', a.landmark, 'lat', a.lat, 'lng', a.lng,
    'delivery_by', o.delivery_by, 'channel', o.channel, 'fulfilment', o.fulfilment, 'table', o.table_name);
end $function$;

-- the table on the bill
CREATE OR REPLACE FUNCTION public.website_bill_data(p_order_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare o public.orders; v public.vendors; tp public.vendor_tax_profiles; st public.vendor_storefronts; v_gst boolean; v_lines jsonb := '[]'::jsonb; l record;
        v_items numeric; v_share numeric; v_amount numeric; v_rate numeric; v_taxable numeric; v_tax numeric; v_sum_taxable numeric := 0; v_sum_tax numeric := 0; v_left numeric;
        a public.customer_addresses; v_n int := 0; v_count int;
begin
  select * into o from public.orders where id = p_order_id;
  if o.id is null then return null; end if;
  select * into v from public.vendors where id = o.vendor_id;
  select * into tp from public.vendor_tax_profiles where vendor_id = v.id;
  select * into st from public.vendor_storefronts where id = o.storefront_id;
  select * into a from public.customer_addresses where id = o.address_id;
  v_gst := tp.gstin is not null and st.id is not null and public.website_has_feature(st, 'gst_invoice');
  v_items := greatest(o.subtotal, 0.01);
  v_left := coalesce(o.discount_amount, 0);
  select count(*) into v_count from public.order_items where order_id = o.id;
  for l in select oi.*, coalesce(t.gst_rate, tp.default_gst_rate, 0) as rate, t.hsn from public.order_items oi left join public.vendor_product_tax t on t.product_id = oi.product_id
            where oi.order_id = o.id order by oi.product_name loop
    v_n := v_n + 1;
    -- the discount is spread by value; the last line takes what rounding left over
    v_share := case when v_n = v_count then v_left else round(coalesce(o.discount_amount, 0) * l.total_price / v_items, 2) end;
    v_left := v_left - v_share;
    v_amount := l.total_price - v_share;
    v_rate := case when v_gst then l.rate else 0 end;
    if v_gst and coalesce(tp.prices_include_tax, true) then
      v_taxable := round(v_amount * 100 / (100 + v_rate), 2); v_tax := v_amount - v_taxable;
    elsif v_gst then
      v_taxable := v_amount; v_tax := round(v_amount * v_rate / 100, 2);
    else v_taxable := v_amount; v_tax := 0; end if;
    v_sum_taxable := v_sum_taxable + v_taxable; v_sum_tax := v_sum_tax + v_tax;
    v_lines := v_lines || jsonb_build_object('name', l.product_name || case when coalesce(l.variant_label, '') <> '' then ' (' || l.variant_label || ')' else '' end,
      'hsn', case when v_gst then l.hsn end, 'qty', l.quantity, 'rate', l.unit_price, 'amount', l.total_price, 'discount', v_share,
      'taxable', v_taxable, 'gst_rate', v_rate, 'cgst', round(v_tax / 2, 2), 'sgst', v_tax - round(v_tax / 2, 2));
  end loop;
  if coalesce(o.delivery_fee, 0) > 0 then
    v_rate := case when v_gst then coalesce(tp.default_gst_rate, 0) else 0 end;
    if v_gst and coalesce(tp.prices_include_tax, true) then v_taxable := round(o.delivery_fee * 100 / (100 + v_rate), 2); v_tax := o.delivery_fee - v_taxable;
    elsif v_gst then v_taxable := o.delivery_fee; v_tax := round(o.delivery_fee * v_rate / 100, 2);
    else v_taxable := o.delivery_fee; v_tax := 0; end if;
    v_sum_taxable := v_sum_taxable + v_taxable; v_sum_tax := v_sum_tax + v_tax;
    v_lines := v_lines || jsonb_build_object('name', 'Delivery', 'qty', 1, 'rate', o.delivery_fee, 'amount', o.delivery_fee, 'discount', 0, 'taxable', v_taxable,
      'gst_rate', v_rate, 'cgst', round(v_tax / 2, 2), 'sgst', v_tax - round(v_tax / 2, 2));
  end if;
  return jsonb_build_object(
    'gst', v_gst, 'order_number', o.order_number, 'order_date', to_char(o.created_at at time zone 'Asia/Kolkata', 'YYYY-MM-DD'),
    'seller', jsonb_build_object('name', coalesce(nullif(tp.legal_name, ''), v.name), 'shop', v.name, 'address', coalesce(nullif(tp.bill_address, ''), v.address),
                                 'gstin', case when v_gst then tp.gstin end, 'state_code', case when v_gst then left(tp.gstin, 2) end),
    'buyer', jsonb_build_object('name', coalesce(nullif((select p.full_name from public.profiles p where p.id = o.customer_id), ''), a.recipient_name, 'Customer'),
                                'address', case when o.table_name is not null then o.table_name when o.fulfilment = 'pickup' then 'Pickup at the shop' else a.address_line end),
    'lines', v_lines, 'taxable', v_sum_taxable, 'cgst', round(v_sum_tax / 2, 2), 'sgst', v_sum_tax - round(v_sum_tax / 2, 2), 'tax', v_sum_tax,
    'prices_include_tax', coalesce(tp.prices_include_tax, true),
    'total', case when v_gst and not coalesce(tp.prices_include_tax, true) then v_sum_taxable + v_sum_tax else o.total_amount end,
    'payment', o.payment_method, 'paid', o.payment_status = 'paid');
end $function$;

-- table orders are counted on their own
CREATE OR REPLACE FUNCTION public.vendor_website_dashboard(p_days integer DEFAULT 30)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
    'discounts', coalesce((select sum(discount_amount) from del), 0),
    'pickup_orders', (select count(*) from del where fulfilment = 'pickup' and table_name is null),
    'table_orders', (select count(*) from del where table_name is not null),
    'table_sales', coalesce((select sum(subtotal) from del where table_name is not null), 0),
    'visitors', coalesce((select sum(n) from public.website_visits w where w.storefront_id = st.id and w.event = 'visitor' and w.day >= (since at time zone 'Asia/Kolkata')::date), 0),
    'visits', coalesce((select sum(n) from public.website_visits w where w.storefront_id = st.id and w.event = 'visit' and w.day >= (since at time zone 'Asia/Kolkata')::date), 0),
    'carts', coalesce((select sum(n) from public.website_visits w where w.storefront_id = st.id and w.event = 'cart' and w.day >= (since at time zone 'Asia/Kolkata')::date), 0),
    'checkouts', coalesce((select sum(n) from public.website_visits w where w.storefront_id = st.id and w.event = 'checkout' and w.day >= (since at time zone 'Asia/Kolkata')::date), 0),
    'placed', (select count(*) from o),
    'sources', coalesce((select jsonb_agg(jsonb_build_object('source', q.source, 'visitors', q.n) order by q.n desc) from (
        select w.source, sum(w.n) as n from public.website_visits w where w.storefront_id = st.id and w.event = 'visitor' and w.day >= (since at time zone 'Asia/Kolkata')::date group by 1) q), '[]'::jsonb),
    'wallet_balance', public.vendor_wallet_balance(vid),
    'accepting_orders', st.id is not null and public.storefront_closed_reason(st) is null,
    'closed_reason', case when st.id is not null then public.storefront_closed_reason(st) end
  ) into res;
  return res;
end $function$;

-- the plans can promise it
CREATE OR REPLACE FUNCTION public.website_feature_list()
 RETURNS TABLE(key text, label text, area text)
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO ''
AS $function$
  values
    ('website', 'Your own website and Sndmart subdomain', 'website'), ('templates', 'Designs, colours and fonts', 'website'),
    ('ai_basic', 'AI designer and writer (uses credits)', 'ai'), ('products', 'Products, sizes and stock', 'business'),
    ('orders', 'Orders, delivery and pickup', 'business'), ('table_ordering', 'QR ordering at the tables', 'business'), ('coupons', 'Coupons', 'marketing'),
    ('reviews', 'Customer reviews and ratings', 'customers'), ('wishlist', 'Wishlist', 'customers'),
    ('custom_domain', 'Your own domain', 'website'), ('hide_badge', 'Remove the "Made on Sndmart" badge', 'website'),
    ('ai_advanced', 'AI tools (product text, posts, tips)', 'ai'),
    ('ai_chatbot', 'AI answers customers'' questions', 'ai'),
    ('push_offers', 'Offer notifications to customers', 'marketing'), ('ai_photos', 'AI photo background', 'ai'),
    ('whatsapp_campaigns', 'WhatsApp offer campaign', 'marketing'),
    ('flash_sale', 'Flash sale', 'marketing'), ('bundle_offers', 'Buy X get Y offers', 'marketing'),
    ('loyalty', 'Loyalty points', 'marketing'), ('referral', 'Referral program', 'marketing'),
    ('saved_carts', 'Carts left behind', 'marketing'), ('marketing_analytics', 'Marketing report', 'reports'),
    ('gst_invoice', 'GST bill', 'business'), ('advanced_reports', 'Profit-loss and detailed reports', 'reports'),
    ('staff_accounts', 'Staff accounts and permissions', 'business'),
    ('export_data', 'Data export (Excel)', 'growth'), ('integrations', 'Connect other apps', 'growth'),
    ('api_access', 'API access', 'growth'), ('multi_branch', 'Many branches in one account', 'growth'), ('b2b_pricing', 'Wholesale and B2B rates', 'business')
$function$;

commit;
