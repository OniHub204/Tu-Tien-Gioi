-- ============================================================================
-- SQL E — CODE GAME TRÊN SUPABASE SERVER (idempotent)
-- Lỗi thật: admin tạo CODETEST trên máy mình, acc test máy khác nhập báo
-- "Code không đúng hoặc đã bị tắt. (Bản online: code đang lưu local theo máy
-- tạo code.)" vì code cũ lưu localStorage theo máy tạo.
-- SQL này port code lên server:
--   * game_codes: admin tạo/tắt, giới hạn lượt, hạn dùng, thưởng
--   * game_code_redemptions: UNIQUE(code_id,user_id) chống nhận trùng
--   * RPC redeem_game_code nguyên tử: khóa code, kiểm lượt/hạn, ghi lượt dùng
--     + transaction_history idempotency, cộng thưởng thẳng vào game_saves
--   * người chơi thường KHÔNG đọc trực tiếp bảng code (không lộ danh sách code)
--   * seed CODETEST: 3.000.000 VP (đủ mua 3 gamepass x2), 1000 lượt, bật,
--     không hết hạn; chạy lại không reset used_count/lượt đã nhận
-- Không xóa dữ liệu. Chạy lại nhiều lần không lỗi.
-- ============================================================================

create table if not exists public.game_codes (
  id bigint generated always as identity primary key,
  code text not null unique,
  stones bigint not null default 0,
  vp_stones bigint not null default 0,
  hp_pills bigint not null default 0,
  xp_pills bigint not null default 0,
  break_pills bigint not null default 0,
  eggs bigint not null default 0,
  max_uses integer not null default 100,
  used_count integer not null default 0,
  active boolean not null default true,
  expires_at timestamptz,
  created_by uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint game_codes_code_format check (code ~ '^[A-Z0-9_-]{3,32}$'),
  constraint game_codes_rewards_nonneg check (
    stones >= 0 and vp_stones >= 0 and hp_pills >= 0 and xp_pills >= 0
    and break_pills >= 0 and eggs >= 0),
  constraint game_codes_uses_valid check (max_uses >= 1 and used_count >= 0)
);
create table if not exists public.game_code_redemptions (
  id bigint generated always as identity primary key,
  code_id bigint not null references public.game_codes(id) on delete cascade,
  user_id uuid not null,
  redeemed_at timestamptz not null default now(),
  unique (code_id, user_id)
);
create index if not exists game_code_redemptions_user_idx
  on public.game_code_redemptions (user_id, redeemed_at desc);
alter table public.game_saves add column if not exists version bigint not null default 1;
alter table public.game_saves add column if not exists updated_at timestamptz not null default now();
create table if not exists public.transaction_history (
  id bigint generated always as identity primary key,
  user_id uuid not null, kind text not null, amount bigint not null default 0,
  idempotency_key text not null, detail jsonb,
  created_at timestamptz not null default now(),
  unique (user_id, idempotency_key)
);

-- RLS: chỉ admin đọc/ghi trực tiếp; người chơi nhập code qua RPC.
alter table public.game_codes enable row level security;
alter table public.game_code_redemptions enable row level security;
do $$
declare r record;
begin
  for r in select policyname, tablename from pg_policies
    where schemaname = 'public' and tablename in ('game_codes', 'game_code_redemptions')
  loop
    execute format('drop policy if exists %I on public.%I', r.policyname, r.tablename);
  end loop;
end;
$$;
create policy "game codes admin all" on public.game_codes
  for all using (public.is_admin()) with check (public.is_admin());
create policy "game code redemptions admin read" on public.game_code_redemptions
  for select using (public.is_admin() or auth.uid() = user_id);
revoke all on public.game_codes from anon, authenticated;
revoke all on public.game_code_redemptions from anon, authenticated;
grant select, insert, update, delete on public.game_codes to authenticated;
grant select on public.game_code_redemptions to authenticated;
grant usage, select on all sequences in schema public to authenticated;

-- Seed CODETEST đủ mua 3 gamepass (3 x 1.000.000 VP). Chạy lại chỉ nâng
-- thưởng/lượt tối thiểu + bật lại, không reset used_count/redemptions.
insert into public.game_codes
  (code, stones, vp_stones, hp_pills, xp_pills, break_pills, eggs,
   max_uses, used_count, active, expires_at)
values ('CODETEST', 0, 3000000, 0, 0, 0, 0, 1000, 0, true, null)
on conflict (code) do update set
  vp_stones = greatest(public.game_codes.vp_stones, excluded.vp_stones),
  max_uses = greatest(public.game_codes.max_uses, excluded.max_uses),
  active = true,
  expires_at = null,
  updated_at = now();

