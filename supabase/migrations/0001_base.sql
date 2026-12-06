-- Vesperal Online · 0001 · Base: extensiones, tablas, índices, RLS, Storage y alta de cuentas.
-- Contrato: ONLINE.md (sección 3). Los nombres de tablas y columnas son los del contrato.
--
-- Reglas generales:
--  * Todo lo que toca oro, colección, apuestas o partidas se escribe SOLO desde funciones RPC
--    `security definer` (migraciones 0002 a 0007) o desde las Edge Functions con la clave de servicio.
--  * Los roles `anon` y `authenticated` no tienen permisos por defecto: aquí se conceden uno a uno.
--  * Errores de las RPC: `raise exception '<codigo>'` con códigos cortos en inglés (ver README).

create extension if not exists citext   with schema extensions;
create extension if not exists pgcrypto with schema extensions;
create extension if not exists pg_trgm  with schema extensions;

-- Nada nuevo en `public` es accesible por defecto para anon/authenticated.
alter default privileges in schema public revoke all on tables    from anon, authenticated;
alter default privileges in schema public revoke all on sequences from anon, authenticated;
alter default privileges in schema public revoke all on functions from anon, authenticated;
alter default privileges in schema public revoke execute on functions from public;

-- ---------------------------------------------------------------------------------------------
-- Configuración del servidor (topes, modos activos, ligas...). Solo la leen las funciones.
-- ---------------------------------------------------------------------------------------------
create table public.server_config (
  key        text primary key,
  value      jsonb not null,
  updated_at timestamptz not null default now()
);
alter table public.server_config enable row level security;
revoke all on public.server_config from anon, authenticated;

insert into public.server_config (key, value) values
  ('starter_gold', '150'),
  ('starter_gift', '{"s1_1": 2, "s1_2": 1, "s1_22": 1, "s1_23": 1, "s1_3": 1, "s1_4": 1, "s1_5": 1, "s2_1": 1, "s2_2": 1, "s2_24": 1, "s2_3": 1, "s2_4": 1, "s3_1": 1, "s3_2": 1, "s3_22": 1, "s3_24": 1, "s3_3": 1, "s3_4": 1, "s3_5": 1, "s4_1": 1, "s4_2": 1, "s4_21": 1, "s4_23": 1, "s4_4": 1, "s4_5": 1}'),
  ('starter_mazo', '["s1_1", "s1_1", "s2_1", "s2_2", "s3_1", "s3_2", "s4_1", "s1_2", "s3_3", "s1_3", "s4_4", "s1_5", "s4_21", "s1_22", "s3_22", "s2_24", "s4_23"]'),
  -- Topes de submit_offline_run (ver README). Día = día UTC.
  ('offline_caps', '{"gold_per_run": 1500, "cards_per_run": 12, "high_rarity_per_run": 4, "gold_per_day": 5000, "cards_per_day": 40, "runs_per_day": 30}'),
  -- Topes de import_local_profile (una sola vez por cuenta).
  ('import_caps', '{"gold": 5000, "count_per_card": 3, "foils_per_card": 1, "distinct_cards": 80, "high_rarity_cards": 20}'),
  ('max_bet', '1000'),
  -- Modos que ya se pueden empezar (los demás se pueden crear y preparar en la sala, pero room_start los rechaza).
  ('modes_enabled', '["duel", "ranked", "tournament"]'),
  ('turn_seconds', '{"default": 90, "min": 15, "max": 300}'),
  ('elo', '{"start": 1000, "k": 32}'),
  ('leagues', '[{"name": "Bronce", "min": 0}, {"name": "Plata", "min": 1100}, {"name": "Oro", "min": 1300}, {"name": "Arcano", "min": 1500}, {"name": "Eclipse", "min": 1700}]'),
  ('queue', '{"window_base": 100, "window_per_sec": 25, "window_max": 600, "timeout_s": 300}'),
  ('presence_ttl_s', '45'),
  ('invite_ttl_s', '600'),
  ('reserved_usernames', '["admin", "administrator", "root", "system", "vesperal", "moderator", "mod", "staff", "support", "null", "undefined", "anonymous", "server"]');

