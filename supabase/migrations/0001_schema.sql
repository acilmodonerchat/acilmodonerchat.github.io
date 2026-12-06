-- =====================================================================
-- ACİLMODÖNERCHAT - 0001_schema.sql
-- Supabase (PostgreSQL). SQL Editor'de veya `supabase db push` ile çalıştır.
-- Sıra: tablolar -> seed -> fonksiyonlar -> tetikleyiciler -> RLS -> realtime
-- =====================================================================

create extension if not exists pgcrypto;

-- ---------------------------------------------------------------------
-- 1) TABLOLAR
-- ---------------------------------------------------------------------

-- Rütbeler (level küçük = yetki büyük)
create table public.ranks (
  key    text primary key,
  name   text not null,
  level  smallint not null unique,
  color  text not null,
  icon   text not null
);

create table public.role_permissions (
  rank_key   text not null references public.ranks(key) on delete cascade,
  permission text not null,
  primary key (rank_key, permission)
);

-- Uygulama ayarları (yalnızca sunucu/security definer okur)
create table public.app_settings (
  key   text primary key,
  value jsonb
);

create table public.profiles (
  id         uuid primary key references auth.users(id) on delete cascade,
  username   text not null unique check (char_length(username) between 3 and 32),
  avatar_url text,
  bio        text check (char_length(bio) <= 500),
  is_private boolean not null default false,
  created_at timestamptz not null default now()
);

-- Her kullanıcının tek rütbesi. İstemci yazamaz; yalnızca fonksiyonlar değiştirir.
create table public.user_ranks (
  user_id    uuid primary key references public.profiles(id) on delete cascade,
  rank_key   text not null default 'dinleyici' references public.ranks(key),
  updated_by uuid references public.profiles(id),
  updated_at timestamptz not null default now()
);
-- Platformda yalnızca BİR Kurucu olabilir
create unique index one_founder on public.user_ranks ((true)) where rank_key = 'kurucu';

-- Platformun YouTuber kanalları (6 zorunlu kanal silinemez)
create table public.youtube_channels (
  id                 uuid primary key default gen_random_uuid(),
  handle             text not null unique,          -- örn. 'poniks' (@ olmadan)
  youtube_channel_id text unique,                   -- UC... ; resolve-channels scripti YouTube API ile doldurur
  display_name       text not null,
  avatar_url         text,
  channel_url        text,
  subscribe_url      text,
  join_url           text,                          -- Katıl/üyelik bağlantısı; yoksa NULL kalır (uydurma yok)
  is_mandatory       boolean not null default false,
  is_staff           boolean not null default true, -- doğrulanmış sahibi YouTuber rütbesi alır
  sort_order         int not null default 100,
  verified_at        timestamptz,
  created_at         timestamptz not null default now()
);

-- Google/YouTube bağlantısı (yalnızca sunucu OAuth doğrulamasından sonra yazar)
create table public.user_youtube_links (
  user_id            uuid primary key references public.profiles(id) on delete cascade,
  youtube_channel_id text not null unique,          -- bir YouTube kanalı yalnızca bir hesaba bağlanabilir
  channel_title      text not null,
  avatar_url         text,
  channel_url        text,
  verified_at        timestamptz not null default now()
);

-- OAuth tokenları: şifreli saklanır, RLS açık ve hiç policy yok => yalnızca service_role
create table public.oauth_tokens (
  user_id           uuid not null references public.profiles(id) on delete cascade,
  provider          text not null check (provider in ('google_youtube')),
  refresh_token_enc text not null,
  scopes            text[],
  updated_at        timestamptz not null default now(),
  primary key (user_id, provider)
);

-- Mod / Harita içerikleri
create table public.mods (
  id                uuid primary key default gen_random_uuid(),
  slug              text not null unique,
  title             text not null check (char_length(title) between 2 and 120),
  short_description text,
  description       text not null,
  mc_versions       text[] not null default '{}',
  loader            text not null check (loader in ('forge','fabric','neoforge','quilt','other')),
  category          text,
  image_path        text,
  source_provider   text check (source_provider in ('modrinth','curseforge','official','manual')),
  source_project_id text,
  source_url        text,
  suggested_by      uuid references public.profiles(id) on delete set null,
  status            text not null default 'pending' check (status in ('pending','approved','rejected')),
  featured          boolean not null default false,
  like_count        int not null default 0,
  download_count    int not null default 0,
  reviewed_by       uuid references public.profiles(id),
  reviewed_at       timestamptz,
  reject_reason     text,
  created_at        timestamptz not null default now()
);
create index mods_status_created on public.mods (status, created_at desc);
create index mods_popular on public.mods (status, like_count desc);
create index mods_downloads on public.mods (status, download_count desc);
create index mods_loader on public.mods (loader);
create index mods_versions on public.mods using gin (mc_versions);
create index mods_search on public.mods using gin (to_tsvector('simple', title || ' ' || coalesce(short_description,'')));

