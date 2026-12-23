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
| Đăng ký / đăng nhập / phiên / đổi mật khẩu | Supabase Auth **email + mật khẩu** (tên ID + tên hiển thị giữ trong `profiles.username/display_name`; đăng nhập bằng **tên ID** (RPC `email_for_username`, cần SQL đăng nhập bằng Tên ID ở cuối file) hoặc email) |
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
  khác (chưa có bảng thư), xóa acc từ trong game (cần service_role — làm tay trong Supabase Dashboard);
  reset toàn bộ acc thường dùng RPC admin SQL G ở cuối file, mã 2FA trong game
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

## Đợt 7 (2026-12-22): Song Long · Né hoàn hảo · Boss giai đoạn 2 · NPC · Sự kiện · Chợ đen đêm · Cảnh giới phụ · Kiếm Phổ · Thử thách tuần · Xếp hạng tuần · Kho tông môn · Hồ sơ người chơi

Chiến đấu:

- **Chiêu 5 “Hắc Bạch Song Long”** (phím `5`, ô ☯️ trên hotbar 1 hàng, mở
  Lv500): hai rồng đen trắng quấn xoắn nhau lao từ trời xuống mục tiêu gần
  nhất, nổ diện rộng bán kính 240 (dame 6x công, giảm dần theo khoảng cách,
  choáng quái 1,1s/boss 0,5s), hồi chiêu 18s, tốn `90 + cảnh giới x 18` linh
  lực hiện trên ô. Cinematic ngắn ~1,25s, click/phím bỏ qua (vẫn nổ đủ dame),
  tôn trọng tắt cinematic trong Cài đặt, chế độ Tiết kiệm rút còn 0,65s và
  ít đoạn thân rồng hơn.
- **Né hoàn hảo**: khinh công Space đúng lúc đòn sắp trúng — vòng đỏ đập đất
  của boss còn ≤0,25s và đang đứng trong vòng, hoặc quái/boss cận chiến
  `atkCd` còn ≤0,25s trong tầm cắn — thì chậm thời gian ~1 giây thật
  (timeScale 0,35) + buff phản đòn x3 cho đòn kiếm kế tiếp (hết hạn 6s).
  Banner chữ + ô Space hiện `x3!`/hồi chiêu nội 6s chống spam.
- **Boss trấn map giai đoạn 2**: máu <30% kích hoạt 1 lần/lượt boss: banner,
  aura/mắt đỏ, đập đất nhanh hơn (5,6s → 3,4s), vòng đỏ lớn hơn (132 → 178),
  báo trước ngắn hơn (0,95s → 0,8s), thêm vòng đập kép quanh boss, dame đập
  đất/cận chiến +25%, chạy nhanh hơn (74 → 96), gọi đệ (cap tổng quái 40).

Thế giới:

- **NPC đi lại trong trại an toàn**: 3–4 NPC/map có tên + vai trò, đi chậm
  quanh trại, lại gần <175px hiện bong bóng thoại tu tiên 3,6s theo nhịp thưa
  14–22s/NPC. Đêm một số NPC về góc trại nghỉ (💤), còn lại đổi thoại đêm.
- **Sự kiện ngẫu nhiên** mỗi 4–7 phút khi đang chơi ngoài phó bản/tháp/xâm
  lăng: mưa linh thạch (20 hạt, Tiết kiệm 10 hạt, chạm nhặt trong 45s), yêu
  thú tinh anh vàng (máu/dame/thưởng cao, tên vàng, rơi ngọc), rương trời
  (chạm mở trong 60s: linh thạch + đan + ngọc, 35% trứng). Thông báo trong
  game + dòng hệ thống chat tổng: ghi lên `chat_messages` với tên
  “📢 Hệ thống” qua `api.systemChat`; backend lỗi thì vẫn hiện log local.
- **Ngày đêm + chợ đen đêm**: chu kỳ 8 phút hiện có. Ban đêm thương nhân
  thường giảm giá 20% (giá trên nút đã giảm) và **chợ đen đêm** (quầy tím
  phía tây trại, bấm T/nút khi lại gần) bán gói đan thượng phẩm, 4 loại ngọc,
  5 trứng linh thú (VP), trang bị phẩm cao bí ẩn (VP); giá linh thạch tăng
  theo map. Ban ngày chợ đóng, quầy + panel shop báo rõ còn bao lâu tới đêm.

Tiến trình lưu theo acc trong save:

- **Cảnh giới phụ** (🎮 Hoạt động → Cảnh giới phụ): Kiếm Ý/Đan Đạo/Trận Đạo
  mỗi hệ 10 tầng, tăng exp bằng hoạt động liên quan (diệt quái/boss bằng
  chiêu kiếm; luyện đan + dùng đan; đặt trận pháp) hoặc tiêu linh thạch lên
  tầng ngay. Buff thật: Kiếm Ý +2% dame kiếm/tầng, Đan Đạo +5% hiệu quả
  đan/tầng (hồi HP/linh khí + cơ hội luyện thêm viên), Trận Đạo +1% buff
  trận Sát Phạt + 2s thời gian trận/tầng.
- **Sưu tập Kiếm Phổ** (🎮 Hoạt động → Kiếm Phổ): 14 kiếm huyền thoại mở theo
  cột mốc boss/bí cảnh/tháp/PvP/đột phá/cốt truyện/chuyển sinh/Lv500, mỗi
  thanh mở +0,5% công kích. Chọn kiếm trưng bày, tab Động phủ hiện kiếm đã
  trưng.
- **Thử thách tuần** (🎮 Hoạt động → Tuần này): hạ boss không dùng đan trong
  trận boss, leo tháp tầng 10, diệt 300 quái, hạ 5 boss; reset thứ Hai,
  thưởng linh thạch + VP, nhận chống trùng, đủ 4 thử thách nhận danh hiệu
  tuần **Tuần Vương Tiên Giới** đeo 7 ngày. Điểm tuần: quái +1, boss +20,
  qua tầng tháp +2/tầng.

Online (cần SQL gộp đợt 7 dưới đây):

