-- ============================================================
-- TECHSTORE marketplace migration
-- Chay SAU supabase/schema.sql, trong SQL Editor project TECH-STORE-SHOP
-- (ref hcubbtxdtlgmjyhvcdpy). Idempotent: chay lai khong xoa du lieu.
-- Bo sung: nguoi mua/nguoi ban, san pham vat ly + ton kho, don giao hang,
-- pay later / tra truoc so du / chuyen khoan, rut tien toi thieu 300.000d.
-- Khong chua secret key / mat khau. Khong dung production trung tam.
-- ============================================================

create extension if not exists pgcrypto;

-- ---------- Profiles: loai tai khoan + thong tin giao hang ----------
alter table public.profiles
  add column if not exists account_type text not null default 'buyer'
    check (account_type in ('buyer','seller')),
  add column if not exists phone text,
  add column if not exists address text;

-- ---------- Products: nguoi ban + danh muc + ton kho vat ly ----------
alter table public.products
  add column if not exists seller_id uuid references public.profiles(id),
  add column if not exists category text not null default 'Khac',
  add column if not exists stock_qty int not null default 0 check (stock_qty >= 0),
  add column if not exists status text not null default 'approved'
    check (status in ('pending','approved','rejected','inactive'));

create index if not exists products_status_idx
  on public.products(status, is_active, category);
create index if not exists products_seller_idx
  on public.products(seller_id, created_at desc);

-- ---------- So cai: them loai giao dich marketplace ----------
alter table public.wallet_ledger drop constraint if exists wallet_ledger_kind_check;
alter table public.wallet_ledger add constraint wallet_ledger_kind_check
  check (kind in ('topup','purchase','refund','admin_adjust','bonus',
                  'sale','withdrawal','withdrawal_refund'));

-- ---------- Don hang giao hang (tach khoi orders kho acc so cu) ----------
create table if not exists public.shop_orders (
  id bigint generated always as identity primary key,
  buyer_id uuid not null references public.profiles(id),
  total_price bigint not null check (total_price >= 0),
  payment_method text not null
    check (payment_method in ('balance','paylater','transfer')),
  payment_status text not null default 'pending'
    check (payment_status in ('pending','paid','refunded','cancelled')),
  fulfillment_status text not null default 'pending'
    check (fulfillment_status in ('pending','confirmed','shipping','delivered','cancelled')),
  note text,
  shipping_name text,
  shipping_phone text,
  shipping_address text,
  idempotency_key text not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (buyer_id, idempotency_key)
);
create index if not exists shop_orders_buyer_idx
  on public.shop_orders(buyer_id, created_at desc);
create index if not exists shop_orders_status_idx
  on public.shop_orders(fulfillment_status, payment_status, created_at desc);

create table if not exists public.shop_order_items (
  id bigint generated always as identity primary key,
  order_id bigint not null references public.shop_orders(id) on delete cascade,
  product_id bigint references public.products(id),
  seller_id uuid references public.profiles(id),
  product_name text not null,
  unit_price bigint not null check (unit_price >= 0),
  quantity int not null check (quantity > 0 and quantity <= 100),
  created_at timestamptz not null default now()
);
create index if not exists shop_order_items_order_idx
  on public.shop_order_items(order_id);
create index if not exists shop_order_items_seller_idx
  on public.shop_order_items(seller_id, created_at desc);

-- ---------- Rut tien nguoi ban (toi thieu 300.000d) ----------
create table if not exists public.withdrawals (
  id bigint generated always as identity primary key,
  user_id uuid not null references public.profiles(id),
  amount bigint not null check (amount >= 300000),
  payout_info text not null,
  status text not null default 'pending'
    check (status in ('pending','approved','rejected','cancelled')),
  reviewed_by uuid references public.profiles(id),
  reviewed_at timestamptz,
  review_note text,
  idempotency_key text not null,
  created_at timestamptz not null default now(),
  unique (user_id, idempotency_key)
);
create index if not exists withdrawals_status_idx
  on public.withdrawals(status, created_at desc);
create index if not exists withdrawals_user_idx
  on public.withdrawals(user_id, created_at desc);

-- ---------- Ton kho cong khai: ton vat ly + kho acc cu ----------
create or replace view public.product_stock
with (security_invoker = false) as
select p.id as product_id, p.slug, p.name, p.price,
       (p.stock_qty + count(i.id) filter (where i.status = 'available'))::int as available,
       p.category, p.description, p.image_url, p.seller_id, p.status, p.stock_qty
