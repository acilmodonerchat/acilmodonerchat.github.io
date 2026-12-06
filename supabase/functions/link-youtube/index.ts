// Supabase Edge Function: link-youtube
// 1) İlk çağrıda 6 zorunlu kanalın ve @Flexi-h6p'nin gerçek YouTube kimliklerini API'den çözer.
// 2) Kullanıcının Google erişim anahtarıyla KENDİ YouTube kanalını Google'dan sorar (sahte olamaz).
// 3) Kanalı hesaba bağlar, Kurucu/YouTuber rütbesini sunucuda hesaplar.
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
};
const json = (b: unknown, status = 200) =>
  new Response(JSON.stringify(b), { status, headers: { ...cors, "Content-Type": "application/json" } });

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  try {
    const admin = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);

    // Oturumu sunucuda doğrula
    const jwt = (req.headers.get("Authorization") ?? "").replace("Bearer ", "");
    const { data: ud, error: ue } = await admin.auth.getUser(jwt);
    if (ue || !ud.user) return json({ error: "Oturum geçersiz" }, 401);
    const user = ud.user;

    const body = await req.json().catch(() => ({}));

    // Bağlantıyı kaldır (rütbe tetikleyiciyle düşer)
    if (body.action === "unlink") {
      await admin.from("user_youtube_links").delete().eq("user_id", user.id);
      return json({ ok: true });
    }

    const apiKey = Deno.env.get("YOUTUBE_API_KEY");

    // Kanal kimliklerini bir kez çöz
    if (apiKey) {
      const { data: chans } = await admin.from("youtube_channels").select("id,handle,youtube_channel_id");
      for (const c of chans ?? []) {
        if (c.youtube_channel_id) continue;
        const r = await fetch(`https://www.googleapis.com/youtube/v3/channels?part=snippet&forHandle=${encodeURIComponent(c.handle)}&key=${apiKey}`);
        const d = await r.json();
        const it = d.items?.[0];
        if (it) {
          await admin.from("youtube_channels").update({
            youtube_channel_id: it.id,
            display_name: it.snippet.title,
            avatar_url: it.snippet.thumbnails?.medium?.url ?? it.snippet.thumbnails?.default?.url ?? null,
            verified_at: new Date().toISOString(),
          }).eq("id", c.id);
        }
      }
      const { data: fs } = await admin.from("app_settings").select("value").eq("key", "founder_channel_id").maybeSingle();
      if (!fs || fs.value === null) {
        const { data: fh } = await admin.from("app_settings").select("value").eq("key", "founder_handle").maybeSingle();
        const handle = fh?.value as string | undefined;
        if (handle) {
          const r = await fetch(`https://www.googleapis.com/youtube/v3/channels?part=snippet&forHandle=${encodeURIComponent(handle)}&key=${apiKey}`);
          const d = await r.json();
          if (d.items?.[0]) {
            await admin.from("app_settings").update({ value: d.items[0].id }).eq("key", "founder_channel_id");
          }
        }
      }
    }

    // Kullanıcının kendi kanalını Google'dan doğrula
    const token = body.provider_token;
    if (!token) return json({ error: "Google izni alınamadı. Tekrar dene." });
    const r = await fetch("https://www.googleapis.com/youtube/v3/channels?part=snippet&mine=true", {
      headers: { Authorization: `Bearer ${token}` },
    });
    const d = await r.json();
    if (!r.ok) return json({ error: "YouTube doğrulaması başarısız oldu." });
    const ch = d.items?.[0];
    if (!ch) return json({ error: "Bu Google hesabında YouTube kanalı bulunamadı." });

    const avatar = ch.snippet.thumbnails?.default?.url ?? null;
    const { error: e1 } = await admin.from("user_youtube_links").upsert({
      user_id: user.id,
      youtube_channel_id: ch.id,
      channel_title: ch.snippet.title,
      avatar_url: avatar,
      channel_url: `https://www.youtube.com/channel/${ch.id}`,
      verified_at: new Date().toISOString(),
    });
    if (e1) {
      return json({ error: e1.code === "23505" ? "Bu kanal başka bir hesaba bağlı." : "Kaydedilemedi." });
    }
    if (avatar) await admin.from("profiles").update({ avatar_url: avatar }).eq("id", user.id);

    const { data: rank } = await admin.rpc("sync_privileged_rank", { p_user: user.id });
    return json({ ok: true, channel: ch.snippet.title, rank });
  } catch (_e) {
    return json({ error: "Sunucu hatası" }, 500);
  }
});
