-- Three separate order dashboards in the vendor app: orders at the tables (QR), orders of the vendor's own website, orders of the Sndmart app.
-- Each one shows, for any days: how much was paid by UPI, how much came in cash, and what is still to be paid.
-- Only reads orders: nothing in an order, a wallet or a commission changes. Rollback: rollbacks/20261231160000_vendor_order_dashboards_rollback.sql
begin;

-- One line per order of a vendor, with the money split exactly: amount = upi + cash + cash_due + upi_due. Cancelled orders count 0.
create or replace function public.vendor_dashboard_orders(p_vendor uuid, p_kind text, p_from timestamptz, p_to timestamptz)
returns table(id uuid, kind text, created_at timestamptz, status text, closed boolean, pay text, upi numeric, cash numeric, cash_due numeric, upi_due numeric, by_rider boolean, earning numeric)
language sql stable security definer set search_path to '' as $$
  with o as (
    select x.*, case when x.table_name is not null then 'table' when x.channel = 'website' then 'website' else 'app' end as k,
           x.status::text as s, x.payment_status::text as ps, x.payment_method::text = 'cash' as is_cash, x.status::text in ('cancelled', 'rejected') as shut,
           coalesce(case when x.advance_state = 'awaiting' then x.advance_total end, x.total_amount, 0) as bill
      from public.orders x
     where x.vendor_id = p_vendor and x.created_at >= p_from and x.created_at < p_to
       -- the same rule as the Orders tab: a new order that waits for the City Admin is not shown yet
       and (x.status::text <> 'pending' or (x.channel = 'website' and x.delivery_by = 'vendor'))
  ), m as (
    select o.*, case when o.shut or o.ps = 'refunded' then 0 when o.is_cash then case when o.advance_state = 'paid' then least(coalesce(o.advance_amount, 0), o.bill) else 0 end
                     when o.ps = 'paid' then o.bill else 0 end as m_upi,
           not o.shut and o.ps <> 'refunded' as counts
      from o
  ), n as (
    select m.*, case when m.counts and m.is_cash and (m.s = 'delivered' or m.ps = 'paid') then m.bill - m.m_upi else 0 end as m_cash,
           case when m.counts and m.is_cash and not (m.s = 'delivered' or m.ps = 'paid') then m.bill - m.m_upi else 0 end as m_cash_due,
           case when m.counts and not m.is_cash and m.ps <> 'paid' then m.bill else 0 end as m_upi_due
      from m
  )
  select n.id, n.k, n.created_at, n.s, n.shut,
         case when n.shut or n.ps = 'refunded' then
                case when n.ps = 'refunded' or n.advance_state = 'refunded' or exists (select 1 from public.payments p where p.order_id = n.id and p.status::text = 'refunded') then 'refunded'
                     when not n.is_cash and n.ps = 'paid' then 'paid_cancelled' when not n.is_cash then 'not_paid' else 'cancelled' end
              when n.m_upi_due > 0 then 'upi_due' when n.m_cash_due > 0 then 'cash_due' when n.m_cash > 0 then 'cash_paid' when n.m_upi > 0 then 'upi_paid' else 'nothing' end,
         n.m_upi, n.m_cash, n.m_cash_due, n.m_upi_due, n.delivery_by is distinct from 'vendor',
         -- what the vendor's wallet gets for the order (cash that the shop collected itself is part of it)
         greatest(coalesce(n.vendor_amount, coalesce(n.subtotal, 0) - coalesce(n.commission_amount, 0)), 0)
           + case when n.channel = 'website' then -coalesce(n.vendor_delivery_charge, 0) when n.delivery_by = 'vendor' then coalesce(n.delivery_fee, 0) else 0 end
    from n
   where p_kind is null or n.k = p_kind
$$;
revoke all on function public.vendor_dashboard_orders(uuid, text, timestamptz, timestamptz) from public, anon, authenticated;
grant execute on function public.vendor_dashboard_orders(uuid, text, timestamptz, timestamptz) to service_role;

