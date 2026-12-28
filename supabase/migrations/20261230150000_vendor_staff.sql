-- Staff accounts for a vendor (plan feature staff_accounts, Pro and up).
-- The owner adds a staff member by name, mobile number and role, and gets a 6-digit join code (valid 48 hours, shown once).
-- The staff member signs in to the vendor app with their own number (a new number makes an account with the code,
-- see the vendor-staff-join edge function) and then sees only the staff screens:
--   orders   today's orders; can move an accepted order to preparing and ready
--   stock    products: in stock or not, and the stock count
--   manager  both, and today's sales numbers
-- Staff never see money settings, the wallet, payouts, the website plan, API keys or other staff, and never accept,
-- reject, cancel or deliver an order: that stays with the owner. Staff work only through the functions below;
-- current_vendor_id() is unchanged, so no owner function opens for staff.
begin;

create table if not exists public.vendor_staff (
  id uuid primary key default gen_random_uuid(),
  vendor_id uuid not null references public.vendors(id) on delete cascade,
  name text not null check (length(name) between 1 and 60),
  phone text not null check (phone ~ '^\+91[6-9][0-9]{9}$'),
  role text not null check (role in ('orders', 'stock', 'manager')),
  status text not null default 'invited' check (status in ('invited', 'active', 'removed')),
  user_id uuid,
  code_hash text,
  code_expires_at timestamptz,
  code_tries integer not null default 0,
  created_at timestamptz not null default now(),
  joined_at timestamptz,
  removed_at timestamptz
);
-- one open place per number per vendor; one vendor per staff account
create unique index if not exists vendor_staff_vendor_phone_idx on public.vendor_staff(vendor_id, phone) where status <> 'removed';
create unique index if not exists vendor_staff_user_idx on public.vendor_staff(user_id) where status = 'active';
alter table public.vendor_staff enable row level security;
revoke all on public.vendor_staff from anon, authenticated;

-- +91 and 10 digits from what was typed (spaces, 0 or 91 in front are fine); null when it is not an Indian mobile number
create or replace function public.staff_phone(p text)
returns text language sql immutable set search_path to '' as $$
  select case when d ~ '^[6-9][0-9]{9}$' then '+91' || d end
    from (select regexp_replace(regexp_replace(coalesce(p, ''), '[^0-9]', '', 'g'), '^(91|0)(?=[6-9][0-9]{9}$)', '') as d) x
$$;
grant execute on function public.staff_phone(text) to authenticated, service_role;

create or replace function public.staff_code_hash(p_code text)
returns text language sql immutable set search_path to '' as $$ select encode(extensions.digest('sndmart-staff:' || coalesce(p_code, ''), 'sha256'), 'hex') $$;
revoke all on function public.staff_code_hash(text) from public, anon, authenticated;

-- ---------------------------------------------------------------- the owner
create or replace function public.vendor_list_staff()
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare vid uuid := public.current_vendor_id(); st public.vendor_storefronts;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  select * into st from public.vendor_storefronts where vendor_id = vid;
  return jsonb_build_object('allowed', st.id is not null and public.website_has_feature(st, 'staff_accounts'),
    'plan_name', public.website_feature_tier_name('staff_accounts'),
    'staff', coalesce((select jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name, 'phone', s.phone, 'role', s.role, 'status', s.status,
                                                           'code_valid', s.status = 'invited' and s.code_expires_at > now(), 'joined_at', s.joined_at) order by s.created_at)
                         from public.vendor_staff s where s.vendor_id = vid and s.status <> 'removed'), '[]'::jsonb));
end $$;
revoke all on function public.vendor_list_staff() from public, anon, authenticated;
grant execute on function public.vendor_list_staff() to authenticated;

-- a new code for an invited member (the old one stops); the code comes back once as 'code'
create or replace function public.staff_new_code(p_staff_id uuid)
returns text language plpgsql security definer set search_path to '' as $$
declare v_code text := lpad(((('x' || encode(extensions.gen_random_bytes(4), 'hex'))::bit(32)::bigint) % 1000000)::text, 6, '0');
begin
  update public.vendor_staff set code_hash = public.staff_code_hash(v_code), code_expires_at = now() + interval '48 hours', code_tries = 0
   where id = p_staff_id and status = 'invited';
  return v_code;
