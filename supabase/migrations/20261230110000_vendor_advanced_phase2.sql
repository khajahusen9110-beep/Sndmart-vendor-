-- Vendor advanced features, phase 2: business tools.
--   1. Bills: every delivered website order has a bill; with a GSTIN (Pro plan) it is a GST tax invoice with its own number.
--   2. Sales report for every vendor (app and website orders); profit and loss with the vendor's own cost prices (Pro).
--   3. Low stock list and an alert when an item runs low.
--   4. Returns and refunds: the customer asks within 48 hours of delivery, the vendor decides and records how it refunded.
--   5. Customer notes and tags (CRM) for the vendor's website customers.
--   6. Export of orders, customers and products (Pro).
-- Needs 20261230100000_vendor_advanced_phase1.sql. Safe to run twice. Undo: rollbacks/20261230110000_vendor_advanced_phase2_rollback.sql
begin;

-- ---------------------------------------------------------------- 1. bills and GST
create table if not exists public.vendor_tax_profiles (
  vendor_id uuid primary key references public.vendors(id) on delete cascade,
  gstin text check (gstin is null or gstin ~ '^[0-9]{2}[A-Z]{5}[0-9]{4}[A-Z][1-9A-Z]Z[0-9A-Z]$'),
  legal_name text check (char_length(legal_name) <= 120),
  bill_address text check (char_length(bill_address) <= 300),
  -- the website prices already have the GST inside them (the usual way in shops)
  prices_include_tax boolean not null default true,
  default_gst_rate numeric(4, 2) not null default 5 check (default_gst_rate in (0, 0.25, 3, 5, 12, 18, 28)),
  invoice_prefix text not null default 'INV' check (invoice_prefix ~ '^[A-Z0-9]{1,6}$'),
  updated_at timestamptz not null default now()
);
comment on table public.vendor_tax_profiles is 'A vendor''s GST number and bill details for its own website orders.';
alter table public.vendor_tax_profiles enable row level security;
revoke all on public.vendor_tax_profiles from anon, authenticated;

create table if not exists public.vendor_product_tax (
  product_id uuid primary key references public.products(id) on delete cascade,
  hsn text check (hsn is null or hsn ~ '^[0-9]{4,8}$'),
  gst_rate numeric(4, 2) check (gst_rate is null or gst_rate in (0, 0.25, 3, 5, 12, 18, 28)),
  -- what the vendor pays for one piece / pack, for the profit report
  cost_price numeric(10, 2) check (cost_price is null or cost_price >= 0),
  updated_at timestamptz not null default now()
);
alter table public.vendor_product_tax enable row level security;
revoke all on public.vendor_product_tax from anon, authenticated;

create table if not exists public.website_invoices (
  order_id uuid primary key references public.orders(id) on delete cascade,
  vendor_id uuid not null references public.vendors(id) on delete cascade,
  -- INV/2026-27/0001: numbers run per vendor and per financial year (April to March), without gaps
  invoice_no text not null,
  fy text not null,
  seq integer not null,
  gst boolean not null,
  data jsonb not null,
  issued_at timestamptz not null default now(),
  unique (vendor_id, fy, seq)
);
alter table public.website_invoices enable row level security;
revoke all on public.website_invoices from anon, authenticated;

create or replace function public.website_fy(p_at timestamptz)
returns text language sql immutable set search_path to '' as $$
  select case when extract(month from p_at at time zone 'Asia/Kolkata') >= 4
              then to_char(p_at at time zone 'Asia/Kolkata', 'YYYY') || '-' || to_char((p_at at time zone 'Asia/Kolkata') + interval '1 year', 'YY')
              else to_char((p_at at time zone 'Asia/Kolkata') - interval '1 year', 'YYYY') || '-' || to_char(p_at at time zone 'Asia/Kolkata', 'YY') end
$$;
revoke all on function public.website_fy(timestamptz) from public, anon;
grant execute on function public.website_fy(timestamptz) to authenticated, service_role;

-- the bill of one order, worked out from the order itself (lines, the order's discount spread over the lines, delivery)
create or replace function public.website_bill_data(p_order_id uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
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
                                'address', case when o.fulfilment = 'pickup' then 'Pickup at the shop' else a.address_line end),
    'lines', v_lines, 'taxable', v_sum_taxable, 'cgst', round(v_sum_tax / 2, 2), 'sgst', v_sum_tax - round(v_sum_tax / 2, 2), 'tax', v_sum_tax,
    'prices_include_tax', coalesce(tp.prices_include_tax, true),
    'total', case when v_gst and not coalesce(tp.prices_include_tax, true) then v_sum_taxable + v_sum_tax else o.total_amount end,
    'payment', o.payment_method, 'paid', o.payment_status = 'paid');
