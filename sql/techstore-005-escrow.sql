-- ============================================================
-- TECHSTORE 005: giu doanh thu nguoi ban cho doi soat (escrow)
-- + quy du phong hoan tien / no hoan tien (refund debt)
-- Chay trong SQL Editor project TECH-STORE-SHOP (ref hcubbtxdtlgmjyhvcdpy)
-- SAU 001 + 002 (002 ban moi da gop 003 + 004 + 005 o cuoi file cho cai
-- moi: cai moi chi chay 001 -> 002, KHONG chay 003/004/005 rieng;
-- database cu da chay 002 ban dau thi chay 003 -> 004 -> 005 theo thu tu).
-- Idempotent, khong xoa du lieu, khong chua secret.
--
-- Van de cua ban cu: mark_paid / checkout tra bang so du cong thang doanh
-- thu vao vi rut duoc cua nguoi ban. Neu nguoi ban rut tien roi don bi huy,
-- huy don bao seller_balance_insufficient_for_refund va nguoi mua khong
-- duoc hoan.
--
-- Co che 005:
-- 1) Doanh thu moi (checkout balance, mark_paid, deliver thu tien) vao
--    seller_escrow_holds trang thai 'held' + wallets.pending_balance,
--    KHONG vao wallets.balance (so du rut duoc). request_withdrawal chi
--    doc balance nen tien dang giu khong rut duoc.
-- 2) Chi giai ngan (release) khi don delivered VA da qua thoi gian cho
--    doi soat 3 ngay ke tu luc giao (release_at), hoac admin bam
--    admin_release_escrow sau khi delivered (bo qua thoi gian cho).
--    Admin KHONG giai ngan duoc truoc delivered.
-- 3) Huy don truoc delivered: hoan nguoi mua dung 1 lan tu tien dang giu,
--    khong can so du nguoi ban, khong tao so du am. Huy lan 2 bi chan
--    order_cancelled + khoa shop-refund-<id> trong wallet_ledger.
-- 4) Don cu (truoc 005) da cong thang vao vi: backfill thu hoi phan con
--    trong vi vao escrow (secured_amount); phan nguoi ban da rut khong
--    thu hoi duoc thi khi huy don san ghi seller_refund_debts, nguoi mua
--    van duoc hoan du 1 lan (san ung truoc), no duoc tru dan vao lan
--    giai ngan doanh thu tiep theo. Vi khong bao gio am (balance >= 0).
-- ============================================================

-- ---------- Vi: so du dang giu + no hoan tien ----------
alter table public.wallets
  add column if not exists pending_balance bigint not null default 0
    check (pending_balance >= 0),
  add column if not exists refund_debt bigint not null default 0
    check (refund_debt >= 0);

-- ---------- Bang giu doanh thu theo don / nguoi ban ----------
create table if not exists public.seller_escrow_holds (
  id bigint generated always as identity primary key,
  order_id bigint not null references public.shop_orders(id),
  seller_id uuid not null references public.profiles(id),
  amount bigint not null check (amount > 0),
  -- Phan tien thuc te dang nam trong escrow. Don moi: = amount.
  -- Don cu da cong thang vao vi truoc 005: = phan thu hoi duoc tu vi,
  -- phan con lai (amount - secured_amount) nguoi ban da giu/rut.
  secured_amount bigint not null default 0
    check (secured_amount >= 0 and secured_amount <= amount),
  status text not null default 'held'
    check (status in ('held','released','refunded')),
  held_at timestamptz not null default now(),
  release_at timestamptz,
  released_at timestamptz,
  refunded_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (order_id, seller_id)
);
create index if not exists seller_escrow_holds_seller_idx
  on public.seller_escrow_holds(seller_id, status, release_at);
create index if not exists seller_escrow_holds_due_idx
  on public.seller_escrow_holds(status, release_at);

