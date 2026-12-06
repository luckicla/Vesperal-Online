-- Vesperal Online · 0010 · Duelo y clasificatoria: resultado guardado, reconexión y consulta del resultado
-- * matches.result: quién gana, motivo, Elo con ligas antes y después, premio de la apuesta (lo escribe match_commit).
--   La Edge Function `match` lo devuelve en match.result; match_result(match_id) lo da también por RPC.
-- * my_active_match(): la partida en curso del jugador (para reconectar tras cerrar el juego).
-- * match_commit se redefine con la misma firma (solo añade lo anterior).
alter table public.matches add column if not exists result jsonb;
grant select (result) on public.matches to authenticated;

create or replace function public.match_commit(
  p_match uuid, p_expected integer, p_state jsonb, p_turn uuid, p_deadline timestamptz,
  p_events jsonb, p_result jsonb default null) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_m      public.matches%rowtype;
  v_room   public.rooms%rowtype;
  v_seq    bigint;
  v_ev     jsonb;
  v_fin    boolean := p_result is not null and jsonb_typeof(p_result) = 'object';   -- un JSON null cuenta como «sin resultado»
  v_win    uuid[];
  v_los    uuid[];
  v_pay    jsonb := null;
  v_rate   jsonb := null;
  v_u      uuid;
  v_k      integer;
  v_ra     integer;
  v_rb     integer;
  v_ea     double precision;
  v_d      integer;
  v_res    jsonb;
begin
  select * into v_m from public.matches m where m.id = p_match for update;
  if not found then raise exception 'match_not_found'; end if;
  if v_m.finished then raise exception 'match_finished'; end if;
  if v_m.version <> p_expected then raise exception 'version_mismatch'; end if;
  select coalesce(max(e.seq), 0) into v_seq from public.match_events e where e.match_id = p_match;
  for v_ev in select * from jsonb_array_elements(coalesce(p_events, '[]'::jsonb)) loop
    v_seq := v_seq + 1;
    insert into public.match_events (match_id, seq, for_user, data)
      values (p_match, v_seq, nullif(v_ev->>'for_user', '')::uuid, coalesce(v_ev->'data', '{}'::jsonb));
  end loop;
  update public.matches m
     set state = p_state, version = m.version + 1, turn_user = case when v_fin then null else p_turn end,
         deadline = case when v_fin then null else p_deadline end, finished = v_fin
   where m.id = p_match;
  if v_fin then
    select * into v_room from public.rooms r where r.id = v_m.room_id for update;
    select coalesce(array_agg(x::uuid), '{}') into v_win from jsonb_array_elements_text(coalesce(p_result->'winners', '[]'::jsonb)) x;
    select coalesce(array_agg(x::uuid), '{}') into v_los from jsonb_array_elements_text(coalesce(p_result->'losers', '[]'::jsonb)) x;
    update public.rooms r set status = 'finished' where r.id = v_room.id;
    update public.presence p set "where" = 'online', room_id = null
     where p.room_id = v_room.id and p."where" = 'match' and (v_room.rules->>'tournament_room') is null;
    -- apuesta (las partidas de torneo no llevan: el bote del torneo lo reparte `tournament`)
    if (v_room.rules->>'tournament_room') is null then
      v_pay := public.escrow_settle(v_room.id, v_win);
    end if;
    -- estadísticas: victorias y derrotas de toda partida con ganador
    if coalesce(array_length(v_win, 1), 0) > 0 then
      foreach v_u in array v_win loop
        update public.stats_online s set wins = s.wins + 1 where s.user_id = v_u;
      end loop;
      foreach v_u in array v_los loop
        update public.stats_online s set losses = s.losses + 1 where s.user_id = v_u;
      end loop;
    end if;
    -- Elo solo en clasificatoria 1 contra 1
    if v_room.mode = 'ranked' and coalesce(array_length(v_win, 1), 0) = 1 and coalesce(array_length(v_los, 1), 0) = 1 then
      v_k := coalesce((public._cfg('elo')->>'k')::int, 32);
      select s.rating into v_ra from public.stats_online s where s.user_id = v_win[1] for update;
      select s.rating into v_rb from public.stats_online s where s.user_id = v_los[1] for update;
      v_ea := 1.0 / (1.0 + power(10.0, (v_rb - v_ra) / 400.0));
      v_d := greatest(1, round(v_k * (1.0 - v_ea))::int);
      update public.stats_online s set rating = s.rating + v_d where s.user_id = v_win[1];
      update public.stats_online s set rating = greatest(0, s.rating - v_d) where s.user_id = v_los[1];
      v_rate := jsonb_build_object(
        'delta', v_d,
        'winner', jsonb_build_object('user_id', v_win[1], 'before', v_ra, 'after', v_ra + v_d,
                                     'league_before', public._league_of(v_ra), 'league_after', public._league_of(v_ra + v_d)),
        'loser',  jsonb_build_object('user_id', v_los[1], 'before', v_rb, 'after', greatest(0, v_rb - v_d),
                                     'league_before', public._league_of(v_rb), 'league_after', public._league_of(greatest(0, v_rb - v_d))));
    end if;
  end if;
  if v_fin then
    -- resultado para los clientes (lo sirve la Edge Function `match` y match_result): quién gana, por qué, Elo y premio
    v_res := jsonb_build_object('reason', coalesce(p_result->>'reason', 'normal'), 'winners', coalesce(p_result->'winners', '[]'::jsonb),
                                'losers', coalesce(p_result->'losers', '[]'::jsonb), 'detail', p_result->'detail',
                                'mode', v_room.mode, 'bet', v_room.bet, 'payout', v_pay, 'rating', v_rate, 'at', now());
    update public.matches m set result = v_res where m.id = p_match;
  end if;
  return jsonb_build_object('version', v_m.version + 1, 'finished', v_fin, 'payout', v_pay, 'rating', v_rate);