create table public.maps (
  id                uuid primary key default gen_random_uuid(),
  slug              text not null unique,
  title             text not null check (char_length(title) between 2 and 120),
  short_description text,
  description       text not null,
  mc_versions       text[] not null default '{}',
  category          text,
  image_paths       text[] not null default '{}',
  source_url        text,
  suggested_by      uuid references public.profiles(id) on delete set null,
  status            text not null default 'pending' check (status in ('pending','approved','rejected')),
  featured          boolean not null default false,
  like_count        int not null default 0,
  download_count    int not null default 0,
  reviewed_by       uuid references public.profiles(id),
  reviewed_at       timestamptz,
  reject_reason     text,
  created_at        timestamptz not null default now()
);
create index maps_status_created on public.maps (status, created_at desc);
create index maps_popular on public.maps (status, like_count desc);
create index maps_downloads on public.maps (status, download_count desc);
create index maps_versions on public.maps using gin (mc_versions);
create index maps_search on public.maps using gin (to_tsvector('simple', title || ' ' || coalesce(short_description,'')));

-- Hangi YouTuber'lara önerildi ("Tüm YouTuber'lar" = 6 satır birden)
create table public.mod_youtubers (
  mod_id     uuid not null references public.mods(id) on delete cascade,
  channel_id uuid not null references public.youtube_channels(id) on delete cascade,
  primary key (mod_id, channel_id)
);
create table public.map_youtubers (
  map_id     uuid not null references public.maps(id) on delete cascade,
  channel_id uuid not null references public.youtube_channels(id) on delete cascade,
  primary key (map_id, channel_id)
);

-- Yüklenen dosyalar (özel bucket; herkese açık URL yok)
create table public.mod_files (
  id            uuid primary key default gen_random_uuid(),
  mod_id        uuid not null references public.mods(id) on delete cascade,
  storage_path  text not null unique,
  original_name text not null,
  size_bytes    bigint not null check (size_bytes > 0),
  mime_type     text,
  sha256        text not null,
  scan_status   text not null default 'pending' check (scan_status in ('pending','clean','infected','error')),
  scanned_at    timestamptz,
  created_at    timestamptz not null default now()
);
create index mod_files_sha on public.mod_files (sha256);

create table public.map_files (
  id            uuid primary key default gen_random_uuid(),
  map_id        uuid not null references public.maps(id) on delete cascade,
  storage_path  text not null unique,
  original_name text not null,
  size_bytes    bigint not null check (size_bytes > 0),
  mime_type     text,
  sha256        text not null,
  scan_status   text not null default 'pending' check (scan_status in ('pending','clean','infected','error')),
  scanned_at    timestamptz,
  created_at    timestamptz not null default now()
);
create index map_files_sha on public.map_files (sha256);

-- Harici indirme bağlantıları
create table public.download_links (
  id           uuid primary key default gen_random_uuid(),
  content_kind text not null check (content_kind in ('mod','map')),
  content_id   uuid not null,
  url          text not null check (url ~* '^https://'),
  label        text,
  provider     text,
  created_at   timestamptz not null default now()
);
create index download_links_content on public.download_links (content_kind, content_id);

-- Öneri kayıtları (10 dk kuralı bu tablodan okunur)
create table public.suggestions (
  id          uuid primary key default gen_random_uuid(),
  user_id     uuid not null references public.profiles(id) on delete cascade,
  kind        text not null check (kind in ('mod','map')),
  content_id  uuid not null,
  file_sha256 text,
  created_at  timestamptz not null default now()
);
create index suggestions_user_time on public.suggestions (user_id, created_at desc);

-- Her yükleme denemesi (engellenenler dahil) => 5 tekrar kuralı
create table public.upload_attempts (
  id          bigserial primary key,
  user_id     uuid not null references public.profiles(id) on delete cascade,
  kind        text not null,
  file_sha256 text not null,
  file_name   text,
  created_at  timestamptz not null default now()
);
create index upload_attempts_lookup on public.upload_attempts (user_id, file_sha256, created_at desc);

-- Cezalar / susturmalar (sunucu saatiyle, kalıcı)
create table public.user_timeouts (
  id         uuid primary key default gen_random_uuid(),
  user_id    uuid not null references public.profiles(id) on delete cascade,
  kind       text not null check (kind in ('submission_block','chat_mute','voice_mute')),
  reason     text,
  starts_at  timestamptz not null default now(),
  ends_at    timestamptz not null,
  created_by uuid references public.profiles(id),   -- NULL = sistem
  lifted_at  timestamptz,
  lifted_by  uuid references public.profiles(id)
);
create index user_timeouts_active on public.user_timeouts (user_id, kind, ends_at desc);