from public.products p
left join public.inventory_accounts i on i.product_id = p.id
where p.is_active and p.status = 'approved'
group by p.id, p.slug, p.name, p.price, p.category, p.description,
         p.image_url, p.seller_id, p.status, p.stock_qty;

-- ---------- Dang ky: luu loai tai khoan tu metadata ----------
create or replace function public.handle_new_user()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  insert into public.profiles(id, username, display_name, account_type)
  values (new.id,
          nullif(new.raw_user_meta_data->>'username',''),
          nullif(new.raw_user_meta_data->>'display_name',''),
          case when new.raw_user_meta_data->>'account_type' = 'seller'
               then 'seller' else 'buyer' end)
  on conflict (id) do nothing;
  insert into public.wallets(user_id) values (new.id)
  on conflict (user_id) do nothing;
  return new;
end $$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.handle_new_user();

-- Backfill profile/vi cho user da dang ky truoc migration
insert into public.profiles(id) select id from auth.users
on conflict (id) do nothing;
insert into public.wallets(user_id) select id from public.profiles
on conflict (user_id) do nothing;

-- ---------- RPC: doi loai tai khoan mua/ban ----------
create or replace function public.set_account_type(p_account_type text)
returns public.profiles
language plpgsql security definer set search_path = public as $$
declare v_row public.profiles;
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;
  if p_account_type not in ('buyer','seller') then raise exception 'invalid_account_type'; end if;
  update public.profiles set account_type = p_account_type, updated_at = now()
  where id = auth.uid() returning * into v_row;
  return v_row;
end $$;

-- ---------- RPC: nguoi ban dang san pham (cho admin duyet) ----------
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
    raise exception 'seller_only';
  end if;
  if coalesce(trim(p_name),'') = '' then raise exception 'missing_name'; end if;
  if p_price <= 0 then raise exception 'invalid_price'; end if;
  if p_stock_qty < 0 or p_stock_qty > 100000 then raise exception 'invalid_stock'; end if;
  if (select count(*) from public.products
      where seller_id = auth.uid() and status = 'pending') >= 50 then
    raise exception 'too_many_pending_products';
  end if;
  v_slug := 'sp-' || substr(md5(auth.uid()::text || clock_timestamp()::text), 1, 16);
  insert into public.products(slug, name, description, price, image_url,
      is_active, seller_id, category, stock_qty, status)
  values (v_slug, trim(p_name), p_description, p_price, p_image_url,
      false, auth.uid(), coalesce(nullif(trim(p_category),''),'Khac'),
      p_stock_qty, 'pending')
  returning * into v_row;
  return v_row;
end $$;

-- ---------- RPC: admin duyet san pham nguoi ban ----------
create or replace function public.admin_review_product(
  p_product_id bigint, p_approve boolean
) returns public.products
language plpgsql security definer set search_path = public as $$
declare v_row public.products;
begin
  if not public.is_admin() then raise exception 'admin_only'; end if;
  update public.products
  set status = case when p_approve then 'approved' else 'rejected' end,
      is_active = p_approve, updated_at = now()
  where id = p_product_id returning * into v_row;
  if not found then raise exception 'product_not_found'; end if;
  insert into public.admin_logs(admin_id, action, target_type, target_id, detail)
  values (auth.uid(), case when p_approve then 'product_approve' else 'product_reject' end,
          'product', p_product_id::text, jsonb_build_object('seller_id', v_row.seller_id));
  return v_row;
end $$;

-- ---------- Ham noi bo: cong doanh thu cho nguoi ban (1 lan / don / ban) ----------
create or replace function public.credit_shop_sellers(p_order_id bigint)
returns void language plpgsql security definer set search_path = public as $$
declare v record; v_balance bigint;
begin
  for v in
    select seller_id, sum(unit_price * quantity)::bigint as amount
    from public.shop_order_items
    where order_id = p_order_id and seller_id is not null
    group by seller_id
  loop
    if exists (select 1 from public.wallet_ledger
               where user_id = v.seller_id
                 and idempotency_key = 'sale-order-' || p_order_id::text) then
      continue;
    end if;
    insert into public.wallets(user_id) values (v.seller_id)
    on conflict (user_id) do nothing;
    update public.wallets
    set balance = balance + v.amount, version = version + 1, updated_at = now()
    where user_id = v.seller_id returning balance into v_balance;
    insert into public.wallet_ledger(user_id, delta, balance_after, kind,
        reference_type, reference_id, idempotency_key)
    values (v.seller_id, v.amount, v_balance, 'sale',
        'shop_order', p_order_id::text, 'sale-order-' || p_order_id::text);
  end loop;
