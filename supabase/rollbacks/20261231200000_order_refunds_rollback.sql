-- Undo of 20261231200000_order_refunds.sql: back to the old way (an admin sends every refund by hand).
-- The list of refunds is deleted. Look first if something is still open:
--   select status, count(*), sum(amount_paise) / 100.0 as rupees from public.order_refunds group by status;
begin;
select cron.unschedule('order-refund-sweep') where exists (select 1 from cron.job where jobname = 'order-refund-sweep');
drop trigger if exists trg_zz_order_refund_late_payment on public.payment_transactions;
CREATE OR REPLACE FUNCTION public.on_order_cancelled_refund()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_paid_amount numeric; v_refund numeric;
begin
  if new.status::text in ('cancelled', 'rejected') and old.status::text not in ('cancelled', 'rejected') then
    if new.advance_state = 'forfeited' then return new; end if;
    select amount into v_paid_amount from public.payments where order_id = new.id and status::text = 'paid' order by paid_at desc nulls last limit 1;
    v_refund := coalesce(v_paid_amount, 0) - coalesce(new.item_refund_amount, 0);
    if v_paid_amount is not null and v_paid_amount > 0 and new.customer_id is not null then
      if v_refund > 0 then
        insert into public.customer_wallet_transactions(customer_id, order_id, type, amount, reason)
        values (new.customer_id, new.id, 'credit', v_refund, 'Refund for cancelled order ' || coalesce(new.order_number, new.id::text));
      end if;
      update public.payments set status = 'refunded' where order_id = new.id and status::text = 'paid';
      if new.advance_state = 'paid' then
        perform set_config('sndmart.internal_checkout', 'true', true);
        update public.orders set advance_state = 'refunded' where id = new.id;
      end if;
    end if;
  end if;
  return new;
end $function$;

CREATE OR REPLACE FUNCTION public.vendor_reject_order_item(p_item_id uuid, p_reason text DEFAULT NULL::text, p_mark_unavailable boolean DEFAULT true)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare it public.order_items; o public.orders; v public.vendors; remaining int; old_sub numeric; new_sub numeric; ratio numeric;
        new_disc numeric; new_promo numeric; gross numeric; new_wallet numeric; new_total numeric; rate numeric; comm numeric;
        online_refund numeric := 0; wallet_refund numeric := 0; pu uuid; msg text; uid uuid := auth.uid(); cancelled boolean := false;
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
    msg := format('Sorry, %s could not fulfil order %s: none of the items are available. The order is cancelled and any payment goes back to your wallet.', coalesce(v.name, 'the store'), o.order_number);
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
    if online_refund + wallet_refund > 0 and o.customer_id is not null then
      insert into public.customer_wallet_transactions(customer_id, order_id, type, amount, reason)
      values (o.customer_id, o.id, 'credit', online_refund + wallet_refund, it.product_name || ' not available, order ' || coalesce(o.order_number, ''));
    end if;
    msg := format('%s is not available at %s. New total Rs %s%s.', it.product_name, coalesce(v.name, 'the store'), trim_scale(new_total),
                  case when online_refund + wallet_refund > 0 then ', Rs ' || trim_scale(online_refund + wallet_refund) || ' refunded to your wallet' else '' end);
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
        if diff > 0 and new.customer_id is not null then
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

CREATE OR REPLACE FUNCTION public.admin_mark_order_refunded(p_order_id uuid)
 RETURNS orders
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare o public.orders;
begin
 if not is_super_admin() and not exists(select 1 from public.profiles p join public.orders x on x.city_id=p.city_id where p.id=auth.uid() and p.role='city_admin'::public.app_role and x.id=p_order_id and p.is_active=true) then raise exception 'Admin access required'; end if;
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
 insert into public.payments(order_id,method,status,amount,transaction_id,provider,paid_at) values(o.id,o.payment_method,'refunded'::public.payment_status,amount,p_transaction_id,null,null) on conflict(order_id) do update set status='refunded'::public.payment_status,amount=excluded.amount,transaction_id=coalesce(excluded.transaction_id,public.payments.transaction_id);
 update public.orders set payment_status='refunded'::public.payment_status,updated_at=now() where id=o.id;
 select * into p from public.payments where order_id=o.id;
 return p;
end; $function$;

grant execute on function public.on_order_cancelled_refund() to public, anon, authenticated, service_role;
grant execute on function public.admin_mark_order_refunded(uuid), public.mark_order_refunded(uuid, uuid, numeric) to anon, authenticated, service_role;
drop function if exists public.trg_order_refund_late_payment(), public.order_refund_covers(timestamptz), public.order_refund_enqueue(uuid, boolean), public.order_refund_item(uuid, bigint, text),
  public.order_refund_on(), public.order_refund_waiting(), public.order_refund_claim(int), public.order_refund_checked(uuid, jsonb), public.order_refund_show(uuid),
  public.order_refund_done(uuid, text, boolean, bigint), public.order_refund_failed(uuid, text, boolean), public.order_refund_need_admin(uuid), public.order_refund_by_hand(uuid),
  public.admin_order_refunds(uuid), public.admin_send_order_refund(uuid);
drop table if exists public.order_refunds;
delete from public.app_settings where key = 'order_auto_refund';
delete from public.api_guard_config where endpoint = 'agent_signup';
notify pgrst, 'reload schema';
commit;
