-- Undo of 20261229110000_lock_open_functions.sql: gives back the old (open) access.
begin;

do $$
declare f record;
begin
  for f in
    select p.oid::regprocedure as sig
      from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and p.proname in (
       'create_user_notification', 'request_vendor_withdrawal', 'delivery_partner_upsert_bank_details',
       'verify_delivery_partner_bank_details', 'city_admin_confirm_cash_remittance',
       'city_admin_create_delivery_partner_account', 'guard_delivery_partner_self_update',
       'handle_delivery_assignment_rejection', 'notify_city_admin_partner_application',
       'notify_city_admin_partner_withdrawal', 'set_delivery_eta', 'sync_delivery_assignment_on_order_status',
       'trg_record_cash_collected', 'update_delivery_partner_rating')
  loop
    execute format('grant execute on function %s to anon, authenticated, service_role', f.sig);
  end loop;
end $$;

commit;