- **Bảng xếp hạng tuần** (tab Tuần này): đọc `profiles.weekly_points` +
  `weekly_week` (game tự đồng bộ khi lưu). **Quà cuối tuần qua mailbox**:
  sang tuần mới, mở game (hoặc mở tab Tuần này) hệ thống tự gửi 2 thư quà
  theo hạng tuần trước (hạng 1: 500.000◆ + 200 VP; 2–3: 300.000◆ + 120 VP;
  4–10: 150.000◆ + 60 VP; còn lại có điểm: 50.000◆ + 20 VP), chống gửi trùng
  bằng cờ `weekly.mailFor` trong save + kiểm tra thư đã có theo tuần. Giới
  hạn tin client: điểm tuần do client báo; người chơi khác đã đồng bộ sang
  tuần mới thì điểm tuần trước của họ không còn trên `profiles` nên hạng
  quà là tương đối, không chống gian lận.
- **Tông môn kho chung** (🎮 Hoạt động → Tông môn): bảng `guild_vault` gắn
  `guild_name` (tông môn vẫn local theo acc, ai cùng tên tông dùng chung
  kho). Gửi trang bị (không gửi món đang mặc)/đan x5 vào kho trừ túi, insert
  lỗi thì hoàn đồ ngay không mất; nhận ra bằng update điều kiện
  `status='stored' -> 'taken'` chống hai người nhận trùng. Chưa chạy SQL:
  game báo rõ cần chạy SQL gộp đợt 7 và không trừ đồ.
- **Xem hồ sơ người chơi khác**: bấm tên ở bảng xếp hạng tuần/đấu trường,
  nút 👤 Hồ sơ ở danh sách người chơi/bạn bè, bấm tên người gửi trong chat
  (tab Chat · Bạn). Hiện cấp, rank, danh hiệu, linh thú + cấp, thú cưỡi,
  điểm PvP, tông môn, điểm tuần từ `profiles`; game tự đồng bộ các cột mới
  (`title`, `pet_name`, `pet_level`, `mount_name`, `guild_name`,
  `weekly_points`, `weekly_week`) mỗi lần lưu. Thiếu cột/chưa đồng bộ hiện
  “chưa đồng bộ”, không bịa.

Hiệu năng: NPC 3–4/map, mưa linh thạch cap 20 hạt (Tiết kiệm 10), thân song
long cap đoạn (Tiết kiệm ít hơn), đệ boss cap tổng quái 40, cinematic chiêu
5 ngắn/bỏ qua được, không thêm widget luôn hiện mới, hotbar vẫn 1 hàng (thêm
ô chiêu 5). Giữ nguyên chibi nguyên mẫu, trang bị ẩn hình, kiếm/cánh đen
trắng, chat tổng góc trái dưới, max Lv3100 Tiên Giới Tông Môn Đại Lão, acc
`baoo` linh thạch thường vô hạn (đổi VP bị chặn), admin Full nộ không đầy
liên tục.

Chưa test tay đợt 7: gameplay thật trên máy Nguyễn (FPS/CPU), 2 acc kho tông
môn/hồ sơ/xếp hạng tuần, SQL chưa chạy trên Supabase thật. Phần tin client
giữ nguyên như mục giới hạn bảo mật ở trên (save/số dư/điểm tuần do client
báo).

### SQL gộp đợt 7 (chạy một lần)

Nguyễn chạy script này **một lần** trong Supabase Dashboard → SQL Editor
(script idempotent, chạy lại không lỗi). Script gộp cả mailbox,
announcements, market update, profiles admin update của các đợt trước nên
chạy script này là đủ, không cần chạy lại các đoạn SQL cũ ở trên.

```sql
-- ============================================================================
-- SQL GỘP ĐỢT 7 — Game Tu Tiên Giới 2D Pixel (bản online)
-- Chạy MỘT LẦN trong Supabase Dashboard -> SQL Editor. Script idempotent:
-- chạy lại nhiều lần không lỗi (if not exists + drop policy if exists).
-- Gộp: mailbox + announcements + market update + profiles admin update +
-- cột hồ sơ/điểm tuần trên profiles + bảng kho chung tông môn guild_vault.
-- Không chứa mật khẩu/secret key.
-- ============================================================================

-- 1) Hộp thư tặng quà toàn server + quà xếp hạng tuần (mailbox) --------------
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

-- 2) Thông báo admin toàn server (announcements) -----------------------------
create table if not exists public.announcements (
  id bigint generated always as identity primary key,
  content text not null check (char_length(content) <= 500),
  created_by text not null,
  created_at timestamptz not null default now()
);
alter table public.announcements enable row level security;
drop policy if exists "announcements read all" on public.announcements;
create policy "announcements read all" on public.announcements
  for select using (true);
drop policy if exists "announcements admin insert" on public.announcements;
create policy "announcements admin insert" on public.announcements
  for insert with check (exists (
    select 1 from public.profiles p
    where p.id = auth.uid() and p.is_admin
  ));
grant select on public.announcements to anon, authenticated;
grant insert on public.announcements to authenticated;

-- 3) Chợ giao dịch: hủy món của mình + người mua chốt món -------------------
drop policy if exists "market update own" on public.market_listings;
create policy "market update own" on public.market_listings
  for update using (auth.uid() = seller_id) with check (auth.uid() = seller_id);
drop policy if exists "market buy claim" on public.market_listings;
create policy "market buy claim" on public.market_listings
  for update using (status = 'active') with check (status in ('sold', 'cancelled'));

-- 4) Admin sửa hồ sơ acc khác (ban/gỡ ban, gift linh thạch/VP) -------------
drop policy if exists "profiles admin update" on public.profiles;
create policy "profiles admin update" on public.profiles
  for update using (exists (
    select 1 from public.profiles p
    where p.id = auth.uid() and p.is_admin
  )) with check (true);

-- 5) Cột hồ sơ người chơi + điểm tuần trên profiles (đợt 7) -----------------
-- Game tự đồng bộ các cột này mỗi lần lưu: danh hiệu, linh thú, thú cưỡi,
-- tông môn, điểm tuần + tuần (thứ Hai YYYY-MM-DD). Thiếu cột thì hồ sơ
-- hiện "chưa đồng bộ" và xếp hạng tuần chưa chạy.
alter table public.profiles add column if not exists title text;
alter table public.profiles add column if not exists pet_name text;
alter table public.profiles add column if not exists pet_level integer not null default 0;
alter table public.profiles add column if not exists mount_name text;
alter table public.profiles add column if not exists guild_name text;
alter table public.profiles add column if not exists weekly_points integer not null default 0;
alter table public.profiles add column if not exists weekly_week text;
alter table public.profiles add column if not exists updated_at timestamptz not null default now();

-- 6) Kho chung tông môn (guild_vault) ---------------------------------------
-- Tông môn bản online vẫn local theo acc; kho chung gắn theo guild_name
-- (tên tông). Ai cùng tên tông thì dùng chung kho — giới hạn tin client
-- của game bạn bè. Nhận đồ chống trùng bằng update điều kiện
-- status='stored' -> 'taken' trong game.
create table if not exists public.guild_vault (
  id bigint generated always as identity primary key,
  guild_name text not null,
  owner_id uuid,
  owner_name text,
  item jsonb not null,
  status text not null default 'stored',
  taken_by uuid,
  taken_at timestamptz,
  created_at timestamptz not null default now()
);
create index if not exists guild_vault_guild_status_idx
  on public.guild_vault (guild_name, status, created_at desc);
alter table public.guild_vault enable row level security;
drop policy if exists "guild vault read" on public.guild_vault;
create policy "guild vault read" on public.guild_vault
  for select using (auth.role() = 'authenticated');
drop policy if exists "guild vault deposit" on public.guild_vault;
create policy "guild vault deposit" on public.guild_vault
  for insert with check (auth.uid() = owner_id);
drop policy if exists "guild vault withdraw" on public.guild_vault;
create policy "guild vault withdraw" on public.guild_vault
  for update using (auth.role() = 'authenticated')
  with check (status in ('stored', 'taken'));
grant select, insert, update on public.guild_vault to authenticated;

-- 7) Quyền sequence cho các bảng identity ở trên -----------------------------
grant usage, select on all sequences in schema public to authenticated;
```

