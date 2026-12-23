-- ============================================================================
-- SQL A — BACKUP TRƯỚC ĐỢT 8 (chạy TRƯỚC SQL B, trong Supabase SQL Editor)
-- Ngày trong tên bảng: 20261223. Nếu chạy ngày khác, thay TOÀN BỘ 20261223
-- bằng ngày chạy YYYYMMDD (cả ở phần restore thử + kiểm chứng bên dưới).
-- Idempotent theo ngày: chạy lại cùng ngày KHÔNG ghi đè backup đã tạo
-- (create table if not exists as select). Muốn backup mới cùng ngày thì
-- đổi ngày/suffix thủ công sau khi đã kiểm chứng backup cũ.
-- KHÔNG chứa secret key/mật khẩu. Backup chứa save người chơi nên đã bật
-- RLS + thu hồi quyền anon/authenticated: chỉ Dashboard/service_role đọc.
-- ============================================================================

create table if not exists public.backup_20261223_profiles        as select * from public.profiles;
create table if not exists public.backup_20261223_game_saves      as select * from public.game_saves;
create table if not exists public.backup_20261223_market_listings as select * from public.market_listings;
create table if not exists public.backup_20261223_chat_messages   as select * from public.chat_messages;
create table if not exists public.backup_20261223_mailbox         as select * from public.mailbox;
create table if not exists public.backup_20261223_announcements   as select * from public.announcements;
create table if not exists public.backup_20261223_guild_vault     as select * from public.guild_vault;
create table if not exists public.backup_20261223_world_boss      as select * from public.world_boss;

-- Khóa backup khỏi API công khai (RLS bật, không policy = chỉ service_role/Dashboard)
alter table public.backup_20261223_profiles        enable row level security;
alter table public.backup_20261223_game_saves      enable row level security;
alter table public.backup_20261223_market_listings enable row level security;
alter table public.backup_20261223_chat_messages   enable row level security;
alter table public.backup_20261223_mailbox         enable row level security;
alter table public.backup_20261223_announcements   enable row level security;
alter table public.backup_20261223_guild_vault     enable row level security;
alter table public.backup_20261223_world_boss      enable row level security;
revoke all on public.backup_20261223_profiles, public.backup_20261223_game_saves,
  public.backup_20261223_market_listings, public.backup_20261223_chat_messages,
  public.backup_20261223_mailbox, public.backup_20261223_announcements,
  public.backup_20261223_guild_vault, public.backup_20261223_world_boss
  from anon, authenticated;

-- ----------------------------------------------------------------------------
-- RESTORE THỬ: khôi phục backup vào bảng test riêng (KHÔNG đụng bảng gốc),
-- rồi đếm dòng + checksum md5 của khóa chính để so khớp gốc/backup/test.
-- Kết quả kỳ vọng ở query cuối: mọi dòng match = true.
-- Lưu ý: nếu game đang có người chơi ghi dữ liệu trong lúc chạy, bảng gốc có
-- thể lệch backup ở chat/save mới nhất — khi đó backup vs test vẫn phải khớp
-- nhau tuyệt đối; gốc lệch nhẹ là bình thường, chạy lại lúc vắng người để so.
-- ----------------------------------------------------------------------------
drop table if exists public.backup_restore_test_profiles;
drop table if exists public.backup_restore_test_game_saves;
drop table if exists public.backup_restore_test_market_listings;
drop table if exists public.backup_restore_test_chat_messages;
drop table if exists public.backup_restore_test_mailbox;
drop table if exists public.backup_restore_test_announcements;
drop table if exists public.backup_restore_test_guild_vault;
drop table if exists public.backup_restore_test_world_boss;

create table public.backup_restore_test_profiles        as select * from public.backup_20261223_profiles;
create table public.backup_restore_test_game_saves      as select * from public.backup_20261223_game_saves;
create table public.backup_restore_test_market_listings as select * from public.backup_20261223_market_listings;
create table public.backup_restore_test_chat_messages   as select * from public.backup_20261223_chat_messages;
create table public.backup_restore_test_mailbox         as select * from public.backup_20261223_mailbox;
create table public.backup_restore_test_announcements   as select * from public.backup_20261223_announcements;
create table public.backup_restore_test_guild_vault     as select * from public.backup_20261223_guild_vault;
create table public.backup_restore_test_world_boss      as select * from public.backup_20261223_world_boss;

