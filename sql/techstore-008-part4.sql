-- TECHSTORE 008 part 4/6 lines 650-999. Run sequentially after part 3. Do not edit manually.
begin;
-- ---------- seller_create_product: NULL/gioi han/https/chong vuot pending ----------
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
    raise exception 'seller_only'; end if;
  if p_name is null or coalesce(trim(p_name),'') = '' or length(p_name) > 200 then
    raise exception 'missing_name'; end if;
  if p_price is null or p_price <= 0 or p_price > 1000000000 then
    raise exception 'invalid_price'; end if;
  if p_stock_qty is null or p_stock_qty < 0 or p_stock_qty > 100000 then
    raise exception 'invalid_stock'; end if;
  if length(coalesce(p_category,'')) > 100 or length(coalesce(p_description,'')) > 2000
     or length(coalesce(p_image_url,'')) > 2000 then
    raise exception 'invalid_product_info'; end if;
  if p_image_url is not null and p_image_url <> '' and p_image_url !~ '^https://' then
    raise exception 'image_url_must_be_https'; end if;
  perform pg_advisory_xact_lock(hashtextextended(auth.uid()::text||':seller-products',0));
  if (select count(*) from public.products
       where seller_id = auth.uid() and status = 'pending') >= 50 then
    raise exception 'too_many_pending_products'; end if;
  v_slug := 'sp-' || substr(md5(auth.uid()::text || gen_random_uuid()::text), 1, 20);
  insert into public.products(slug, name, description, price, image_url,
      is_active, seller_id, category, stock_qty, status)
  values (v_slug, trim(p_name), p_description, p_price, nullif(p_image_url,''),
      false, auth.uid(), coalesce(nullif(trim(p_category),''),'Khac'),
      p_stock_qty, 'pending')
  returning * into v_row;
  return v_row;
end $$;


-- seller_update_product: NULL price/stock/name khong lot qua so sanh
create or replace function public.seller_update_product(
  p_product_id bigint,p_name text,p_price bigint,p_stock_qty int,
  p_category text default 'Khac',p_description text default null,p_image_url text default null
) returns public.products language plpgsql security definer set search_path=public as $$
declare v_row public.products; v_old public.products;
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;
  select * into v_old from public.products where id=p_product_id and seller_id=auth.uid() for update;
  if not found then raise exception 'product_not_found_or_not_owned'; end if;
  if p_name is null or coalesce(trim(p_name),'')='' or length(p_name)>200 then raise exception 'missing_name'; end if;
  if p_price is null or p_price<=0 or p_price>1000000000 then raise exception 'invalid_price'; end if;
  if p_stock_qty is null or p_stock_qty<0 or p_stock_qty>100000 then raise exception 'invalid_stock'; end if;
  if length(coalesce(p_category,''))>100 or length(coalesce(p_description,''))>2000 or length(coalesce(p_image_url,''))>2000 then raise exception 'invalid_product_info'; end if;
  if p_image_url is not null and p_image_url<>'' and p_image_url !~ '^https://' then raise exception 'image_url_must_be_https'; end if;
  update public.products set name=trim(p_name),price=p_price,stock_qty=p_stock_qty,
    category=coalesce(nullif(trim(p_category),''),'Khac'),description=left(p_description,2000),
    image_url=nullif(p_image_url,''),
    status=case when status='approved' and (name<>trim(p_name) or price<>p_price or coalesce(image_url,'')<>coalesce(nullif(p_image_url,''),'')) then 'pending' else status end,
    is_active=case when status='approved' and (name<>trim(p_name) or price<>p_price or coalesce(image_url,'')<>coalesce(nullif(p_image_url,''),'')) then false else is_active end,
    updated_at=now() where id=p_product_id returning * into v_row;
  return v_row;
end $$;


-- ---------- Admin review: p_approve NULL khong duoc thanh tu choi/hoan tien ----------
create or replace function public.admin_review_product(p_product_id bigint,p_approve boolean)
returns public.products language plpgsql security definer set search_path=public as $$
declare v_row public.products;
begin
  if not public.is_admin() then raise exception 'admin_only'; end if;
  if p_product_id is null or p_approve is null then raise exception 'invalid_review'; end if;
  update public.products set status=case when p_approve then 'approved' else 'rejected' end,
    is_active=p_approve,updated_at=now()
   where id=p_product_id and status='pending' returning * into v_row;
  if not found then raise exception 'product_not_pending_or_not_found'; end if;
  insert into public.admin_logs(admin_id,action,target_type,target_id,detail)
  values(auth.uid(),case when p_approve then 'product_approve' else 'product_reject' end,
         'product',p_product_id::text,jsonb_build_object('seller_id',v_row.seller_id));
  return v_row;
