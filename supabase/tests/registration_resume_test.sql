-- Tests for 20261231140000_registration_resume_one_number.sql (drafts, resume, submit, one number in three apps, admin list).
-- Run on a local copy or a branch, NEVER on production:
--   psql "$BRANCH_DB_URL" -v ON_ERROR_STOP=1 -f supabase/tests/registration_resume_test.sql
-- Everything runs inside one transaction and is rolled back at the end.
\set ON_ERROR_STOP 1
\pset tuples_only on
begin;
create schema if not exists t;
grant usage, create on schema t to anon, authenticated, service_role;
create table t.ids(k text primary key, id uuid);
grant select, insert on t.ids to anon, authenticated, service_role;
create or replace function t.id(p text) returns uuid language sql stable as $$ select id from t.ids where k = p $$;
create or replace function t.eq(label text, got anyelement, want anyelement) returns text language plpgsql as $$
begin if got is distinct from want then raise exception 'FAIL %: got %, want %', label, got, want; end if; raise notice 'ok  %', label; return 'ok'; end $$;
create or replace function t.fails(label text, q text, want text) returns text language plpgsql as $$
declare hit text;
begin
  begin execute q; exception when others then hit := sqlerrm; end;
  if hit is null then raise exception 'FAIL %: no error', label; end if;
  if position(lower(want) in lower(hit)) = 0 then raise exception 'FAIL %: wrong error: %', label, hit; end if;
  raise notice 'ok  %', label; return 'ok';
end $$;
create or replace function t.as_user(k text, s text default null) returns void language plpgsql as $$ begin
  perform set_config('request.jwt.claims', json_build_object('sub', t.id(k), 'role', 'authenticated', 'session_id', t.id(s))::text, true); end $$;
-- runs one insert / update as the current user and gives back the text of its "returning"
create or replace function t.dml(q text) returns text language plpgsql as $$ declare r text; begin execute q into r; return r; end $$;
grant execute on all functions in schema t to anon, authenticated, service_role;

-- ---------- fixtures ----------
insert into t.ids select k, gen_random_uuid() from unnest(array['city','city2','closed','anil','bina','chand','deva','esha','fake','admin','cadmin','cadmin2','cat','s1','s2','s3','s4','s5']) k;
update public.cities set status = 'inactive';
insert into public.cities(id, name, status) values (t.id('city'), 'Test City', 'active'), (t.id('closed'), 'Closed City', 'inactive');
insert into public.store_categories(id, key, name, template, is_active) values (t.id('cat'), 'test_kirana', 'Kirana & Grocery', 'standard', true);
insert into auth.users(id, phone, phone_confirmed_at) values (t.id('anil'), '919000000101', now()), (t.id('bina'), '919000000102', now()), (t.id('chand'), '919000000103', now()),
  (t.id('deva'), '919000000104', now()), (t.id('esha'), '919000000105', null), (t.id('fake'), '919000000106', now()), (t.id('admin'), '919000000107', now()), (t.id('cadmin'), '919000000108', now()), (t.id('cadmin2'), '919000000109', now());
insert into public.profiles(id, full_name, phone, role, is_active, city_id) values
  (t.id('anil'), null, '919000000101', 'customer', true, null), (t.id('bina'), 'Bina', '919000000102', 'customer', true, t.id('city')), (t.id('chand'), 'Chand', '919000000103', 'customer', true, t.id('city')),
  (t.id('deva'), 'Deva', '919000000104', 'customer', true, t.id('city')), (t.id('esha'), 'Esha', '919000000105', 'customer', true, null), (t.id('fake'), 'Fake', '919000000106', 'customer', true, t.id('city')),
  (t.id('admin'), 'Super', '919000000107', 'super_admin', true, null), (t.id('cadmin'), 'City Admin', '919000000108', 'city_admin', true, t.id('city')), (t.id('cadmin2'), 'Other Admin', '919000000109', 'city_admin', true, null)
  on conflict (id) do update set full_name = excluded.full_name, role = excluded.role, city_id = excluded.city_id;