end $$;
revoke all on function public.website_bill_data(uuid) from public, anon, authenticated;

-- delivered website order: its bill gets a number (once). The snapshot keeps the bill as it was, also if prices change later.
create or replace function public.website_issue_invoice(p_order_id uuid)
returns public.website_invoices language plpgsql security definer set search_path to '' as $$
declare o public.orders; inv public.website_invoices; v_fy text; v_seq int; tp public.vendor_tax_profiles; d jsonb;
begin
  select * into inv from public.website_invoices where order_id = p_order_id;
  if inv.order_id is not null then return inv; end if;
  select * into o from public.orders where id = p_order_id;
  if o.id is null or o.channel is distinct from 'website' or o.status <> 'delivered' then return null; end if;
  perform pg_advisory_xact_lock(hashtext('website_invoice:' || o.vendor_id::text));
  select * into inv from public.website_invoices where order_id = p_order_id;
  if inv.order_id is not null then return inv; end if;
  select * into tp from public.vendor_tax_profiles where vendor_id = o.vendor_id;
  v_fy := public.website_fy(coalesce(o.delivered_at, now()));
  select coalesce(max(seq), 0) + 1 into v_seq from public.website_invoices where vendor_id = o.vendor_id and fy = v_fy;
  d := public.website_bill_data(o.id);
  insert into public.website_invoices(order_id, vendor_id, invoice_no, fy, seq, gst, data)
  values (o.id, o.vendor_id, format('%s/%s/%s', coalesce(tp.invoice_prefix, 'INV'), v_fy, lpad(v_seq::text, 4, '0')), v_fy, v_seq, (d->>'gst')::boolean, d)
  returning * into inv;
  return inv;
end $$;
revoke all on function public.website_issue_invoice(uuid) from public, anon, authenticated;

create or replace function public.trg_website_invoice()
returns trigger language plpgsql security definer set search_path to '' as $$
begin
  if new.status = 'delivered' and old.status is distinct from 'delivered' then perform public.website_issue_invoice(new.id); end if;
  return new;
end $$;
revoke all on function public.trg_website_invoice() from public, anon, authenticated;
drop trigger if exists trg_website_invoice on public.orders;
create trigger trg_website_invoice after update of status on public.orders for each row when (new.channel = 'website') execute function public.trg_website_invoice();

create or replace function public.website_invoice_json(inv public.website_invoices)
returns jsonb language sql stable security definer set search_path to '' as $$
  select inv.data || jsonb_build_object('invoice_no', inv.invoice_no, 'issued_on', to_char(inv.issued_at at time zone 'Asia/Kolkata', 'YYYY-MM-DD'))
$$;
revoke all on function public.website_invoice_json(public.website_invoices) from public, anon, authenticated;

-- the customer's bill of its own delivered website order
create or replace function public.customer_get_bill(p_order_id uuid)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare o public.orders; inv public.website_invoices;
begin
  if auth.uid() is null then raise exception 'Please sign in.'; end if;
  select * into o from public.orders where id = p_order_id and customer_id = auth.uid();
  if o.id is null or o.channel is distinct from 'website' then raise exception 'Order not found'; end if;
  if o.status <> 'delivered' then raise exception 'The bill is ready once the order is delivered.'; end if;
  inv := public.website_issue_invoice(o.id);
  return public.website_invoice_json(inv);
end $$;
revoke all on function public.customer_get_bill(uuid) from public, anon;
grant execute on function public.customer_get_bill(uuid) to authenticated;

create or replace function public.vendor_get_bill(p_order_id uuid)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare vid uuid := public.current_vendor_id(); o public.orders; inv public.website_invoices;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  select * into o from public.orders where id = p_order_id and vendor_id = vid;
  if o.id is null or o.channel is distinct from 'website' then raise exception 'Bill sirf website orders ka banta hai.'; end if;
  if o.status <> 'delivered' then raise exception 'Bill order deliver hone ke baad banta hai.'; end if;
  inv := public.website_issue_invoice(o.id);
  return public.website_invoice_json(inv);
