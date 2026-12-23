-- ============================================================================
-- SQL B — ĐỢT 8 (chạy SAU SQL A backup + restore thử match=true)
-- Idempotent: chạy lại nhiều lần không lỗi, không mất dữ liệu cũ
-- (add column if not exists / create table if not exists / drop policy if
-- exists + create policy / create or replace function/trigger).
-- KHÔNG chứa secret key/mật khẩu. Client chỉ dùng publishable key + RLS/RPC.
-- Giới hạn không cần Edge Function/service_role: xem PORTING.md mục Đợt 8.
-- ============================================================================

-- 0) Helper quyền -------------------------------------------------------------
create or replace function public.is_admin()
returns boolean language sql security definer set search_path = public stable as $$
  select coalesce((select p.is_admin from public.profiles p where p.id = auth.uid()), false);
$$;
revoke all on function public.is_admin() from public;
grant execute on function public.is_admin() to authenticated;

-- 1) Cột mới (tương thích dữ liệu cũ: mặc định an toàn, không backfill phá) --
alter table public.profiles add column if not exists unlimited_stones boolean not null default false;
alter table public.profiles add column if not exists tiendao_seal integer not null default 0;
alter table public.profiles add column if not exists tiendao_realm text;
alter table public.profiles add column if not exists tournament_points integer not null default 0;
alter table public.profiles add column if not exists tournament_season text;
alter table public.profiles add column if not exists battlefield_points integer not null default 0;
alter table public.profiles add column if not exists battlefield_week text;
alter table public.profiles add column if not exists guild_season_points integer not null default 0;
alter table public.profiles add column if not exists guild_season text;
-- Cờ linh thạch vô hạn cho acc baoo (client cũng ghim theo username; cờ này để
-- trigger giới hạn phía server không cắt số dư của baoo/admin)
update public.profiles set unlimited_stones = true
  where lower(username) = 'baoo' and unlimited_stones = false;

alter table public.game_saves add column if not exists version bigint not null default 1;
alter table public.game_saves add column if not exists updated_at timestamptz not null default now();

alter table public.market_listings add column if not exists buyer_id uuid;
alter table public.market_listings add column if not exists sold_at timestamptz;

alter table public.world_boss add column if not exists slot_key text;
alter table public.world_boss add column if not exists updated_at timestamptz not null default now();
create unique index if not exists world_boss_slot_key_uidx
  on public.world_boss (slot_key) where slot_key is not null;

-- Kho tông môn: guild_id (slug tên tông) + owner_id đã có sẵn. Dữ liệu cũ
-- guild_id null vẫn đọc theo guild_name (fallback tên tông trong client).
alter table public.guild_vault add column if not exists guild_id text;
update public.guild_vault
  set guild_id = lower(regexp_replace(guild_name, '[^a-zA-Z0-9]+', '-', 'g'))
  where guild_id is null;
create index if not exists guild_vault_guild_id_idx
  on public.guild_vault (guild_id, status, created_at desc);

-- 2) Bảng mới Đợt 8 ------------------------------------------------------------
create table if not exists public.admin_logs (
  id bigint generated always as identity primary key,
  admin_id uuid, admin_name text, action text not null,
  target text, detail jsonb, created_at timestamptz not null default now()
);
create table if not exists public.transaction_history (
  id bigint generated always as identity primary key,
  user_id uuid not null, kind text not null, amount bigint not null default 0,
  idempotency_key text not null, detail jsonb,
  created_at timestamptz not null default now(),
  unique (user_id, idempotency_key)
);
create index if not exists transaction_history_user_idx
  on public.transaction_history (user_id, created_at desc);
create table if not exists public.pvp_history (
  id bigint generated always as identity primary key,
  user_id uuid not null, opponent_name text, won boolean not null default false,
  points_delta integer not null default 0, source text,
  created_at timestamptz not null default now()
);
create index if not exists pvp_history_user_idx
  on public.pvp_history (user_id, created_at desc);
create table if not exists public.tournament_entries (
  id bigint generated always as identity primary key,
  user_id uuid not null, display_name text, season text not null,
  bracket text, points integer not null default 0, won boolean not null default false,
  created_at timestamptz not null default now()
);
create index if not exists tournament_entries_season_idx
  on public.tournament_entries (season, points desc);
create table if not exists public.battlefield_scores (
  week_key text not null, user_id uuid not null, display_name text,
  team text not null check (team in ('hac', 'bach')),
  points integer not null default 0, updated_at timestamptz not null default now(),
  primary key (week_key, user_id)
);
create table if not exists public.world_boss_contributions (
  slot_key text not null, user_id uuid not null, display_name text,
  damage bigint not null default 0, hits integer not null default 0,
  claimed boolean not null default false, last_hit_at timestamptz,
  primary key (slot_key, user_id)
);
create table if not exists public.parties (
  id bigint generated always as identity primary key,
  name text not null check (char_length(name) between 1 and 40),
  leader_id uuid not null, leader_name text,
  points integer not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
alter table public.parties add column if not exists updated_at timestamptz not null default now();
create table if not exists public.party_members (
  party_id bigint not null references public.parties(id) on delete cascade,
  user_id uuid not null unique, username text, display_name text,
  level integer not null default 1, joined_at timestamptz not null default now(),
  primary key (party_id, user_id)
);

-- 3) RLS rà soát toàn bộ bảng người chơi ---------------------------------------
-- profiles: đọc hồ sơ công khai (đã đăng nhập), sửa của mình, admin sửa tất cả.
-- Trigger guard ở mục 4 chặn tự bật is_admin/is_banned + cắt tăng bất thường.
alter table public.profiles enable row level security;
drop policy if exists "profiles read all" on public.profiles;
drop policy if exists "profiles select authenticated" on public.profiles;
create policy "profiles select authenticated" on public.profiles
  for select using (auth.role() = 'authenticated');
drop policy if exists "profiles insert own" on public.profiles;
create policy "profiles insert own" on public.profiles
  for insert with check (auth.uid() = id and is_admin = false and is_banned = false);
drop policy if exists "profiles update own" on public.profiles;
create policy "profiles update own" on public.profiles
  for update using (auth.uid() = id) with check (auth.uid() = id);
drop policy if exists "profiles admin update" on public.profiles;
create policy "profiles admin update" on public.profiles
  for update using (public.is_admin()) with check (true);
grant select, insert, update on public.profiles to authenticated;
revoke all on public.profiles from anon;

