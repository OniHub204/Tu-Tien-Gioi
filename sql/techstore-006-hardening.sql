-- TECHSTORE 006 final hardening. Run after 005 on existing DB.
-- Fresh install: 001 -> 002 (includes 003-005) -> 006. Idempotent, no data deletion.
create extension if not exists pgcrypto;

alter table public.shop_orders add column if not exists checkout_fingerprint text;
alter table public.shop_orders add column if not exists cancel_requested_at timestamptz;
alter table public.wallets add column if not exists pending_balance bigint not null default 0 check (pending_balance >= 0);
alter table public.wallets add column if not exists refund_debt bigint not null default 0 check (refund_debt >= 0);

create table if not exists public.escrow_ledger (
  id bigint generated always as identity primary key,
  order_id bigint not null references public.shop_orders(id),
  seller_id uuid not null references public.profiles(id),
  event text not null check (event in ('hold','release','refund','debt_offset','debt_created')),
  amount bigint not null check (amount >= 0),
  idempotency_key text not null,
  created_at timestamptz not null default now(),
  unique (seller_id, idempotency_key)
);
alter table public.escrow_ledger enable row level security;
drop policy if exists "escrow ledger read own or admin" on public.escrow_ledger;
create policy "escrow ledger read own or admin" on public.escrow_ledger
  for select using (seller_id = auth.uid() or public.is_admin());
revoke all on public.escrow_ledger from anon, authenticated;
grant select on public.escrow_ledger to authenticated;