end $$;
revoke all on function public.vendor_get_bill(uuid) from public, anon, authenticated;
grant execute on function public.vendor_get_bill(uuid) to authenticated;

create or replace function public.vendor_get_tax_profile()
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare vid uuid := public.current_vendor_id(); st public.vendor_storefronts;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  select * into st from public.vendor_storefronts where vendor_id = vid;
  return jsonb_build_object(
    'profile', (select to_jsonb(t) - 'vendor_id' - 'updated_at' from public.vendor_tax_profiles t where t.vendor_id = vid),
    'gst_allowed', st.id is not null and public.website_has_feature(st, 'gst_invoice'),
    'reports_allowed', st.id is not null and public.website_has_feature(st, 'advanced_reports'),
    'needs_plan', coalesce(public.website_feature_tier_name('gst_invoice'), 'Pro'),
    'rates', jsonb_build_array(0, 0.25, 3, 5, 12, 18, 28),
    'products', coalesce((select jsonb_agg(jsonb_build_object('id', p.id, 'name', p.name, 'price', p.price, 'hsn', t.hsn, 'gst_rate', t.gst_rate, 'cost_price', t.cost_price) order by p.name)
                            from public.products p left join public.vendor_product_tax t on t.product_id = p.id where p.vendor_id = vid and p.is_active), '[]'::jsonb),
    'bills', coalesce((select jsonb_agg(jsonb_build_object('order_id', i.order_id, 'invoice_no', i.invoice_no, 'gst', i.gst, 'total', i.data->'total', 'on', to_char(i.issued_at at time zone 'Asia/Kolkata', 'YYYY-MM-DD')) order by i.issued_at desc)
                         from (select * from public.website_invoices x where x.vendor_id = vid order by x.issued_at desc limit 50) i), '[]'::jsonb));
end $$;
revoke all on function public.vendor_get_tax_profile() from public, anon, authenticated;
grant execute on function public.vendor_get_tax_profile() to authenticated;

create or replace function public.vendor_save_tax_profile(p jsonb)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare vid uuid := public.current_vendor_id(); st public.vendor_storefronts; v_gstin text := nullif(upper(regexp_replace(coalesce(p->>'gstin', ''), '\s', '', 'g')), '');
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  select * into st from public.vendor_storefronts where vendor_id = vid;
  if v_gstin is not null and not (st.id is not null and public.website_has_feature(st, 'gst_invoice')) then
    raise exception 'GST bill % plan mein hai. Website > Plan se plan lein.', coalesce(public.website_feature_tier_name('gst_invoice'), 'Pro');
  end if;
  insert into public.vendor_tax_profiles(vendor_id) values (vid) on conflict do nothing;
  update public.vendor_tax_profiles set
    gstin = case when p ? 'gstin' then v_gstin else gstin end,
    legal_name = case when p ? 'legal_name' then nullif(btrim(p->>'legal_name'), '') else legal_name end,
    bill_address = case when p ? 'bill_address' then nullif(btrim(p->>'bill_address'), '') else bill_address end,
    prices_include_tax = coalesce((p->>'prices_include_tax')::boolean, prices_include_tax),
    default_gst_rate = coalesce((p->>'default_gst_rate')::numeric, default_gst_rate),
    invoice_prefix = coalesce(nullif(upper(btrim(p->>'invoice_prefix')), ''), invoice_prefix),
    updated_at = now()
   where vendor_id = vid;
  if jsonb_typeof(p->'products') = 'array' then
    insert into public.vendor_product_tax(product_id, hsn, gst_rate, cost_price)
    select pr.id, nullif(btrim(x->>'hsn'), ''), (nullif(x->>'gst_rate', ''))::numeric, (nullif(x->>'cost_price', ''))::numeric
      from jsonb_array_elements(p->'products') x join public.products pr on pr.id = (x->>'id')::uuid and pr.vendor_id = vid
    on conflict (product_id) do update set hsn = excluded.hsn, gst_rate = excluded.gst_rate, cost_price = excluded.cost_price, updated_at = now();
  end if;
  return public.vendor_get_tax_profile();
exception
  when check_violation then raise exception 'Check karein: GSTIN 15 akshar (jaise 29ABCDE1234F1Z5), GST 0, 3, 5, 12, 18 ya 28%%, HSN 4 se 8 ank, bill ka prefix 1 se 6 akshar.';
  when invalid_text_representation or numeric_value_out_of_range then raise exception 'Number sahi daalein.';