-- game_saves: chỉ của mình (đọc/ghi). Admin khôi phục qua RPC security definer.
alter table public.game_saves enable row level security;
drop policy if exists "game_saves own" on public.game_saves;
drop policy if exists "game_saves select own" on public.game_saves;
create policy "game_saves select own" on public.game_saves
  for select using (auth.uid() = user_id);
drop policy if exists "game_saves insert own" on public.game_saves;
create policy "game_saves insert own" on public.game_saves
  for insert with check (auth.uid() = user_id);
drop policy if exists "game_saves update own" on public.game_saves;
create policy "game_saves update own" on public.game_saves
  for update using (auth.uid() = user_id) with check (auth.uid() = user_id);
grant select, insert, update on public.game_saves to authenticated;
revoke all on public.game_saves from anon;

-- market_listings: đọc món đang bán + của mình; treo bán của mình; người bán
-- hủy món của mình. Mua = RPC claim_market_listing (bỏ policy mua rộng cũ
-- từng cho phép hủy món người khác).
alter table public.market_listings enable row level security;
drop policy if exists "market read" on public.market_listings;
drop policy if exists "market select" on public.market_listings;
create policy "market select" on public.market_listings
  for select using (auth.role() = 'authenticated');
drop policy if exists "market insert own" on public.market_listings;
create policy "market insert own" on public.market_listings
  for insert with check (auth.uid() = seller_id and status = 'active' and price > 0);
drop policy if exists "market update own" on public.market_listings;
create policy "market update own" on public.market_listings
  for update using (auth.uid() = seller_id and status = 'active')
  with check (auth.uid() = seller_id and status in ('active', 'cancelled'));
drop policy if exists "market buy claim" on public.market_listings;
grant select, insert, update on public.market_listings to authenticated;
revoke all on public.market_listings from anon;

-- chat_messages: đọc/gửi khi đã đăng nhập, gửi đúng user của mình.
-- Rate-limit + lọc từ xấu bằng trigger mục 4.
alter table public.chat_messages enable row level security;
drop policy if exists "chat read" on public.chat_messages;
drop policy if exists "chat select authenticated" on public.chat_messages;
create policy "chat select authenticated" on public.chat_messages
  for select using (auth.role() = 'authenticated');
drop policy if exists "chat insert own" on public.chat_messages;
create policy "chat insert own" on public.chat_messages
  for insert with check (auth.uid() = user_id and char_length(content) between 1 and 240);
grant select, insert on public.chat_messages to authenticated;
revoke all on public.chat_messages from anon;

-- mailbox: đọc thư của mình (gửi/nhận), gửi thư từ mình, người nhận đánh dấu
-- claimed. Trigger guard chặn sửa gift/người nhận sau khi gửi.
alter table public.mailbox enable row level security;
drop policy if exists "mailbox read own" on public.mailbox;
create policy "mailbox read own" on public.mailbox
  for select using (auth.uid() = recipient_id or auth.uid() = sender_id);
drop policy if exists "mailbox send" on public.mailbox;
create policy "mailbox send" on public.mailbox
  for insert with check (auth.uid() = sender_id and claimed = false);
drop policy if exists "mailbox claim own" on public.mailbox;
create policy "mailbox claim own" on public.mailbox
  for update using (auth.uid() = recipient_id) with check (auth.uid() = recipient_id);
grant select, insert, update on public.mailbox to authenticated;
revoke all on public.mailbox from anon;

-- announcements: mọi người đọc (kể cả anon cho banner), chỉ admin đăng/sửa/xóa.
alter table public.announcements enable row level security;
drop policy if exists "announcements read all" on public.announcements;
create policy "announcements read all" on public.announcements
  for select using (true);
drop policy if exists "announcements admin insert" on public.announcements;
create policy "announcements admin insert" on public.announcements
  for insert with check (public.is_admin());
drop policy if exists "announcements admin update" on public.announcements;
create policy "announcements admin update" on public.announcements
  for update using (public.is_admin()) with check (public.is_admin());
drop policy if exists "announcements admin delete" on public.announcements;
create policy "announcements admin delete" on public.announcements
  for delete using (public.is_admin());
grant select on public.announcements to anon, authenticated;
grant insert, update, delete on public.announcements to authenticated;

-- guild_vault: đọc khi đã đăng nhập (tông môn local nên chưa verify thành viên
-- phía server — giới hạn còn lại, xem PORTING), gửi đồ của mình, nhận đồ
-- stored->taken đúng người nhận. Không sửa/xóa món đã gửi.
alter table public.guild_vault enable row level security;
drop policy if exists "guild vault read" on public.guild_vault;
create policy "guild vault read" on public.guild_vault
  for select using (auth.role() = 'authenticated');
drop policy if exists "guild vault deposit" on public.guild_vault;
create policy "guild vault deposit" on public.guild_vault
  for insert with check (auth.uid() = owner_id and status = 'stored');
drop policy if exists "guild vault withdraw" on public.guild_vault;
create policy "guild vault withdraw" on public.guild_vault
  for update using (auth.role() = 'authenticated' and status = 'stored')
  with check (status = 'taken' and taken_by = auth.uid());
grant select, insert, update on public.guild_vault to authenticated;
revoke all on public.guild_vault from anon;

-- world_boss: chỉ đọc; ghi máu qua RPC world_boss_hit (security definer).
alter table public.world_boss enable row level security;
drop policy if exists "world_boss read" on public.world_boss;
drop policy if exists "world boss read" on public.world_boss;
create policy "world boss read" on public.world_boss
  for select using (auth.role() = 'authenticated');
grant select on public.world_boss to authenticated;
revoke all on public.world_boss from anon;
revoke insert, update, delete on public.world_boss from authenticated;

-- Bảng mới: admin_logs chỉ admin đọc/ghi; transaction_history của mình
-- (unique chống trùng); pvp_history của mình; tournament/battlefield/
-- contributions đọc bảng xếp hạng, ghi của mình (điểm qua RPC là chính);
-- parties/party_members đọc để tìm đội, ghi của mình/đội trưởng.
alter table public.admin_logs enable row level security;
drop policy if exists "admin logs admin all" on public.admin_logs;
create policy "admin logs admin all" on public.admin_logs
  for all using (public.is_admin()) with check (public.is_admin());
grant select, insert on public.admin_logs to authenticated;
revoke all on public.admin_logs from anon;

alter table public.transaction_history enable row level security;
drop policy if exists "tx history own" on public.transaction_history;
create policy "tx history own" on public.transaction_history
  for select using (auth.uid() = user_id or public.is_admin());