-- ---------------------------------------------------------------------------------------------
-- Tablas del contrato
-- ---------------------------------------------------------------------------------------------
create table public.profiles (
  id                  uuid primary key references auth.users (id) on delete cascade,
  username            extensions.citext not null,
  display_name        text,
  avatar_path         text,
  frame_item          text,
  title_item          text,
  username_changed_at timestamptz,
  imported_at         timestamptz,      -- import_local_profile solo funciona una vez por cuenta
  created_at          timestamptz not null default now(),
  constraint profiles_username_format check (username::text ~ '^[a-z0-9_]{3,16}$'),
  constraint profiles_display_name_len check (display_name is null or char_length(display_name) between 1 and 32),
  constraint profiles_avatar_path_own check (avatar_path is null or avatar_path = 'avatars/' || id::text || '.png')
);
create unique index profiles_username_key on public.profiles (username);
-- autocompletado por prefijo: lower(username) LIKE 'abc%' usa este índice
create index profiles_username_prefix on public.profiles (lower(username::text) text_pattern_ops);

create table public.wallets (
  user_id uuid primary key references auth.users (id) on delete cascade,
  gold    bigint not null default 0 check (gold >= 0)
);

create table public.collections (
  user_id  uuid not null references auth.users (id) on delete cascade,
  card_id  text not null,
  count    integer not null default 0 check (count >= 0),
  foils    integer not null default 0 check (foils >= 0),
  fullarts integer not null default 0 check (fullarts >= 0),
  primary key (user_id, card_id)
);

-- decks: {"decks": {id: true}, "pokerDecks": {id: true}, "mazo": [card_id...], "deck": "starter", "poker": "clasica"}
-- cosmetics: {"owned": {"frame": {id: true}, "title": {...}, "card_back": {...}, "emblem": {...}}, "equipped": {"card_back": id, "emblem": id}}
create table public.inventory (
  user_id   uuid primary key references auth.users (id) on delete cascade,
  decks     jsonb not null default '{}'::jsonb,
  cosmetics jsonb not null default '{}'::jsonb,
  constraint inventory_decks_object check (jsonb_typeof(decks) = 'object'),
  constraint inventory_cosmetics_object check (jsonb_typeof(cosmetics) = 'object')
);

create table public.settings (
  user_id uuid primary key references auth.users (id) on delete cascade,
  data    jsonb not null default '{}'::jsonb,
  constraint settings_data_object check (jsonb_typeof(data) = 'object')
);

create table public.stats_online (
  user_id uuid primary key references auth.users (id) on delete cascade,
  rating  integer not null default 1000,
  wins    integer not null default 0 check (wins >= 0),
  losses  integer not null default 0 check (losses >= 0),
  data    jsonb not null default '{}'::jsonb
);
create index stats_online_rating_idx on public.stats_online (rating desc);

create table public.friendships (
  a            uuid not null references auth.users (id) on delete cascade,
  b            uuid not null references auth.users (id) on delete cascade,
  status       text not null default 'pending' check (status in ('pending', 'accepted', 'blocked')),
  requested_by uuid not null references auth.users (id) on delete cascade,
  created_at   timestamptz not null default now(),
  primary key (a, b),
  constraint friendships_order check (a < b),
  constraint friendships_requester check (requested_by = a or requested_by = b)
);
create index friendships_b_idx on public.friendships (b);

