// Supabase Edge Function: submit-suggestion
// Mod / Harita önerisini SUNUCUDA doğrular ve ekler.
// Kurallar: giriş + bağlı YouTube hesabı, yalnızca resmi bağlantı (modrinth.com / curseforge.com),
// 10 dakika bekleme + aynı bağlantı 5 kez denenirse 1 saat ceza (register_submission_attempt),
// Kontrol botu: bağlantı türü/biçimi, metinde bağlantı yasağı. Kontrolü geçen öneri HEMEN yayınlanır (status = approved).
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
};
const json = (b: unknown, status = 200) =>
  new Response(JSON.stringify(b), { status, headers: { ...cors, "Content-Type": "application/json" } });

// Yalnızca bu siteler kabul edilir (ileride genişletilebilir)
const ALLOWED_HOSTS = ["modrinth.com", "curseforge.com"];
const IMG_HOSTS = ["cdn.modrinth.com", "media.forgecdn.net", "media.curseforge.com", "cdn.curseforge.com"];
const UA = "acilmodonerchat/1.0 (https://acilmodonerchat.netlify.app)";
const LOADERS = ["forge", "fabric", "neoforge", "quilt"];

const hostOk = (h: string, list: string[]) => list.some((a) => h === a || h.endsWith("." + a));

async function sha256(s: string) {
  const buf = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(s));
  return [...new Uint8Array(buf)].map((b) => b.toString(16).padStart(2, "0")).join("");
}
function slugify(t: string) {
  const base = t.toLowerCase()
    .replace(/ç/g, "c").replace(/ğ/g, "g").replace(/ı/g, "i").replace(/ö/g, "o").replace(/ş/g, "s").replace(/ü/g, "u")
    .replace(/[^a-z0-9]+/g, "-").replace(/^-+|-+$/g, "").slice(0, 60) || "icerik";
  return base + "-" + Math.random().toString(36).slice(2, 7);
}
async function timed(url: string, init: RequestInit = {}, ms = 6000) {
  const c = new AbortController();
  const t = setTimeout(() => c.abort(), ms);
  try { return await fetch(url, { ...init, signal: c.signal }); } finally { clearTimeout(t); }
}
const clean = (s: unknown, max: number) => (typeof s === "string" ? s.trim().slice(0, max) : "");

type Meta = { title?: string; short?: string; description?: string; image?: string; versions?: string[]; loader?: string; provider: string; projectId?: string };

async function modrinthMeta(u: URL, kind: string): Promise<Meta | { error: string }> {
  const parts = u.pathname.split("/").filter(Boolean);
  const type = parts[0], slug = parts[1];
  if (!type || !slug || !/^[A-Za-z0-9_-]{2,64}$/.test(slug)) return { error: "Modrinth bağlantısı geçerli bir proje sayfası gibi görünmüyor." };
  if (kind === "map") return { error: "Modrinth'te harita bölümü yok. Harita için CurseForge bağlantısı gönder." };
  if (type !== "mod") return { error: "Bu bir mod sayfası değil. Modrinth'ten bir mod bağlantısı gönder (modrinth.com/mod/...)." };
  try {
    const r = await timed(`https://api.modrinth.com/v2/project/${slug}`, { headers: { "User-Agent": UA } });
    if (!r.ok) return { error: "Modrinth'te bu mod bulunamadı. Bağlantıyı kontrol et." };
    const d = await r.json();
    const loaders: string[] = Array.isArray(d.loaders) ? d.loaders : [];
    return {
      provider: "modrinth", projectId: d.id,
      title: d.title, short: d.description, description: (d.body || d.description || "").toString(),
      image: (() => {
        const g = Array.isArray(d.gallery) ? (d.gallery.find((x: { featured?: boolean }) => x.featured) ?? d.gallery[0]) : null;
        return (g && g.url) || d.icon_url || undefined;
      })(),
      versions: Array.isArray(d.game_versions) ? d.game_versions.slice(-20) : [],
      loader: LOADERS.find((l) => loaders.includes(l)) ?? "other",
    };
  } catch (_e) {
    return { provider: "modrinth" }; // otomatik bilgi alınamadı; kullanıcı elle yazabilir
  }
}