-- ---------- No hoan tien cua nguoi ban (san ung truoc cho nguoi mua) ----------
create table if not exists public.seller_refund_debts (
  id bigint generated always as identity primary key,
  order_id bigint not null references public.shop_orders(id),
  seller_id uuid not null references public.profiles(id),
  amount bigint not null check (amount > 0),
  remaining bigint not null check (remaining >= 0),
  status text not null default 'open' check (status in ('open','settled')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (order_id, seller_id)
);
create index if not exists seller_refund_debts_seller_idx
  on public.seller_refund_debts(seller_id, status, created_at);

-- ---------- Ham noi bo: dua doanh thu don vao escrow (1 lan / don / ban) ----------
create or replace function public.hold_shop_sellers(p_order_id bigint)
returns void language plpgsql security definer set search_path = public as $$
declare v record; v_order public.shop_orders; v_hold_id bigint;
begin
  select * into v_order from public.shop_orders where id = p_order_id;
  if not found then return; end if;
  for v in
    select seller_id, sum(unit_price * quantity)::bigint as amount
    from public.shop_order_items
    where order_id = p_order_id and seller_id is not null
    group by seller_id
  loop
    -- Don cu da cong thang vao vi truoc 005 (co sale-order- trong so cai)
    -- thi khong giu them lan hai; backfill o cuoi file xu ly cac don do.
    if exists (select 1 from public.wallet_ledger
               where user_id = v.seller_id
                 and idempotency_key = 'sale-order-' || p_order_id::text) then
      continue;
    end if;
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
    end if;
  end loop;
end $$;

-- credit_shop_sellers la ten ham cu duoc checkout_cart (002) va
-- admin_review_shop_order (004) goi khi don duoc tra tien. Tu 005 ham nay
-- chi GHI NHAN doanh thu vao escrow, khong cong vi rut duoc nua.
create or replace function public.credit_shop_sellers(p_order_id bigint)
returns void language plpgsql security definer set search_path = public as $$
begin
  perform public.hold_shop_sellers(p_order_id);
end $$;

-- ---------- Ham noi bo: giai ngan escrow cua 1 don ----------
-- Chi khi delivered; p_force = admin bo qua thoi gian cho 3 ngay.
-- Tru no hoan tien cu truoc, phan con lai moi vao vi rut duoc.
create or replace function public.release_shop_escrow(
  p_order_id bigint, p_force boolean default false
) returns int language plpgsql security definer set search_path = public as $$
declare
  v_order public.shop_orders; v_hold record; v_debt record;
  v_offset bigint; v_credit bigint; v_balance bigint; v_count int := 0;
begin
  select * into v_order from public.shop_orders where id = p_order_id for update;
  if not found then raise exception 'order_not_found'; end if;
  if v_order.fulfillment_status <> 'delivered' then
    raise exception 'escrow_release_requires_delivered:%', v_order.fulfillment_status;
  end if;
  for v_hold in
    select * from public.seller_escrow_holds
    where order_id = p_order_id and status = 'held'
    order by seller_id for update
  loop
    if not p_force and (v_hold.release_at is null or v_hold.release_at > now()) then
      continue;
    end if;
    v_credit := v_hold.secured_amount;
    -- Tru no hoan tien dang mo cua nguoi ban truoc khi cong vi
    for v_debt in
      select * from public.seller_refund_debts
      where seller_id = v_hold.seller_id and status = 'open' and remaining > 0
      order by created_at, id for update
    loop
      exit when v_credit <= 0;
      v_offset := least(v_credit, v_debt.remaining);
      update public.seller_refund_debts
      set remaining = remaining - v_offset,
          status = case when remaining - v_offset = 0 then 'settled' else 'open' end,
          updated_at = now()
      where id = v_debt.id;
      update public.wallets
      set refund_debt = greatest(refund_debt - v_offset, 0), updated_at = now()
      where user_id = v_hold.seller_id;
      v_credit := v_credit - v_offset;
    end loop;
    insert into public.wallets(user_id) values (v_hold.seller_id)
    on conflict (user_id) do nothing;
    update public.wallets
    set pending_balance = greatest(pending_balance - v_hold.secured_amount, 0),
        balance = balance + v_credit,
        version = version + 1, updated_at = now()
    where user_id = v_hold.seller_id returning balance into v_balance;
    if v_credit > 0 then
      insert into public.wallet_ledger(user_id, delta, balance_after, kind,
          reference_type, reference_id, idempotency_key)
      values (v_hold.seller_id, v_credit, v_balance, 'sale',
          'shop_order', p_order_id::text, 'sale-release-' || p_order_id::text)
      on conflict (user_id, idempotency_key) do nothing;
    end if;
    update public.seller_escrow_holds
    set status = 'released', released_at = now(), updated_at = now()
    where id = v_hold.id;
    v_count := v_count + 1;
  end loop;
  return v_count;
end $$;

-- ---------- RPC admin: giai ngan som (van phai delivered) ----------
create or replace function public.admin_release_escrow(p_order_id bigint)
returns int language plpgsql security definer set search_path = public as $$
declare v_count int;
begin
  if not public.is_admin() then raise exception 'admin_only'; end if;
  v_count := public.release_shop_escrow(p_order_id, true);
  insert into public.admin_logs(admin_id, action, target_type, target_id, detail)
  values (auth.uid(), 'escrow_release', 'shop_order', p_order_id::text,
          jsonb_build_object('released_holds', v_count));
  return v_count;
end $$;

-- ---------- RPC: giai ngan cac khoan da den han ----------
-- Admin giai ngan tat ca; nguoi ban chi giai ngan cua minh.
create or replace function public.release_due_escrows()
returns int language plpgsql security definer set search_path = public as $$
declare v_order_id bigint; v_total int := 0;
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;
  for v_order_id in
    select distinct h.order_id
    from public.seller_escrow_holds h
    join public.shop_orders o on o.id = h.order_id
    where h.status = 'held'
      and o.fulfillment_status = 'delivered'
      and h.release_at is not null and h.release_at <= now()
      and (public.is_admin() or h.seller_id = auth.uid())
  loop
    v_total := v_total + public.release_shop_escrow(v_order_id, false);
  end loop;
  return v_total;
end $$;

-- ---------- RPC admin xu ly don: ban 005 (escrow + hoan tien 1 lan) ----------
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
  if p_action not in ('confirm','ship','deliver','mark_paid','cancel') then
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
        select seller_id, sum(unit_price * quantity)::bigint as amount
        from public.shop_order_items
        where order_id = p_order_id and seller_id is not null
        group by seller_id
      loop
        select * into v_hold from public.seller_escrow_holds
        where order_id = p_order_id and seller_id = v.seller_id for update;
        if found and v_hold.status = 'held' then
          update public.wallets
          set pending_balance = greatest(pending_balance - v_hold.secured_amount, 0),
              version = version + 1, updated_at = now()
          where user_id = v.seller_id;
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
            end if;
          end if;
        end if;
      end loop;
      -- Hoan nguoi mua du, dung 1 lan, ke ca khi nguoi ban da rut tien.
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

-- ---------- Backfill don cu da tra, chua giao, da cong thang vao vi ----------
-- Thu hoi phan con trong vi vao escrow; phan da rut de lai, khi huy don
-- se ghi no (xem nhanh cancel). Chay lai khong thu hoi lan hai vi da co hold.
do $$
declare v record; v_balance bigint; v_secured bigint; v_hold_id bigint;
begin
  for v in
    select o.id as order_id, i.seller_id,
           sum(i.unit_price * i.quantity)::bigint as amount
    from public.shop_orders o
    join public.shop_order_items i on i.order_id = o.id
    where o.payment_status = 'paid'
      and o.fulfillment_status in ('pending','confirmed','shipping')
      and i.seller_id is not null
      and exists (select 1 from public.wallet_ledger l
                  where l.user_id = i.seller_id
                    and l.idempotency_key = 'sale-order-' || o.id::text)
      and not exists (select 1 from public.seller_escrow_holds h
                      where h.order_id = o.id and h.seller_id = i.seller_id)
    group by o.id, i.seller_id
  loop
    insert into public.wallets(user_id) values (v.seller_id)
    on conflict (user_id) do nothing;
    select balance into v_balance from public.wallets
    where user_id = v.seller_id for update;
    v_secured := least(coalesce(v_balance, 0), v.amount);
    insert into public.seller_escrow_holds(
        order_id, seller_id, amount, secured_amount, status)
    values (v.order_id, v.seller_id, v.amount, v_secured, 'held')
    on conflict (order_id, seller_id) do nothing
    returning id into v_hold_id;
    if v_hold_id is not null and v_secured > 0 then
      update public.wallets
      set balance = balance - v_secured,
          pending_balance = pending_balance + v_secured,
          version = version + 1, updated_at = now()
      where user_id = v.seller_id;
    end if;
  end loop;
end $$;

-- ---------- RLS + grants ----------
alter table public.seller_escrow_holds enable row level security;
alter table public.seller_refund_debts enable row level security;
drop policy if exists "escrow holds read own or admin" on public.seller_escrow_holds;
create policy "escrow holds read own or admin" on public.seller_escrow_holds
  for select using (seller_id = auth.uid() or public.is_admin());
drop policy if exists "refund debts read own or admin" on public.seller_refund_debts;
create policy "refund debts read own or admin" on public.seller_refund_debts
  for select using (seller_id = auth.uid() or public.is_admin());
revoke all on public.seller_escrow_holds, public.seller_refund_debts
  from anon, authenticated;
grant select on public.seller_escrow_holds, public.seller_refund_debts
  to authenticated;

revoke all on function public.hold_shop_sellers(bigint) from public, anon, authenticated;
revoke all on function public.credit_shop_sellers(bigint) from public, anon, authenticated;
revoke all on function public.release_shop_escrow(bigint,boolean) from public, anon, authenticated;
revoke all on function public.admin_release_escrow(bigint) from public, anon;
revoke all on function public.release_due_escrows() from public, anon;
revoke all on function public.admin_review_shop_order(bigint,text) from public, anon;
grant execute on function public.admin_release_escrow(bigint) to authenticated;
grant execute on function public.release_due_escrows() to authenticated;
grant execute on function public.admin_review_shop_order(bigint,text) to authenticated;

-- ---------- Kiem chung ----------
select 'fix_005_ok' as ket_qua,
  (select count(*) from pg_tables where schemaname = 'public'
     and tablename in ('seller_escrow_holds','seller_refund_debts')) as bang_escrow_2,
  (select count(*) from information_schema.columns
   where table_schema = 'public' and table_name = 'wallets'
     and column_name in ('pending_balance','refund_debt')) as cot_vi_2,
  (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public'
     and p.proname in ('admin_release_escrow','release_due_escrows')) as rpc_escrow_2;