create table public.rooms (
  id          uuid primary key default gen_random_uuid(),
  code        text not null,
  mode        text not null check (mode in ('duel', 'ranked', 'coop', 'relay', 'ffa', 'tournament')),
  host        uuid not null references auth.users (id) on delete cascade,
  rules       jsonb not null default '{}'::jsonb,
  bet         integer not null default 0 check (bet >= 0),
  status      text not null default 'lobby' check (status in ('lobby', 'playing', 'finished')),
  max_players integer not null check (max_players between 2 and 32),
  created_at  timestamptz not null default now(),
  constraint rooms_code_format check (code ~ '^[A-Z]{6}$'),
  constraint rooms_rules_object check (jsonb_typeof(rules) = 'object')
);
create unique index rooms_code_key on public.rooms (code);
create index rooms_host_idx on public.rooms (host);
create index rooms_status_idx on public.rooms (status, created_at);

create table public.room_members (
  room_id   uuid not null references public.rooms (id) on delete cascade,
  user_id   uuid not null references auth.users (id) on delete cascade,
  team      integer not null default 1 check (team between 1 and 32),
  seat      integer not null check (seat between 1 and 32),
  ready     boolean not null default false,
  joined_at timestamptz not null default now(),
  primary key (room_id, user_id)
);
create unique index room_members_seat_key on public.room_members (room_id, seat);
create index room_members_user_idx on public.room_members (user_id);

create table public.invites (
  id         uuid primary key default gen_random_uuid(),
  from_user  uuid not null references auth.users (id) on delete cascade,
  to_user    uuid not null references auth.users (id) on delete cascade,
  room_id    uuid not null references public.rooms (id) on delete cascade,
  status     text not null default 'pending' check (status in ('pending', 'accepted', 'declined', 'expired')),
  created_at timestamptz not null default now(),
  constraint invites_not_self check (from_user <> to_user)
);
create index invites_to_idx on public.invites (to_user, status);
create index invites_room_idx on public.invites (room_id);

create table public.presence (
  user_id    uuid primary key references auth.users (id) on delete cascade,
  "where"    text not null default 'offline' check ("where" in ('launcher', 'offline', 'online', 'lobby', 'match')),
  detail     text check (detail is null or char_length(detail) <= 80),
  room_id    uuid references public.rooms (id) on delete set null,
  updated_at timestamptz not null default now()
);
create index presence_room_idx on public.presence (room_id) where room_id is not null;

create table public.matches (
  id        uuid primary key default gen_random_uuid(),
  room_id   uuid not null references public.rooms (id) on delete cascade,
  mode      text not null,
  state     jsonb not null default '{}'::jsonb,
  version   integer not null default 0,
  turn_user uuid references auth.users (id) on delete set null,
  deadline  timestamptz,
  finished  boolean not null default false,
  created_at timestamptz not null default now()
);
create index matches_room_idx on public.matches (room_id);
create index matches_open_idx on public.matches (deadline) where not finished;

create table public.match_events (
  match_id   uuid not null references public.matches (id) on delete cascade,
  seq        bigint not null,
  for_user   uuid references auth.users (id) on delete cascade,   -- null = todos
  data       jsonb not null,
  created_at timestamptz not null default now(),
  primary key (match_id, seq)
);

create table public.tournaments (
  id      uuid primary key default gen_random_uuid(),
  room_id uuid not null references public.rooms (id) on delete cascade,
  format  text not null check (format in ('single_elim', 'double_elim', 'round_robin', 'swiss', 'groups_then_elim')),
  seeding text not null default 'random' check (seeding in ('random', 'rating')),
  bracket jsonb not null default '{}'::jsonb,
  round   integer not null default 0,
  created_at timestamptz not null default now()
);
create unique index tournaments_room_key on public.tournaments (room_id);

create table public.escrow (
  room_id uuid not null references public.rooms (id) on delete cascade,
  user_id uuid not null references auth.users (id) on delete cascade,
  amount  integer not null check (amount > 0),
  primary key (room_id, user_id)
);

create table public.shop_items (
  id    text primary key,
  kind  text not null check (kind in ('pack', 'deck', 'poker_deck', 'card_back', 'frame', 'title', 'emblem')),
  price integer not null check (price >= 0),
  data  jsonb not null default '{}'::jsonb,
  art   text
);
create index shop_items_kind_idx on public.shop_items (kind);