alter table public.backup_restore_test_profiles        enable row level security;
alter table public.backup_restore_test_game_saves      enable row level security;
alter table public.backup_restore_test_market_listings enable row level security;
alter table public.backup_restore_test_chat_messages   enable row level security;
alter table public.backup_restore_test_mailbox         enable row level security;
alter table public.backup_restore_test_announcements   enable row level security;
alter table public.backup_restore_test_guild_vault     enable row level security;
alter table public.backup_restore_test_world_boss      enable row level security;
revoke all on public.backup_restore_test_profiles, public.backup_restore_test_game_saves,
  public.backup_restore_test_market_listings, public.backup_restore_test_chat_messages,
  public.backup_restore_test_mailbox, public.backup_restore_test_announcements,
  public.backup_restore_test_guild_vault, public.backup_restore_test_world_boss
  from anon, authenticated;

-- KIỂM CHỨNG (query cuối — xem kết quả này): count + checksum từng bảng.
-- checksum = md5(string_agg(khóa::text, ',' order by khóa::text)).
select 'profiles' as bang,
  (select count(*) from public.profiles) as goc_rows,
  (select count(*) from public.backup_20261223_profiles) as backup_rows,
  (select count(*) from public.backup_restore_test_profiles) as restore_rows,
  (select md5(coalesce(string_agg(id::text, ',' order by id::text), '')) from public.backup_20261223_profiles) as backup_checksum,
  (select md5(coalesce(string_agg(id::text, ',' order by id::text), '')) from public.backup_restore_test_profiles) as restore_checksum,
  ((select count(*) from public.backup_20261223_profiles) = (select count(*) from public.backup_restore_test_profiles)
   and (select md5(coalesce(string_agg(id::text, ',' order by id::text), '')) from public.backup_20261223_profiles)
     = (select md5(coalesce(string_agg(id::text, ',' order by id::text), '')) from public.backup_restore_test_profiles)) as match
union all select 'game_saves',
  (select count(*) from public.game_saves),
  (select count(*) from public.backup_20261223_game_saves),
  (select count(*) from public.backup_restore_test_game_saves),
  (select md5(coalesce(string_agg(user_id::text, ',' order by user_id::text), '')) from public.backup_20261223_game_saves),
  (select md5(coalesce(string_agg(user_id::text, ',' order by user_id::text), '')) from public.backup_restore_test_game_saves),
  ((select count(*) from public.backup_20261223_game_saves) = (select count(*) from public.backup_restore_test_game_saves)
   and (select md5(coalesce(string_agg(user_id::text, ',' order by user_id::text), '')) from public.backup_20261223_game_saves)
     = (select md5(coalesce(string_agg(user_id::text, ',' order by user_id::text), '')) from public.backup_restore_test_game_saves))
union all select 'market_listings',
  (select count(*) from public.market_listings),
  (select count(*) from public.backup_20261223_market_listings),
  (select count(*) from public.backup_restore_test_market_listings),
  (select md5(coalesce(string_agg(id::text, ',' order by id::text), '')) from public.backup_20261223_market_listings),
  (select md5(coalesce(string_agg(id::text, ',' order by id::text), '')) from public.backup_restore_test_market_listings),
  ((select count(*) from public.backup_20261223_market_listings) = (select count(*) from public.backup_restore_test_market_listings)
   and (select md5(coalesce(string_agg(id::text, ',' order by id::text), '')) from public.backup_20261223_market_listings)
     = (select md5(coalesce(string_agg(id::text, ',' order by id::text), '')) from public.backup_restore_test_market_listings))
union all select 'chat_messages',
  (select count(*) from public.chat_messages),
  (select count(*) from public.backup_20261223_chat_messages),
  (select count(*) from public.backup_restore_test_chat_messages),
  (select md5(coalesce(string_agg(id::text, ',' order by id::text), '')) from public.backup_20261223_chat_messages),
  (select md5(coalesce(string_agg(id::text, ',' order by id::text), '')) from public.backup_restore_test_chat_messages),
  ((select count(*) from public.backup_20261223_chat_messages) = (select count(*) from public.backup_restore_test_chat_messages)
   and (select md5(coalesce(string_agg(id::text, ',' order by id::text), '')) from public.backup_20261223_chat_messages)
     = (select md5(coalesce(string_agg(id::text, ',' order by id::text), '')) from public.backup_restore_test_chat_messages))
