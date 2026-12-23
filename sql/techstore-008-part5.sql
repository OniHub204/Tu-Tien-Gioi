-- TECHSTORE 008 part 5/6 lines 1000-1250. Run sequentially after part 4. Do not edit manually.
begin;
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
commit;
select 'fix_008_part5_ok' as ket_qua;
