-- TECHSTORE 008 part 3/6 lines 455-649. Run sequentially after part 2. Do not edit manually.
begin;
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
commit;
select 'fix_008_part3_ok' as ket_qua;