insert into public.city_admins(user_id, city_id) values (t.id('cadmin'), t.id('city'));
insert into storage.objects(bucket_id, name) select 'vendor-kyc-documents', t.id('anil') || f from unnest(array['/aadhar-1.jpg', '/food-license-1.jpg']) f;
insert into storage.objects(bucket_id, name) select 'vendor-kyc-documents', t.id('chand') || f from unnest(array['/aadhar-1.jpg', '/food-license-1.jpg']) f;
insert into storage.objects(bucket_id, name) select 'delivery-partner-kyc-documents', t.id(u) || f from unnest(array['bina', 'chand', 'deva']) u, unnest(array['/aadhar-1.jpg', '/license-1.jpg']) f;
insert into auth.sessions(id, user_id) select t.id(s), t.id('chand') from unnest(array['s1', 's2', 's3', 's4']) s;
insert into auth.sessions(id, user_id) values (t.id('s5'), t.id('bina'));
delete from public.registration_drafts;

set local role anon;
select t.fails('without a login nothing opens', $$select public.registration_get('vendor')$$, 'permission denied');
select t.fails('the admin list is closed without a login', $$select public.admin_incomplete_applications()$$, 'permission denied');
set local role authenticated;

-- ---------- a new shop owner ----------
select t.as_user('anil');
select t.eq('a new number has no application', public.registration_get('vendor')->>'status', 'none');
select t.eq('looking does not start one', (public.registration_get('vendor')->'data')::text, '{}');
select t.fails('the table itself is closed', 'select * from public.registration_drafts', 'permission denied');
select t.fails('an unknown kind', $$select public.registration_get('rider')$$, 'Unknown application type');
select t.eq('tapping "Register" starts the draft', public.registration_get('vendor', true)->>'status', 'draft');
select t.eq('it starts at step 1', (public.registration_get('vendor')->>'step')::int, 1);
select t.eq('the login number comes along', public.registration_get('vendor')->>'phone', '+919000000101');
select t.eq('step 1 is saved', (public.registration_save('vendor', 2, jsonb_build_object('owner_name', ' Anil Kumar ', 'shop_name', 'Anil Kirana', 'whatsapp', '90000 00201', 'vendor_type', 'grocery', 'store_category_id', t.id('cat'), 'city_id', t.id('city'), 'role', 'super_admin', 'commission_percent', 0))->>'saved')::boolean, true);
select t.eq('the same number goes on at step 2', (public.registration_get('vendor')->>'step')::int, 2);
select t.eq('the name is there again', public.registration_get('vendor')->'data'->>'owner_name', 'Anil Kumar');
select t.eq('unknown fields are dropped', public.registration_get('vendor')->'data' ? 'commission_percent' or public.registration_get('vendor')->'data' ? 'role', false);
select t.eq('opening it again keeps the draft', public.registration_get('vendor', true)->'data'->>'shop_name', 'Anil Kirana');
select t.eq('what is missing', (public.registration_get('vendor')->'missing')::text, '["Address", "Location on the map", "Shop licence", "Aadhaar card"]');
select t.eq('odd values are dropped, not refused', (public.registration_save('vendor', 9, '{"owner_name": {"a": 1}, "shop_name": "X", "city_id": "abc", "latitude": "999", "longitude": "12; drop", "opening_time": "29:00", "vendor_type": "casino"}'::jsonb)->>'saved')::boolean, true);
select t.eq('only the shop name stayed', (public.registration_get('vendor')->'data')::text, '{"shop_name": "X"}');
select t.eq('the step stays inside the form', (public.registration_get('vendor')->>'step')::int, 3);
select t.eq('a strange body is an empty form', (public.registration_save('vendor', 1, '[1,2]'::jsonb)->>'saved')::boolean, true);
select t.eq('somebody else''s document does not count', (public.registration_save('vendor', 3, jsonb_build_object('aadhaar_path', t.id('chand') || '/aadhar-1.jpg', 'license_path', t.id('anil') || '/not-there.jpg'))->'missing')::text like '%Aadhaar card%', true);
select t.fails('an incomplete application is not sent', $$select public.registration_submit('vendor', '{"shop_name":"Anil Kirana"}')$$, 'Still missing: Owner name, City, Address');