create table public.comments (
  id           uuid primary key default gen_random_uuid(),
  content_kind text not null check (content_kind in ('mod','map')),
  content_id   uuid not null,
  user_id      uuid not null references public.profiles(id) on delete cascade,
  body         text not null check (char_length(body) between 1 and 1000),
  created_at   timestamptz not null default now()
);
create index comments_content on public.comments (content_kind, content_id, created_at desc);

create table public.likes (
  user_id      uuid not null references public.profiles(id) on delete cascade,
  content_kind text not null check (content_kind in ('mod','map')),
  content_id   uuid not null,
  created_at   timestamptz not null default now(),
  primary key (user_id, content_kind, content_id)
);

create table public.downloads (
  id           bigserial primary key,
  user_id      uuid not null references public.profiles(id) on delete cascade,
  content_kind text not null check (content_kind in ('mod','map')),
  content_id   uuid not null,
  file_id      uuid,
  ip_hash      text,
  created_at   timestamptz not null default now()
);
create index downloads_content on public.downloads (content_kind, content_id);

-- Topluluk odaları: yazılı + sesli izinler AYRI tutulur
create table public.chat_rooms (
  id         uuid primary key default gen_random_uuid(),
  slug       text not null unique,
  name       text not null,
  sort_order int not null default 100,
  is_active  boolean not null default true
);

create table public.voice_rooms (
  id                uuid primary key default gen_random_uuid(),
  room_id           uuid not null unique references public.chat_rooms(id) on delete cascade,
  livekit_room_name text not null unique,
  capacity          int not null default 100 check (capacity > 0)
);

create table public.chat_messages (
  id         uuid primary key default gen_random_uuid(),
  room_id    uuid not null references public.chat_rooms(id) on delete cascade,
  user_id    uuid not null references public.profiles(id) on delete cascade,
  body       text not null check (char_length(body) between 1 and 1000),
  created_at timestamptz not null default now()
);
create index chat_messages_room_time on public.chat_messages (room_id, created_at desc);

-- Oda bazlı izinler: can_write (yazılı) ve can_speak (sesli) birbirinden bağımsız
create table public.user_permissions (
  user_id    uuid not null references public.profiles(id) on delete cascade,
  room_id    uuid not null references public.chat_rooms(id) on delete cascade,
  can_write  boolean not null default false,
  can_speak  boolean not null default false,
  granted_by uuid references public.profiles(id),
  updated_at timestamptz not null default now(),
  primary key (user_id, room_id)
);

-- Sesli odadaki katılımcılar (LiveKit webhook'u yazar)
create table public.voice_participants (
  voice_room_id uuid not null references public.voice_rooms(id) on delete cascade,
  user_id       uuid not null references public.profiles(id) on delete cascade,
  joined_at     timestamptz not null default now(),
  is_speaking   boolean not null default false,
  mic_allowed   boolean not null default false,
  primary key (voice_room_id, user_id)
);

create table public.audit_logs (
  id          bigserial primary key,
  actor_id    uuid,
  action      text not null,
  target_user uuid,
  target_ref  text,
  details     jsonb,
  created_at  timestamptz not null default now()
);
create index audit_logs_time on public.audit_logs (created_at desc);

-- ---------------------------------------------------------------------
-- 2) SEED
-- ---------------------------------------------------------------------

insert into public.ranks (key, name, level, color, icon) values
  ('kurucu',    'Kurucu',    1, '#ffb800', '👑'),
  ('yonetici',  'Yönetici',  2, '#ff4d4d', '🛡️'),
  ('youtuber',  'YouTuber',  3, '#ff0033', '▶️'),
  ('moderator', 'Moderatör', 4, '#2ecc71', '🔨'),
  ('vip',       'VIP',       5, '#a855f7', '💎'),
  ('konusmaci', 'Konuşmacı', 6, '#38bdf8', '🎙️'),
  ('uye',       'Üye',       7, '#94a3b8', '⛏️'),
  ('dinleyici', 'Dinleyici', 8, '#64748b', '🎧');

insert into public.role_permissions (rank_key, permission) values
  ('kurucu','rank.assign.admin'), ('kurucu','rank.assign.low'),
  ('kurucu','chat.grant'), ('kurucu','voice.grant'), ('kurucu','voice.mic.control'),
  ('kurucu','voice.kick'), ('kurucu','chat.mute'), ('kurucu','admin.panel'),
  ('yonetici','rank.assign.low'), ('yonetici','chat.grant'), ('yonetici','voice.grant'),
  ('yonetici','voice.mic.control'), ('yonetici','voice.kick'), ('yonetici','chat.mute'), ('yonetici','admin.panel'),
  ('youtuber','rank.assign.low'), ('youtuber','chat.grant'), ('youtuber','voice.grant'),
  ('youtuber','voice.mic.control'), ('youtuber','voice.kick'), ('youtuber','chat.mute'),
  ('moderator','chat.mute');