end $$;
revoke all on function public.vendor_save_tax_profile(jsonb) from public, anon, authenticated;
grant execute on function public.vendor_save_tax_profile(jsonb) to authenticated;

-- ---------------------------------------------------------------- 2. sales report and profit
-- p_channel: all, app or website. At most 92 days. Profit only with the advanced reports of the plan.
create or replace function public.vendor_sales_report(p_from date, p_to date, p_channel text default 'all')
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare vid uuid := public.current_vendor_id(); st public.vendor_storefronts; v_from timestamptz; v_to timestamptz; v_pl boolean;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  if p_from is null or p_to is null or p_to < p_from then raise exception 'Tareekh sahi chunein.'; end if;
  if p_to - p_from > 92 then raise exception 'Ek baar mein 3 mahine tak ki report.'; end if;
  if coalesce(p_channel, 'all') not in ('all', 'app', 'website') then raise exception 'Invalid channel'; end if;
  select * into st from public.vendor_storefronts where vendor_id = vid;
  v_pl := st.id is not null and public.website_has_feature(st, 'advanced_reports');
  v_from := p_from::timestamp at time zone 'Asia/Kolkata'; v_to := (p_to + 1)::timestamp at time zone 'Asia/Kolkata';
  return (
    with o as (
      select x.* from public.orders x
       where x.vendor_id = vid and x.created_at >= v_from and x.created_at < v_to
         and (coalesce(p_channel, 'all') = 'all' or (p_channel = 'website' and x.channel = 'website') or (p_channel = 'app' and x.channel is distinct from 'website'))
    ), d as (select * from o where o.status = 'delivered'),
    items as (
      select oi.product_id, oi.product_name, sum(oi.quantity) as qty, sum(oi.total_price) as revenue, sum(oi.quantity * t.cost_price) as cost,
             bool_and(t.cost_price is not null) as all_costed
        from public.order_items oi join d on d.id = oi.order_id left join public.vendor_product_tax t on t.product_id = oi.product_id
       group by oi.product_id, oi.product_name
    )
    select jsonb_build_object(
      'from', p_from, 'to', p_to, 'channel', coalesce(p_channel, 'all'),
      'orders', (select count(*) from d), 'cancelled', (select count(*) from o where o.status in ('cancelled', 'rejected')),
      'open', (select count(*) from o where o.status not in ('delivered', 'cancelled', 'rejected')),
      'items_sales', (select coalesce(sum(subtotal), 0) from d), 'discounts', (select coalesce(sum(discount_amount), 0) from d),
      'commission', (select coalesce(sum(commission_amount), 0) from d), 'delivery_fees', (select coalesce(sum(delivery_fee), 0) from d),
      'earning', (select coalesce(sum(vendor_amount), 0) from d),
      'average_order', (select coalesce(round(avg(subtotal), 2), 0) from d),
      'payments', (select jsonb_build_object('upi', count(*) filter (where payment_method::text = 'upi'), 'cash', count(*) filter (where payment_method::text = 'cash')) from d),
      'by_day', coalesce((select jsonb_agg(jsonb_build_object('day', x.day, 'orders', x.n, 'sales', x.s) order by x.day) from (
                   select to_char(created_at at time zone 'Asia/Kolkata', 'YYYY-MM-DD') as day, count(*) as n, sum(subtotal) as s from d group by 1) x), '[]'::jsonb),
      'top_items', coalesce((select jsonb_agg(jsonb_build_object('name', i.product_name, 'qty', i.qty, 'revenue', i.revenue) order by i.revenue desc)
                                from (select * from items order by revenue desc limit 10) i), '[]'::jsonb),
      'profit', case when v_pl then jsonb_build_object(
          'cost', (select coalesce(sum(cost), 0) from items),
          'items_without_cost', (select count(*) from items where not all_costed),
          'gross_profit', (select coalesce(sum(vendor_amount), 0) from d) - (select coalesce(sum(cost), 0) from items),
          'own_delivery_charges', (select coalesce(sum(vendor_delivery_charge), 0) from d where channel = 'website')) end,
      'profit_allowed', v_pl)
  );