create or replace function t.shop(p_user text, extra jsonb default '{}') returns jsonb language sql stable as $$
  select jsonb_build_object('owner_name', 'Anil Kumar', 'shop_name', 'Anil Kirana', 'whatsapp', '9000000201', 'vendor_type', 'grocery', 'store_category_id', t.id('cat'), 'city_id', t.id('city'), 'address', '4 Station Road, Test City',
    'latitude', 15.76, 'longitude', 76.75, 'opening_time', '08:00', 'closing_time', '21:30:00', 'license_path', t.id(p_user) || '/food-license-1.jpg', 'aadhaar_path', t.id(p_user) || '/aadhar-1.jpg') || extra $$;
select t.eq('documents are remembered', (public.registration_save('vendor', 3, t.shop('anil'))->'missing')::text, '[]');
select t.eq('the documents come back after a restart', public.registration_get('vendor')->'data'->>'aadhaar_path', t.id('anil') || '/aadhar-1.jpg');

-- ---------- the admin sees it ----------
select t.fails('a normal person does not see the list', 'select public.admin_incomplete_applications()', 'Only an admin');
select t.fails('and cannot mark anything', format('select public.admin_incomplete_application_mark(%L, %L, %L)', t.id('anil'), 'vendor', 'remove'), 'cannot change');
select t.as_user('deva');
select t.eq('a new delivery partner starts', public.registration_get('partner', true)->>'status', 'draft');
select t.eq('name and city from the customer app are filled in', public.registration_get('partner')->'data', jsonb_build_object('name', 'Deva', 'city_id', t.id('city')));
select t.as_user('esha');
select t.eq('someone without a city', public.registration_get('partner', true)->>'status', 'draft');
select t.as_user('cadmin');
select t.eq('city admin: one shop', (public.admin_incomplete_applications()->>'vendors')::int, 1);
select t.eq('city admin: two partners (one without a city, there is only one city)', (public.admin_incomplete_applications()->>'partners')::int, 2);
select t.eq('the number to call', (public.admin_incomplete_applications(p_kind => 'vendor')->'rows'->0->>'phone'), '+919000000101');
select t.eq('the kind of shop', (public.admin_incomplete_applications(p_kind => 'vendor')->'rows'->0->>'shop_type'), 'Kirana & Grocery');
select t.eq('both documents are in', (public.admin_incomplete_applications(p_kind => 'vendor')->'rows'->0->>'documents')::int, 2);
select t.eq('what the partner still has to do', (public.admin_incomplete_applications(p_search => 'deva')->'rows'->0->'missing')::text, '["Vehicle type", "Vehicle number", "Aadhaar card", "Driving licence"]');
select t.eq('search by number', (public.admin_incomplete_applications(p_search => '0000 104')->>'partners')::int, 1);
select t.eq('search with nothing found', jsonb_array_length(public.admin_incomplete_applications(p_search => 'zzzz')->'rows'), 0);
select t.eq('paging', jsonb_array_length(public.admin_incomplete_applications(p_limit => 1, p_offset => 2)->'rows'), 1);
select t.eq('called', (public.admin_incomplete_application_mark(t.id('deva'), 'partner', 'contacted', 'Will send the licence tomorrow')->>'ok')::boolean, true);
select t.eq('the note is there', (public.admin_incomplete_applications(p_search => 'deva')->'rows'->0->>'note'), 'Will send the licence tomorrow');
select t.eq('who called', (public.admin_incomplete_applications(p_search => 'deva')->'rows'->0->>'contacted_by'), 'City Admin');
select t.eq('removed from the list', (public.admin_incomplete_application_mark(t.id('deva'), 'partner', 'remove')->>'ok')::boolean, true);
select t.eq('gone', (public.admin_incomplete_applications(p_search => 'deva')->>'partners')::int, 0);
select t.eq('still under "removed"', (public.admin_incomplete_applications(p_search => 'deva', p_removed => true)->>'partners')::int, 1);
select t.fails('an unknown action', format('select public.admin_incomplete_application_mark(%L, %L, %L)', t.id('deva'), 'partner', 'explode'), 'Unknown action');
select t.as_user('deva');
select t.eq('the person goes on', (public.registration_save('partner', 2, jsonb_build_object('name', 'Deva', 'city_id', t.id('city'), 'vehicle_type', 'bike'))->>'saved')::boolean, true);
select t.as_user('cadmin');
select t.eq('and is back on the list, with the note', (public.admin_incomplete_applications(p_search => 'deva')->'rows'->0->>'note'), 'Will send the licence tomorrow');
select t.as_user('cadmin2');
select t.fails('an admin of no city sees nothing', 'select public.admin_incomplete_applications()', 'Only an admin');
reset role;
insert into public.cities(id, name, status) values (t.id('city2'), 'Second City', 'active');
insert into public.city_admins(user_id, city_id) values (t.id('cadmin2'), t.id('city2'));
set local role authenticated;
select t.eq('the admin of another city sees no foreign application', (public.admin_incomplete_applications()->>'vendors')::int + (public.admin_incomplete_applications()->>'partners')::int, 0);
select t.fails('and cannot touch it', format('select public.admin_incomplete_application_mark(%L, %L, %L)', t.id('anil'), 'vendor', 'remove'), 'cannot change');
select t.eq('asking for the other city gives nothing', (public.admin_incomplete_applications(p_city_id => t.id('city'))->>'vendors')::int, 0);
select t.as_user('cadmin');
select t.eq('with two cities, one without a city goes to the super admin', (public.admin_incomplete_applications()->>'partners')::int, 1);
select t.as_user('admin');
select t.eq('the super admin sees all', (public.admin_incomplete_applications()->>'partners')::int, 2);
select t.eq('or one city', (public.admin_incomplete_applications(p_city_id => t.id('city'))->>'partners')::int, 1);