-- Altı ZORUNLU kanal. youtube_channel_id / join_url bilerek boş: gerçek değerler
-- scripts/resolve-channels.ts ile YouTube Data API'den (forHandle) doğrulanarak doldurulur.
insert into public.youtube_channels (handle, display_name, channel_url, subscribe_url, is_mandatory, sort_order) values
  ('poniks',   'Poniks',   'https://www.youtube.com/@poniks',   'https://www.youtube.com/@poniks?sub_confirmation=1',   true, 1),
  ('goktugv',  'Goktugv',  'https://www.youtube.com/@goktugv',  'https://www.youtube.com/@goktugv?sub_confirmation=1',  true, 2),
  ('YusaBakal','YusaBakal','https://www.youtube.com/@YusaBakal','https://www.youtube.com/@YusaBakal?sub_confirmation=1',true, 3),
  ('Rwaii',    'Rwaii',    'https://www.youtube.com/@Rwaii',    'https://www.youtube.com/@Rwaii?sub_confirmation=1',    true, 4),
  ('MrKoston', 'MrKoston', 'https://www.youtube.com/@MrKoston', 'https://www.youtube.com/@MrKoston?sub_confirmation=1', true, 5),
  ('YusufTe',  'YusufTe',  'https://www.youtube.com/@YusufTe',  'https://www.youtube.com/@YusufTe?sub_confirmation=1',  true, 6);

-- Kurucu: @Flexi-h6p. Kanal kimliği doğrulanınca founder_channel_id doldurulur (UC...).
insert into public.app_settings (key, value) values
  ('founder_handle',     '"Flexi-h6p"'::jsonb),
  ('founder_channel_id', 'null'::jsonb),
  ('submission_cooldown_minutes', '10'::jsonb),
  ('duplicate_file_limit', '5'::jsonb),
  ('duplicate_file_window_hours', '24'::jsonb),
  ('duplicate_penalty_minutes', '60'::jsonb);

insert into public.chat_rooms (slug, name, sort_order) values
  ('genel-topluluk',   'Genel Topluluk',   1),
  ('minecraft-sohbeti','Minecraft Sohbeti',2),
  ('mod-onerileri',    'Mod Önerileri',    3),
  ('harita-onerileri', 'Harita Önerileri', 4),
  ('sesli-topluluk',   'Sesli Topluluk',   5),
  ('oyun-odasi',       'Oyun Odası',       6);

insert into public.voice_rooms (room_id, livekit_room_name, capacity)
  select id, 'voice-' || slug, 100 from public.chat_rooms where slug in ('sesli-topluluk','oyun-odasi');

-- Özel (private) depolama kovaları. İstemci policy'si YOK => yalnızca sunucu imzalı URL üretir.
insert into storage.buckets (id, name, public) values
  ('mod-files', 'mod-files', false),
  ('map-files', 'map-files', false),
  ('content-images', 'content-images', false)
on conflict (id) do nothing;

