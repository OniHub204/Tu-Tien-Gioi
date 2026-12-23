-- ============================================================================
-- SQL C — VÁ CHAT THẾ GIỚI SAU ĐỢT 8 (chạy một lần, idempotent)
-- Lỗi thật đã tái hiện bằng acc test trên Supabase:
--   insert chat_messages -> 400 / 42703
--   "column c.sender_id does not exist"
-- Nghĩa là database đang có trigger/function chat cũ hoặc sai (tham chiếu
-- sender_id) không nằm trong sql/dot8-b.sql; bảng chat_messages dùng user_id.
-- SQL này KHÔNG xóa tin nhắn/dữ liệu. Nó gỡ mọi trigger người dùng tự tạo
-- trên riêng chat_messages, rồi tạo lại đúng một guard:
--   * rate-limit 20 tin/phút/người (đếm theo user_id + created_at)
--   * lọc từ xấu phía server thành ***
--   * cắt nội dung 240 ký tự, chặn tin trống, tự điền created_at/username
-- Chạy lại nhiều lần không lỗi. Sau khi chạy, gửi thử "dot 8 test" trong game,
-- tải lại trang: tin phải còn trong lịch sử.
-- ============================================================================

-- 1) Cột/default tương thích dữ liệu cũ (không backfill phá, không xóa dòng)
alter table public.chat_messages add column if not exists user_id uuid;
alter table public.chat_messages add column if not exists username text;
alter table public.chat_messages add column if not exists content text;
alter table public.chat_messages add column if not exists created_at timestamptz;
alter table public.chat_messages alter column created_at set default now();
update public.chat_messages set created_at = now() where created_at is null;
create index if not exists chat_messages_user_created_idx
  on public.chat_messages (user_id, created_at desc);
create index if not exists chat_messages_created_idx
  on public.chat_messages (created_at desc);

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

-- 4) RLS + grant đúng một đường: đã đăng nhập đọc lịch sử, gửi tin của mình
alter table public.chat_messages enable row level security;
drop policy if exists "chat read" on public.chat_messages;
drop policy if exists "chat select authenticated" on public.chat_messages;
create policy "chat select authenticated" on public.chat_messages
  for select using (auth.role() = 'authenticated');
drop policy if exists "chat insert own" on public.chat_messages;
create policy "chat insert own" on public.chat_messages
  for insert with check (
    auth.uid() = user_id
    and char_length(content) between 1 and 240
  );
grant select, insert on public.chat_messages to authenticated;
revoke all on public.chat_messages from anon;
grant usage, select on all sequences in schema public to authenticated;

-- 5) Kiểm chứng sau khi chạy (kết quả phải chỉ còn guard_chat_message_trg)
select
  t.tgname as trigger_name,
  p.proname as function_name,
  pg_get_triggerdef(t.oid) as trigger_def
from pg_trigger t
join pg_class c on c.oid = t.tgrelid
join pg_namespace n on n.oid = c.relnamespace
join pg_proc p on p.oid = t.tgfoid
where n.nspname = 'public'
  and c.relname = 'chat_messages'
  and not t.tgisinternal
order by t.tgname;

select policyname, cmd, roles, qual, with_check
from pg_policies
where schemaname = 'public' and tablename = 'chat_messages'
order by policyname;