-- Checkout: aggregate duplicate lines, lock products in id order (no deadlock),
-- validate payload, rate-limit, idempotency payload fingerprint.
create or replace function public.checkout_cart(
  p_items jsonb, p_payment_method text, p_idempotency_key text,
  p_note text default null, p_shipping_name text default null,
  p_shipping_phone text default null, p_shipping_address text default null
) returns public.shop_orders
language plpgsql security definer set search_path = public as $$
declare v_order public.shop_orders; v_total bigint := 0; v_balance bigint; v_fp text; v record;
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;
  if exists (select 1 from public.profiles where id = auth.uid() and is_banned) then raise exception 'account_banned'; end if;
  if p_payment_method not in ('balance','paylater','transfer') then raise exception 'invalid_payment_method'; end if;
  if coalesce(trim(p_idempotency_key),'') = '' or length(p_idempotency_key) > 200 then raise exception 'missing_idempotency_key'; end if;
  if jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) = 0 or jsonb_array_length(p_items) > 50 then raise exception 'invalid_items'; end if;
  if length(coalesce(p_note,'')) > 1000 or length(coalesce(p_shipping_name,'')) > 200
     or length(coalesce(p_shipping_phone,'')) > 30 or length(coalesce(p_shipping_address,'')) > 500 then
    raise exception 'invalid_shipping_info'; end if;
  perform pg_advisory_xact_lock(hashtextextended(auth.uid()::text||':checkout:'||p_idempotency_key,0));
  v_fp := md5(p_items::text || '|' || p_payment_method || '|' || coalesce(p_note,'') || '|' ||
              coalesce(p_shipping_name,'') || '|' || coalesce(p_shipping_phone,'') || '|' || coalesce(p_shipping_address,''));
  select * into v_order from public.shop_orders where buyer_id = auth.uid() and idempotency_key = p_idempotency_key;
  if found then
    if v_order.checkout_fingerprint is not null and v_order.checkout_fingerprint <> v_fp then
      raise exception 'idempotency_key_reused_with_different_payload'; end if;
    return v_order;
  end if;
  if (select count(*) from public.shop_orders where buyer_id = auth.uid() and created_at > now() - interval '1 hour') >= 30 then
    raise exception 'too_many_orders'; end if;

  for v in
    select (e->>'product_id')::bigint as product_id, sum((e->>'quantity')::int)::int as quantity
    from jsonb_array_elements(p_items) e group by 1 order by 1
  loop
    if v.product_id is null or v.quantity <= 0 or v.quantity > 100 then raise exception 'invalid_quantity'; end if;
    perform 1 from public.products where id = v.product_id and is_active and status = 'approved' for update;
    if not found then raise exception 'product_not_found_or_inactive'; end if;
  end loop;
  select coalesce(sum(p.price * v.quantity),0) into v_total
  from (select (e->>'product_id')::bigint pid, sum((e->>'quantity')::int) quantity
        from jsonb_array_elements(p_items) e group by 1) v
  join public.products p on p.id = v.pid;
  if exists (
    select 1 from (select (e->>'product_id')::bigint pid, sum((e->>'quantity')::int) quantity
                   from jsonb_array_elements(p_items) e group by 1) v
    join public.products p on p.id = v.pid where p.stock_qty < v.quantity
  ) then raise exception 'out_of_stock'; end if;

  if p_payment_method = 'balance' then
    insert into public.wallets(user_id) values (auth.uid()) on conflict (user_id) do nothing;
    select balance into v_balance from public.wallets where user_id = auth.uid() for update;
    if coalesce(v_balance,0) < v_total then raise exception 'insufficient_balance'; end if;
  end if;

  insert into public.shop_orders(buyer_id,total_price,payment_method,payment_status,note,
    shipping_name,shipping_phone,shipping_address,idempotency_key,checkout_fingerprint)
  values (auth.uid(),v_total,p_payment_method,
    case when p_payment_method='balance' then 'paid' else 'pending' end,
    p_note,p_shipping_name,p_shipping_phone,p_shipping_address,p_idempotency_key,v_fp)
  on conflict (buyer_id,idempotency_key) do nothing returning * into v_order;
  if v_order.id is null then
    select * into v_order from public.shop_orders where buyer_id=auth.uid() and idempotency_key=p_idempotency_key;
    if v_order.checkout_fingerprint is not null and v_order.checkout_fingerprint <> v_fp then
      raise exception 'idempotency_key_reused_with_different_payload'; end if;
    return v_order;
  end if;

  for v in
    select p.id,p.seller_id,p.name,p.price,
      (select sum((e->>'quantity')::int) from jsonb_array_elements(p_items) e
       where (e->>'product_id')::bigint = p.id)::int as quantity
    from public.products p
    where p.id in (select (e->>'product_id')::bigint from jsonb_array_elements(p_items) e)
    order by p.id
  loop
    update public.products set stock_qty = stock_qty - v.quantity, updated_at = now() where id = v.id;
    insert into public.shop_order_items(order_id,product_id,seller_id,product_name,unit_price,quantity)
    values (v_order.id,v.id,v.seller_id,v.name,v.price,v.quantity);
  end loop;

  if p_payment_method='balance' and v_total > 0 then
    update public.wallets set balance=balance-v_total,total_spent=total_spent+v_total,
      version=version+1,updated_at=now() where user_id=auth.uid() returning balance into v_balance;
    insert into public.wallet_ledger(user_id,delta,balance_after,kind,reference_type,reference_id,idempotency_key)
    values (auth.uid(),-v_total,v_balance,'purchase','shop_order',v_order.id::text,'shop-order-'||v_order.id::text);
    perform public.credit_shop_sellers(v_order.id);
  end if;
  return v_order;
end $$;

