-- Vesperal Online · 0035 · Perfil público con cosméticos para todo el mundo (juego y launcher)
--
-- Por qué: los cosméticos equipados ya se guardaban (profiles.*_item) y get_profile / get_cosmetics los devolvían, pero
--   * solo había ids sueltos ("frame:brasas"): para enseñar el nombre, la rareza o el palo de un título o de una frase hacía falta
--     el catálogo entero de la tienda (get_shop), que el launcher no tiene y el juego solo carga dentro de la Tienda;
--   * la clasificación (leaderboard) y la búsqueda (search_users) no traían ningún cosmético;
--   * todas pedían sesión: el launcher sin cuenta no podía ver ningún perfil;
--   * get_profile devolvía la presencia (con la sala) de cualquiera, también de quien no es tu amigo.
--
-- Qué añade (todo security definer, campos públicos escritos uno a uno: nunca correo, oro, colección, ajustes ni inventario):
--   get_public_profile(user_id uuid default null, username text default null) -> {
--       id, username, display_name, avatar_path, created_at, is_bot,
--       cosmetics: {frame, title, card_back, emblem, background, poker_back, foil_style, nameplate, entry_fx, win_fx, phrase},
--       items: {"<id equipado>": {id, kind, name, text, rarity, suit, style}}    (solo los equipados, del catálogo shop_items)
--       stats: {rating, wins, losses, games, win_pct, league, rank}           (rank = puesto en la clasificación o null)
--       friendship, is_friend, is_self, presence                               (solo con sesión; presencia solo propia, de amigos
--                                                                                o de quien comparte sala)
--   }
--   Se busca por id o por nombre de usuario exacto (sin distinguir mayúsculas). Sin sesión (clave anon pública) también funciona,
--   con friendship = 'none' y sin presencia. Quien te ha bloqueado: not_found.
--   get_public_profiles(user_ids jsonb) -> {"<uid>": {id, username, display_name, avatar_path, cosmetics, stats:{rating, league}}}
--   (hasta 50; para listas: clasificación, salas, rivales). Sin quien te bloqueó.
--   leaderboard y search_users (misma firma) ganan `cosmetics` en cada fila.
--   get_profile (misma firma) gana `items` y `stats.rank`, y deja de enseñar la presencia de quien no es amigo ni comparte sala.

-- Nombre, texto, rareza y palo de los cosméticos equipados de un jugador (del catálogo). {} si no lleva nada.
create or replace function public._cosmetic_items_json(p_user uuid) returns jsonb
language sql stable security definer set search_path = public, extensions as $$
  select coalesce(jsonb_object_agg(si.id, jsonb_build_object(
           'id', si.id, 'kind', si.kind, 'name', si.data->>'name', 'text', si.data->>'text',
           'rarity', si.data->'rarity', 'suit', si.data->'suit', 'style', si.data->>'style')), '{}'::jsonb)
    from public.shop_items si
   where si.id in (select v from jsonb_each_text(coalesce(public._cosmetics_json(p_user), '{}'::jsonb)) e(k, v) where v is not null)
$$;

-- Estadísticas públicas (las de la clasificación) de un jugador.
create or replace function public._public_stats_json(p_user uuid) returns jsonb
language sql stable security definer set search_path = public, extensions as $$
  select jsonb_build_object(
           'rating', coalesce(s.rating, 1000), 'wins', coalesce(s.wins, 0), 'losses', coalesce(s.losses, 0),
           'games', coalesce(s.wins, 0) + coalesce(s.losses, 0),
           'win_pct', case when coalesce(s.wins, 0) + coalesce(s.losses, 0) > 0
                           then round(s.wins * 100.0 / (s.wins + s.losses)) else 0 end,
           'league', public._league_of(coalesce(s.rating, 1000)),
           'rank', case when s.user_id is not null and s.wins + s.losses > 0 then
                     (select count(*) + 1 from public.stats_online o join public.profiles op on op.id = o.user_id
                       where o.wins + o.losses > 0
                         and (o.rating > s.rating
                              or (o.rating = s.rating and o.wins > s.wins)
                              or (o.rating = s.rating and o.wins = s.wins and op.username::text < p.username::text)))
                   end)
    from public.profiles p
    left join public.stats_online s on s.user_id = p.id
   where p.id = p_user
$$;

