-- TECHSTORE 008 part 2/6 lines 275-454. Run sequentially after part 1. Do not edit manually.
begin;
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
commit;
select 'fix_008_part2_ok' as ket_qua;
