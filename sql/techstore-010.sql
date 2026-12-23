-- TECHSTORE migration 010: va loi audit cuoi 001-009 (23/12/2026).
-- Chay SAU 009 tren database hien co. Cai moi:
--   001 -> 002 -> 006 -> 007 -> 008 -> 009 -> 010
-- (002 da gop 003+004+005, khong chay rieng 003/004/005).
-- Idempotent, chay lai an toan, khong xoa du lieu.
-- KHONG chay lai 001-008 sau 010: create-or-replace/revoke se ha cap ham
-- va lam mat column grant o muc 1 duoi day.
--
-- Loi va:
-- 1) 008 cap select theo cot cho topup_requests/delivered_accounts
--    (008 dong ~1223-1229) nhung sau do revoke all tren ca bang
--    (dong ~1269) -> PostgreSQL thu hoi luon column privilege, nen
--    authenticated mat quyen doc 2 bang nay (frontend loadTopups +
--    admin list topup bi permission denied). Cap lai dung cot, van
--    khong lo card_payload_encrypted / payload_encrypted.
-- 2) seller_update_product (006/008) khong kiem is_banned/account_type:
--    seller bi ban (hoac da doi sang buyer) van sua duoc san pham da
--    duyet (ton kho/mo ta/danh muc khong qua duyet lai). Them guard
--    giong seller_create_product.
-- 3) handle_new_user: username trong raw_user_meta_data sai dinh dang
--    (check profiles_username_format_008) lam insert profile nem
--    check_violation khong duoc bat -> dang ky auth fail toan bo.
--    Loc username hop le moi luu, display_name cat 200 ky tu.
-- 4) profiles: cap do dai display_name/phone/address (grant update
--    truc tiep cho authenticated truoc day khong gioi han do dai).
--    Constraint NOT VALID: khong quet/pha du lieu cu.
begin;

-- Cong vao: chi chay khi da o 009 (bang ledger co tu 008).
do $$ begin
  if coalesce((select max(version) from public.techstore_schema_migrations), 0) < 9 then
    raise exception 'techstore_migration_010_requires_009';
  end if;
end $$;

-- 1) Column grant topup/delivered (khong cap select toan bang).
revoke all on public.topup_requests, public.delivered_accounts
  from anon, authenticated;
grant select (id, user_id, method, amount, transfer_code, card_carrier,
  card_last4, status, credited_amount, reviewed_by, reviewed_at,
  review_note, idempotency_key, created_at)
  on public.topup_requests to authenticated;
grant select (id, order_id, user_id, inventory_account_id, delivered_at)
  on public.delivered_accounts to authenticated;

-- 2) seller_update_product: them guard seller/khong bi ban, giu nguyen
-- phan con lai cua ban 008.
create or replace function public.seller_update_product(
  p_product_id bigint,p_name text,p_price bigint,p_stock_qty int,
  p_category text default 'Khac',p_description text default null,p_image_url text default null
) returns public.products language plpgsql security definer set search_path=public as $$
declare v_row public.products; v_old public.products;
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;
  if not exists (select 1 from public.profiles
                 where id=auth.uid() and not is_banned
                   and (account_type='seller' or is_admin)) then
    raise exception 'seller_only'; end if;
  select * into v_old from public.products where id=p_product_id and seller_id=auth.uid() for update;
  if not found then raise exception 'product_not_found_or_not_owned'; end if;
  if p_name is null or coalesce(trim(p_name),'')='' or length(p_name)>200 then raise exception 'missing_name'; end if;
  if p_price is null or p_price<=0 or p_price>1000000000 then raise exception 'invalid_price'; end if;
  if p_stock_qty is null or p_stock_qty<0 or p_stock_qty>100000 then raise exception 'invalid_stock'; end if;
  if length(coalesce(p_category,''))>100 or length(coalesce(p_description,''))>2000 or length(coalesce(p_image_url,''))>2000 then raise exception 'invalid_product_info'; end if;
  if p_image_url is not null and p_image_url<>'' and p_image_url !~ '^https://' then raise exception 'image_url_must_be_https'; end if;
  update public.products set name=trim(p_name),price=p_price,stock_qty=p_stock_qty,
    category=coalesce(nullif(trim(p_category),''),'Khac'),description=left(p_description,2000),
    image_url=nullif(p_image_url,''),
    status=case when status='approved' and (name<>trim(p_name) or price<>p_price or coalesce(image_url,'')<>coalesce(nullif(p_image_url,''),'')) then 'pending' else status end,
    is_active=case when status='approved' and (name<>trim(p_name) or price<>p_price or coalesce(image_url,'')<>coalesce(nullif(p_image_url,''),'')) then false else is_active end,
    updated_at=now() where id=p_product_id returning * into v_row;
  return v_row;
