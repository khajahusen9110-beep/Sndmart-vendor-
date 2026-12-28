-- Rollback of 20261230170000_vendor_offer_notifications.sql (notifications already sent stay with the customers).
begin;
drop function if exists public.vendor_send_offer_notification(text, text);
drop function if exists public.vendor_get_offer_notifications();
drop function if exists public.get_storefront_offer_follow(uuid);
drop function if exists public.customer_follow_offers(uuid, boolean);
drop table if exists public.website_offer_sends;
drop table if exists public.website_offer_followers;
commit;