end $$;
revoke all on function public.vendor_sales_report(date, date, text) from public, anon, authenticated;
grant execute on function public.vendor_sales_report(date, date, text) to authenticated;

-- ---------------------------------------------------------------- 3. low stock
create or replace function public.vendor_low_stock()
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare vid uuid := public.current_vendor_id();
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', p.id, 'name', p.name, 'stock', coalesce(p.stock_qty, p.stock_quantity), 'alert_at', p.low_stock_threshold) order by coalesce(p.stock_qty, p.stock_quantity))
                     from public.products p
                    where p.vendor_id = vid and p.is_active and p.low_stock_threshold is not null and p.low_stock_threshold > 0
                      and coalesce(p.stock_qty, p.stock_quantity, 0) <= p.low_stock_threshold
                      -- stock is counted only for shops, and not for items sold in sizes (the same rule as the website)
                      and public.website_vendor_kind((select v from public.vendors v where v.id = vid)) = 'shop'
                      and not exists (select 1 from public.product_variants pv where pv.product_id = p.id and pv.is_active)), '[]'::jsonb);
end $$;
revoke all on function public.vendor_low_stock() from public, anon, authenticated;
grant execute on function public.vendor_low_stock() to authenticated;

create or replace function public.vendor_set_stock_alerts(p jsonb)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare vid uuid := public.current_vendor_id();
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  if jsonb_typeof(p) <> 'array' then raise exception 'Invalid list'; end if;
  -- 0 = no alert for this item
  update public.products pr set low_stock_threshold = coalesce((x->>'alert_at')::numeric, 0)
    from jsonb_array_elements(p) x where pr.id = (x->>'id')::uuid and pr.vendor_id = vid and coalesce((x->>'alert_at')::numeric, 0) between 0 and 100000;
  return public.vendor_low_stock();
exception when invalid_text_representation or numeric_value_out_of_range then raise exception 'Number sahi daalein.';
end $$;
revoke all on function public.vendor_set_stock_alerts(jsonb) from public, anon, authenticated;
grant execute on function public.vendor_set_stock_alerts(jsonb) to authenticated;

-- an item goes down to its alert level: the vendor is told once a day per item
create or replace function public.trg_vendor_low_stock_alert()
returns trigger language plpgsql security definer set search_path to '' as $$
declare v_now numeric := coalesce(new.stock_qty, new.stock_quantity); v_before numeric := coalesce(old.stock_qty, old.stock_quantity); v_user uuid;
begin
  if new.low_stock_threshold is null or new.low_stock_threshold <= 0 or v_now is null then return new; end if;
  if public.website_vendor_kind((select v from public.vendors v where v.id = new.vendor_id)) is distinct from 'shop' then return new; end if;
  if v_now <= new.low_stock_threshold and (v_before is null or v_before > new.low_stock_threshold) then
    select user_id into v_user from public.vendors where id = new.vendor_id;
    if v_user is not null and not exists (select 1 from public.notifications n where n.user_id = v_user and n.data->>'type' = 'low_stock'
                                            and n.data->>'product_id' = new.id::text and n.created_at > now() - interval '1 day') then
      perform public.create_user_notification(v_user, 'vendor', 'Stock kam hai: ' || left(new.name, 60),
        format('Sirf %s bache hain. Naya stock daalein.', trim_scale(v_now)), jsonb_build_object('type', 'low_stock', 'product_id', new.id));
    end if;
  end if;
  return new;
end $$;
revoke all on function public.trg_vendor_low_stock_alert() from public, anon, authenticated;
drop trigger if exists trg_vendor_low_stock_alert on public.products;
create trigger trg_vendor_low_stock_alert after update of stock_qty, stock_quantity, low_stock_threshold on public.products
  for each row execute function public.trg_vendor_low_stock_alert();

-- ---------------------------------------------------------------- 4. returns and refunds
create table if not exists public.website_return_requests (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null unique references public.orders(id) on delete cascade,
  vendor_id uuid not null references public.vendors(id) on delete cascade,
  customer_id uuid not null,
  kind text not null check (kind in ('return', 'refund', 'replace')),
  reason text not null check (char_length(reason) between 5 and 500),
  photo_path text check (photo_path is null or photo_path ~ '^[A-Za-z0-9/_.-]{38,120}$'),
  status text not null default 'requested' check (status in ('requested', 'approved', 'rejected', 'refunded')),
  vendor_note text check (char_length(vendor_note) <= 300),
  refund_amount numeric(10, 2) check (refund_amount is null or refund_amount >= 0),
  -- how the vendor gave the money back: it is the vendor's to do, Sndmart only keeps the record
  refund_method text check (refund_method is null or refund_method in ('upi', 'cash', 'replaced', 'points')),
  created_at timestamptz not null default now(),
  decided_at timestamptz,
  refunded_at timestamptz
);
alter table public.website_return_requests enable row level security;
revoke all on public.website_return_requests from anon, authenticated;

