# Port Game Tu Tiên Giới 2D Pixel lên GitHub Pages + Supabase

Bản online tĩnh xuất từ bản Muse (giữ nguyên gameplay/đồ họa/chiêu thức, cánh
hợp thể đen trắng phím V, 100 cấp đột phá Thiên Đạo tới Tiên Giới Tông Môn
Đại Lão Lv3100, tự động đột phá khi AFK, gift thú cưỡi). Bản Muse vẫn chạy
như cũ, không đổi gameplay cho người chơi hiện tại (chỉ thêm 2 tính năng
Nguyễn yêu cầu áp dụng cả hai bản: **tự động đột phá khi AFK** và **gift
thú cưỡi**).

- Link chơi: https://onihub204.github.io/Tu-Tien-Gioi/ (repo `OniHub204/Tu-Tien-Gioi`, branch `main`, thư mục root)
- Backend: Supabase `https://iylgkqbqwavfoggvbxcz.supabase.co`, chỉ dùng
  **publishable key** trong `config.js`. Không có secret key / database
  password / mật khẩu hay mã 2FA admin cũ trong bất kỳ file nào ở đây.

## Cấu trúc thư mục (đẩy nguyên thư mục này lên repo, trừ `node_modules/`)

| File | Vai trò |
|---|---|
| `index.html` | Trang game tĩnh, nạp supabase-js từ CDN + `config.js` + bundle |
| `config.js` | URL + publishable key Supabase |
| `assets/app.js`, `assets/app.css` | Bundle game đã build (React + toàn bộ gameplay) |
| `assets/hero-chibi-*.png`, `assets/fusion-wings-*.png` | Nhân vật chibi + cánh hợp thể đen trắng |
| `src/App.tsx` | Source game (copy từ bản Muse, chỉ sửa màn đăng nhập/help cho bản online) |
| `src/api.ts` | **Adapter Supabase** thay lớp server Muse (đủ 70 action client gọi) |
| `src/main.tsx`, `src/onescreen.tsx`, `src/theme.css` | Khung chạy tĩnh |
| `build.mjs` | Build lại bundle: `bun build.mjs` (cần react/react-dom/tailwindcss/bun-plugin-tailwind trong `node_modules`) |

## ⚠️ Việc Nguyễn cần làm trên Supabase (quan trọng)

### 1. Tắt xác nhận email (khuyên làm, nếu không người chơi phải bấm link trong hộp thư)

Hiện tại `mailer_autoconfirm = false`: đăng ký xong Supabase gửi email xác
nhận, chưa xác nhận thì chưa đăng nhập được. Game đã báo rõ điều này, nhưng
trải nghiệm mượt nhất là tắt:

Supabase Dashboard → **Authentication → Sign In / Providers → Email** →
tắt **Confirm email** → Save.

### 2. Bật admin cho acc của Nguyễn

1. Mở link game, **Đăng ký** acc bằng email của Nguyễn (tên ID tùy chọn).
2. Supabase Dashboard → **Table Editor → `profiles`** → tìm dòng acc vừa tạo
   → cột **`is_admin`** đổi thành `true` → Save.
3. Đăng nhập lại trong game: acc thành admin (Lv3100 Tiên Giới Tông Môn Đại
   Lão, linh thạch/VP vô hạn ∞, Full nộ, bảng admin 🛡️). Ô "mã truy cập"
   trong bảng admin bản online **không cần mã thật** — quyền lấy từ
   `is_admin`, gõ gì cũng được. Không có mật khẩu/2FA admin hardcode.

### 3. SQL bổ sung policy (chạy 1 lần trong SQL Editor) — mở khóa chợ + admin sửa acc khác

RLS hiện tại chỉ có: profiles đọc tất cả + sửa của mình, game_saves của mình,
market đọc + treo bán, chat đọc + gửi, world_boss đọc. Thiếu policy update
nên **mua/hủy chợ, ban/gift linh thạch cho acc khác** đang bị chặn (game báo
rõ, không trừ tiền/mất đồ). Chạy đoạn này là mở:

```sql
-- Chợ: người bán hủy món của mình; người mua chốt món active -> sold
create policy "market update own" on public.market_listings
  for update using (auth.uid() = seller_id) with check (auth.uid() = seller_id);
create policy "market buy claim" on public.market_listings
  for update using (status = 'active') with check (status in ('sold','cancelled'));

-- Admin (profiles.is_admin) sửa hồ sơ acc khác: ban/gỡ ban, gift linh thạch/VP
create policy "profiles admin update" on public.profiles
  for update using (exists (select 1 from public.profiles p where p.id = auth.uid() and p.is_admin))
  with check (true);
```