-- The Home screen: today in one line per dashboard, and which dashboards this shop has.
create or replace function public.vendor_order_dashboards() returns jsonb
language plpgsql stable security definer set search_path to '' as $$
declare vid uuid := public.current_vendor_id(); v public.vendors; v_from timestamptz;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  select * into v from public.vendors where id = vid;
  v_from := (now() at time zone 'Asia/Kolkata')::date::timestamp at time zone 'Asia/Kolkata';
  return jsonb_build_object(
    'has_website', exists (select 1 from public.vendor_storefronts s where s.vendor_id = vid),
    'has_tables', public.website_tables_fit(v) or exists (select 1 from public.orders o where o.vendor_id = vid and o.table_name is not null),
    'today', (select jsonb_object_agg(k.kind, (
        select jsonb_build_object('orders', count(*) filter (where not d.closed), 'amount', coalesce(sum(d.upi + d.cash + d.cash_due + d.upi_due), 0), 'pending', coalesce(sum(d.cash_due + d.upi_due), 0))
          from public.vendor_dashboard_orders(vid, k.kind, v_from, v_from + interval '1 day') d))
      from unnest(array['table', 'website', 'app']) k(kind)));
end $$;

-- One dashboard for the chosen days (India time, by the day the order was placed).
create or replace function public.vendor_order_dashboard(p_kind text, p_from date, p_to date) returns jsonb
language plpgsql stable security definer set search_path to '' as $$
declare vid uuid := public.current_vendor_id(); v_from timestamptz; v_to timestamptz;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  if coalesce(p_kind, '') not in ('table', 'website', 'app') then raise exception 'Invalid dashboard'; end if;
  if p_from is null or p_to is null or p_to < p_from then raise exception 'Choose correct dates.'; end if;
  if p_to - p_from > 366 then raise exception 'Choose up to 1 year at a time.'; end if;
  v_from := p_from::timestamp at time zone 'Asia/Kolkata'; v_to := (p_to + 1)::timestamp at time zone 'Asia/Kolkata';
  return (
    with d as materialized (select * from public.vendor_dashboard_orders(vid, p_kind, v_from, v_to)),
    done as (select o.* from d join public.orders o on o.id = d.id where d.status = 'delivered')
    select jsonb_build_object(
      'kind', p_kind, 'from', p_from, 'to', p_to,
      'orders', count(*) filter (where not d.closed), 'delivered', count(*) filter (where d.status = 'delivered'),
      'open', count(*) filter (where not d.closed and d.status <> 'delivered'), 'cancelled', count(*) filter (where d.closed),
      'amount', coalesce(sum(d.upi + d.cash + d.cash_due + d.upi_due), 0),
      'upi', coalesce(sum(d.upi), 0), 'upi_orders', count(*) filter (where d.upi > 0),
      'cash', coalesce(sum(d.cash), 0), 'cash_orders', count(*) filter (where d.cash > 0), 'cash_rider', coalesce(sum(d.cash) filter (where d.by_rider), 0),
      'cash_due', coalesce(sum(d.cash_due), 0), 'cash_due_orders', count(*) filter (where d.cash_due > 0),
      'upi_due', coalesce(sum(d.upi_due), 0), 'upi_due_orders', count(*) filter (where d.upi_due > 0),
      'earning', coalesce(sum(d.earning) filter (where d.status = 'delivered'), 0),
      'commission', (select coalesce(sum(commission_amount), 0) from done), 'discounts', (select coalesce(sum(discount_amount), 0) from done),
      'delivery_fees', (select coalesce(sum(delivery_fee), 0) from done), 'delivery_charges', (select coalesce(sum(vendor_delivery_charge), 0) from done where channel = 'website'),
      'pickup_orders', (select count(*) from public.orders o join d x on x.id = o.id where not x.closed and o.fulfilment = 'pickup' and o.table_name is null),
      'customers', (select count(distinct o.customer_id) from public.orders o join d x on x.id = o.id where not x.closed),
      -- a part that the customers paid from their Sndmart wallet; the order totals are without it
      'wallet', (select coalesce(sum(o.wallet_used_amount), 0) from public.orders o join d x on x.id = o.id where not x.closed),
      'refunds', (select coalesce(sum(r.refund_amount), 0) from public.website_return_requests r join d x on x.id = r.order_id where r.status = 'refunded'),
      -- still to be paid from the 92 days before the first chosen day
      'earlier', (select jsonb_build_object('orders', count(*), 'amount', coalesce(sum(e.cash_due + e.upi_due), 0))
                    from public.vendor_dashboard_orders(vid, p_kind, v_from - interval '92 days', v_from) e where e.cash_due + e.upi_due > 0),
      'by_day', coalesce((select jsonb_agg(jsonb_build_object('day', g.day, 'orders', g.n, 'amount', g.amount, 'upi', g.upi, 'cash', g.cash, 'pending', g.pending) order by g.day) from (
          select (y.created_at at time zone 'Asia/Kolkata')::date as day, count(*) as n, sum(y.upi + y.cash + y.cash_due + y.upi_due) as amount, sum(y.upi) as upi, sum(y.cash) as cash,
                 sum(y.cash_due + y.upi_due) as pending from d y where not y.closed group by 1) g), '[]'::jsonb),
      'tables', case when p_kind = 'table' then coalesce((select jsonb_agg(jsonb_build_object('name', g.table_name, 'orders', g.n, 'amount', g.amount, 'pending', g.pending) order by g.amount desc, g.table_name) from (
          select o.table_name, count(*) as n, sum(y.upi + y.cash + y.cash_due + y.upi_due) as amount, sum(y.cash_due + y.upi_due) as pending
            from d y join public.orders o on o.id = y.id where not y.closed group by 1 order by 3 desc, 1 limit 60) g), '[]'::jsonb) else '[]'::jsonb end,
      'top_items', coalesce((select jsonb_agg(jsonb_build_object('name', g.product_name, 'qty', g.qty, 'amount', g.amount) order by g.amount desc, g.product_name) from (
          select i.product_name, sum(i.quantity) as qty, sum(i.total_price) as amount from public.order_items i join d y on y.id = i.order_id
           where not y.closed and i.item_status is distinct from 'rejected' group by 1 order by 3 desc, 1 limit 10) g), '[]'::jsonb))
    from d);