end $$;
revoke all on function public.staff_new_code(uuid) from public, anon, authenticated;

create or replace function public.vendor_add_staff(p_name text, p_phone text, p_role text)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare vid uuid := public.current_vendor_id(); st public.vendor_storefronts; v_phone text := public.staff_phone(p_phone);
        v_name text := nullif(btrim(coalesce(p_name, '')), ''); v_id uuid; v_owner_phone text;
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  select * into st from public.vendor_storefronts where vendor_id = vid;
  if st.id is null then raise exception 'Pehle website banayein.'; end if;
  perform public.website_need_feature(st, 'staff_accounts');
  if v_name is null or length(v_name) > 60 then raise exception 'Naam 1 se 60 akshar.'; end if;
  if v_phone is null then raise exception 'Sahi mobile number daalein.'; end if;
  if p_role not in ('orders', 'stock', 'manager') then raise exception 'Role chunein.'; end if;
  select public.staff_phone(coalesce(v.phone, (select pr.phone from public.profiles pr where pr.id = v.user_id))) into v_owner_phone from public.vendors v where v.id = vid;
  if v_phone = v_owner_phone then raise exception 'Ye aapka apna number hai.'; end if;
  if (select count(*) from public.vendor_staff s where s.vendor_id = vid and s.status <> 'removed') >= 10 then raise exception 'Ek dukaan mein 10 staff tak.'; end if;
  if exists (select 1 from public.vendor_staff s where s.vendor_id = vid and s.phone = v_phone and s.status <> 'removed') then raise exception 'Ye number pehle se staff mein hai.'; end if;
  insert into public.vendor_staff(vendor_id, name, phone, role) values (vid, v_name, v_phone, p_role) returning id into v_id;
  return public.vendor_list_staff() || jsonb_build_object('code', public.staff_new_code(v_id), 'code_for', v_id);
end $$;
revoke all on function public.vendor_add_staff(text, text, text) from public, anon, authenticated;
grant execute on function public.vendor_add_staff(text, text, text) to authenticated;

create or replace function public.vendor_staff_code(p_staff_id uuid)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare vid uuid := public.current_vendor_id();
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  if not exists (select 1 from public.vendor_staff s where s.id = p_staff_id and s.vendor_id = vid and s.status = 'invited') then raise exception 'Staff nahi mila ya pehle se jud chuka hai.'; end if;
  return public.vendor_list_staff() || jsonb_build_object('code', public.staff_new_code(p_staff_id), 'code_for', p_staff_id);
end $$;
revoke all on function public.vendor_staff_code(uuid) from public, anon, authenticated;
grant execute on function public.vendor_staff_code(uuid) to authenticated;

create or replace function public.vendor_set_staff_role(p_staff_id uuid, p_role text)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare vid uuid := public.current_vendor_id();
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  if p_role not in ('orders', 'stock', 'manager') then raise exception 'Role chunein.'; end if;
  update public.vendor_staff set role = p_role where id = p_staff_id and vendor_id = vid and status <> 'removed';
  return public.vendor_list_staff();
end $$;
revoke all on function public.vendor_set_staff_role(uuid, text) from public, anon, authenticated;
grant execute on function public.vendor_set_staff_role(uuid, text) to authenticated;

-- removed staff lose access at once (their account stays, it is just no longer linked to this shop)
create or replace function public.vendor_remove_staff(p_staff_id uuid)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare vid uuid := public.current_vendor_id();
begin
  if vid is null then raise exception 'Vendor access required'; end if;
  update public.vendor_staff set status = 'removed', removed_at = now(), code_hash = null where id = p_staff_id and vendor_id = vid and status <> 'removed';
  return public.vendor_list_staff();
