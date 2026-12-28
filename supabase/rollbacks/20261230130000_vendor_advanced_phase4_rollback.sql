-- Rollback of 20261230130000_vendor_advanced_phase4.sql: removes wholesale rates, the product feed and API keys,
-- and puts back the offer rule of phase 1 (flash sale or buy X get Y).
begin;
drop function if exists public.vendor_set_feed(boolean);
drop function if exists public.vendor_get_integrations();
drop function if exists public.vendor_api_read(text, text, timestamptz, integer);
drop function if exists public.vendor_revoke_api_key(uuid);
drop function if exists public.vendor_create_api_key(text);
drop function if exists public.vendor_list_api_keys();
delete from public.api_guard_config where endpoint = 'vendor_api';
drop table if exists public.vendor_api_keys;
drop function if exists public.get_storefront_feed(text);
drop function if exists public.website_public_url(public.vendor_storefronts);
alter table public.vendor_storefronts drop column if exists feed_on;
drop function if exists public.vendor_save_bulk_price(uuid, jsonb);
drop function if exists public.vendor_get_bulk_prices();
drop function if exists public.get_storefront_bulk_prices(uuid);
CREATE OR REPLACE FUNCTION public.website_offer_discount(st vendor_storefronts, p_lines jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare l jsonb; v_pid uuid; v_qty numeric; v_unit numeric; v_flash numeric; v_flash_title text; v_free numeric; v_bundle_title text; v_total numeric := 0;
        v_out jsonb := '[]'::jsonb; f record; b record;
begin
  for l in select * from jsonb_array_elements(coalesce(p_lines, '[]'::jsonb)) loop
    v_pid := (l->>'product_id')::uuid; v_qty := coalesce((l->>'quantity')::numeric, 0); v_unit := coalesce((l->>'unit_price')::numeric, 0);
    v_flash := 0; v_flash_title := null; v_free := 0; v_bundle_title := null;
    for f in select * from public.website_live_flash_sales(st) x where cardinality(x.product_ids) = 0 or v_pid = any (x.product_ids) loop
      if round(v_qty * v_unit * f.percent / 100, 2) > v_flash then v_flash := round(v_qty * v_unit * f.percent / 100, 2); v_flash_title := f.title; end if;
    end loop;
    for b in select * from public.website_live_bundles(st) x where cardinality(x.product_ids) = 0 or v_pid = any (x.product_ids) loop
      if floor(v_qty / (b.buy_qty + b.get_qty)) * b.get_qty * v_unit > v_free then v_free := floor(v_qty / (b.buy_qty + b.get_qty)) * b.get_qty * v_unit; v_bundle_title := b.title; end if;
    end loop;
    if v_free > v_flash then
      v_total := v_total + v_free;
      v_out := v_out || jsonb_build_object('product_id', v_pid, 'kind', 'bundle', 'title', v_bundle_title, 'amount', v_free);
    elsif v_flash > 0 then
      v_total := v_total + v_flash;
      v_out := v_out || jsonb_build_object('product_id', v_pid, 'kind', 'flash', 'title', v_flash_title, 'amount', v_flash);
    end if;
  end loop;
  return jsonb_build_object('discount', round(v_total, 2), 'lines', v_out);
end $function$;
revoke all on function public.website_offer_discount(public.vendor_storefronts, jsonb) from public, anon, authenticated;
drop function if exists public.website_bulk_unit(public.vendor_storefronts, uuid, numeric);
drop table if exists public.website_bulk_prices;
commit;