## Đợt polish icon + đồ họa (2026-12-23, bundle 8eb9d110465c)

- Toàn bộ icon UI chính thay bằng icon SVG vẽ gốc phong cách kiếm tiên hiệp
  đen-trắng âm dương (kiếm đen viền bạc, ngọc thái cực, tua kiếm): hotbar
  chiêu 1-5/J/4/Space/F/R/Q/K/E, HUD, nút nhân vật/túi đồ/Gamepass/Hoạt
  động/chụp ảnh/admin/cài đặt/đăng xuất, tiêu đề bảng, tab Hoạt động, phím
  tắt, chat tổng, bản đồ, vật phẩm/đan/trang bị/ngọc/skin/hào quang/linh
  thú/thú cưỡi/danh hiệu/thành tựu/Kiếm Phổ, minimap (đèn lồng thương nhân,
  dấu boss kiếm chéo), cổng khóa (ổ khóa vẽ tay), trang bị rơi (kiếm vẽ
  tay). Không còn emoji hệ thống ở UI chính; chữ thông báo/log giữ nguyên
  nội dung, bỏ emoji. Ký tự ◆ (linh thạch), ∞, ✓/✕ và chữ Phúc trên rương
  là ký tự chữ/currency, không phải emoji.
- Đồ họa: nền 5 map bake thêm chi tiết vào cache (vệt sáng, hoa/đá/sparkle,
  vết nứt dung nham Hỏa Diệm, vòng rune U Minh, mây Thiên Giới, viền vàng
  đường đá) không tốn FPS mỗi frame; aura cảnh giới/skin/ngự kiếm dùng glow
  sprite cache thay gradient mỗi frame, thêm hạt linh khí bay quanh người,
  vòng linh khí hai chiều dưới chân, bụi chân khi chạy, trần tàn ảnh khinh
  công. UI đồng bộ đen-trắng + vàng (hotbar, chat, bảng cửa sổ, scrollbar).
- Cảm giác chơi: phóng kiếm nhạy hơn (hồi 0,28s, kiếm bay nhanh hơn, tầm
  giữ nguyên), acc mới khởi đầu dễ thở hơn (5 Hồi Xuân, 2 Tụ Khí, 1 Phá
  Cảnh). Chibi nguyên mẫu giữ nguyên, trang bị ẩn hình, không đổi điều
  khiển/acc/admin/chat/hotbar/HUD gọn.
- Không có SQL mới, không tính năng cần bảng mới. Nguyễn chỉ cần Ctrl+F5
  một lần để lấy bundle mới (loader tự kiểm checksum, lỗi cache sẽ báo rõ).
  FPS trên máy thật chưa đo được từ môi trường build; máy yếu vẫn nên chọn
  Cài đặt → Hiệu năng: Tiết kiệm + giới hạn 30 FPS nếu thấy lag.

## Banner + tên mới VÔ CỰC TIÊN TÔNG (2026-12-23)

- Nguyễn chốt tên game **VÔ CỰC TIÊN TÔNG** + banner pixel đen-trắng-tím
  (kiếm khách, tông môn trên mây, rồng đen trắng, thái cực). Tên mới áp ở
  tiêu đề trang, màn chờ/đăng nhập, HUD, bản đồ, lịch sự kiện, hướng dẫn,
  danh hiệu/cốt truyện, thư chào mừng. Link/repo/slug cũ
  (`onihub204.github.io/Tu-Tien-Gioi/`, repo `OniHub204/Tu-Tien-Gioi`) giữ
  nguyên để không mất dữ liệu acc.
- Banner gốc 1156x662 PNG ~1,6MB nén **WebP q82 còn ~168KB** tại
  `src/assets/vo-cuc-tien-tong-banner.webp`. GitHub connector chỉ đẩy file
  text UTF-8 nên `bun build.mjs` bọc WebP vào
  `assets/vo-cuc-tien-tong-banner.svg` (~224KB text) — trình duyệt tải/hiện
  như ảnh thường. `node pack.mjs` kiểm tra banner tồn tại + cache-bust
  `?v=<version>` cho banner/css/config. Đẩy banner + bundle parts +
  app.css + PORTING.md trước, `index.html` sau cùng.