end $$;
revoke all on function public.vendor_remove_staff(uuid) from public, anon, authenticated;
grant execute on function public.vendor_remove_staff(uuid) to authenticated;

-- ---------------------------------------------------------------- joining
-- the code is checked for the number; 5 wrong tries end the code. Returns {id} or {problem} (no error is raised,
-- so a wrong try is counted even when the caller then stops)
create or replace function public.staff_check_code(p_phone text, p_code text)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare s public.vendor_staff; v_phone text := public.staff_phone(p_phone);
begin
  select * into s from public.vendor_staff where phone = v_phone and status = 'invited' and code_hash is not null and code_expires_at > now()
   order by created_at desc limit 1 for update;
  if s.id is null then return jsonb_build_object('problem', 'Is number ke liye koi code nahi hai, ya code purana ho gaya. Dukaan se naya code lein.'); end if;
  if s.code_tries >= 5 then return jsonb_build_object('problem', 'Bahut baar galat code. Dukaan se naya code lein.'); end if;
  if s.code_hash <> public.staff_code_hash(btrim(coalesce(p_code, ''))) then
    update public.vendor_staff set code_tries = code_tries + 1 where id = s.id;
    return jsonb_build_object('problem', 'Code galat hai.');
  end if;
  return jsonb_build_object('id', s.id);
end $$;
revoke all on function public.staff_check_code(text, text) from public, anon, authenticated;

create or replace function public.staff_link(p_staff_id uuid, p_user_id uuid)
returns jsonb language plpgsql security definer set search_path to '' as $$
begin
  if exists (select 1 from public.vendors v where v.user_id = p_user_id) then raise exception 'Ye number ek dukaan ka owner hai, staff nahi ban sakta.'; end if;
  if exists (select 1 from public.vendor_staff s where s.user_id = p_user_id and s.status = 'active' and s.id <> p_staff_id) then
    raise exception 'Ye number pehle se kisi aur dukaan mein staff hai.';
  end if;
  update public.vendor_staff set status = 'active', user_id = p_user_id, joined_at = now(), code_hash = null where id = p_staff_id and status = 'invited';
  if not found then raise exception 'Code purana ho gaya. Dukaan se naya code lein.'; end if;
  return jsonb_build_object('ok', true);
end $$;
revoke all on function public.staff_link(uuid, uuid) from public, anon, authenticated;

-- a signed-in user whose account number is the invited number joins with the code
create or replace function public.staff_accept(p_code text)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare v_phone text; r jsonb;
begin
  if auth.uid() is null then raise exception 'Pehle login karein.'; end if;
  select public.staff_phone(coalesce(u.phone, '')) into v_phone from auth.users u where u.id = auth.uid();
  if v_phone is null then raise exception 'Aapke account mein mobile number nahi hai.'; end if;
  r := public.staff_check_code(v_phone, p_code);
  if r ? 'problem' then return jsonb_build_object('error', r->>'problem'); end if;
  perform public.staff_link((r->>'id')::uuid, auth.uid());
  return public.staff_me();
end $$;
revoke all on function public.staff_accept(text) from public, anon, authenticated;
grant execute on function public.staff_accept(text) to authenticated;

-- only the vendor-staff-join edge function: a new number. It checks the code first; the function then makes the account.
create or replace function public.staff_join_check(p_phone text, p_code text)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare r jsonb; v_phone text := public.staff_phone(p_phone);
begin
  if v_phone is null then return jsonb_build_object('problem', 'Sahi mobile number daalein.'); end if;
  r := public.staff_check_code(v_phone, p_code);
  if r ? 'problem' then return r; end if;
  return jsonb_build_object('staff_id', r->>'id', 'phone', v_phone,
    'has_account', exists (select 1 from auth.users u where public.staff_phone(coalesce(u.phone, '')) = v_phone));
end $$;
revoke all on function public.staff_join_check(text, text) from public, anon, authenticated;
grant execute on function public.staff_join_check(text, text) to service_role;
grant execute on function public.staff_link(uuid, uuid) to service_role;