end $$;

-- ---------- RPC: dat hang gio hang (giao hang, pay later / tra truoc) ----------
-- p_items: [{"product_id":1,"quantity":2}, ...]
create or replace function public.checkout_cart(
  p_items jsonb, p_payment_method text, p_idempotency_key text,
  p_note text default null, p_shipping_name text default null,
  p_shipping_phone text default null, p_shipping_address text default null
) returns public.shop_orders
language plpgsql security definer set search_path = public as $$
declare
  v_order public.shop_orders; v_item jsonb; v_product public.products;
  v_total bigint := 0; v_balance bigint; v_qty int;
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;
  if exists (select 1 from public.profiles where id = auth.uid() and is_banned) then
    raise exception 'account_banned';
  end if;
  if p_payment_method not in ('balance','paylater','transfer') then
    raise exception 'invalid_payment_method';
  end if;
  if coalesce(trim(p_idempotency_key),'') = '' then raise exception 'missing_idempotency_key'; end if;
  if jsonb_typeof(p_items) <> 'array'
     or jsonb_array_length(p_items) = 0 or jsonb_array_length(p_items) > 50 then
    raise exception 'invalid_items';
  end if;

  select * into v_order from public.shop_orders
  where buyer_id = auth.uid() and idempotency_key = p_idempotency_key;
  if found then return v_order; end if;

  -- Khoa + kiem ton + tinh tong truoc khi tao don
  for v_item in select * from jsonb_array_elements(p_items) loop
    v_qty := coalesce((v_item->>'quantity')::int, 0);
    if v_qty <= 0 or v_qty > 100 then raise exception 'invalid_quantity'; end if;
    select * into v_product from public.products
    where id = (v_item->>'product_id')::bigint
      and is_active and status = 'approved'
    for update;
    if not found then raise exception 'product_not_found_or_inactive'; end if;
    if v_product.stock_qty < v_qty then
      raise exception 'out_of_stock:%', v_product.name;
    end if;
    v_total := v_total + v_product.price * v_qty;
  end loop;

  if p_payment_method = 'balance' then
    insert into public.wallets(user_id) values (auth.uid())
    on conflict (user_id) do nothing;
    select balance into v_balance from public.wallets
    where user_id = auth.uid() for update;
    if v_balance < v_total then raise exception 'insufficient_balance'; end if;
  end if;

  insert into public.shop_orders(buyer_id, total_price, payment_method,
      payment_status, note, shipping_name, shipping_phone, shipping_address,
      idempotency_key)
  values (auth.uid(), v_total, p_payment_method,
      case when p_payment_method = 'balance' then 'paid' else 'pending' end,
      p_note, p_shipping_name, p_shipping_phone, p_shipping_address,
      p_idempotency_key)
  returning * into v_order;

  for v_item in select * from jsonb_array_elements(p_items) loop
    v_qty := (v_item->>'quantity')::int;
    select * into v_product from public.products
    where id = (v_item->>'product_id')::bigint;
    update public.products set stock_qty = stock_qty - v_qty, updated_at = now()
    where id = v_product.id;
    insert into public.shop_order_items(order_id, product_id, seller_id,
        product_name, unit_price, quantity)
    values (v_order.id, v_product.id, v_product.seller_id,
        v_product.name, v_product.price, v_qty);
  end loop;

  if p_payment_method = 'balance' and v_total > 0 then
    update public.wallets
    set balance = balance - v_total, total_spent = total_spent + v_total,
        version = version + 1, updated_at = now()
    where user_id = auth.uid() returning balance into v_balance;
    insert into public.wallet_ledger(user_id, delta, balance_after, kind,
        reference_type, reference_id, idempotency_key)
    values (auth.uid(), -v_total, v_balance, 'purchase',
        'shop_order', v_order.id::text, 'shop-order-' || v_order.id::text);
    perform public.credit_shop_sellers(v_order.id);
  end if;

  return v_order;
end $$;

