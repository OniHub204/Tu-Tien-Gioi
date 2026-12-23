-- TECHSTORE 008 part 1/6 lines 1-274. Run sequentially first. Do not edit manually.
begin;
-- TECHSTORE 008: tach idempotency (frontend) + NULL/JSON/overflow validation
-- + audit cuoi RLS/RPC grants/race/escrow/refund.
-- Chay SAU 007 tren database hien co. Cai moi: 001 -> 002 -> 006 -> 007 -> 008
-- (002 da gop 003+004+005, khong chay rieng 003/004/005).
-- KHONG chay lai migration cu hon sau 008: create-or-replace se ha cap ham.
-- 008 chay lai duoc (idempotent) va khong xoa du lieu.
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
commit;
select 'fix_008_part1_ok' as ket_qua;