drop policy if exists "tx history insert own" on public.transaction_history;
create policy "tx history insert own" on public.transaction_history
  for insert with check (auth.uid() = user_id);
grant select, insert on public.transaction_history to authenticated;
revoke all on public.transaction_history from anon;

alter table public.pvp_history enable row level security;
drop policy if exists "pvp history own" on public.pvp_history;
create policy "pvp history own" on public.pvp_history
  for select using (auth.uid() = user_id or public.is_admin());
drop policy if exists "pvp history insert own" on public.pvp_history;
create policy "pvp history insert own" on public.pvp_history
  for insert with check (auth.uid() = user_id);
grant select, insert on public.pvp_history to authenticated;
revoke all on public.pvp_history from anon;

alter table public.tournament_entries enable row level security;
drop policy if exists "tournament read" on public.tournament_entries;
create policy "tournament read" on public.tournament_entries
  for select using (auth.role() = 'authenticated');
drop policy if exists "tournament insert own" on public.tournament_entries;
create policy "tournament insert own" on public.tournament_entries
  for insert with check (auth.uid() = user_id and points between 0 and 30);
grant select, insert on public.tournament_entries to authenticated;
revoke all on public.tournament_entries from anon;

alter table public.battlefield_scores enable row level security;
drop policy if exists "battlefield read" on public.battlefield_scores;
create policy "battlefield read" on public.battlefield_scores
  for select using (auth.role() = 'authenticated');
drop policy if exists "battlefield insert own" on public.battlefield_scores;
create policy "battlefield insert own" on public.battlefield_scores
  for insert with check (auth.uid() = user_id);
drop policy if exists "battlefield update own" on public.battlefield_scores;
create policy "battlefield update own" on public.battlefield_scores
  for update using (auth.uid() = user_id) with check (auth.uid() = user_id);
grant select, insert, update on public.battlefield_scores to authenticated;
revoke all on public.battlefield_scores from anon;

alter table public.world_boss_contributions enable row level security;
drop policy if exists "wb contributions read" on public.world_boss_contributions;
create policy "wb contributions read" on public.world_boss_contributions
  for select using (auth.role() = 'authenticated');
grant select on public.world_boss_contributions to authenticated;
revoke all on public.world_boss_contributions from anon;
revoke insert, update, delete on public.world_boss_contributions from authenticated;

alter table public.parties enable row level security;
drop policy if exists "parties read" on public.parties;
create policy "parties read" on public.parties
  for select using (auth.role() = 'authenticated');
drop policy if exists "parties insert leader" on public.parties;
create policy "parties insert leader" on public.parties
  for insert with check (auth.uid() = leader_id);
drop policy if exists "parties update member" on public.parties;
create policy "parties update member" on public.parties
  for update using (
    auth.uid() = leader_id
    or exists (select 1 from public.party_members m
               where m.party_id = parties.id and m.user_id = auth.uid()))
  with check (true);
drop policy if exists "parties delete leader" on public.parties;
create policy "parties delete leader" on public.parties
  for delete using (auth.uid() = leader_id);
grant select, insert, update, delete on public.parties to authenticated;
revoke all on public.parties from anon;

alter table public.party_members enable row level security;
drop policy if exists "party members read" on public.party_members;
create policy "party members read" on public.party_members
  for select using (auth.role() = 'authenticated');
drop policy if exists "party members insert own" on public.party_members;
create policy "party members insert own" on public.party_members
  for insert with check (auth.uid() = user_id);
drop policy if exists "party_members delete own" on public.party_members;
create policy "party_members delete own" on public.party_members
  for delete using (
    auth.uid() = user_id
    or exists (select 1 from public.parties p
               where p.id = party_members.party_id and p.leader_id = auth.uid()));
grant select, insert, delete on public.party_members to authenticated;
revoke all on public.party_members from anon;

-- 4) Trigger giới hạn tăng bất thường (cắt/clamp, không phá save cũ) ----------
-- Nguyên tắc: admin + acc unlimited_stones (baoo) không bị cắt linh thạch
-- thường; VP/exp/điểm vẫn cắt cho baoo. Bootstrap (hồ sơ/save cũ lần đầu đồng
-- bộ sau SQL B) được nới để không mất tiến trình đã chơi trước Đợt 8.
create or replace function public.guard_profiles()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  v_admin boolean := public.is_admin();
begin
  if v_admin then return new; end if;
  -- Không tự đổi quyền/trạng thái/định danh
  new.is_admin := old.is_admin;
  new.is_banned := old.is_banned;
  new.unlimited_stones := old.unlimited_stones;
  new.username := old.username;
  new.id := old.id;
  -- Cắt tăng bất thường mỗi lần đồng bộ (profile chỉ là bản sao hiển thị;
  -- save_data mới là nguồn tiến trình, guard riêng ở dưới)
  if not old.unlimited_stones and old.level > 1 then
    new.linh_thach := least(new.linh_thach, old.linh_thach + 200000000);
  end if;
  if old.level > 1 then
    new.linh_thach_vp := least(new.linh_thach_vp, old.linh_thach_vp + 2000000);
    new.level := least(new.level, old.level + 50);
  end if;
  new.level := least(greatest(new.level, 1), 3100);
  new.linh_thach := greatest(new.linh_thach, 0);
  new.linh_thach_vp := greatest(new.linh_thach_vp, 0);
  if new.weekly_week is not distinct from old.weekly_week then
    new.weekly_points := least(new.weekly_points, old.weekly_points + 5000);
  end if;
  if new.tournament_season is not distinct from old.tournament_season then
    new.tournament_points := least(new.tournament_points, old.tournament_points + 1000);
  end if;
  if new.battlefield_week is not distinct from old.battlefield_week then
    new.battlefield_points := least(new.battlefield_points, old.battlefield_points + 2000);
  end if;
  if new.guild_season is not distinct from old.guild_season then
    new.guild_season_points := least(new.guild_season_points, old.guild_season_points + 2000);
  end if;
  -- Thiên Đạo Ấn: mỗi lần đồng bộ tăng tối đa 3 cấp (bootstrap từ 0 nới hơn)
  new.tiendao_seal := least(greatest(new.tiendao_seal, 0), 12,
    old.tiendao_seal + case when old.tiendao_seal = 0 then 12 else 3 end);
  return new;
end;
$$;
drop trigger if exists guard_profiles_trg on public.profiles;
create trigger guard_profiles_trg before update on public.profiles
  for each row execute function public.guard_profiles();