-- RPC nhập code nguyên tử -----------------------------------------------------
-- Trả jsonb {ok,status,code,rewards,save_data,version}
-- status: redeemed | already_redeemed | not_found | inactive | expired | exhausted
create or replace function public.redeem_game_code(p_code text)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_uid uuid := auth.uid();
  v_code public.game_codes%rowtype;
  v_text text := upper(btrim(coalesce(p_code, '')));
  v_save jsonb;
  v_version bigint;
  v_tx_id bigint;
  v_redemption_id bigint;
begin
  if v_uid is null then raise exception 'Chưa đăng nhập.'; end if;
  if exists (select 1 from public.profiles p
             where p.id = v_uid and p.is_banned and not p.is_admin) then
    raise exception 'Tài khoản đã bị khóa.';
  end if;
  select * into v_code from public.game_codes g where g.code = v_text for update;
  if not found then
    return jsonb_build_object('ok', false, 'status', 'not_found', 'code', v_text);
  end if;
  if not v_code.active then
    return jsonb_build_object('ok', false, 'status', 'inactive', 'code', v_code.code);
  end if;
  if v_code.expires_at is not null and v_code.expires_at <= now() then
    return jsonb_build_object('ok', false, 'status', 'expired', 'code', v_code.code);
  end if;
  if exists (select 1 from public.game_code_redemptions r
             where r.code_id = v_code.id and r.user_id = v_uid) then
    return jsonb_build_object('ok', false, 'status', 'already_redeemed', 'code', v_code.code);
  end if;
  if v_code.used_count >= v_code.max_uses then
    return jsonb_build_object('ok', false, 'status', 'exhausted', 'code', v_code.code);
  end if;

  insert into public.game_code_redemptions (code_id, user_id)
  values (v_code.id, v_uid)
  on conflict (code_id, user_id) do nothing
  returning id into v_redemption_id;
  if v_redemption_id is null then
    return jsonb_build_object('ok', false, 'status', 'already_redeemed', 'code', v_code.code);
  end if;

  insert into public.transaction_history (user_id, kind, amount, idempotency_key, detail)
  values (v_uid, 'redeem_code', v_code.vp_stones,
          'code-redeem-' || v_code.id::text || '-' || v_uid::text,
          jsonb_build_object('code', v_code.code, 'code_id', v_code.id))
  on conflict (user_id, idempotency_key) do nothing
  returning id into v_tx_id;
  if v_tx_id is null then
    -- Khóa giao dịch đã có = thưởng đã áp trước đó; không áp lại.
    return jsonb_build_object('ok', false, 'status', 'already_redeemed', 'code', v_code.code);
  end if;

  update public.game_codes
     set used_count = used_count + 1, updated_at = now()
   where id = v_code.id;

  insert into public.game_saves (user_id, save_data, version, updated_at)
  values (v_uid, '{}'::jsonb, 1, now())
  on conflict (user_id) do nothing;
  select g.save_data::jsonb, g.version into v_save, v_version
    from public.game_saves g where g.user_id = v_uid for update;
  v_save := coalesce(v_save, '{}'::jsonb);
  v_save := jsonb_set(v_save, '{stones}',
    to_jsonb(least(coalesce((v_save->>'stones')::bigint, 0) + v_code.stones, 9000000000000000)), true);
  v_save := jsonb_set(v_save, '{vpStones}',
    to_jsonb(least(coalesce((v_save->>'vpStones')::bigint, 0) + v_code.vp_stones, 9000000000000000)), true);
  v_save := jsonb_set(v_save, '{hpPills}',
    to_jsonb(least(coalesce((v_save->>'hpPills')::bigint, 0) + v_code.hp_pills, 9000000000000000)), true);
  v_save := jsonb_set(v_save, '{xpPills}',
    to_jsonb(least(coalesce((v_save->>'xpPills')::bigint, 0) + v_code.xp_pills, 9000000000000000)), true);
  v_save := jsonb_set(v_save, '{breakPills}',
    to_jsonb(least(coalesce((v_save->>'breakPills')::bigint, 0) + v_code.break_pills, 9000000000000000)), true);
  v_save := jsonb_set(v_save, '{pet}',
    coalesce(v_save->'pet', '{}'::jsonb) || jsonb_build_object('eggs',
      least(coalesce((v_save->'pet'->>'eggs')::bigint, 0) + v_code.eggs, 9000000000000000)), true);
  update public.game_saves
     set save_data = v_save, version = coalesce(version, 1) + 1, updated_at = now()
   where user_id = v_uid
   returning version into v_version;

  return jsonb_build_object('ok', true, 'status', 'redeemed', 'code', v_code.code,
    'rewards', jsonb_build_object(
      'stones', v_code.stones, 'vpStones', v_code.vp_stones,
      'hpPills', v_code.hp_pills, 'xpPills', v_code.xp_pills,
      'breakPills', v_code.break_pills, 'eggs', v_code.eggs),
    'save_data', v_save, 'version', v_version);