-- ---------- RPC: admin xu ly don (xac nhan / giao / da tra / huy) ----------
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
  select * into v_order from public.shop_orders where id = p_order_id for update;
  if not found then raise exception 'order_not_found'; end if;
  if v_order.fulfillment_status = 'cancelled' then raise exception 'order_cancelled'; end if;

  if p_action = 'cancel' then
    if v_order.fulfillment_status = 'delivered' then raise exception 'order_delivered'; end if;
    -- Hoan ton kho
    update public.products p set stock_qty = p.stock_qty + i.quantity, updated_at = now()
    from (select product_id, sum(quantity) as quantity
          from public.shop_order_items
          where order_id = p_order_id and product_id is not null
          group by product_id) i
    where p.id = i.product_id;
    if v_order.payment_status = 'paid' then
      -- Tru lai doanh thu nguoi ban (neu da cong), hoan tien nguoi mua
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
              'shop_order', p_order_id::text, 'sale-refund-' || p_order_id::text);
        end if;
      end loop;
      update public.wallets
      set balance = balance + v_order.total_price, version = version + 1, updated_at = now()
      where user_id = v_order.buyer_id returning balance into v_balance;
      insert into public.wallet_ledger(user_id, delta, balance_after, kind,
          reference_type, reference_id, idempotency_key)
      values (v_order.buyer_id, v_order.total_price, v_balance, 'refund',
          'shop_order', p_order_id::text, 'shop-refund-' || p_order_id::text)
      on conflict (user_id, idempotency_key) do nothing;
    end if;
    update public.shop_orders
    set fulfillment_status = 'cancelled',
        payment_status = case when payment_status = 'paid' then 'refunded' else 'cancelled' end,
        updated_at = now()
    where id = p_order_id returning * into v_order;

  elsif p_action = 'mark_paid' or p_action = 'deliver' then
    if v_order.payment_status <> 'paid' then
      perform public.credit_shop_sellers(p_order_id);
    end if;
    update public.shop_orders
    set payment_status = 'paid',
        fulfillment_status = case when p_action = 'deliver' then 'delivered'
                                  else fulfillment_status end,
        updated_at = now()
    where id = p_order_id returning * into v_order;

  else
    update public.shop_orders
    set fulfillment_status = case when p_action = 'confirm' then 'confirmed'
                                  else 'shipping' end,
        updated_at = now()
    where id = p_order_id returning * into v_order;
  end if;

  insert into public.admin_logs(admin_id, action, target_type, target_id, detail)
  values (auth.uid(), 'shop_order_' || p_action, 'shop_order', p_order_id::text,
          jsonb_build_object('payment_status', v_order.payment_status,
                             'fulfillment_status', v_order.fulfillment_status));
  return v_order;
end $$;

-- ---------- RPC: rut tien (giu so du ngay khi gui, toi thieu 300k) ----------
create or replace function public.request_withdrawal(
  p_amount bigint, p_payout_info text, p_idempotency_key text
) returns public.withdrawals
language plpgsql security definer set search_path = public as $$
declare v_row public.withdrawals; v_balance bigint;
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;
  if not exists (select 1 from public.profiles
                 where id = auth.uid() and not is_banned
                   and (account_type = 'seller' or is_admin)) then
    raise exception 'seller_only';
  end if;
  if p_amount < 300000 then raise exception 'withdrawal_min_300000'; end if;
  if coalesce(trim(p_payout_info),'') = '' then raise exception 'missing_payout_info'; end if;
  if coalesce(trim(p_idempotency_key),'') = '' then raise exception 'missing_idempotency_key'; end if;

  select * into v_row from public.withdrawals
  where user_id = auth.uid() and idempotency_key = p_idempotency_key;
  if found then return v_row; end if;

  select balance into v_balance from public.wallets
  where user_id = auth.uid() for update;
  if coalesce(v_balance,0) < p_amount then raise exception 'insufficient_balance'; end if;

  insert into public.withdrawals(user_id, amount, payout_info, idempotency_key)
  values (auth.uid(), p_amount, trim(p_payout_info), p_idempotency_key)
  returning * into v_row;

  update public.wallets
  set balance = balance - p_amount, version = version + 1, updated_at = now()
  where user_id = auth.uid() returning balance into v_balance;
  insert into public.wallet_ledger(user_id, delta, balance_after, kind,
      reference_type, reference_id, idempotency_key)
  values (auth.uid(), -p_amount, v_balance, 'withdrawal',
      'withdrawal', v_row.id::text, 'withdrawal-' || v_row.id::text);
  return v_row;