create table public.shop_rotation (
  day   date primary key,
  items jsonb not null default '{}'::jsonb
);

create table public.offline_runs (
  user_id uuid not null references auth.users (id) on delete cascade,
  run_id  text not null,
  rewards jsonb not null default '{}'::jsonb,
  at      timestamptz not null default now(),
  primary key (user_id, run_id)
);
create index offline_runs_day_idx on public.offline_runs (user_id, at);

-- ---------------------------------------------------------------------------------------------
-- Tablas internas (no están en el contrato; los clientes no las usan directamente)
-- ---------------------------------------------------------------------------------------------
-- Catálogo de cartas (generado desde game/data/cards.lua con scripts/gen-catalog.lua; ver 0005).
create table public.card_catalog (
  id          text primary key,
  name        text not null,
  type        text not null,
  suit        integer not null,
  rarity      integer not null check (rarity between 1 and 4),
  set_id      text,
  cost        integer not null default 0,
  is_foil     boolean not null default false,
  is_full     boolean not null default false,
  collectible boolean not null default true
);

-- Libro de oro: todo movimiento de oro queda registrado.
create table public.gold_ledger (
  id      bigint generated always as identity primary key,
  user_id uuid not null references auth.users (id) on delete cascade,
  delta   bigint not null,
  balance bigint not null,
  reason  text not null,
  ref     text,
  at      timestamptz not null default now()
);
create index gold_ledger_user_idx on public.gold_ledger (user_id, at desc);

-- Cola de emparejamiento.
create table public.match_queue (
  user_id      uuid primary key references auth.users (id) on delete cascade,
  mode         text not null check (mode in ('duel', 'ranked')),
  rating       integer not null,
  joined_at    timestamptz not null default now(),
  matched_room uuid references public.rooms (id) on delete set null,
  matched_match uuid references public.matches (id) on delete set null
);
create index match_queue_mode_idx on public.match_queue (mode, joined_at);

-- ---------------------------------------------------------------------------------------------
-- Funciones auxiliares (privadas: no las puede llamar el cliente, salvo las usadas en las políticas)
-- ---------------------------------------------------------------------------------------------
create or replace function public._uid() returns uuid
language plpgsql stable security definer set search_path = public, extensions as $$
declare v uuid := auth.uid();
begin
  if v is null then raise exception 'not_authenticated'; end if;
  return v;
end $$;

create or replace function public._cfg(p_key text) returns jsonb
language sql stable security definer set search_path = public, extensions as $$
  select value from public.server_config where key = p_key
$$;

-- Número aleatorio [0,1) con generador criptográfico del servidor (pgcrypto).
create or replace function public._rand() returns double precision
language plpgsql volatile security definer set search_path = public, extensions as $$
declare b bytea := gen_random_bytes(6); n bigint := 0; i int;
begin
  for i in 0..5 loop n := n * 256 + get_byte(b, i); end loop;
  return n::double precision / 281474976710656.0;   -- 2^48
end $$;

-- Entero aleatorio en [1, n].
create or replace function public._rand_int(n integer) returns integer
language plpgsql volatile security definer set search_path = public, extensions as $$
begin
  if n < 1 then raise exception 'invalid_range'; end if;
  return 1 + floor(public._rand() * n)::integer;
end $$;

-- Suma (o resta) oro de forma atómica y lo anota en el libro. Falla si quedara en negativo.
create or replace function public._gold_add(p_user uuid, p_delta bigint, p_reason text, p_ref text default null)
returns bigint
language plpgsql volatile security definer set search_path = public, extensions as $$
declare v_new bigint;
begin
  update public.wallets set gold = gold + p_delta
   where user_id = p_user and gold + p_delta >= 0
   returning gold into v_new;
  if not found then
    if exists (select 1 from public.wallets where user_id = p_user) then raise exception 'insufficient_gold'; end if;
    raise exception 'wallet_missing';
  end if;
  if p_delta <> 0 then
    insert into public.gold_ledger (user_id, delta, balance, reason, ref) values (p_user, p_delta, v_new, p_reason, p_ref);
  end if;
  return v_new;
