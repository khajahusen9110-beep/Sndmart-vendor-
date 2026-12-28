-- Rollback of 20261230140000_vendor_website_kannada.sql (the Kannada names stay in name_kn / label_kn, as before).
begin;
drop function if exists public.website_ai_untranslated(uuid);
drop function if exists public.vendor_save_translations(jsonb);
drop function if exists public.vendor_get_translations();
drop function if exists public.get_storefront_translations(uuid);
commit;
