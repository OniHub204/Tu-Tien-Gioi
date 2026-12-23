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