-- ¿Puede p_me ver la presencia de p_other? (la propia, la de amigos y la de quien comparte sala; como la RLS de presence)
create or replace function public._can_see_presence(p_me uuid, p_other uuid) returns boolean
language sql stable security definer set search_path = public, extensions as $$
  select p_me is not null and (p_me = p_other or public._are_friends(p_me, p_other) or public._share_room(p_me, p_other))
$$;

create or replace function public.get_public_profile(user_id uuid default null, username text default null) returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare
  v_me   uuid := auth.uid();                    -- puede ser null (clave anon)
  v_id   uuid := get_public_profile.user_id;
  v_name text := lower(btrim(coalesce(get_public_profile.username, '')));
  v_rel  text := 'none';
  v_out  jsonb;
begin
  if v_id is null then
    if v_name = '' then
      if v_me is null then raise exception 'not_found'; end if;
      v_id := v_me;                               -- sin argumentos: el propio
    else
      v_name := regexp_replace(v_name, '^@', '');
      select p.id into v_id from public.profiles p where lower(p.username::text) = v_name;
      if v_id is null then raise exception 'not_found'; end if;
    end if;
  end if;
  if v_me is not null then
    v_rel := case when v_me = v_id then 'self' else public._friendship_of(v_me, v_id) end;
    if v_rel = 'blocked_by' then raise exception 'not_found'; end if;
  end if;
  select jsonb_build_object(
           'id', p.id, 'username', p.username::text, 'display_name', p.display_name,
           'avatar_path', p.avatar_path, 'created_at', p.created_at, 'is_bot', p.is_bot,
           'cosmetics', coalesce(public._cosmetics_json(p.id), '{}'::jsonb),
           'items', public._cosmetic_items_json(p.id),
           'stats', public._public_stats_json(p.id),
           'friendship', case when v_rel = 'self' then 'none' else v_rel end,
           'is_friend', v_rel = 'accepted',
           'is_self', v_rel = 'self',
           'presence', case when public._can_see_presence(v_me, p.id) then public._presence_json(p.id) end)
    into v_out
    from public.profiles p
   where p.id = v_id;
  if v_out is null then raise exception 'not_found'; end if;
  return v_out;
end $$;

create or replace function public.get_public_profiles(user_ids jsonb) returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare
  v_me  uuid := auth.uid();
  v_out jsonb := '{}'::jsonb;
  r     record;
begin
  if user_ids is null or jsonb_typeof(user_ids) <> 'array' then raise exception 'invalid_data'; end if;
  if jsonb_array_length(user_ids) > 50 then raise exception 'invalid_data'; end if;
  for r in
    select p.id, p.username, p.display_name, p.avatar_path, s.rating
      from public.profiles p
      left join public.stats_online s on s.user_id = p.id
     where p.id in (select distinct x::uuid from jsonb_array_elements_text(user_ids) x where x ~ '^[0-9a-fA-F-]{36}$')
  loop
    if v_me is not null and public._friendship_of(v_me, r.id) = 'blocked_by' then continue; end if;
    v_out := v_out || jsonb_build_object(r.id::text, jsonb_build_object(
      'id', r.id, 'username', r.username::text, 'display_name', r.display_name, 'avatar_path', r.avatar_path,
      'cosmetics', coalesce(public._cosmetics_json(r.id), '{}'::jsonb),
      'stats', jsonb_build_object('rating', coalesce(r.rating, 1000), 'league', public._league_of(coalesce(r.rating, 1000)))));
  end loop;
  return v_out;
end $$;

-- get_profile: igual que en 0024 + items y stats.rank; la presencia solo de amigos, de quien comparte sala y la propia.
create or replace function public.get_profile(user_id uuid) returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare
  v_me  uuid := public._uid();
  v_id  uuid := get_profile.user_id;
  v_rel text;
  v_out jsonb;