end $$;

create or replace function public.admin_review_topup(
  p_topup_id bigint, p_approve boolean,
  p_credited_amount bigint default null, p_note text default null
) returns public.topup_requests
language plpgsql security definer set search_path = public as $$
declare v_top public.topup_requests; v_credit bigint; v_balance bigint;
begin
  if not public.is_admin() then raise exception 'admin_only'; end if;
  if p_topup_id is null or p_approve is null then raise exception 'invalid_review'; end if;
  if length(coalesce(p_note,'')) > 1000 then raise exception 'invalid_note'; end if;
  select * into v_top from public.topup_requests where id = p_topup_id for update;
  if not found then raise exception 'topup_not_found'; end if;
  if v_top.status <> 'pending' then
    if (v_top.status='approved' and p_approve) or (v_top.status='rejected' and not p_approve) then
      return v_top; end if;
    raise exception 'topup_already_reviewed:%', v_top.status; end if;
  if not p_approve then
    update public.topup_requests set status='rejected',reviewed_by=auth.uid(),
      reviewed_at=now(),review_note=p_note where id=p_topup_id returning * into v_top;
    insert into public.admin_logs(admin_id,action,target_type,target_id,detail)
    values(auth.uid(),'topup_reject','topup_request',p_topup_id::text,
           jsonb_build_object('user_id',v_top.user_id,'amount',v_top.amount));
    return v_top;
  end if;
  v_credit := coalesce(p_credited_amount, v_top.amount);
  if v_credit <= 0 or v_credit > v_top.amount then
    raise exception 'invalid_credited_amount'; end if;
  insert into public.wallets(user_id) values (v_top.user_id) on conflict (user_id) do nothing;
  update public.wallets set balance=balance+v_credit,total_topup=total_topup+v_credit,
    version=version+1,updated_at=now() where user_id=v_top.user_id returning balance into v_balance;
  insert into public.wallet_ledger(user_id,delta,balance_after,kind,reference_type,reference_id,idempotency_key,note)
  values(v_top.user_id,v_credit,v_balance,'topup','topup_request',p_topup_id::text,'topup-'||p_topup_id::text,p_note);
  update public.topup_requests set status='approved',credited_amount=v_credit,
    reviewed_by=auth.uid(),reviewed_at=now(),review_note=p_note
   where id=p_topup_id returning * into v_top;
  insert into public.admin_logs(admin_id,action,target_type,target_id,detail)
  values(auth.uid(),'topup_approve','topup_request',p_topup_id::text,
         jsonb_build_object('user_id',v_top.user_id,'credited',v_credit));
  return v_top;
end $$;

create or replace function public.admin_review_withdrawal(
  p_withdrawal_id bigint, p_approve boolean, p_note text default null
) returns public.withdrawals
language plpgsql security definer set search_path = public as $$
declare v_row public.withdrawals; v_balance bigint;
begin
  if not public.is_admin() then raise exception 'admin_only'; end if;
  if p_withdrawal_id is null or p_approve is null then raise exception 'invalid_review'; end if;
  if length(coalesce(p_note,'')) > 1000 then raise exception 'invalid_note'; end if;
  select * into v_row from public.withdrawals where id=p_withdrawal_id for update;
  if not found then raise exception 'withdrawal_not_found'; end if;
  if v_row.status <> 'pending' then
    -- Retry dung ket qua da ap dung thi tra trang thai hien tai.
    if (v_row.status='approved' and p_approve) or (v_row.status='rejected' and not p_approve) then
      return v_row; end if;
    raise exception 'withdrawal_already_reviewed:%', v_row.status; end if;
  if p_approve and exists(select 1 from public.wallets
                           where user_id=v_row.user_id and refund_debt>0) then
    raise exception 'seller_refund_debt_open'; end if;
  if p_approve then
    update public.withdrawals set status='approved',reviewed_by=auth.uid(),
      reviewed_at=now(),review_note=p_note where id=p_withdrawal_id returning * into v_row;
  else
    insert into public.wallets(user_id) values(v_row.user_id) on conflict(user_id) do nothing;
    update public.wallets set balance=balance+v_row.amount,version=version+1,updated_at=now()
     where user_id=v_row.user_id returning balance into v_balance;
    insert into public.wallet_ledger(user_id,delta,balance_after,kind,reference_type,reference_id,idempotency_key,note)
    values(v_row.user_id,v_row.amount,v_balance,'withdrawal_refund','withdrawal',
           v_row.id::text,'withdrawal-refund-'||v_row.id::text,p_note);
    update public.withdrawals set status='rejected',reviewed_by=auth.uid(),
      reviewed_at=now(),review_note=p_note where id=p_withdrawal_id returning * into v_row;
  end if;
  insert into public.admin_logs(admin_id,action,target_type,target_id,detail)
  values(auth.uid(),case when p_approve then 'withdrawal_approve' else 'withdrawal_reject' end,
         'withdrawal',p_withdrawal_id::text,
         jsonb_build_object('user_id',v_row.user_id,'amount',v_row.amount));
  return v_row;
