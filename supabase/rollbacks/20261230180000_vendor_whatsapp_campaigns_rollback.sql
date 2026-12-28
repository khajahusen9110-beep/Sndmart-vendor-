-- Rollback of 20261230180000_vendor_whatsapp_campaigns.sql (sent messages and their wallet entries stay).
begin;
drop function if exists public.admin_save_website_extras(uuid, integer, numeric);
drop function if exists public.admin_get_website_extras(uuid);
drop function if exists public.vendor_send_whatsapp_campaign(text, integer);
drop function if exists public.vendor_get_whatsapp_campaigns();
drop function if exists public.website_wa_audience(uuid);
drop table if exists public.website_wa_campaigns;
delete from public.wa_notify_templates where key = 'vendor_offer' and not enabled;
alter table public.website_channel_settings drop column if exists wa_campaign_price;
commit;
