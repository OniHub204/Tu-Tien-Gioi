-- TECHSTORE 008: tach idempotency (frontend) + NULL/JSON/overflow validation
-- + audit cuoi RLS/RPC grants/race/escrow/refund.
-- Chay SAU 007 tren database hien co. Cai moi: 001 -> 002 -> 006 -> 007 -> 008
-- (002 da gop 003+004+005, khong chay rieng 003/004/005).
-- KHONG chay lai migration cu hon sau 008: create-or-replace se ha cap ham.
-- 008 chay lai duoc (idempotent) va khong xoa du lieu.
begin;
create extension if not exists pgcrypto;

-- Sua drift DB that: profiles KHONG co cot role/email. Quyen admin nam o
-- profiles.is_admin (+ is_banned). Dinh nghia lai 2 ham nay TRUOC moi policy
-- dung is_admin() de ghi de ban cu tham chieu cot role khong ton tai neu co tren DB.
alter table public.profiles
  add column if not exists is_admin boolean not null default false,
  add column if not exists is_banned boolean not null default false,
  add column if not exists account_type text not null default 'buyer',
  add column if not exists phone text,
  add column if not exists address text;
create or replace function public.is_admin()
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce((select p.is_admin and not p.is_banned
                   from public.profiles p where p.id = auth.uid()), false);
$$;
revoke all on function public.is_admin() from public;
grant execute on function public.is_admin() to anon, authenticated;
create or replace function public.handle_new_user()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  begin
    insert into public.profiles(id, username, display_name, account_type)
    values (new.id, nullif(new.raw_user_meta_data->>'username',''),
      nullif(new.raw_user_meta_data->>'display_name',''),
      case when new.raw_user_meta_data->>'account_type'='seller'
           then 'seller' else 'buyer' end)
    on conflict (id) do nothing;
  exception when unique_violation then
    insert into public.profiles(id, display_name, account_type)
    values (new.id, nullif(new.raw_user_meta_data->>'display_name',''),
      case when new.raw_user_meta_data->>'account_type'='seller'
           then 'seller' else 'buyer' end)
    on conflict (id) do nothing;
  end;
  insert into public.wallets(user_id) values (new.id)
  on conflict (user_id) do nothing;
  return new;
end $$;
revoke all on function public.handle_new_user() from public, anon, authenticated;
drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.handle_new_user();

-- Ledger phien ban migration: tu 008 tro di co moc kiem chung trong DB.
-- Cac dong 001-007 chi ghi nhan khi 008 chay tren DB da di dung thu tu tren;
-- nguoi trien khai phai doi chieu marker fix_00x_ok truoc khi chay 008.
create table if not exists public.techstore_schema_migrations (
  version int primary key check (version > 0),
  name text not null,
  applied_at timestamptz not null default now(),
  note text
);
alter table public.techstore_schema_migrations enable row level security;
drop policy if exists "migration ledger admin read" on public.techstore_schema_migrations;
create policy "migration ledger admin read" on public.techstore_schema_migrations
  for select using (public.is_admin());
revoke all on public.techstore_schema_migrations from anon, authenticated;
grant select on public.techstore_schema_migrations to authenticated;
insert into public.techstore_schema_migrations(version,name,note) values
  (1,'001_schema','recorded at 008; verify marker before deploy'),
  (2,'002_techstore_marketplace','includes 003+004+005'),
  (3,'003_fix_shop_orders_rls_recursion','included in 002 fresh install'),
  (4,'004_order_state_machine','included in 002 fresh install'),
  (5,'005_seller_escrow_refund_reserve','included in 002 fresh install'),
  (6,'006_final_hardening','fix_006_ok verified on TECH-STORE-SHOP 23/12/2026'),
  (7,'007_null_idempotency_debt_consistency','fix_007_ok verified on TECH-STORE-SHOP 23/12/2026')
on conflict (version) do nothing;

-- Gioi han du lieu moi ghi (not valid: khong quet/pha du lieu cu, van chan
-- ban ghi moi vuot gioi han; validate sau khi doi soat du lieu cu neu can).
do $$ begin
  alter table public.products add constraint products_price_bound_008
    check (price >= 0 and price <= 1000000000) not valid;
exception when duplicate_object then null; end $$;
do $$ begin
  alter table public.products add constraint products_stock_bound_008
    check (stock_qty >= 0 and stock_qty <= 100000) not valid;
exception when duplicate_object then null; end $$;
do $$ begin
  alter table public.shop_orders add constraint shop_orders_total_bound_008
    check (total_price >= 0 and total_price <= 1000000000000) not valid;
exception when duplicate_object then null; end $$;
do $$ begin
  alter table public.withdrawals add constraint withdrawals_amount_bound_008
    check (amount >= 300000 and amount <= 1000000000000) not valid;
exception when duplicate_object then null; end $$;