end $$;

-- ---------- purchase_product (kho acc so): approved + payload + khoa song song ----------
create or replace function public.purchase_product(
  p_product_id bigint, p_quantity int, p_idempotency_key text
) returns public.orders
language plpgsql security definer set search_path = public as $$
declare v_order public.orders; v_product public.products;
  v_balance bigint; v_total numeric; v_inv record; v_count int := 0;
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;
  if exists (select 1 from public.profiles where id=auth.uid() and is_banned) then
    raise exception 'account_banned'; end if;
  if p_product_id is null or p_product_id <= 0 then raise exception 'invalid_product'; end if;
  if p_quantity is null or p_quantity <= 0 or p_quantity > 100 then
    raise exception 'invalid_quantity'; end if;
  if p_idempotency_key is null or coalesce(trim(p_idempotency_key),'')=''
     or length(p_idempotency_key)>200 then raise exception 'missing_idempotency_key'; end if;
  perform pg_advisory_xact_lock(hashtextextended(auth.uid()::text||':purchase:'||p_idempotency_key,0));
  select * into v_order from public.orders
   where user_id=auth.uid() and idempotency_key=p_idempotency_key;
  if found then
    if v_order.product_id is distinct from p_product_id
       or v_order.quantity is distinct from p_quantity then
      raise exception 'idempotency_key_reused_with_different_payload'; end if;
    return v_order;
  end if;
  select * into v_product from public.products
   where id=p_product_id and is_active and status='approved'
     and price>=0 and price<=1000000000 for share;
  if not found then raise exception 'product_not_found_or_inactive'; end if;
  v_total := v_product.price::numeric * p_quantity;
  if v_total > 1000000000000 then raise exception 'invalid_total'; end if;
  insert into public.wallets(user_id) values(auth.uid()) on conflict(user_id) do nothing;
  select balance into v_balance from public.wallets where user_id=auth.uid() for update;
  if exists(select 1 from public.wallets where user_id=auth.uid() and refund_debt>0) then
    raise exception 'seller_refund_debt_open'; end if;
  if coalesce(v_balance,0) < v_total then raise exception 'insufficient_balance'; end if;
  create temporary table if not exists _picked_inv(id bigint) on commit drop;
  delete from _picked_inv;
  insert into _picked_inv
  select id from public.inventory_accounts
   where product_id=p_product_id and status='available'
   order by id limit p_quantity for update skip locked;
  select count(*) into v_count from _picked_inv;
  if v_count < p_quantity then raise exception 'out_of_stock'; end if;
  insert into public.orders(user_id,product_id,quantity,unit_price,total_price,idempotency_key)
  values(auth.uid(),p_product_id,p_quantity,v_product.price,v_total::bigint,p_idempotency_key)
  returning * into v_order;
  update public.wallets set balance=balance-v_total::bigint,
    total_spent=total_spent+v_total::bigint,version=version+1,updated_at=now()
   where user_id=auth.uid() and balance>=v_total::bigint returning balance into v_balance;
  if v_balance is null then raise exception 'insufficient_balance'; end if;
  if v_total > 0 then
    insert into public.wallet_ledger(user_id,delta,balance_after,kind,reference_type,reference_id,idempotency_key)
    values(auth.uid(),-v_total::bigint,v_balance,'purchase','order',v_order.id::text,'order-'||v_order.id::text);
  end if;
  for v_inv in select i.id,i.payload_encrypted from public.inventory_accounts i
               join _picked_inv p on p.id=i.id loop
    update public.inventory_accounts set status='sold',sold_order_id=v_order.id,sold_at=now()
     where id=v_inv.id and status='available';
    if not found then raise exception 'out_of_stock'; end if;
    insert into public.order_items(order_id,inventory_account_id) values(v_order.id,v_inv.id);
    insert into public.delivered_accounts(order_id,user_id,inventory_account_id,payload_encrypted)
    values(v_order.id,auth.uid(),v_inv.id,v_inv.payload_encrypted);
  end loop;
  return v_order;
