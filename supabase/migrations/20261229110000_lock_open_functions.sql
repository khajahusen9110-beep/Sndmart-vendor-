-- Security: close database functions that a logged-out caller could still run over /rest/v1/rpc.
--
-- 1. create_user_notification(...) had no login or role check: anyone with the public key could put
--    any text in any user's notifications. Only other database functions and the server use it, so
--    logged-out AND logged-in callers lose access. SECURITY DEFINER functions keep calling it.
-- 2. request_vendor_withdrawal(numeric) works only for a logged-in vendor. Logged-out callers lose it.
-- 3. The delivery partner / bank / cash functions from 20261005120000 (partner app) were still open
--    to logged-out callers on live. Logged-in partners and admins keep them.
--
-- Triggers are not affected: EXECUTE is checked only when a trigger is created.
-- Safe to run again. Undo: supabase/rollbacks/20261229110000_lock_open_functions_rollback.sql

begin;

do $$
declare f record;
begin
  for f in
    select p.oid::regprocedure as sig, p.proname
      from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and p.proname in (
       'create_user_notification',
       'request_vendor_withdrawal',
       'delivery_partner_upsert_bank_details',
       'verify_delivery_partner_bank_details',
       'city_admin_confirm_cash_remittance',
       'city_admin_create_delivery_partner_account',
       'guard_delivery_partner_self_update',
       'handle_delivery_assignment_rejection',
       'notify_city_admin_partner_application',
       'notify_city_admin_partner_withdrawal',
       'set_delivery_eta',
       'sync_delivery_assignment_on_order_status',
       'trg_record_cash_collected',
       'update_delivery_partner_rating')
  loop
    execute format('revoke execute on function %s from public, anon', f.sig);
    if f.proname = 'create_user_notification' then
      execute format('revoke execute on function %s from authenticated', f.sig);
    else
      execute format('grant execute on function %s to authenticated', f.sig);
    end if;
    execute format('grant execute on function %s to service_role', f.sig);
  end loop;
end $$;

commit;