-- Topup retry must return existing row before spam check.
create or replace function public.create_topup_request(
  p_method text,p_amount bigint,p_idempotency_key text,p_transfer_code text default null,
  p_card_carrier text default null,p_card_last4 text default null,p_card_payload_encrypted text default null
) returns public.topup_requests language plpgsql security definer set search_path=public as $$
declare v_row public.topup_requests;
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;
  select * into v_row from public.topup_requests where user_id=auth.uid() and idempotency_key=p_idempotency_key;
  if found then return v_row; end if;
  if exists(select 1 from public.profiles where id=auth.uid() and is_banned) then raise exception 'account_banned'; end if;
  if p_method not in ('bank','momo','card') then raise exception 'invalid_method'; end if;
  if p_amount < 10000 or p_amount > 100000000 then raise exception 'invalid_amount'; end if;
  if coalesce(trim(p_idempotency_key),'')='' then raise exception 'missing_idempotency_key'; end if;
  if (select count(*) from public.topup_requests where user_id=auth.uid() and status='pending') >= 10 then raise exception 'too_many_pending_topups'; end if;
  insert into public.topup_requests(user_id,method,amount,transfer_code,card_carrier,card_last4,card_payload_encrypted,idempotency_key)
  values(auth.uid(),p_method,p_amount,left(p_transfer_code,200),p_card_carrier,p_card_last4,p_card_payload_encrypted,p_idempotency_key)
  on conflict(user_id,idempotency_key) do nothing returning * into v_row;
  if v_row.id is null then select * into v_row from public.topup_requests where user_id=auth.uid() and idempotency_key=p_idempotency_key; end if;
  return v_row;
end $$;

-- Product review only once from pending; seller update own product.
create or replace function public.admin_review_product(p_product_id bigint,p_approve boolean)
returns public.products language plpgsql security definer set search_path=public as $$
declare v_row public.products;
begin
  if not public.is_admin() then raise exception 'admin_only'; end if;
  update public.products set status=case when p_approve then 'approved' else 'rejected' end,
    is_active=p_approve,updated_at=now() where id=p_product_id and status='pending' returning * into v_row;
  if not found then raise exception 'product_not_pending_or_not_found'; end if;
  insert into public.admin_logs(admin_id,action,target_type,target_id,detail)
  values(auth.uid(),case when p_approve then 'product_approve' else 'product_reject' end,'product',p_product_id::text,jsonb_build_object('seller_id',v_row.seller_id));
  return v_row;
end $$;

create or replace function public.seller_update_product(
  p_product_id bigint,p_name text,p_price bigint,p_stock_qty int,
  p_category text default 'Khac',p_description text default null,p_image_url text default null
) returns public.products language plpgsql security definer set search_path=public as $$
declare v_row public.products; v_old public.products;
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;
  select * into v_old from public.products where id=p_product_id and seller_id=auth.uid() for update;
  if not found then raise exception 'product_not_found_or_not_owned'; end if;
  if coalesce(trim(p_name),'')='' or length(p_name)>200 then raise exception 'missing_name'; end if;
  if p_price<=0 or p_price>1000000000 then raise exception 'invalid_price'; end if;
  if p_stock_qty<0 or p_stock_qty>100000 then raise exception 'invalid_stock'; end if;
  if p_image_url is not null and p_image_url<>'' and p_image_url !~ '^https://' then raise exception 'image_url_must_be_https'; end if;
  update public.products set name=trim(p_name),price=p_price,stock_qty=p_stock_qty,
    category=coalesce(nullif(trim(p_category),''),'Khac'),description=left(p_description,2000),
    image_url=nullif(p_image_url,''),
    status=case when status='approved' and (name<>trim(p_name) or price<>p_price or coalesce(image_url,'')<>coalesce(nullif(p_image_url,''),'')) then 'pending' else status end,
    is_active=case when status='approved' and (name<>trim(p_name) or price<>p_price or coalesce(image_url,'')<>coalesce(nullif(p_image_url,''),'')) then false else is_active end,
    updated_at=now() where id=p_product_id returning * into v_row;
  return v_row;
end $$;

create or replace function public.buyer_request_cancel(p_order_id bigint)
returns public.shop_orders language plpgsql security definer set search_path=public as $$
declare v_row public.shop_orders;
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;
  update public.shop_orders set cancel_requested_at=coalesce(cancel_requested_at,now()),updated_at=now()
  where id=p_order_id and buyer_id=auth.uid() and fulfillment_status in ('pending','confirmed','shipping')
  returning * into v_row;
  if not found then raise exception 'order_not_cancellable'; end if;
  return v_row;
