-- Takes 20261231140000_registration_resume_one_number.sql back. Saved drafts are deleted; applications that were sent stay.
-- The main role of shop owners / delivery partners that the migration corrected (customer -> vendor / delivery_partner) stays corrected.
begin;
drop trigger if exists trg_guard_vendor_self_insert on public.vendors;
drop trigger if exists trg_registration_after_insert on public.vendors;
drop trigger if exists trg_registration_after_insert on public.delivery_partners;
drop function if exists public.guard_vendor_self_insert(), public.registration_after_insert(), public.registration_get(text, boolean), public.registration_save(text, integer, jsonb),
  public.registration_submit(text, jsonb), public.app_session_start(text), public.admin_incomplete_applications(uuid, text, text, boolean, integer, integer),
  public.admin_incomplete_application_mark(uuid, text, text, text), public.registration_admin_sees(uuid), public.registration_vendor_row(uuid), public.registration_partner_row(uuid),
  public.registration_missing(text, jsonb), public.registration_clean(uuid, text, jsonb), public.registration_has_doc(uuid, text, text), public.registration_kind_ok(text), public.registration_uuid(text);
drop table if exists public.registration_drafts, public.app_sessions;

CREATE OR REPLACE FUNCTION public.force_pending_on_self_insert()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_email_confirmed timestamptz; v_phone_confirmed timestamptz; v_email text; v_phone text;
BEGIN
  IF auth.uid() = NEW.user_id THEN
    SELECT email_confirmed_at, phone_confirmed_at, email, phone
    INTO v_email_confirmed, v_phone_confirmed, v_email, v_phone
    FROM auth.users WHERE id = NEW.user_id;

    IF v_email_confirmed IS NULL AND v_phone_confirmed IS NULL THEN
      RAISE EXCEPTION 'Please verify your email or mobile number (OTP) before submitting your delivery partner application';
    END IF;

    NEW.approval_status := 'pending';
    NEW.email := coalesce(NEW.email, v_email);
    NEW.phone := coalesce(NEW.phone, v_phone);

    UPDATE public.profiles
    SET role = 'delivery_partner'::public.app_role, city_id = NEW.city_id, updated_at = now()
    WHERE id = NEW.user_id;
  END IF;
  RETURN NEW;
END;
$function$
;
CREATE OR REPLACE FUNCTION public.guard_delivery_partner_self_update()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if auth.uid() = old.user_id and pg_trigger_depth() = 1 then
    new.approval_status := old.approval_status;
    new.rejection_reason := old.rejection_reason;
    new.city_id := old.city_id;
    new.is_active := old.is_active;
    new.total_deliveries := old.total_deliveries;
    new.avg_rating := old.avg_rating;
    new.total_ratings := old.total_ratings;
    new.user_id := old.user_id;
  end if;
  return new;
end; $function$
;

notify pgrst, 'reload schema';
commit;
