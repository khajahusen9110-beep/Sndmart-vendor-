-- Takes 20261231160000_vendor_order_dashboards.sql back. No order or money is touched; the vendor app then says that the dashboards are not ready.
begin;
drop function if exists public.vendor_order_dashboard_list(text, date, date, text, text, integer);
drop function if exists public.vendor_order_dashboard(text, date, date);
drop function if exists public.vendor_order_dashboards();
drop function if exists public.vendor_dashboard_orders(uuid, text, timestamptz, timestamptz);
commit;