end $$;

-- ---------- Admin upsert/inventory/adjust: NULL + payload doi chieu ----------
create or replace function public.admin_upsert_product(
  p_slug text, p_name text, p_price bigint,
  p_description text default null, p_image_url text default null,
  p_is_active boolean default true
) returns public.products
language plpgsql security definer set search_path = public as $$
declare v_row public.products;
begin
  if not public.is_admin() then raise exception 'admin_only'; end if;
  if p_slug is null or coalesce(trim(p_slug),'')='' or length(p_slug)>200
     or p_name is null or coalesce(trim(p_name),'')='' or length(p_name)>200
     or p_price is null or p_price<0 or p_price>1000000000
     or p_is_active is null
     or length(coalesce(p_description,''))>2000
     or length(coalesce(p_image_url,''))>2000 then
    raise exception 'invalid_product_info'; end if;
  if p_image_url is not null and p_image_url<>'' and p_image_url !~ '^https://' then
    raise exception 'image_url_must_be_https'; end if;
  insert into public.products(slug,name,price,description,image_url,is_active,status)
  values(trim(p_slug),trim(p_name),p_price,p_description,nullif(p_image_url,''),p_is_active,'approved')
  on conflict(slug) do update set name=excluded.name,price=excluded.price,
    description=excluded.description,image_url=excluded.image_url,
    is_active=excluded.is_active,status='approved',updated_at=now()
  returning * into v_row;
  insert into public.admin_logs(admin_id,action,target_type,target_id,detail)
  values(auth.uid(),'product_upsert','product',v_row.id::text,
         jsonb_build_object('slug',p_slug,'price',p_price));
  return v_row;
end $$;

create or replace function public.admin_add_inventory(
  p_product_id bigint, p_payload_encrypted text, p_public_note text default null
) returns bigint language plpgsql security definer set search_path = public as $$
declare v_id bigint;
begin
  if not public.is_admin() then raise exception 'admin_only'; end if;
  if p_product_id is null or not exists(select 1 from public.products where id=p_product_id) then
    raise exception 'product_not_found'; end if;
  if p_payload_encrypted is null or coalesce(trim(p_payload_encrypted),'')=''
     or length(p_payload_encrypted)>10000 or length(coalesce(p_public_note,''))>1000 then
    raise exception 'empty_payload'; end if;
  insert into public.inventory_accounts(product_id,payload_encrypted,public_note)
  values(p_product_id,p_payload_encrypted,p_public_note) returning id into v_id;
  insert into public.admin_logs(admin_id,action,target_type,target_id,detail)
  values(auth.uid(),'inventory_add','inventory_account',v_id::text,
         jsonb_build_object('product_id',p_product_id));
  return v_id;
end $$;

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
   where user_id=p_user_id and idempotency_key=v_key;
  if found then
    if v_old.delta is distinct from p_delta or v_old.note is distinct from p_note then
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

create or replace function public.admin_release_escrow(p_order_id bigint)
returns int language plpgsql security definer set search_path = public as $$
declare v_count int;
begin
  if not public.is_admin() then raise exception 'admin_only'; end if;
  if p_order_id is null then raise exception 'order_not_found'; end if;
  v_count := public.release_shop_escrow(p_order_id, true);
  insert into public.admin_logs(admin_id,action,target_type,target_id,detail)
  values(auth.uid(),'escrow_release','shop_order',p_order_id::text,
         jsonb_build_object('released_holds',v_count));
  return v_count;
end $$;

create or replace function public.release_due_escrows()
returns int language plpgsql security definer set search_path = public as $$
declare v_order_id bigint; v_total int := 0;
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;
  for v_order_id in
    select distinct h.order_id from public.seller_escrow_holds h
    join public.shop_orders o on o.id=h.order_id
    where h.status='held' and o.fulfillment_status='delivered'
      and h.release_at is not null and h.release_at<=now()
      and (public.is_admin() or h.seller_id=auth.uid())
    order by h.order_id limit 100
  loop
    v_total := v_total + public.release_shop_escrow(v_order_id,false);
  end loop;
  return v_total;
end $$;
commit;
select 'fix_008_part4_ok' as ket_qua;