-- ---------------------------------------------------------------- the staff member
create or replace function public.staff_row()
returns public.vendor_staff language sql stable security definer set search_path to '' as $$
  select s.* from public.vendor_staff s join public.vendors v on v.id = s.vendor_id
   where s.user_id = auth.uid() and s.status = 'active' and v.is_active limit 1
$$;
revoke all on function public.staff_row() from public, anon, authenticated;

-- the staff member's shop and what they may do; null for anyone who is not staff
create or replace function public.staff_me()
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare s public.vendor_staff := public.staff_row(); v public.vendors; st public.vendor_storefronts;
begin
  if s.id is null then return null; end if;
  select * into v from public.vendors where id = s.vendor_id;
  select * into st from public.vendor_storefronts where vendor_id = v.id;
  return jsonb_build_object('staff_id', s.id, 'name', s.name, 'role', s.role, 'vendor_id', v.id, 'vendor_name', v.name, 'kind', coalesce(public.website_vendor_kind(v), 'hotel'),
    'can_orders', s.role in ('orders', 'manager'), 'can_stock', s.role in ('stock', 'manager'), 'can_numbers', s.role = 'manager',
    -- the plan ended: the staff screens close until the owner renews
    'plan_ok', st.id is not null and public.website_has_feature(st, 'staff_accounts'));
end $$;
revoke all on function public.staff_me() from public, anon, authenticated;
grant execute on function public.staff_me() to authenticated;

create or replace function public.staff_need(p_what text)
returns public.vendor_staff language plpgsql stable security definer set search_path to '' as $$
declare s public.vendor_staff := public.staff_row(); st public.vendor_storefronts;
begin
  if s.id is null then raise exception 'Staff access required' using errcode = '42501'; end if;
  select * into st from public.vendor_storefronts where vendor_id = s.vendor_id;
  if st.id is null or not public.website_has_feature(st, 'staff_accounts') then raise exception 'Dukaan ka plan khatam hai. Owner se baat karein.'; end if;
  if (p_what = 'orders' and s.role not in ('orders', 'manager')) or (p_what = 'stock' and s.role not in ('stock', 'manager'))
     or (p_what = 'numbers' and s.role <> 'manager') then raise exception 'Ye kaam aapke role mein nahi hai.' using errcode = '42501'; end if;
  return s;
end $$;
revoke all on function public.staff_need(text) from public, anon, authenticated;

-- today's and still open orders (no customer phone or address)
create or replace function public.staff_list_orders()
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare s public.vendor_staff := public.staff_need('orders');
begin
  return coalesce((select jsonb_agg(jsonb_build_object('id', o.id, 'order_number', o.order_number, 'status', o.status, 'channel', coalesce(o.channel, 'app'),
      'fulfilment', o.fulfilment, 'created_at', o.created_at, 'scheduled_for', o.scheduled_for, 'total', o.total_amount, 'payment_method', o.payment_method,
      'note', coalesce(o.cooking_instructions, o.notes),
      'items', (select jsonb_agg(jsonb_build_object('name', i.product_name, 'size', i.variant_label, 'quantity', i.quantity, 'note', i.custom_note) order by i.created_at)
                  from public.order_items i where i.order_id = o.id)) order by o.created_at desc)
    from (select * from public.orders x where x.vendor_id = s.vendor_id
            and (x.created_at >= date_trunc('day', now() at time zone 'Asia/Kolkata') at time zone 'Asia/Kolkata'
                 or x.status in ('pending', 'confirmed', 'preparing', 'ready'))
          order by x.created_at desc limit 150) o), '[]'::jsonb);
end $$;
revoke all on function public.staff_list_orders() from public, anon, authenticated;
grant execute on function public.staff_list_orders() to authenticated;

