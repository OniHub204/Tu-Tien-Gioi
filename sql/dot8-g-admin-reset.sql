-- SQL G — RESET TOÀN BỘ ACC THƯỜNG TỪ BẢNG ADMIN (idempotent)
-- RPC security definer chỉ profiles.is_admin gọi được. Bắt buộc gõ RESET.
-- Trước khi reset: snapshot profiles/game_saves/market_listings/mailbox vào
-- bảng reset_snapshot_<thời gian>_* (khóa khỏi API). Acc admin giữ nguyên.
-- Acc thường về save mới Lv1; thư quà chưa nhận + món chợ đang treo bị hủy
-- để không khôi phục tiến trình cũ sau reset. Lịch sử giao dịch/code đã nhập
-- giữ nguyên làm audit + chống nhập code lại. Chống gọi trùng bằng
-- idempotency_key + advisory lock. Chạy lại SQL này không reset dữ liệu.

create table if not exists public.admin_reset_runs (
  id bigint generated always as identity primary key,
  idempotency_key text not null unique,
  admin_id uuid not null,
  admin_name text,
  snapshot_suffix text not null,
  reset_count integer not null default 0,
  detail jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
alter table public.admin_reset_runs enable row level security;
drop policy if exists "admin reset runs admin read" on public.admin_reset_runs;
create policy "admin reset runs admin read" on public.admin_reset_runs
  for select using (public.is_admin());
revoke all on public.admin_reset_runs from anon, authenticated;
grant select on public.admin_reset_runs to authenticated;

create or replace function public.admin_reset_all_accounts(
  p_confirm text,
  p_idempotency_key text)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_admin_id uuid := auth.uid();
  v_admin_name text;
  v_key text := btrim(coalesce(p_idempotency_key, ''));
  v_existing public.admin_reset_runs%rowtype;
  v_suffix text;
  v_table text;
  v_reset_count integer := 0;
  v_save_count integer := 0;
  v_mail_cancelled integer := 0;
  v_market_cancelled integer := 0;
  v_fresh jsonb;
begin
  if v_admin_id is null or not public.is_admin() then
    raise exception 'Chỉ acc admin mới reset toàn bộ acc được.';
  end if;
  if upper(btrim(coalesce(p_confirm, ''))) <> 'RESET' then
    raise exception 'Gõ đúng chữ RESET để xác nhận reset toàn bộ acc.';
  end if;
  if char_length(v_key) < 8 or char_length(v_key) > 160 then
    raise exception 'Thiếu khóa chống gọi trùng hợp lệ.';
  end if;

  -- Một reset chạy tại một thời điểm; retry cùng khóa trả kết quả cũ.
  perform pg_advisory_xact_lock(hashtext('admin_reset_all_accounts'));
  select * into v_existing from public.admin_reset_runs
   where idempotency_key = v_key;
  if found then
    return jsonb_build_object(
      'ok', true, 'already_done', true,
      'reset_count', v_existing.reset_count,
      'snapshot_suffix', v_existing.snapshot_suffix,
      'detail', v_existing.detail);
  end if;

  select coalesce(nullif(btrim(display_name), ''), username, 'admin')
    into v_admin_name from public.profiles where id = v_admin_id;
  v_suffix := to_char(clock_timestamp() at time zone 'Asia/Saigon',
                      'YYYYMMDDHH24MISS')
              || '_' || substr(md5(v_key), 1, 6);

  -- Snapshot trước reset, khóa bảng snapshot khỏi anon/authenticated API.
  foreach v_table in array array['profiles','game_saves','market_listings','mailbox']
  loop
    if to_regclass('public.' || v_table) is not null then
      execute format(
        'create table public.%I as select * from public.%I',
        'reset_snapshot_' || v_suffix || '_' || v_table, v_table);
      execute format('alter table public.%I enable row level security',
        'reset_snapshot_' || v_suffix || '_' || v_table);
      execute format('revoke all on public.%I from anon, authenticated',
        'reset_snapshot_' || v_suffix || '_' || v_table);
    end if;
  end loop;

  v_fresh := jsonb_build_object(
    'realm', 0, 'stage', 1, 'xp', 0, 'hp', 140, 'mp', 60, 'stones', 60,
    'hpPills', 5, 'breakPills', 1, 'xpPills', 2,
    'swordLv', 1, 'armorLv', 1, 'kills', 0, 'breakthroughs', 0,
    'cultivateSec', 0, 'deaths', 0, 'rage', 0,
    'questIdx', 0, 'questProgress', 0, 'x', 520, 'y', 910, 'mapId', 0,
    'equipment', '[]'::jsonb,
    'equipped', jsonb_build_object('helmet', null, 'armor', null,
                                   'pants', null, 'boots', null),
    'vpStones', 0,
    'gamepasses', jsonb_build_object('stones', false, 'exp', false,
                                     'meditate', false),
    'secretChestPity', 0, 'bossKills', 0, 'dungeonBest', 0,
    'dungeonClears', 0, 'titleId', 'tanthu', 'element', 'kim',
    'mounts', '[]'::jsonb, 'mountId', null, 'herbs', 3,
    'alchemyCrafts', 0, 'alchemyPerfects', 0, 'towerBest', 0,
    'storyChapter', 0, 'storyProgress', 0, 'invasionWins', 0,
    'invasionBestWave', 0, 'achievementsClaimed', '[]'::jsonb,
    'pvpSeasonKey', '', 'pvpSeasonPoints', 0, 'caveFurnaceLv', 1,
    'sectWarBuffUntil', 0, 'wheelSpins', 0,
    'gems', jsonb_build_object('ruby', 0, 'sapphire', 0,
                               'emerald', 0, 'topaz', 0),
    'codexKills', '[]'::jsonb, 'codexClaimed', '[]'::jsonb,
    'fish', 0, 'ore', 0, 'skinsOwned', '[]'::jsonb,
    'skinId', 'default', 'auraId', 'none', 'tutorialDone', false,
    'eventClaimed', '[]'::jsonb, 'rebirths', 0,
    'formationLv', 1, 'formationId', 'atk', 'leather', 0,
    'fusionOn', false, 'bpSeasonKey', '',
    'bpClaimedFree', '[]'::jsonb, 'bpClaimedVp', '[]'::jsonb,
    'bpVpUnlocked', false, 'spouseName', '',
    'subRealms', jsonb_build_object('kiem', 0, 'dan', 0, 'tran', 0),
    'subXp', jsonb_build_object('kiem', 0, 'dan', 0, 'tran', 0),
    'swordCodexDisplay', '',
    'weekly', jsonb_build_object('weekKey', '', 'kills', 0, 'bossKills', 0,
      'bossNoPill', 0, 'towerBest', 0, 'points', 0, 'claimed', '[]'::jsonb,
      'titleUntil', 0, 'prevWeekKey', '', 'prevPoints', 0, 'mailFor', ''),
    'dot8', jsonb_build_object(
      'randDungeon', jsonb_build_object('bestFloor', 0, 'clears', 0,
                                        'runs', 0, 'lastSeed', ''),
      'tribulation', jsonb_build_object('cleared', '[]'::jsonb, 'attempts', 0,
                                        'successes', 0, 'fails', 0),
      'tournament', jsonb_build_object('season', '', 'points', 0, 'wins', 0,
                                       'losses', 0, 'title', '',
                                       'claimed', '[]'::jsonb),
      'battlefield', jsonb_build_object('week', '', 'points', 0, 'bossHits', 0,
                                        'claimed', '[]'::jsonb),
      'tiendao', jsonb_build_object('seal', 0, 'sealXp', 0,
                                    'divine', '[]'::jsonb, 'bossKills', 0,
                                    'bossBestDamage', 0),
      'partyBuffPct', 0, 'partyBuffUntil', 0, 'partyName', '',
      'pvpHistory', '[]'::jsonb,
      'wbStats', jsonb_build_object('totalDamage', 0, 'hits', 0, 'claims', 0),
      'guildSeason', jsonb_build_object('season', '', 'points', 0)),
    'qol', jsonb_build_object('autoLoot', true, 'autoSellRarity', -1,
      'questArrow', true, 'autoFarmMin', 15, 'autoBreakthrough', true,
      'perfMode', 'auto', 'fpsCap', 60, 'cinematics', true,
      'keybinds', '{}'::jsonb),
    'pet', jsonb_build_object('species', -1, 'eggs', 1, 'level', 1, 'xp', 0),
    'pvp', jsonb_build_object('points', 0, 'wins', 0, 'losses', 0),
    'daily', jsonb_build_object('date', '', 'kills', 0, 'cultivateSec', 0,
      'bossKills', 0, 'pvpWins', 0, 'claimed', '[]'::jsonb,
      'lastCheckin', '', 'streak', 0),
    'isAdmin', false, 'unlimitedStones', false,
    'resetAt', now(), 'resetSnapshot', v_suffix);

  -- Hủy nguồn khôi phục tiến trình cũ của acc thường.
  if to_regclass('public.mailbox') is not null then
    update public.mailbox m set claimed = true
     where coalesce(m.claimed, false) = false
       and exists (select 1 from public.profiles p
                    where p.id = m.recipient_id and not coalesce(p.is_admin, false));
    get diagnostics v_mail_cancelled = row_count;
  end if;
  if to_regclass('public.market_listings') is not null then
    update public.market_listings l set status = 'cancelled'
     where l.status = 'active'
       and exists (select 1 from public.profiles p
                    where p.id = l.seller_id and not coalesce(p.is_admin, false));
    get diagnostics v_market_cancelled = row_count;
  end if;

  -- Bảng tiến trình phụ Đợt 8 (nếu có): xóa dòng acc thường.
  foreach v_table in array array[
    'pvp_history','tournament_entries','battlefield_scores',
    'world_boss_contributions','party_members']
  loop
    if to_regclass('public.' || v_table) is not null then
      execute format(
        'delete from public.%I t where exists (
           select 1 from public.profiles p
            where p.id = t.user_id and not coalesce(p.is_admin, false))',
        v_table);
    end if;
  end loop;
  if to_regclass('public.parties') is not null then
    delete from public.parties t
     where exists (select 1 from public.profiles p
                    where p.id = t.leader_id
                      and not coalesce(p.is_admin, false));
  end if;

  -- Save mới cho mọi acc thường, kể cả acc chưa từng có game_saves.
  insert into public.game_saves (user_id, save_data, version, updated_at)
  select p.id,
         v_fresh || jsonb_build_object(
           'unlimitedStones', coalesce(p.unlimited_stones, false)),
         1, now()
    from public.profiles p
   where not coalesce(p.is_admin, false)
  on conflict (user_id) do update
     set save_data = excluded.save_data,
         version = coalesce(public.game_saves.version, 1) + 1,
         updated_at = now();
  get diagnostics v_save_count = row_count;

  -- Hồ sơ công khai về Lv1. Chỉ cập nhật cột chắc chắn có từ schema hiện tại;
  -- cột đợt 7/8 cập nhật động nếu tồn tại để SQL chạy được cả DB cũ hơn.
  update public.profiles p
     set level = 1, rank_name = 'Luyện Khí tầng 1',
         linh_thach = 60, linh_thach_vp = 0, pvp_points = 0,
         updated_at = now()
   where not coalesce(p.is_admin, false);
  get diagnostics v_reset_count = row_count;

  if exists (select 1 from information_schema.columns
              where table_schema = 'public' and table_name = 'profiles'
                and column_name = 'title') then
    update public.profiles set
      title = 'Tân Thủ Đạo Hữu', pet_name = null, pet_level = 0,
      mount_name = null, guild_name = null, weekly_points = 0,
      weekly_week = null
     where not coalesce(is_admin, false);
  end if;
  if exists (select 1 from information_schema.columns
              where table_schema = 'public' and table_name = 'profiles'
                and column_name = 'tiendao_seal') then
    update public.profiles set
      tiendao_seal = 0, tiendao_realm = null,
      tournament_points = 0, tournament_season = null,
      battlefield_points = 0, battlefield_week = null,
      guild_season_points = 0, guild_season = null
     where not coalesce(is_admin, false);
  end if;

  insert into public.admin_reset_runs
    (idempotency_key, admin_id, admin_name, snapshot_suffix, reset_count, detail)
  values (v_key, v_admin_id, v_admin_name, v_suffix, v_reset_count,
    jsonb_build_object('save_count', v_save_count,
                       'mail_cancelled', v_mail_cancelled,
                       'market_cancelled', v_market_cancelled));

  if to_regclass('public.admin_logs') is not null then
    insert into public.admin_logs (admin_id, admin_name, action, target, detail)
    values (v_admin_id, v_admin_name, 'reset_all_accounts', 'all_non_admin',
      jsonb_build_object('reset_count', v_reset_count,
                         'snapshot_suffix', v_suffix,
                         'idempotency_key', v_key,
                         'mail_cancelled', v_mail_cancelled,
                         'market_cancelled', v_market_cancelled));
  end if;

  return jsonb_build_object(
    'ok', true, 'already_done', false, 'reset_count', v_reset_count,
    'save_count', v_save_count, 'snapshot_suffix', v_suffix,
    'mail_cancelled', v_mail_cancelled,
    'market_cancelled', v_market_cancelled);
end;
$$;
revoke all on function public.admin_reset_all_accounts(text, text) from public;
grant execute on function public.admin_reset_all_accounts(text, text) to authenticated;

-- Kiểm chứng: phải thấy RPC + bảng chống gọi trùng (không reset khi chạy SQL)
select proname, pg_get_function_identity_arguments(oid) as args
from pg_proc
where pronamespace = 'public'::regnamespace
  and proname = 'admin_reset_all_accounts';
select to_regclass('public.admin_reset_runs') as admin_reset_runs;