-- ---------- checkout_cart: tach SQL NULL / JSON null / type / overflow ----------
create or replace function public.checkout_cart(
  p_items jsonb, p_payment_method text, p_idempotency_key text,
  p_note text default null, p_shipping_name text default null,
  p_shipping_phone text default null, p_shipping_address text default null
) returns public.shop_orders
language plpgsql security definer set search_path = public as $$
declare
  v_order public.shop_orders; v_total numeric := 0; v_total_bigint bigint;
  v_balance bigint; v_fp text; v_legacy_fp text; v_canonical text;
  v_type text; v_len int; v_total_qty bigint := 0; v record; e jsonb;
  v_pid_text text; v_qty_text text;
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;
  if exists (select 1 from public.profiles where id = auth.uid() and is_banned) then
    raise exception 'account_banned'; end if;
  if p_payment_method is null then raise exception 'invalid_payment_method'; end if;
  if p_payment_method not in ('balance','paylater','transfer') then
    raise exception 'invalid_payment_method'; end if;
  if p_idempotency_key is null or coalesce(trim(p_idempotency_key),'') = ''
     or length(p_idempotency_key) > 200 then
    raise exception 'missing_idempotency_key'; end if;

  -- Tach ro tung truong hop NULL/type TRUOC khi goi jsonb_array_length.
  if p_items is null then raise exception 'invalid_items'; end if;          -- SQL NULL
  if p_items = 'null'::jsonb then raise exception 'invalid_items'; end if;  -- JSON null
  v_type := jsonb_typeof(p_items);
  if v_type is distinct from 'array' then raise exception 'invalid_items'; end if;
  v_len := jsonb_array_length(p_items);
  if v_len = 0 or v_len > 50 then raise exception 'invalid_items'; end if;

  for e in select value from jsonb_array_elements(p_items) loop
    if e is null or e = 'null'::jsonb or jsonb_typeof(e) is distinct from 'object' then
      raise exception 'invalid_items'; end if;
    if not (e ? 'product_id') or not (e ? 'quantity') then
      raise exception 'invalid_items'; end if;
    if (e->'product_id') = 'null'::jsonb or (e->'quantity') = 'null'::jsonb then
      raise exception 'invalid_items'; end if;
    v_pid_text := e->>'product_id';
    v_qty_text := e->>'quantity';
    -- Chi chap nhan so nguyen duong dang thap phan (khong 1e3, 1.0, -1, +1).
    if v_pid_text is null or v_pid_text !~ '^[0-9]+$'
       or v_qty_text is null or v_qty_text !~ '^[0-9]+$' then
      raise exception 'invalid_items'; end if;
    -- product_id phai vua bigint: so sanh do dai/chuoi TRUOC khi cast.
    if length(v_pid_text) > 19
       or (length(v_pid_text) = 19 and v_pid_text > '9223372036854775807') then
      raise exception 'invalid_items'; end if;
    if v_pid_text::bigint <= 0 then raise exception 'invalid_items'; end if;
    -- quantity tung dong <= 100: chan chuoi dai truoc khi cast int.
    if length(v_qty_text) > 3 or v_qty_text::int <= 0 or v_qty_text::int > 100 then
      raise exception 'invalid_quantity'; end if;
    v_total_qty := v_total_qty + v_qty_text::int;
    if v_total_qty > 5000 then raise exception 'invalid_quantity'; end if;
  end loop;

  if coalesce(trim(p_shipping_name),'')='' or coalesce(trim(p_shipping_phone),'')=''
     or coalesce(trim(p_shipping_address),'')=''
     or length(coalesce(p_note,'')) > 1000 or length(p_shipping_name) > 200
     or length(p_shipping_phone) > 30 or length(p_shipping_address) > 500 then
    raise exception 'invalid_shipping_info'; end if;

  -- Khoa theo buyer truoc (rate-limit + chong tao don song song), roi khoa key.
  perform pg_advisory_xact_lock(hashtextextended(auth.uid()::text||':checkout-user',0));
  perform pg_advisory_xact_lock(hashtextextended(auth.uid()::text||':checkout:'||p_idempotency_key,0));

  -- Fingerprint chuan hoa theo dong da gop (thu tu/dong trung khong lam doi
  -- payload); van chap nhan fingerprint md5 cu cua 006/007 khi retry don dang do.
  select string_agg(product_id::text||':'||quantity::text, ',' order by product_id)
    into v_canonical
  from (select (x->>'product_id')::bigint as product_id,
               sum((x->>'quantity')::int)::int as quantity
        from jsonb_array_elements(p_items) x group by 1) g;
  v_fp := encode(digest(v_canonical||'|'||p_payment_method||'|'||coalesce(p_note,'')||'|'||
    coalesce(p_shipping_name,'')||'|'||coalesce(p_shipping_phone,'')||'|'||
    coalesce(p_shipping_address,''),'sha256'),'hex');
  v_legacy_fp := md5(p_items::text||'|'||p_payment_method||'|'||coalesce(p_note,'')||'|'||
    coalesce(p_shipping_name,'')||'|'||coalesce(p_shipping_phone,'')||'|'||
    coalesce(p_shipping_address,''));

  select * into v_order from public.shop_orders
   where buyer_id = auth.uid() and idempotency_key = p_idempotency_key;
  if found then
    if v_order.checkout_fingerprint is not null
       and v_order.checkout_fingerprint <> v_fp
       and v_order.checkout_fingerprint <> v_legacy_fp then
      raise exception 'idempotency_key_reused_with_different_payload'; end if;
    return v_order;
  end if;
  if (select count(*) from public.shop_orders
       where buyer_id = auth.uid() and created_at > now() - interval '1 hour') >= 30 then
    raise exception 'too_many_orders'; end if;

  for v in
    select (x->>'product_id')::bigint as product_id,
           sum((x->>'quantity')::int)::int as quantity
    from jsonb_array_elements(p_items) x group by 1 order by 1
  loop
    if v.quantity <= 0 or v.quantity > 100 then raise exception 'invalid_quantity'; end if;
    perform 1 from public.products
     where id = v.product_id and is_active and status = 'approved'
       and price >= 0 and price <= 1000000000
       and seller_id is distinct from auth.uid()
     for update;
    if not found then raise exception 'product_not_found_or_inactive'; end if;
  end loop;

  select coalesce(sum(p.price::numeric * g.quantity),0) into v_total
  from (select (x->>'product_id')::bigint as pid,
               sum((x->>'quantity')::int) as quantity
        from jsonb_array_elements(p_items) x group by 1) g
  join public.products p on p.id = g.pid;
  if v_total < 0 or v_total > 1000000000000 then raise exception 'invalid_total'; end if;
  v_total_bigint := v_total::bigint;
  if exists (
    select 1 from (select (x->>'product_id')::bigint as pid,
                          sum((x->>'quantity')::int) as quantity
                   from jsonb_array_elements(p_items) x group by 1) g
    join public.products p on p.id = g.pid where p.stock_qty < g.quantity
  ) then raise exception 'out_of_stock'; end if;

  if p_payment_method = 'balance' then
    insert into public.wallets(user_id) values (auth.uid()) on conflict (user_id) do nothing;
    select balance into v_balance from public.wallets where user_id = auth.uid() for update;
    if exists(select 1 from public.wallets where user_id=auth.uid() and refund_debt>0) then
      raise exception 'seller_refund_debt_open'; end if;
    if coalesce(v_balance,0) < v_total_bigint then raise exception 'insufficient_balance'; end if;
  end if;

  insert into public.shop_orders(buyer_id,total_price,payment_method,payment_status,note,
    shipping_name,shipping_phone,shipping_address,idempotency_key,checkout_fingerprint)
  values (auth.uid(),v_total_bigint,p_payment_method,
    case when p_payment_method='balance' then 'paid' else 'pending' end,
    p_note,p_shipping_name,p_shipping_phone,p_shipping_address,p_idempotency_key,v_fp)
  on conflict (buyer_id,idempotency_key) do nothing returning * into v_order;
  if v_order.id is null then
    select * into v_order from public.shop_orders
     where buyer_id=auth.uid() and idempotency_key=p_idempotency_key;
    if v_order.checkout_fingerprint is not null
       and v_order.checkout_fingerprint <> v_fp
       and v_order.checkout_fingerprint <> v_legacy_fp then
      raise exception 'idempotency_key_reused_with_different_payload'; end if;
    return v_order;
  end if;

  for v in
    select p.id,p.seller_id,p.name,p.price,g.quantity
    from (select (x->>'product_id')::bigint as pid,
                 sum((x->>'quantity')::int)::int as quantity
          from jsonb_array_elements(p_items) x group by 1) g
    join public.products p on p.id = g.pid
    order by p.id
  loop
    update public.products
       set stock_qty = stock_qty - v.quantity, updated_at = now()
     where id = v.id and stock_qty >= v.quantity;
    if not found then raise exception 'out_of_stock'; end if;
    insert into public.shop_order_items(order_id,product_id,seller_id,product_name,unit_price,quantity)
    values (v_order.id,v.id,v.seller_id,v.name,v.price,v.quantity);
  end loop;

  if p_payment_method='balance' and v_total_bigint > 0 then
    update public.wallets
       set balance=balance-v_total_bigint,total_spent=total_spent+v_total_bigint,
           version=version+1,updated_at=now()
     where user_id=auth.uid() and balance>=v_total_bigint
     returning balance into v_balance;
    if v_balance is null then raise exception 'insufficient_balance'; end if;
    insert into public.wallet_ledger(user_id,delta,balance_after,kind,reference_type,reference_id,idempotency_key)
    values (auth.uid(),-v_total_bigint,v_balance,'purchase','shop_order',v_order.id::text,'shop-order-'||v_order.id::text);
    perform public.credit_shop_sellers(v_order.id);
  end if;
  return v_order;
end $$;


-- create_topup_request: khoa theo user chong vuot pending khi song song + gioi han do dai
create or replace function public.create_topup_request(
  p_method text,p_amount bigint,p_idempotency_key text,p_transfer_code text default null,
  p_card_carrier text default null,p_card_last4 text default null,p_card_payload_encrypted text default null
) returns public.topup_requests language plpgsql security definer set search_path=public as $$
declare v_row public.topup_requests;
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;
  if p_idempotency_key is null or coalesce(trim(p_idempotency_key),'')='' or length(p_idempotency_key)>200 then raise exception 'missing_idempotency_key'; end if;
  perform pg_advisory_xact_lock(hashtextextended(auth.uid()::text||':topup-user',0));
  perform pg_advisory_xact_lock(hashtextextended(auth.uid()::text||':topup:'||p_idempotency_key,0));
  select * into v_row from public.topup_requests where user_id=auth.uid() and idempotency_key=p_idempotency_key;
  if found then
    if v_row.method is distinct from p_method
       or v_row.amount is distinct from p_amount
       or v_row.transfer_code is distinct from left(p_transfer_code,200)
       or v_row.card_carrier is distinct from p_card_carrier
       or v_row.card_last4 is distinct from p_card_last4
       or v_row.card_payload_encrypted is distinct from p_card_payload_encrypted then
      raise exception 'idempotency_key_reused_with_different_payload';
    end if;
    return v_row;
  end if;
  if exists(select 1 from public.profiles where id=auth.uid() and is_banned) then raise exception 'account_banned'; end if;
  if p_method is null or p_method not in ('bank','momo','card') then raise exception 'invalid_method'; end if;
  if p_amount is null or p_amount < 10000 or p_amount > 100000000 then raise exception 'invalid_amount'; end if;
  if (p_method in ('bank','momo') and coalesce(trim(p_transfer_code),'')='')
     or (p_method='card' and (coalesce(trim(p_card_carrier),'')=''
         or p_card_last4 is null or coalesce(trim(p_card_payload_encrypted),'')='')) then
    raise exception 'invalid_topup_info'; end if;
  if length(coalesce(p_transfer_code,'')) > 200 or length(coalesce(p_card_carrier,'')) > 50
     or length(coalesce(p_card_payload_encrypted,'')) > 10000
     or (p_card_last4 is not null and p_card_last4 !~ '^[0-9]{4}$') then
    raise exception 'invalid_topup_info'; end if;
  if (select count(*) from public.topup_requests where user_id=auth.uid() and status='pending') >= 10 then raise exception 'too_many_pending_topups'; end if;
  insert into public.topup_requests(user_id,method,amount,transfer_code,card_carrier,card_last4,card_payload_encrypted,idempotency_key)
  values(auth.uid(),p_method,p_amount,left(p_transfer_code,200),p_card_carrier,p_card_last4,p_card_payload_encrypted,p_idempotency_key)
  on conflict(user_id,idempotency_key) do nothing returning * into v_row;
  if v_row.id is null then
    select * into v_row from public.topup_requests where user_id=auth.uid() and idempotency_key=p_idempotency_key;
    if v_row.method is distinct from p_method or v_row.amount is distinct from p_amount
       or v_row.transfer_code is distinct from left(p_transfer_code,200)
       or v_row.card_carrier is distinct from p_card_carrier
       or v_row.card_last4 is distinct from p_card_last4
       or v_row.card_payload_encrypted is distinct from p_card_payload_encrypted then
      raise exception 'idempotency_key_reused_with_different_payload';
    end if;
  end if;
  return v_row;
end $$;

