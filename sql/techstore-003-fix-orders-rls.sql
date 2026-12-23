-- TECHSTORE 003: va loi infinite recursion policy shop_orders/shop_order_items
-- Hai policy cu tham chieu lan nhau. Dung helper security definer (bo qua RLS
-- ben trong) de cat vong lap. Idempotent, khong xoa du lieu.
create or replace function public.is_shop_order_seller(p_order_id bigint)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.shop_order_items i
                 where i.order_id = p_order_id and i.seller_id = auth.uid());
$$;
create or replace function public.is_shop_order_buyer(p_order_id bigint)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.shop_orders o
                 where o.id = p_order_id and o.buyer_id = auth.uid());
$$;
revoke all on function public.is_shop_order_seller(bigint),
  public.is_shop_order_buyer(bigint) from public, anon;
grant execute on function public.is_shop_order_seller(bigint),
  public.is_shop_order_buyer(bigint) to authenticated;

drop policy if exists "shop orders read own seller admin" on public.shop_orders;
create policy "shop orders read own seller admin" on public.shop_orders
  for select using (
    buyer_id = auth.uid() or public.is_admin()
    or public.is_shop_order_seller(id));

drop policy if exists "shop order items read own seller admin" on public.shop_order_items;
create policy "shop order items read own seller admin" on public.shop_order_items
  for select using (
    seller_id = auth.uid() or public.is_admin()
    or public.is_shop_order_buyer(order_id));

select 'fix_003_ok' as ket_qua,
  (select count(*) from pg_policies
   where schemaname='public' and tablename in ('shop_orders','shop_order_items')) as policy_don_hang;