begin
  v_rel := public._friendship_of(v_me, v_id);
  if v_rel = 'blocked_by' then raise exception 'not_found'; end if;
  select jsonb_build_object(
           'id', p.id, 'username', p.username::text, 'display_name', p.display_name,
           'avatar_path', p.avatar_path, 'frame_item', p.frame_item, 'title_item', p.title_item,
           'emblem_item', p.emblem_item, 'card_back_item', p.card_back_item, 'background_item', p.background_item,
           'cosmetics', public._cosmetics_json(p.id),
           'items', public._cosmetic_items_json(p.id),
           'created_at', p.created_at,
           'friendship', v_rel,
           'is_friend', v_rel = 'accepted',
           'presence', case when public._can_see_presence(v_me, p.id) then public._presence_json(p.id)
                            else jsonb_build_object('where', 'offline', 'detail', null, 'room_id', null, 'updated_at', null) end,
           'stats', jsonb_build_object('rating', s.rating, 'wins', s.wins, 'losses', s.losses,
                                       'league', public._league_of(s.rating),
                                       'rank', public._public_stats_json(p.id)->'rank'))
    into v_out
    from public.profiles p
    left join public.stats_online s on s.user_id = p.id
   where p.id = v_id;
  if v_out is null then raise exception 'not_found'; end if;
  return v_out;
end $$;

-- leaderboard: igual que en 0002 + cosmetics.
create or replace function public.leaderboard("limit" integer default 50, "offset" integer default 0) returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare
  v_n   integer := least(greatest(coalesce(leaderboard."limit", 50), 1), 100);
  v_o   integer := greatest(coalesce(leaderboard."offset", 0), 0);
  v_out jsonb;
begin
  perform public._uid();
  select coalesce(jsonb_agg(r.j order by r.rk), '[]'::jsonb) into v_out
    from (
      select row_number() over (order by s.rating desc, s.wins desc, p.username::text) as rk,
             jsonb_build_object(
               'rank', row_number() over (order by s.rating desc, s.wins desc, p.username::text),
               'id', p.id, 'username', p.username::text, 'display_name', p.display_name,
               'avatar_path', p.avatar_path, 'rating', s.rating, 'wins', s.wins, 'losses', s.losses,
               'league', public._league_of(s.rating),
               'cosmetics', coalesce(public._cosmetics_json(p.id), '{}'::jsonb)) as j
        from public.stats_online s
        join public.profiles p on p.id = s.user_id
       where s.wins + s.losses > 0
       order by s.rating desc, s.wins desc, p.username::text
       limit v_n offset v_o
    ) r;
  return v_out;
end $$;

-- search_users: igual que en 0002 + cosmetics.
create or replace function public.search_users(prefix text, "limit" integer default 10) returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare
  v_uid   uuid := public._uid();
  v_p     text := lower(btrim(coalesce(search_users.prefix, '')));
  v_n     integer := least(greatest(coalesce(search_users."limit", 10), 1), 20);
  v_pat   text;
  v_out   jsonb;
begin
  if char_length(v_p) < 2 or char_length(v_p) > 16 then return '[]'::jsonb; end if;
  v_pat := replace(replace(replace(v_p, '\', '\\'), '%', '\%'), '_', '\_') || '%';
  select coalesce(jsonb_agg(r.j order by r.uname), '[]'::jsonb) into v_out
    from (
      select p.username::text as uname,
             jsonb_build_object(
               'id', p.id, 'username', p.username::text, 'display_name', p.display_name,
               'avatar_path', p.avatar_path,
               'cosmetics', coalesce(public._cosmetics_json(p.id), '{}'::jsonb),
               'presence', public._presence_json(p.id),
               'friendship', public._friendship_of(v_uid, p.id),
               'is_friend', public._friendship_of(v_uid, p.id) = 'accepted') as j
        from public.profiles p
       where lower(p.username::text) like v_pat escape '\'
         and p.id <> v_uid
         and public._friendship_of(v_uid, p.id) <> 'blocked_by'
       order by p.username::text
       limit v_n
    ) r;
  return v_out;
end $$;

-- ---------------------------------------------------------------------------------------------
-- Permisos
-- ---------------------------------------------------------------------------------------------
revoke all on function public._cosmetic_items_json(uuid), public._public_stats_json(uuid), public._can_see_presence(uuid, uuid)
  from public, anon, authenticated;
revoke all on function public.get_public_profile(uuid, text), public.get_public_profiles(jsonb) from public;
grant execute on function public.get_public_profile(uuid, text), public.get_public_profiles(jsonb) to anon, authenticated;
revoke all on function public.get_profile(uuid), public.leaderboard(integer, integer), public.search_users(text, integer)
  from public, anon;
grant execute on function public.get_profile(uuid), public.leaderboard(integer, integer), public.search_users(text, integer)
  to authenticated;