-- request_withdrawal: tran so tien chong overflow (payload/concurrent da co advisory+wallet lock)
create or replace function public.request_withdrawal(p_amount bigint,p_payout_info text,p_idempotency_key text)
returns public.withdrawals language plpgsql security definer set search_path=public as $$
declare v_row public.withdrawals; v_balance bigint; v_debt bigint;
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;
  if p_idempotency_key is null or coalesce(trim(p_idempotency_key),'')='' or length(p_idempotency_key)>200 then raise exception 'missing_idempotency_key'; end if;
  perform pg_advisory_xact_lock(hashtextextended(auth.uid()::text||':withdraw:'||p_idempotency_key,0));
  select * into v_row from public.withdrawals where user_id=auth.uid() and idempotency_key=p_idempotency_key;
  if found then
    if v_row.amount is distinct from p_amount
       or v_row.payout_info is distinct from trim(p_payout_info) then
      raise exception 'idempotency_key_reused_with_different_payload';
    end if;
    return v_row;
  end if;
  if not exists(select 1 from public.profiles where id=auth.uid() and not is_banned and (account_type='seller' or is_admin)) then raise exception 'seller_only'; end if;
  if p_amount is null or p_amount<300000 then raise exception 'withdrawal_min_300000'; end if;
  if p_amount>1000000000000 then raise exception 'invalid_amount'; end if;
  if coalesce(trim(p_payout_info),'')='' or length(p_payout_info)>500 then raise exception 'missing_payout_info'; end if;
  select balance,refund_debt into v_balance,v_debt from public.wallets where user_id=auth.uid() for update;
  if coalesce(v_debt,0)>0 then raise exception 'seller_refund_debt_open'; end if;
  if coalesce(v_balance,0)<p_amount then raise exception 'insufficient_balance'; end if;
  insert into public.withdrawals(user_id,amount,payout_info,idempotency_key)
  values(auth.uid(),p_amount,trim(p_payout_info),p_idempotency_key) returning * into v_row;
  update public.wallets set balance=balance-p_amount,version=version+1,updated_at=now()
  where user_id=auth.uid() returning balance into v_balance;
  insert into public.wallet_ledger(user_id,delta,balance_after,kind,reference_type,reference_id,idempotency_key)
  values(auth.uid(),-p_amount,v_balance,'withdrawal','withdrawal',v_row.id::text,'withdrawal-'||v_row.id::text);
  return v_row;
end $$;

-- release_shop_escrow: p_force NULL khong duoc thanh giai ngan som
create or replace function public.release_shop_escrow(p_order_id bigint,p_force boolean default false)
returns int language plpgsql security definer set search_path=public as $$
declare v_order public.shop_orders; v_hold record; v_debt record; v_offset bigint; v_credit bigint; v_balance bigint; v_count int:=0; v_wallet_debt bigint; v_table_debt bigint;
begin
  select * into v_order from public.shop_orders where id=p_order_id for update;
  if not found then raise exception 'order_not_found'; end if;
  if v_order.fulfillment_status<>'delivered' then raise exception 'escrow_release_requires_delivered:%',v_order.fulfillment_status; end if;
  for v_hold in select * from public.seller_escrow_holds where order_id=p_order_id and status='held' order by seller_id for update loop
    if not coalesce(p_force,false) and (v_hold.release_at is null or v_hold.release_at>now()) then continue; end if;
    insert into public.wallets(user_id) values(v_hold.seller_id) on conflict(user_id) do nothing;
    select refund_debt into v_wallet_debt from public.wallets where user_id=v_hold.seller_id for update;
    select coalesce(sum(remaining),0) into v_table_debt
      from public.seller_refund_debts
      where seller_id=v_hold.seller_id and status='open';
    if v_wallet_debt is distinct from v_table_debt
       or exists(select 1 from public.seller_refund_debts
                 where seller_id=v_hold.seller_id
                   and ((status='open' and remaining<=0) or (status='settled' and remaining<>0))) then
      raise exception 'refund_debt_mismatch:seller=% wallet=% table=%',v_hold.seller_id,v_wallet_debt,v_table_debt;
    end if;
    v_credit:=v_hold.secured_amount;
    for v_debt in select * from public.seller_refund_debts where seller_id=v_hold.seller_id and status='open' and remaining>0 order by created_at,id for update loop
      exit when v_credit<=0;
      v_offset:=least(v_credit,v_debt.remaining);
      update public.seller_refund_debts set remaining=remaining-v_offset,
        status=case when remaining-v_offset=0 then 'settled' else 'open' end,updated_at=now() where id=v_debt.id;
      update public.wallets set refund_debt=refund_debt-v_offset,updated_at=now()
        where user_id=v_hold.seller_id and refund_debt>=v_offset;
      if not found then raise exception 'refund_debt_mismatch:seller=% offset=%',v_hold.seller_id,v_offset; end if;
      insert into public.escrow_ledger(order_id,seller_id,event,amount,idempotency_key)
      values(p_order_id,v_hold.seller_id,'debt_offset',v_offset,'debt-offset-'||p_order_id::text||'-'||v_debt.id::text)
      on conflict(seller_id,idempotency_key) do nothing;
      v_credit:=v_credit-v_offset;
    end loop;
    insert into public.wallets(user_id) values(v_hold.seller_id) on conflict(user_id) do nothing;
    update public.wallets set pending_balance=pending_balance-v_hold.secured_amount,
      balance=balance+v_credit,version=version+1,updated_at=now()
    where user_id=v_hold.seller_id and pending_balance>=v_hold.secured_amount returning balance into v_balance;
    if v_balance is null then raise exception 'escrow_pending_balance_mismatch'; end if;
    if v_credit>0 then
      insert into public.wallet_ledger(user_id,delta,balance_after,kind,reference_type,reference_id,idempotency_key)
      values(v_hold.seller_id,v_credit,v_balance,'sale','shop_order',p_order_id::text,'sale-release-'||p_order_id::text)
      on conflict(user_id,idempotency_key) do nothing;
    end if;
    insert into public.escrow_ledger(order_id,seller_id,event,amount,idempotency_key)
    values(p_order_id,v_hold.seller_id,'release',v_hold.secured_amount,'escrow-release-'||p_order_id::text)
    on conflict(seller_id,idempotency_key) do nothing;
    update public.seller_escrow_holds set status='released',released_at=now(),updated_at=now() where id=v_hold.id;
    v_count:=v_count+1;
  end loop;
  return v_count;
end $$;

-- hold_shop_sellers: bo qua amount=0, ghi escrow_ledger hold
create or replace function public.hold_shop_sellers(p_order_id bigint)
returns void language plpgsql security definer set search_path = public as $$
declare v record; v_order public.shop_orders; v_hold_id bigint;
begin
  select * into v_order from public.shop_orders where id = p_order_id;
  if not found then return; end if;
  for v in
    select seller_id, sum(unit_price::numeric * quantity)::bigint as amount
    from public.shop_order_items
    where order_id = p_order_id and seller_id is not null
    group by seller_id order by seller_id
  loop
    -- Don cu da cong thang vao vi truoc 005 (co sale-order- trong so cai)
    -- thi khong giu them lan hai; backfill o cuoi file xu ly cac don do.
    if exists (select 1 from public.wallet_ledger
               where user_id = v.seller_id
                 and idempotency_key = 'sale-order-' || p_order_id::text) then
      continue;
    end if;
    if v.amount <= 0 then continue; end if; -- san pham 0d: khong tao hold amount=0
    if v.amount > 1000000000000 then raise exception 'invalid_total'; end if;
    insert into public.wallets(user_id) values (v.seller_id)
    on conflict (user_id) do nothing;
    insert into public.seller_escrow_holds(
        order_id, seller_id, amount, secured_amount, status, release_at)
    values (p_order_id, v.seller_id, v.amount, v.amount, 'held',
        case when v_order.fulfillment_status = 'delivered'
             then now() + interval '3 days' end)
    on conflict (order_id, seller_id) do nothing
    returning id into v_hold_id;
    if v_hold_id is not null then
      update public.wallets
      set pending_balance = pending_balance + v.amount,
          version = version + 1, updated_at = now()
      where user_id = v.seller_id;
      insert into public.escrow_ledger(order_id,seller_id,event,amount,idempotency_key)
      values(p_order_id,v.seller_id,'hold',v.amount,'escrow-hold-'||p_order_id::text)
      on conflict(seller_id,idempotency_key) do nothing;
    end if;
  end loop;
end $$;

-- admin_review_shop_order: p_action NULL + tru pending chinh xac + ledger refund/debt
create or replace function public.admin_review_shop_order(
  p_order_id bigint, p_action text
) returns public.shop_orders
language plpgsql security definer set search_path = public as $$
declare
  v_order public.shop_orders; v_balance bigint; v record;
  v_hold public.seller_escrow_holds; v_unsecured bigint;
  v_deduct bigint; v_debt bigint;
