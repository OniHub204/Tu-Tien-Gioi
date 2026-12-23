# VÔ CỰC TIÊN TÔNG — bản online

**VÔ CỰC TIÊN TÔNG** — game nhập vai tu tiên 2D pixel đen-trắng-tím (kiếm khách, tông môn trên mây, rồng đen trắng) chơi trên PC (WASD + chuột): đánh yêu thú,
tu luyện, đột phá 20 cảnh giới + 100 tầng Thiên Đạo tới **Tiên Giới Tông Môn
Đại Lão Lv3100**, chiêu thức cinematic, linh thú, thú cưỡi, tông môn, chợ
giao dịch, chat thế giới, boss thế giới, PvP.

- Chơi tại: https://onihub204.github.io/Tu-Tien-Gioi/
- Đăng ký bằng tên ID + email + mật khẩu, đăng nhập bằng **email**.
- Tiến trình lưu trên Supabase theo tài khoản.
- Chi tiết kỹ thuật, việc chủ game cần làm trên Supabase (tắt Confirm email,
  bật `is_admin`, SQL policy cho chợ/admin) và giới hạn hiện tại: xem
  [PORTING.md](PORTING.md).

Đợt 8: an toàn dữ liệu (backup/restore thử, RLS/RPC/idempotency — chạy SQL A
rồi SQL B trong PORTING.md), thư tín/tổ đội/người chơi nổi bật, Bí Cảnh
Ngẫu Nhiên theo seed, Thiên Kiếp mốc cảnh giới, Đại Hội Tiên Môn, Tiên Giới
Chiến Trường, Thiên Đạo endgame sau Lv3100.