create or replace function public.website_return_json(r public.website_return_requests)
returns jsonb language sql stable security definer set search_path to '' as $$
  select jsonb_build_object('id', r.id, 'order_id', r.order_id, 'kind', r.kind, 'reason', r.reason, 'status', r.status, 'vendor_note', r.vendor_note,
                            'refund_amount', r.refund_amount, 'refund_method', r.refund_method, 'has_photo', r.photo_path is not null,
                            'on', to_char(r.created_at at time zone 'Asia/Kolkata', 'YYYY-MM-DD HH24:MI'))
$$;
revoke all on function public.website_return_json(public.website_return_requests) from public, anon, authenticated;

create or replace function public.customer_request_return(p_order_id uuid, p_kind text, p_reason text, p_photo_path text default null)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare o public.orders; r public.website_return_requests; v_user uuid; v_photo text := nullif(btrim(coalesce(p_photo_path, '')), '');
begin
  if auth.uid() is null then raise exception 'Please sign in.'; end if;
  select * into o from public.orders where id = p_order_id and customer_id = auth.uid();
  if o.id is null or o.channel is distinct from 'website' then raise exception 'Order not found'; end if;
  if o.status <> 'delivered' then raise exception 'You can ask for a return once the order is delivered.'; end if;
  if coalesce(o.delivered_at, o.updated_at) < now() - interval '48 hours' then raise exception 'Returns can be asked within 48 hours of delivery. Please call the shop.'; end if;
  if p_kind not in ('return', 'refund', 'replace') then raise exception 'Please choose return, refund or replacement.'; end if;
  if char_length(btrim(coalesce(p_reason, ''))) < 5 then raise exception 'Please write what went wrong.'; end if;
  if v_photo is not null and (left(v_photo, 37) is distinct from auth.uid()::text || '/' or v_photo like '%..%') then raise exception 'Invalid photo'; end if;
  insert into public.website_return_requests(order_id, vendor_id, customer_id, kind, reason, photo_path)
  values (o.id, o.vendor_id, auth.uid(), p_kind, left(btrim(p_reason), 500), v_photo) returning * into r;
  select user_id into v_user from public.vendors where id = o.vendor_id;
  if v_user is not null then
    perform public.create_user_notification(v_user, 'vendor', 'Website order: ' || case p_kind when 'return' then 'return' when 'refund' then 'refund' else 'replacement' end || ' request',
      format('Order #%s: %s', o.order_number, left(btrim(p_reason), 120)), jsonb_build_object('type', 'website_return', 'order_id', o.id, 'request_id', r.id));
  end if;
  return public.website_return_json(r);
exception when unique_violation then raise exception 'You have already asked about this order. The shop will reply on the order page.';
end $$;
revoke all on function public.customer_request_return(uuid, text, text, text) from public, anon;
grant execute on function public.customer_request_return(uuid, text, text, text) to authenticated;

create or replace function public.customer_get_return(p_order_id uuid)
returns jsonb language sql stable security definer set search_path to '' as $$
  select public.website_return_json(r) from public.website_return_requests r where r.order_id = p_order_id and r.customer_id = auth.uid()
$$;
revoke all on function public.customer_get_return(uuid) from public, anon;
grant execute on function public.customer_get_return(uuid) to authenticated;

create or replace function public.vendor_list_returns()
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare vid uuid := public.current_vendor_id();
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  return coalesce((select jsonb_agg(public.website_return_json(r) || jsonb_build_object('order_number', o.order_number, 'order_total', o.total_amount,
                                    'payment', o.payment_method, 'customer', public.website_public_name(r.customer_id), 'photo_path', r.photo_path)
                                    order by (r.status = 'requested') desc, r.created_at desc)
                     from (select * from public.website_return_requests x where x.vendor_id = vid order by x.created_at desc limit 100) r
                     join public.orders o on o.id = r.order_id), '[]'::jsonb);
