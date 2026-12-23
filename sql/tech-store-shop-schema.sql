-- ============================================================
-- Shop Supabase schema (du an shop moi cua Nguyen, ban ChatGPT)
-- Khong phai shop Blox Fruits, khong phai game.
-- Chay 1 lan trong SQL Editor cua Supabase project RIENG cho shop.
-- Idempotent: chay lai khong xoa du lieu.
-- Tien: VND, luu so nguyen (bigint), khong dung so thap phan.
-- ============================================================

create extension if not exists pgcrypto;

-- ---------- Ho so khach / admin ----------
create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  username text unique,
  display_name text,
  is_admin boolean not null default false,
  is_banned boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

-- ---------- Vi / so du ----------
create table if not exists public.wallets (
  user_id uuid primary key references public.profiles(id) on delete cascade,
  balance bigint not null default 0 check (balance >= 0),
  total_topup bigint not null default 0 check (total_topup >= 0),
  total_spent bigint not null default 0 check (total_spent >= 0),
  version bigint not null default 0,
  updated_at timestamptz not null default now()
);

-- So cai: moi lan cong/tru tien deu ghi 1 dong, khong sua/xoa.
create table if not exists public.wallet_ledger (
  id bigint generated always as identity primary key,
  user_id uuid not null references public.profiles(id),
  delta bigint not null check (delta <> 0),
  balance_after bigint not null check (balance_after >= 0),
  kind text not null check (kind in ('topup','purchase','refund','admin_adjust','bonus')),
  reference_type text,
  reference_id text,
  idempotency_key text,
  note text,
  created_at timestamptz not null default now(),
  unique (user_id, idempotency_key)
);

-- ---------- Yeu cau nap tien (duyet tay) ----------
create table if not exists public.topup_requests (
  id bigint generated always as identity primary key,
  user_id uuid not null references public.profiles(id),
  method text not null check (method in ('bank','momo','card')),
  amount bigint not null check (amount > 0 and amount <= 100000000),
  -- bank/momo: ma noi dung chuyen khoan; card: nha mang + menh gia
  -- KHONG luu ma the/serial dang ro o day neu tranh duoc:
  -- the cao gui qua Edge Function ma hoa, chi luu 4 so cuoi de doi soat.
  transfer_code text,
  card_carrier text,
  card_last4 text check (card_last4 is null or card_last4 ~ '^[0-9]{4}$'),
  card_payload_encrypted text,
  status text not null default 'pending'
    check (status in ('pending','approved','rejected','cancelled')),
  credited_amount bigint check (credited_amount is null or credited_amount >= 0),
  reviewed_by uuid references public.profiles(id),
  reviewed_at timestamptz,
  review_note text,
  idempotency_key text not null,
  created_at timestamptz not null default now(),
  unique (user_id, idempotency_key)
);
create index if not exists topup_requests_status_idx
  on public.topup_requests(status, created_at desc);
create index if not exists topup_requests_user_idx
  on public.topup_requests(user_id, created_at desc);