- Màn chờ tĩnh trong `index.html` hiện banner ngay khi tải bundle; màn đăng
  nhập banner nguyên vẹn một cột `object-contain` (không méo/cắt chữ), form
  cột riêng không che chữ trên banner, nút **Vào Game** rõ. Tông
  đen-trắng-tím làm chuẩn màu đăng nhập/theme/bảng cửa sổ/nút HUD; không đổi
  gameplay/icon kiếm/acc/admin/chat/hotbar.
- Không có SQL mới. Nguyễn chỉ cần Ctrl+F5 một lần.

## Vòng xoáy âm dương đen-trắng (2026-12-23, bundle 34ad6acb2844)

- Nguyễn gửi ảnh mẫu vòng xoáy đen-trắng thái cực và yêu cầu đổi vòng xoáy
  đột phá + các chiêu thức đang có màu thành mẫu đó. Triển khai vẽ canvas
  thuần (không thêm ảnh nặng): đĩa xoáy ngang nhiều lớp đen/trắng cuộn ngược
  chiều, lõi đen tuyền viền trắng, đá/mảnh vỡ bay quanh (cap 6 ở Tiết kiệm /
  9 Nhẹ / 14 thường, vòng xoáy 6/8/11 lớp), cột sáng trắng nối xuống vòng
  bát quái thái cực dưới chân (8 quẻ + thái cực xoay).
- Áp dụng: đột phá G + tự động đột phá AFK + Đại Khai Minh Giới J + Thiên
  Giới Khai Nhãn 4 + cinematic Vạn Kiếm Quy Tông 3 (bão thiên kiếp chung);
  phi thăng chuyển sinh có vòng xoáy CSS đen-trắng trên đầu + cột sáng trắng.
- Chiêu thức hết màu: chiêu 2 Lôi Long Môn (rồng/nổ/sét tím-xanh-vàng ->
  đen-trắng), chiêu 3 hào bát quái vàng -> trắng/đen + xích trắng/đen, combo
  1→2→3 vàng -> trắng/đen, trận pháp B (đỏ/xanh/tím -> bát quái thái cực
  đen-trắng, dấu tâm phân biệt Sát Phạt/Hồi Xuân/Trói), hợp thể V (màu linh
  thú -> trắng/đen, sừng đen, cánh hắc bạch giữ nguyên), ngự kiếm F + đánh
  thường + chiêu 1/5/J giữ kiếm âm dương, skin vệt kiếm/hào quang/cường hóa/
  hào quang cảnh giới/thiền/tàn ảnh khinh công -> thang đen-trắng. Mọi hạt
  hiệu ứng vẽ sang xám đen-trắng theo độ sáng (cache màu). Chiêu 4 chỉ còn
  tròng mắt đỏ là điểm nhấn nhỏ; sét/DIỆT SÁT/phủ màn hình đã đen-trắng.
- Giữ nguyên tên chiêu/cơ chế/dame/hồi chiêu, chibi nguyên mẫu, trang bị ẩn
  hình, icon kiếm SVG, banner/tên VÔ CỰC TIÊN TÔNG, chat tổng góc trái dưới,
  HUD gọn. Màu thế giới/map/quái/vòng cảnh báo boss/chữ dame giữ nguyên để
  đọc gameplay. Không SQL mới, không đổi Supabase.
- Nguyễn Ctrl+F5 một lần, test: đột phá G (hoặc AFK tự đột phá), chiêu
  1-2-3-4-5, J, combo 1→2→3, trận B, hợp thể V, ngự kiếm F. FPS máy thật
  của Nguyễn chưa đo được từ môi trường build; máy yếu chọn Tiết kiệm + 30 FPS.

## Đặt lại mật khẩu / Quên mật khẩu (2026-12-23, bundle 2b8e2f3dc59e)

- Supabase Auth Site URL = `https://tutiengioi.vercel.app`, redirect URLs
  gồm `https://tutiengioi.vercel.app/**` và
  `https://onihub204.github.io/Tu-Tien-Gioi/**`.
- Mở game từ link recovery trong Gmail (hash `type=recovery`): game bắt
  tham số hash ngay khi tải (trước khi supabase-js xóa hash), **không** tự
  vào game bằng session recovery, hiện form **Đặt mật khẩu mới** (mật khẩu
  mới ≥6 ký tự + xác nhận + nút Lưu mật khẩu mới) ngay màn đầu. Lưu dùng
  session từ `detectSessionInUrl: true`, chưa có thì tự parse token trong
  hash + `setSession` dự phòng, rồi `auth.updateUser({password})`. Thành
  công: xóa hash khỏi URL, đăng xuất session recovery, về Đăng nhập →
  Email điền sẵn email + thông báo thành công. Link hết hạn/đã dùng
  (`otp_expired`): báo tiếng Việt + hướng dẫn xin link mới, kèm ô email +
  nút gửi link mới ngay trong form.
- Nút **Quên mật khẩu?** ở Đăng nhập → Email (dùng email đang nhập):
  `resetPasswordForEmail(email, {redirectTo: 'https://tutiengioi.vercel.app/'})`,
  báo kiểm tra Gmail/Spam, link hạn 60 phút, khóa nút 30 giây sau khi gửi
  (10 giây nếu lỗi) chống bấm spam.
- Lỗi Auth dịch tiếng Việt: `User already registered` (kể cả trường hợp
  Supabase trả user `identities` rỗng) → “Email này đã có tài khoản rồi.
  Hãy chuyển sang Đăng nhập → Email, hoặc bấm Quên mật khẩu nếu không nhớ
  mật khẩu.” + tự chuyển tab Đăng nhập Email điền sẵn email; thêm dịch
  Invalid login credentials / Email not confirmed / rate limit / mật khẩu
  yếu / trùng mật khẩu cũ / link hết hạn.
- Không SQL mới, không đổi cơ chế acc/dữ liệu. Nguyễn Ctrl+F5 một lần rồi
  bấm link recovery **mới nhất** trong Gmail, hoặc dùng Quên mật khẩu
  trong game để xin link mới.

## Đăng nhập bằng Tên ID (2026-12-23)

