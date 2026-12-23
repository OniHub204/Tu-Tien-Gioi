-- TECHSTORE 004: may trang thai don hang (order state machine)
-- Chay trong SQL Editor project TECH-STORE-SHOP (ref hcubbtxdtlgmjyhvcdpy)
-- SAU 001 + 002. DB cu da chay 002 ban dau thi chay 003 roi 004;
-- cai moi 002 da gop san 003 + 004 o cuoi file, khong chay lai rieng.
-- Idempotent, khong xoa du lieu, khong chua secret.
--
-- Quy tac giao hang (fulfillment_status), chi di tien, khong lui:
--   pending -> confirmed -> shipping -> delivered
--   pending/confirmed/shipping -> cancelled (huy chi truoc delivered)
-- Quy tac thanh toan (payment_status):
--   pending -> paid (mark_paid hoac deliver thu tien)
--   pending -> cancelled (huy don chua tra)
--   paid    -> refunded  (huy don da tra, hoan tien dung 1 lan)
-- Hoan tien/hoan ton kho chi xay ra o lan chuyen sang cancelled duy nhat,
-- khoa bang trang thai + idempotency key trong wallet_ledger
-- (shop-refund-<id>, sale-refund-<id>) nen khong hoan 2 lan du goi lai RPC.

-- ---------- Trigger chan moi duong ghi thang (ke ca ngoai RPC) ----------
create or replace function public.guard_shop_order_transition()
returns trigger language plpgsql set search_path = public as $$
begin
  if new.fulfillment_status is distinct from old.fulfillment_status then
    if not (
      (old.fulfillment_status = 'pending'   and new.fulfillment_status in ('confirmed','cancelled')) or
      (old.fulfillment_status = 'confirmed' and new.fulfillment_status in ('shipping','cancelled')) or
      (old.fulfillment_status = 'shipping'  and new.fulfillment_status in ('delivered','cancelled'))
    ) then
      raise exception 'invalid_order_transition:%->%',
        old.fulfillment_status, new.fulfillment_status;
    end if;
  end if;
  if new.payment_status is distinct from old.payment_status then
    if not (
      (old.payment_status = 'pending' and new.payment_status in ('paid','cancelled')) or
      (old.payment_status = 'paid'    and new.payment_status = 'refunded')
    ) then
      raise exception 'invalid_payment_transition:%->%',
        old.payment_status, new.payment_status;
    end if;
  end if;
  return new;
end $$;

drop trigger if exists guard_shop_order_transition_trg on public.shop_orders;
create trigger guard_shop_order_transition_trg
  before update of fulfillment_status, payment_status on public.shop_orders
  for each row execute function public.guard_shop_order_transition();

-- ---------- RPC admin xu ly don: chi chuyen hop le ----------
create or replace function public.admin_review_shop_order(
  p_order_id bigint, p_action text
) returns public.shop_orders
language plpgsql security definer set search_path = public as $$
declare v_order public.shop_orders; v_balance bigint; v record;
begin
  if not public.is_admin() then raise exception 'admin_only'; end if;
  if p_action not in ('confirm','ship','deliver','mark_paid','cancel') then
    raise exception 'invalid_action';
  end if;
  -- Khoa dong don: 2 admin thao tac cung luc chi 1 nguoi thang,
  -- nguoi con lai doc trang thai moi va bi chan neu khong con hop le.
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
    if v_order.payment_status = 'pending' then
      perform public.credit_shop_sellers(p_order_id);
    end if;
    update public.shop_orders
    set fulfillment_status = 'delivered', payment_status = 'paid', updated_at = now()
    where id = p_order_id returning * into v_order;

  elsif p_action = 'mark_paid' then
    -- Thu tien truoc khi giao xong; don delivered da tu dong paid o deliver,
    -- don cancelled da chan o tren. Khong doi trang thai giao hang.
    if v_order.payment_status <> 'pending'
       or v_order.fulfillment_status not in ('pending','confirmed','shipping') then
      raise exception 'invalid_payment_transition:%/%->paid',
        v_order.fulfillment_status, v_order.payment_status;
    end if;
    perform public.credit_shop_sellers(p_order_id);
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
    -- Hoan ton kho dung 1 lan: sau lan nay don la cancelled,
    -- moi lan huy tiep theo bi chan order_cancelled o tren.
    update public.products p set stock_qty = p.stock_qty + i.quantity, updated_at = now()
    from (select product_id, sum(quantity) as quantity
          from public.shop_order_items
          where order_id = p_order_id and product_id is not null
          group by product_id) i
    where p.id = i.product_id;
    if v_order.payment_status = 'paid' then
      -- Tru lai doanh thu nguoi ban (neu da cong), hoan tien nguoi mua.
      -- Ledger key sale-refund-/shop-refund- chan hoan trung ke ca khi
      -- trang thai bi sua tay ngoai RPC.
      for v in
        select seller_id, sum(unit_price * quantity)::bigint as amount
        from public.shop_order_items
        where order_id = p_order_id and seller_id is not null
        group by seller_id
      loop
        if exists (select 1 from public.wallet_ledger
                   where user_id = v.seller_id
                     and idempotency_key = 'sale-order-' || p_order_id::text)
           and not exists (select 1 from public.wallet_ledger
                   where user_id = v.seller_id
                     and idempotency_key = 'sale-refund-' || p_order_id::text) then
          update public.wallets
          set balance = balance - v.amount, version = version + 1, updated_at = now()
          where user_id = v.seller_id and balance >= v.amount
          returning balance into v_balance;
          if v_balance is null then raise exception 'seller_balance_insufficient_for_refund'; end if;
          insert into public.wallet_ledger(user_id, delta, balance_after, kind,
              reference_type, reference_id, idempotency_key)
          values (v.seller_id, -v.amount, v_balance, 'refund',
              'shop_order', p_order_id::text, 'sale-refund-' || p_order_id::text)
          on conflict (user_id, idempotency_key) do nothing;
        end if;
      end loop;
      insert into public.wallets(user_id) values (v_order.buyer_id)
      on conflict (user_id) do nothing;
      if not exists (select 1 from public.wallet_ledger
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

revoke all on function public.admin_review_shop_order(bigint,text) from public, anon;
grant execute on function public.admin_review_shop_order(bigint,text) to authenticated;
revoke all on function public.guard_shop_order_transition() from public, anon, authenticated;

-- ---------- Kiem chung ----------
select 'fix_004_ok' as ket_qua,
  (select count(*) from pg_trigger
   where tgname = 'guard_shop_order_transition_trg' and not tgisinternal) as trigger_don_hang,
  (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public' and p.proname = 'admin_review_shop_order') as rpc_don_hang;