end $$;

create or replace function public.admin_review_withdrawal(
  p_withdrawal_id bigint, p_approve boolean, p_note text default null
) returns public.withdrawals
language plpgsql security definer set search_path = public as $$
declare v_row public.withdrawals; v_balance bigint;
begin
  if not public.is_admin() then raise exception 'admin_only'; end if;
  select * into v_row from public.withdrawals where id = p_withdrawal_id for update;
  if not found then raise exception 'withdrawal_not_found'; end if;
  if v_row.status <> 'pending' then
    raise exception 'withdrawal_already_reviewed:%', v_row.status;
  end if;
  if p_approve then
    update public.withdrawals
    set status = 'approved', reviewed_by = auth.uid(),
        reviewed_at = now(), review_note = p_note
    where id = p_withdrawal_id returning * into v_row;
  else
    update public.wallets
    set balance = balance + v_row.amount, version = version + 1, updated_at = now()
    where user_id = v_row.user_id returning balance into v_balance;
    insert into public.wallet_ledger(user_id, delta, balance_after, kind,
        reference_type, reference_id, idempotency_key, note)
    values (v_row.user_id, v_row.amount, v_balance, 'withdrawal_refund',
        'withdrawal', v_row.id::text, 'withdrawal-refund-' || v_row.id::text, p_note);
    update public.withdrawals
    set status = 'rejected', reviewed_by = auth.uid(),
        reviewed_at = now(), review_note = p_note
    where id = p_withdrawal_id returning * into v_row;
  end if;
  insert into public.admin_logs(admin_id, action, target_type, target_id, detail)
  values (auth.uid(), case when p_approve then 'withdrawal_approve' else 'withdrawal_reject' end,
          'withdrawal', p_withdrawal_id::text,
          jsonb_build_object('user_id', v_row.user_id, 'amount', v_row.amount));
  return v_row;
end $$;

-- ---------- Seed san pham TECHSTORE (chi them neu chua co slug) ----------
insert into public.products(slug, name, description, price, category, stock_qty, status, is_active) values
('rtx-4070-super-12gb','GeForce RTX 4070 SUPER 12GB','12GB GDDR6X · DLSS 3',19990000,'Card đồ họa',20,'approved',true),
('ryzen-7-7800x3d','AMD Ryzen 7 7800X3D','8 nhân 16 luồng · AM5',8790000,'CPU',20,'approved',true),
('kingston-fury-beast-rgb-32gb-ddr5','Kingston Fury Beast RGB 32GB DDR5','2×16GB · DDR5 6000',13990000,'RAM',20,'approved',true),
('samsung-990-pro-1tb','Samsung 990 PRO 1TB','PCIe 4.0 · 7.450MB/s',5490000,'SSD',20,'approved',true),
('kingston-nv3-1tb','Kingston NV3 1TB','NVMe PCIe 4.0',4290000,'SSD',20,'approved',true),
('asus-rog-strix-b650e-f','ASUS ROG STRIX B650E-F','AMD B650E · Wi-Fi 6E',7190000,'Mainboard',20,'approved',true),
('corsair-rm850e-850w','Corsair RM850e 850W','80 PLUS Gold · Modular',2890000,'Nguồn',20,'approved',true),
('arduino-uno-r4-wifi','Arduino UNO R4 WiFi','Wi-Fi · USB-C',690000,'Arduino',50,'approved',true),
('esp32-dev-board','ESP32 Development Board','Wi-Fi + Bluetooth',185000,'ESP32',100,'approved',true),
('raspberry-pi-5-8gb','Raspberry Pi 5 8GB','Single-board computer',2490000,'Raspberry Pi',20,'approved',true),
('lg-ultragear-24gn65r','LG UltraGear 24GN65R 24"','FHD IPS · 144Hz · 1ms',3490000,'Màn hình',20,'approved',true),
('asus-tuf-vg27aq','ASUS TUF VG27AQ 27"','QHD IPS · 165Hz',6490000,'Màn hình',20,'approved',true),
('samsung-odyssey-g5-32','Samsung Odyssey G5 32"','QHD cong · 165Hz',7990000,'Màn hình',20,'approved',true),
('dell-p2422h','Dell P2422H 24"','FHD IPS văn phòng',3890000,'Màn hình',20,'approved',true),
('msi-g274qpf','MSI G274QPF 27"','QHD Rapid IPS · 170Hz',5990000,'Màn hình',20,'approved',true),
('gigabyte-m27q','Gigabyte M27Q 27"','QHD IPS · 170Hz · KVM',6890000,'Màn hình',20,'approved',true),
('intel-core-i5-14400f','Intel Core i5-14400F','10 nhân · LGA1700',4590000,'CPU',20,'approved',true),
('rtx-4060-ti-8gb','GeForce RTX 4060 Ti 8GB','8GB GDDR6 · DLSS 3',10990000,'Card đồ họa',20,'approved',true),
('deepcool-ak620','DeepCool AK620','Dual tower CPU cooler',1390000,'Tản nhiệt',20,'approved',true),
('lian-li-lancool-216','Lian Li Lancool 216','Mid tower airflow',2390000,'Vỏ case',20,'approved',true)
on conflict (slug) do nothing;

