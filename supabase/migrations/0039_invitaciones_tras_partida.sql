-- Vesperal Online · 0039 · Invitaciones después de una partida y aviso de trueques en el latido
--
-- Error: «invito a alguien a una sala, jugamos y al terminar ya no me deja volver a invitarlo».
--   La causa principal estaba en el cliente (online/social.lua guardaba «Invitado» por jugador durante 10 minutos, sin mirar la sala,
--   así que en la sala nueva el amigo seguía saliendo como «Invitado» y sin botón Invitar). En el servidor había dos restos que
--   lo empeoraban y que se arreglan aquí:
--   * Las invitaciones pendientes de una sala que ya empezó (o terminó) seguían 'pending' hasta caducar: heartbeat las contaba
--     (el aviso rojo de invitaciones no se apagaba y el cliente pedía my_invites sin parar, que no devolvía ninguna).
--     Ahora, al salir una sala del estado 'lobby', sus invitaciones pendientes pasan a 'expired' (disparador) y heartbeat solo
--     cuenta las de salas previas.
--   * invite_send a una sala que ya no está en 'lobby' sigue dando room_not_lobby (correcto); el cliente ya no usa esa sala.
-- Además heartbeat devuelve `trades`: cuántos trueques abiertos te han propuesto (0038), para el aviso del panel de amigos.

create or replace function public._room_expire_invites() returns trigger
language plpgsql security definer set search_path = public, extensions as $$
begin
  if old.status = 'lobby' and new.status <> 'lobby' then
    update public.invites i set status = 'expired' where i.room_id = new.id and i.status = 'pending';
  end if;
  return new;
end $$;
revoke all on function public._room_expire_invites() from public, anon, authenticated;

drop trigger if exists rooms_expire_invites on public.rooms;
create trigger rooms_expire_invites after update of status on public.rooms
  for each row execute function public._room_expire_invites();

-- Las que ya estaban colgadas de salas en partida o terminadas
update public.invites i set status = 'expired'
 where i.status = 'pending' and exists (select 1 from public.rooms r where r.id = i.room_id and r.status <> 'lobby');

-- heartbeat: igual que en 0003, pero solo cuenta invitaciones a salas previas y añade `trades`.
create or replace function public.heartbeat("where" text, detail text default null, room_id uuid default null) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_me    uuid := public._uid();
  v_where text := lower(btrim(coalesce(heartbeat."where", '')));
  v_room  uuid := heartbeat.room_id;
  v_det   text := left(heartbeat.detail, 80);
  v_inv   integer;
  v_tr    integer := 0;
begin
  if v_where not in ('launcher', 'offline', 'online', 'lobby', 'match') then raise exception 'invalid_where'; end if;
  if v_room is not null and not public._is_room_member(v_room, v_me) then raise exception 'not_in_room'; end if;
  insert into public.presence as p (user_id, "where", detail, room_id, updated_at)
    values (v_me, v_where, v_det, v_room, now())
    on conflict (user_id) do update
      set "where" = excluded."where", detail = excluded.detail, room_id = excluded.room_id, updated_at = now();
  select count(*) into v_inv from public.invites i join public.rooms r on r.id = i.room_id and r.status = 'lobby'
   where i.to_user = v_me and i.status = 'pending'
     and i.created_at > now() - make_interval(secs => coalesce((public._cfg('invite_ttl_s'))::text::int, 600));
  begin
    v_tr := public._trade_incoming_count(v_me);
  exception when undefined_function then v_tr := 0;
  end;
  return jsonb_build_object('server_time', now(), 'invites', v_inv, 'trades', v_tr);
end $$;

revoke all on function public.heartbeat(text, text, uuid) from public, anon, authenticated;
grant execute on function public.heartbeat(text, text, uuid) to authenticated;
