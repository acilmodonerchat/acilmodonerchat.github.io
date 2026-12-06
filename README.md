# ACİL MOD ÖNER CHAT

Minecraft mod ve harita öneri topluluğu. Bu depo, **canlı sitenin kaynak kodudur**:
sitenin ön yüzü, sunucu fonksiyonları ve veritabanı güvenlik kuralları herkesin okuyabilmesi için açıktır.

Canlı site: https://acilmodonerchat.netlify.app

## Bu depoda neler var?

| Klasör | İçerik |
|---|---|
| `site/` | Sitenin tamamı: tek dosyalık `index.html` + logo görselleri. Derleme gerekmez. |
| `supabase/migrations/0001_schema.sql` | Veritabanı tabloları, rütbeler, **güvenlik kuralları (RLS)**, spam koruması |
| `supabase/functions/link-youtube/` | YouTube hesabını doğrulayıp bağlayan sunucu fonksiyonu |
| `supabase/functions/submit-suggestion/` | Mod/harita önerisini sunucuda kontrol edip yayınlayan fonksiyon |

## Nasıl çalışıyor?

- **Site:** Netlify'da yayınlanan statik HTML (ücretsiz).
- **Veritabanı + giriş + sunucu fonksiyonları:** Supabase (ücretsiz plan).
- **Giriş:** Google ile giriş. YouTube bağlama ayrı bir izin ister ve yalnızca **salt okunur** (`youtube.readonly`) izin kullanır.
- **Sesli sohbet:** henüz yapım aşamasında (LiveKit planlanıyor).

## Güvenlik ve gizlilik: neye bakmalı?

Kodu kendin okuyup doğrulayabilmen için en önemli noktalar:

1. **Gizli anahtarlar bu depoda yok.** Şifreler ve API anahtarları Supabase'in gizli ayarlarında (Secrets) durur.
   Sitenin içindeki `sb_publishable_...` anahtarı **herkese açık olmak üzere tasarlanmıştır**; veriyi anahtar değil,
   veritabanındaki kurallar (RLS) korur.
2. **Giriş yapmayan kimse mod/harita içeriğini göremez.** `mods` ve `maps` tablolarında misafir için hiç kural yoktur
   (bkz. `0001_schema.sql`, "GİRİŞ YAPMAMIŞ KULLANICI İÇERİĞİ HİÇ GÖREMEZ").
3. **Kurucu/YouTuber rütbesi isimle verilmez.** Yalnızca kullanıcının Google hesabı üzerinden doğrulanmış YouTube
   kanal kimliği listedeki kanalla eşleşirse sunucuda verilir (`sync_privileged_rank`). Kanal adı yazmak yetki vermez.
4. **YouTube izni yalnızca okuma içindir.** `link-youtube` fonksiyonu, kullanıcının erişim anahtarını yalnızca
   kullanıcının kendi kanalını Google'dan sormak için bir kez kullanır ve bu fonksiyonda saklamaz.
5. **Öneri gönderme sunucuda kontrol edilir.** Yalnızca modrinth.com ve curseforge.com bağlantıları, 10 dakika bekleme,
   aynı bağlantıyı tekrar tekrar göndermeye karşı geçici ceza. (`submit-suggestion`)
6. **Yazılı sohbette yazma yetkisi** veritabanı kuralıyla (`can_write_chat`) sınırlıdır; yalnızca yetkililer yazabilir.

## Dürüst notlar

- Bu depodaki kod canlı sitede çalışan koddur, ancak **bir ziyaretçi Netlify'daki dosyanın bununla birebir aynı olduğunu
  kendi başına kanıtlayamaz.** Bunu güçlendirmek için Netlify'ı doğrudan bu GitHub deposuna bağlayabilirsin
  (Netlify > Site configuration > Build & deploy > Link repository; yayın klasörü: `site`).
- Veritabanı kuralları ve fonksiyonlar bir güvenlik denetiminden geçmedi. Hata veya açık bulursan **Issues** bölümünden bildir.
- Tek dosyalık ön yüz bilerek basit tutulmuştur; büyüdükçe parçalara ayrılabilir.

## Kendi kopyanı kurmak

1. [Supabase](https://supabase.com)'de proje aç, **SQL Editor**'de `supabase/migrations/0001_schema.sql` dosyasını çalıştır.
2. **Authentication → Providers → Google**'ı aç (Google Cloud'dan OAuth istemcisi gerekir). YouTube Data API v3'ü etkinleştir.
3. **Edge Functions**'a `link-youtube` ve `submit-suggestion` fonksiyonlarını yükle.
4. **Edge Functions → Secrets** bölümüne `YOUTUBE_API_KEY` ekle (kodda ve sohbette paylaşma).
5. `site/index.html` içindeki `SB_URL` ve `SB_KEY` değerlerini kendi Supabase projenin (URL ve *publishable* anahtar) değerleriyle değiştir.
6. `site/` klasörünü Netlify'a yükle.

## Lisans

Kod [MIT](LICENSE) lisansıyla yayınlanmıştır. `site/` içindeki logo görselleri sitenin kimliğine aittir;
kendi kopyanda kendi logonu kullanmanı rica ederiz.