-- only the kitchen and packing steps: accepted -> preparing -> ready
create or replace function public.staff_set_order_status(p_order_id uuid, p_status text)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare s public.vendor_staff := public.staff_need('orders'); o public.orders; v_was text;
begin
  select * into o from public.orders where id = p_order_id and vendor_id = s.vendor_id for update;
  if o.id is null then raise exception 'Order nahi mila.'; end if;
  if not ((o.status::text, p_status) in (('confirmed', 'preparing'), ('preparing', 'ready'))) then
    raise exception 'Staff order ko "%" se "%" nahi kar sakte. Ye owner karega.', o.status, p_status;
  end if;
  -- the order guards let server code through; this is server code that checked the staff member above
  v_was := current_setting('sndmart.internal_checkout', true);
  perform set_config('sndmart.internal_checkout', 'true', true);
  update public.orders set status = p_status::public.order_status, updated_at = now() where id = o.id;
  perform set_config('sndmart.internal_checkout', coalesce(v_was, 'false'), true);
  -- the status history row is written by the orders trigger; this event says which staff member did it
  perform public.log_order_event(o.id, 'staff_status_changed', 'vendor_staff', auth.uid(), jsonb_build_object('from', o.status::text, 'status', p_status, 'staff', s.name));
  return public.staff_list_orders();
end $$;
revoke all on function public.staff_set_order_status(uuid, text) from public, anon, authenticated;
grant execute on function public.staff_set_order_status(uuid, text) to authenticated;

create or replace function public.staff_list_products()
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare s public.vendor_staff := public.staff_need('stock');
begin
  return coalesce((select jsonb_agg(jsonb_build_object('id', p.id, 'name', p.name, 'unit', p.unit, 'available', p.is_available,
      'stock', coalesce(p.stock_qty, p.stock_quantity), 'category', c.name) order by c.name nulls last, p.name)
    from public.products p left join public.categories c on c.id = p.category_id where p.vendor_id = s.vendor_id and p.is_active), '[]'::jsonb);
end $$;
revoke all on function public.staff_list_products() from public, anon, authenticated;
grant execute on function public.staff_list_products() to authenticated;

-- in stock or not, and the stock count; prices and names stay with the owner
create or replace function public.staff_set_product(p_product_id uuid, p_available boolean, p_stock numeric default null)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare s public.vendor_staff := public.staff_need('stock');
begin
  if p_stock is not null and (p_stock < 0 or p_stock > 1000000) then raise exception 'Stock 0 se 1000000 tak.'; end if;
  update public.products set is_available = coalesce(p_available, is_available),
         stock_qty = case when p_stock is null then stock_qty else p_stock end, updated_at = now()
   where id = p_product_id and vendor_id = s.vendor_id and is_active;
  if not found then raise exception 'Product nahi mila.'; end if;
  return public.staff_list_products();
end $$;
revoke all on function public.staff_set_product(uuid, boolean, numeric) from public, anon, authenticated;
grant execute on function public.staff_set_product(uuid, boolean, numeric) to authenticated;

-- manager: today's count and sales (no wallet, no payouts)
create or replace function public.staff_today()
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare s public.vendor_staff := public.staff_need('numbers'); v_from timestamptz := date_trunc('day', now() at time zone 'Asia/Kolkata') at time zone 'Asia/Kolkata';
begin
  return (select jsonb_build_object('orders', count(*) filter (where status = 'delivered'), 'open', count(*) filter (where status in ('pending', 'confirmed', 'preparing', 'ready', 'out_for_delivery')),
                                    'cancelled', count(*) filter (where status in ('cancelled', 'rejected')), 'sales', coalesce(sum(subtotal) filter (where status = 'delivered'), 0))
            from public.orders where vendor_id = s.vendor_id and created_at >= v_from);
end $$;
revoke all on function public.staff_today() from public, anon, authenticated;
grant execute on function public.staff_today() to authenticated;

insert into public.api_guard_config(endpoint, enabled, per_subject_cooldown_seconds, per_subject_hourly, per_subject_daily, global_hourly, global_daily, est_cost_paise, blocked_message, note)
values ('vendor_staff_join', true, 5, 10, 20, 500, 3000, 0, 'Bahut baar koshish hui. Thodi der baad karein.', 'Staff joining with a code (new account). Subject = phone.')
on conflict (endpoint) do nothing;

commit;
