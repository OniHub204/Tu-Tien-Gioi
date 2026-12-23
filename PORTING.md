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