async function curseMeta(u: URL): Promise<Meta> {
  // CurseForge'un açık API'si anahtar ister; sayfa başlık/açıklama/resim bilgisini en iyi çaba ile okuruz.
  const m: Meta = { provider: "curseforge" };
  try {
    const r = await timed(u.toString(), { headers: { "User-Agent": "Mozilla/5.0 (compatible; acilmodonerchat)", "Accept": "text/html" } });
    if (!r.ok) return m;
    const html = (await r.text()).slice(0, 200000);
    const og = (p: string) => {
      const a = html.match(new RegExp(`<meta[^>]+property=["']og:${p}["'][^>]+content=["']([^"']+)["']`, "i"));
      const b = html.match(new RegExp(`<meta[^>]+content=["']([^"']+)["'][^>]+property=["']og:${p}["']`, "i"));
      return (a?.[1] || b?.[1] || "").replace(/&amp;/g, "&").replace(/&quot;/g, '"').replace(/&#39;/g, "'");
    };
    const t = og("title").replace(/\s*[-|]\s*(Minecraft )?(Mods|Worlds|Modpacks)?\s*-?\s*CurseForge.*$/i, "").trim();
    if (t) m.title = t;
    const d = og("description"); if (d) m.short = d; if (d) m.description = d;
    const im = og("image"); if (im) m.image = im;
  } catch (_e) { /* sessizce elle girişe düşer */ }
  return m;
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  try {
    const admin = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);

    // 1) Oturum (sunucuda doğrulanır)
    const jwt = (req.headers.get("Authorization") ?? "").replace("Bearer ", "");
    const { data: ud, error: ue } = await admin.auth.getUser(jwt);
    if (ue || !ud.user) return json({ error: "Oturum geçersiz. Tekrar giriş yap." }, 401);
    const user = ud.user;

    // 2) YouTube bağlı olmalı
    const { data: yt } = await admin.from("user_youtube_links").select("user_id").eq("user_id", user.id).maybeSingle();
    if (!yt) return json({ error: "Öneri göndermek için önce YouTube hesabını bağlamalısın." });

    // 3) Girdi
    const b = await req.json().catch(() => ({}));
    const kind = b.kind === "map" ? "map" : b.kind === "mod" ? "mod" : "";
    if (!kind) return json({ error: "Tür seçilmedi (mod veya harita)." });
    let u: URL;
    try { u = new URL(clean(b.url, 500)); } catch (_e) { return json({ error: "Geçerli bir bağlantı yaz (https:// ile başlamalı)." }); }
    if (u.protocol !== "https:") return json({ error: "Bağlantı https:// ile başlamalı." });
    if (!hostOk(u.hostname, ALLOWED_HOSTS)) return json({ error: "Şimdilik yalnızca modrinth.com ve curseforge.com bağlantıları kabul ediliyor." });
    u.hash = ""; u.search = "";
    if (u.hostname.endsWith("curseforge.com")) {
      const seg = u.pathname.split("/").filter(Boolean);
      const want = kind === "mod" ? "mc-mods" : "worlds";
      if (seg[0] !== "minecraft" || seg[1] !== want || !seg[2]) {
        return json({ error: kind === "mod"
          ? "CurseForge mod bağlantısı şu biçimde olmalı: curseforge.com/minecraft/mc-mods/mod-adi"
          : "CurseForge harita bağlantısı şu biçimde olmalı: curseforge.com/minecraft/worlds/harita-adi" });
      }
    }
    const cleanUrl = u.toString().replace(/\/$/, "");

    // 4) Spam koruması: 10 dk bekleme + aynı bağlantı tekrarı (sunucu saatiyle)
    const sha = await sha256(cleanUrl.toLowerCase());
    const { data: gate, error: ge } = await admin.rpc("register_submission_attempt", {
      p_user: user.id, p_kind: kind, p_sha256: sha, p_file_name: cleanUrl.slice(0, 200),
    });
    if (ge) return json({ error: "Kontrol yapılamadı, biraz sonra tekrar dene." });
    if (gate && gate.allowed === false) {
      const mins = gate.retry_at ? Math.max(1, Math.ceil((new Date(gate.retry_at).getTime() - Date.now()) / 60000)) : 10;
      return json({
        error: gate.reason === "penalty"
          ? `Aynı bağlantıyı çok kez gönderdiğin için geçici engellendin. Yaklaşık ${mins} dakika sonra tekrar dene.`
          : `Çok hızlı gönderiyorsun. Yeni öneri için yaklaşık ${mins} dakika beklemelisin.`,
        reason: gate.reason, retry_at: gate.retry_at,
      });
    }

    // 5) Aynı bağlantı daha önce önerilmiş mi?
    const table = kind === "mod" ? "mods" : "maps";
    const { data: dup } = await admin.from(table).select("id,status").eq("source_url", cleanUrl).in("status", ["pending", "approved"]).limit(1);
    if (dup && dup.length) return json({ error: dup[0].status === "approved" ? "Bu içerik zaten sitede var." : "Bu içerik zaten önerilmiş." });

    // 6) Otomatik bilgi
    const host = u.hostname.replace(/^www\./, "");
    const meta: Meta | { error: string } = host.endsWith("modrinth.com") ? await modrinthMeta(u, kind) : await curseMeta(u);
    if ("error" in meta) return json({ error: meta.error });

    const title = clean(b.title, 120) || clean(meta.title, 120);
    if (title.length < 2) {
      return json({ needs_manual: true, error: "Bilgileri otomatik alamadım. Lütfen adı ve kısa açıklamayı kendin yaz." });
    }
    const short = clean(b.short, 300) || clean(meta.short, 300);
    if (/(https?:|www\.|\.com\b|\.net\b|\.org\b|discord\.gg|t\.me\/)/i.test(clean(b.title, 120) + " " + clean(b.short, 300))) {
      return json({ error: "Ad ve açıklamada bağlantı veya site adresi olmamalı. Bağlantıyı yukarıdaki kutuya yaz." });
    }
    const desc = clean(b.short, 4000) || clean(meta.description, 4000) || short || title;
    const versions = (clean(b.versions, 200) ? clean(b.versions, 200).split(/[,\s]+/).filter(Boolean).slice(0, 20) : (meta.versions ?? []));
    const reqLoader = LOADERS.includes(b.loader) ? b.loader : "";
    const loader = reqLoader || meta.loader || "other";
    let image: string | null = null;
    if (meta.image) { try { const iu = new URL(meta.image); if (iu.protocol === "https:" && hostOk(iu.hostname, IMG_HOSTS)) image = iu.toString(); } catch (_e) { /* görsel yok */ } }

    // 7) Kaydı ekle (yönetici onayı bekler)
    const slug = slugify(title);
    const row: Record<string, unknown> = kind === "mod"
      ? { slug, title, short_description: short || null, description: desc, mc_versions: versions, loader, image_path: image,
          source_provider: meta.provider, source_project_id: meta.projectId ?? null, source_url: cleanUrl, suggested_by: user.id, status: "approved", reviewed_at: new Date().toISOString() }
      : { slug, title, short_description: short || null, description: desc, mc_versions: versions, image_paths: image ? [image] : [],
          source_url: cleanUrl, suggested_by: user.id, status: "approved", reviewed_at: new Date().toISOString() };
    const { data: ins, error: ie } = await admin.from(table).insert(row).select("id").single();
    if (ie || !ins) return json({ error: "Öneri kaydedilemedi, biraz sonra tekrar dene." });

    await admin.from("download_links").insert({ content_kind: kind, content_id: ins.id, url: cleanUrl, label: "Resmi sayfa", provider: meta.provider });
    await admin.from("suggestions").insert({ user_id: user.id, kind, content_id: ins.id, file_sha256: sha });

    return json({ ok: true, id: ins.id, title, image: !!image, status: "approved" });
  } catch (_e) {
    return json({ error: "Sunucu hatası" }, 500);
  }
});