create or replace function public.guard_game_saves()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  v_admin boolean;
  v_unlimited boolean;
  j jsonb;
  oj jsonb;
  v_old_level integer;
  v_new_level integer;
begin
  select coalesce(p.is_admin, false) or public.is_admin(),
         coalesce(p.unlimited_stones, false)
    into v_admin, v_unlimited
    from public.profiles p where p.id = new.user_id;
  if coalesce(v_admin, false) then return new; end if;
  begin
    j := new.save_data::jsonb;
  exception when others then
    return new; -- save_data không phải JSON hợp lệ: để nguyên, client tự chuẩn hóa
  end;
  if tg_op = 'INSERT' then
    -- Save đầu tiên: chỉ chặn giá trị âm/trần cứng, không cắt tiến trình cũ
    j := jsonb_set(j, '{stones}', to_jsonb(least(greatest(coalesce((j->>'stones')::bigint, 0), 0), 2000000000)));
    j := jsonb_set(j, '{vpStones}', to_jsonb(least(greatest(coalesce((j->>'vpStones')::bigint, 0), 0), 2000000000)));
    new.save_data := j;
    return new;
  end if;
  begin
    oj := old.save_data::jsonb;
  exception when others then
    oj := '{}'::jsonb;
  end;
  -- Linh thạch thường: tăng tối đa 200M/lần lưu (baoo vô hạn không cắt)
  if not coalesce(v_unlimited, false) then
    j := jsonb_set(j, '{stones}', to_jsonb(least(
      greatest(coalesce((j->>'stones')::bigint, 0), 0),
      greatest(coalesce((oj->>'stones')::bigint, 0), 0) + 200000000)));
  end if;
  -- VP: tăng tối đa 2M/lần lưu cho mọi acc thường kể cả baoo
  j := jsonb_set(j, '{vpStones}', to_jsonb(least(
    greatest(coalesce((j->>'vpStones')::bigint, 0), 0),
    greatest(coalesce((oj->>'vpStones')::bigint, 0), 0) + 2000000)));
  -- Cấp (realm*9+stage): tăng tối đa 20 cấp/lần lưu, trần 3100.
  -- Linh khí xp tự nó không cắt cứng vì nhu cầu xp cấp cao rất lớn; chặn
  -- nhảy cấp bất thường mới là chốt chính. Save cũ cấp thấp bootstrap nới.
  v_old_level := coalesce((oj->>'realm')::integer, 0) * 9 + coalesce((oj->>'stage')::integer, 1);
  v_new_level := coalesce((j->>'realm')::integer, 0) * 9 + coalesce((j->>'stage')::integer, 1);
  if v_old_level > 10 and v_new_level > v_old_level + 20 then
    j := jsonb_set(j, '{realm}', coalesce(oj->'realm', '0'::jsonb));
    j := jsonb_set(j, '{stage}', coalesce(oj->'stage', '1'::jsonb));
  end if;
  -- Điểm tuần: cùng tuần tăng tối đa 5000/lần lưu
  if (j->'weekly'->>'weekKey') is not distinct from (oj->'weekly'->>'weekKey')
     and j->'weekly' is not null then
    j := jsonb_set(j, '{weekly,points}', to_jsonb(least(
      greatest(coalesce((j->'weekly'->>'points')::bigint, 0), 0),
      greatest(coalesce((oj->'weekly'->>'points')::bigint, 0), 0) + 5000)));
  end if;
  new.save_data := j;
  new.updated_at := now();
  return new;
end;
$$;
drop trigger if exists guard_game_saves_trg on public.game_saves;
create trigger guard_game_saves_trg before insert or update on public.game_saves
  for each row execute function public.guard_game_saves();

-- Mailbox: người nhận chỉ đổi claimed; nội dung/quà/người gửi/nhận bất biến.
-- Gửi thư: giới hạn 30 thư/giờ/người gửi chống spam + quà chữ giới hạn kích thước.
create or replace function public.guard_mailbox()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' then
    if (select count(*) from public.mailbox m
        where m.sender_id = new.sender_id
          and m.created_at > now() - interval '1 hour') >= 30 then
      raise exception 'Gửi thư quá nhanh: giới hạn 30 thư/giờ chống spam.';
    end if;
    if pg_column_size(new.gift) > 8192 then
      raise exception 'Quà trong thư quá lớn.';
    end if;
    return new;
  end if;
  if public.is_admin() then return new; end if;
  new.sender_id := old.sender_id;
  new.sender_name := old.sender_name;
  new.recipient_id := old.recipient_id;
  new.recipient_name := old.recipient_name;
  new.title := old.title;
  new.content := old.content;
  new.gift := old.gift;
  new.created_at := old.created_at;
  return new;
end;
$$;
drop trigger if exists guard_mailbox_trg on public.mailbox;
create trigger guard_mailbox_trg before insert or update on public.mailbox
  for each row execute function public.guard_mailbox();

-- Chat: rate-limit 20 tin/phút/người + lọc từ xấu phía server (client lọc trước).
-- Vá 2026-12-23: database thật có trigger chat sai tham chiếu sender_id
-- (42703 column c.sender_id does not exist) nên gỡ mọi trigger tự tạo trên
-- chat_messages rồi tạo lại đúng guard_chat_message theo user_id.
-- 2) Gỡ mọi trigger tự tạo trên chat_messages (kể cả trigger sai sender_id
--    và guard_chat_trg cũ). Trigger hệ thống nội bộ (tgisinternal) giữ nguyên.
do $$
declare
  r record;
begin
  for r in
    select t.tgname
    from pg_trigger t
    join pg_class c on c.oid = t.tgrelid
    join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'public'
      and c.relname = 'chat_messages'
      and not t.tgisinternal
  loop
    execute format('drop trigger if exists %I on public.chat_messages', r.tgname);
  end loop;
end;
$$;

-- Hàm guard cũ/sai tên: bỏ sau khi trigger đã gỡ (không cascade dữ liệu).
drop function if exists public.guard_chat();
drop function if exists public.guard_chat_message();