-- ---------------------------------------------------------------------
-- 3) YARDIMCI FONKSİYONLAR (RLS'de kullanılır)
-- ---------------------------------------------------------------------

create or replace function public.level_of(p_user uuid) returns smallint
language sql stable security definer set search_path = public as $$
  select coalesce(
    (select r.level from public.user_ranks ur join public.ranks r on r.key = ur.rank_key where ur.user_id = p_user),
    8::smallint);
$$;

-- Kurucu / Yönetici / YouTuber
create or replace function public.is_staff(p_user uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select p_user is not null and public.level_of(p_user) <= 3;
$$;

create or replace function public.has_active_timeout(p_user uuid, p_kind text) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.user_timeouts
    where user_id = p_user and kind = p_kind and lifted_at is null and ends_at > now());
$$;

-- Yazılı sohbet: yetkili rütbe VEYA o odada verilmiş can_write; susturulmamış olmalı
create or replace function public.can_write_chat(p_user uuid, p_room uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select p_user is not null
    and not public.has_active_timeout(p_user, 'chat_mute')
    and (
      public.level_of(p_user) <= 3
      or exists (select 1 from public.user_permissions up
                 where up.user_id = p_user and up.room_id = p_room and up.can_write)
    );
$$;

-- Sesli konuşma: yazılı izinden TAMAMEN bağımsız. LiveKit token sunucusu bunu çağırır.
create or replace function public.can_speak_voice(p_user uuid, p_room uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select p_user is not null
    and not public.has_active_timeout(p_user, 'voice_mute')
    and (
      public.level_of(p_user) <= 3
      or exists (select 1 from public.user_permissions up
                 where up.user_id = p_user and up.room_id = p_room and up.can_speak)
    );
$$;

-- ---------------------------------------------------------------------
-- 4) YETKİ / RÜTBE FONKSİYONLARI
-- ---------------------------------------------------------------------

-- Doğrulanmış YouTube bağlantısına göre Kurucu / YouTuber rütbesi (SADECE sunucu çağırır)
create or replace function public.sync_privileged_rank(p_user uuid) returns text
language plpgsql security definer set search_path = public as $$
declare
  v_link public.user_youtube_links;
  v_founder text;
  v_new text;
begin
  select * into v_link from public.user_youtube_links where user_id = p_user;
  if not found then return null; end if;

  select value #>> '{}' into v_founder from public.app_settings where key = 'founder_channel_id';

  if v_founder is not null and v_link.youtube_channel_id = v_founder then
    v_new := 'kurucu';
  elsif exists (select 1 from public.youtube_channels c
                where c.youtube_channel_id = v_link.youtube_channel_id and c.is_staff) then
    -- Mevcut rütbe Kurucu/Yönetici ise düşürme
    if public.level_of(p_user) <= 3 then return null; end if;
    v_new := 'youtuber';
  else
    return null;
  end if;

  update public.user_ranks set rank_key = v_new, updated_at = now() where user_id = p_user;
  insert into public.audit_logs (actor_id, action, target_user, details)
    values (null, 'rank.sync', p_user, jsonb_build_object('rank', v_new, 'channel', v_link.youtube_channel_id));
  return v_new;
end $$;

-- YouTube bağlantısı kalkınca doğrulamaya dayalı rütbe de kalkar
create or replace function public.on_youtube_unlink() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  update public.user_ranks set rank_key = 'dinleyici', updated_at = now()
   where user_id = old.user_id and rank_key in ('kurucu','youtuber');
  insert into public.audit_logs (actor_id, action, target_user) values (old.user_id, 'youtube.unlink', old.user_id);
  return old;
end $$;

-- Rütbe atama (istemci doğrudan çağırabilir; tüm kontroller içeride)
create or replace function public.assign_rank(p_target uuid, p_rank text) returns void
language plpgsql security definer set search_path = public as $$
declare
  v_actor uuid := auth.uid();
  v_actor_lvl smallint;
  v_target_lvl smallint;
  v_new_lvl smallint;
begin
  if v_actor is null then raise exception 'Oturum gerekli'; end if;
  if v_actor = p_target then raise exception 'Kendi rütbeni değiştiremezsin'; end if;

  v_actor_lvl  := public.level_of(v_actor);
  v_target_lvl := public.level_of(p_target);
  select level into v_new_lvl from public.ranks where key = p_rank;
  if v_new_lvl is null then raise exception 'Geçersiz rütbe'; end if;

  if v_actor_lvl > 3 then raise exception 'Yetkin yok'; end if;
  if p_rank = 'kurucu' then raise exception 'Kurucu rütbesi devredilemez'; end if;
  if v_target_lvl <= v_actor_lvl then raise exception 'Kendinle aynı veya üst rütbedekini değiştiremezsin'; end if;
  -- Yönetici/YouTuber rütbeleri yalnızca Kurucu verebilir ve yalnızca doğrulama dışı Yönetici için
  if v_new_lvl <= v_actor_lvl then raise exception 'Kendi seviyenden yüksek veya eşit rütbe veremezsin'; end if;
  if p_rank = 'youtuber' then raise exception 'YouTuber rütbesi yalnızca doğrulanmış kanal sahibine otomatik verilir'; end if;
  if p_rank = 'yonetici' and v_actor_lvl <> 1 then raise exception 'Yönetici rütbesini yalnızca Kurucu verebilir'; end if;

  update public.user_ranks set rank_key = p_rank, updated_by = v_actor, updated_at = now() where user_id = p_target;
  insert into public.audit_logs (actor_id, action, target_user, details)
    values (v_actor, 'rank.assign', p_target, jsonb_build_object('rank', p_rank));
end $$;

-- Oda bazlı yazma/konuşma izni (NULL = dokunma)
create or replace function public.set_room_permission(
  p_target uuid, p_room uuid, p_can_write boolean default null, p_can_speak boolean default null
) returns void
language plpgsql security definer set search_path = public as $$
declare v_actor uuid := auth.uid();
begin
  if v_actor is null or not public.is_staff(v_actor) then raise exception 'Yetkin yok'; end if;
  if v_actor = p_target then raise exception 'Kendine izin veremezsin'; end if;
  if public.level_of(p_target) <= public.level_of(v_actor) then
    raise exception 'Eşit veya üst rütbedekinin iznini değiştiremezsin';
  end if;

  insert into public.user_permissions (user_id, room_id, can_write, can_speak, granted_by)
    values (p_target, p_room, coalesce(p_can_write,false), coalesce(p_can_speak,false), v_actor)
  on conflict (user_id, room_id) do update set
    can_write  = coalesce(p_can_write,  public.user_permissions.can_write),
    can_speak  = coalesce(p_can_speak,  public.user_permissions.can_speak),
    granted_by = v_actor, updated_at = now();

  insert into public.audit_logs (actor_id, action, target_user, target_ref, details)
    values (v_actor, 'permission.set', p_target, p_room::text,
            jsonb_build_object('can_write', p_can_write, 'can_speak', p_can_speak));
end $$;

-- Susturma (yazılı/sesli) - yetkili
create or replace function public.mute_user(p_target uuid, p_kind text, p_minutes int, p_reason text default null) returns void
language plpgsql security definer set search_path = public as $$
declare v_actor uuid := auth.uid();
begin
  if p_kind not in ('chat_mute','voice_mute') then raise exception 'Geçersiz tür'; end if;
  if v_actor is null or public.level_of(v_actor) > 4 then raise exception 'Yetkin yok'; end if;
  if public.level_of(p_target) <= public.level_of(v_actor) then raise exception 'Bu kullanıcıyı susturamazsın'; end if;
  insert into public.user_timeouts (user_id, kind, reason, ends_at, created_by)
    values (p_target, p_kind, p_reason, now() + make_interval(mins => greatest(p_minutes,1)), v_actor);
  insert into public.audit_logs (actor_id, action, target_user, details)
    values (v_actor, 'mute', p_target, jsonb_build_object('kind', p_kind, 'minutes', p_minutes));
end $$;

-- ---------------------------------------------------------------------
-- 5) SPAM KORUMASI (SADECE sunucu / service_role)
-- ---------------------------------------------------------------------
-- Akış: önce deneme kaydedilir (engellenen denemeler de sayılır), sonra
--   1) aktif 1 saatlik ceza var mı  2) 10 dk bekleme süresi doldu mu  kontrol edilir.
-- Tüm saatler veritabanı (sunucu) saatidir; sayfa yenileme/çıkış-giriş süreyi sıfırlamaz.
create or replace function public.register_submission_attempt(p_user uuid, p_kind text, p_sha256 text, p_file_name text default null)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_cooldown int; v_limit int; v_window int; v_penalty int;
  v_count int; v_block timestamptz; v_last timestamptz;
