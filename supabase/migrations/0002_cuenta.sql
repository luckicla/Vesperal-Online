-- Vesperal Online · 0002 · Cuenta: claim_username, search_users, get_profile (+ leaderboard)
-- Errores: not_authenticated, invalid_username, username_reserved, username_taken, username_cooldown, not_found

-- Relación de amistad vista desde p_me hacia p_other: none | accepted | pending_out | pending_in | blocked | blocked_by
create or replace function public._friendship_of(p_me uuid, p_other uuid) returns text
language sql stable security definer set search_path = public, extensions as $$
  select coalesce(
    (select case
        when f.status = 'accepted' then 'accepted'
        when f.status = 'pending' and f.requested_by = p_me then 'pending_out'
        when f.status = 'pending' then 'pending_in'
        when f.status = 'blocked' and f.requested_by = p_me then 'blocked'
        else 'blocked_by'
      end
       from public.friendships f
      where f.a = least(p_me, p_other) and f.b = greatest(p_me, p_other)),
    'none')
$$;
revoke all on function public._friendship_of(uuid, uuid) from public, anon, authenticated;

-- claim_username(name): fija el nombre de usuario (único, 3-16, a-z 0-9 _). Se puede cambiar cada 7 días
-- (el primer cambio desde el nombre provisional u_xxxxxxxx es libre).
create or replace function public.claim_username(name text) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_uid  uuid := public._uid();
  v_new  text := lower(btrim(coalesce(claim_username.name, '')));
  v_cur  public.profiles%rowtype;
begin
  if v_new !~ '^[a-z0-9_]{3,16}$' then raise exception 'invalid_username'; end if;
  if v_new in (select jsonb_array_elements_text(public._cfg('reserved_usernames'))) then
    raise exception 'username_reserved';
  end if;
  select * into v_cur from public.profiles p where p.id = v_uid for update;
  if not found then raise exception 'not_found'; end if;
  if v_cur.username::text = v_new then
    return jsonb_build_object('id', v_uid, 'username', v_cur.username::text);
  end if;
  if v_cur.username::text !~ '^u_[0-9a-f]{8}$' and v_cur.username_changed_at is not null
     and v_cur.username_changed_at > now() - interval '7 days' then
    raise exception 'username_cooldown';
  end if;
  begin
    update public.profiles p
       set username = v_new,
           username_changed_at = now(),
           display_name = case when p.display_name is null or p.display_name = p.username::text then v_new else p.display_name end
     where p.id = v_uid;
  exception when unique_violation then
    raise exception 'username_taken';
  end;
  return jsonb_build_object('id', v_uid, 'username', v_new);
end $$;

-- search_users(prefix, limit): autocompletado por prefijo del nombre de usuario (mínimo 2 letras, máx. 20 resultados).
-- Devuelve [{id, username, display_name, avatar_path, presence:{where,detail,room_id,updated_at}, friendship, is_friend}].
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
  -- '_' y '%' son comodines de LIKE: se escapan (los nombres llevan '_')
  v_pat := replace(replace(replace(v_p, '\', '\\'), '%', '\%'), '_', '\_') || '%';
  select coalesce(jsonb_agg(r.j order by r.uname), '[]'::jsonb) into v_out
    from (
      select p.username::text as uname,
             jsonb_build_object(
               'id', p.id, 'username', p.username::text, 'display_name', p.display_name,
               'avatar_path', p.avatar_path,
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

-- get_profile(user_id): perfil público + estadísticas online.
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
           'created_at', p.created_at,
           'friendship', v_rel,
           'is_friend', v_rel = 'accepted',
           'presence', public._presence_json(p.id),
           'stats', jsonb_build_object('rating', s.rating, 'wins', s.wins, 'losses', s.losses,
                                       'league', public._league_of(s.rating)))
    into v_out
    from public.profiles p
    left join public.stats_online s on s.user_id = p.id
   where p.id = v_id;
  if v_out is null then raise exception 'not_found'; end if;
  return v_out;
end $$;

-- leaderboard(limit, offset): clasificación por puntuación (solo quien ha jugado alguna partida online).
-- [{rank, id, username, display_name, avatar_path, rating, wins, losses, league}]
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
               'league', public._league_of(s.rating)) as j
        from public.stats_online s
        join public.profiles p on p.id = s.user_id
       where s.wins + s.losses > 0
       order by s.rating desc, s.wins desc, p.username::text
       limit v_n offset v_o
    ) r;
  return v_out;
end $$;

revoke all on function public.claim_username(text), public.search_users(text, integer),
  public.get_profile(uuid), public.leaderboard(integer, integer) from public, anon, authenticated;
grant execute on function public.claim_username(text), public.search_users(text, integer),
  public.get_profile(uuid), public.leaderboard(integer, integer) to authenticated;
