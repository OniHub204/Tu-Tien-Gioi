-- TECHSTORE 008 part 6/6 lines 1251-1351. Run sequentially after part 5. Do not edit manually.
begin;
-- ---------- RLS/grants audit cuoi: thu hep lai toan bo ----------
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
alter table public.shop_orders enable row level security;
alter table public.shop_order_items enable row level security;
alter table public.withdrawals enable row level security;
alter table public.seller_escrow_holds enable row level security;
alter table public.seller_refund_debts enable row level security;
alter table public.escrow_ledger enable row level security;

revoke all on public.profiles, public.wallets, public.wallet_ledger,
  public.topup_requests, public.products, public.inventory_accounts,
  public.orders, public.order_items, public.delivered_accounts,
  public.admin_logs, public.shop_orders, public.shop_order_items,
  public.withdrawals, public.seller_escrow_holds,
  public.seller_refund_debts, public.escrow_ledger
  from anon, authenticated;
grant select on public.profiles, public.wallets, public.wallet_ledger,
  public.orders, public.order_items,
  public.admin_logs, public.shop_orders,
  public.shop_order_items, public.withdrawals, public.seller_escrow_holds,
  public.seller_refund_debts, public.escrow_ledger to authenticated;
grant update (display_name, username, phone, address)
  on public.profiles to authenticated;
grant select on public.products to anon, authenticated;
revoke all on public.product_stock from anon, authenticated;
grant select on public.product_stock to anon, authenticated;

-- Moi ham public: bo EXECUTE mac dinh cua PUBLIC/anon, cap lai dung danh sach.
do $$
declare f record;
begin
  for f in
    select p.oid::regprocedure as sig
    from pg_proc p join pg_namespace n on n.oid=p.pronamespace
    where n.nspname='public'
  loop
    execute format('revoke all on function %s from public, anon', f.sig);
  end loop;
end $$;
grant execute on function public.is_admin() to anon, authenticated;
grant execute on function public.is_shop_order_seller(bigint),
  public.is_shop_order_buyer(bigint) to authenticated;
grant execute on function
  public.set_account_type(text),
  public.seller_create_product(text,bigint,int,text,text,text,text),
  public.seller_update_product(bigint,text,bigint,int,text,text,text),
  public.admin_review_product(bigint,boolean,bigint),
  public.checkout_cart(jsonb,text,text,text,text,text,text),
  public.admin_review_shop_order(bigint,text),
  public.buyer_request_cancel(bigint),
  public.request_withdrawal(bigint,text,text),
  public.admin_review_withdrawal(bigint,boolean,text),
  public.create_topup_request(text,bigint,text,text,text,text,text),
  public.admin_review_topup(bigint,boolean,bigint,text),
  public.purchase_product(bigint,int,text),
  public.admin_upsert_product(text,text,bigint,text,text,boolean),
  public.admin_add_inventory(bigint,text,text),
  public.admin_adjust_balance(uuid,bigint,text,text),
  public.admin_release_escrow(bigint),
  public.release_due_escrows(),
  public.seller_orders()
  to authenticated;
revoke all on function
  public.handle_new_user(),
  public.guard_shop_order_transition(),
  public.hold_shop_sellers(bigint),
  public.credit_shop_sellers(bigint),
  public.release_shop_escrow(bigint,boolean)
  from public, anon, authenticated;

insert into public.techstore_schema_migrations(version,name,note)
values(8,'008_idempotency_storage_null_overflow_audit',
       'frontend storage split + SQL NULL/JSON/overflow + final audit')
on conflict(version) do update set name=excluded.name, note=excluded.note;

commit;

-- Kiem chung theo DINH NGHIA ham (khong chi dem ten):
select 'fix_008_ok' as ket_qua,
  (select max(version) from public.techstore_schema_migrations) as migration_version,
  (select count(*) from pg_proc p join pg_namespace n on n.oid=p.pronamespace
    where n.nspname='public' and p.proname='checkout_cart'
      and pg_get_functiondef(p.oid) like '%9223372036854775807%'
      and pg_get_functiondef(p.oid) like '%invalid_quantity%') as checkout_008,
  (select count(*) from pg_proc p join pg_namespace n on n.oid=p.pronamespace
    where n.nspname='public'
      and p.proname in ('admin_review_topup','admin_review_withdrawal','admin_review_product')
      and pg_get_functiondef(p.oid) like '%invalid_review%') as admin_null_guard_3,
  (select count(*) from pg_proc p join pg_namespace n on n.oid=p.pronamespace
    where n.nspname='public' and p.proname='request_withdrawal'
      and pg_get_functiondef(p.oid) like '%idempotency_key_reused_with_different_payload%') as withdrawal_idempotency;