begin
  if not public.is_admin() then raise exception 'admin_only'; end if;
  if p_action is null or p_action not in ('confirm','ship','deliver','mark_paid','cancel') then
    raise exception 'invalid_action';
  end if;
  select * into v_order from public.shop_orders where id = p_order_id for update;
  if not found then raise exception 'order_not_found'; end if;
  if v_order.fulfillment_status = 'cancelled' then raise exception 'order_cancelled'; end if;

  if p_action = 'confirm' then
    if v_order.fulfillment_status <> 'pending' then
      raise exception 'invalid_order_transition:%->confirmed', v_order.fulfillment_status;
    end if;
    update public.shop_orders
    set fulfillment_status = 'confirmed', updated_at = now()
    where id = p_order_id returning * into v_order;

  elsif p_action = 'ship' then
    if v_order.fulfillment_status <> 'confirmed' then
      raise exception 'invalid_order_transition:%->shipping', v_order.fulfillment_status;
    end if;
    update public.shop_orders
    set fulfillment_status = 'shipping', updated_at = now()
    where id = p_order_id returning * into v_order;

  elsif p_action = 'deliver' then
    if v_order.fulfillment_status <> 'shipping' then
      raise exception 'invalid_order_transition:%->delivered', v_order.fulfillment_status;
    end if;
    if v_order.payment_status not in ('pending','paid') then
      raise exception 'invalid_payment_transition:%->paid', v_order.payment_status;
    end if;
    -- Thu tien khi giao: doanh thu vao escrow, chua rut duoc.
    if v_order.payment_status = 'pending' then
      perform public.hold_shop_sellers(p_order_id);
      perform public.record_platform_revenue(p_order_id);
    end if;
    update public.shop_orders
    set fulfillment_status = 'delivered', payment_status = 'paid', updated_at = now()
    where id = p_order_id returning * into v_order;
    -- Bat dau dem thoi gian cho doi soat 3 ngay ke tu luc giao.
    update public.seller_escrow_holds
    set release_at = now() + interval '3 days', updated_at = now()
    where order_id = p_order_id and status = 'held' and release_at is null;

  elsif p_action = 'mark_paid' then
    -- Thu tien truoc khi giao xong: chi ghi nhan escrow, KHONG cong vi
    -- rut duoc, nguoi ban khong rut duoc doanh thu don chua giao.
    if v_order.payment_status <> 'pending'
       or v_order.fulfillment_status not in ('pending','confirmed','shipping') then
      raise exception 'invalid_payment_transition:%/%->paid',
        v_order.fulfillment_status, v_order.payment_status;
    end if;
    perform public.hold_shop_sellers(p_order_id);
    perform public.record_platform_revenue(p_order_id);
    update public.shop_orders
    set payment_status = 'paid', updated_at = now()
    where id = p_order_id returning * into v_order;

  elsif p_action = 'cancel' then
    if v_order.fulfillment_status = 'delivered' then
      raise exception 'order_delivered';
    end if;
    if v_order.fulfillment_status not in ('pending','confirmed','shipping') then
      raise exception 'invalid_order_transition:%->cancelled', v_order.fulfillment_status;
    end if;
    -- Hoan ton kho dung 1 lan (don cancelled chan huy lan 2).
    update public.products p set stock_qty = p.stock_qty + i.quantity, updated_at = now()
    from (select product_id, sum(quantity) as quantity
          from public.shop_order_items
          where order_id = p_order_id and product_id is not null
          group by product_id) i
    where p.id = i.product_id;
    if v_order.payment_status = 'paid' then
      -- Thu hoi doanh thu tung nguoi ban: phan dang giu trong escrow thi
      -- go giu; phan cu da cong thang va da rut (khong thu hoi duoc) thi
      -- tru toi da so du hien co, phan thieu ghi no hoan tien. Khong bao
      -- gio lam am vi va khong chan hoan tien nguoi mua.
      for v in
        select seller_id, sum(unit_price::numeric * quantity)::bigint as amount
        from public.shop_order_items
        where order_id = p_order_id and seller_id is not null
        group by seller_id order by seller_id
      loop
        select * into v_hold from public.seller_escrow_holds
        where order_id = p_order_id and seller_id = v.seller_id for update;
        if found and v_hold.status = 'held' then
          update public.wallets
          set pending_balance = pending_balance - v_hold.secured_amount,
              version = version + 1, updated_at = now()
          where user_id = v.seller_id and pending_balance >= v_hold.secured_amount;
          if not found then
            raise exception 'escrow_pending_balance_mismatch:seller=%', v.seller_id;
          end if;
          insert into public.escrow_ledger(order_id,seller_id,event,amount,idempotency_key)
          values(p_order_id,v.seller_id,'refund',v_hold.secured_amount,'escrow-refund-'||p_order_id::text)
          on conflict(seller_id,idempotency_key) do nothing;
          update public.seller_escrow_holds
          set status = 'refunded', refunded_at = now(), updated_at = now()
          where id = v_hold.id;
          v_unsecured := v.amount - v_hold.secured_amount;
        elsif found and v_hold.status = 'refunded' then
          v_unsecured := 0;
        else
          -- Khong co escrow: don cu da cong thang vao vi truoc 005
          -- (hoac chua ghi nhan). Chi thu hoi neu so cai chung minh da cong.
          if exists (select 1 from public.wallet_ledger
                     where user_id = v.seller_id
                       and idempotency_key = 'sale-order-' || p_order_id::text)
             and not exists (select 1 from public.wallet_ledger
                     where user_id = v.seller_id
                       and idempotency_key = 'sale-refund-' || p_order_id::text) then
            v_unsecured := v.amount;
          else
            v_unsecured := 0;
          end if;
        end if;
        if v_unsecured > 0 then
          insert into public.wallets(user_id) values (v.seller_id)
          on conflict (user_id) do nothing;
          select balance into v_balance from public.wallets
          where user_id = v.seller_id for update;
          v_deduct := least(coalesce(v_balance, 0), v_unsecured);
          v_debt := v_unsecured - v_deduct;
          if v_deduct > 0 then
            update public.wallets
            set balance = balance - v_deduct, version = version + 1, updated_at = now()
            where user_id = v.seller_id returning balance into v_balance;
            insert into public.wallet_ledger(user_id, delta, balance_after, kind,
                reference_type, reference_id, idempotency_key)
            values (v.seller_id, -v_deduct, v_balance, 'refund',
                'shop_order', p_order_id::text, 'sale-refund-' || p_order_id::text)
            on conflict (user_id, idempotency_key) do nothing;
          end if;
          if v_debt > 0 then
            insert into public.seller_refund_debts(order_id, seller_id, amount, remaining)
            values (p_order_id, v.seller_id, v_debt, v_debt)
            on conflict (order_id, seller_id) do nothing;
            if found then
              update public.wallets
              set refund_debt = refund_debt + v_debt, updated_at = now()
              where user_id = v.seller_id;
              insert into public.escrow_ledger(order_id,seller_id,event,amount,idempotency_key)
              values(p_order_id,v.seller_id,'debt_created',v_debt,'debt-created-'||p_order_id::text)
              on conflict(seller_id,idempotency_key) do nothing;
            end if;
          end if;
        end if;
      end loop;
      -- Hoan nguoi mua du, dung 1 lan, ke ca khi nguoi ban da rut tien.
      insert into public.wallets(user_id) values (v_order.buyer_id)
      on conflict (user_id) do nothing;
      if v_order.total_price > 0 and v_order.payment_method = 'balance'
         and not exists (select 1 from public.wallet_ledger
                     where user_id = v_order.buyer_id
                       and idempotency_key = 'shop-refund-' || p_order_id::text) then
        update public.wallets
        set balance = balance + v_order.total_price, version = version + 1, updated_at = now()
        where user_id = v_order.buyer_id returning balance into v_balance;
        insert into public.wallet_ledger(user_id, delta, balance_after, kind,
            reference_type, reference_id, idempotency_key)
        values (v_order.buyer_id, v_order.total_price, v_balance, 'refund',
            'shop_order', p_order_id::text, 'shop-refund-' || p_order_id::text)
        on conflict (user_id, idempotency_key) do nothing;
      end if;
    end if;
    insert into public.platform_revenue_ledger(order_id,event,amount,idempotency_key)
    select p_order_id,'refund',amount,'platform-refund-'||p_order_id::text
    from public.platform_revenue_ledger
    where order_id=p_order_id and event='hold'
    on conflict(idempotency_key) do nothing;
    update public.shop_orders
    set fulfillment_status = 'cancelled',
        payment_status = case when payment_status = 'paid' then 'refunded' else 'cancelled' end,
        updated_at = now()
    where id = p_order_id returning * into v_order;
  end if;

  insert into public.admin_logs(admin_id, action, target_type, target_id, detail)
  values (auth.uid(), 'shop_order_' || p_action, 'shop_order', p_order_id::text,
          jsonb_build_object('payment_status', v_order.payment_status,
                             'fulfillment_status', v_order.fulfillment_status));
  return v_order;
end $$;