-- ---------- sending the shop ----------
select t.as_user('anil');
select t.fails('a closed city', format('select public.registration_submit(%L, %L)', 'vendor', t.shop('anil', jsonb_build_object('city_id', t.id('closed')))), 'not open in this city');
select t.fails('a wrong WhatsApp number', format('select public.registration_submit(%L, %L)', 'vendor', t.shop('anil', '{"whatsapp":"12345"}')), '10-digit WhatsApp');
select t.eq('the shop is sent and pending', public.registration_submit('vendor', t.shop('anil'))->>'approval_status', 'pending');
select t.eq('contact number, hours and category', (select phone || ' ' || opening_time || ' ' || closing_time || ' ' || (requested_store_category_id = t.id('cat')) || ' ' || commission_percent::int from public.vendors where user_id = t.id('anil')), '+919000000201 08:00:00 21:30:00 true 15');
select t.eq('sending twice makes no second shop', public.registration_submit('vendor', t.shop('anil', '{"shop_name":"Anil Super Kirana"}'))->>'name', 'Anil Super Kirana');
select t.eq('one row', (select count(*)::int from public.vendors where user_id = t.id('anil')), 1);
select t.eq('the state is pending now', public.registration_get('vendor')->>'status', 'pending');
select t.eq('a late auto-save does nothing', (public.registration_save('vendor', 1, '{"shop_name":"Late"}')->>'saved')::boolean, false);
select t.eq('the person is a vendor now', (select role::text || ' ' || full_name from public.profiles where id = t.id('anil')), 'vendor Anil Kumar');
reset role;
select t.eq('the draft is gone', (select count(*)::int from public.registration_drafts where user_id = t.id('anil')), 0);
select t.eq('the city admin got one message', (select count(*)::int from public.notifications where user_id = t.id('cadmin') and title = 'New Vendor Application'), 1);
update public.vendors set approval_status = 'rejected', rejection_reason = 'Photo not clear', is_active = false where user_id = t.id('anil');
set local role authenticated;
select t.as_user('anil');
select t.eq('rejected, with the reason', (select x->>'status' || ': ' || (x->>'reason') from public.registration_get('vendor') x), 'rejected: Photo not clear');
select t.eq('the old answers are filled in', (select x->'data'->>'shop_name' || ' ' || (x->'data'->>'closing_time') || ' ' || (x->'missing')::text from public.registration_get('vendor') x), 'Anil Super Kirana 21:30 []');
select t.eq('corrected and sent again', (select x->>'approval_status' || ' ' || (x->>'is_active') || ' ' || coalesce(x->>'rejection_reason', '-') from public.registration_submit('vendor', t.shop('anil')) x), 'pending true -');
reset role;
select t.eq('the city admin hears about it', (select count(*)::int from public.notifications where user_id = t.id('cadmin') and title = 'Vendor Applied Again'), 1);
update public.vendors set approval_status = 'approved' where user_id = t.id('anil');
set local role authenticated;
select t.eq('approved: sending again changes nothing', public.registration_submit('vendor', t.shop('anil', '{"shop_name":"Hacked"}'))->>'name', 'Anil Kirana');