end $$;

-- Presencia efectiva: pasa a 'offline' si el último latido tiene más de 45 s.
create or replace function public._presence_json(p_user uuid) returns jsonb
language sql stable security definer set search_path = public, extensions as $$
  select coalesce(
    (select case
        when p.updated_at > now() - make_interval(secs => coalesce((public._cfg('presence_ttl_s'))::text::int, 45))
          then jsonb_build_object('where', p."where", 'detail', p.detail, 'room_id', p.room_id, 'updated_at', p.updated_at)
        else jsonb_build_object('where', 'offline', 'detail', null, 'room_id', null, 'updated_at', p.updated_at)
      end
       from public.presence p where p.user_id = p_user),
    jsonb_build_object('where', 'offline', 'detail', null, 'room_id', null, 'updated_at', null))
$$;

create or replace function public._are_friends(p_a uuid, p_b uuid) returns boolean
language sql stable security definer set search_path = public, extensions as $$
  select exists (select 1 from public.friendships f
                  where f.a = least(p_a, p_b) and f.b = greatest(p_a, p_b) and f.status = 'accepted')
$$;

create or replace function public._is_room_member(p_room uuid, p_user uuid) returns boolean
language sql stable security definer set search_path = public, extensions as $$
  select exists (select 1 from public.room_members m where m.room_id = p_room and m.user_id = p_user)
$$;

-- ¿Comparten sala (como miembros) estos dos usuarios?
create or replace function public._share_room(p_a uuid, p_b uuid) returns boolean
language sql stable security definer set search_path = public, extensions as $$
  select exists (select 1 from public.room_members x
                   join public.room_members y on y.room_id = x.room_id
                  where x.user_id = p_a and y.user_id = p_b)
$$;

create or replace function public._league_of(p_rating integer) returns text
language sql stable security definer set search_path = public, extensions as $$
  select e->>'name'
    from jsonb_array_elements(public._cfg('leagues')) e
   where (e->>'min')::int <= p_rating
   order by (e->>'min')::int desc limit 1
$$;

-- Las funciones privadas no son llamables por el cliente; las usadas en políticas RLS sí necesitan EXECUTE.
revoke all on function public._uid(), public._cfg(text), public._rand(), public._rand_int(integer),
  public._gold_add(uuid, bigint, text, text), public._presence_json(uuid), public._league_of(integer)
  from public, anon, authenticated;
revoke all on function public._are_friends(uuid, uuid), public._is_room_member(uuid, uuid), public._share_room(uuid, uuid)
  from public, anon, authenticated;
grant execute on function public._are_friends(uuid, uuid), public._is_room_member(uuid, uuid), public._share_room(uuid, uuid)
  to authenticated;

-- ---------------------------------------------------------------------------------------------
-- RLS y permisos
-- ---------------------------------------------------------------------------------------------
alter table public.profiles       enable row level security;
alter table public.wallets        enable row level security;
alter table public.collections    enable row level security;
alter table public.inventory      enable row level security;
alter table public.settings       enable row level security;
alter table public.stats_online   enable row level security;
alter table public.friendships    enable row level security;
alter table public.rooms          enable row level security;
alter table public.room_members   enable row level security;
alter table public.invites        enable row level security;
alter table public.presence       enable row level security;
alter table public.matches        enable row level security;
alter table public.match_events   enable row level security;
alter table public.tournaments    enable row level security;
alter table public.escrow         enable row level security;
alter table public.shop_items     enable row level security;
alter table public.shop_rotation  enable row level security;
alter table public.offline_runs   enable row level security;
alter table public.card_catalog   enable row level security;
alter table public.gold_ledger    enable row level security;
alter table public.match_queue    enable row level security;