-- 3) Guard đúng schema: user_id (KHÔNG phải sender_id)
create or replace function public.guard_chat_message()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  w text;
begin
  new.user_id := coalesce(new.user_id, auth.uid());
  if new.user_id is null then
    raise exception 'Chưa đăng nhập nên chưa gửi chat được.';
  end if;
  new.content := left(btrim(coalesce(new.content, '')), 240);
  if char_length(new.content) = 0 then
    raise exception 'Nhập nội dung chat đã nhé.';
  end if;
  new.created_at := coalesce(new.created_at, now());
  if nullif(btrim(coalesce(new.username, '')), '') is null then
    select coalesce(nullif(btrim(p.display_name), ''), p.username, 'Đạo hữu')
      into new.username
      from public.profiles p
     where p.id = new.user_id
     limit 1;
    new.username := coalesce(new.username, 'Đạo hữu');
  end if;
  if (select count(*)
        from public.chat_messages m
       where m.user_id = new.user_id
         and m.created_at > now() - interval '1 minute') >= 20 then
    raise exception 'Chat quá nhanh: giới hạn 20 tin/phút chống spam.';
  end if;
  foreach w in array array[
    'đm','đmm','đcm','vcl','vkl','clgt','cặc','lồn','buồi','địt','đụ',
    'chó đẻ','súc vật','khốn nạn','mẹ kiếp','fuck','shit','bitch','asshole'
  ]
  loop
    new.content := regexp_replace(new.content, w, '***', 'gi');
  end loop;
  return new;
end;
$$;

create trigger guard_chat_message_trg
  before insert on public.chat_messages
  for each row execute function public.guard_chat_message();

-- Parties: điểm chung tăng tối đa 100/lần cập nhật, không đổi đội trưởng lén.
create or replace function public.guard_parties()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if public.is_admin() then return new; end if;
  if auth.uid() is distinct from old.leader_id then
    new.leader_id := old.leader_id;
    new.name := old.name;
  end if;
  new.points := least(greatest(new.points, 0), greatest(old.points, 0) + 100);
  if new.points > old.points and old.updated_at > now() - interval '20 seconds' then
    new.points := old.points; -- cooldown cộng điểm chung chống spam
  end if;
  new.updated_at := now();
  return new;
end;
$$;
drop trigger if exists guard_parties_trg on public.parties;
create trigger guard_parties_trg before update on public.parties
  for each row execute function public.guard_parties();

-- Party members: tối đa 5 thành viên/đội phía server.
create or replace function public.guard_party_members()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if (select count(*) from public.party_members m where m.party_id = new.party_id) >= 5 then
    raise exception 'Tổ đội đã đủ 5 thành viên.';
  end if;
  return new;
end;
$$;
drop trigger if exists guard_party_members_trg on public.party_members;
create trigger guard_party_members_trg before insert on public.party_members
  for each row execute function public.guard_party_members();

-- 5) RPC nguyên tử --------------------------------------------------------------
-- Lưu game kiểm version: xung đột (máy/tab khác lưu mới hơn) trả conflict=true
-- để client cảnh báo ghi đè, không âm thầm mất tiến trình.
create or replace function public.save_game_state(
  p_save_data jsonb, p_expected_version bigint default null)
returns table (conflict boolean, version bigint, updated_at timestamptz, save_data jsonb)
language plpgsql security definer set search_path = public as $$
declare
  v_uid uuid := auth.uid();
  v_row public.game_saves%rowtype;
begin
  if v_uid is null then raise exception 'Chưa đăng nhập.'; end if;
  if exists (select 1 from public.profiles p where p.id = v_uid and p.is_banned and not p.is_admin) then
    raise exception 'Tài khoản đã bị khóa.';
  end if;
  insert into public.game_saves (user_id, save_data, version, updated_at)
  values (v_uid, p_save_data, 1, now())
  on conflict (user_id) do nothing
  returning * into v_row;
  if found then
    return query select false, v_row.version, v_row.updated_at, v_row.save_data::jsonb;
    return;
  end if;
  update public.game_saves g
     set save_data = p_save_data, version = g.version + 1, updated_at = now()
   where g.user_id = v_uid
     and (p_expected_version is null or g.version = p_expected_version)
  returning * into v_row;
  if found then
    return query select false, v_row.version, v_row.updated_at, v_row.save_data::jsonb;
    return;
  end if;
  select * into v_row from public.game_saves g where g.user_id = v_uid;
  return query select true, v_row.version, v_row.updated_at, v_row.save_data::jsonb;
end;
$$;
revoke all on function public.save_game_state(jsonb, bigint) from public;
grant execute on function public.save_game_state(jsonb, bigint) to authenticated;

-- Mua chợ nguyên tử chống trùng: chỉ một người chốt được món active; người bán
-- nhận 95% giá qua hộp thư (phí chợ 5%), khóa idempotency ghi transaction.
create or replace function public.claim_market_listing(
  p_listing_id bigint, p_idempotency_key text)
returns table (claimed boolean, listing_id bigint, reason text)
language plpgsql security definer set search_path = public as $$
declare
  v_uid uuid := auth.uid();
  v_row public.market_listings%rowtype;
  v_seller_name text;
begin
  if v_uid is null then raise exception 'Chưa đăng nhập.'; end if;
  update public.market_listings m
     set status = 'sold', buyer_id = v_uid, sold_at = now()
   where m.id = p_listing_id and m.status = 'active' and m.seller_id <> v_uid
  returning * into v_row;
  if not found then
    return query select false, p_listing_id, 'already_sold_or_own'::text;
    return;
  end if;
  insert into public.transaction_history (user_id, kind, amount, idempotency_key, detail)
  values (v_uid, 'market_buy', v_row.price, p_idempotency_key,
          jsonb_build_object('listing_id', p_listing_id, 'seller_id', v_row.seller_id))
  on conflict (user_id, idempotency_key) do nothing;
  select p.display_name into v_seller_name from public.profiles p where p.id = v_uid;
  insert into public.mailbox (sender_id, sender_name, recipient_id, recipient_name, title, content, gift, claimed)
  values (v_uid, coalesce(v_seller_name, 'Đạo hữu'), v_row.seller_id, null,
          '🏪 Chợ giao dịch: món đã bán',
          'Món đạo hữu treo bán đã có người mua. Nhận 95% giá (phí chợ 5%) trong thư này nhé!',
          jsonb_build_object('type', 'item', 'kind', 'stones',
                             'amount', floor(v_row.price * 0.95)::bigint),
          false);
  return query select true, p_listing_id, 'ok'::text;
end;
$$;
revoke all on function public.claim_market_listing(bigint, text) from public;
grant execute on function public.claim_market_listing(bigint, text) to authenticated;

-- Boss thế giới ghi máu chung: cap 20M dame/lần, cooldown 2 giây/người,
-- máu chung trừ nguyên tử theo slot :00/:30 (boss ở lại 12 phút).
create or replace function public.world_boss_hit(p_damage bigint, p_slot_key text)
returns table (hp bigint, max_hp bigint, my_damage bigint, applied bigint)
language plpgsql security definer set search_path = public as $$
declare
  v_uid uuid := auth.uid();
  v_dmg bigint := least(greatest(coalesce(p_damage, 0), 0), 20000000);
  v_name text;
  v_last timestamptz;
  v_hp bigint;
  v_max bigint := 120000000;
  v_mine bigint;