Nguyễn chốt đăng nhập bằng **Tên ID** (vd `admin`) + mật khẩu, không bắt nhớ
email. Client: tab Đăng nhập → **Tên ID** là mặc định (bỏ chữ "online chưa
hỗ trợ"), gọi RPC `email_for_username` lấy email của đúng acc rồi
`signInWithPassword`; sai ID/mật khẩu báo chung chung "Tên ID hoặc mật khẩu
chưa đúng", không hiện email. Đăng nhập Email vẫn giữ; đăng ký mới tạo
`profiles.username` như cũ nên đăng nhập ID được ngay.

### SQL đăng nhập bằng Tên ID (chạy một lần)

Chạy **một lần** trong Supabase Dashboard → SQL Editor (idempotent, chạy lại
không lỗi). Chưa chạy SQL này thì đăng nhập Tên ID online chưa hoạt động
(game báo rõ, đăng nhập Email vẫn dùng được):

```sql
create or replace function public.email_for_username(p_username text)
returns text
language sql
security definer
set search_path = public, auth
stable
as $$
  select u.email
  from public.profiles p
  join auth.users u on u.id = p.id
  where lower(p.username) = lower(btrim(p_username))
  limit 1;
$$;

revoke all on function public.email_for_username(text) from public;
grant execute on function public.email_for_username(text) to anon, authenticated;
```

Lưu ý: RPC chỉ trả email khi tên ID khớp (không phân biệt hoa/thường),
không mở bảng `auth.users`, không thêm cột email public vào `profiles`.
Đánh đổi đã biết: ai biết đúng tên ID có thể tra ra email gắn với ID đó qua
RPC này — chấp nhận cho game bạn bè để đăng nhập bằng ID tiện như Nguyễn yêu
cầu; mật khẩu vẫn do Supabase Auth kiểm tra.

## Đợt 8 (2026-12-23): An toàn dữ liệu · Xã hội · Bí cảnh seed · Thiên kiếp · Đại hội/Chiến trường · Thiên Đạo

> Thứ tự áp dụng bắt buộc: **(1) SQL A backup + restore thử match=true →
> (2) SQL B → (3) Ctrl+F5 chơi thử**. Code Đợt 8 đã đẩy live trước khi SQL
> chạy vẫn an toàn: mọi hệ mới fallback trong save/local, báo rõ chờ SQL,
> không trừ đồ (xem 8.2/8.3). Chưa chạy SQL A/B thì **chưa** coi phần
> database/RPC là hoàn thành — mới là SQL đã soạn + client đã sẵn sàng.
> File SQL tách riêng để copy: `sql/dot8-a-backup.sql`, `sql/dot8-b.sql`
> (nội dung nguyên văn cũng nằm trong mục này).

### 8.1 Kiểm kê kiến trúc / database / lỗ hổng / kế hoạch backup (đọc trước)

Kiến trúc hiện trạng: client tĩnh (Vercel `tutiengioi.vercel.app` + GitHub
Pages, cùng repo `OniHub204/Tu-Tien-Gioi`) + Supabase Auth/RLS/RPC bằng
publishable key. Không có server riêng/Edge Function/service_role trong
client. Gameplay/save vẫn **tin client** ở mức độ nhất định (save_data do
trình duyệt gửi); Đợt 8 siết bằng trigger cap tăng bất thường + RPC nguyên
tử + idempotency, nhưng chống gian lận tuyệt đối vẫn cần server authoritative
(Edge Function/service_role) — xem giới hạn cuối mục.

Bảng dữ liệu người chơi hiện có (đã chạy thật tới đợt 7 + `email_for_username`):
`profiles`, `game_saves`, `market_listings`, `chat_messages`, `mailbox`,
`announcements`, `guild_vault`, `world_boss`. RPC hiện có:
`email_for_username` (đăng nhập Tên ID; đánh đổi đã biết: biết tên ID thì tra
được email gắn với ID, mật khẩu vẫn do Auth kiểm).

Lỗ hổng/rủi ro trước Đợt 8:

| # | Lỗ hổng | Mức | Đợt 8 xử lý |
|---|---|---|---|
| 1 | `market buy claim` policy cho mọi acc đổi trạng thái món active (kể cả hủy món người khác); người bán không nhận tiền | Cao | SQL B bỏ policy rộng, mua bằng RPC `claim_market_listing` nguyên tử + trả 95% giá cho người bán qua mailbox |
| 2 | `world_boss` chỉ đọc, dame/máu chung local, không chống ghi dame giả | Cao | RPC `world_boss_hit` cap 20M/lần + cooldown 2s + `world_boss_contributions` |
| 3 | Save/số dư/điểm tuần tin client, sửa save tự tăng tiền/cấp | Cao | Trigger `guard_game_saves`/`guard_profiles` clamp tăng bất thường (admin/baoo vô hạn không cắt linh thạch thường); vẫn còn tin client trong hạn mức |
| 4 | `mailbox` người nhận sửa được `gift` trước khi claim (policy chỉ check recipient) | Cao | Trigger `guard_mailbox` đóng băng gift/nội dung/người gửi-nhận, chỉ đổi `claimed` |
| 5 | `guild_vault` update rộng cho authenticated, chưa có guild_id/owner chặt | Trung | Policy withdraw chỉ stored->taken đúng `taken_by`; thêm `guild_id` slug + giữ fallback `guild_name` cho dữ liệu cũ; đọc kho vẫn theo tên tông vì tông môn local chưa verify thành viên phía server |
| 6 | Chat không rate-limit phía server, lọc từ xấu chỉ ở client, giả tên hệ thống được | Trung | Trigger `guard_chat` 20 tin/phút + lọc server; tên "📢 Hệ thống" vẫn giả được (sự kiện client ghi) — giới hạn còn lại |
| 7 | Giao dịch quan trọng chưa idempotency (mua chợ/rương/vòng quay/thưởng) bấm trùng/retry áp 2 lần | Trung | `transaction_history` UNIQUE(user_id, idempotency_key) + client gắn khóa; claim thư/chợ/boss dùng update điều kiện/RPC nguyên tử |
| 8 | Lưu 2 máy/tab ghi đè âm thầm mất tiến trình | Trung | `game_saves.version` + RPC `save_game_state` trả conflict, client cảnh báo ghi đè trước khi lưu đè |
| 9 | Admin ban/gift/broadcast không có nhật ký; không khôi phục nhân vật | Trung | `admin_logs` + RPC `admin_restore_character` chỉ admin từ backup SQL A |
| 10 | `profiles` đọc/sửa rộng, tự bật is_admin nếu policy sót | Cao | RLS rà soát mục 8.2 + trigger đóng băng is_admin/is_banned/unlimited/username với non-admin |

Kế hoạch backup: SQL A tạo `backup_YYYYMMDD_*` cho đủ 8 bảng
(`create table if not exists as select`, idempotent theo ngày, RLS khóa khỏi
API), **restore thử** vào `backup_restore_test_*`, đếm dòng + checksum
`md5(string_agg(khóa::text))` so khớp backup/restore (kỳ vọng `match=true`
hết). Chỉ khi match mới chạy SQL B. Backup không tự động theo lịch — muốn
backup định kỳ cần Supabase scheduled backup/PITR (gói trả phí) hoặc chạy
lại SQL A đổi ngày.

### 8.2 An toàn dữ liệu / RLS / RPC / idempotency (SQL B + client)

Audit RLS sau SQL B (policy từng bảng):

| Bảng | SELECT | INSERT | UPDATE | DELETE |
|---|---|---|---|---|
| profiles | authenticated | own, is_admin/is_banned=false | own (trigger đóng băng quyền) / admin | — |
| game_saves | own | own | own (trigger cap) | — |
| market_listings | authenticated | own seller, active, price>0 | seller hủy món active của mình; mua qua RPC | — |
| chat_messages | authenticated | own, ≤240 ký tự, trigger rate-limit/lọc | — | — |
| mailbox | sender/recipient | sender, claimed=false, trigger 30 thư/giờ | recipient chỉ đổi claimed (trigger đóng băng còn lại) | — |
| announcements | mọi người (anon+auth) | admin | admin | admin |
| guild_vault | authenticated | owner, stored | stored->taken đúng taken_by | — |
| world_boss | authenticated | — (RPC definer) | — (RPC definer) | — |
| admin_logs | admin | admin | — | — |
| transaction_history | own/admin | own, UNIQUE chống trùng | — | — |
| pvp_history | own/admin | own | — | — |
| tournament_entries | authenticated | own, points 0-30 | — | — |
| battlefield_scores | authenticated | own | own (RPC cộng điểm là chính) | — |
| world_boss_contributions | authenticated | — (RPC definer) | — (RPC definer) | — |
| parties | authenticated | leader | leader/thành viên (trigger cap điểm + cooldown) | leader |
| party_members | authenticated | own (trigger cap 5/đội) | — | own/đội trưởng |

RPC/trigger SQL B: `is_admin`, `save_game_state` (version/xung đột),
`claim_market_listing` (nguyên tử + trả tiền người bán 95%),
`world_boss_hit` (cap dame/cooldown/máu chung), `battlefield_add_points`
(cap/cooldown), `admin_restore_character` (chỉ admin, từ backup),
trigger `guard_profiles`/`guard_game_saves` (clamp linh thạch/VP/cấp/điểm
tuần/đại hội/chiến trường/tông môn mùa/Thiên Đạo Ấn; admin + baoo
`unlimited_stones` không cắt linh thạch thường, VP vẫn cắt cho baoo;
bootstrap save/hồ sơ cũ nới để không mất tiến trình), `guard_mailbox`,
`guard_chat`, `guard_parties`, `guard_party_members`.

Idempotency client+server: chợ mua (RPC + khóa `market-buy-<id>-<user>`),
treo bán/đổi VP/mở Rương Secret/vòng quay/đại hội/boss chiến trường/thư tín
(khóa theo lượt, retry cùng khóa không áp 2 lần), mua gamepass (khóa
deterministic theo acc+gamepass), nhận thư (update `claimed=false->true`
điều kiện), nhận thưởng boss thế giới (khóa theo slot), thưởng tuần
(cờ `weekly.mailFor` + kiểm tra thư đã có), PvP (khóa theo trận từ client).
SQL B chưa chạy: khóa idempotency fallback danh sách local theo acc,
chợ/boss fallback đường cũ, không trừ đồ khi lỗi.

Giới hạn cần Edge Function/service_role (chưa làm, nói rõ): xóa acc/reset
toàn bộ acc từ trong game, chống gian lận tuyệt đối (server tính dame/kinh
tế), realtime thấy nhau (tổ đội/chiến trường/PvP trực tiếp), gửi email thật,
backup tự động theo lịch, verify thành viên tông môn phía server (tông môn
vẫn local theo acc), escrow chợ giữ tiền trước khi giao (hiện chốt món
nguyên tử + trả tiền người bán qua thư trong cùng RPC).

### 8.3 Xã hội (Hoạt động → Thư · Nổi bật / Tổ đội)

- **Thư tín người chơi**: gửi thư chữ qua `mailbox` (gift `type=letter`,
  lọc từ xấu, tối đa 500 ký tự), người nhận đọc ở Hộp thư Chat · Bạn.
- **Thành tích tông môn theo mùa**: điểm mùa tông môn cộng từ đại hội/chiến
  trường (`profiles.guild_season_points`), bảng xếp hạng theo tông.
- **Lịch sử PvP**: `pvp_history` (đấu trường + đại hội), fallback lịch sử
  trong save khi SQL B chưa chạy.
- **Thống kê boss thế giới**: tổng dame/lượt ghi/lần nhận thưởng cá nhân
  trong save + bảng góp dame toàn server từ `world_boss_contributions`.
- **Tổ đội/tìm đội**: `parties`/`party_members` tối đa 5, buff +2%/thành
  viên thêm (tối đa +8%, 2 giờ), điểm chung tổ đội; **không realtime**.
  SQL B chưa chạy: tổ đội local solo, buff vẫn nhận, báo rõ, không trừ đồ.
- **Người chơi nổi bật toàn giới**: điểm từ cấp/PvP/điểm tuần/Thiên Đạo Ấn
  trên `profiles`.

### 8.4 Bí Cảnh Ngẫu Nhiên theo seed (Hoạt động → Bí cảnh ngẫu nhiên)

7 tầng, seed quyết định chủ đề/quái/bẫy/phụ tố/thưởng từng tầng + boss tầng
cuối (cùng seed = cùng bí cảnh, chia sẻ seed được; trống = seed theo ngày).
Bản đồ tầng hiện rõ trước khi vào. Bẫy trừ % HP khi qua tầng (không giết).
Cap 12 quái/tầng + hạt theo `DOT8_CAPS` cho máy yếu. Lv10+, vào mọi lúc.
Kỷ lục/số lần qua hết lưu trong save `dot8.randDungeon`.

### 8.5 Thiên Kiếp Đột Phá mốc cảnh giới lớn

Đột phá vào Kim Đan/Hóa Thần/Hợp Thể/Độ Kiếp/Huyền Tiên/Đại La/Tiên Tôn/
Thiên Đạo và mốc Thiên Đạo tầng 25/50/75/100 thành Thiên Kiếp nhiều giai
đoạn (3-9) sét đen-trắng + vòng xoáy âm dương (dùng lại hiệu ứng vòng xoáy
hiện có, kéo dài theo số giai đoạn, AFK vẫn rút ngắn). **Thất bại không mất
cấp/cảnh giới** — chỉ mất một phần linh khí + khí huyết như đột phá thường.
Thống kê độ kiếp lưu `dot8.tribulation`.

### 8.6 Đại Hội Tiên Môn + Tiên Giới Chiến Trường

- **Đại hội**: định kỳ ngày 1-7 và 15-21 mỗi tháng, 5 bảng theo cấp/cảnh
  giới (Tân Thủ/Trung Cấp/Cao Thủ/Tiên Nhân/Thiên Đạo), đấu bản sao cùng
  bảng, thắng +30/thua +8 điểm, danh hiệu mùa mốc 60/120/200/300 điểm.
- **Chiến trường**: mỗi tuần xếp đội Hắc Long Quân/Bạch Long Quân, đánh boss
  chiến trường góp điểm đội qua `battlefield_scores`/RPC, thưởng mốc tuần
  100/300/600 điểm chống trùng. **Không realtime liên server** — chỉ tranh
  điểm/boss qua dữ liệu server, hai đội không thấy nhau trực tiếp.

### 8.7 Thiên Đạo endgame sau Lv3100 (Hoạt động → Thiên Đạo)

Thiên Đạo Ấn 12 cấp (Ấn XP từ Thiên Đạo Boss/đại hội/chiến trường), 6 Thần
Thông mở theo cấp ấn (mua bằng VP, buff công vĩnh viễn), bảng cảnh giới
Thiên Đạo riêng (đồng bộ `profiles.tiendao_seal/tiendao_realm`), Thiên Đạo
Boss Hắc Bạch Thái Cực Ma Thần ở đấu trường phía đông, danh hiệu độc quyền
Hắc Bạch Thái Cực Chí Tôn (ấn 12 + hạ boss), hiệu ứng vòng xoáy đen-trắng
cấp cao nhất. Lưu trong save `dot8.tiendao` + cột profiles SQL B.

Hiệu năng: không thêm widget luôn hiện, panel Hoạt động vẫn 4 nhóm + tìm
kiếm (thêm 6 mục: Bí cảnh ngẫu nhiên/Đại hội/Chiến trường/Thiên Đạo ở Chiến
đấu, Tổ đội/Thư · Nổi bật ở Xã hội), cap quái bí cảnh seed, hạt bẫy/qua
tầng, dame boss ghi server cap. Giữ nguyên chibi, trang bị ẩn, kiếm âm
dương, chat khung vuông góc trái dưới, hotbar 1 hàng, max Lv3100.

Chưa kiểm chứng thật Đợt 8: SQL A/B **chưa chạy** trên Supabase thật (LEVI
chạy qua dashboard: A trước, xem match=true, rồi B), nên RPC/trigger/bảng
mới chưa test thật; gameplay/FPS trên máy Nguyễn chưa đo; tổ đội/đại hội/
chiến trường 2 acc chưa test tay. Mock test logic thuần + fixture save cũ
đã chạy ở môi trường build (không phải máy Nguyễn).

### SQL A — Backup + restore thử (chạy TRƯỚC, nguyên văn)

```sql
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
```

### SQL B — Đợt 8 (chạy SAU SQL A match=true, nguyên văn)

```sql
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
```



### SQL C — Vá chat thế giới sau Đợt 8 (chạy một lần qua đám mây)

Nguyên nhân đã tái hiện bằng acc test trên Supabase thật: insert
`chat_messages` trả `400 / 42703 / column c.sender_id does not exist`.
Bảng chat dùng `user_id`, nên database đang có trigger/function chat cũ/sai
tham chiếu `sender_id` không nằm trong SQL B. Client cũ còn nuốt lỗi và xóa
ô nhập nên người chơi chỉ thấy tin biến mất; client mới hiện lỗi, giữ tin
đang gõ, chỉ đếm rate-limit khi server lưu thật và kiểm tra dòng insert trả về.

LEVI chạy nguyên văn file `sql/dot8-c-fix-chat.sql` trong Supabase SQL Editor
(project tu-tien-gioi). SQL idempotent, không xóa tin/dữ liệu, gỡ trigger tự
tạo trên riêng `chat_messages`, tạo lại `guard_chat_message_trg` (20 tin/phút
theo `user_id`, lọc từ xấu, tối đa 240 ký tự), dựng lại RLS/grant và in danh
sách trigger/policy để kiểm chứng. Sau khi chạy: Ctrl+F5, gửi `dot 8 test`,
tải lại trang — tin phải hiện và còn trong lịch sử.

```sql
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
```

## Nhạc theme VÔ CỰC TIÊN TÔNG (2026-12-23)

Nguyễn gửi theme WAV 120s/11MB. Bản online nén Opus 64kbps
(`assets/vo-cuc-tien-tong-theme.ogg.txt`, giải mã ~1,28MB) + MP3 96kbps dự
phòng (`assets/vo-cuc-tien-tong-theme.mp3.txt`, ~1,40MB), crossfade 3s
đầu-cuối nên loop 117s mượt, bọc base64 trong `.txt` để đẩy qua GitHub
connector (chỉ nhận text). Client chỉ tải lười sau tương tác đầu tiên
(click/phím/chạm) ở màn đăng nhập + trong game, fade-in, loop; theme đang
phát thì nhạc ngũ cung từng map nhường, theme tắt/lỗi mới chạy dự phòng.
Cài đặt → Nhạc nền: bật/tắt + âm lượng riêng, nhớ lựa chọn localStorage
(`tu-tien-music-on`, `tu-tien-music-volume`); nút Nhạc theme ở màn đăng
nhập. Chế độ Tiết kiệm không tự tải nhạc, người chơi tự bật trong Cài đặt
mới tải. Tab ẩn tự tạm dừng. Không SQL mới.

### SQL D — Vá nhận gamepass/quà qua hộp thư sau Đợt 8 (chạy một lần qua đám mây)

Nguyên nhân đã tái hiện bằng 2 acc test trên Supabase thật: acc nhận PATCH
`mailbox claimed=false->true` trả `403 / 42501 / permission denied for table
mailbox` (hint grant UPDATE cho authenticated). DB thật thiếu/thu hồi grant
UPDATE dù SQL B có grant; client cũ nuốt lỗi thành "đã nhận rồi (hoặc chưa có
quyền...)". Acc testlevi8042 có 2 thư gamepass x2 exp + x2 thiền chưa claim,
thiếu thư x2 linh thạch, cả 3 gói chưa kích hoạt.