begin
  perform pg_advisory_xact_lock(hashtext(p_user::text));   -- eş zamanlı isteklerde yarış durumunu önler

  select (value #>> '{}')::int into v_cooldown from app_settings where key = 'submission_cooldown_minutes';
  select (value #>> '{}')::int into v_limit    from app_settings where key = 'duplicate_file_limit';
  select (value #>> '{}')::int into v_window   from app_settings where key = 'duplicate_file_window_hours';
  select (value #>> '{}')::int into v_penalty  from app_settings where key = 'duplicate_penalty_minutes';

  if p_sha256 is not null then
    insert into upload_attempts (user_id, kind, file_sha256, file_name) values (p_user, p_kind, p_sha256, p_file_name);
    select count(*) into v_count from upload_attempts
      where user_id = p_user and file_sha256 = p_sha256 and created_at > now() - make_interval(hours => v_window);
    if v_count >= v_limit and not public.has_active_timeout(p_user, 'submission_block') then
      insert into user_timeouts (user_id, kind, reason, ends_at)
        values (p_user, 'submission_block', 'Aynı dosya ' || v_count || ' kez gönderilmeye çalışıldı', now() + make_interval(mins => v_penalty));
      insert into audit_logs (actor_id, action, target_user, details)
        values (null, 'spam.penalty', p_user, jsonb_build_object('sha256', p_sha256, 'attempts', v_count));
    end if;
  end if;

  select max(ends_at) into v_block from user_timeouts
    where user_id = p_user and kind = 'submission_block' and lifted_at is null and ends_at > now();
  if v_block is not null then
    return jsonb_build_object('allowed', false, 'reason', 'penalty', 'retry_at', v_block);
  end if;

  select max(created_at) into v_last from suggestions where user_id = p_user;
  if v_last is not null and v_last + make_interval(mins => v_cooldown) > now() then
    return jsonb_build_object('allowed', false, 'reason', 'cooldown', 'retry_at', v_last + make_interval(mins => v_cooldown));
  end if;

  return jsonb_build_object('allowed', true);
end $$;

-- İndirme sayacı: yalnızca indirme gerçekten başlayınca sunucu çağırır
create or replace function public.record_download(p_user uuid, p_kind text, p_content uuid, p_file uuid, p_ip_hash text)
returns void
language plpgsql security definer set search_path = public as $$
begin
  insert into downloads (user_id, content_kind, content_id, file_id, ip_hash) values (p_user, p_kind, p_content, p_file, p_ip_hash);
  if p_kind = 'mod' then update mods set download_count = download_count + 1 where id = p_content;
  else update maps set download_count = download_count + 1 where id = p_content; end if;
end $$;

-- ---------------------------------------------------------------------
-- 6) TETİKLEYİCİLER
-- ---------------------------------------------------------------------

create or replace function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
declare base text;
begin
  base := regexp_replace(lower(split_part(coalesce(new.email,'kullanici'),'@',1)), '[^a-z0-9_]', '', 'g');
  if char_length(base) < 3 then base := 'kullanici'; end if;
  insert into public.profiles (id, username, avatar_url)
    values (new.id, left(base,20) || '_' || substr(md5(random()::text),1,5), new.raw_user_meta_data->>'avatar_url');
  insert into public.user_ranks (user_id) values (new.id);
  return new;
end $$;
create trigger on_auth_user_created after insert on auth.users
  for each row execute function public.handle_new_user();

create trigger on_youtube_unlink after delete on public.user_youtube_links
  for each row execute function public.on_youtube_unlink();

-- 6 zorunlu kanal silinemez / zorunluluğu kaldırılamaz / handle'ı değiştirilemez
create or replace function public.protect_mandatory_channels() returns trigger
language plpgsql as $$
begin
  if tg_op = 'DELETE' then
    if old.is_mandatory then raise exception 'Zorunlu YouTuber kanalı silinemez'; end if;
    return old;
  end if;
  if old.is_mandatory and (new.is_mandatory is not true or new.handle is distinct from old.handle) then
    raise exception 'Zorunlu YouTuber kanalının kimliği değiştirilemez';
  end if;
  return new;
end $$;
create trigger protect_mandatory before update or delete on public.youtube_channels
  for each row execute function public.protect_mandatory_channels();

create or replace function public.sync_like_count() returns trigger
language plpgsql security definer set search_path = public as $$
declare k text; c uuid; d int;
begin
  if tg_op = 'INSERT' then k := new.content_kind; c := new.content_id; d := 1;
  else k := old.content_kind; c := old.content_id; d := -1; end if;
  if k = 'mod' then update public.mods set like_count = greatest(like_count + d, 0) where id = c;
  else update public.maps set like_count = greatest(like_count + d, 0) where id = c; end if;
  return null;
end $$;
create trigger likes_count after insert or delete on public.likes
  for each row execute function public.sync_like_count();

-- ---------------------------------------------------------------------
-- 7) ROW LEVEL SECURITY
-- Kural: policy YOKSA istemci erişemez; yazma işlemleri sunucuda (service_role) yapılır.
-- ---------------------------------------------------------------------

alter table public.ranks               enable row level security;
alter table public.role_permissions    enable row level security;
alter table public.app_settings        enable row level security;
alter table public.profiles            enable row level security;
alter table public.user_ranks          enable row level security;
alter table public.youtube_channels    enable row level security;
alter table public.user_youtube_links  enable row level security;
alter table public.oauth_tokens        enable row level security;
alter table public.mods                enable row level security;
alter table public.maps                enable row level security;
alter table public.mod_youtubers       enable row level security;
alter table public.map_youtubers       enable row level security;
alter table public.mod_files           enable row level security;
alter table public.map_files           enable row level security;
alter table public.download_links      enable row level security;
alter table public.suggestions         enable row level security;
alter table public.upload_attempts     enable row level security;
alter table public.user_timeouts       enable row level security;
alter table public.comments            enable row level security;
alter table public.likes               enable row level security;
alter table public.downloads           enable row level security;
alter table public.chat_rooms          enable row level security;
alter table public.voice_rooms         enable row level security;
alter table public.chat_messages       enable row level security;
alter table public.user_permissions    enable row level security;
alter table public.voice_participants  enable row level security;
alter table public.audit_logs          enable row level security;

-- Herkese açık görünen (misafir dahil): rütbe listesi ve YouTuber kanalları
create policy ranks_read    on public.ranks            for select to anon, authenticated using (true);
create policy channels_read on public.youtube_channels for select to anon, authenticated using (true);
-- Kanal bağlantılarını (abone/katıl) yalnızca Kurucu/Yönetici düzenler; silme tetikleyiciyle korunur
create policy channels_admin_update on public.youtube_channels for update to authenticated
  using (public.level_of(auth.uid()) <= 2) with check (public.level_of(auth.uid()) <= 2);
create policy channels_admin_insert on public.youtube_channels for insert to authenticated
  with check (public.level_of(auth.uid()) <= 2 and is_mandatory = false);
create policy channels_admin_delete on public.youtube_channels for delete to authenticated
  using (public.level_of(auth.uid()) <= 2);

create policy role_perm_read on public.role_permissions for select to authenticated using (true);

-- Profiller: giriş yapanlar kullanıcı adı/avatar görebilir. Gizlilik (is_private) profil
-- sayfasındaki öneri/beğeni listelerini uygulama katmanında gizler.
create policy profiles_read on public.profiles for select to authenticated using (true);
create policy profiles_update_own on public.profiles for update to authenticated
  using (id = auth.uid()) with check (id = auth.uid());
revoke update on public.profiles from authenticated, anon;
grant  update (bio, is_private) on public.profiles to authenticated;   -- username/avatar yalnızca sunucudan

create policy user_ranks_read on public.user_ranks for select to authenticated using (true);

create policy yt_link_read on public.user_youtube_links for select to authenticated
  using (user_id = auth.uid() or public.is_staff(auth.uid()));

-- GİRİŞ YAPMAMIŞ KULLANICI İÇERİĞİ HİÇ GÖREMEZ: mods/maps için anon policy yok.
create policy mods_read on public.mods for select to authenticated
  using (status = 'approved' or suggested_by = auth.uid() or public.is_staff(auth.uid()));
create policy maps_read on public.maps for select to authenticated
  using (status = 'approved' or suggested_by = auth.uid() or public.is_staff(auth.uid()));

create policy mod_yt_read on public.mod_youtubers for select to authenticated
  using (exists (select 1 from public.mods m where m.id = mod_id));
create policy map_yt_read on public.map_youtubers for select to authenticated
  using (exists (select 1 from public.maps m where m.id = map_id));

-- mod_files, map_files, download_links, downloads, oauth_tokens, upload_attempts, app_settings:
-- policy yok => yalnızca service_role (indirme API'si oturum + onay kontrolünden sonra imzalı URL üretir)

create policy suggestions_read on public.suggestions for select to authenticated
  using (user_id = auth.uid() or public.is_staff(auth.uid()));

create policy timeouts_read on public.user_timeouts for select to authenticated
  using (user_id = auth.uid() or public.is_staff(auth.uid()));

create policy comments_read on public.comments for select to authenticated using (true);
create policy comments_insert on public.comments for insert to authenticated
  with check (user_id = auth.uid() and not public.has_active_timeout(auth.uid(), 'chat_mute'));
create policy comments_delete on public.comments for delete to authenticated
  using (user_id = auth.uid() or public.level_of(auth.uid()) <= 4);

create policy likes_read   on public.likes for select to authenticated using (user_id = auth.uid());
create policy likes_insert on public.likes for insert to authenticated with check (user_id = auth.uid());
create policy likes_delete on public.likes for delete to authenticated using (user_id = auth.uid());

create policy rooms_read  on public.chat_rooms  for select to authenticated using (is_active);
create policy vrooms_read on public.voice_rooms for select to authenticated using (true);

-- Yazılı sohbet: OKUMA herkese (giriş yapmış), YAZMA yalnızca can_write_chat() true ise
create policy messages_read on public.chat_messages for select to authenticated using (true);
create policy messages_insert on public.chat_messages for insert to authenticated
  with check (user_id = auth.uid() and public.can_write_chat(auth.uid(), room_id));
create policy messages_delete on public.chat_messages for delete to authenticated
  using (public.level_of(auth.uid()) <= 4);

create policy perms_read on public.user_permissions for select to authenticated
  using (user_id = auth.uid() or public.is_staff(auth.uid()));

create policy vparticipants_read on public.voice_participants for select to authenticated using (true);

create policy audit_read on public.audit_logs for select to authenticated using (public.is_staff(auth.uid()));

-- ---------------------------------------------------------------------
-- 8) FONKSİYON YETKİLERİ
-- ---------------------------------------------------------------------

-- Yalnızca sunucu (service_role) çağırabilir
revoke all on function public.sync_privileged_rank(uuid)                          from public, anon, authenticated;
revoke all on function public.register_submission_attempt(uuid,text,text,text)    from public, anon, authenticated;
revoke all on function public.record_download(uuid,text,uuid,uuid,text)           from public, anon, authenticated;
grant execute on function public.sync_privileged_rank(uuid)                       to service_role;
grant execute on function public.register_submission_attempt(uuid,text,text,text) to service_role;
grant execute on function public.record_download(uuid,text,uuid,uuid,text)        to service_role;

-- Giriş yapmış yetkililer çağırabilir (kontroller fonksiyon içinde)
revoke all on function public.assign_rank(uuid,text)                              from public, anon;
revoke all on function public.set_room_permission(uuid,uuid,boolean,boolean)      from public, anon;
revoke all on function public.mute_user(uuid,text,int,text)                       from public, anon;
grant execute on function public.assign_rank(uuid,text)                           to authenticated;
grant execute on function public.set_room_permission(uuid,uuid,boolean,boolean)   to authenticated;
grant execute on function public.mute_user(uuid,text,int,text)                    to authenticated;

-- ---------------------------------------------------------------------
-- 9) REALTIME
-- ---------------------------------------------------------------------
alter publication supabase_realtime add table public.chat_messages, public.voice_participants;