begin
  if v_uid is null then raise exception 'Chưa đăng nhập.'; end if;
  select c.last_hit_at into v_last from public.world_boss_contributions c
   where c.slot_key = p_slot_key and c.user_id = v_uid;
  if v_last is not null and v_last > now() - interval '2 seconds' then
    v_dmg := 0; -- cooldown: không cộng dame, không lỗi để client không spam retry
  end if;
  select p.display_name into v_name from public.profiles p where p.id = v_uid;
  begin
    insert into public.world_boss (hp, max_hp, slot_key, updated_at)
    values (v_max, v_max, p_slot_key, now())
    on conflict (slot_key) where slot_key is not null do nothing;
  exception when others then
    null; -- schema world_boss cũ có cột bắt buộc khác: vẫn ghi contributions
  end;
  update public.world_boss w
     set hp = greatest(0, coalesce(w.hp, v_max) - v_dmg), updated_at = now()
   where w.slot_key = p_slot_key
  returning w.hp, coalesce(w.max_hp, v_max) into v_hp, v_max;
  insert into public.world_boss_contributions
    (slot_key, user_id, display_name, damage, hits, last_hit_at)
  values (p_slot_key, v_uid, coalesce(v_name, 'Đạo hữu'), v_dmg, 1, now())
  on conflict (slot_key, user_id) do update
    set damage = public.world_boss_contributions.damage + excluded.damage,
        hits = public.world_boss_contributions.hits + 1,
        display_name = excluded.display_name,
        last_hit_at = now()
  returning damage into v_mine;
  return query select coalesce(v_hp, v_max), v_max, coalesce(v_mine, 0), v_dmg;
end;
$$;
revoke all on function public.world_boss_hit(bigint, text) from public;
grant execute on function public.world_boss_hit(bigint, text) to authenticated;

-- Chiến trường cộng điểm nguyên tử: cap 200 điểm/lượt, cooldown 50 giây.
create or replace function public.battlefield_add_points(
  p_week_key text, p_team text, p_points integer)
returns table (points integer, applied integer)
language plpgsql security definer set search_path = public as $$
declare
  v_uid uuid := auth.uid();
  v_pts integer := least(greatest(coalesce(p_points, 0), 0), 200);
  v_name text;
  v_last timestamptz;
  v_total integer;
begin
  if v_uid is null then raise exception 'Chưa đăng nhập.'; end if;
  if p_team not in ('hac', 'bach') then raise exception 'Đội chiến trường không hợp lệ.'; end if;
  select s.updated_at into v_last from public.battlefield_scores s
   where s.week_key = p_week_key and s.user_id = v_uid;
  if v_last is not null and v_last > now() - interval '50 seconds' then
    v_pts := 0;
  end if;
  select p.display_name into v_name from public.profiles p where p.id = v_uid;
  insert into public.battlefield_scores (week_key, user_id, display_name, team, points, updated_at)
  values (p_week_key, v_uid, coalesce(v_name, 'Đạo hữu'), p_team, v_pts, now())
  on conflict (week_key, user_id) do update
    set points = public.battlefield_scores.points + excluded.points,
        team = excluded.team, display_name = excluded.display_name, updated_at = now()
  returning public.battlefield_scores.points into v_total;
  return query select coalesce(v_total, 0), v_pts;
end;
$$;
revoke all on function public.battlefield_add_points(text, text, integer) from public;
grant execute on function public.battlefield_add_points(text, text, integer) to authenticated;

-- Khôi phục nhân vật từ backup SQL A (chỉ admin): save + hồ sơ từ bảng
-- backup_YYYYMMDD_*, version tăng để client cũ nhận cảnh báo xung đột.
create or replace function public.admin_restore_character(
  p_username text, p_backup_date text)
returns table (restored boolean, username text, backup_date text)
language plpgsql security definer set search_path = public as $$
declare
  v_uid uuid;
  v_saves_table text;
  v_profiles_table text;
begin
  if not public.is_admin() then raise exception 'Chỉ admin mới khôi phục nhân vật được.'; end if;
  if p_backup_date !~ '^[0-9]{8}$' then raise exception 'Ngày backup phải dạng YYYYMMDD.'; end if;
  select p.id into v_uid from public.profiles p
   where lower(p.username) = lower(btrim(p_username)) limit 1;
  if v_uid is null then raise exception 'Không thấy tài khoản %.', p_username; end if;
  v_saves_table := 'backup_' || p_backup_date || '_game_saves';
  v_profiles_table := 'backup_' || p_backup_date || '_profiles';
  if to_regclass('public.' || v_saves_table) is null then
    raise exception 'Chưa có bảng backup % — chạy SQL A trước.', v_saves_table;
  end if;
  execute format(
    'insert into public.game_saves (user_id, save_data, version, updated_at)
     select user_id, save_data, 1, now() from public.%I where user_id = $1
     on conflict (user_id) do update
       set save_data = excluded.save_data,
           version = public.game_saves.version + 1, updated_at = now()',
    v_saves_table) using v_uid;
  if to_regclass('public.' || v_profiles_table) is not null then
    execute format(
      'update public.profiles p set
         level = b.level, rank_name = b.rank_name,
         linh_thach = b.linh_thach, linh_thach_vp = b.linh_thach_vp,
         pvp_points = b.pvp_points, updated_at = now()
       from public.%I b where b.id = p.id and p.id = $1',
      v_profiles_table) using v_uid;
  end if;
  insert into public.admin_logs (admin_id, admin_name, action, target, detail)
  select auth.uid(), p.display_name, 'restore_character', p_username,
         jsonb_build_object('backup_date', p_backup_date)
    from public.profiles p where p.id = auth.uid();
  return query select true, p_username, p_backup_date;
end;
$$;
revoke all on function public.admin_restore_character(text, text) from public;
grant execute on function public.admin_restore_character(text, text) to authenticated;

grant usage, select on all sequences in schema public to authenticated;