LEVI chạy nguyên văn file `sql/dot8-d-fix-gamepass-mail.sql` trong Supabase
SQL Editor (project tu-tien-gioi). SQL idempotent, không xóa thư/dữ liệu: gỡ
mọi policy/trigger tự tạo trên riêng `mailbox`, dựng lại `guard_mailbox_trg`
(chỉ claimed false->true, nội dung/quà bất biến, đã claim không mở lại),
grant UPDATE chỉ cột `claimed/claimed_at`, và RPC `claim_mailbox_gift`
nguyên tử (khóa thư + transaction_history khóa `mail-claim-<id>` chống trùng,
kích hoạt gamepass/cộng item thẳng vào `game_saves` cùng transaction; thư
command client tiền kiểm tra rồi mới claim). Client mới ưu tiên RPC, fallback
update cũ hiện lỗi thật. SQL D cũng đã gộp cuối `sql/dot8-b.sql`.

Sau khi chạy SQL D: Ctrl+F5, acc testlevi8042 mở Hộp thư nhận 2 thư x2 exp +
x2 thiền (Shop Gamepass phải hiện đã sở hữu, nhận lại báo đã nhận rồi), rồi
admin gift lại gói còn thiếu bằng Shop Gamepass → tặng cho testlevi8042 gói
**x2 linh thạch** (hoặc lệnh `/gift(testlevi8042) gamepass linh thach`), acc
test nhận thư thứ ba. Thư cũ không hỏng, không cần gift lại 2 gói đã có thư.