-- ---------- seller_create_product: NULL/gioi han/https/chong vuot pending ----------
create or replace function public.seller_create_product(
  p_name text, p_price bigint, p_stock_qty int,
  p_category text default 'Khac', p_description text default null,
  p_image_url text default null
) returns public.products
language plpgsql security definer set search_path = public as $$
declare v_row public.products; v_slug text;
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;
  if not exists (select 1 from public.profiles
                 where id = auth.uid() and not is_banned
                   and (account_type = 'seller' or is_admin)) then
    raise exception 'seller_only'; end if;
  if p_name is null or coalesce(trim(p_name),'') = '' or length(p_name) > 200 then
    raise exception 'missing_name'; end if;
  if p_price is null or p_price <= 0 or p_price > 1000000000 then
    raise exception 'invalid_price'; end if;
  if p_stock_qty is null or p_stock_qty < 0 or p_stock_qty > 100000 then
    raise exception 'invalid_stock'; end if;
  if length(coalesce(p_category,'')) > 100 or length(coalesce(p_description,'')) > 2000
     or length(coalesce(p_image_url,'')) > 2000 then
    raise exception 'invalid_product_info'; end if;
  if p_image_url is not null and p_image_url <> '' and p_image_url !~ '^https://' then
    raise exception 'image_url_must_be_https'; end if;
  perform pg_advisory_xact_lock(hashtextextended(auth.uid()::text||':seller-products',0));
  if (select count(*) from public.products
       where seller_id = auth.uid() and status = 'pending') >= 50 then
    raise exception 'too_many_pending_products'; end if;
  v_slug := 'sp-' || substr(md5(auth.uid()::text || gen_random_uuid()::text), 1, 20);
  insert into public.products(slug, name, description, price, image_url,
      is_active, seller_id, category, stock_qty, status)
  values (v_slug, trim(p_name), p_description, p_price, nullif(p_image_url,''),
      false, auth.uid(), coalesce(nullif(trim(p_category),''),'Khac'),
      p_stock_qty, 'pending')
  returning * into v_row;
  return v_row;
end $$;


-- seller_update_product: NULL price/stock/name khong lot qua so sanh
create or replace function public.seller_update_product(
  p_product_id bigint,p_name text,p_price bigint,p_stock_qty int,
  p_category text default 'Khac',p_description text default null,p_image_url text default null
) returns public.products language plpgsql security definer set search_path=public as $$
declare v_row public.products; v_old public.products;
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;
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


-- ---------- Admin review: p_approve NULL khong duoc thanh tu choi/hoan tien ----------
create or replace function public.admin_review_product(p_product_id bigint,p_approve boolean)
returns public.products language plpgsql security definer set search_path=public as $$
declare v_row public.products;
begin
  if not public.is_admin() then raise exception 'admin_only'; end if;
  if p_product_id is null or p_approve is null then raise exception 'invalid_review'; end if;
  update public.products set status=case when p_approve then 'approved' else 'rejected' end,
    is_active=p_approve,updated_at=now()
   where id=p_product_id and status='pending' returning * into v_row;
  if not found then raise exception 'product_not_pending_or_not_found'; end if;
  insert into public.admin_logs(admin_id,action,target_type,target_id,detail)
  values(auth.uid(),case when p_approve then 'product_approve' else 'product_reject' end,
         'product',p_product_id::text,jsonb_build_object('seller_id',v_row.seller_id));
  return v_row;
end $$;

create or replace function public.admin_review_topup(
  p_topup_id bigint, p_approve boolean,
  p_credited_amount bigint default null, p_note text default null
) returns public.topup_requests
language plpgsql security definer set search_path = public as $$
declare v_top public.topup_requests; v_credit bigint; v_balance bigint;
begin
  if not public.is_admin() then raise exception 'admin_only'; end if;
  if p_topup_id is null or p_approve is null then raise exception 'invalid_review'; end if;
  if length(coalesce(p_note,'')) > 1000 then raise exception 'invalid_note'; end if;
  select * into v_top from public.topup_requests where id = p_topup_id for update;
  if not found then raise exception 'topup_not_found'; end if;
  if v_top.status <> 'pending' then
    if (v_top.status='approved' and p_approve) or (v_top.status='rejected' and not p_approve) then
      return v_top; end if;
    raise exception 'topup_already_reviewed:%', v_top.status; end if;
  if not p_approve then
    update public.topup_requests set status='rejected',reviewed_by=auth.uid(),
      reviewed_at=now(),review_note=p_note where id=p_topup_id returning * into v_top;
    insert into public.admin_logs(admin_id,action,target_type,target_id,detail)
    values(auth.uid(),'topup_reject','topup_request',p_topup_id::text,
           jsonb_build_object('user_id',v_top.user_id,'amount',v_top.amount));
    return v_top;
  end if;
  v_credit := coalesce(p_credited_amount, v_top.amount);
  if v_credit <= 0 or v_credit > v_top.amount then
    raise exception 'invalid_credited_amount'; end if;
  insert into public.wallets(user_id) values (v_top.user_id) on conflict (user_id) do nothing;
  update public.wallets set balance=balance+v_credit,total_topup=total_topup+v_credit,
    version=version+1,updated_at=now() where user_id=v_top.user_id returning balance into v_balance;
  insert into public.wallet_ledger(user_id,delta,balance_after,kind,reference_type,reference_id,idempotency_key,note)
  values(v_top.user_id,v_credit,v_balance,'topup','topup_request',p_topup_id::text,'topup-'||p_topup_id::text,p_note);
  update public.topup_requests set status='approved',credited_amount=v_credit,
    reviewed_by=auth.uid(),reviewed_at=now(),review_note=p_note
   where id=p_topup_id returning * into v_top;
  insert into public.admin_logs(admin_id,action,target_type,target_id,detail)
  values(auth.uid(),'topup_approve','topup_request',p_topup_id::text,
         jsonb_build_object('user_id',v_top.user_id,'credited',v_credit));
  return v_top;
end $$;

create or replace function public.admin_review_withdrawal(
  p_withdrawal_id bigint, p_approve boolean, p_note text default null
) returns public.withdrawals
language plpgsql security definer set search_path = public as $$
declare v_row public.withdrawals; v_balance bigint;
begin
  if not public.is_admin() then raise exception 'admin_only'; end if;
  if p_withdrawal_id is null or p_approve is null then raise exception 'invalid_review'; end if;
  if length(coalesce(p_note,'')) > 1000 then raise exception 'invalid_note'; end if;
  select * into v_row from public.withdrawals where id=p_withdrawal_id for update;
  if not found then raise exception 'withdrawal_not_found'; end if;
  if v_row.status <> 'pending' then
    -- Retry dung ket qua da ap dung thi tra trang thai hien tai.
    if (v_row.status='approved' and p_approve) or (v_row.status='rejected' and not p_approve) then
      return v_row; end if;
    raise exception 'withdrawal_already_reviewed:%', v_row.status; end if;
  if p_approve and exists(select 1 from public.wallets
                           where user_id=v_row.user_id and refund_debt>0) then
    raise exception 'seller_refund_debt_open'; end if;
  if p_approve then
    update public.withdrawals set status='approved',reviewed_by=auth.uid(),
      reviewed_at=now(),review_note=p_note where id=p_withdrawal_id returning * into v_row;
  else
    insert into public.wallets(user_id) values(v_row.user_id) on conflict(user_id) do nothing;
    update public.wallets set balance=balance+v_row.amount,version=version+1,updated_at=now()
     where user_id=v_row.user_id returning balance into v_balance;
    insert into public.wallet_ledger(user_id,delta,balance_after,kind,reference_type,reference_id,idempotency_key,note)
    values(v_row.user_id,v_row.amount,v_balance,'withdrawal_refund','withdrawal',
           v_row.id::text,'withdrawal-refund-'||v_row.id::text,p_note);
    update public.withdrawals set status='rejected',reviewed_by=auth.uid(),
      reviewed_at=now(),review_note=p_note where id=p_withdrawal_id returning * into v_row;
  end if;
  insert into public.admin_logs(admin_id,action,target_type,target_id,detail)
  values(auth.uid(),case when p_approve then 'withdrawal_approve' else 'withdrawal_reject' end,
         'withdrawal',p_withdrawal_id::text,
         jsonb_build_object('user_id',v_row.user_id,'amount',v_row.amount));
  return v_row;
end $$;