-- ---------- a shop made by hand through the API ----------
select t.as_user('fake');
select t.eq('a self-made "approved" shop is only an application', t.dml($q$insert into public.vendors(user_id, name, city_id, approval_status, commission_percent, is_featured, store_verified, vendor_type)
  values (t.id('fake'), 'Quick Shop', t.id('city'), 'approved', 0, true, true, 'hotel') returning approval_status || ' ' || commission_percent::int || ' ' || is_featured || ' ' || store_verified$q$), 'pending 15 false false');
select t.fails('and there is only one', format('insert into public.vendors(user_id, name, city_id) values (%L, %L, %L)', t.id('fake'), 'Second', t.id('city')), 'already have a shop');
select t.fails('no shop for somebody else', format('insert into public.vendors(user_id, name, city_id) values (%L, %L, %L)', t.id('bina'), 'Not mine', t.id('city')), '');
select t.as_user('cadmin');
select t.eq('a city admin still adds shops directly', t.dml($q$insert into public.vendors(name, city_id, approval_status, commission_percent) values ('Direct Shop', t.id('city'), 'approved', 12) returning approval_status || ' ' || commission_percent::int$q$), 'approved 12');

-- ---------- delivery partners ----------
create or replace function t.rider(p_user text, extra jsonb default '{}') returns jsonb language sql stable as $$
  select jsonb_build_object('name', 'Bina', 'city_id', t.id('city'), 'vehicle_type', 'scooter', 'vehicle_number', 'ka 36-ab 1234', 'aadhaar_path', t.id(p_user) || '/aadhar-1.jpg', 'licence_path', t.id(p_user) || '/license-1.jpg') || extra $$;
select t.as_user('bina');
select t.fails('a bike needs a licence', format('select public.registration_submit(%L, %L)', 'partner', t.rider('bina') - 'licence_path'), 'Driving licence');
select t.eq('a cycle does not', (select x->>'vehicle_number' || ' ' || (x->>'driving_licence_url') from public.registration_submit('partner', (t.rider('bina', '{"vehicle_type":"cycle"}') - 'licence_path') - 'vehicle_number') x), 'CYCLE cycle_exempt');
select t.eq('corrected while it waits: the same row', (select x->>'vehicle_number' || ' ' || (x->>'phone') || ' ' || (x->>'approval_status') from public.registration_submit('partner', t.rider('bina')) x), 'KA36AB1234 +919000000102 pending');
select t.eq('one partner row', (select count(*)::int from public.delivery_partners where user_id = t.id('bina')), 1);
select t.eq('the role', (select role::text from public.profiles where id = t.id('bina')), 'delivery_partner');
select t.eq('a direct update cannot approve', t.dml($q$update public.delivery_partners set approval_status = 'approved', total_deliveries = 900 where user_id = t.id('bina') returning approval_status || ' ' || total_deliveries$q$), 'pending 0');
reset role;
select t.as_user('admin');
update public.delivery_partners set approval_status = 'rejected', rejection_reason = 'Blurred', is_active = false where user_id = t.id('bina');
set local role authenticated;
select t.as_user('bina');
select t.eq('a rejected partner cannot approve either', t.dml($q$update public.delivery_partners set approval_status = 'approved', is_active = true where user_id = t.id('bina') returning approval_status || ' ' || is_active$q$), 'rejected false');
select t.eq('rejected and corrected', (select x->>'approval_status' || ' ' || (x->>'is_active') || ' ' || coalesce(x->>'rejection_reason', '-') from public.registration_submit('partner', t.rider('bina')) x), 'pending true -');
reset role;
select t.eq('the city admin hears about the partner', (select count(*)::int from public.notifications where user_id = t.id('cadmin') and title = 'Delivery Partner Applied Again'), 1);
select t.as_user('admin');
update public.delivery_partners set approval_status = 'approved' where user_id = t.id('bina');
set local role authenticated;
select t.as_user('bina');
select t.eq('an approved partner cannot move to another city', t.dml($q$update public.delivery_partners set city_id = t.id('city2'), approval_status = 'pending' where user_id = t.id('bina') returning (city_id = t.id('city'))::text || ' ' || approval_status$q$), 'true approved');
select t.fails('no second row for an approved partner', format('insert into public.delivery_partners(user_id, name, city_id) values (%L, %L, %L)', t.id('bina'), 'Again', t.id('city')), 'already a Sndmart delivery partner');
select t.as_user('esha');
select t.fails('the number must be confirmed', format('select public.registration_submit(%L, %L)', 'partner', t.rider('bina')), 'Verify your mobile number');

