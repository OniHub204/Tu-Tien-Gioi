// Đóng gói assets/app.js thành các phần base64(gzip) có tên theo version
// (hash nội dung) + ghi loader bền vào index.html.
// Tên file theo version tránh cache trình duyệt trộn phần cũ/mới gây lỗi atob.
// Chạy: node pack.mjs   (sau bun build.mjs)
import { existsSync, readFileSync, writeFileSync, readdirSync, unlinkSync } from "node:fs";
import { gzipSync } from "node:zlib";
import { createHash } from "node:crypto";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
const appJs = readFileSync(join(here, "assets", "app.js"));
// Banner phải có trong assets/ trước khi đóng gói (build.mjs sinh từ WebP nén)
const bannerPath = join(here, "assets", "vo-cuc-tien-tong-banner.svg");
if (!existsSync(bannerPath) || !readFileSync(bannerPath, "utf8").includes("data:image/webp;base64,")) {
  console.error("Thiếu assets/vo-cuc-tien-tong-banner.svg — chạy bun build.mjs trước");
  process.exit(1);
}
const gz = gzipSync(appJs, { level: 9 });
const b64 = gz.toString("base64");
const sha256 = createHash("sha256").update(gz).digest("hex");
const version = sha256.slice(0, 12);
const SIZE = 80000;
const parts = [];
for (let i = 0; i < b64.length; i += SIZE) parts.push(b64.slice(i, i + SIZE));

// Xoá phần cũ trong assets/ rồi ghi phần mới theo version
for (const f of readdirSync(join(here, "assets"))) {
  if (/^app(\.[0-9a-f]{12})?\.part\d+\.txt$/.test(f)) unlinkSync(join(here, "assets", f));
}
parts.forEach((p, i) =>
  writeFileSync(join(here, "assets", `app.${version}.part${i}.txt`), p));

const lengths = JSON.stringify(parts.map((p) => p.length));
const loader = `<script>
(async()=>{const V="${version}",LENS=${lengths},SHA="${sha256}";
const fail=(m)=>{throw new Error(m)};
async function getPart(i){
  const url="./assets/app."+V+".part"+i+".txt?v="+V;
  for(let attempt=0;attempt<2;attempt++){
    try{
      const r=await fetch(attempt?url+"&r="+Date.now():url,attempt?{cache:"no-store"}:{});
      if(!r.ok)fail("phần "+i+" HTTP "+r.status);
      const t=(await r.text()).replace(/\\s+/g,"");
      if(t.length!==LENS[i])fail("phần "+i+" dài "+t.length+" (cần "+LENS[i]+")");
      if(!/^[A-Za-z0-9+/=]+$/.test(t))fail("phần "+i+" chứa ký tự lạ");
      return t;
    }catch(e){if(attempt===1)throw e;}
  }
}
try{
  const parts=await Promise.all(LENS.map((_,i)=>getPart(i)));
  const joined=parts.join("");
  if(joined.length%4!==0)fail("dữ liệu ghép không hợp lệ (cache cũ?)");
  let bin;
  try{bin=Uint8Array.from(atob(joined),c=>c.charCodeAt(0));}
  catch(e){fail("giải mã base64 thất bại — có thể do cache cũ, hãy Ctrl+F5");}
  if(window.crypto&&crypto.subtle){
    const h=await crypto.subtle.digest("SHA-256",bin);
    const hex=[...new Uint8Array(h)].map(b=>b.toString(16).padStart(2,"0")).join("");
    if(hex!==SHA)fail("checksum không khớp — dữ liệu tải về bị hỏng/cache cũ, hãy Ctrl+F5");
  }
  const stream=new Blob([bin]).stream().pipeThrough(new DecompressionStream("gzip"));
  const code=await new Response(stream).text();
  const s=document.createElement("script");s.textContent=code;document.body.appendChild(s);
}catch(e){
  document.getElementById("boot-splash")?.remove();
  document.getElementById("root").innerHTML="<p style='color:#fff;font-family:system-ui;padding:24px'>Không tải được game: "+e.message+"<br><br><button onclick='location.reload(true)' style='padding:10px 18px;border-radius:10px;border:0;background:#f5c542;font-weight:700;cursor:pointer'>Tải lại game</button> <span style='opacity:.7'>(hoặc nhấn Ctrl+F5)</span></p>";
}})();
</script>`;

let index = readFileSync(join(here, "index.html"), "utf8");
// Cache-bust css/config theo cùng version
index = index
  .replace(/\.\/assets\/app\.css(\?v=[0-9a-f]+)?/, `./assets/app.css?v=${version}`)
  .replace(/\.\/config\.js(\?v=[0-9a-f]+)?/, `./config.js?v=${version}`)
  .replace(/\.\/assets\/vo-cuc-tien-tong-banner\.svg(\?v=[0-9a-f]+)?/g, `./assets/vo-cuc-tien-tong-banner.svg?v=${version}`);
// Thay loader cũ (script chứa atob/parts) bằng loader mới
const loaderRe = /<script>\s*\(async\(\)=>\{[\s\S]*?<\/script>/;
if (!loaderRe.test(index)) { console.error("Không tìm thấy loader cũ trong index.html"); process.exit(1); }
index = index.replace(loaderRe, loader);
writeFileSync(join(here, "index.html"), index);
console.log(`version=${version} parts=${parts.length} b64=${b64.length} gz=${gz.length} sha256=${sha256} bannerSvg=${readFileSync(bannerPath).length}`);