end $$;
revoke all on function public.vendor_list_returns() from public, anon, authenticated;
grant execute on function public.vendor_list_returns() to authenticated;

-- approve or reject; then, once the vendor has given the money back itself, it records how
create or replace function public.vendor_decide_return(p_id uuid, p_action text, p_amount numeric default null, p_method text default null, p_note text default null)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare vid uuid := public.current_vendor_id(); r public.website_return_requests; o public.orders;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  select * into r from public.website_return_requests where id = p_id and vendor_id = vid for update;
  if r.id is null then raise exception 'Request nahi mili.'; end if;
  select * into o from public.orders where id = r.order_id;
  if p_action = 'approve' and r.status = 'requested' then
    update public.website_return_requests set status = 'approved', decided_at = now(), vendor_note = nullif(btrim(coalesce(p_note, '')), '') where id = r.id returning * into r;
  elsif p_action = 'reject' and r.status = 'requested' then
    if char_length(btrim(coalesce(p_note, ''))) < 5 then raise exception 'Customer ko wajah likhein (kam se kam 5 akshar).'; end if;
    update public.website_return_requests set status = 'rejected', decided_at = now(), vendor_note = btrim(p_note) where id = r.id returning * into r;
  elsif p_action = 'refunded' and r.status in ('requested', 'approved') then
    if p_method is null or p_method not in ('upi', 'cash', 'replaced', 'points') then raise exception 'Kaise wapas diya: UPI, cash, naya saamaan ya points.'; end if;
    if coalesce(p_amount, 0) < 0 or coalesce(p_amount, 0) > o.total_amount then raise exception 'Rakam 0 se order ki rakam (Rs %) tak.', trim_scale(o.total_amount); end if;
    update public.website_return_requests set status = 'refunded', refund_amount = coalesce(p_amount, 0), refund_method = p_method, refunded_at = now(),
           decided_at = coalesce(decided_at, now()), vendor_note = coalesce(nullif(btrim(coalesce(p_note, '')), ''), vendor_note) where id = r.id returning * into r;
    -- points as refund: one point per rupee's worth at the shop's point value
    if p_method = 'points' and coalesce(p_amount, 0) > 0 and o.storefront_id is not null then
      insert into public.website_loyalty_ledger(storefront_id, customer_id, order_id, kind, points, note)
      values (o.storefront_id, r.customer_id, o.id, 'adjust', ceil(p_amount / (public.website_marketing_of(o.storefront_id)).point_value)::int, 'Refund as points')
      on conflict do nothing;
    end if;
  else raise exception 'Ye ab nahi ho sakta (request: %).', r.status;
  end if;
  perform public.create_user_notification(r.customer_id, 'customer', format('Order #%s: %s', o.order_number,
      case r.status when 'approved' then 'request accepted' when 'rejected' then 'request declined' else 'refund done' end),
    coalesce(r.vendor_note, case r.status when 'refunded' then format('Rs %s returned (%s).', trim_scale(r.refund_amount), r.refund_method) else 'See the order page.' end),
    jsonb_build_object('type', 'website_return', 'order_id', o.id));
  return public.vendor_list_returns();
end $$;
revoke all on function public.vendor_decide_return(uuid, text, numeric, text, text) from public, anon, authenticated;
grant execute on function public.vendor_decide_return(uuid, text, numeric, text, text) to authenticated;

-- ---------------------------------------------------------------- 5. customer notes and tags
create table if not exists public.vendor_customer_notes (
  vendor_id uuid not null references public.vendors(id) on delete cascade,
  customer_id uuid not null,
  tags text[] not null default '{}' check (cardinality(tags) <= 10),
  note text check (char_length(note) <= 500),
  updated_at timestamptz not null default now(),
  primary key (vendor_id, customer_id)
);
alter table public.vendor_customer_notes enable row level security;
revoke all on public.vendor_customer_notes from anon, authenticated;

create or replace function public.vendor_list_customer_notes()
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare vid uuid := public.current_vendor_id();
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  return coalesce((select jsonb_object_agg(n.customer_id, jsonb_build_object('tags', to_jsonb(n.tags), 'note', n.note)) from public.vendor_customer_notes n where n.vendor_id = vid), '{}'::jsonb);
end $$;
revoke all on function public.vendor_list_customer_notes() from public, anon, authenticated;
grant execute on function public.vendor_list_customer_notes() to authenticated;

