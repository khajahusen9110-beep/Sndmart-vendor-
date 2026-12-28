-- Several branches under one owner account (plan feature multi_branch, Enterprise, on the main shop's website).
-- The main shop makes a join code; the owner of another shop enters it in their own app to join as a branch.
-- In the main shop's app: every branch's orders and sales of today and the last 7 days, its website, and
-- "same prices as the main shop" for products with the same name. Each branch keeps its own login, orders, wallet and payouts.
-- Customers see the other branches' websites on each website.
begin;

create table if not exists public.vendor_branch_links (
  branch_vendor_id uuid primary key references public.vendors(id) on delete cascade,
  main_vendor_id uuid not null references public.vendors(id) on delete cascade,
  joined_at timestamptz not null default now(),
  check (branch_vendor_id <> main_vendor_id)
);
create index if not exists vendor_branch_links_main_idx on public.vendor_branch_links(main_vendor_id);
alter table public.vendor_branch_links enable row level security;
revoke all on public.vendor_branch_links from anon, authenticated;

create table if not exists public.vendor_branch_codes (
  main_vendor_id uuid primary key references public.vendors(id) on delete cascade,
  code_hash text not null,
  expires_at timestamptz not null,
  tries integer not null default 0
);
alter table public.vendor_branch_codes enable row level security;
revoke all on public.vendor_branch_codes from anon, authenticated;

create or replace function public.branch_code_hash(p_code text)
returns text language sql immutable set search_path to '' as $$ select encode(extensions.digest('sndmart-branch:' || upper(btrim(coalesce(p_code, ''))), 'sha256'), 'hex') $$;
revoke all on function public.branch_code_hash(text) from public, anon, authenticated;

-- the group a shop is in: its main shop's id (itself when it is a main shop with branches or none)
create or replace function public.branch_main_of(p_vendor_id uuid)
returns uuid language sql stable security definer set search_path to '' as $$
  select coalesce((select l.main_vendor_id from public.vendor_branch_links l where l.branch_vendor_id = p_vendor_id), p_vendor_id)
$$;
revoke all on function public.branch_main_of(uuid) from public, anon, authenticated;

create or replace function public.branch_numbers(p_vendor_id uuid)
returns jsonb language sql stable security definer set search_path to '' as $$
  select jsonb_build_object(
    'today_orders', count(*) filter (where o.status = 'delivered' and o.created_at >= date_trunc('day', now() at time zone 'Asia/Kolkata') at time zone 'Asia/Kolkata'),
    'today_sales', coalesce(sum(o.subtotal) filter (where o.status = 'delivered' and o.created_at >= date_trunc('day', now() at time zone 'Asia/Kolkata') at time zone 'Asia/Kolkata'), 0),
    'week_orders', count(*) filter (where o.status = 'delivered'),
    'week_sales', coalesce(sum(o.subtotal) filter (where o.status = 'delivered'), 0),
    'open_orders', count(*) filter (where o.status in ('pending', 'confirmed', 'preparing', 'ready', 'out_for_delivery')))
  from public.orders o where o.vendor_id = p_vendor_id and o.created_at >= now() - interval '7 days'
$$;
revoke all on function public.branch_numbers(uuid) from public, anon, authenticated;

create or replace function public.vendor_list_branches()
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare vid uuid := public.current_vendor_id(); st public.vendor_storefronts; v_main uuid;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  v_main := public.branch_main_of(vid);
  select * into st from public.vendor_storefronts where vendor_id = vid;
  if v_main <> vid then
    -- this shop is a branch: it sees which main shop it belongs to
    return jsonb_build_object('role', 'branch', 'main_name', (select v.name from public.vendors v where v.id = v_main), 'allowed', true);
  end if;
  return jsonb_build_object('role', 'main', 'my_name', (select v.name from public.vendors v where v.id = vid), 'allowed', st.id is not null and public.website_has_feature(st, 'multi_branch'),
    'plan_name', public.website_feature_tier_name('multi_branch'),
    'code_valid', exists (select 1 from public.vendor_branch_codes c where c.main_vendor_id = vid and c.expires_at > now()),
    'branches', coalesce((select jsonb_agg(jsonb_build_object('vendor_id', v.id, 'name', v.name, 'is_open', v.is_open,
                                                              'city', (select c.name from public.cities c where c.id = v.city_id),
                                                              'website', (select public.website_public_url(s) from public.vendor_storefronts s where s.vendor_id = v.id and s.status = 'live'),
                                                              'numbers', public.branch_numbers(v.id)) order by v.name)
                            from public.vendor_branch_links l join public.vendors v on v.id = l.branch_vendor_id where l.main_vendor_id = vid), '[]'::jsonb),
    'main_numbers', public.branch_numbers(vid));
end $$;
revoke all on function public.vendor_list_branches() from public, anon, authenticated;
grant execute on function public.vendor_list_branches() to authenticated;

-- an 8-letter code, valid 48 hours, shown once; a new code replaces the old one
create or replace function public.vendor_branch_code()
returns jsonb language plpgsql security definer set search_path to '' as $$
declare vid uuid := public.current_vendor_id(); st public.vendor_storefronts; v_code text;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  if public.branch_main_of(vid) <> vid then raise exception 'Ye dukaan khud ek branch hai.'; end if;
  select * into st from public.vendor_storefronts where vendor_id = vid;
  if st.id is null then raise exception 'Pehle website banayein.'; end if;
  perform public.website_need_feature(st, 'multi_branch');
  if (select count(*) from public.vendor_branch_links l where l.main_vendor_id = vid) >= 20 then raise exception 'Ek account mein 20 branch tak.'; end if;
  v_code := substr(translate(upper(encode(extensions.gen_random_bytes(18), 'base64')), '+/=0O1IL', ''), 1, 8);
  insert into public.vendor_branch_codes(main_vendor_id, code_hash, expires_at) values (vid, public.branch_code_hash(v_code), now() + interval '48 hours')
    on conflict (main_vendor_id) do update set code_hash = excluded.code_hash, expires_at = excluded.expires_at, tries = 0;
  return public.vendor_list_branches() || jsonb_build_object('code', v_code);
end $$;
revoke all on function public.vendor_branch_code() from public, anon, authenticated;
grant execute on function public.vendor_branch_code() to authenticated;

-- the owner of another shop joins with the code. Returns {error} for a wrong code (so a wrong try is counted).
create or replace function public.vendor_join_branch(p_main_name text, p_code text)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare vid uuid := public.current_vendor_id(); c public.vendor_branch_codes; v_main public.vendors;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  if exists (select 1 from public.vendor_branch_links l where l.branch_vendor_id = vid) then raise exception 'Ye dukaan pehle se ek branch hai.'; end if;
  if exists (select 1 from public.vendor_branch_links l where l.main_vendor_id = vid) then raise exception 'Is dukaan ki apni branch hain, ye branch nahi ban sakti.'; end if;
  -- the main shop is found by its name as the owner told it, and the code must be its code
  for c in select x.* from public.vendor_branch_codes x join public.vendors v on v.id = x.main_vendor_id
            where lower(btrim(v.name)) = lower(btrim(coalesce(p_main_name, ''))) and x.expires_at > now() for update of x loop
    if c.tries >= 5 then continue; end if;
    if c.code_hash = public.branch_code_hash(p_code) then
      if c.main_vendor_id = vid then raise exception 'Ye aapki apni dukaan ka code hai.'; end if;
      insert into public.vendor_branch_links(branch_vendor_id, main_vendor_id) values (vid, c.main_vendor_id);
      delete from public.vendor_branch_codes where main_vendor_id = c.main_vendor_id;
      select * into v_main from public.vendors where id = c.main_vendor_id;
      return jsonb_build_object('ok', true, 'main_name', v_main.name);
    end if;
    update public.vendor_branch_codes set tries = tries + 1 where main_vendor_id = c.main_vendor_id;
  end loop;
  return jsonb_build_object('error', 'Dukaan ka naam ya code galat hai, ya code purana ho gaya.');
end $$;
revoke all on function public.vendor_join_branch(text, text) from public, anon, authenticated;
grant execute on function public.vendor_join_branch(text, text) to authenticated;

-- the main shop removes a branch, or a branch leaves
create or replace function public.vendor_remove_branch(p_branch_vendor_id uuid default null)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare vid uuid := public.current_vendor_id();
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  if p_branch_vendor_id is null then delete from public.vendor_branch_links where branch_vendor_id = vid;
  else delete from public.vendor_branch_links where branch_vendor_id = p_branch_vendor_id and main_vendor_id = vid; end if;
  return public.vendor_list_branches();
end $$;
revoke all on function public.vendor_remove_branch(uuid) from public, anon, authenticated;
grant execute on function public.vendor_remove_branch(uuid) to authenticated;

-- the branch's products with the same name (any case) get the main shop's price and MRP; returns how many changed
create or replace function public.vendor_sync_branch_prices(p_branch_vendor_id uuid)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare vid uuid := public.current_vendor_id(); st public.vendor_storefronts; v_n integer;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  if not exists (select 1 from public.vendor_branch_links l where l.branch_vendor_id = p_branch_vendor_id and l.main_vendor_id = vid) then raise exception 'Branch nahi mili.'; end if;
  select * into st from public.vendor_storefronts where vendor_id = vid;
  perform public.website_need_feature(st, 'multi_branch');
  with m as (select distinct on (lower(btrim(p.name))) lower(btrim(p.name)) as k, p.price, p.mrp from public.products p
              where p.vendor_id = vid and p.is_active order by lower(btrim(p.name)), p.updated_at desc)
  update public.products b set price = m.price, mrp = m.mrp, updated_at = now()
    from m where b.vendor_id = p_branch_vendor_id and b.is_active and lower(btrim(b.name)) = m.k
      and (b.price is distinct from m.price or b.mrp is distinct from m.mrp);
  get diagnostics v_n = row_count;
  return jsonb_build_object('changed', v_n);
end $$;
revoke all on function public.vendor_sync_branch_prices(uuid) from public, anon, authenticated;
grant execute on function public.vendor_sync_branch_prices(uuid) to authenticated;

-- on a website: the group's other live websites (only while the main shop's plan has branches)
create or replace function public.get_storefront_branches(p_storefront_id uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare st public.vendor_storefronts; v_main uuid; mst public.vendor_storefronts;
begin
  select * into st from public.vendor_storefronts where id = p_storefront_id and status in ('live', 'paused', 'draft');
  if st.id is null then return '[]'::jsonb; end if;
  v_main := public.branch_main_of(st.vendor_id);
  select * into mst from public.vendor_storefronts where vendor_id = v_main;
  if mst.id is null or not public.website_has_feature(mst, 'multi_branch') then return '[]'::jsonb; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('name', v.name, 'address', left(v.address, 120), 'url', public.website_public_url(s)) order by v.name)
                     from public.vendors v join public.vendor_storefronts s on s.vendor_id = v.id and s.status = 'live'
                    where v.is_active and v.id <> st.vendor_id
                      and (v.id = v_main or v.id in (select l.branch_vendor_id from public.vendor_branch_links l where l.main_vendor_id = v_main))), '[]'::jsonb);
end $$;
revoke all on function public.get_storefront_branches(uuid) from public;
grant execute on function public.get_storefront_branches(uuid) to anon, authenticated, service_role;

commit;