-- ============================================================================
-- SQL D gộp cuối SQL B (vá mailbox/gamepass) để chạy lại B không tái phát.
-- Bản tách riêng: sql/dot8-d-fix-gamepass-mail.sql
-- ============================================================================
-- ============================================================================
-- SQL D — VÁ NHẬN GAMEPASS/QUÀ QUA HỘP THƯ SAU ĐỢT 8 (idempotent)
-- Lỗi thật tái hiện trên Supabase bằng 2 acc test:
--   PATCH mailbox claimed=false->true -> 403 / 42501
--   "permission denied for table mailbox"
--   hint: GRANT UPDATE ON public.mailbox TO authenticated
-- Tức DB thật thiếu/thu hồi grant UPDATE (dù SQL B có grant), client cũ nuốt
-- lỗi thành "đã nhận rồi (hoặc chưa có quyền...)".
-- SQL này KHÔNG xóa thư/dữ liệu:
--   * gỡ mọi policy/trigger tự tạo trên riêng mailbox rồi dựng lại đúng 1 guard
--   * grant UPDATE chỉ 2 cột claimed/claimed_at + policy người nhận claim
--   * RPC claim_mailbox_gift nguyên tử: khóa thư, chống nhận trùng bằng
--     claimed false->true + transaction_history UNIQUE(user_id,idempotency_key),
--     kích hoạt gamepass/cộng item thẳng vào game_saves cùng transaction
--   * thư đã claim không nhận lại; gift gamepass trùng đang chờ bị chặn index
-- Chạy lại nhiều lần không lỗi.
-- ============================================================================

-- 1) Cột/bảng tương thích dữ liệu cũ
alter table public.mailbox add column if not exists claimed_at timestamptz;
alter table public.game_saves add column if not exists version bigint not null default 1;
alter table public.game_saves add column if not exists updated_at timestamptz not null default now();
create table if not exists public.transaction_history (
  id bigint generated always as identity primary key,
  user_id uuid not null, kind text not null, amount bigint not null default 0,
  idempotency_key text not null, detail jsonb,
  created_at timestamptz not null default now(),
  unique (user_id, idempotency_key)
);
create index if not exists mailbox_recipient_claimed_idx
  on public.mailbox (recipient_id, claimed, created_at desc);

-- Chặn 2 thư gamepass cùng gói đang chờ cho cùng người nhận (gift trùng).
-- Nếu dữ liệu cũ đã có trùng, bỏ qua index thay vì xóa thư; RPC claim vẫn
-- chống nhận trùng từng thư và gamepass kích hoạt true là idempotent.
do $$
begin
  begin
    create unique index if not exists mailbox_pending_gamepass_uidx
      on public.mailbox (recipient_id, (gift->>'pass'))
      where claimed = false and gift->>'type' = 'gamepass';
  exception when others then
    raise notice 'Bỏ qua mailbox_pending_gamepass_uidx: %', sqlerrm;
  end;
end;
$$;

-- 2) Gỡ mọi policy/trigger tự tạo trên mailbox (kể cả policy/trigger cũ lạ
--    như vụ chat sender_id), rồi dựng lại bộ chuẩn duy nhất.
do $$
declare r record;
begin
  for r in
    select policyname from pg_policies
    where schemaname = 'public' and tablename = 'mailbox'
  loop
    execute format('drop policy if exists %I on public.mailbox', r.policyname);
  end loop;
  for r in
    select t.tgname
    from pg_trigger t
    join pg_class c on c.oid = t.tgrelid
    join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'public' and c.relname = 'mailbox' and not t.tgisinternal
  loop
    execute format('drop trigger if exists %I on public.mailbox', r.tgname);
  end loop;
end;
$$;

-- 3) Guard: gửi thư giới hạn spam; update chỉ được claimed false->true
--    (admin vẫn không sửa gift/người nhận; muốn sửa thì gửi thư mới).
create or replace function public.guard_mailbox()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' then
    if (select count(*) from public.mailbox m
        where m.sender_id = new.sender_id
          and m.created_at > now() - interval '1 hour') >= 30 then
      raise exception 'Gửi thư quá nhanh: giới hạn 30 thư/giờ chống spam.';
    end if;
    if pg_column_size(new.gift) > 8192 then
      raise exception 'Quà trong thư quá lớn.';
    end if;
    new.claimed := false;
    new.claimed_at := null;
    new.created_at := coalesce(new.created_at, now());
    return new;
  end if;
  -- Bất biến nội dung/quà/người gửi/nhận/thời gian gửi
  new.sender_id := old.sender_id;
  new.sender_name := old.sender_name;
  new.recipient_id := old.recipient_id;
  new.recipient_name := old.recipient_name;
  new.title := old.title;
  new.content := old.content;
  new.gift := old.gift;
  new.created_at := old.created_at;
  if old.claimed then
    new.claimed := true;               -- đã nhận thì không mở lại được
    new.claimed_at := coalesce(old.claimed_at, now());
  elsif new.claimed then
    new.claimed_at := coalesce(new.claimed_at, now());
  else
    new.claimed_at := null;
  end if;
  return new;
end;
$$;
create trigger guard_mailbox_trg before insert or update on public.mailbox
  for each row execute function public.guard_mailbox();

-- 4) RLS + grant đúng đường (đây là chỗ DB thật đang thiếu UPDATE)
alter table public.mailbox enable row level security;
create policy "mailbox read own" on public.mailbox
  for select using (auth.uid() = recipient_id or auth.uid() = sender_id);
create policy "mailbox send" on public.mailbox
  for insert with check (auth.uid() = sender_id and claimed = false);
create policy "mailbox claim own" on public.mailbox
  for update using (auth.uid() = recipient_id and claimed = false)
  with check (auth.uid() = recipient_id and claimed = true);
revoke all on public.mailbox from anon;
revoke insert, update, delete on public.mailbox from authenticated;
grant select, insert on public.mailbox to authenticated;
grant update (claimed, claimed_at) on public.mailbox to authenticated;
grant usage, select on all sequences in schema public to authenticated;

alter table public.transaction_history enable row level security;
drop policy if exists "tx history own" on public.transaction_history;
create policy "tx history own" on public.transaction_history
  for select using (auth.uid() = user_id);
drop policy if exists "tx history insert own" on public.transaction_history;
create policy "tx history insert own" on public.transaction_history
  for insert with check (auth.uid() = user_id);
revoke all on public.transaction_history from anon;
grant select, insert on public.transaction_history to authenticated;

