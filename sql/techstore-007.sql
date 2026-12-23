-- TECHSTORE 007: NULL guards, refund-debt consistency, idempotency payload checks.
-- Run after 006 on existing DB. Fresh install: 001 -> 002 -> 006 -> 007.
-- Idempotent function replacement; no data deletion.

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
  if p_payment_method is null or p_payment_method not in ('balance','paylater','transfer') then raise exception 'invalid_payment_method'; end if;
  if coalesce(trim(p_idempotency_key),'') = '' or length(p_idempotency_key) > 200 then raise exception 'missing_idempotency_key'; end if;
  if p_items is null or p_items = 'null'::jsonb or jsonb_typeof(p_items) is distinct from 'array'
     or jsonb_array_length(p_items) = 0 or jsonb_array_length(p_items) > 50 then raise exception 'invalid_items'; end if;
  if exists (
    select 1 from jsonb_array_elements(p_items) e
    where jsonb_typeof(e) is distinct from 'object'
       or e->>'product_id' is null or e->>'product_id' !~ '^[0-9]+$'
       or e->>'quantity' is null or e->>'quantity' !~ '^[0-9]+$'
  ) then raise exception 'invalid_items'; end if;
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
  select coalesce(sum(p.price * x.quantity),0) into v_total
  from (select (e->>'product_id')::bigint pid, sum((e->>'quantity')::int) quantity
        from jsonb_array_elements(p_items) e group by 1) x
  join public.products p on p.id = x.pid;
  if exists (
    select 1 from (select (e->>'product_id')::bigint pid, sum((e->>'quantity')::int) quantity
                   from jsonb_array_elements(p_items) e group by 1) x
    join public.products p on p.id = x.pid where p.stock_qty < x.quantity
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

create or replace function public.create_topup_request(
  p_method text,p_amount bigint,p_idempotency_key text,p_transfer_code text default null,
  p_card_carrier text default null,p_card_last4 text default null,p_card_payload_encrypted text default null
) returns public.topup_requests language plpgsql security definer set search_path=public as $$
declare v_row public.topup_requests;
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;
  if p_idempotency_key is null or coalesce(trim(p_idempotency_key),'')='' or length(p_idempotency_key)>200 then raise exception 'missing_idempotency_key'; end if;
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

create or replace function public.release_shop_escrow(p_order_id bigint,p_force boolean default false)
returns int language plpgsql security definer set search_path=public as $$
declare v_order public.shop_orders; v_hold record; v_debt record; v_offset bigint; v_credit bigint; v_balance bigint; v_count int:=0; v_wallet_debt bigint; v_table_debt bigint;
begin
  select * into v_order from public.shop_orders where id=p_order_id for update;
  if not found then raise exception 'order_not_found'; end if;
  if v_order.fulfillment_status<>'delivered' then raise exception 'escrow_release_requires_delivered:%',v_order.fulfillment_status; end if;
  for v_hold in select * from public.seller_escrow_holds where order_id=p_order_id and status='held' order by seller_id for update loop
    if not p_force and (v_hold.release_at is null or v_hold.release_at>now()) then continue; end if;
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

revoke all on function public.checkout_cart(jsonb,text,text,text,text,text,text) from public,anon;
revoke all on function public.create_topup_request(text,bigint,text,text,text,text,text) from public,anon;
revoke all on function public.release_shop_escrow(bigint,boolean) from public,anon,authenticated;
revoke all on function public.request_withdrawal(bigint,text,text) from public,anon;
grant execute on function public.checkout_cart(jsonb,text,text,text,text,text,text) to authenticated;
grant execute on function public.create_topup_request(text,bigint,text,text,text,text,text) to authenticated;
grant execute on function public.request_withdrawal(bigint,text,text) to authenticated;

select 'fix_007_ok' as ket_qua,
 (select count(*) from pg_proc p join pg_namespace n on n.oid=p.pronamespace
  where n.nspname='public' and p.proname in
   ('checkout_cart','create_topup_request','release_shop_escrow','request_withdrawal')) as rpc_007_4;