end;
$$;
revoke all on function public.redeem_game_code(text) from public;
grant execute on function public.redeem_game_code(text) to authenticated;

-- RPC admin -------------------------------------------------------------------
create or replace function public.admin_list_game_codes()
returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'Chỉ acc admin mới quản lý code được.'; end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'id', g.id, 'code', g.code, 'stones', g.stones, 'vpStones', g.vp_stones,
      'hpPills', g.hp_pills, 'xpPills', g.xp_pills, 'breakPills', g.break_pills,
      'eggs', g.eggs, 'maxUses', g.max_uses, 'usedCount', g.used_count,
      'active', g.active, 'expiresAt', g.expires_at, 'createdAt', g.created_at)
      order by g.created_at desc)
    from public.game_codes g), '[]'::jsonb);
end;
$$;
revoke all on function public.admin_list_game_codes() from public;
grant execute on function public.admin_list_game_codes() to authenticated;

create or replace function public.admin_create_game_code(
  p_code text, p_stones bigint default 0, p_vp_stones bigint default 0,
  p_hp_pills bigint default 0, p_xp_pills bigint default 0,
  p_break_pills bigint default 0, p_eggs bigint default 0,
  p_max_uses integer default 100, p_expires_at timestamptz default null)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_text text := upper(btrim(coalesce(p_code, '')));
  v_row public.game_codes%rowtype;
begin
  if not public.is_admin() then raise exception 'Chỉ acc admin mới tạo code được.'; end if;
  if v_text !~ '^[A-Z0-9_-]{3,32}$' then
    raise exception 'Tên code chỉ gồm chữ không dấu, số, - _ (3-32 ký tự).';
  end if;
  insert into public.game_codes
    (code, stones, vp_stones, hp_pills, xp_pills, break_pills, eggs,
     max_uses, active, expires_at, created_by)
  values (v_text,
    least(greatest(coalesce(p_stones, 0), 0), 1000000000000),
    least(greatest(coalesce(p_vp_stones, 0), 0), 1000000000000),
    least(greatest(coalesce(p_hp_pills, 0), 0), 1000000),
    least(greatest(coalesce(p_xp_pills, 0), 0), 1000000),
    least(greatest(coalesce(p_break_pills, 0), 0), 1000000),
    least(greatest(coalesce(p_eggs, 0), 0), 1000000),
    least(greatest(coalesce(p_max_uses, 100), 1), 1000000),
    true, p_expires_at, auth.uid())
  returning * into v_row;
  return jsonb_build_object('id', v_row.id, 'code', v_row.code,
    'stones', v_row.stones, 'vpStones', v_row.vp_stones,
    'hpPills', v_row.hp_pills, 'xpPills', v_row.xp_pills,
    'breakPills', v_row.break_pills, 'eggs', v_row.eggs,
    'maxUses', v_row.max_uses, 'usedCount', v_row.used_count,
    'active', v_row.active, 'expiresAt', v_row.expires_at,
    'createdAt', v_row.created_at);
exception when unique_violation then
  raise exception 'Code này đã tồn tại.';
end;
$$;
revoke all on function public.admin_create_game_code(text, bigint, bigint, bigint, bigint, bigint, bigint, integer, timestamptz) from public;
grant execute on function public.admin_create_game_code(text, bigint, bigint, bigint, bigint, bigint, bigint, integer, timestamptz) to authenticated;

create or replace function public.admin_toggle_game_code(p_code_id bigint, p_active boolean)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_row public.game_codes%rowtype;
begin
  if not public.is_admin() then raise exception 'Chỉ acc admin mới sửa code được.'; end if;
  update public.game_codes set active = coalesce(p_active, false), updated_at = now()
   where id = p_code_id returning * into v_row;
  if not found then raise exception 'Không thấy code này.'; end if;
  return jsonb_build_object('id', v_row.id, 'code', v_row.code, 'active', v_row.active);
end;
$$;
revoke all on function public.admin_toggle_game_code(bigint, boolean) from public;
grant execute on function public.admin_toggle_game_code(bigint, boolean) to authenticated;

-- Kiểm chứng: CODETEST + RPC phải hiện
select code, vp_stones, max_uses, used_count, active, expires_at
from public.game_codes where code = 'CODETEST';
select proname, pg_get_function_identity_arguments(oid) as args
from pg_proc
where pronamespace = 'public'::regnamespace
  and proname in ('redeem_game_code', 'admin_list_game_codes',
                  'admin_create_game_code', 'admin_toggle_game_code')
order by proname;