Lưu ý: policy "market buy claim" cho phép mọi acc đã đăng nhập đổi trạng
thái món đang bán (kể cả hủy món người khác) — chấp nhận được cho game bạn
bè; muốn chặt hơn cần RPC/Edge Function kiểm tra giao dịch phía server.

## Tính năng port thật lên Supabase

| Tính năng | Bảng / cơ chế |
|---|---|
| Đăng ký / đăng nhập / phiên / đổi mật khẩu | Supabase Auth **email + mật khẩu** (tên ID + tên hiển thị giữ trong `profiles.username/display_name`; đăng nhập bằng email, chưa hỗ trợ đăng nhập bằng tên ID) |
| Lưu/đọc tiến trình | `game_saves.save_data` theo `user_id` (tự lưu như bản Muse) |
| Hồ sơ công khai | `profiles`: `level`, `rank_name`, `linh_thach`, `linh_thach_vp`, `pvp_points` đồng bộ mỗi lần lưu |
| Bảng xếp hạng / đối thủ PvP / tháp | Đọc `profiles` (chỉ số đối thủ suy từ level; thắng/thua + tầng tháp của người khác chưa có cột nên hiện 0) |
| Chợ giao dịch | `market_listings` (`item` jsonb chứa món/đan + người bán, `price`, `status`) — treo bán/đọc thật ngay; mua/hủy cần SQL policy ở mục 3 |
| Chat thế giới | `chat_messages` (`user_id`, `username` = tên hiển thị, `content`), 50 tin gần nhất; danh sách người chơi từ `profiles`, online ≈ cập nhật trong 5 phút |
| Boss thế giới | Đọc `world_boss` (hp/max_hp/ends_at nếu có dòng) + lịch :00/:30, 12 phút, 120M HP như bản Muse |
| Admin xem acc / ban / gift | `profiles` + `is_admin`/`is_banned` (ban/gift acc khác cần SQL mục 3) |
| Đổi tên hiển thị | `profiles.display_name` |

## Tính năng chạy local theo acc (localStorage gắn user id) hoặc trên save state

Chưa có bảng Supabase tương ứng nên chạy trên máy người chơi, **không crash**,
thao tác vẫn thật với acc của mình (trừ ghi chú):

- **Trên save state đã lưu ở `game_saves`** (đồng bộ theo acc qua mọi máy):
  đổi VP, mua gamepass, mở Rương Secret (1%/pity 50), điểm danh, nhiệm vụ
  ngày, thành tựu, đồ giám, vòng quay thiên mệnh, skin/hào quang, quà lễ
  Noel/Tết, phi thăng chuyển sinh, battle pass, PvP mùa giải + thưởng cuối
  mùa, kết quả đấu trường, reset nhân vật.
- **Local theo acc/máy**: tông môn + tông môn chiến (tự lập tông, đóng góp,
  đổi đan; chưa gia nhập tông người khác), động phủ (6 ô trồng, lò), kết bạn
  (ghi nhận lời mời local), chặn người chơi (ẩn chat), sư đồ/kết hôn (ghi
  nhận lời mời local, chưa đồng bộ 2 acc), code game (admin tạo + nhập trên
  cùng máy), thư hệ thống + quà tân thủ 1.000◆, thông báo admin (hiện trên
  máy admin), báo cáo lỗi (admin xem cùng máy), dame/claim boss thế giới
  (máu boss chung chưa trừ thật vì RLS world_boss chỉ cho đọc).
- **Chưa làm được, game báo rõ và không trừ đồ**: tặng quà/gamepass cho acc
  khác (chưa có bảng thư), xóa acc / reset toàn bộ acc từ trong game (cần
  service_role — làm tay trong Supabase Dashboard), mã 2FA trong game
  (Supabase Auth quản lý bảo mật; bật MFA trong Dashboard nếu muốn).

Giới hạn bảo mật cần biết: bản online **tin client** về số dư/tiến trình
(save state do trình duyệt gửi lên `game_saves`, RLS chỉ chặn sửa save người
khác). Người chơi rành kỹ thuật có thể tự sửa save của chính mình. Bản Muse
có server giữ số dư chặt hơn. Muốn chống gian lận thật cần RPC/Edge Function
kiểm tra kinh tế phía server — việc của đợt sau nếu game đông người.

## Tính năng mới áp dụng cả hai bản

### ⚡ Tự động đột phá khi AFK (mặc định BẬT)

