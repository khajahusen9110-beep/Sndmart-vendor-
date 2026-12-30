-- Automatic refunds: when an order that was paid online is cancelled or rejected, the money goes back to the customer's UPI or
-- bank account by itself (Razorpay), without anybody in the office.
--   1. order_refunds: one row for every payment that has to go back. A row is sent once, never twice.
--   2. A new order that is cancelled or rejected puts its payment in the list. Money that arrives after the cancel too. An item that the
--      shop cannot give also.
--   3. The server function order-refund sends the list to Razorpay every 2 minutes (only when there is something to send).
--   4. City Admin and Super Admin see every refund, can try again, and cannot pay the same refund twice by hand.
--   5. Limits for the sign-up of referral agents (server function agent-self-signup).
-- Only orders made after this file was run. Old orders are not touched. No price, commission or delivery rule changes.
-- Payments at the door (rider's QR) and orders that were already delivered wait for the admin's decision.
-- Stop everything: update public.app_settings set value = jsonb_set(value, '{on}', 'false') where key = 'order_auto_refund';
-- Rollback: rollbacks/20261231200000_order_refunds_rollback.sql
begin;

-- ---------------------------------------------------------------- 1. the list
create table if not exists public.order_refunds (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null references public.orders(id) on delete cascade,
  transaction_id uuid not null references public.payment_transactions(id) on delete cascade,
  kind text not null default 'cancel' check (kind in ('cancel', 'item')),
  -- check: not paid when it was cancelled, we ask Razorpay if money came later;  none: nothing was paid
  -- due: to be sent;  sending: being sent now;  sent: Razorpay has it;  refunded: finished
  -- failed: did not work, the admin must look;  manual: the admin decides;  by_hand: the admin paid it another way;  stopped: order opened again
  status text not null default 'due' check (status in ('check', 'none', 'due', 'sending', 'sent', 'refunded', 'failed', 'manual', 'by_hand', 'stopped')),
  amount_paise bigint not null check (amount_paise >= 0),
  razorpay_payment_id text,
  razorpay_refund_id text,
  note text,
  attempts int not null default 0,
  last_error text,
  next_try_at timestamptz not null default now(),
  claimed_at timestamptz,
  alerted_at timestamptz,
  sent_at timestamptz,
  refunded_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create unique index if not exists order_refunds_one_cancel on public.order_refunds(transaction_id, order_id) where kind = 'cancel';
create index if not exists order_refunds_order on public.order_refunds(order_id);
create index if not exists order_refunds_work on public.order_refunds(next_try_at) where status in ('check', 'due', 'sending', 'sent');
alter table public.order_refunds enable row level security;
revoke all on public.order_refunds from public, anon, authenticated;
grant select, insert, update, delete on public.order_refunds to service_role;

-- on: the switch;  from: orders made before this moment are never refunded by itself
insert into public.app_settings(key, value) values ('order_auto_refund', jsonb_build_object('on', true, 'from', now())) on conflict (key) do nothing;

create or replace function public.order_refund_covers(p_created_at timestamptz) returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce((select p_created_at >= (value->>'from')::timestamptz from public.app_settings where key = 'order_auto_refund'), false)
$$;

-- ---------------------------------------------------------------- 2. what goes into the list
/* The payments of a cancelled or rejected order. Can run again and again: a payment has one row. */
create or replace function public.order_refund_enqueue(p_order_id uuid, p_delivered boolean default false) returns integer
language plpgsql security definer set search_path = '' as $$
declare o public.orders; t record; v_paid boolean; v_paise bigint; v_pay text; v_status text; v_note text; n int := 0;
begin
  select * into o from public.orders where id = p_order_id;
  if o.id is null or o.status::text not in ('cancelled', 'rejected') or not public.order_refund_covers(o.created_at) then return 0; end if;
  if o.advance_state = 'forfeited' then return 0; end if; -- the customer cancelled too late and keeps no right to the advance
  for t in
    select x.* from public.payment_transactions x
     where x.provider = 'razorpay' and x.status in ('paid', 'captured', 'created', 'pending', 'failed')
       and (x.order_id = o.id
            -- one QR at the door for all shops of a trip: the payment is stored on the first order
            or (o.group_id is not null and x.order_id in (select g.id from public.orders g where g.group_id = o.group_id)
                and coalesce(x.raw_response->'group_order_ids', '[]'::jsonb) ? o.id::text))
     order by x.created_at
  loop
    v_paid := t.status in ('paid', 'captured');
    v_note := null;
    if not v_paid then
      -- never paid as far as we know: ask Razorpay later (the message about the payment can get lost)
      continue when t.provider_payment_id is null or t.provider_payment_id not like 'order\_%';
      v_status := 'check';
      v_paise := round(coalesce(t.amount, 0) * 100);
      v_pay := null;
    else
      v_pay := coalesce(t.raw_response->'payment'->>'id', case when t.provider_payment_id like 'pay\_%' then t.provider_payment_id end);
      if t.raw_response ? 'group_order_ids' then
        v_paise := round(coalesce(case when o.advance_state in ('paid', 'refunded') then o.cod_amount end, o.total_amount, 0) * 100);
      else
        v_paise := coalesce((t.raw_response->'payment'->>'amount')::bigint, (t.raw_response->>'amount')::bigint, round(coalesce(t.amount, 0) * 100)::bigint);
        -- items of this order whose money already goes back
        v_paise := greatest(v_paise - coalesce((select sum(r.amount_paise) from public.order_refunds r
                                                 where r.transaction_id = t.id and r.order_id = o.id and r.kind = 'item' and r.status <> 'stopped'), 0), 0);
      end if;
      if v_paise = 0 then continue; end if;
      v_status := 'due';
      if p_delivered or o.delivered_at is not null then v_status := 'manual'; v_note := 'The order was already delivered.';
      elsif t.method = 'upi_qr' then v_status := 'manual'; v_note := 'Paid at the door with the QR code.';
      elsif v_pay is null then v_status := 'manual'; v_note := 'The Razorpay payment number is missing.';
      elsif v_paise < 100 then v_status := 'manual'; v_note := 'Less than Rs 1 cannot be sent by Razorpay.';
      end if;
    end if;
    insert into public.order_refunds as r (order_id, transaction_id, kind, status, amount_paise, razorpay_payment_id, note, next_try_at)
    values (o.id, t.id, 'cancel', v_status, v_paise, v_pay, v_note, case when v_status = 'check' then now() + interval '10 minutes' else now() end)
    on conflict (transaction_id, order_id) where kind = 'cancel' do update
       set status = excluded.status, amount_paise = excluded.amount_paise, razorpay_payment_id = excluded.razorpay_payment_id, note = excluded.note,
           next_try_at = excluded.next_try_at, attempts = 0, last_error = null, alerted_at = null, updated_at = now()
     where r.status in ('check', 'none', 'stopped') and not (r.status in ('check', 'none') and excluded.status = 'check');
    if found then
      n := n + 1;
      if v_status = 'manual' and o.city_id is not null then
        update public.order_refunds set alerted_at = now() where transaction_id = t.id and order_id = o.id and kind = 'cancel';
        perform public.notify_city_admins(o.city_id, 'Refund: please decide',
          format('Order #%s was cancelled. Rs %s was paid online. %s Open the order to send the money back.', coalesce(o.order_number, ''), trim_scale(v_paise / 100.0), v_note),
          jsonb_build_object('type', 'order_refund', 'order_id', o.id));
      end if;
    end if;
  end loop;
  return n;
end $$;

/* The shop cannot give one item of a paid order. False: this order is not in the automatic system (old order, or not paid by Razorpay). */
create or replace function public.order_refund_item(p_order_id uuid, p_paise bigint, p_item text) returns boolean
language plpgsql security definer set search_path = '' as $$
declare o public.orders; t record;
begin
  select * into o from public.orders where id = p_order_id;
  if o.id is null or p_paise is null or p_paise < 100 or not public.order_refund_covers(o.created_at) then return false; end if;
  for t in
    select x.id, coalesce(x.raw_response->'payment'->>'id', case when x.provider_payment_id like 'pay\_%' then x.provider_payment_id end) as pay,
           coalesce((x.raw_response->'payment'->>'amount')::bigint, (x.raw_response->>'amount')::bigint, round(coalesce(x.amount, 0) * 100)::bigint)
           - coalesce((select sum(r.amount_paise) from public.order_refunds r where r.transaction_id = x.id and r.status not in ('stopped', 'none', 'check')), 0) as left_paise
      from public.payment_transactions x
     where x.order_id = o.id and x.provider = 'razorpay' and x.status in ('paid', 'captured') and x.method is distinct from 'upi_qr'
     order by x.created_at desc
  loop
    if t.pay is not null and t.left_paise >= p_paise then
      insert into public.order_refunds(order_id, transaction_id, kind, status, amount_paise, razorpay_payment_id, note)
      values (o.id, t.id, 'item', 'due', p_paise, t.pay, left(p_item, 120));
      return true;
    end if;
  end loop;
  return false;
end $$;

/* Replaces the old way, which put the money into a wallet that no app can spend. */
create or replace function public.on_order_cancelled_refund() returns trigger
language plpgsql security definer set search_path = '' as $$
declare v_was boolean := old.status::text in ('cancelled', 'rejected'); v_is boolean := new.status::text in ('cancelled', 'rejected');
begin
  if v_is and not v_was then
    perform public.order_refund_enqueue(new.id, old.status::text = 'delivered');
  elsif v_was and not v_is then
    if exists (select 1 from public.order_refunds where order_id = new.id and kind = 'cancel' and status in ('sending', 'sent', 'refunded')) then
      raise exception 'The payment of this order already went back to the customer, so the order cannot be opened again.';
    end if;
    update public.order_refunds set status = 'stopped', updated_at = now() where order_id = new.id and kind = 'cancel' and status in ('check', 'none', 'due', 'failed', 'manual');
  end if;
  return new;
end $$;

/* Money that arrives after the order was cancelled (the customer paid late). */
create or replace function public.trg_order_refund_late_payment() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.provider = 'razorpay' and new.status in ('paid', 'captured') and (tg_op = 'INSERT' or old.status is distinct from new.status)
     and exists (select 1 from public.orders where id = new.order_id and status::text in ('cancelled', 'rejected')) then
    perform public.order_refund_enqueue(new.order_id);
  end if;
  return new;
end $$;
drop trigger if exists trg_zz_order_refund_late_payment on public.payment_transactions;
create trigger trg_zz_order_refund_late_payment after insert or update on public.payment_transactions for each row execute function public.trg_order_refund_late_payment();

CREATE OR REPLACE FUNCTION public.vendor_reject_order_item(p_item_id uuid, p_reason text DEFAULT NULL::text, p_mark_unavailable boolean DEFAULT true)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare it public.order_items; o public.orders; v public.vendors; remaining int; old_sub numeric; new_sub numeric; ratio numeric;
        new_disc numeric; new_promo numeric; gross numeric; new_wallet numeric; new_total numeric; rate numeric; comm numeric;
        online_refund numeric := 0; wallet_refund numeric := 0; bank_refund numeric := 0; pu uuid; msg text; uid uuid := auth.uid(); cancelled boolean := false;
begin
  select * into it from public.order_items where id = p_item_id for update;
  if it.id is null then raise exception 'Item not found'; end if;
  select * into o from public.orders where id = it.order_id for update;
  select * into v from public.vendors where id = coalesce(it.vendor_id, o.vendor_id);
  if not (v.user_id = uid or public.is_super_admin() or public.is_city_admin_for(o.city_id)) then raise exception 'Not allowed'; end if;
  if o.status::text not in ('pending', 'confirmed', 'preparing') then raise exception 'This order can no longer be changed'; end if;
  if it.item_status = 'rejected' then
    return jsonb_build_object('order_id', o.id, 'already', true, 'new_total', o.total_amount);
  end if;
  perform set_config('sndmart.internal_checkout', 'true', true);

  update public.order_items set item_status = 'rejected', rejected_at = now(), reject_reason = nullif(trim(p_reason), '') where id = it.id;
  if p_mark_unavailable then
    if it.variant_id is not null then update public.product_variants set is_available = false where id = it.variant_id;
    else update public.products set is_available = false, updated_at = now() where id = it.product_id; end if;
  end if;

  select count(*) into remaining from public.order_items where order_id = o.id and item_status = 'active';
  select user_id into pu from public.delivery_partners where id = o.delivery_partner_id;

  if remaining = 0 then
    perform public.cancel_order(o.id, uid, 'vendor', coalesce(nullif(trim(p_reason), ''), 'All items are not available'), 0);
    cancelled := true;
    msg := format('Sorry, %s could not fulfil order %s: none of the items are available. The order is cancelled and any online payment goes back to your UPI or bank account.', coalesce(v.name, 'the store'), o.order_number);
    new_total := 0;
  else
    old_sub := coalesce(o.subtotal, 0);
    select coalesce(sum(total_price), 0) into new_sub from public.order_items where order_id = o.id and item_status = 'active';
    ratio := case when old_sub > 0 then new_sub / old_sub else 0 end;
    new_disc := round(coalesce(o.discount_amount, 0) * ratio, 2);
    new_promo := round(coalesce(o.promo_discount, 0) * ratio, 2);
    gross := new_sub - new_disc - new_promo + coalesce(o.delivery_fee, 0) + coalesce(o.handling_fee, 0) + coalesce(o.platform_fee, 0);
    new_wallet := least(coalesce(o.wallet_used_amount, 0), greatest(gross, 0));
    new_total := greatest(gross - new_wallet, 0);
    rate := case when old_sub > 0 then coalesce(o.commission_amount, 0) / old_sub else 0 end;
    comm := round(new_sub * rate, 2);
    if o.channel = 'website' then
      -- the shop pays its own coupon, commission is on the paid part, and the delivery fee is the shop's
      rate := case when old_sub - coalesce(o.discount_amount, 0) > 0 then coalesce(o.commission_amount, 0) / (old_sub - coalesce(o.discount_amount, 0)) else 0 end;
      comm := round((new_sub - new_disc) * rate, 2);
    end if;
    if o.payment_status::text = 'paid' then online_refund := greatest(coalesce(o.total_amount, 0) - new_total, 0); end if;
    wallet_refund := greatest(coalesce(o.wallet_used_amount, 0) - new_wallet, 0);
    update public.orders set subtotal = new_sub, discount_amount = new_disc, promo_discount = new_promo, wallet_used_amount = new_wallet,
           total_amount = new_total, commission_amount = comm, vendor_amount = new_sub - comm + case when o.channel = 'website' then coalesce(o.delivery_fee, 0) - new_disc else 0 end,
           item_refund_amount = coalesce(item_refund_amount, 0) + online_refund, updated_at = now()
     where id = o.id returning * into o;
    -- money paid online goes back to the UPI or bank account it came from
    if online_refund > 0 and public.order_refund_item(o.id, round(online_refund * 100)::bigint, it.product_name) then bank_refund := online_refund; end if;
    if online_refund + wallet_refund - bank_refund > 0 and o.customer_id is not null then
      insert into public.customer_wallet_transactions(customer_id, order_id, type, amount, reason)
      values (o.customer_id, o.id, 'credit', online_refund + wallet_refund - bank_refund, it.product_name || ' not available, order ' || coalesce(o.order_number, ''));
    end if;
    msg := format('%s is not available at %s. New total Rs %s%s.', it.product_name, coalesce(v.name, 'the store'), trim_scale(new_total),
                  case when bank_refund > 0 then ', Rs ' || trim_scale(bank_refund) || ' goes back to your UPI or bank account' else '' end
                  || case when online_refund + wallet_refund - bank_refund > 0 then ', Rs ' || trim_scale(online_refund + wallet_refund - bank_refund) || ' refunded to your wallet' else '' end);
  end if;

  perform public.log_order_event(o.id, 'item_rejected', 'vendor', uid, jsonb_build_object('item', it.product_name, 'reason', p_reason, 'new_total', new_total, 'cancelled', cancelled));
  if o.customer_id is not null then
    perform public.create_user_notification(o.customer_id, 'customer', case when cancelled then 'Order cancelled' else 'Item not available' end, msg,
      jsonb_build_object('type', 'order_item_rejected', 'order_id', o.id));
  end if;
  if pu is not null and not cancelled then
    perform public.create_user_notification(pu, 'delivery_partner', 'Order updated',
      format('Order #%s: %s removed. %s', o.order_number, it.product_name,
             case when o.payment_method::text = 'cash' then 'Collect Rs ' || trim_scale(case when o.advance_state = 'paid' then coalesce(o.cod_amount, 0) else new_total end) || ' from the customer.' else 'Paid online, nothing to collect.' end),
      jsonb_build_object('order_id', o.id, 'city_id', o.city_id, 'full_screen', 'false'));
  end if;
  return jsonb_build_object('order_id', o.id, 'cancelled', cancelled, 'new_total', new_total, 'new_subtotal', coalesce(new_sub, 0),
                            'refund', online_refund + wallet_refund, 'remaining_items', remaining);
end $function$;

CREATE OR REPLACE FUNCTION public.trg_advance_before_update()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare diff numeric;
begin
  if old.advance_state = 'awaiting' then
    if new.payment_status::text = 'paid' and old.payment_status::text <> 'paid' then
      new.advance_state := 'paid'; new.payment_method := 'cash'; new.payment_status := 'pending';
      new.total_amount := old.advance_total;
      new.cod_amount := greatest(old.advance_total - old.advance_amount, 0);
    elsif new.status::text in ('cancelled', 'rejected') and old.status::text not in ('cancelled', 'rejected') then
      new.advance_state := 'expired'; new.total_amount := old.advance_total;
    end if;
  elsif old.advance_state in ('paid', 'forfeited') then
    if new.payment_status::text = 'paid' then new.payment_status := 'pending'; end if;
    if new.payment_method::text = 'upi' then new.payment_method := 'cash'; end if;
    if new.advance_state = 'paid' and new.total_amount is distinct from old.total_amount then
      if new.total_amount < new.advance_amount then
        diff := new.advance_amount - new.total_amount;
        if diff > 0 and new.customer_id is not null and not public.order_refund_item(new.id, round(diff * 100)::bigint, 'Advance') then
          insert into public.customer_wallet_transactions(customer_id, order_id, type, amount, reason)
          values (new.customer_id, new.id, 'credit', diff, 'Advance returned: order ' || coalesce(new.order_number, '') || ' total went below the advance');
        end if;
        update public.payments set amount = new.total_amount where order_id = new.id and status::text = 'paid';
        new.advance_amount := new.total_amount; new.cod_amount := 0;
      else
        new.cod_amount := new.total_amount - new.advance_amount;
      end if;
    end if;
  end if;
  return new;
end $function$;

-- ---------------------------------------------------------------- 3. the server function order-refund
create or replace function public.order_refund_on() returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce((select value->>'on' = 'true' from public.app_settings where key = 'order_auto_refund'), false)
$$;

create or replace function public.order_refund_waiting() returns boolean
language sql stable security definer set search_path = '' as $$
  select public.order_refund_on() and exists (
    select 1 from public.order_refunds
     where status in ('check', 'due', 'sending', 'sent') and next_try_at <= now() and (status <> 'sending' or claimed_at < now() - interval '10 minutes'))
$$;

/* Gives out work. A row that is being sent is given out again only after 10 minutes (the function stopped in the middle);
   the function then first asks Razorpay whether the refund exists. */
create or replace function public.order_refund_claim(p_limit int default 10) returns table (
  id uuid, task text, amount_paise bigint, payment_id text, refund_id text, razorpay_order_id text, order_number text)
language plpgsql security definer set search_path = '' as $$
begin
  if not public.order_refund_on() then return; end if;
  return query
  with w as (
    select r.id, r.status from public.order_refunds r
     where r.status in ('check', 'due', 'sending', 'sent') and r.next_try_at <= now() and (r.status <> 'sending' or r.claimed_at < now() - interval '10 minutes')
     order by r.next_try_at limit least(greatest(coalesce(p_limit, 10), 1), 50) for update skip locked
  ), u as (
    update public.order_refunds r
       set status = case when w.status = 'due' then 'sending' else r.status end, claimed_at = now(), updated_at = now(),
           -- a check or a look at a sent refund: not again before 10 minutes
           next_try_at = case when w.status in ('check', 'sent') then now() + interval '10 minutes' else r.next_try_at end
      from w where r.id = w.id
    returning r.*, w.status as was
  )
  select u.id, case u.was when 'check' then 'check' when 'sent' then 'look' else 'send' end, u.amount_paise, u.razorpay_payment_id, u.razorpay_refund_id,
         case when u.was = 'check' then t.provider_payment_id end, o.order_number
    from u join public.payment_transactions t on t.id = u.transaction_id join public.orders o on o.id = u.order_id;
end $$;

/* Answer to 'check'. p_payment = the captured payment that Razorpay has for this order, or null when there is none. */
create or replace function public.order_refund_checked(p_id uuid, p_payment jsonb) returns text
language plpgsql security definer set search_path = '' as $$
declare r public.order_refunds;
begin
  select * into r from public.order_refunds where id = p_id for update;
  if r.id is null or r.status <> 'check' then return 'done_before'; end if;
  if p_payment is null or p_payment->>'id' is null then
    -- asked after 10 minutes, 2 hours and 1 day
    update public.order_refunds set attempts = attempts + 1, updated_at = now(),
           status = case when attempts >= 2 then 'none' else 'check' end,
           next_try_at = now() + case when attempts = 0 then interval '2 hours' else interval '1 day' end
     where id = r.id;
    return 'not_paid';
  end if;
  -- same as the message from Razorpay: the payment is stored, and the trigger puts it into the list
  update public.payment_transactions
     set status = 'paid', updated_at = now(), raw_response = coalesce(raw_response, '{}'::jsonb) || jsonb_build_object('payment', p_payment || '{"via":"refund_check"}'::jsonb)
   where id = r.transaction_id and status not in ('paid', 'captured');
  return 'paid';
end $$;

/* What the order shows after a refund was accepted by Razorpay (or fell back). */
create or replace function public.order_refund_show(p_order_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare o public.orders; v_open boolean; v_sent bigint;
begin
  select * into o from public.orders where id = p_order_id for update;
  if o.id is null or o.status::text not in ('cancelled', 'rejected') then return; end if;
  select coalesce(bool_or(status in ('due', 'sending', 'failed', 'manual')), false), coalesce(sum(amount_paise) filter (where status in ('sent', 'refunded')), 0)
    into v_open, v_sent from public.order_refunds where order_id = o.id;
  perform set_config('sndmart.internal_checkout', 'true', true);
  if v_open then
    if o.payment_status::text = 'refunded' then
      update public.orders set payment_status = case when o.advance_state = 'refunded' then 'pending' else 'paid' end::public.payment_status,
             advance_state = case when o.advance_state = 'refunded' then 'paid' else o.advance_state end, updated_at = now() where id = o.id;
    end if;
  elsif v_sent > 0 then
    update public.orders set payment_status = 'refunded', advance_state = case when o.advance_state in ('paid', 'expired') then 'refunded' else o.advance_state end, updated_at = now() where id = o.id;
    update public.payments set status = 'refunded' where order_id = o.id and status::text = 'paid';
  end if;
  update public.order_cancellations set refund_amount = v_sent / 100.0 where order_id = o.id;
end $$;

/* Razorpay has the refund. p_finished: Razorpay says it is processed. */
create or replace function public.order_refund_done(p_id uuid, p_refund_id text, p_finished boolean, p_paise bigint) returns text
language plpgsql security definer set search_path = '' as $$
declare r public.order_refunds; o public.orders; v_first boolean;
begin
  select * into r from public.order_refunds where id = p_id for update;
  if r.id is null or r.status not in ('sending', 'sent') then return 'not_open'; end if;
  if p_refund_id is null or p_paise is null or p_paise < 0 then raise exception 'Refund number and amount are needed'; end if;
  v_first := r.status = 'sending';
  update public.order_refunds
     set status = case when p_finished then 'refunded' else 'sent' end, razorpay_refund_id = p_refund_id, amount_paise = p_paise, last_error = null,
         sent_at = coalesce(sent_at, now()), refunded_at = case when p_finished then now() end, claimed_at = null,
         next_try_at = now() + interval '1 day', updated_at = now()
   where id = r.id;
  perform public.order_refund_show(r.order_id);
  if v_first then
    select * into o from public.orders where id = r.order_id;
    perform public.log_order_event(o.id, 'order_refund', 'system', null, jsonb_build_object('refund_id', p_refund_id, 'amount', p_paise / 100.0, 'kind', r.kind));
    if o.customer_id is not null then
      perform public.create_user_notification(o.customer_id, 'customer', 'Refund sent',
        format('Rs %s for order #%s goes back to the UPI or bank account you paid from. It usually takes 5 to 7 working days.', trim_scale(p_paise / 100.0), coalesce(o.order_number, '')),
        jsonb_build_object('type', 'order_refund', 'order_id', o.id));
    end if;
  elsif not p_finished and r.alerted_at is null and r.sent_at < now() - interval '10 days' then
    select * into o from public.orders where id = r.order_id;
    if o.city_id is not null then
      perform public.notify_city_admins(o.city_id, 'Refund takes long',
        format('Order #%s, Rs %s: Razorpay has the refund for more than 10 days (%s). Please ask Razorpay.', coalesce(o.order_number, ''), trim_scale(p_paise / 100.0), p_refund_id),
        jsonb_build_object('type', 'order_refund', 'order_id', o.id));
    end if;
    update public.order_refunds set alerted_at = now() where id = r.id;
  end if;
  return case when p_finished then 'refunded' else 'sent' end;
end $$;

/* It did not work this time. p_stop: trying again does not help, the admin must look. */
create or replace function public.order_refund_failed(p_id uuid, p_error text, p_stop boolean default false) returns text
language plpgsql security definer set search_path = '' as $$
declare r public.order_refunds; o public.orders; v_stop boolean; v_n int;
begin
  select * into r from public.order_refunds where id = p_id for update;
  if r.id is null or r.status not in ('sending', 'sent') then return 'not_open'; end if;
  v_n := r.attempts + 1;
  v_stop := coalesce(p_stop, false) or v_n >= 14; -- about 8 days of trying
  update public.order_refunds
     set status = case when v_stop then 'failed' else 'due' end, attempts = v_n, last_error = left(coalesce(p_error, 'Unknown error'), 300), claimed_at = null,
         -- Razorpay took it and gave it back: the next try is a new refund
         razorpay_refund_id = null, sent_at = null,
         next_try_at = now() + (array['5 minutes', '15 minutes', '1 hour', '3 hours', '6 hours', '12 hours', '1 day'])[least(v_n, 7)]::interval, updated_at = now()
   where id = r.id;
  if r.status = 'sent' then perform public.order_refund_show(r.order_id); end if;
  if v_stop or (r.alerted_at is null and (v_n >= 3 or p_error ilike '%balance%')) then
    select * into o from public.orders where id = r.order_id;
    if o.city_id is not null then
      perform public.notify_city_admins(o.city_id, case when v_stop then 'Refund not possible' else 'Refund is waiting' end,
        format('Order #%s, Rs %s: %s%s', coalesce(o.order_number, ''), trim_scale(r.amount_paise / 100.0), left(coalesce(p_error, 'Unknown error'), 200),
               case when v_stop then ' Please open the order.' when p_error ilike '%balance%' then ' Please add money in Razorpay. It is tried again by itself.' else ' It is tried again by itself.' end),
        jsonb_build_object('type', 'order_refund', 'order_id', o.id));
    end if;
    update public.order_refunds set alerted_at = now() where id = r.id;
  end if;
  return case when v_stop then 'failed' else 'due' end;
end $$;

-- ---------------------------------------------------------------- 4. admins
create or replace function public.order_refund_need_admin(p_order_id uuid) returns void
language plpgsql stable security definer set search_path = '' as $$
begin
  if not (public.is_super_admin() or public.is_city_admin_for((select city_id from public.orders where id = p_order_id))) then raise exception 'Admin access required'; end if;
end $$;

/* The admin paid it another way. Not possible while Razorpay is paying it. */
create or replace function public.order_refund_by_hand(p_order_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform 1 from public.order_refunds where order_id = p_order_id for update;
  if exists (select 1 from public.order_refunds where order_id = p_order_id and status = 'sending') then
    raise exception 'This refund is being sent by Razorpay right now. Please look again in a few minutes.';
  end if;
  if exists (select 1 from public.order_refunds where order_id = p_order_id and kind = 'cancel' and status in ('sent', 'refunded'))
     and not exists (select 1 from public.order_refunds where order_id = p_order_id and status in ('due', 'failed', 'manual')) then
    raise exception 'Razorpay already sent this refund to the customer. Do not pay it again.';
  end if;
  update public.order_refunds set status = 'by_hand', refunded_at = now(), updated_at = now() where order_id = p_order_id and status in ('check', 'due', 'failed', 'manual');
end $$;

create or replace function public.admin_order_refunds(p_order_id uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  perform public.order_refund_need_admin(p_order_id);
  return coalesce((select jsonb_agg(jsonb_build_object('id', r.id, 'kind', r.kind, 'status', r.status, 'amount', r.amount_paise / 100.0, 'refund_id', r.razorpay_refund_id,
                                   'payment_id', r.razorpay_payment_id, 'note', r.note, 'error', r.last_error, 'attempts', r.attempts, 'next_try_at', r.next_try_at,
                                   'sent_at', r.sent_at, 'refunded_at', r.refunded_at, 'created_at', r.created_at, 'paused', not public.order_refund_on()) order by r.created_at)
                     from public.order_refunds r where r.order_id = p_order_id and r.status not in ('check', 'none', 'stopped')), '[]'::jsonb);
end $$;

/* "Send refund now": after a failed try, or when the admin decides that a payment at the door goes back. */
create or replace function public.admin_send_order_refund(p_refund_id uuid) returns text
language plpgsql security definer set search_path = '' as $$
declare r public.order_refunds;
begin
  select * into r from public.order_refunds where id = p_refund_id for update;
  if r.id is null then raise exception 'Refund not found'; end if;
  perform public.order_refund_need_admin(r.order_id);
  if r.status not in ('due', 'failed', 'manual') then raise exception 'This refund is already on the way or finished.'; end if;
  if r.razorpay_payment_id is null or r.amount_paise < 100 then raise exception 'Razorpay cannot send this refund. Please pay it another way and press Mark Refunded.'; end if;
  update public.order_refunds set status = 'due', attempts = 0, next_try_at = now(), alerted_at = null, updated_at = now() where id = r.id;
  perform public.log_order_event(r.order_id, 'order_refund_asked', 'admin', auth.uid(), jsonb_build_object('amount', r.amount_paise / 100.0));
  return 'due';
end $$;

CREATE OR REPLACE FUNCTION public.admin_mark_order_refunded(p_order_id uuid)
 RETURNS orders
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare o public.orders;
begin
 if not is_super_admin() and not exists(select 1 from public.profiles p join public.orders x on x.city_id=p.city_id where p.id=auth.uid() and p.role='city_admin'::public.app_role and x.id=p_order_id and p.is_active=true) then raise exception 'Admin access required'; end if;
 perform public.order_refund_by_hand(p_order_id);
 update public.orders set payment_status='refunded'::public.payment_status,updated_at=now() where id=p_order_id and status in ('cancelled'::public.order_status,'rejected'::public.order_status) returning * into o;
 if o.id is null then raise exception 'Eligible order not found'; end if;
 return o;
end; $function$;

CREATE OR REPLACE FUNCTION public.mark_order_refunded(p_order_id uuid, p_transaction_id uuid DEFAULT NULL::uuid, p_refund_amount numeric DEFAULT NULL::numeric)
 RETURNS payments
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare o public.orders; p public.payments; amount numeric;
begin
 select * into o from public.orders where id=p_order_id for update;
 if o.id is null or not (is_super_admin() or is_city_admin_for(o.city_id)) then raise exception 'Admin access required'; end if;
 if o.status not in ('cancelled'::public.order_status,'rejected'::public.order_status) then raise exception 'Order is not cancelled or rejected'; end if;
 if o.payment_status<>'paid'::public.payment_status then raise exception 'Order is not paid'; end if;
 amount:=coalesce(p_refund_amount,o.total_amount);
 if amount<0 or amount>o.total_amount then raise exception 'Invalid refund amount'; end if;
 perform public.order_refund_by_hand(o.id);
 insert into public.payments(order_id,method,status,amount,transaction_id,provider,paid_at) values(o.id,o.payment_method,'refunded'::public.payment_status,amount,p_transaction_id,null,null) on conflict(order_id) do update set status='refunded'::public.payment_status,amount=excluded.amount,transaction_id=coalesce(excluded.transaction_id,public.payments.transaction_id);
 update public.orders set payment_status='refunded'::public.payment_status,updated_at=now() where id=o.id;
 select * into p from public.payments where order_id=o.id;
 return p;
end; $function$;

-- ---------------------------------------------------------------- 5. limits for agent sign-ups
insert into public.api_guard_config(endpoint, enabled, per_subject_cooldown_seconds, per_subject_hourly, per_subject_daily, global_hourly, global_daily, alert_hourly_threshold, est_cost_paise, blocked_message, note)
values ('agent_signup', true, 0, 20, 60, 150, 600, 60, 0, 'Too many sign-ups right now. Please try again later.', 'Referral agents who sign up themselves (account and welcome mail). Subject = client IP.')
on conflict (endpoint) do nothing;

-- ---------------------------------------------------------------- 6. every 2 minutes, only when there is work
select cron.schedule('order-refund-sweep', '1-59/2 * * * *', $cron$
 select net.http_post(url := 'https://zennmoughfhennwgecgo.supabase.co/functions/v1/order-refund',
                      headers := public.internal_push_headers(), body := '{"action":"sweep"}'::jsonb, timeout_milliseconds := 60000)
 where /* only when there is work */ public.order_refund_waiting()$cron$);

-- ---------------------------------------------------------------- 7. who may call what
do $$
declare f record;
begin
  for f in select p.oid::regprocedure as sig, p.proname from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname in (
      'order_refund_covers', 'order_refund_enqueue', 'order_refund_item', 'on_order_cancelled_refund', 'trg_order_refund_late_payment', 'order_refund_on', 'order_refund_waiting',
      'order_refund_claim', 'order_refund_checked', 'order_refund_show', 'order_refund_done', 'order_refund_failed', 'order_refund_need_admin', 'order_refund_by_hand',
      'admin_order_refunds', 'admin_send_order_refund', 'admin_mark_order_refunded', 'mark_order_refunded') loop
    execute format('revoke all on function %s from public, anon, authenticated', f.sig);
    execute format('grant execute on function %s to service_role', f.sig);
    if f.proname in ('admin_order_refunds', 'admin_send_order_refund', 'admin_mark_order_refunded', 'mark_order_refunded') then execute format('grant execute on function %s to authenticated', f.sig); end if;
  end loop;
end $$;

notify pgrst, 'reload schema';
commit;
