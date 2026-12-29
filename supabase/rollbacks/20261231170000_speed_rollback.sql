-- Takes 20261231170000_speed.sql back: the menu, the wallet and the dashboard list as before, and the timer jobs call their server function every time again.
-- No order, price or money is touched. A website and a vendor app that were made for the faster functions need them: go back to the older versions first.
begin;
drop function if exists public.staff_orders_live(text), public.vendor_pulse(text), public.vendor_orders_stamp(uuid), public.staff_tables_live(text), public.vendor_tables_live(text), public.website_tables_stamp(public.vendor_storefronts);
drop function if exists public.storefront_open(text), public.storefront_menu_items(uuid, uuid[], integer, text), public.storefront_menu(uuid, integer, integer, text), public.website_design_picks(jsonb);
drop function if exists public.vendor_order_dashboard_list(text, date, date, text, text, timestamptz, uuid);
drop index if exists public.orders_table_fake;

CREATE OR REPLACE FUNCTION public.get_storefront_menu(p_storefront_id uuid, p_preview_token text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare st public.vendor_storefronts; v public.vendors; res jsonb;
begin
  select * into st from public.vendor_storefronts where id = p_storefront_id
     and (status in ('live', 'paused') or (status = 'draft' and p_preview_token is not null and preview_token = p_preview_token));
  if st.id is null then return '[]'::jsonb; end if;
  select * into v from public.vendors where id = st.vendor_id;
  with items as (
    select p.*, public.website_unit_price(st, p, null::public.product_variants) as web_price,
           coalesce((select jsonb_agg(jsonb_build_object('id', pv.id, 'label', pv.label, 'price', wp.price) order by pv.price)
                       from public.product_variants pv
                       cross join lateral (select public.website_unit_price(st, p, pv) as price) wp
                      where pv.product_id = p.id and pv.is_active and pv.is_available and wp.price is not null), '[]'::jsonb) as variants,
           exists (select 1 from public.product_variants pv where pv.product_id = p.id and pv.is_active and pv.is_available) as has_variants,
           public.website_stock_limit(v, p, exists (select 1 from public.product_variants pv where pv.product_id = p.id and pv.is_active)) as stock_left
      from public.products p
     where p.vendor_id = st.vendor_id and p.is_active and p.is_available
       and (p.category_id is null or not (p.category_id = any (st.hidden_category_ids)))
       and (public.website_item_problem(p) is null or coalesce(st.whatsapp_phone, st.contact_phone) is not null)
  ), sellable as (
    select i.*, pd.photos, pd.specs from items i left join public.product_details pd on pd.product_id = i.id
     where i.needs_quote or (i.has_variants and jsonb_array_length(i.variants) > 0) or (not i.has_variants and i.web_price is not null)
  )
  select coalesce(jsonb_agg(cat order by cat_pos, cat_sort, cat_name), '[]'::jsonb) into res from (
    select coalesce(array_position(st.category_order, c.id), 100000) cat_pos, coalesce(c.sort_order, 9999) cat_sort, coalesce(c.name, 'Menu') cat_name,
           jsonb_build_object('category_id', c.id, 'category', coalesce(c.name, 'Menu'),
             'items', jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name, 'description', s.description, 'image_url', s.image_url,
                                                   'is_veg', s.is_veg, 'food_type', s.food_type, 'price', case when not coalesce(s.needs_quote, false) then s.web_price end, 'variants', case when coalesce(s.needs_quote, false) then '[]'::jsonb else s.variants end,
                                                   'mrp', case when s.mrp > coalesce(s.web_price, 0) and not coalesce(s.needs_quote, false) then s.mrp end,
                                                   'ask_price', coalesce(s.needs_quote, false), 'offer', s.is_featured,
                                                   'photos', case when cardinality(s.photos) > 0 then to_jsonb(s.photos) end, 'specs', case when jsonb_array_length(s.specs) > 0 then s.specs end,
                                                   'lead_hours', case when coalesce(s.is_customizable, false) then coalesce(s.custom_lead_hours, 0) else 0 end,
                                                   'unit', nullif(trim(s.unit), ''), 'brand', case when lower(trim(s.brand)) <> 'sndmart' then nullif(trim(s.brand), '') end,
                                                   'min_qty', greatest(coalesce(s.min_order_qty, 1), 1),
                                                   'sold_out', coalesce(s.stock_left < greatest(coalesce(s.min_order_qty, 1), 1), false),
                                                   'max_qty', least(s.stock_left, 50),
                                                   'custom', case when coalesce(s.is_customizable, false) and (coalesce(s.custom_allow_note, false) or coalesce(s.custom_allow_photo, false)) then
                                                     jsonb_build_object('note_label', coalesce(nullif(trim(s.custom_note_label), ''), 'Message'),
                                                                        'note', coalesce(s.custom_allow_note, false), 'photo', coalesce(s.custom_allow_photo, false),
                                                                        'required', coalesce(s.custom_required, false),
                                                                        'extra_charge', coalesce(s.custom_extra_charge, 0)) end)
                                order by coalesce(s.stock_left < greatest(coalesce(s.min_order_qty, 1), 1), false), s.name)) cat
      from sellable s left join public.categories c on c.id = s.category_id
     group by c.id, c.sort_order, c.name
  ) q;
  return res;
end $function$
;

CREATE OR REPLACE FUNCTION public.get_my_vendor_wallet()
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select jsonb_build_object(
    'vendor_id', v.id,
    'balance', public.vendor_wallet_balance(v.id),
    'rules', public.vendor_withdrawal_rules(v.id),
    'transactions', coalesce((select jsonb_agg(to_jsonb(t) order by t.created_at desc) from public.vendor_wallet_transactions t where t.vendor_id = v.id), '[]'::jsonb))
  from public.vendors v where v.user_id = auth.uid();
$function$
;

drop function if exists public.website_menu_store(uuid, text), public.website_menu_build(public.vendor_storefronts, integer, integer, uuid[], integer, uuid[]);

CREATE OR REPLACE FUNCTION public.vendor_order_dashboard_list(p_kind text, p_from date, p_to date, p_filter text DEFAULT 'all'::text, p_search text DEFAULT NULL::text, p_offset integer DEFAULT 0)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
end $function$
;
revoke all on function public.vendor_order_dashboard_list(text, date, date, text, text, integer) from public, anon;
grant execute on function public.vendor_order_dashboard_list(text, date, date, text, text, integer) to authenticated, service_role;

do $$ declare j record; begin
  for j in select c.jobname, c.schedule, c.command from cron.job c where c.jobname in ('wa-outbox-dispatch', 'partner-cash-sweep', 'helper-payments-sweep') and position('/* only when there is work */' in c.command) > 0 loop
    perform cron.schedule(j.jobname, j.schedule, rtrim(split_part(j.command, 'where /* only when there is work */', 1), E' \n'));
  end loop;
end $$;
commit;
