-- Vesperal Online · 0024 · Cosméticos equipados (0023) en perfiles, amigos y salas
-- get_profile, friends_list y room_state (vía _room_state_json, que usan también room_create/join/kick/set_* y los torneos)
-- devuelven, además de frame_item y title_item, los campos nuevos de 0023: emblem_item, card_back_item y background_item, y
-- el objeto `cosmetics` = {frame, title, card_back, emblem, background} (_cosmetics_json, el mismo de get_cosmetics).
-- Misma firma y mismo resto de campos: los clientes antiguos no notan nada.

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

create or replace function public.friends_list() returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare
  v_me  uuid := public._uid();
  v_out jsonb;
begin
  select coalesce(jsonb_agg(r.j order by r.o1, r.o2, r.uname), '[]'::jsonb) into v_out
    from (
      select case when f.status = 'pending' and f.requested_by <> v_me then 0
                  when f.status = 'pending' then 2 else 1 end as o1,
             case when (public._presence_json(p.id)->>'where') = 'offline' then 1 else 0 end as o2,
             p.username::text as uname,
             jsonb_build_object(
               'user_id', p.id, 'username', p.username::text, 'display_name', p.display_name,
               'avatar_path', p.avatar_path, 'frame_item', p.frame_item, 'title_item', p.title_item,
               'emblem_item', p.emblem_item, 'card_back_item', p.card_back_item, 'background_item', p.background_item,
               'cosmetics', public._cosmetics_json(p.id),
               'status', f.status,
               'direction', case when f.status = 'accepted' then 'friend'
                                 when f.requested_by = v_me then 'outgoing' else 'incoming' end,
               'presence', public._presence_json(p.id),
               'joinable', f.status = 'accepted'
                 and (public._presence_json(p.id)->>'where') = 'lobby'
                 and exists (select 1 from public.rooms r
                              where r.id = (public._presence_json(p.id)->>'room_id')::uuid
                                and r.status = 'lobby'
                                and (select count(*) from public.room_members m where m.room_id = r.id) < r.max_players)
             ) as j
        from public.friendships f
        join public.profiles p on p.id = case when f.a = v_me then f.b else f.a end
       where (f.a = v_me or f.b = v_me) and f.status in ('accepted', 'pending')
    ) r;
  return v_out;
end $$;

create or replace function public._room_state_json(p_room uuid, p_user uuid) returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare v jsonb;
begin
  select jsonb_build_object(
    'room', jsonb_build_object('id', r.id, 'code', r.code, 'mode', r.mode, 'host', r.host, 'rules', r.rules,
                               'bet', r.bet, 'status', r.status, 'max_players', r.max_players, 'created_at', r.created_at),
    'members', (select coalesce(jsonb_agg(jsonb_build_object(
                  'user_id', m.user_id, 'username', p.username::text, 'display_name', p.display_name,
                  'avatar_path', p.avatar_path, 'frame_item', p.frame_item, 'title_item', p.title_item,
                  'emblem_item', p.emblem_item, 'card_back_item', p.card_back_item, 'background_item', p.background_item,
                  'cosmetics', public._cosmetics_json(p.id),
                  'team', m.team, 'seat', m.seat, 'ready', m.ready, 'is_host', m.user_id = r.host,
                  'presence', public._presence_json(m.user_id)) order by m.seat), '[]'::jsonb)
                  from public.room_members m join public.profiles p on p.id = m.user_id
                 where m.room_id = r.id),
    'match_id', (select x.id from public.matches x where x.room_id = r.id order by x.created_at desc limit 1),
    'tournament_id', (select t.id from public.tournaments t where t.room_id = r.id),
    'my_match_id', coalesce(
        (select x.id from public.matches x where x.room_id = r.id and not x.finished order by x.created_at desc limit 1),
        (select x.id from public.matches x
           join public.rooms cr on cr.id = x.room_id
           join public.room_members cm on cm.room_id = cr.id and cm.user_id = p_user
          where cr.rules->>'tournament_room' = r.id::text and not x.finished
          order by x.created_at desc limit 1)),
    'escrow_total', (select coalesce(sum(e.amount), 0) from public.escrow e where e.room_id = r.id),
    'server_time', now())
    into v
    from public.rooms r where r.id = p_room;
  return v;
end $$;

revoke all on function public._room_state_json(uuid, uuid) from public, anon, authenticated;
revoke all on function public.get_profile(uuid), public.friends_list() from public, anon;
grant execute on function public.get_profile(uuid), public.friends_list() to authenticated;