revoke all on all tables in schema public from anon, authenticated;

-- profiles: lectura para cualquier usuario con sesión; el propio usuario solo edita nombre visible y foto.
grant select on public.profiles to authenticated;
grant update (display_name, avatar_path) on public.profiles to authenticated;
create policy profiles_select on public.profiles for select to authenticated using (true);
create policy profiles_update_own on public.profiles for update to authenticated
  using (id = auth.uid()) with check (id = auth.uid());

-- Datos propios (solo lectura; se escriben por RPC)
grant select on public.wallets, public.collections, public.inventory, public.settings,
  public.offline_runs, public.gold_ledger, public.escrow, public.match_queue to authenticated;
create policy wallets_select_own      on public.wallets      for select to authenticated using (user_id = auth.uid());
create policy collections_select_own  on public.collections  for select to authenticated using (user_id = auth.uid());
create policy inventory_select_own    on public.inventory    for select to authenticated using (user_id = auth.uid());
create policy settings_select_own     on public.settings     for select to authenticated using (user_id = auth.uid());
create policy offline_runs_select_own on public.offline_runs for select to authenticated using (user_id = auth.uid());
create policy gold_ledger_select_own  on public.gold_ledger  for select to authenticated using (user_id = auth.uid());
create policy escrow_select_own       on public.escrow       for select to authenticated using (user_id = auth.uid());
create policy match_queue_select_own  on public.match_queue  for select to authenticated using (user_id = auth.uid());

-- stats_online: la clasificación es pública (solo estas columnas; `data` solo por get_my_state)
grant select (user_id, rating, wins, losses) on public.stats_online to authenticated;
create policy stats_online_select on public.stats_online for select to authenticated using (true);

-- Amistades: las ve quien participa.
grant select on public.friendships to authenticated;
create policy friendships_select on public.friendships for select to authenticated
  using (a = auth.uid() or b = auth.uid());

-- Salas: las ve quien está dentro (o es anfitrión); los miembros se ven entre sí.
grant select on public.rooms, public.room_members, public.invites to authenticated;
create policy rooms_select on public.rooms for select to authenticated
  using (host = auth.uid() or public._is_room_member(id, auth.uid()));
create policy room_members_select on public.room_members for select to authenticated
  using (public._is_room_member(room_id, auth.uid()));
create policy invites_select on public.invites for select to authenticated
  using (from_user = auth.uid() or to_user = auth.uid());

-- Presencia: la propia, la de amigos y la de quien comparte sala.
grant select on public.presence to authenticated;
create policy presence_select on public.presence for select to authenticated
  using (user_id = auth.uid() or public._are_friends(auth.uid(), user_id) or public._share_room(auth.uid(), user_id));

-- Partidas: los miembros ven los metadatos, NUNCA `state` (lleva la mano del rival). El estado llega por la Edge Function.
grant select (id, room_id, mode, version, turn_user, deadline, finished, created_at) on public.matches to authenticated;
create policy matches_select on public.matches for select to authenticated
  using (public._is_room_member(room_id, auth.uid()));
-- match_events: sin acceso directo (poll lo sirve filtrado por jugador).

-- Torneos: visibles para los miembros de la sala.
grant select on public.tournaments to authenticated;
create policy tournaments_select on public.tournaments for select to authenticated
  using (public._is_room_member(room_id, auth.uid()));

-- Tienda y catálogo: lectura para todos los usuarios con sesión.
grant select on public.shop_items, public.shop_rotation, public.card_catalog to authenticated;
create policy shop_items_select    on public.shop_items    for select to authenticated using (true);
create policy shop_rotation_select on public.shop_rotation for select to authenticated using (true);
create policy card_catalog_select  on public.card_catalog  for select to authenticated using (true);

-- ---------------------------------------------------------------------------------------------
-- Storage: bucket público `avatars`; cada uno escribe solo su `<uid>.png`
-- ---------------------------------------------------------------------------------------------
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('avatars', 'avatars', true, 524288, array['image/png'])
on conflict (id) do update
  set public = true, file_size_limit = 524288, allowed_mime_types = array['image/png'];