end $$;

-- Exact pending decrement + escrow ledger on release (debt offset visible).
create or replace function public.release_shop_escrow(p_order_id bigint,p_force boolean default false)
returns int language plpgsql security definer set search_path=public as $$
declare v_order public.shop_orders; v_hold record; v_debt record; v_offset bigint; v_credit bigint; v_balance bigint; v_count int:=0;
begin
  select * into v_order from public.shop_orders where id=p_order_id for update;
  if not found then raise exception 'order_not_found'; end if;
  if v_order.fulfillment_status<>'delivered' then raise exception 'escrow_release_requires_delivered:%',v_order.fulfillment_status; end if;
  for v_hold in select * from public.seller_escrow_holds where order_id=p_order_id and status='held' order by seller_id for update loop
    if not p_force and (v_hold.release_at is null or v_hold.release_at>now()) then continue; end if;
    v_credit:=v_hold.secured_amount;
    for v_debt in select * from public.seller_refund_debts where seller_id=v_hold.seller_id and status='open' and remaining>0 order by created_at,id for update loop
      exit when v_credit<=0;
      v_offset:=least(v_credit,v_debt.remaining);
      update public.seller_refund_debts set remaining=remaining-v_offset,
        status=case when remaining-v_offset=0 then 'settled' else 'open' end,updated_at=now() where id=v_debt.id;
      update public.wallets set refund_debt=greatest(refund_debt-v_offset,0),updated_at=now() where user_id=v_hold.seller_id;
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

revoke all on function public.checkout_cart(jsonb,text,text,text,text,text,text) from public,anon;
revoke all on function public.create_topup_request(text,bigint,text,text,text,text,text) from public,anon;
revoke all on function public.admin_review_product(bigint,boolean) from public,anon;
revoke all on function public.seller_update_product(bigint,text,bigint,int,text,text,text) from public,anon;
revoke all on function public.buyer_request_cancel(bigint) from public,anon;
revoke all on function public.release_shop_escrow(bigint,boolean) from public,anon,authenticated;
grant execute on function public.checkout_cart(jsonb,text,text,text,text,text,text) to authenticated;
grant execute on function public.create_topup_request(text,bigint,text,text,text,text,text) to authenticated;
grant execute on function public.admin_review_product(bigint,boolean) to authenticated;
grant execute on function public.seller_update_product(bigint,text,bigint,int,text,text,text) to authenticated;
grant execute on function public.buyer_request_cancel(bigint) to authenticated;

select 'fix_006_ok' as ket_qua,
 (select count(*) from pg_tables where schemaname='public' and tablename='escrow_ledger') as bang_escrow_ledger,
 (select count(*) from pg_proc p join pg_namespace n on n.oid=p.pronamespace
  where n.nspname='public' and p.proname in ('seller_update_product','buyer_request_cancel')) as rpc_moi_2;

-- Audit cao: khoa quyen, chong ne no, idempotency admin, null guards.
revoke all on function public.handle_new_user() from public, anon, authenticated;
revoke all on function public.is_admin() from public;
grant execute on function public.is_admin() to anon, authenticated;

create or replace function public.handle_new_user()
returns trigger language plpgsql security definer set search_path=public as $$
begin
  begin
    insert into public.profiles(id,username,display_name,account_type)
    values(new.id,nullif(new.raw_user_meta_data->>'username',''),
      nullif(new.raw_user_meta_data->>'display_name',''),
      case when new.raw_user_meta_data->>'account_type'='seller' then 'seller' else 'buyer' end)
    on conflict(id) do nothing;
  exception when unique_violation then
    insert into public.profiles(id,display_name,account_type)
    values(new.id,nullif(new.raw_user_meta_data->>'display_name',''),
      case when new.raw_user_meta_data->>'account_type'='seller' then 'seller' else 'buyer' end)
    on conflict(id) do nothing;
  end;
  insert into public.wallets(user_id) values(new.id) on conflict(user_id) do nothing;
  return new;