create or replace function public.vendor_save_customer_note(p_customer_id uuid, p_tags text[], p_note text)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare vid uuid := public.current_vendor_id(); v_tags text[];
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  if not exists (select 1 from public.orders o where o.vendor_id = vid and o.customer_id = p_customer_id and o.channel = 'website') then raise exception 'Customer nahi mila.'; end if;
  select coalesce(array_agg(distinct left(btrim(t), 20)) filter (where btrim(t) <> ''), '{}') into v_tags from unnest(coalesce(p_tags, '{}')) t;
  if cardinality(v_tags) > 10 then raise exception '10 tag tak.'; end if;
  insert into public.vendor_customer_notes(vendor_id, customer_id, tags, note) values (vid, p_customer_id, v_tags, nullif(btrim(coalesce(p_note, '')), ''))
  on conflict (vendor_id, customer_id) do update set tags = excluded.tags, note = excluded.note, updated_at = now();
  return public.vendor_list_customer_notes();
exception when check_violation then raise exception 'Note 500 akshar tak.';
end $$;
revoke all on function public.vendor_save_customer_note(uuid, text[], text) from public, anon, authenticated;
grant execute on function public.vendor_save_customer_note(uuid, text[], text) to authenticated;

-- ---------------------------------------------------------------- 6. export (rows for a CSV file made by the app)
create or replace function public.vendor_export(p_kind text, p_from date default null, p_to date default null)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare vid uuid := public.current_vendor_id(); st public.vendor_storefronts; v_from timestamptz; v_to timestamptz;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  select * into st from public.vendor_storefronts where vendor_id = vid;
  if not (st.id is not null and public.website_has_feature(st, 'export_data')) then
    raise exception 'Data export % plan mein hai. Website > Plan se plan lein.', coalesce(public.website_feature_tier_name('export_data'), 'Pro');
  end if;
  v_from := coalesce(p_from, current_date - 30)::timestamp at time zone 'Asia/Kolkata';
  v_to := (coalesce(p_to, current_date) + 1)::timestamp at time zone 'Asia/Kolkata';
  if v_to - v_from > interval '367 days' then raise exception 'Ek baar mein 1 saal tak.'; end if;
  if p_kind = 'orders' then
    return coalesce((select jsonb_agg(jsonb_build_object('order', o.order_number, 'date', to_char(o.created_at at time zone 'Asia/Kolkata', 'YYYY-MM-DD HH24:MI'),
             'channel', coalesce(o.channel, 'app'), 'status', o.status, 'payment', o.payment_method, 'items', o.subtotal, 'discount', o.discount_amount,
             'delivery_fee', o.delivery_fee, 'total', o.total_amount, 'commission', o.commission_amount, 'your_amount', o.vendor_amount,
             'bill', (select i.invoice_no from public.website_invoices i where i.order_id = o.id)) order by o.created_at)
      from public.orders o where o.vendor_id = vid and o.created_at >= v_from and o.created_at < v_to), '[]'::jsonb);
  elsif p_kind = 'products' then
    return coalesce((select jsonb_agg(jsonb_build_object('name', p.name, 'price', p.price, 'mrp', p.mrp, 'unit', p.unit, 'stock', coalesce(p.stock_qty, p.stock_quantity),
             'active', p.is_active and p.is_available, 'hsn', t.hsn, 'gst_rate', t.gst_rate, 'cost_price', t.cost_price) order by p.name)
      from public.products p left join public.vendor_product_tax t on t.product_id = p.id where p.vendor_id = vid), '[]'::jsonb);
  elsif p_kind = 'customers' then
    -- the same numbers the Customers tab shows (only for orders the vendor delivers itself)
    return coalesce((select jsonb_agg(c - 'customer_id' || jsonb_build_object('tags', coalesce(to_jsonb(n.tags), '[]'::jsonb), 'note', n.note))
      from jsonb_array_elements(public.vendor_get_website_customers(500)) c
      left join public.vendor_customer_notes n on n.vendor_id = vid and n.customer_id = (c->>'customer_id')::uuid), '[]'::jsonb);
  end if;
  raise exception 'Invalid export';
end $$;
revoke all on function public.vendor_export(text, date, date) from public, anon, authenticated;
grant execute on function public.vendor_export(text, date, date) to authenticated;

commit;