-- El objeto se llama `<uid>.png` (también se acepta `avatars/<uid>.png` dentro del bucket).
create policy avatars_select on storage.objects for select to anon, authenticated
  using (bucket_id = 'avatars');
create policy avatars_insert_own on storage.objects for insert to authenticated
  with check (bucket_id = 'avatars' and name in (auth.uid()::text || '.png', 'avatars/' || auth.uid()::text || '.png'));
create policy avatars_update_own on storage.objects for update to authenticated
  using (bucket_id = 'avatars' and name in (auth.uid()::text || '.png', 'avatars/' || auth.uid()::text || '.png'))
  with check (bucket_id = 'avatars' and name in (auth.uid()::text || '.png', 'avatars/' || auth.uid()::text || '.png'));
create policy avatars_delete_own on storage.objects for delete to authenticated
  using (bucket_id = 'avatars' and name in (auth.uid()::text || '.png', 'avatars/' || auth.uid()::text || '.png'));

-- ---------------------------------------------------------------------------------------------
-- Alta de cuenta: perfil, monedero, colección inicial, inventario, ajustes, estadísticas y presencia
-- ---------------------------------------------------------------------------------------------
create or replace function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = public, extensions as $$
declare
  v_name   text;
  v_try    int := 0;
  v_gold   bigint := coalesce((public._cfg('starter_gold'))::text::bigint, 150);
  v_gift   jsonb := coalesce(public._cfg('starter_gift'), '{}'::jsonb);
  v_mazo   jsonb := coalesce(public._cfg('starter_mazo'), '[]'::jsonb);
  v_start  int   := coalesce((public._cfg('elo')->>'start')::int, 1000);
begin
  -- nombre pedido al registrarse (opcional) o uno provisional: u_xxxxxxxx
  v_name := lower(coalesce(new.raw_user_meta_data->>'username', ''));
  if v_name !~ '^[a-z0-9_]{3,16}$'
     or v_name in (select jsonb_array_elements_text(public._cfg('reserved_usernames')))
     or exists (select 1 from public.profiles where username = v_name) then
    v_name := null;
  end if;
  loop
    if v_name is null then
      v_name := 'u_' || substr(encode(gen_random_bytes(4), 'hex'), 1, 8);
    end if;
    begin
      insert into public.profiles (id, username, display_name) values (new.id, v_name, v_name);
      exit;
    exception when unique_violation then
      v_try := v_try + 1;
      v_name := null;
      if v_try > 8 then raise; end if;
    end;
  end loop;

  insert into public.wallets (user_id, gold) values (new.id, v_gold);
  if v_gold > 0 then
    insert into public.gold_ledger (user_id, delta, balance, reason) values (new.id, v_gold, v_gold, 'signup');
  end if;
  insert into public.collections (user_id, card_id, count)
    select new.id, k, v::int from jsonb_each_text(v_gift) as t(k, v);
  insert into public.inventory (user_id, decks, cosmetics) values (
    new.id,
    jsonb_build_object('decks', jsonb_build_object('starter', true),
                       'pokerDecks', jsonb_build_object('clasica', true),
                       'mazo', v_mazo, 'deck', 'starter', 'poker', 'clasica'),
    jsonb_build_object('owned', jsonb_build_object('frame', '{}'::jsonb, 'title', '{}'::jsonb,
                                                   'card_back', '{}'::jsonb, 'emblem', '{}'::jsonb),
                       'equipped', '{}'::jsonb));
  insert into public.settings (user_id, data) values (new.id, '{}'::jsonb);
  insert into public.stats_online (user_id, rating) values (new.id, v_start);
  insert into public.presence (user_id, "where") values (new.id, 'offline');
  return new;
end $$;

revoke all on function public.handle_new_user() from public, anon, authenticated;

create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.handle_new_user();
