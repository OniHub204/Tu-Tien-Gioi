-- ============================================================
-- TECHSTORE 005 — Cap quyen admin cho tai khoan test
-- Project: TECH-STORE-SHOP
-- Email test: techstore-admin-mxzvbh48a2f9d6@example.com
-- Idempotent: chay lai khong loi, khong xoa du lieu.
-- Chi chay trong Supabase SQL Editor cua project TECH-STORE-SHOP.
-- Tai khoan phai dang ky truoc trong Supabase Auth.
-- ============================================================

do $$
declare
  v_user_id uuid;
begin
  select u.id
    into v_user_id
    from auth.users u
   where lower(u.email) = lower('techstore-admin-mxzvbh48a2f9d6@example.com')
   limit 1;

  if v_user_id is null then
    raise exception 'test_admin_user_not_found: hay dang ky tai khoan test truoc roi chay lai SQL 005';
  end if;

  insert into public.profiles (id, username, display_name, is_admin, is_banned)
  values (
    v_user_id,
    'techstore-admin-mxzvbh48a2f9d6',
    'TECHSTORE Admin Test',
    true,
    false
  )
  on conflict (id) do update
     set is_admin = true,
         is_banned = false,
         updated_at = now();

  insert into public.wallets (user_id)
  values (v_user_id)
  on conflict (user_id) do nothing;
end $$;

-- Kiem chung: phai tra ve dung 1 dong, is_admin = true, is_banned = false.
select
  u.email,
  p.id as profile_id,
  p.username,
  p.display_name,
  p.is_admin,
  p.is_banned,
  p.updated_at
from auth.users u
join public.profiles p on p.id = u.id
where lower(u.email) = lower('techstore-admin-mxzvbh48a2f9d6@example.com');