end $$;
revoke all on function public.seller_update_product(bigint,text,bigint,int,text,text,text)
  from public, anon;
grant execute on function public.seller_update_product(bigint,text,bigint,int,text,text,text)
  to authenticated;

-- 3) handle_new_user: username sai dinh dang thi bo qua (null), khong
-- lam fail dang ky; display_name cat 200 ky tu.
create or replace function public.handle_new_user()
returns trigger language plpgsql security definer set search_path = public as $$
declare v_username text;
begin
  v_username := nullif(new.raw_user_meta_data->>'username','');
  if v_username is not null
     and not (length(v_username) between 3 and 50
              and v_username ~ '^[A-Za-z0-9_.-]+$') then
    v_username := null;
  end if;
  begin
    insert into public.profiles(id, username, display_name, account_type)
    values (new.id, v_username,
      left(nullif(new.raw_user_meta_data->>'display_name',''), 200),
      case when new.raw_user_meta_data->>'account_type'='seller'
           then 'seller' else 'buyer' end)
    on conflict (id) do nothing;
  exception when unique_violation then
    insert into public.profiles(id, display_name, account_type)
    values (new.id,
      left(nullif(new.raw_user_meta_data->>'display_name',''), 200),
      case when new.raw_user_meta_data->>'account_type'='seller'
           then 'seller' else 'buyer' end)
    on conflict (id) do nothing;
  end;
  insert into public.wallets(user_id) values (new.id)
  on conflict (user_id) do nothing;
  return new;
end $$;
revoke all on function public.handle_new_user() from public, anon, authenticated;

-- 4) Gioi han do dai cot profile sua truc tiep duoc.
do $$ begin
  alter table public.profiles add constraint profiles_display_name_len_010
    check (display_name is null or length(display_name) <= 200) not valid;
exception when duplicate_object then null; end $$;
do $$ begin
  alter table public.profiles add constraint profiles_phone_len_010
    check (phone is null or length(phone) <= 30) not valid;
exception when duplicate_object then null; end $$;
do $$ begin
  alter table public.profiles add constraint profiles_address_len_010
    check (address is null or length(address) <= 500) not valid;
exception when duplicate_object then null; end $$;

insert into public.techstore_schema_migrations(version,name,note)
values(10,'010_fix_column_grants_seller_ban',
       'restore topup/delivered column grants revoked by 008; seller_update ban guard; signup username sanitize; profile length bounds')
on conflict(version) do update set name=excluded.name, note=excluded.note;

commit;

-- Kiem chung: topup_cols=14, delivered_cols=5, payload_exposed=0.
select 'fix_010_ok' as ket_qua,
  (select max(version) from public.techstore_schema_migrations) as migration_version,
  (select count(*) from information_schema.column_privileges
    where table_schema='public' and table_name='topup_requests'
      and grantee='authenticated' and privilege_type='SELECT') as topup_cols,
  (select count(*) from information_schema.column_privileges
    where table_schema='public' and table_name='delivered_accounts'
      and grantee='authenticated' and privilege_type='SELECT') as delivered_cols,
  (case when has_column_privilege('authenticated',
          'public.topup_requests','card_payload_encrypted','select')
        or has_column_privilege('authenticated',
          'public.delivered_accounts','payload_encrypted','select')
        or has_table_privilege('authenticated',
          'public.topup_requests','select')
        or has_table_privilege('authenticated',
          'public.delivered_accounts','select')
        then 1 else 0 end) as payload_exposed,
  (select count(*) from pg_proc p join pg_namespace n on n.oid=p.pronamespace
    where n.nspname='public' and p.proname='seller_update_product'
      and pg_get_functiondef(p.oid) like '%seller_only%') as seller_ban_guard;
