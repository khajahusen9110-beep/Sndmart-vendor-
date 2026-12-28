-- Rollback of 20261230160000_vendor_branches.sql: shops are no longer grouped; nothing else changes.
begin;
drop function if exists public.get_storefront_branches(uuid);
drop function if exists public.vendor_sync_branch_prices(uuid);
drop function if exists public.vendor_remove_branch(uuid);
drop function if exists public.vendor_join_branch(text, text);
drop function if exists public.vendor_branch_code();
drop function if exists public.vendor_list_branches();
drop function if exists public.branch_numbers(uuid);
drop function if exists public.branch_main_of(uuid);
drop function if exists public.branch_code_hash(text);
drop table if exists public.vendor_branch_codes;
drop table if exists public.vendor_branch_links;
commit;
