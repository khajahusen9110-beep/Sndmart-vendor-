-- Vendor withdrawal: the check on a new request counts the wallet the same way as the balance the vendor sees.
--
-- Before: the vendor app shows public.vendor_wallet_balance() (credit and order_credit add, adjustment counts with
-- its own sign, everything else takes off). The BEFORE INSERT check on vendor_withdrawals summed the wallet its own
-- way: credit and order_credit add, everything else takes off, so a PLUS adjustment was taken off instead of added.
-- With own delivery every Sndmart app order adds a plus adjustment (the delivery fee the shop keeps), so the shop
-- could not withdraw the balance its app showed: "Withdrawal amount Rs X exceeds available balance Rs Y", with Y
-- lower by twice those delivery fees.
--
-- After: the check uses public.vendor_wallet_signed(), the same rule as vendor_wallet_balance(). Nothing else in the
-- function changes (copied from production on 20 Dec 2026). own_delivery_cash and website_delivery_charge still
-- take off, as before.
--
-- Run once in the Supabase SQL editor. Running it again is safe.
begin;

create or replace function public.validate_vendor_withdrawal_amount()
 returns trigger
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
DECLARE v_balance numeric; v_open numeric; v_available numeric; v_city uuid;
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF new.amount IS NULL OR new.amount <= 0 THEN RAISE EXCEPTION 'Invalid withdrawal amount'; END IF;

    -- Requests created by a vendor always start clean
    IF NOT (public.is_admin() OR public.is_city_admin_for(new.city_id)) THEN
      new.status := 'pending';
      new.commission_amount := NULL;
      new.net_payable_amount := NULL;
      new.paid_at := NULL;
      SELECT city_id INTO v_city FROM public.vendors WHERE id = new.vendor_id;
      new.city_id := v_city;
      IF EXISTS (SELECT 1 FROM public.vendor_withdrawals WHERE vendor_id = new.vendor_id AND status IN ('pending','approved')) THEN
        RAISE EXCEPTION 'You already have a withdrawal request in progress';
      END IF;
    END IF;

    -- same rule as public.vendor_wallet_balance(), the balance the vendor app shows
    SELECT COALESCE(SUM(public.vendor_wallet_signed(type, amount)), 0)
      INTO v_balance FROM public.vendor_wallet_transactions WHERE vendor_id = new.vendor_id;
    SELECT COALESCE(SUM(amount), 0) INTO v_open FROM public.vendor_withdrawals
      WHERE vendor_id = new.vendor_id AND status IN ('pending','approved');
    v_available := v_balance - v_open;

    IF new.amount > v_available THEN
      RAISE EXCEPTION 'Withdrawal amount Rs % exceeds available balance Rs %', new.amount, round(v_available, 2);
    END IF;
  END IF;
  RETURN new;
END;
$function$;

commit;