end $$;

-- The orders behind the numbers, newest first, 30 at a time, each with its full bill.
create or replace function public.vendor_order_dashboard_list(p_kind text, p_from date, p_to date, p_filter text default 'all', p_search text default null, p_offset integer default 0) returns jsonb
language plpgsql stable security definer set search_path to '' as $$
declare vid uuid := public.current_vendor_id(); v_from timestamptz; v_to timestamptz; q text := lower(left(btrim(coalesce(p_search, '')), 40)); f text := coalesce(p_filter, 'all'); v_rows jsonb;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  if coalesce(p_kind, '') not in ('table', 'website', 'app') then raise exception 'Invalid dashboard'; end if;
  if f not in ('all', 'pending', 'cash', 'upi', 'cancelled') then raise exception 'Invalid filter'; end if;
  if p_from is null or p_to is null or p_to < p_from then raise exception 'Choose correct dates.'; end if;
  if p_to - p_from > 366 then raise exception 'Choose up to 1 year at a time.'; end if;
  v_from := p_from::timestamp at time zone 'Asia/Kolkata'; v_to := (p_to + 1)::timestamp at time zone 'Asia/Kolkata';
  q := ltrim(q, '#');
  select coalesce(jsonb_agg(r.j order by r.at desc, r.id), '[]'::jsonb) into v_rows from (
    select d.id, d.created_at as at, jsonb_build_object(
        'id', o.id, 'number', o.order_number, 'at', o.created_at, 'status', d.status, 'pay', d.pay, 'upi', d.upi, 'cash', d.cash, 'cash_due', d.cash_due, 'upi_due', d.upi_due, 'rider', d.by_rider,
        'table', o.table_name, 'way', case when o.table_name is not null then 'table' when o.fulfilment = 'pickup' then 'pickup' when o.delivery_by = 'vendor' then 'own' else 'sndmart' end,
        'customer', coalesce(nullif(btrim(p.full_name), ''), 'Customer'),
        'subtotal', coalesce(o.subtotal, 0), 'discount', coalesce(o.discount_amount, 0), 'promo', coalesce(o.promo_discount, 0), 'wallet', coalesce(o.wallet_used_amount, 0), 'delivery_fee', coalesce(o.delivery_fee, 0), 'fees', coalesce(o.handling_fee, 0) + coalesce(o.platform_fee, 0),
        'total', coalesce(case when o.advance_state = 'awaiting' then o.advance_total end, o.total_amount, 0),
        'commission', coalesce(o.commission_amount, 0), 'delivery_charge', case when o.channel = 'website' then coalesce(o.vendor_delivery_charge, 0) else 0 end, 'earning', d.earning,
        'confirmed_at', o.confirmed_at, 'delivered_at', o.delivered_at, 'cancelled_at', o.cancelled_at, 'scheduled_for', o.scheduled_for,
        'paid_at', (select y.paid_at from public.payments y where y.order_id = o.id and d.upi > 0 order by y.paid_at desc nulls last limit 1),
        'payment_ref', case when p_kind <> 'app' then (select y.transaction_id from public.payments y where y.order_id = o.id and d.upi > 0 order by y.paid_at desc nulls last limit 1) end,
        'note', nullif(btrim(coalesce(o.cooking_instructions, o.notes, '')), ''),
        -- who closed the bill, or why the order was cancelled
        'last_step', case when o.table_name is not null or d.closed then (select left(h.note, 200) from public.order_status_history h where h.order_id = o.id and coalesce(h.note, '') not in ('', 'Order created', 'Automatic status event') order by h.created_at desc, h.id limit 1) end,
        'bill_no', case when o.channel = 'website' then (select i.invoice_no from public.website_invoices i where i.order_id = o.id) end,
        'refund', (select r.refund_amount from public.website_return_requests r where r.order_id = o.id and r.status = 'refunded' order by r.refunded_at desc nulls last limit 1),
        'items', coalesce((select jsonb_agg(jsonb_build_object('name', i.product_name, 'size', nullif(i.variant_label, ''), 'qty', i.quantity, 'price', i.unit_price, 'total', i.total_price,
                    'removed', coalesce(i.item_status = 'rejected', false)) order by i.created_at, i.product_name) from public.order_items i where i.order_id = o.id), '[]'::jsonb)) as j
      from public.vendor_dashboard_orders(vid, p_kind, v_from, v_to) d join public.orders o on o.id = d.id left join public.profiles p on p.id = o.customer_id
     where case f when 'pending' then d.cash_due + d.upi_due > 0 when 'cash' then d.cash > 0 when 'upi' then d.upi > 0 when 'cancelled' then d.closed else true end
       and (q = '' or position(q in lower(coalesce(o.order_number, ''))) > 0 or position(q in lower(coalesce(p.full_name, ''))) > 0 or position(q in lower(coalesce(o.table_name, ''))) > 0)
     order by d.created_at desc, d.id limit 31 offset greatest(coalesce(p_offset, 0), 0)) r;
  return jsonb_build_object('rows', case when jsonb_array_length(v_rows) > 30 then v_rows - 30 else v_rows end, 'more', jsonb_array_length(v_rows) > 30);
end $$;

revoke all on function public.vendor_order_dashboards(), public.vendor_order_dashboard(text, date, date), public.vendor_order_dashboard_list(text, date, date, text, text, integer) from public, anon;
grant execute on function public.vendor_order_dashboards(), public.vendor_order_dashboard(text, date, date), public.vendor_order_dashboard_list(text, date, date, text, text, integer) to authenticated, service_role;
commit;