-- ---------- purchase_product (kho acc so): approved + payload + khoa song song ----------
create or replace function public.purchase_product(
  p_product_id bigint, p_quantity int, p_idempotency_key text
) returns public.orders
language plpgsql security definer set search_path = public as $$
declare v_order public.orders; v_product public.products;
  v_balance bigint; v_total numeric; v_inv record; v_count int := 0;
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;
  if exists (select 1 from public.profiles where id=auth.uid() and is_banned) then
    raise exception 'account_banned'; end if;
  if p_product_id is null or p_product_id <= 0 then raise exception 'invalid_product'; end if;
  if p_quantity is null or p_quantity <= 0 or p_quantity > 100 then
    raise exception 'invalid_quantity'; end if;
  if p_idempotency_key is null or coalesce(trim(p_idempotency_key),'')=''
     or length(p_idempotency_key)>200 then raise exception 'missing_idempotency_key'; end if;
  perform pg_advisory_xact_lock(hashtextextended(auth.uid()::text||':purchase:'||p_idempotency_key,0));
  select * into v_order from public.orders
   where user_id=auth.uid() and idempotency_key=p_idempotency_key;
  if found then
    if v_order.product_id is distinct from p_product_id
       or v_order.quantity is distinct from p_quantity then
      raise exception 'idempotency_key_reused_with_different_payload'; end if;
    return v_order;
  end if;
  select * into v_product from public.products
   where id=p_product_id and is_active and status='approved'
     and price>=0 and price<=1000000000 for share;
  if not found then raise exception 'product_not_found_or_inactive'; end if;
  v_total := v_product.price::numeric * p_quantity;
  if v_total > 1000000000000 then raise exception 'invalid_total'; end if;
  insert into public.wallets(user_id) values(auth.uid()) on conflict(user_id) do nothing;
  select balance into v_balance from public.wallets where user_id=auth.uid() for update;
  if exists(select 1 from public.wallets where user_id=auth.uid() and refund_debt>0) then
    raise exception 'seller_refund_debt_open'; end if;
  if coalesce(v_balance,0) < v_total then raise exception 'insufficient_balance'; end if;
  create temporary table if not exists _picked_inv(id bigint) on commit drop;
  delete from _picked_inv;
  insert into _picked_inv
  select id from public.inventory_accounts
   where product_id=p_product_id and status='available'
   order by id limit p_quantity for update skip locked;
  select count(*) into v_count from _picked_inv;
  if v_count < p_quantity then raise exception 'out_of_stock'; end if;
  insert into public.orders(user_id,product_id,quantity,unit_price,total_price,idempotency_key)
  values(auth.uid(),p_product_id,p_quantity,v_product.price,v_total::bigint,p_idempotency_key)
  returning * into v_order;
  update public.wallets set balance=balance-v_total::bigint,
    total_spent=total_spent+v_total::bigint,version=version+1,updated_at=now()
   where user_id=auth.uid() and balance>=v_total::bigint returning balance into v_balance;
  if v_balance is null then raise exception 'insufficient_balance'; end if;
  if v_total > 0 then
    insert into public.wallet_ledger(user_id,delta,balance_after,kind,reference_type,reference_id,idempotency_key)
    values(auth.uid(),-v_total::bigint,v_balance,'purchase','order',v_order.id::text,'order-'||v_order.id::text);
  end if;
  for v_inv in select i.id,i.payload_encrypted from public.inventory_accounts i
               join _picked_inv p on p.id=i.id loop
    update public.inventory_accounts set status='sold',sold_order_id=v_order.id,sold_at=now()
     where id=v_inv.id and status='available';
    if not found then raise exception 'out_of_stock'; end if;
    insert into public.order_items(order_id,inventory_account_id) values(v_order.id,v_inv.id);
    insert into public.delivered_accounts(order_id,user_id,inventory_account_id,payload_encrypted)
    values(v_order.id,auth.uid(),v_inv.id,v_inv.payload_encrypted);
  end loop;
  return v_order;
end $$;

-- ---------- Admin upsert/inventory/adjust: NULL + payload doi chieu ----------
create or replace function public.admin_upsert_product(
  p_slug text, p_name text, p_price bigint,
  p_description text default null, p_image_url text default null,
  p_is_active boolean default true
) returns public.products
language plpgsql security definer set search_path = public as $$
declare v_row public.products;
begin
  if not public.is_admin() then raise exception 'admin_only'; end if;
  if p_slug is null or coalesce(trim(p_slug),'')='' or length(p_slug)>200
     or p_name is null or coalesce(trim(p_name),'')='' or length(p_name)>200
     or p_price is null or p_price<0 or p_price>1000000000
     or p_is_active is null
     or length(coalesce(p_description,''))>2000
     or length(coalesce(p_image_url,''))>2000 then
    raise exception 'invalid_product_info'; end if;
  if p_image_url is not null and p_image_url<>'' and p_image_url !~ '^https://' then
    raise exception 'image_url_must_be_https'; end if;
  insert into public.products(slug,name,price,description,image_url,is_active,status)
  values(trim(p_slug),trim(p_name),p_price,p_description,nullif(p_image_url,''),p_is_active,'approved')
  on conflict(slug) do update set name=excluded.name,price=excluded.price,
    description=excluded.description,image_url=excluded.image_url,
    is_active=excluded.is_active,status='approved',updated_at=now()
  returning * into v_row;
  insert into public.admin_logs(admin_id,action,target_type,target_id,detail)
  values(auth.uid(),'product_upsert','product',v_row.id::text,
         jsonb_build_object('slug',p_slug,'price',p_price));
  return v_row;
end $$;

create or replace function public.admin_add_inventory(
  p_product_id bigint, p_payload_encrypted text, p_public_note text default null
) returns bigint language plpgsql security definer set search_path = public as $$
declare v_id bigint;
begin
  if not public.is_admin() then raise exception 'admin_only'; end if;
  if p_product_id is null or not exists(select 1 from public.products where id=p_product_id) then
    raise exception 'product_not_found'; end if;
  if p_payload_encrypted is null or coalesce(trim(p_payload_encrypted),'')=''
     or length(p_payload_encrypted)>10000 or length(coalesce(p_public_note,''))>1000 then
    raise exception 'empty_payload'; end if;
  insert into public.inventory_accounts(product_id,payload_encrypted,public_note)
  values(p_product_id,p_payload_encrypted,p_public_note) returning id into v_id;
  insert into public.admin_logs(admin_id,action,target_type,target_id,detail)
  values(auth.uid(),'inventory_add','inventory_account',v_id::text,
         jsonb_build_object('product_id',p_product_id));
  return v_id;
end $$;

create or replace function public.admin_adjust_balance(
  p_user_id uuid,p_delta bigint,p_idempotency_key text,p_note text default null
) returns bigint language plpgsql security definer set search_path=public as $$
declare v_balance bigint; v_key text; v_old public.wallet_ledger;
begin
  if not public.is_admin() then raise exception 'admin_only'; end if;
  if p_user_id is null or p_delta is null or p_delta=0
     or p_delta>1000000000000 or p_delta<-1000000000000 then
    raise exception 'invalid_delta'; end if;
  if p_idempotency_key is null or coalesce(trim(p_idempotency_key),'')=''
     or length(p_idempotency_key)>200 or length(coalesce(p_note,''))>1000 then
    raise exception 'missing_idempotency_key'; end if;
  if not exists(select 1 from public.profiles where id=p_user_id) then
    raise exception 'profile_not_found'; end if;
  v_key := 'admin-adjust:'||p_idempotency_key;
  perform pg_advisory_xact_lock(hashtextextended(p_user_id::text||':'||v_key,0));
  select * into v_old from public.wallet_ledger
   where user_id=p_user_id and idempotency_key=v_key;
  if found then
    if v_old.delta is distinct from p_delta or v_old.note is distinct from p_note then
      raise exception 'idempotency_key_reused_with_different_payload'; end if;
    select balance into v_balance from public.wallets where user_id=p_user_id;
    return v_balance;
  end if;
  insert into public.wallets(user_id) values(p_user_id) on conflict(user_id) do nothing;
  update public.wallets set balance=balance+p_delta,version=version+1,updated_at=now()
   where user_id=p_user_id and balance+p_delta>=0 and balance+p_delta<=1000000000000
   returning balance into v_balance;
  if v_balance is null then raise exception 'insufficient_balance'; end if;
  insert into public.wallet_ledger(user_id,delta,balance_after,kind,reference_type,idempotency_key,note)
  values(p_user_id,p_delta,v_balance,'admin_adjust','admin',v_key,p_note);
  insert into public.admin_logs(admin_id,action,target_type,target_id,detail)
  values(auth.uid(),'balance_adjust','profile',p_user_id::text,
         jsonb_build_object('delta',p_delta,'note',p_note));
  return v_balance;
end $$;

create or replace function public.admin_release_escrow(p_order_id bigint)
returns int language plpgsql security definer set search_path = public as $$
declare v_count int;
begin
  if not public.is_admin() then raise exception 'admin_only'; end if;
  if p_order_id is null then raise exception 'order_not_found'; end if;
  v_count := public.release_shop_escrow(p_order_id, true);
  insert into public.admin_logs(admin_id,action,target_type,target_id,detail)
  values(auth.uid(),'escrow_release','shop_order',p_order_id::text,
         jsonb_build_object('released_holds',v_count));
  return v_count;
end $$;

create or replace function public.release_due_escrows()
returns int language plpgsql security definer set search_path = public as $$
declare v_order_id bigint; v_total int := 0;
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;
  for v_order_id in
    select distinct h.order_id from public.seller_escrow_holds h
    join public.shop_orders o on o.id=h.order_id
    where h.status='held' and o.fulfillment_status='delivered'
      and h.release_at is not null and h.release_at<=now()
      and (public.is_admin() or h.seller_id=auth.uid())
    order by h.order_id limit 100
  loop
    v_total := v_total + public.release_shop_escrow(v_order_id,false);
  end loop;
  return v_total;
end $$;