-- 5) RPC claim nguyên tử -------------------------------------------------------
-- Trả jsonb: {ok,status,mail_id,sender_name,gift,applied,save_data,version}
-- status: claimed | already_claimed | not_found | invalid_gift
-- gamepass/item/letter: applied=true (server đã áp vào game_saves).
-- command (admin gift mọi thứ): applied=false, client áp bằng applyGiftToState
-- sau khi đã tiền kiểm tra trên bản sao; thư đã khóa claimed chống trùng.
create or replace function public.claim_mailbox_gift(p_mail_id bigint)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_uid uuid := auth.uid();
  v_mail public.mailbox%rowtype;
  v_gift jsonb;
  v_type text;
  v_pass text;
  v_kind text;
  v_amount bigint;
  v_save jsonb;
  v_version bigint;
  v_applied boolean := false;
  v_tx_id bigint;
begin
  if v_uid is null then raise exception 'Chưa đăng nhập.'; end if;
  if exists (select 1 from public.profiles p
             where p.id = v_uid and p.is_banned and not p.is_admin) then
    raise exception 'Tài khoản đã bị khóa.';
  end if;

  select * into v_mail from public.mailbox m
   where m.id = p_mail_id and m.recipient_id = v_uid
   for update;
  if not found then
    return jsonb_build_object('ok', false, 'status', 'not_found', 'mail_id', p_mail_id);
  end if;
  if v_mail.claimed then
    return jsonb_build_object('ok', false, 'status', 'already_claimed',
      'mail_id', v_mail.id, 'sender_name', v_mail.sender_name, 'gift', v_mail.gift);
  end if;

  v_gift := coalesce(v_mail.gift, '{}'::jsonb);
  v_type := coalesce(v_gift->>'type', '');
  if v_type = 'gamepass' then
    v_pass := coalesce(v_gift->>'pass', '');
    if v_pass not in ('stones', 'exp', 'meditate') then
      return jsonb_build_object('ok', false, 'status', 'invalid_gift',
        'mail_id', v_mail.id, 'gift', v_gift);
    end if;
  elsif v_type = 'item' then
    v_kind := coalesce(v_gift->>'kind', '');
    v_amount := least(greatest(coalesce((v_gift->>'amount')::bigint, 0), 0), 9000000000000000);
    if v_kind not in ('stones', 'vpStones', 'hpPills', 'xpPills', 'breakPills')
       or v_amount <= 0 then
      return jsonb_build_object('ok', false, 'status', 'invalid_gift',
        'mail_id', v_mail.id, 'gift', v_gift);
    end if;
  elsif v_type not in ('letter', 'command') then
    return jsonb_build_object('ok', false, 'status', 'invalid_gift',
      'mail_id', v_mail.id, 'gift', v_gift);
  end if;

  -- Idempotency: khóa deterministic theo thư. Đã có khóa = quà đã áp ở
  -- transaction trước; chỉ đồng bộ claimed, tuyệt đối không áp lại.
  insert into public.transaction_history (user_id, kind, amount, idempotency_key, detail)
  values (v_uid, 'mail_claim', 0, 'mail-claim-' || v_mail.id::text,
          jsonb_build_object('mail_id', v_mail.id, 'gift', v_gift))
  on conflict (user_id, idempotency_key) do nothing
  returning id into v_tx_id;
  if v_tx_id is null then
    update public.mailbox set claimed = true, claimed_at = coalesce(claimed_at, now())
     where id = v_mail.id;
    return jsonb_build_object('ok', false, 'status', 'already_claimed',
      'mail_id', v_mail.id, 'sender_name', v_mail.sender_name, 'gift', v_gift);
  end if;

  if v_type in ('gamepass', 'item') then
    insert into public.game_saves (user_id, save_data, version, updated_at)
    values (v_uid, '{}'::jsonb, 1, now())
    on conflict (user_id) do nothing;
    select g.save_data::jsonb, g.version into v_save, v_version
      from public.game_saves g where g.user_id = v_uid for update;
    v_save := coalesce(v_save, '{}'::jsonb);
    if v_type = 'gamepass' then
      v_save := jsonb_set(v_save, '{gamepasses}',
        coalesce(v_save->'gamepasses', '{}'::jsonb)
        || jsonb_build_object('stones', coalesce((v_save->'gamepasses'->>'stones')::boolean, false),
                              'exp', coalesce((v_save->'gamepasses'->>'exp')::boolean, false),
                              'meditate', coalesce((v_save->'gamepasses'->>'meditate')::boolean, false))
        || jsonb_build_object(v_pass, true), true);
    else
      v_save := jsonb_set(v_save, array[v_kind],
        to_jsonb(least(coalesce((v_save->>v_kind)::bigint, 0) + v_amount,
                       9000000000000000)), true);
    end if;
    update public.game_saves
       set save_data = v_save, version = coalesce(version, 1) + 1, updated_at = now()
     where user_id = v_uid
     returning version into v_version;
    v_applied := true;
  elsif v_type = 'letter' then
    v_applied := true;
  end if;

  update public.mailbox set claimed = true, claimed_at = now()
   where id = v_mail.id and claimed = false;
  if not found then
    -- Không thể xảy ra vì đã khóa dòng ở trên; rollback toàn transaction.
    raise exception 'Thư quà này đã nhận rồi.';
  end if;

  return jsonb_build_object('ok', true, 'status', 'claimed',
    'mail_id', v_mail.id, 'sender_name', v_mail.sender_name, 'gift', v_gift,
    'applied', v_applied, 'save_data', v_save, 'version', v_version);
end;
$$;
revoke all on function public.claim_mailbox_gift(bigint) from public;
grant execute on function public.claim_mailbox_gift(bigint) to authenticated;

-- 6) Kiểm chứng: trigger/policy/grant/RPC phải hiện đúng bộ chuẩn
select t.tgname as trigger_name, p.proname as function_name
from pg_trigger t
join pg_class c on c.oid = t.tgrelid
join pg_namespace n on n.oid = c.relnamespace
join pg_proc p on p.oid = t.tgfoid
where n.nspname = 'public' and c.relname = 'mailbox' and not t.tgisinternal
order by t.tgname;

select policyname, cmd, roles, qual, with_check
from pg_policies
where schemaname = 'public' and tablename = 'mailbox'
order by policyname;

select grantee, privilege_type, column_name
from information_schema.column_privileges
where table_schema = 'public' and table_name = 'mailbox'
  and grantee = 'authenticated'
order by privilege_type, column_name;

select proname, pg_get_function_identity_arguments(oid) as args
from pg_proc
where pronamespace = 'public'::regnamespace and proname = 'claim_mailbox_gift';

-- ============================================================================
-- SQL E gộp cuối SQL B (code game server) để chạy lại B không mất code.
-- Bản tách riêng: sql/dot8-e-game-codes.sql
-- ============================================================================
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