```sql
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

```

### SQL E — Code game trên Supabase server + seed CODETEST (chạy một lần qua đám mây)

Lỗi thật: admin tạo `CODETEST` trên máy mình, acc test máy khác nhập báo code
không đúng vì code cũ lưu localStorage theo máy tạo; VP acc test 0 nên chưa
mua được gamepass 1.000.000 VP/gói.

LEVI chạy nguyên văn file `sql/dot8-e-game-codes.sql` trong Supabase SQL
Editor (project tu-tien-gioi). SQL idempotent, không xóa dữ liệu: bảng
`game_codes` + `game_code_redemptions` (UNIQUE code+user chống nhận trùng),
RLS chỉ admin đọc/ghi trực tiếp (người chơi không lộ danh sách code), RPC
`redeem_game_code` nguyên tử (khóa code, kiểm bật/hạn/lượt, ghi redemption +
transaction_history, cộng thưởng thẳng `game_saves`), RPC admin
list/create/toggle. Seed `CODETEST` = **3.000.000 VP**, 1000 lượt, bật, không
hết hạn — đủ mua 3 gamepass x2; chạy lại không reset lượt đã nhận. Client mới
ưu tiên RPC server, fallback code local cũ khi chưa chạy SQL E; form hạn
ngày của admin đã chuyển thành `expires_at` thật. SQL E cũng gộp cuối SQL B.