-- ---------- Audit vong 2: idempotency seller/inventory, privacy, platform ----------
alter table public.products add column if not exists idempotency_key text;
create unique index if not exists products_seller_idempotency_uidx
  on public.products(seller_id, idempotency_key)
  where idempotency_key is not null;
alter table public.inventory_accounts add column if not exists payload_hash text;
update public.inventory_accounts
   set payload_hash = encode(digest(payload_encrypted,'sha256'),'hex')
 where payload_hash is null;
create unique index if not exists inventory_payload_hash_uidx
  on public.inventory_accounts(payload_hash) where payload_hash is not null;

create table if not exists public.platform_revenue_ledger (
  id bigint generated always as identity primary key,
  order_id bigint not null references public.shop_orders(id),
  event text not null check (event in ('hold','refund')),
  amount bigint not null check (amount > 0),
  idempotency_key text not null unique,
  created_at timestamptz not null default now()
);
alter table public.platform_revenue_ledger enable row level security;
drop policy if exists "platform revenue admin read" on public.platform_revenue_ledger;
create policy "platform revenue admin read" on public.platform_revenue_ledger
  for select using (public.is_admin());
revoke all on public.platform_revenue_ledger from anon, authenticated;
grant select on public.platform_revenue_ledger to authenticated;

-- Ghi doanh thu platform (seller_id null) vao so rieng khi hold; huy don ghi refund.
-- (hold_shop_sellers ban tren xu ly seller; ham duoi day boc lai de ghi platform.)
create or replace function public.record_platform_revenue(p_order_id bigint)
returns void language plpgsql security definer set search_path=public as $$
declare v_amount numeric;
begin
  select coalesce(sum(unit_price::numeric*quantity),0) into v_amount
  from public.shop_order_items where order_id=p_order_id and seller_id is null;
  if v_amount > 0 and v_amount <= 1000000000000 then
    insert into public.platform_revenue_ledger(order_id,event,amount,idempotency_key)
    values(p_order_id,'hold',v_amount::bigint,'platform-hold-'||p_order_id::text)
    on conflict(idempotency_key) do nothing;
  end if;
end $$;
revoke all on function public.record_platform_revenue(bigint) from public, anon, authenticated;

-- seller_create_product co idempotency key (bo ham 6 tham so cu).
drop function if exists public.seller_create_product(text,bigint,int,text,text,text);
create or replace function public.seller_create_product(
  p_name text, p_price bigint, p_stock_qty int,
  p_category text default 'Khac', p_description text default null,
  p_image_url text default null, p_idempotency_key text default null
) returns public.products
language plpgsql security definer set search_path = public as $$
declare v_row public.products; v_slug text;
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;
  if not exists (select 1 from public.profiles
                 where id=auth.uid() and not is_banned
                   and (account_type='seller' or is_admin)) then
    raise exception 'seller_only'; end if;
  if p_idempotency_key is not null then
    if coalesce(trim(p_idempotency_key),'')='' or length(p_idempotency_key)>200 then
      raise exception 'missing_idempotency_key'; end if;
    perform pg_advisory_xact_lock(hashtextextended(auth.uid()::text||':seller-product:'||p_idempotency_key,0));
    select * into v_row from public.products
     where seller_id=auth.uid() and idempotency_key=p_idempotency_key;
    if found then
      if v_row.name is distinct from trim(p_name)
         or v_row.price is distinct from p_price
         or v_row.stock_qty is distinct from p_stock_qty then
        raise exception 'idempotency_key_reused_with_different_payload'; end if;
      return v_row;
    end if;
  end if;
  if p_name is null or coalesce(trim(p_name),'')='' or length(p_name)>200 then
    raise exception 'missing_name'; end if;
  if p_price is null or p_price<=0 or p_price>1000000000 then
    raise exception 'invalid_price'; end if;
  if p_stock_qty is null or p_stock_qty<0 or p_stock_qty>100000 then
    raise exception 'invalid_stock'; end if;
  if length(coalesce(p_category,''))>100 or length(coalesce(p_description,''))>2000
     or length(coalesce(p_image_url,''))>2000 then
    raise exception 'invalid_product_info'; end if;
  if p_image_url is not null and p_image_url<>'' and p_image_url !~ '^https://' then
    raise exception 'image_url_must_be_https'; end if;
  perform pg_advisory_xact_lock(hashtextextended(auth.uid()::text||':seller-products',0));
  if (select count(*) from public.products
       where seller_id=auth.uid() and status='pending')>=50 then
    raise exception 'too_many_pending_products'; end if;
  v_slug := 'sp-' || substr(md5(auth.uid()::text || gen_random_uuid()::text),1,20);
  insert into public.products(slug,name,description,price,image_url,is_active,
      seller_id,category,stock_qty,status,idempotency_key)
  values(v_slug,trim(p_name),p_description,p_price,nullif(p_image_url,''),
      false,auth.uid(),coalesce(nullif(trim(p_category),''),'Khac'),
      p_stock_qty,'pending',p_idempotency_key)
  returning * into v_row;
  return v_row;
end $$;

-- admin_review_product: retry dung ket qua + chong bait-and-switch gia.
drop function if exists public.admin_review_product(bigint,boolean);
create or replace function public.admin_review_product(
  p_product_id bigint, p_approve boolean, p_expected_price bigint default null)
returns public.products language plpgsql security definer set search_path=public as $$
declare v_row public.products;
begin
  if not public.is_admin() then raise exception 'admin_only'; end if;
  if p_product_id is null or p_approve is null then raise exception 'invalid_review'; end if;
  select * into v_row from public.products where id=p_product_id for update;
  if not found then raise exception 'product_not_pending_or_not_found'; end if;
  if v_row.status <> 'pending' then
    if (v_row.status='approved' and p_approve) or (v_row.status='rejected' and not p_approve) then
      return v_row; end if;
    raise exception 'product_not_pending_or_not_found';
  end if;
  if p_expected_price is not null and v_row.price is distinct from p_expected_price then
    raise exception 'product_changed_since_review'; end if;
  update public.products set status=case when p_approve then 'approved' else 'rejected' end,
    is_active=p_approve,updated_at=now() where id=p_product_id returning * into v_row;
  insert into public.admin_logs(admin_id,action,target_type,target_id,detail)
  values(auth.uid(),case when p_approve then 'product_approve' else 'product_reject' end,
         'product',p_product_id::text,jsonb_build_object('seller_id',v_row.seller_id,'price',v_row.price));
  return v_row;
end $$;

-- admin_add_inventory: trung payload tra id cu, khong nhap trung acc.
create or replace function public.admin_add_inventory(
  p_product_id bigint, p_payload_encrypted text, p_public_note text default null
) returns bigint language plpgsql security definer set search_path = public as $$
declare v_id bigint; v_hash text;
begin
  if not public.is_admin() then raise exception 'admin_only'; end if;
  if p_product_id is null or not exists(select 1 from public.products where id=p_product_id) then
    raise exception 'product_not_found'; end if;
  if p_payload_encrypted is null or coalesce(trim(p_payload_encrypted),'')=''
     or length(p_payload_encrypted)>10000 or length(coalesce(p_public_note,''))>1000 then
    raise exception 'empty_payload'; end if;
  v_hash := encode(digest(p_payload_encrypted,'sha256'),'hex');
  perform pg_advisory_xact_lock(hashtextextended('inventory:'||v_hash,0));
  select id into v_id from public.inventory_accounts where payload_hash=v_hash;
  if found then return v_id; end if;
  insert into public.inventory_accounts(product_id,payload_encrypted,public_note,payload_hash)
  values(p_product_id,p_payload_encrypted,p_public_note,v_hash) returning id into v_id;
  insert into public.admin_logs(admin_id,action,target_type,target_id,detail)
  values(auth.uid(),'inventory_add','inventory_account',v_id::text,
         jsonb_build_object('product_id',p_product_id));
  return v_id;
end $$;

-- admin_adjust: tra ca key legacy truoc 006 (khong prefix) de khong cong lai.
create or replace function public.admin_adjust_balance(
  p_user_id uuid,p_delta bigint,p_idempotency_key text,p_note text default null
) returns bigint language plpgsql security definer set search_path=public as $$
declare v_balance bigint; v_key text; v_old public.wallet_ledger;
begin
  if not public.is_admin() then raise exception 'admin_only'; end if;
  if p_user_id is null or p_delta is null or p_delta=0
     or p_delta>1000000000000 or p_delta<-1000000000000 then
    raise exception 'invalid_delta'; end if;
  if p_idempotency_key is null or coalesce(trim(p_idempotency_key),'')=''
     or length(p_idempotency_key)>200 or length(coalesce(p_note,''))>1000 then
    raise exception 'missing_idempotency_key'; end if;
  if not exists(select 1 from public.profiles where id=p_user_id) then
    raise exception 'profile_not_found'; end if;
  v_key := 'admin-adjust:'||p_idempotency_key;
  perform pg_advisory_xact_lock(hashtextextended(p_user_id::text||':'||v_key,0));
  select * into v_old from public.wallet_ledger
   where user_id=p_user_id and idempotency_key in (v_key,p_idempotency_key)
   order by (idempotency_key=v_key) desc limit 1;
  if found then
    if v_old.delta is distinct from p_delta then
      raise exception 'idempotency_key_reused_with_different_payload'; end if;
    select balance into v_balance from public.wallets where user_id=p_user_id;
    return v_balance;
  end if;
  insert into public.wallets(user_id) values(p_user_id) on conflict(user_id) do nothing;
  update public.wallets set balance=balance+p_delta,version=version+1,updated_at=now()
   where user_id=p_user_id and balance+p_delta>=0 and balance+p_delta<=1000000000000
   returning balance into v_balance;
  if v_balance is null then raise exception 'insufficient_balance'; end if;
  insert into public.wallet_ledger(user_id,delta,balance_after,kind,reference_type,idempotency_key,note)
  values(p_user_id,p_delta,v_balance,'admin_adjust','admin',v_key,p_note);
  insert into public.admin_logs(admin_id,action,target_type,target_id,detail)
  values(auth.uid(),'balance_adjust','profile',p_user_id::text,
         jsonb_build_object('delta',p_delta,'note',p_note));
  return v_balance;
