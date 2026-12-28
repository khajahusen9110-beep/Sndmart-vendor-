-- Vendor websites in Kannada: the vendor (or the AI) gives Kannada names for products, sizes and groups;
-- the website shows them when the customer picks ಕನ್ನಡ. Every plan has it. Names are the existing name_kn / label_kn columns.
begin;

-- the Kannada names the website can show (only filled ones, only what the website shows anyway)
create or replace function public.get_storefront_translations(p_storefront_id uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare st public.vendor_storefronts;
begin
  select * into st from public.vendor_storefronts where id = p_storefront_id and status in ('live', 'paused', 'draft');
  if st.id is null then return null; end if;
  return jsonb_build_object(
    'products', coalesce((select jsonb_object_agg(p.id, p.name_kn) from public.products p
                            where p.vendor_id = st.vendor_id and p.is_active and nullif(btrim(p.name_kn), '') is not null), '{}'::jsonb),
    'variants', coalesce((select jsonb_object_agg(v.id, v.label_kn) from public.product_variants v join public.products p on p.id = v.product_id
                            where p.vendor_id = st.vendor_id and p.is_active and v.is_active and nullif(btrim(v.label_kn), '') is not null), '{}'::jsonb),
    'categories', coalesce((select jsonb_object_agg(c.id, c.name_kn) from public.categories c
                              where nullif(btrim(c.name_kn), '') is not null
                                and exists (select 1 from public.products p where p.vendor_id = st.vendor_id and p.is_active and p.category_id = c.id)), '{}'::jsonb));
end $$;
revoke all on function public.get_storefront_translations(uuid) from public;
grant execute on function public.get_storefront_translations(uuid) to anon, authenticated, service_role;

-- what the vendor sees: every product and size with its Kannada name (empty when there is none)
create or replace function public.vendor_get_translations()
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare vid uuid := public.current_vendor_id();
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  return jsonb_build_object(
    'items', coalesce((select jsonb_agg(x order by x->>'kind', x->>'name') from (
        select jsonb_build_object('kind', 'product', 'id', p.id, 'name', p.name, 'kn', coalesce(p.name_kn, '')) as x
          from public.products p where p.vendor_id = vid and p.is_active
        union all
        select jsonb_build_object('kind', 'variant', 'id', v.id, 'name', p.name || ' · ' || v.label, 'kn', coalesce(v.label_kn, ''))
          from public.product_variants v join public.products p on p.id = v.product_id where p.vendor_id = vid and p.is_active and v.is_active
        union all
        -- only the vendor's own groups; Sndmart's shared groups get their Kannada names from Sndmart
        select jsonb_build_object('kind', 'category', 'id', c.id, 'name', c.name, 'kn', coalesce(c.name_kn, ''))
          from public.categories c where c.vendor_id = vid) s), '[]'::jsonb));
end $$;
revoke all on function public.vendor_get_translations() from public, anon, authenticated;
grant execute on function public.vendor_get_translations() to authenticated;

-- p: [{kind: product|variant|category, id, kn}], at most 500; an empty kn removes the Kannada name
create or replace function public.vendor_save_translations(p jsonb)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare vid uuid := public.current_vendor_id(); x jsonb; v_kn text; v_n integer := 0;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  if coalesce(jsonb_typeof(p), 'null') <> 'array' or jsonb_array_length(p) > 500 then raise exception 'Ek baar mein 500 naam tak.'; end if;
  for x in select * from jsonb_array_elements(p) loop
    v_kn := nullif(btrim(regexp_replace(coalesce(x->>'kn', ''), '[<>]', '', 'g')), '');
    if length(v_kn) > 120 then raise exception 'Naam 120 akshar tak.'; end if;
    if x->>'kind' = 'product' then
      update public.products set name_kn = v_kn, updated_at = now() where id = (x->>'id')::uuid and vendor_id = vid;
    elsif x->>'kind' = 'variant' then
      update public.product_variants v set label_kn = v_kn from public.products pr where v.id = (x->>'id')::uuid and pr.id = v.product_id and pr.vendor_id = vid;
    elsif x->>'kind' = 'category' then
      update public.categories set name_kn = v_kn, updated_at = now() where id = (x->>'id')::uuid and vendor_id = vid;
    else
      raise exception 'Invalid kind';
    end if;
    if found then v_n := v_n + 1; end if;
  end loop;
  return public.vendor_get_translations() || jsonb_build_object('saved', v_n);
exception when invalid_text_representation then raise exception 'Invalid id';
end $$;
revoke all on function public.vendor_save_translations(jsonb) from public, anon, authenticated;
grant execute on function public.vendor_save_translations(jsonb) to authenticated;

-- only the website-ai edge function: names that have no Kannada yet (for the AI to translate), at most 80
create or replace function public.website_ai_untranslated(p_user_id uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare st public.vendor_storefronts;
begin
  st := public.website_payment_storefront(p_user_id);
  return coalesce((select jsonb_agg(x) from (
      (select jsonb_build_object('kind', 'product', 'id', p.id, 'name', p.name) as x from public.products p
        where p.vendor_id = st.vendor_id and p.is_active and nullif(btrim(p.name_kn), '') is null order by p.is_featured desc nulls last, p.name limit 60)
      union all
      (select jsonb_build_object('kind', 'variant', 'id', v.id, 'name', v.label) from public.product_variants v join public.products p on p.id = v.product_id
        where p.vendor_id = st.vendor_id and p.is_active and v.is_active and nullif(btrim(v.label_kn), '') is null order by v.label limit 10)
      union all
      (select jsonb_build_object('kind', 'category', 'id', c.id, 'name', c.name) from public.categories c
        where c.vendor_id = st.vendor_id and nullif(btrim(c.name_kn), '') is null order by c.name limit 10)) s), '[]'::jsonb);
end $$;
revoke all on function public.website_ai_untranslated(uuid) from public, anon, authenticated;
grant execute on function public.website_ai_untranslated(uuid) to service_role;

commit;
