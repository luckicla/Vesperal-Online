-- Vesperal Online · 0007 · Emparejamiento: queue_join, queue_leave, queue_poll
-- Modos de cola: ranked (1 contra 1 con Elo) y duel (partida rápida sin apuesta, normas por defecto).
-- La cola empareja por puntuación: la ventana empieza en ±100 y crece 25 puntos por segundo de espera hasta ±600
-- (server_config.queue). Cada vez que alguien hace queue_join o queue_poll se intenta emparejar.
-- Errores: not_authenticated, invalid_mode, mode_not_available, already_in_match, deck_invalid, deck_rarity

-- Intenta emparejar a p_user con el mejor rival que haya en la cola. Si lo logra, crea la sala (ya en juego) y la partida.
create or replace function public._queue_try_match(p_user uuid) returns void
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_cfg   jsonb := public._cfg('queue');
  v_me    public.match_queue%rowtype;
  v_opp   public.match_queue%rowtype;
  v_wme   numeric;
  v_rules jsonb;
  v_room  uuid;
  v_match uuid;
  v_host  uuid;
  v_guest uuid;
  v_spec_h jsonb;
  v_spec_g jsonb;
begin
  select * into v_me from public.match_queue q where q.user_id = p_user for update;
  if not found or v_me.matched_room is not null then return; end if;
  v_wme := least((v_cfg->>'window_max')::numeric,
                 (v_cfg->>'window_base')::numeric + (v_cfg->>'window_per_sec')::numeric * extract(epoch from (now() - v_me.joined_at)));
  select * into v_opp from public.match_queue q
   where q.mode = v_me.mode and q.user_id <> p_user and q.matched_room is null
     and abs(q.rating - v_me.rating) <= greatest(v_wme,
           least((v_cfg->>'window_max')::numeric,
                 (v_cfg->>'window_base')::numeric + (v_cfg->>'window_per_sec')::numeric * extract(epoch from (now() - q.joined_at))))
   order by abs(q.rating - v_me.rating), q.joined_at
   limit 1 for update skip locked;
  if not found then return; end if;

  -- anfitrión = quien lleva más tiempo esperando
  if v_opp.joined_at < v_me.joined_at then v_host := v_opp.user_id; v_guest := v_me.user_id;
  else v_host := v_me.user_id; v_guest := v_opp.user_id; end if;
  v_rules := public._rules_clean(v_me.mode, '{}'::jsonb, 0);
  begin
    v_spec_h := public._member_spec(v_host, v_rules) || jsonb_build_object('seat', 1, 'team', 1);
    v_spec_g := public._member_spec(v_guest, v_rules) || jsonb_build_object('seat', 2, 'team', 2);
  exception when others then
    -- el mazo de alguno dejó de valer: sale de la cola (el otro sigue esperando)
    if p_user = v_host then
      delete from public.match_queue q where q.user_id = v_guest;
    else
      delete from public.match_queue q where q.user_id = v_host;
    end if;
    return;
  end;
  insert into public.rooms (code, mode, host, rules, bet, status, max_players)
    values (public._gen_room_code(), v_me.mode, v_host, v_rules, 0, 'playing', 2) returning id into v_room;
  insert into public.room_members (room_id, user_id, team, seat, ready)
    values (v_room, v_host, 1, 1, true), (v_room, v_guest, 2, 2, true);
  insert into public.matches (room_id, mode, state, version)
    values (v_room, v_me.mode, jsonb_build_object('init', false, 'rules', v_rules, 'specs', jsonb_build_array(v_spec_h, v_spec_g)), 0)
    returning id into v_match;
  update public.match_queue q set matched_room = v_room, matched_match = v_match where q.user_id in (v_host, v_guest);
  insert into public.presence as p (user_id, "where", room_id, updated_at)
    select u, 'match', v_room, now() from unnest(array[v_host, v_guest]) u
    on conflict (user_id) do update set "where" = 'match', room_id = v_room, updated_at = now();
end $$;

create or replace function public._queue_status(p_user uuid) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_q   public.match_queue%rowtype;
  v_cfg jsonb := public._cfg('queue');
  v_w   numeric;
begin
  select * into v_q from public.match_queue q where q.user_id = p_user;
  if not found then return jsonb_build_object('status', 'idle'); end if;
  if v_q.matched_room is not null then
    delete from public.match_queue q where q.user_id = p_user;       -- se entrega una sola vez
    return jsonb_build_object('status', 'matched', 'mode', v_q.mode, 'room_id', v_q.matched_room, 'match_id', v_q.matched_match);
  end if;
  v_w := least((v_cfg->>'window_max')::numeric,
               (v_cfg->>'window_base')::numeric + (v_cfg->>'window_per_sec')::numeric * extract(epoch from (now() - v_q.joined_at)));
  return jsonb_build_object('status', 'waiting', 'mode', v_q.mode, 'rating', v_q.rating,
                            'waited_s', floor(extract(epoch from (now() - v_q.joined_at))), 'window', v_w);
end $$;

-- queue_join(mode, rating): entras en la cola. `rating` se ignora: el servidor usa tu puntuación real
-- (stats_online.rating); el parámetro existe por el contrato. Devuelve {status: 'waiting' | 'matched', ...}.
create or replace function public.queue_join(mode text, rating integer default null) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_me   uuid := public._uid();
  v_mode text := lower(btrim(coalesce(queue_join.mode, '')));
  v_rate integer;
begin
  if v_mode not in ('duel', 'ranked') then raise exception 'invalid_mode'; end if;
  if not (public._cfg('modes_enabled') ? v_mode) then raise exception 'mode_not_available'; end if;
  perform public._prepare_enter(v_me);
  perform public._member_spec(v_me, public._rules_clean(v_mode, '{}'::jsonb, 0));   -- el mazo debe valer
  select s.rating into v_rate from public.stats_online s where s.user_id = v_me;
  insert into public.match_queue (user_id, mode, rating) values (v_me, v_mode, coalesce(v_rate, 1000));
  insert into public.presence as p (user_id, "where", detail, updated_at) values (v_me, 'online', 'cola', now())
    on conflict (user_id) do update set "where" = 'online', detail = 'cola', room_id = null, updated_at = now();
  perform public._queue_try_match(v_me);
  return public._queue_status(v_me);
end $$;

-- queue_leave(): sales de la cola (si ya te habían emparejado, devuelve la partida en vez de cancelarla).
create or replace function public.queue_leave() returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_me uuid := public._uid();
  v_q  public.match_queue%rowtype;
begin
  select * into v_q from public.match_queue q where q.user_id = v_me for update;
  if found and v_q.matched_room is not null then return public._queue_status(v_me); end if;
  delete from public.match_queue q where q.user_id = v_me;
  return jsonb_build_object('status', 'idle');
end $$;

-- queue_poll(): consulta (y reintenta el emparejamiento). {status: 'idle' | 'waiting' | 'matched', room_id, match_id}
create or replace function public.queue_poll() returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_me uuid := public._uid();
begin
  -- una cola vieja sin respuesta caduca
  delete from public.match_queue q
   where q.user_id = v_me and q.matched_room is null
     and q.joined_at < now() - make_interval(secs => (public._cfg('queue')->>'timeout_s')::int);
  perform public._queue_try_match(v_me);
  return public._queue_status(v_me);
end $$;

revoke all on function public._queue_try_match(uuid), public._queue_status(uuid) from public, anon, authenticated;
revoke all on function public.queue_join(text, integer), public.queue_leave(), public.queue_poll() from public, anon, authenticated;
grant execute on function public.queue_join(text, integer), public.queue_leave(), public.queue_poll() to authenticated;