Sau khi chạy SQL E: Ctrl+F5, acc testlevi8042 vào Cài đặt nhập `CODETEST`
(phải +3.000.000 VP, nhập lại báo đã nhập rồi), mua lần lượt 3 gamepass
x2 linh thạch / x2 exp / x2 ngồi thiền trong Shop Gamepass.

```sql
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

```

## SQL F — Bảng giao dịch toàn server cho admin + đồng bộ code local cũ
- Admin mở bảng admin: code tạo local cũ tự đồng bộ lên server qua
  admin_create_game_code; tạo code mới nhập mọi máy ngay (SQL E).
- Bảng giao dịch toàn server trong admin: tìm acc/loại/mã, lọc loại +
  thời gian, phân trang 20/trang. RPC admin_list_transactions (chỉ admin)
  gộp transaction_history + mailbox + market_listings + code redemptions:
  chạy `sql/dot8-f-admin-transactions.sql`. Chưa chạy SQL F thì admin vẫn
  xem được transaction_history trực tiếp (RLS is_admin), game báo rõ.

## SQL G — Reset toàn bộ acc thường từ bảng admin
- Bảng admin → **Reset toàn bộ acc thường về Lv1** → gõ `RESET`.
- RPC `admin_reset_all_accounts(p_confirm, p_idempotency_key)` security
  definer, chỉ `profiles.is_admin`; acc thường bị chặn phía server.
- Trước reset tự snapshot `profiles/game_saves/market_listings/mailbox`
  vào `reset_snapshot_<YYYYMMDDHH24MISS>_<6 ký tự>_*`, khóa khỏi API.
- Acc thường về save mới Lv1 + hồ sơ Lv1; thư quà chưa nhận và món chợ
  đang treo bị hủy để không khôi phục tiến trình cũ. Acc admin giữ nguyên.
  Lịch sử giao dịch/code đã nhập giữ làm audit/chống nhập lại.
- Chống gọi trùng: client tạo idempotency key khi mở hộp xác nhận, retry
  cùng key trả kết quả cũ; `admin_reset_runs` + advisory lock phía server.
  Ghi `admin_logs` action `reset_all_accounts`.
- Chạy `sql/dot8-g-admin-reset.sql` trong Supabase SQL Editor. Chưa chạy
  SQL G thì game báo rõ cần chạy SQL, không đụng dữ liệu.