-- ---------- San pham ----------
create table if not exists public.products (
  id bigint generated always as identity primary key,
  slug text unique not null,
  name text not null,
  description text,
  price bigint not null check (price >= 0),
  image_url text,
  is_active boolean not null default true,
  sort_order int not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

-- ---------- Kho acc ----------
-- payload_encrypted: thong tin dang nhap DA MA HOA truoc khi dua vao DB
-- (Edge Function/admin tool giu khoa ma hoa ngoai DB, khong luu khoa o day).
-- Khach chua mua khong doc duoc bang nay (khong co policy select cho khach).
create table if not exists public.inventory_accounts (
  id bigint generated always as identity primary key,
  product_id bigint not null references public.products(id),
  payload_encrypted text not null,
  public_note text,
  status text not null default 'available'
    check (status in ('available','reserved','sold','disabled')),
  sold_order_id bigint,
  created_at timestamptz not null default now(),
  sold_at timestamptz
);
create index if not exists inventory_available_idx
  on public.inventory_accounts(product_id, status, id);

-- ---------- Don hang ----------
create table if not exists public.orders (
  id bigint generated always as identity primary key,
  user_id uuid not null references public.profiles(id),
  product_id bigint not null references public.products(id),
  quantity int not null check (quantity > 0 and quantity <= 100),
  unit_price bigint not null check (unit_price >= 0),
  total_price bigint not null check (total_price >= 0),
  status text not null default 'completed'
    check (status in ('completed','refunded','cancelled')),
  idempotency_key text not null,
  created_at timestamptz not null default now(),
  unique (user_id, idempotency_key)
);
create index if not exists orders_user_idx
  on public.orders(user_id, created_at desc);

create table if not exists public.order_items (
  id bigint generated always as identity primary key,
  order_id bigint not null references public.orders(id) on delete cascade,
  inventory_account_id bigint not null unique references public.inventory_accounts(id),
  created_at timestamptz not null default now()
);

-- Acc da giao: chi chu don doc duoc. Van luu ban ma hoa;
-- web/Edge Function giai ma cho dung chu don sau khi xac thuc.
create table if not exists public.delivered_accounts (
  id bigint generated always as identity primary key,
  order_id bigint not null references public.orders(id) on delete cascade,
  user_id uuid not null references public.profiles(id),
  inventory_account_id bigint not null unique references public.inventory_accounts(id),
  payload_encrypted text not null,
  delivered_at timestamptz not null default now()
);
create index if not exists delivered_user_idx
  on public.delivered_accounts(user_id, delivered_at desc);

-- ---------- Log admin ----------
create table if not exists public.admin_logs (
  id bigint generated always as identity primary key,
  admin_id uuid references public.profiles(id),
  action text not null,
  target_type text,
  target_id text,
  detail jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);

-- FK sold_order_id sau khi orders ton tai
do $$ begin
  alter table public.inventory_accounts
    add constraint inventory_sold_order_fk
    foreign key (sold_order_id) references public.orders(id);
exception when duplicate_object then null; end $$;

-- ---------- Ton kho cong khai (chi so luong) ----------
create or replace view public.product_stock
with (security_invoker = false) as
select p.id as product_id, p.slug, p.name, p.price,
       count(i.id) filter (where i.status = 'available')::int as available
from public.products p
left join public.inventory_accounts i on i.product_id = p.id
where p.is_active
group by p.id, p.slug, p.name, p.price;

-- ============================================================
-- Ham phu
-- ============================================================
create or replace function public.is_admin()
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce((select is_admin and not is_banned
                   from public.profiles where id = auth.uid()), false);
$$;

create or replace function public.handle_new_user()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  insert into public.profiles(id, username, display_name)
  values (new.id,
          nullif(new.raw_user_meta_data->>'username',''),
          nullif(new.raw_user_meta_data->>'display_name',''))
  on conflict (id) do nothing;
  insert into public.wallets(user_id) values (new.id)
  on conflict (user_id) do nothing;
  return new;
end $$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.handle_new_user();

-- ============================================================
-- RPC: tao yeu cau nap (chong gui trung bang idempotency_key)
-- ============================================================
create or replace function public.create_topup_request(
  p_method text, p_amount bigint, p_idempotency_key text,
  p_transfer_code text default null,
  p_card_carrier text default null,
  p_card_last4 text default null,
  p_card_payload_encrypted text default null
) returns public.topup_requests
language plpgsql security definer set search_path = public as $$
declare v_row public.topup_requests;
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;
  if exists (select 1 from public.profiles where id = auth.uid() and is_banned) then
    raise exception 'account_banned';
  end if;
  if p_method not in ('bank','momo','card') then raise exception 'invalid_method'; end if;
  if p_amount <= 0 or p_amount > 100000000 then raise exception 'invalid_amount'; end if;
  if coalesce(trim(p_idempotency_key),'') = '' then raise exception 'missing_idempotency_key'; end if;
  -- Chong spam: toi da 10 yeu cau pending / nguoi
  if (select count(*) from public.topup_requests
      where user_id = auth.uid() and status = 'pending') >= 10 then
    raise exception 'too_many_pending_topups';
  end if;

  insert into public.topup_requests(user_id, method, amount, transfer_code,
      card_carrier, card_last4, card_payload_encrypted, idempotency_key)
  values (auth.uid(), p_method, p_amount, p_transfer_code,
      p_card_carrier, p_card_last4, p_card_payload_encrypted, p_idempotency_key)
  on conflict (user_id, idempotency_key) do nothing
  returning * into v_row;

  if v_row.id is null then
    select * into v_row from public.topup_requests
    where user_id = auth.uid() and idempotency_key = p_idempotency_key;
  end if;
  return v_row;
end $$;

-- ============================================================
-- RPC: admin duyet/tu choi nap (nguyen tu, duyet 1 lan duy nhat)
-- p_credited_amount: so tien cong thuc te (the cao tru chiet khau thi ghi so sau tru)
-- ============================================================
create or replace function public.admin_review_topup(
  p_topup_id bigint, p_approve boolean,
  p_credited_amount bigint default null, p_note text default null
) returns public.topup_requests
language plpgsql security definer set search_path = public as $$
declare v_top public.topup_requests; v_credit bigint; v_balance bigint;
begin
  if not public.is_admin() then raise exception 'admin_only'; end if;

  select * into v_top from public.topup_requests
  where id = p_topup_id for update;
  if not found then raise exception 'topup_not_found'; end if;
  if v_top.status <> 'pending' then
    raise exception 'topup_already_reviewed:%', v_top.status;
  end if;

  if not p_approve then
    update public.topup_requests
    set status = 'rejected', reviewed_by = auth.uid(),
        reviewed_at = now(), review_note = p_note
    where id = p_topup_id returning * into v_top;
    insert into public.admin_logs(admin_id, action, target_type, target_id, detail)
    values (auth.uid(), 'topup_reject', 'topup_request', p_topup_id::text,
            jsonb_build_object('user_id', v_top.user_id, 'amount', v_top.amount));
    return v_top;
  end if;

  v_credit := coalesce(p_credited_amount, v_top.amount);
  if v_credit <= 0 then raise exception 'invalid_credited_amount'; end if;

  insert into public.wallets(user_id) values (v_top.user_id)
  on conflict (user_id) do nothing;

  update public.wallets
  set balance = balance + v_credit,
      total_topup = total_topup + v_credit,
      version = version + 1, updated_at = now()
  where user_id = v_top.user_id
  returning balance into v_balance;

  insert into public.wallet_ledger(user_id, delta, balance_after, kind,
      reference_type, reference_id, idempotency_key, note)
  values (v_top.user_id, v_credit, v_balance, 'topup',
      'topup_request', p_topup_id::text, 'topup-' || p_topup_id::text, p_note);

  update public.topup_requests
  set status = 'approved', credited_amount = v_credit,
      reviewed_by = auth.uid(), reviewed_at = now(), review_note = p_note
  where id = p_topup_id returning * into v_top;

  insert into public.admin_logs(admin_id, action, target_type, target_id, detail)
  values (auth.uid(), 'topup_approve', 'topup_request', p_topup_id::text,
          jsonb_build_object('user_id', v_top.user_id, 'credited', v_credit));
  return v_top;
end $$;

-- ============================================================
-- RPC: mua acc (nguyen tu: khoa vi + chot kho + tru tien + giao acc)
-- Gui lai cung idempotency_key -> tra don cu, khong tru/giao trung.
-- ============================================================
create or replace function public.purchase_product(
  p_product_id bigint, p_quantity int, p_idempotency_key text
) returns public.orders
language plpgsql security definer set search_path = public as $$
declare
  v_order public.orders; v_product public.products;
  v_balance bigint; v_total bigint; v_inv record; v_count int := 0;
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;
  if exists (select 1 from public.profiles where id = auth.uid() and is_banned) then
    raise exception 'account_banned';
  end if;
  if p_quantity <= 0 or p_quantity > 100 then raise exception 'invalid_quantity'; end if;
  if coalesce(trim(p_idempotency_key),'') = '' then raise exception 'missing_idempotency_key'; end if;

  -- Don cu cung khoa -> tra luon
  select * into v_order from public.orders
  where user_id = auth.uid() and idempotency_key = p_idempotency_key;
  if found then return v_order; end if;

  select * into v_product from public.products
  where id = p_product_id and is_active for share;
  if not found then raise exception 'product_not_found_or_inactive'; end if;

  v_total := v_product.price * p_quantity;

  insert into public.wallets(user_id) values (auth.uid())
  on conflict (user_id) do nothing;

  select balance into v_balance from public.wallets
  where user_id = auth.uid() for update;
  if v_balance < v_total then raise exception 'insufficient_balance'; end if;

  -- Chot kho truoc khi tru tien: thieu hang thi huy toan bo giao dich
  create temporary table if not exists _picked_inv(id bigint) on commit drop;
  delete from _picked_inv;
  insert into _picked_inv
  select id from public.inventory_accounts
  where product_id = p_product_id and status = 'available'
  order by id
  limit p_quantity
  for update skip locked;
  select count(*) into v_count from _picked_inv;
  if v_count < p_quantity then raise exception 'out_of_stock'; end if;

  insert into public.orders(user_id, product_id, quantity, unit_price, total_price, idempotency_key)
  values (auth.uid(), p_product_id, p_quantity, v_product.price, v_total, p_idempotency_key)
  returning * into v_order;

  update public.wallets
  set balance = balance - v_total,
      total_spent = total_spent + v_total,
      version = version + 1, updated_at = now()
  where user_id = auth.uid()
  returning balance into v_balance;

  if v_total > 0 then
    insert into public.wallet_ledger(user_id, delta, balance_after, kind,
        reference_type, reference_id, idempotency_key)
    values (auth.uid(), -v_total, v_balance, 'purchase',
        'order', v_order.id::text, 'order-' || v_order.id::text);
  end if;

  for v_inv in
    select i.id, i.payload_encrypted
    from public.inventory_accounts i join _picked_inv p on p.id = i.id
  loop
    update public.inventory_accounts
    set status = 'sold', sold_order_id = v_order.id, sold_at = now()
    where id = v_inv.id;
    insert into public.order_items(order_id, inventory_account_id)
    values (v_order.id, v_inv.id);
    insert into public.delivered_accounts(order_id, user_id, inventory_account_id, payload_encrypted)
    values (v_order.id, auth.uid(), v_inv.id, v_inv.payload_encrypted);
  end loop;

  return v_order;
end $$;

-- ============================================================
-- RPC admin: san pham / kho / cong tru so du
-- ============================================================
create or replace function public.admin_upsert_product(
  p_slug text, p_name text, p_price bigint,
  p_description text default null, p_image_url text default null,
  p_is_active boolean default true
) returns public.products
language plpgsql security definer set search_path = public as $$
declare v_row public.products;
begin
  if not public.is_admin() then raise exception 'admin_only'; end if;
  insert into public.products(slug, name, price, description, image_url, is_active)
  values (p_slug, p_name, p_price, p_description, p_image_url, p_is_active)
  on conflict (slug) do update
    set name = excluded.name, price = excluded.price,
        description = excluded.description, image_url = excluded.image_url,
        is_active = excluded.is_active, updated_at = now()
  returning * into v_row;
  insert into public.admin_logs(admin_id, action, target_type, target_id, detail)
  values (auth.uid(), 'product_upsert', 'product', v_row.id::text,
          jsonb_build_object('slug', p_slug, 'price', p_price));
  return v_row;
end $$;

-- p_payload_encrypted phai la ban DA MA HOA (khong gui mat khau acc dang ro).
create or replace function public.admin_add_inventory(
  p_product_id bigint, p_payload_encrypted text, p_public_note text default null
) returns bigint
language plpgsql security definer set search_path = public as $$
declare v_id bigint;
begin
  if not public.is_admin() then raise exception 'admin_only'; end if;
  if coalesce(trim(p_payload_encrypted),'') = '' then raise exception 'empty_payload'; end if;
  insert into public.inventory_accounts(product_id, payload_encrypted, public_note)
  values (p_product_id, p_payload_encrypted, p_public_note)
  returning id into v_id;
  insert into public.admin_logs(admin_id, action, target_type, target_id, detail)
  values (auth.uid(), 'inventory_add', 'inventory_account', v_id::text,
          jsonb_build_object('product_id', p_product_id));
  return v_id;
end $$;

create or replace function public.admin_adjust_balance(
  p_user_id uuid, p_delta bigint, p_idempotency_key text, p_note text default null
) returns bigint
language plpgsql security definer set search_path = public as $$
declare v_balance bigint;
begin
  if not public.is_admin() then raise exception 'admin_only'; end if;
  if p_delta = 0 then raise exception 'invalid_delta'; end if;
  if exists (select 1 from public.wallet_ledger
             where user_id = p_user_id and idempotency_key = p_idempotency_key) then
    select balance into v_balance from public.wallets where user_id = p_user_id;
    return v_balance;
  end if;
  insert into public.wallets(user_id) values (p_user_id)
  on conflict (user_id) do nothing;
  update public.wallets
  set balance = balance + p_delta, version = version + 1, updated_at = now()
  where user_id = p_user_id and balance + p_delta >= 0
  returning balance into v_balance;
  if v_balance is null then raise exception 'insufficient_balance'; end if;
  insert into public.wallet_ledger(user_id, delta, balance_after, kind,
      reference_type, idempotency_key, note)
  values (p_user_id, p_delta, v_balance, 'admin_adjust', 'admin', p_idempotency_key, p_note);
  insert into public.admin_logs(admin_id, action, target_type, target_id, detail)
  values (auth.uid(), 'balance_adjust', 'profile', p_user_id::text,
          jsonb_build_object('delta', p_delta, 'note', p_note));
  return v_balance;
end $$;

-- ============================================================
-- RLS
-- ============================================================
alter table public.profiles enable row level security;
alter table public.wallets enable row level security;
alter table public.wallet_ledger enable row level security;
alter table public.topup_requests enable row level security;
alter table public.products enable row level security;
alter table public.inventory_accounts enable row level security;
alter table public.orders enable row level security;
alter table public.order_items enable row level security;
alter table public.delivered_accounts enable row level security;
alter table public.admin_logs enable row level security;

-- profiles: xem/sua cua minh (khong sua duoc is_admin/is_banned qua policy nay
-- vi update chi cho phep cot display_name/username bang grant cot ben duoi)
drop policy if exists "profile read own or admin" on public.profiles;
create policy "profile read own or admin" on public.profiles
  for select using (auth.uid() = id or public.is_admin());
drop policy if exists "profile update own" on public.profiles;
create policy "profile update own" on public.profiles
  for update using (auth.uid() = id) with check (auth.uid() = id);

drop policy if exists "wallet read own or admin" on public.wallets;
create policy "wallet read own or admin" on public.wallets
  for select using (auth.uid() = user_id or public.is_admin());

drop policy if exists "ledger read own or admin" on public.wallet_ledger;
create policy "ledger read own or admin" on public.wallet_ledger
  for select using (auth.uid() = user_id or public.is_admin());

drop policy if exists "topup read own or admin" on public.topup_requests;
create policy "topup read own or admin" on public.topup_requests
  for select using (auth.uid() = user_id or public.is_admin());
-- Tao nap chi qua RPC create_topup_request (khong insert truc tiep)

drop policy if exists "products read active or admin" on public.products;
create policy "products read active or admin" on public.products
  for select using (is_active or public.is_admin());

-- Kho acc: chi admin doc truc tiep; khach khong co policy nao
drop policy if exists "inventory admin only" on public.inventory_accounts;
create policy "inventory admin only" on public.inventory_accounts
  for select using (public.is_admin());

drop policy if exists "orders read own or admin" on public.orders;
create policy "orders read own or admin" on public.orders
  for select using (auth.uid() = user_id or public.is_admin());

drop policy if exists "order items read own or admin" on public.order_items;
create policy "order items read own or admin" on public.order_items
  for select using (
    public.is_admin() or exists (
      select 1 from public.orders o
      where o.id = order_id and o.user_id = auth.uid()));

drop policy if exists "delivered read own or admin" on public.delivered_accounts;
create policy "delivered read own or admin" on public.delivered_accounts
  for select using (auth.uid() = user_id or public.is_admin());

drop policy if exists "admin logs admin only" on public.admin_logs;
create policy "admin logs admin only" on public.admin_logs
  for select using (public.is_admin());

-- ============================================================
-- Grants (mac dinh Supabase cap rong, thu hep lai)
-- ============================================================
revoke all on public.profiles, public.wallets, public.wallet_ledger,
  public.topup_requests, public.products, public.inventory_accounts,
  public.orders, public.order_items, public.delivered_accounts,
  public.admin_logs from anon, authenticated;

grant select on public.profiles, public.wallets, public.wallet_ledger,
  public.topup_requests, public.orders, public.order_items,
  public.delivered_accounts, public.admin_logs to authenticated;
grant update (display_name, username) on public.profiles to authenticated;
grant select on public.products to anon, authenticated;
grant select on public.product_stock to anon, authenticated;
-- inventory_accounts: khong grant cho authenticated/anon (admin doc qua
-- service role / Edge Function; RPC security definer van ghi duoc)

revoke all on function public.create_topup_request(text,bigint,text,text,text,text,text) from public, anon;
revoke all on function public.admin_review_topup(bigint,boolean,bigint,text) from public, anon;
revoke all on function public.purchase_product(bigint,int,text) from public, anon;
revoke all on function public.admin_upsert_product(text,text,bigint,text,text,boolean) from public, anon;
revoke all on function public.admin_add_inventory(bigint,text,text) from public, anon;
revoke all on function public.admin_adjust_balance(uuid,bigint,text,text) from public, anon;
grant execute on function public.create_topup_request(text,bigint,text,text,text,text,text) to authenticated;
grant execute on function public.admin_review_topup(bigint,boolean,bigint,text) to authenticated;
grant execute on function public.purchase_product(bigint,int,text) to authenticated;
grant execute on function public.admin_upsert_product(text,text,bigint,text,text,boolean) to authenticated;
grant execute on function public.admin_add_inventory(bigint,text,text) to authenticated;
grant execute on function public.admin_adjust_balance(uuid,bigint,text,text) to authenticated;

-- ============================================================
-- Kiem chung sau khi chay
-- ============================================================
select
  (select count(*) from pg_tables where schemaname = 'public'
     and tablename in ('profiles','wallets','wallet_ledger','topup_requests',
       'products','inventory_accounts','orders','order_items',
       'delivered_accounts','admin_logs')) as bang_10,
  (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and p.proname in
       ('create_topup_request','admin_review_topup','purchase_product',
        'admin_upsert_product','admin_add_inventory','admin_adjust_balance')) as rpc_6;