-- ---------- the shop logs in with another number ----------
select t.as_user('deva');
select t.eq('no shop of this number', public.registration_get('vendor')->>'other_login', null);
reset role;
update public.vendors set phone = '9000000104' where user_id = t.id('anil');
set local role authenticated;
select t.eq('it is the contact number of a shop with another login', public.registration_get('vendor')->>'other_login', '0101');

-- ---------- one person, three apps ----------
select t.as_user('chand');
select t.eq('Chand is a customer', (public.ensure_customer_profile('Chand', '+919000000103', null, t.id('city'))).role::text, 'customer');
select t.eq('opens a shop', public.registration_submit('vendor', t.shop('chand', '{"shop_name":"Chand Store","whatsapp":""}'))->>'phone', '+919000000103');
select t.eq('and delivers too', public.registration_submit('partner', t.rider('chand', '{"name":"Chand"}'))->>'approval_status', 'pending');
select t.eq('main role stays with the shop', (select role::text from public.profiles where id = t.id('chand')), 'vendor');
select t.eq('all three roles', (select string_agg(role::text, ',' order by role::text) from public.user_role_memberships where user_id = t.id('chand') and is_active), 'customer,delivery_partner,vendor');
select t.eq('still a customer for ordering', public.has_app_role('customer'), true);
select t.as_user('chand', 's1'); select t.eq('customer app', (public.app_session_start('customer')->>'closed')::int, 0);
select t.as_user('chand', 's2'); select t.eq('vendor app', (public.app_session_start('vendor')->>'closed')::int, 0);
select t.as_user('chand', 's3'); select t.eq('partner app: nothing is closed', (public.app_session_start('partner')->>'closed')::int, 0);
select t.as_user('chand', 's4'); select t.eq('vendor app on a new phone closes the old vendor phone', (public.app_session_start('vendor')->>'closed')::int, 1);
select t.eq('again: nothing more', (public.app_session_start('vendor')->>'closed')::int, 0);
select t.as_user('chand', 's5'); select t.eq('a session of somebody else is not taken', (public.app_session_start('vendor')->>'closed')::int, 0);
select t.fails('an unknown app', $$select public.app_session_start('admin')$$, 'Unknown app');
reset role;
select t.eq('customer, partner and the new vendor phone are still signed in', (select string_agg(i.k, ',' order by i.k) from auth.sessions s join t.ids i on i.id = s.id where s.user_id = t.id('chand')), 's1,s3,s4');
select t.eq('Bina is untouched', (select count(*)::int from auth.sessions where user_id = t.id('bina')), 1);
delete from auth.users where id = t.id('deva');
select t.eq('a deleted account takes its draft along', (select count(*)::int from public.registration_drafts where user_id = t.id('deva')), 0);
select t.eq('internal helpers are closed', (select count(*)::int from pg_proc p where p.pronamespace = 'public'::regnamespace and (p.proname like 'registration\_%' or p.proname like '%incomplete_application%' or p.proname = 'app_session_start')
  and (has_function_privilege('anon', p.oid, 'execute') or (has_function_privilege('authenticated', p.oid, 'execute') and p.proname not in ('registration_get', 'registration_save', 'registration_submit', 'app_session_start', 'admin_incomplete_applications', 'admin_incomplete_application_mark')))), 0);
rollback;