end $$;
revoke all on function public.handle_new_user() from public, anon, authenticated;

create or replace function public.set_account_type(p_account_type text)
returns public.profiles language plpgsql security definer set search_path=public as $$
declare v_row public.profiles;
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;
  if p_account_type is null or p_account_type not in ('buyer','seller') then raise exception 'invalid_account_type'; end if;
  update public.profiles set account_type=p_account_type,updated_at=now()
  where id=auth.uid() and not is_banned returning * into v_row;
  if not found then raise exception 'profile_not_found_or_banned'; end if;
  return v_row;
end $$;

create or replace function public.admin_adjust_balance(
  p_user_id uuid,p_delta bigint,p_idempotency_key text,p_note text default null
) returns bigint language plpgsql security definer set search_path=public as $$
declare v_balance bigint; v_key text;
begin
  if not public.is_admin() then raise exception 'admin_only'; end if;
  if p_user_id is null or p_delta is null or p_delta=0 then raise exception 'invalid_delta'; end if;
  if coalesce(trim(p_idempotency_key),'')='' then raise exception 'missing_idempotency_key'; end if;
  v_key := 'admin-adjust:'||p_idempotency_key;
  perform pg_advisory_xact_lock(hashtextextended(p_user_id::text||':'||v_key,0));
  if exists(select 1 from public.wallet_ledger where user_id=p_user_id and idempotency_key=v_key) then
    select balance into v_balance from public.wallets where user_id=p_user_id; return v_balance; end if;
  insert into public.wallets(user_id) values(p_user_id) on conflict(user_id) do nothing;
  update public.wallets set balance=balance+p_delta,version=version+1,updated_at=now()
  where user_id=p_user_id and balance+p_delta>=0 returning balance into v_balance;
  if v_balance is null then raise exception 'insufficient_balance'; end if;
  insert into public.wallet_ledger(user_id,delta,balance_after,kind,reference_type,idempotency_key,note)
  values(p_user_id,p_delta,v_balance,'admin_adjust','admin',v_key,p_note);
  insert into public.admin_logs(admin_id,action,target_type,target_id,detail)
  values(auth.uid(),'balance_adjust','profile',p_user_id::text,jsonb_build_object('delta',p_delta,'note',p_note));
  return v_balance;
end $$;

create or replace function public.request_withdrawal(p_amount bigint,p_payout_info text,p_idempotency_key text)
returns public.withdrawals language plpgsql security definer set search_path=public as $$
declare v_row public.withdrawals; v_balance bigint; v_debt bigint;
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;
  if coalesce(trim(p_idempotency_key),'')='' then raise exception 'missing_idempotency_key'; end if;
  perform pg_advisory_xact_lock(hashtextextended(auth.uid()::text||':withdraw:'||p_idempotency_key,0));
  select * into v_row from public.withdrawals where user_id=auth.uid() and idempotency_key=p_idempotency_key;
  if found then return v_row; end if;
  if not exists(select 1 from public.profiles where id=auth.uid() and not is_banned and (account_type='seller' or is_admin)) then raise exception 'seller_only'; end if;
  if p_amount is null or p_amount<300000 then raise exception 'withdrawal_min_300000'; end if;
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
revoke all on function public.set_account_type(text) from public,anon;
revoke all on function public.admin_adjust_balance(uuid,bigint,text,text) from public,anon;
revoke all on function public.request_withdrawal(bigint,text,text) from public,anon;
grant execute on function public.set_account_type(text) to authenticated;
grant execute on function public.admin_adjust_balance(uuid,bigint,text,text) to authenticated;
grant execute on function public.request_withdrawal(bigint,text,text) to authenticated;