union all select 'mailbox',
  (select count(*) from public.mailbox),
  (select count(*) from public.backup_20261223_mailbox),
  (select count(*) from public.backup_restore_test_mailbox),
  (select md5(coalesce(string_agg(id::text, ',' order by id::text), '')) from public.backup_20261223_mailbox),
  (select md5(coalesce(string_agg(id::text, ',' order by id::text), '')) from public.backup_restore_test_mailbox),
  ((select count(*) from public.backup_20261223_mailbox) = (select count(*) from public.backup_restore_test_mailbox)
   and (select md5(coalesce(string_agg(id::text, ',' order by id::text), '')) from public.backup_20261223_mailbox)
     = (select md5(coalesce(string_agg(id::text, ',' order by id::text), '')) from public.backup_restore_test_mailbox))
union all select 'announcements',
  (select count(*) from public.announcements),
  (select count(*) from public.backup_20261223_announcements),
  (select count(*) from public.backup_restore_test_announcements),
  (select md5(coalesce(string_agg(id::text, ',' order by id::text), '')) from public.backup_20261223_announcements),
  (select md5(coalesce(string_agg(id::text, ',' order by id::text), '')) from public.backup_restore_test_announcements),
  ((select count(*) from public.backup_20261223_announcements) = (select count(*) from public.backup_restore_test_announcements)
   and (select md5(coalesce(string_agg(id::text, ',' order by id::text), '')) from public.backup_20261223_announcements)
     = (select md5(coalesce(string_agg(id::text, ',' order by id::text), '')) from public.backup_restore_test_announcements))
union all select 'guild_vault',
  (select count(*) from public.guild_vault),
  (select count(*) from public.backup_20261223_guild_vault),
  (select count(*) from public.backup_restore_test_guild_vault),
  (select md5(coalesce(string_agg(id::text, ',' order by id::text), '')) from public.backup_20261223_guild_vault),
  (select md5(coalesce(string_agg(id::text, ',' order by id::text), '')) from public.backup_restore_test_guild_vault),
  ((select count(*) from public.backup_20261223_guild_vault) = (select count(*) from public.backup_restore_test_guild_vault)
   and (select md5(coalesce(string_agg(id::text, ',' order by id::text), '')) from public.backup_20261223_guild_vault)
     = (select md5(coalesce(string_agg(id::text, ',' order by id::text), '')) from public.backup_restore_test_guild_vault))
union all select 'world_boss',
  (select count(*) from public.world_boss),
  (select count(*) from public.backup_20261223_world_boss),
  (select count(*) from public.backup_restore_test_world_boss),
  (select md5(coalesce(string_agg(id::text, ',' order by id::text), '')) from public.backup_20261223_world_boss),
  (select md5(coalesce(string_agg(id::text, ',' order by id::text), '')) from public.backup_restore_test_world_boss),
  ((select count(*) from public.backup_20261223_world_boss) = (select count(*) from public.backup_restore_test_world_boss)
   and (select md5(coalesce(string_agg(id::text, ',' order by id::text), '')) from public.backup_20261223_world_boss)
     = (select md5(coalesce(string_agg(id::text, ',' order by id::text), '')) from public.backup_restore_test_world_boss));

-- Sau khi match = true hết, có thể dọn bảng test (bỏ comment 8 dòng dưới):
-- drop table if exists public.backup_restore_test_profiles;
-- drop table if exists public.backup_restore_test_game_saves;
-- drop table if exists public.backup_restore_test_market_listings;
-- drop table if exists public.backup_restore_test_chat_messages;
-- drop table if exists public.backup_restore_test_mailbox;
-- drop table if exists public.backup_restore_test_announcements;
-- drop table if exists public.backup_restore_test_guild_vault;
-- drop table if exists public.backup_restore_test_world_boss;