-- ---------- RLS ----------
alter table public.shop_orders enable row level security;
alter table public.shop_order_items enable row level security;
alter table public.withdrawals enable row level security;

drop policy if exists "products read active or admin" on public.products;
create policy "products read active or admin" on public.products
  for select using (
    (is_active and status = 'approved')
    or seller_id = auth.uid()
    or public.is_admin());

drop policy if exists "shop orders read own seller admin" on public.shop_orders;
create policy "shop orders read own seller admin" on public.shop_orders
  for select using (
    buyer_id = auth.uid() or public.is_admin()
    or exists (select 1 from public.shop_order_items i
               where i.order_id = id and i.seller_id = auth.uid()));

drop policy if exists "shop order items read own seller admin" on public.shop_order_items;
create policy "shop order items read own seller admin" on public.shop_order_items
  for select using (
    seller_id = auth.uid() or public.is_admin()
    or exists (select 1 from public.shop_orders o
               where o.id = order_id and o.buyer_id = auth.uid()));

drop policy if exists "withdrawals read own or admin" on public.withdrawals;
create policy "withdrawals read own or admin" on public.withdrawals
  for select using (user_id = auth.uid() or public.is_admin());

-- ---------- Grants ----------
revoke all on public.shop_orders, public.shop_order_items, public.withdrawals
  from anon, authenticated;
grant select on public.shop_orders, public.shop_order_items, public.withdrawals
  to authenticated;
grant select on public.products to anon, authenticated;
grant select on public.product_stock to anon, authenticated;
grant update (display_name, username, phone, address) on public.profiles to authenticated;

revoke all on function public.set_account_type(text) from public, anon;
revoke all on function public.seller_create_product(text,bigint,int,text,text,text) from public, anon;
revoke all on function public.admin_review_product(bigint,boolean) from public, anon;
revoke all on function public.checkout_cart(jsonb,text,text,text,text,text,text) from public, anon;
revoke all on function public.admin_review_shop_order(bigint,text) from public, anon;
revoke all on function public.request_withdrawal(bigint,text,text) from public, anon;
revoke all on function public.admin_review_withdrawal(bigint,boolean,text) from public, anon;
revoke all on function public.credit_shop_sellers(bigint) from public, anon, authenticated;

grant execute on function public.set_account_type(text) to authenticated;
grant execute on function public.seller_create_product(text,bigint,int,text,text,text) to authenticated;
grant execute on function public.admin_review_product(bigint,boolean) to authenticated;
grant execute on function public.checkout_cart(jsonb,text,text,text,text,text,text) to authenticated;
grant execute on function public.admin_review_shop_order(bigint,text) to authenticated;
grant execute on function public.request_withdrawal(bigint,text,text) to authenticated;
grant execute on function public.admin_review_withdrawal(bigint,boolean,text) to authenticated;

-- ---------- Kiem chung ----------
select
  (select count(*) from pg_tables where schemaname = 'public'
     and tablename in ('shop_orders','shop_order_items','withdrawals')) as bang_marketplace_3,
  (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and p.proname in
       ('set_account_type','seller_create_product','admin_review_product',
        'checkout_cart','admin_review_shop_order','request_withdrawal',
        'admin_review_withdrawal')) as rpc_marketplace_7,
  (select count(*) from public.products where status = 'approved' and is_active) as san_pham_dang_ban;
