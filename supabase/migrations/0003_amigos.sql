-- Vesperal Online · 0003 · Amigos y presencia: friend_request, friend_respond, friend_remove, friends_list, heartbeat
-- Errores: not_authenticated, invalid_user, not_found, blocked, friend_limit, request_limit, no_request, invalid_where, not_in_room

-- friend_request(user_id): envía una solicitud. Si el otro ya te había pedido amistad, se acepta directamente.
-- Devuelve {status: 'pending' | 'accepted'}.
create or replace function public.friend_request(user_id uuid) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_me  uuid := public._uid();
  v_to  uuid := friend_request.user_id;
  v_a   uuid;
  v_b   uuid;
  v_row public.friendships%rowtype;
begin
  if v_to is null or v_to = v_me then raise exception 'invalid_user'; end if;
  if not exists (select 1 from public.profiles p where p.id = v_to) then raise exception 'not_found'; end if;
  v_a := least(v_me, v_to); v_b := greatest(v_me, v_to);
  select * into v_row from public.friendships f where f.a = v_a and f.b = v_b for update;
  if found then
    if v_row.status = 'accepted' then return jsonb_build_object('status', 'accepted'); end if;
    if v_row.status = 'blocked' then raise exception 'blocked'; end if;
    if v_row.requested_by = v_me then return jsonb_build_object('status', 'pending'); end if;
    -- el otro ya la había pedido: se acepta
    update public.friendships f set status = 'accepted' where f.a = v_a and f.b = v_b;
    return jsonb_build_object('status', 'accepted');
  end if;
  if (select count(*) from public.friendships f
       where (f.a = v_me or f.b = v_me) and f.status = 'accepted') >= 200 then raise exception 'friend_limit'; end if;
  if (select count(*) from public.friendships f
       where f.requested_by = v_me and f.status = 'pending') >= 50 then raise exception 'request_limit'; end if;
  insert into public.friendships (a, b, status, requested_by) values (v_a, v_b, 'pending', v_me);
  return jsonb_build_object('status', 'pending');
end $$;

-- friend_respond(user_id, accept): responde a la solicitud que te envió user_id.
create or replace function public.friend_respond(user_id uuid, accept boolean) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_me  uuid := public._uid();
  v_fr  uuid := friend_respond.user_id;
  v_a   uuid;
  v_b   uuid;
  v_row public.friendships%rowtype;
begin
  if v_fr is null or v_fr = v_me then raise exception 'invalid_user'; end if;
  v_a := least(v_me, v_fr); v_b := greatest(v_me, v_fr);
  select * into v_row from public.friendships f where f.a = v_a and f.b = v_b for update;
  if not found or v_row.status <> 'pending' or v_row.requested_by <> v_fr then raise exception 'no_request'; end if;
  if coalesce(friend_respond.accept, false) then
    if (select count(*) from public.friendships f
         where (f.a = v_me or f.b = v_me) and f.status = 'accepted') >= 200 then raise exception 'friend_limit'; end if;
    update public.friendships f set status = 'accepted' where f.a = v_a and f.b = v_b;
    return jsonb_build_object('status', 'accepted');
  end if;
  delete from public.friendships f where f.a = v_a and f.b = v_b;
  return jsonb_build_object('status', 'none');
end $$;

-- friend_remove(user_id): quita a un amigo o cancela/rechaza una solicitud (en cualquier sentido).
create or replace function public.friend_remove(user_id uuid) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_me uuid := public._uid();
  v_ot uuid := friend_remove.user_id;
begin
  if v_ot is null or v_ot = v_me then raise exception 'invalid_user'; end if;
  delete from public.friendships f
   where f.a = least(v_me, v_ot) and f.b = greatest(v_me, v_ot) and f.status in ('accepted', 'pending');
  -- las invitaciones pendientes entre los dos dejan de valer
  update public.invites i set status = 'expired'
   where i.status = 'pending'
     and ((i.from_user = v_me and i.to_user = v_ot) or (i.from_user = v_ot and i.to_user = v_me));
  return jsonb_build_object('status', 'none');
end $$;

-- friends_list(): amigos y solicitudes, con foto y presencia.
-- [{user_id, username, display_name, avatar_path, frame_item, title_item, status: 'accepted'|'pending',
--   direction: 'friend'|'incoming'|'outgoing', presence:{where,detail,room_id,updated_at}, joinable}]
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

-- heartbeat(where, detail, room_id): latido de presencia (caduca a los 45 s).
-- where: launcher | offline | online | lobby | match. Devuelve {server_time, invites} (invitaciones pendientes).
create or replace function public.heartbeat("where" text, detail text default null, room_id uuid default null) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_me    uuid := public._uid();
  v_where text := lower(btrim(coalesce(heartbeat."where", '')));
  v_room  uuid := heartbeat.room_id;
  v_det   text := left(heartbeat.detail, 80);
  v_inv   integer;
begin
  if v_where not in ('launcher', 'offline', 'online', 'lobby', 'match') then raise exception 'invalid_where'; end if;
  if v_room is not null and not public._is_room_member(v_room, v_me) then raise exception 'not_in_room'; end if;
  insert into public.presence as p (user_id, "where", detail, room_id, updated_at)
    values (v_me, v_where, v_det, v_room, now())
    on conflict (user_id) do update
      set "where" = excluded."where", detail = excluded.detail, room_id = excluded.room_id, updated_at = now();
  select count(*) into v_inv from public.invites i
   where i.to_user = v_me and i.status = 'pending'
     and i.created_at > now() - make_interval(secs => coalesce((public._cfg('invite_ttl_s'))::text::int, 600));
  return jsonb_build_object('server_time', now(), 'invites', v_inv);
end $$;

revoke all on function public.friend_request(uuid), public.friend_respond(uuid, boolean), public.friend_remove(uuid),
  public.friends_list(), public.heartbeat(text, text, uuid) from public, anon, authenticated;
grant execute on function public.friend_request(uuid), public.friend_respond(uuid, boolean), public.friend_remove(uuid),
  public.friends_list(), public.heartbeat(text, text, uuid) to authenticated;