Đang tự đánh treo máy (🤖/phím H) mà đủ linh khí thì tự độ kiếp luôn, kể cả
100 tầng Thiên Đạo tới Tiên Giới Tông Môn Đại Lão. Thiên kiếp rút ngắn còn
~1,15 giây để không kẹt cinematic, đột phá xong tự tìm quái đánh tiếp; xịt
thì chờ 15 giây mới thử lại (tránh đốt đan/máu khi linh khí thừa). **Không**
tự phi thăng chuyển sinh. Công tắc **"⚡ Tự đột phá khi AFK"** nằm trong hộp
"🧲 Nhặt đồ · treo máy (QoL)" (túi đồ E → phần QoL), lưu theo acc
(`save.qol.autoBreakthrough`).

### 🐉 Gift thú cưỡi (admin)

Cú pháp trong bảng admin 🛡️ → chọn acc → 🎁 Gift (có nút mẫu sẵn):

- `/gift(tenacc) thú cưỡi Thanh Long` — tặng 1 con (gõ tên trần
  `/gift(tenacc) Thanh Long` hoặc không dấu cũng được)
- `/gift(tenacc) tất cả thú cưỡi` — tặng đủ 6 con một lệnh
- 6 con: 🐴 Linh Mã · 🐯 Bạch Hổ · 🦄 Hỏa Kỳ Lân · 🦢 Băng Phượng ·
  🐉 Thanh Long · ⚫ Hắc Bạch Kỳ Lân
- Đã có con đó rồi thì báo rõ, không trùng; tặng tất cả khi đã đủ 6 cũng báo
  rõ. Nhận xong bấm **R** cưỡi ngay (chưa chọn thú cưỡi thì tự chọn con vừa
  tặng), đổi con trong 🎮 Hoạt động → Thú cưỡi.
- Bản online: gift thú cưỡi cho **chính acc admin** chạy ngay trên save;
  gift cho acc khác cần bảng thư/RPC (hiện chỉ gift linh thạch/VP qua
  `profiles` sau khi chạy SQL mục 3). Bản Muse gift cho mọi acc đầy đủ.

## Kiểm chứng đã làm

- Supabase thật: `profiles`/`market_listings`/`chat_messages`/`world_boss`
  đọc được bằng publishable key (đang trống), Auth health OK,
  `mailer_autoconfirm=false` (xem mục 1). Cột từng bảng đã dò khớp schema
  adapter dùng.
- Adapter chạy với Supabase giả lập trong bộ nhớ: đăng ký, lưu/đọc save,
  đồng bộ profiles, treo chợ, hủy chợ bị RLS chặn báo đúng, chat, đấu
  trường, boss thế giới, tông môn local, bảng admin, gift Thanh Long / trùng
  / tất cả 6 con / đủ 6 / tên lạ — tất cả đúng.
- Bundle tĩnh build thành công (~856KB JS + 66KB CSS + 2 ảnh), serve tĩnh
  trả 200 cho index/app.js/app.css/config.js. Không có secret key/mật khẩu
  admin trong file xuất (đã quét).
- Chưa test tay trên link GitHub Pages thật (cần đẩy thư mục này lên repo) và
  chưa đăng ký acc thật trên Supabase (tránh tạo acc rác + email xác nhận
  đang bật) — Nguyễn đăng ký acc đầu tiên rồi bật `is_admin` theo mục 2.

### HUD gọn + hiệu năng (theo ảnh Nguyễn gửi, máy chạy 16 FPS chế độ Nhẹ)

- HUD trên thu gọn: thanh HP/linh lực/linh khí/nộ mỏng hơn (h-2.5) và ngắn
  hơn (khối trái tối đa 460px), dòng trạng thái + nhiệm vụ gộp một dòng chữ
  10px, nút góc phải nhỏ lại (28px), bỏ banner "NỘ ĐẦY" nổi trùng lặp (chỉ
  còn thanh nộ trên HUD báo kèm phím J/4). Vẫn đủ HP, linh lực, nộ, cấp/rank,
  linh thạch/VP, FPS.
- Hiệu năng: bỏ transition thanh HUD; màn đen trắng khi đủ nộ không dùng
  backdrop-filter toàn màn khi FPS < 32 / chế độ Nhẹ / Tiết kiệm (thủ phạm
  tụt FPS trên GPU yếu); chế độ Tự động hạ độ phân giải render theo FPS thật
  (xuống tới 55%) chứ không chỉ theo frameMs; Tiết kiệm render 65%; HUD cập
  nhật 3 lần/giây. Máy yếu nên chọn ⚙️ Cài đặt → Hiệu năng: **Tiết kiệm** +
  giới hạn 30 FPS.

## Chat tổng + Thông báo toàn server (announcements)

