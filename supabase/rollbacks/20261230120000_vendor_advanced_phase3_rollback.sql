-- Rollback of 20261230120000_vendor_advanced_phase3.sql: removes the new AI tools and the AI helper, and puts website_ai_take back.
begin;
drop function if exists public.vendor_set_ai_chat(boolean);
drop function if exists public.vendor_get_ai_tools();
drop function if exists public.website_ai_chat_finish(uuid, boolean);
drop function if exists public.website_ai_chat_start(uuid);
drop function if exists public.get_storefront_ai_chat(uuid);
drop function if exists public.website_ai_chat_used(public.vendor_storefronts);
drop function if exists public.website_ai_chat_limit(public.vendor_storefronts);
drop table if exists public.website_ai_chats;
delete from public.api_guard_config where endpoint = 'website_ai_chat';
alter table public.website_channel_settings drop column if exists ai_chat_daily;
alter table public.vendor_storefronts drop column if exists ai_chat_on;
drop function if exists public.vendor_set_product_description(uuid, text);
drop function if exists public.vendor_set_product_image(uuid, text);
drop function if exists public.website_ai_business_facts(uuid);
drop function if exists public.website_ai_product_facts(uuid, uuid);
drop function if exists public.website_ai_need(uuid, text);
-- tip lists count as writer uses after the rollback, so the month's count stays the same
update public.website_ai_uses set kind = 'write' where kind in ('insights', 'photo');
alter table public.website_ai_uses drop constraint if exists website_ai_uses_kind_check;
alter table public.website_ai_uses add constraint website_ai_uses_kind_check check (kind in ('write', 'design'));
CREATE OR REPLACE FUNCTION public.website_ai_take(p_user_id uuid, p_kind text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare st public.vendor_storefronts; v_back integer; v_left jsonb; v_source text; v_id uuid;
begin
  if p_kind not in ('write', 'design') then raise exception 'INVALID_REQUEST'; end if;
  st := public.website_payment_storefront(p_user_id);
  perform 1 from public.vendor_storefronts where id = st.id for update;
  with lost as (update public.website_ai_uses set status = 'returned' where storefront_id = st.id and status = 'open' and created_at < now() - interval '10 minutes' returning source)
  select count(*) filter (where source = 'credits') into v_back from lost;
  update public.vendor_storefronts set ai_credits = ai_credits + v_back where id = st.id returning * into st;
  v_left := public.website_ai_left(st);
  v_source := case when (v_left->>'month_left')::integer > 0 then 'month' when st.ai_credits > 0 then 'credits' end;
  if v_source is null then return v_left || jsonb_build_object('ok', false); end if;
  if v_source = 'credits' then update public.vendor_storefronts set ai_credits = ai_credits - 1 where id = st.id; end if;
  insert into public.website_ai_uses(storefront_id, kind, source) values (st.id, p_kind, v_source) returning id into v_id;
  select * into st from public.vendor_storefronts where id = st.id;
  return public.website_ai_left(st) || jsonb_build_object('ok', true, 'use_id', v_id, 'from', v_source);
end $function$;
revoke all on function public.website_ai_take(uuid, text) from public, anon, authenticated;
grant execute on function public.website_ai_take(uuid, text) to service_role;
commit;
