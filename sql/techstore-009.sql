-- TECHSTORE migration 009: fix digest() khong ton tai trong search_path=public
-- Nguyen nhan: pgcrypto tren Supabase nam o schema extensions, ham
-- security definer khoa search_path=public nen digest(text,text) khong tim thay
-- -> checkout hop le loi 42883 (phat hien khi test API sau 008, 23/12/2026).
-- Va: dung sha256(bytea) built-in PostgreSQL, khong phu thuoc pgcrypto.
-- Idempotent, chay lai an toan. Khong xoa du lieu.
begin;

alter table public.inventory_accounts add column if not exists payload_hash text;
update public.inventory_accounts
   set payload_hash = encode(sha256(convert_to(payload_encrypted,'UTF8')),'hex')
 where payload_hash is null;
create unique index if not exists inventory_payload_hash_uidx
  on public.inventory_accounts(payload_hash) where payload_hash is not null;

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
  v_fp := encode(sha256(convert_to(v_canonical||'|'||p_payment_method||'|'||coalesce(p_note,'')||'|'||
    coalesce(p_shipping_name,'')||'|'||coalesce(p_shipping_phone,'')||'|'||
    coalesce(p_shipping_address,''),'UTF8')),'hex');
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
  v_hash := encode(sha256(convert_to(p_payload_encrypted,'UTF8')),'hex');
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

revoke all on function public.checkout_cart(jsonb,text,text,text,text,text,text),
  public.admin_add_inventory(bigint,text,text) from public, anon;
grant execute on function public.checkout_cart(jsonb,text,text,text,text,text,text),
  public.admin_add_inventory(bigint,text,text) to authenticated;

insert into public.techstore_schema_migrations(version,name,note)
values(9,'009_fix_digest_sha256','checkout/inventory sha256 built-in, fix 42883 digest')
on conflict(version) do update set name=excluded.name, note=excluded.note;

commit;

select 'fix_009_ok' as ket_qua,
  (select max(version) from public.techstore_schema_migrations) as migration_version,
  (select count(*) from pg_proc p join pg_namespace n on n.oid=p.pronamespace
    where n.nspname='public' and p.proname in ('checkout_cart','admin_add_inventory')
      and pg_get_functiondef(p.oid) like '%sha256(convert_to%'
      and pg_get_functiondef(p.oid) not like '%digest(%') as sha256_fixed_2;