- **Khung CHAT TỔNG** luôn hiện góc trái dưới màn hình game (thu gọn/mở
  được, badge tin mới khi thu gọn, không che hotbar): **Enter** mở ô nhập,
  Enter nữa gửi; hiện tên + Lv/rank người gửi (👑 nếu admin), tin hệ thống
  boss thế giới/đột phá/thông báo admin; poll `chat_messages` mỗi 5 giây;
  lọc từ xấu thành `***` khi gửi và khi hiển thị; người bị chặn bị ẩn chat.
- **Thông báo admin toàn server**: admin đăng trong bảng admin → insert vào
  bảng `public.announcements`; mọi người chơi poll 15 giây thấy banner +
  dòng hệ thống trong chat tổng. Bảng chưa tồn tại game không crash, báo rõ
  cần chạy SQL dưới đây (thông báo tạm hiện trên máy admin).

### SQL tạo bảng announcements (chạy 1 lần trong Supabase SQL Editor)

```sql
create table if not exists public.announcements (
  id bigint generated always as identity primary key,
  content text not null check (char_length(content) <= 500),
  created_by text not null,
  created_at timestamptz not null default now()
);
alter table public.announcements enable row level security;
create policy "announcements read all" on public.announcements
  for select using (true);
create policy "announcements admin insert" on public.announcements
  for insert with check (exists (
    select 1 from public.profiles p
    where p.id = auth.uid() and p.is_admin
  ));
grant select on public.announcements to anon, authenticated;
grant insert on public.announcements to authenticated;
grant usage, select on all sequences in schema public to anon, authenticated;
```

## Đóng gói bundle (tránh lỗi atob do cache)

Sau `bun build.mjs` chạy `node pack.mjs`: bundle được gzip + base64, cắt
thành các phần `assets/app.<version>.part<i>.txt` (version = hash nội dung,
tên file đổi mỗi bản nên trình duyệt không trộn phần cũ/mới), `index.html`
loader kiểm tra HTTP ok + độ dài từng phần + ký tự base64 + checksum
SHA-256, lỗi thì tự thử lại 1 lần bỏ cache và báo rõ phần nào hỏng kèm nút
tải lại. Đẩy các phần mới lên repo **trước**, `index.html` sau cùng.

## Hộp thư tặng quà toàn server (mailbox)

- Bảng `public.mailbox`: `id, sender_id, sender_name, recipient_id, recipient_name, title, content, gift jsonb, claimed boolean, created_at`.
- Người chơi tặng quà (linh thạch/đan) trong 🎮 Hoạt động → Chat · Bạn → 🎁 Tặng quà qua thư: trừ đồ người gửi, insert thư; lỗi insert thì hoàn đồ, không mất quà.
- Admin `/gift(tenacc) ...` cho acc khác gửi thư quà mọi thứ (linh thạch/VP/exp/đan/bộ trang bị/gamepass/thú cưỡi/pet Hắc Bạch Long/trứng/cấp/rank) — người nhận mở 📬 Hộp thư bấm Nhận quà mới áp vào save.
- Tặng gamepass acc khác: trừ 1.000.000 VP người tặng, gửi thư gamepass, người nhận nhận thư là kích hoạt.
- Chống nhận trùng: nhận quà update `claimed=true` với điều kiện `claimed=false` + đúng `recipient_id`; áp quà lỗi thì hoàn `claimed=false`.
- Bảng chưa tồn tại/chưa grant: game không crash, hộp thư báo rõ cần chạy SQL dưới đây, gửi quà không trừ đồ.

SQL tạo bảng (chạy trong Supabase → SQL Editor):

```sql
create table if not exists public.mailbox (
  id bigint generated always as identity primary key,
  sender_id uuid,
  sender_name text,
  recipient_id uuid not null,
  recipient_name text,
  title text,
  content text,
  gift jsonb,
  claimed boolean not null default false,
  created_at timestamptz not null default now()
);
alter table public.mailbox enable row level security;
drop policy if exists "mailbox read own" on public.mailbox;
create policy "mailbox read own" on public.mailbox
  for select using (auth.uid() = recipient_id or auth.uid() = sender_id);
drop policy if exists "mailbox send" on public.mailbox;
create policy "mailbox send" on public.mailbox
  for insert with check (auth.uid() = sender_id);
drop policy if exists "mailbox claim own" on public.mailbox;
create policy "mailbox claim own" on public.mailbox
  for update using (auth.uid() = recipient_id) with check (auth.uid() = recipient_id);
grant select, insert, update on public.mailbox to authenticated;
grant usage, select on all sequences in schema public to authenticated;
```