end $$;

-- match_result(match_id): resultado de una partida terminada (solo miembros de la sala).
-- {finished, mode, result:{reason, winners, losers, detail, bet, payout, rating:{delta, winner:{..}, loser:{..}}}}
create or replace function public.match_result(match_id uuid) returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare
  v_me uuid := public._uid();
  v_m  public.matches%rowtype;
begin
  select * into v_m from public.matches m where m.id = match_result.match_id;
  if not found or not public._is_room_member(v_m.room_id, v_me) then raise exception 'not_found'; end if;
  return jsonb_build_object('match_id', v_m.id, 'room_id', v_m.room_id, 'mode', v_m.mode, 'finished', v_m.finished, 'result', v_m.result);
end $$;

-- my_active_match(): la partida sin terminar del jugador, o null. {match_id, room_id, mode, version, turn_user, deadline}
create or replace function public.my_active_match() returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare
  v_me  uuid := public._uid();
  v_row public.matches%rowtype;
begin
  select m.* into v_row
    from public.matches m
    join public.room_members rm on rm.room_id = m.room_id and rm.user_id = v_me
   where not m.finished
   order by m.created_at desc
   limit 1;
  if not found then return null; end if;
  return jsonb_build_object('match_id', v_row.id, 'room_id', v_row.room_id, 'mode', v_row.mode, 'version', v_row.version,
                            'turn_user', v_row.turn_user, 'deadline', v_row.deadline);
end $$;

revoke all on function public.match_result(uuid), public.my_active_match() from public, anon, authenticated;
grant execute on function public.match_result(uuid), public.my_active_match() to authenticated;
revoke all on function public.match_commit(uuid, integer, jsonb, uuid, timestamptz, jsonb, jsonb) from public, anon, authenticated;
grant execute on function public.match_commit(uuid, integer, jsonb, uuid, timestamptz, jsonb, jsonb) to service_role;
