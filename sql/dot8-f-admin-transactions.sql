-- SQL F — BẢNG GIAO DỊCH TOÀN SERVER CHO ADMIN (idempotent)
-- Admin xem lịch sử giao dịch mọi acc: transaction_history + mailbox (gift/
-- gamepass) + market_listings (chợ) + game_code_redemptions (nhập code).
-- Chỉ admin (public.is_admin()) gọi được RPC; người chơi thường không xem
-- giao dịch của người khác. Không xóa dữ liệu, chạy lại không lỗi.

create or replace function public.admin_list_transactions(
  p_search text default null,
  p_kind text default null,
  p_from timestamptz default null,
  p_to timestamptz default null,
  p_limit integer default 50,
  p_offset integer default 0)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_limit integer := least(greatest(coalesce(p_limit, 50), 1), 200);
  v_offset integer := greatest(coalesce(p_offset, 0), 0);
  v_search text := nullif(btrim(coalesce(p_search, '')), '');
  v_kind text := nullif(btrim(coalesce(p_kind, '')), '');
  v_total bigint;
  v_rows jsonb;
begin
  if not public.is_admin() then
    raise exception 'Chỉ acc admin mới xem bảng giao dịch toàn server được.';
  end if;

  with all_tx as (
    select 'tx-' || t.id::text as id, t.user_id,
      coalesce(p.username, '') as username,
      coalesce(p.display_name, p.username, '') as display_name,
      t.kind, t.amount, 'completed'::text as status,
      t.idempotency_key, t.detail, t.created_at
    from public.transaction_history t
    left join public.profiles p on p.id = t.user_id
    union all
    select 'mail-' || m.id::text, m.recipient_id,
      coalesce(m.recipient_name, p.username, ''),
      coalesce(p.display_name, m.recipient_name, ''),
      'mailbox_gift',
      coalesce((m.gift->>'amount')::bigint, 0),
      case when m.claimed then 'claimed' else 'pending' end,
      'mail-' || m.id::text,
      jsonb_build_object('title', m.title, 'sender', m.sender_name, 'gift', m.gift),
      m.created_at
    from public.mailbox m
    left join public.profiles p on p.id = m.recipient_id
    union all
    select 'market-' || l.id::text, l.seller_id,
      coalesce(p.username, ''),
      coalesce(p.display_name, p.username, ''),
      'market_listing',
      coalesce(l.price, 0),
      coalesce(l.status, 'active'),
      'market-' || l.id::text,
      jsonb_build_object('item', l.item),
      l.created_at
    from public.market_listings l
    left join public.profiles p on p.id = l.seller_id
    union all
    select 'code-' || r.id::text, r.user_id,
      coalesce(p.username, ''), coalesce(p.display_name, p.username, ''),
      'redeem_code', coalesce(g.vp_stones, 0), 'completed',
      'code-redeem-' || r.code_id::text || '-' || r.user_id::text,
      jsonb_build_object('code', g.code, 'stones', g.stones, 'vpStones', g.vp_stones),
      r.redeemed_at
    from public.game_code_redemptions r
    left join public.game_codes g on g.id = r.code_id
    left join public.profiles p on p.id = r.user_id
  ), filtered as (
    select * from all_tx a
    where (v_kind is null or a.kind = v_kind)
      and (p_from is null or a.created_at >= p_from)
      and (p_to is null or a.created_at <= p_to)
      and (v_search is null
        or a.username ilike '%' || v_search || '%'
        or a.display_name ilike '%' || v_search || '%'
        or a.kind ilike '%' || v_search || '%'
        or a.idempotency_key ilike '%' || v_search || '%'
        or coalesce(a.detail::text, '') ilike '%' || v_search || '%')
  )
  select (select count(*) from filtered),
    coalesce((select jsonb_agg(row_to_json(x)::jsonb order by x.created_at desc)
      from (select * from filtered order by created_at desc
            limit v_limit offset v_offset) x), '[]'::jsonb)
  into v_total, v_rows;

  return jsonb_build_object('total', v_total, 'rows', v_rows,
    'limit', v_limit, 'offset', v_offset);
end;
$$;
revoke all on function public.admin_list_transactions(text, text, timestamptz, timestamptz, integer, integer) from public;
grant execute on function public.admin_list_transactions(text, text, timestamptz, timestamptz, integer, integer) to authenticated;

-- Kiểm chứng: phải thấy 1 RPC admin_list_transactions
select proname from pg_proc
where pronamespace = 'public'::regnamespace
  and proname = 'admin_list_transactions';