end $$;

-- Privacy seller: don cua seller qua RPC rieng, chi item cua minh +
-- thong tin giao hang can thiet, khong lo tong don/seller khac.
create or replace function public.seller_orders()
returns jsonb language plpgsql stable security definer set search_path=public as $$
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;
  return coalesce((
    select jsonb_agg(row_to_json(x) order by x.created_at desc) from (
      select o.id,o.created_at,o.payment_method,o.payment_status,
             o.fulfillment_status,o.note,o.shipping_name,o.shipping_phone,
             o.shipping_address,
             sum(i.unit_price*i.quantity)::bigint as total_price,
             jsonb_agg(jsonb_build_object(
               'product_name',i.product_name,'quantity',i.quantity,
               'unit_price',i.unit_price,'seller_id',i.seller_id)
               order by i.id) as shop_order_items
      from public.shop_orders o
      join public.shop_order_items i on i.order_id=o.id and i.seller_id=auth.uid()
      group by o.id
      order by o.created_at desc limit 50
    ) x), '[]'::jsonb);
end $$;

create or replace function public.credit_shop_sellers(p_order_id bigint)
returns void language plpgsql security definer set search_path=public as $$
begin
  perform public.hold_shop_sellers(p_order_id);
  perform public.record_platform_revenue(p_order_id);
end $$;
revoke all on function public.credit_shop_sellers(bigint) from public, anon, authenticated;

-- Bo seller khoi policy doc thang shop_orders (da co seller_orders RPC).
drop policy if exists "shop orders read own seller admin" on public.shop_orders;
create policy "shop orders read own seller admin" on public.shop_orders
  for select using (buyer_id = auth.uid() or public.is_admin());

-- Khong tra payload ma hoa qua select thuong (chi cot can thiet).
revoke select on public.topup_requests from authenticated;
grant select (id,user_id,method,amount,transfer_code,card_carrier,card_last4,
  status,credited_amount,reviewed_by,reviewed_at,review_note,
  idempotency_key,created_at) on public.topup_requests to authenticated;
revoke select on public.delivered_accounts from authenticated;
grant select (id,order_id,user_id,inventory_account_id,delivered_at)
  on public.delivered_accounts to authenticated;

-- Username chuan hoa chong mao danh hoa/thuong (chi ban ghi moi).
create unique index if not exists profiles_username_lower_uidx
  on public.profiles(lower(username)) where username is not null;
do $$ begin
  alter table public.profiles add constraint profiles_username_format_008
    check (username is null or (length(username) between 3 and 50
      and username ~ '^[A-Za-z0-9_.-]+$')) not valid;
exception when duplicate_object then null; end $$;

-- Backfill escrow_ledger cho hold/debt cu (khong ghi trung).
insert into public.escrow_ledger(order_id,seller_id,event,amount,idempotency_key)
select order_id,seller_id,'hold',secured_amount,'escrow-hold-'||order_id::text
from public.seller_escrow_holds where secured_amount>0
on conflict(seller_id,idempotency_key) do nothing;
insert into public.escrow_ledger(order_id,seller_id,event,amount,idempotency_key)
select order_id,seller_id,'debt_created',amount,'debt-created-'||order_id::text
from public.seller_refund_debts
on conflict(seller_id,idempotency_key) do nothing;


-- ---------- RLS/grants audit cuoi: thu hep lai toan bo ----------
alter table public.profiles enable row level security;
alter table public.wallets enable row level security;
alter table public.wallet_ledger enable row level security;
alter table public.topup_requests enable row level security;
alter table public.products enable row level security;
alter table public.inventory_accounts enable row level security;
alter table public.orders enable row level security;
alter table public.order_items enable row level security;
alter table public.delivered_accounts enable row level security;
alter table public.admin_logs enable row level security;
alter table public.shop_orders enable row level security;
alter table public.shop_order_items enable row level security;
alter table public.withdrawals enable row level security;
alter table public.seller_escrow_holds enable row level security;
alter table public.seller_refund_debts enable row level security;
alter table public.escrow_ledger enable row level security;

revoke all on public.profiles, public.wallets, public.wallet_ledger,
  public.topup_requests, public.products, public.inventory_accounts,
  public.orders, public.order_items, public.delivered_accounts,
  public.admin_logs, public.shop_orders, public.shop_order_items,
  public.withdrawals, public.seller_escrow_holds,
  public.seller_refund_debts, public.escrow_ledger
  from anon, authenticated;
grant select on public.profiles, public.wallets, public.wallet_ledger,
  public.orders, public.order_items,
  public.admin_logs, public.shop_orders,
  public.shop_order_items, public.withdrawals, public.seller_escrow_holds,
  public.seller_refund_debts, public.escrow_ledger to authenticated;
grant update (display_name, username, phone, address)
  on public.profiles to authenticated;
grant select on public.products to anon, authenticated;
revoke all on public.product_stock from anon, authenticated;
grant select on public.product_stock to anon, authenticated;

-- Moi ham public: bo EXECUTE mac dinh cua PUBLIC/anon, cap lai dung danh sach.
do $$
declare f record;
begin
  for f in
    select p.oid::regprocedure as sig
    from pg_proc p join pg_namespace n on n.oid=p.pronamespace
    where n.nspname='public'
  loop
    execute format('revoke all on function %s from public, anon', f.sig);
  end loop;
end $$;
grant execute on function public.is_admin() to anon, authenticated;
grant execute on function public.is_shop_order_seller(bigint),
  public.is_shop_order_buyer(bigint) to authenticated;
grant execute on function
  public.set_account_type(text),
  public.seller_create_product(text,bigint,int,text,text,text,text),
  public.seller_update_product(bigint,text,bigint,int,text,text,text),
  public.admin_review_product(bigint,boolean,bigint),
  public.checkout_cart(jsonb,text,text,text,text,text,text),
  public.admin_review_shop_order(bigint,text),
  public.buyer_request_cancel(bigint),
  public.request_withdrawal(bigint,text,text),
  public.admin_review_withdrawal(bigint,boolean,text),
  public.create_topup_request(text,bigint,text,text,text,text,text),
  public.admin_review_topup(bigint,boolean,bigint,text),
  public.purchase_product(bigint,int,text),
  public.admin_upsert_product(text,text,bigint,text,text,boolean),
  public.admin_add_inventory(bigint,text,text),
  public.admin_adjust_balance(uuid,bigint,text,text),
  public.admin_release_escrow(bigint),
  public.release_due_escrows(),
  public.seller_orders()
  to authenticated;
revoke all on function
  public.handle_new_user(),
  public.guard_shop_order_transition(),
  public.hold_shop_sellers(bigint),
  public.credit_shop_sellers(bigint),
  public.release_shop_escrow(bigint,boolean)
  from public, anon, authenticated;

insert into public.techstore_schema_migrations(version,name,note)
values(8,'008_idempotency_storage_null_overflow_audit',
       'frontend storage split + SQL NULL/JSON/overflow + final audit')
on conflict(version) do update set name=excluded.name, note=excluded.note;

commit;

-- Kiem chung theo DINH NGHIA ham (khong chi dem ten):
select 'fix_008_ok' as ket_qua,
  (select max(version) from public.techstore_schema_migrations) as migration_version,
  (select count(*) from pg_proc p join pg_namespace n on n.oid=p.pronamespace
    where n.nspname='public' and p.proname='checkout_cart'
      and pg_get_functiondef(p.oid) like '%9223372036854775807%'
      and pg_get_functiondef(p.oid) like '%invalid_quantity%') as checkout_008,
  (select count(*) from pg_proc p join pg_namespace n on n.oid=p.pronamespace
    where n.nspname='public'
      and p.proname in ('admin_review_topup','admin_review_withdrawal','admin_review_product')
      and pg_get_functiondef(p.oid) like '%invalid_review%') as admin_null_guard_3,
  (select count(*) from pg_proc p join pg_namespace n on n.oid=p.pronamespace
    where n.nspname='public' and p.proname='request_withdrawal'
      and pg_get_functiondef(p.oid) like '%idempotency_key_reused_with_different_payload%') as withdrawal_idempotency;

