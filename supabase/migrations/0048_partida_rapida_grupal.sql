-- Vesperal Online · 0048 · Partida rápida de los modos de grupo (cooperativo, relevos y todos contra todos)
--
-- Hasta ahora solo el duelo tenía cola (0007) con rival automático (0027/0042). Esta migración añade la misma cola a
-- `coop`, `relay` y `ffa` con las mismas RPC (queue_join / queue_poll / queue_leave: el cliente viejo no cambia nada):
--
--   * Entras en la cola del modo. Con `gqueue.<modo>.fill` personas (o más, hasta `max`) la partida empieza al instante.
--   * Si nadie más llega, tras la MISMA espera adaptativa del duelo (_bot_wait_s, 0042: 7-24 s según la gente conectada) los
--     huecos hasta `fill` se rellenan con bots (cuentas internas con un personaje por partida). Quien llegue antes de que
--     empiece se suma a la partida. Relevos siempre sale con equipos iguales (los bots equilibran).
--   * Sala (status 'playing', sin apuesta, normas por defecto del modo, rooms.vs_bot = true si hay bots) y partida como si
--     la hubiera iniciado un anfitrión: el cliente la abre con room_state + match (igual que desde la sala previa).
--   * matches.bot = {"group": true, "bots": [personaje, ...]} (personaje = como en 0027 + user_id propio). El servidor juega:
--       coop  -> los bots son jugadores en «piloto automático» desde el principio (logic/coop.lua, spec.bot)
--       ffa   -> ffa_headless.lua bot_act (una acción por consulta, con retardo como el duelo)
--       relay -> relay_engine.ts botNext/botAct (una acción por consulta sobre la mesa donde el bot tenga el turno)
--   * Sin bots disponibles (cuentas no creadas o `bots.enabled` = false) la cola solo empareja personas y espera a `min`.
--   * Partidas con bots: sin apuesta, sin oro, sin Elo; las victorias/derrotas de las personas van a
--     stats_online.data.bot_wins / bot_losses (como el duelo, 0027). Una partida de personas solas cuenta como siempre.
--
-- Configuración: server_config 'gqueue' = {<modo>: {min, max, fill}} y 'bots'.group_modes (modos con bots de relleno)
-- y 'bots'.group_user_ids (cuentas internas extra; el bot del duelo también se usa).

-- 1) la cola admite los modos de grupo
alter table public.match_queue drop constraint if exists match_queue_mode_check;
alter table public.match_queue add constraint match_queue_mode_check check (mode in ('duel', 'ranked', 'coop', 'relay', 'ffa'));

insert into public.server_config (key, value) values
  ('gqueue', '{"coop": {"min": 2, "max": 4, "fill": 4}, "relay": {"min": 4, "max": 12, "fill": 4}, "ffa": {"min": 3, "max": 8, "fill": 4}}'::jsonb)
  on conflict (key) do nothing;

-- 2) cuentas internas extra para los bots de grupo (misma receta que 0027; si no se pueden crear, no hay bots de grupo)
do $bot$
declare
  v_ids  uuid[] := '{}';
  v_id   uuid;
  v_cols text;
  v_vals text;
  v_c    record;
  v_ok   boolean := true;
begin
  for i in 1..7 loop
    v_id := ('b0000000-0000-4000-8000-00000000b07' || to_hex(5 + i))::uuid;
    if not exists (select 1 from auth.users u where u.id = v_id) then
      v_cols := ''; v_vals := '';
      for v_c in
        select c.column_name as n,
               case c.column_name
                 when 'id' then quote_literal(v_id::text) || '::uuid'
                 when 'instance_id' then quote_literal('00000000-0000-0000-0000-000000000000') || '::uuid'
                 when 'aud' then quote_literal('authenticated')
                 when 'role' then quote_literal('authenticated')
                 when 'email' then quote_literal('bot' || i || '@bots.vesperal.invalid')
                 when 'encrypted_password' then quote_literal('')
                 when 'raw_user_meta_data' then quote_literal('{}') || '::jsonb'
                 when 'raw_app_meta_data' then quote_literal('{"provider": "bot", "providers": []}') || '::jsonb'
                 when 'email_confirmed_at' then 'now()'
                 when 'created_at' then 'now()'
                 when 'updated_at' then 'now()'
                 when 'confirmation_token' then quote_literal('')
                 when 'recovery_token' then quote_literal('')
                 when 'email_change_token_new' then quote_literal('')
                 when 'email_change_token_current' then quote_literal('')
                 when 'email_change' then quote_literal('')
                 when 'reauthentication_token' then quote_literal('')
                 when 'banned_until' then quote_literal('2999-12-31T00:00:00Z') || '::timestamptz'
               end as v
          from information_schema.columns c
         where c.table_schema = 'auth' and c.table_name = 'users'
           and coalesce(c.is_generated, 'NEVER') = 'NEVER'
           and c.column_name in ('id', 'instance_id', 'aud', 'role', 'email', 'encrypted_password', 'raw_user_meta_data',
                                 'raw_app_meta_data', 'email_confirmed_at', 'created_at', 'updated_at', 'confirmation_token',
                                 'recovery_token', 'email_change_token_new', 'email_change_token_current', 'email_change',
                                 'reauthentication_token', 'banned_until')
      loop
        v_cols := v_cols || case when v_cols = '' then '' else ', ' end || quote_ident(v_c.n);
        v_vals := v_vals || case when v_vals = '' then '' else ', ' end || v_c.v;
      end loop;
      begin
        execute format('insert into auth.users (%s) values (%s)', v_cols, v_vals);
      exception when others then
        raise notice 'bots de grupo: no se pudo crear una cuenta interna (%). Sin bots de relleno en los modos de grupo.', sqlerrm;
        v_ok := false;
        exit;
      end;
    end if;
    update public.profiles p set is_bot = true, display_name = 'Rival' where p.id = v_id;
    insert into public.presence as pr (user_id, "where", detail, updated_at) values (v_id, 'match', 'bot', '2999-12-31T00:00:00Z')
      on conflict (user_id) do update set "where" = 'match', detail = 'bot', room_id = null, updated_at = '2999-12-31T00:00:00Z';
    v_ids := v_ids || v_id;
  end loop;
  update public.server_config
     set value = value || jsonb_build_object('group_user_ids', to_jsonb(v_ids),
                                             'group_modes', case when v_ok then '["coop", "relay", "ffa"]'::jsonb else '[]'::jsonb end),
         updated_at = now()
   where key = 'bots';
end $bot$;

-- n cuentas de bot distintas, al azar (la del duelo y las de grupo que existan); menos si no hay tantas
create or replace function public._bot_users(p_n integer) returns uuid[]
language sql volatile security definer set search_path = public, extensions as $$
  select coalesce(array_agg(x.id), '{}') from (
    select p.id from public.profiles p
     where p.is_bot and p.id in (
       select (c.value->>'user_id')::uuid from public.server_config c where c.key = 'bots' and coalesce((c.value->>'enabled')::boolean, false)
       union
       select (j.v)::uuid from public.server_config c, jsonb_array_elements_text(coalesce(c.value->'group_user_ids', '[]'::jsonb)) j(v)
        where c.key = 'bots' and coalesce((c.value->>'enabled')::boolean, false))
     order by random() limit greatest(0, p_n)) x
$$;

-- 3) emparejamiento de grupo
create or replace function public._gqueue_try_match(p_user uuid) returns void
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_me     public.match_queue%rowtype;
  v_cfg    jsonb;
  v_bots   jsonb := coalesce(public._cfg('bots'), '{}'::jsonb);
  v_min    integer; v_max integer; v_fill integer;
  v_ids    uuid[];
  v_n      integer;
  v_first  public.match_queue%rowtype;
  v_h      integer;
  v_nb     integer;
  v_size   integer;
  v_botids uuid[];
  v_rules  jsonb;
  v_specs  jsonb := '[]'::jsonb;
  v_pers   jsonb;
  v_perss  jsonb := '[]'::jsonb;
  v_spec   jsonb;
  v_room   uuid;
  v_match  uuid;
  v_u      uuid;
  v_seat   integer := 0;
  v_team   integer;
  v_t1     integer := 0;
  v_t2     integer := 0;
  v_avg    integer;
  v_has    boolean;
  v_bad    uuid;
begin
  select * into v_me from public.match_queue q where q.user_id = p_user;
  if not found or v_me.matched_room is not null then return; end if;
  v_cfg := public._cfg('gqueue') -> v_me.mode;
  if v_cfg is null then return; end if;
  v_min := coalesce((v_cfg->>'min')::int, 2); v_max := coalesce((v_cfg->>'max')::int, 4); v_fill := coalesce((v_cfg->>'fill')::int, v_max);
  perform pg_advisory_xact_lock(hashtext('gq:' || v_me.mode));
  select * into v_me from public.match_queue q where q.user_id = p_user for update;
  if not found or v_me.matched_room is not null then return; end if;
  select array_agg(q.user_id order by q.joined_at, q.user_id) into v_ids
    from public.match_queue q
   where q.mode = v_me.mode and q.matched_room is null
     and q.joined_at > now() - make_interval(secs => coalesce((public._cfg('queue')->>'timeout_s')::int, 300));
  v_n := coalesce(array_length(v_ids, 1), 0);
  if v_n = 0 then return; end if;
  select * into v_first from public.match_queue q where q.user_id = v_ids[1];
  v_has := coalesce((v_bots->>'enabled')::boolean, false) and coalesce(v_bots->'group_modes', '[]'::jsonb) ? v_me.mode;
  if v_n >= v_fill then
    v_h := least(v_n, v_max);
  elsif extract(epoch from (now() - v_first.joined_at)) >= public._bot_wait_s(v_first.user_id, v_me.mode) then
    v_h := v_n;
    if not v_has and v_h < v_min then return; end if;
  else
    return;
  end if;
  if v_me.mode = 'relay' and v_h >= v_fill and v_h % 2 = 1 then
    if v_h > 2 then v_h := v_h - 1; else return; end if;      -- (relevos con personas solas: número par; el que sobra espera)
  end if;
  v_size := v_h;
  if v_has and v_h < v_fill then v_size := v_fill; end if;
  v_nb := v_size - v_h;
  if v_nb > 0 then
    v_botids := public._bot_users(v_nb);
    if coalesce(array_length(v_botids, 1), 0) < v_nb then
      -- no hay cuentas de bot suficientes: solo personas, si llegan al mínimo
      if v_h < v_min then return; end if;
      v_nb := 0; v_size := v_h; v_botids := '{}';
    end if;
  end if;
  v_rules := public._rules_clean(v_me.mode, '{}'::jsonb, 0);
  -- las especificaciones de las personas (mazo válido); si el de alguien falla, sale de la cola y se reintenta
  for i in 1..v_h loop
    v_u := v_ids[i];
    v_seat := v_seat + 1;
    v_team := case v_me.mode when 'coop' then 1 when 'relay' then case when v_t1 <= v_t2 then 1 else 2 end else v_seat end;
    if v_team = 1 then v_t1 := v_t1 + 1; else v_t2 := v_t2 + 1; end if;
    begin
      v_spec := public._member_spec(v_u, v_rules) || jsonb_build_object('seat', v_seat, 'team', v_team);
    exception when others then
      delete from public.match_queue q where q.user_id = v_u;
      return;
    end;
    v_specs := v_specs || jsonb_build_array(v_spec);
  end loop;
  select coalesce(avg(q.rating), 1000)::int into v_avg from public.match_queue q where q.user_id = any(v_ids[1:v_h]);
  for i in 1..v_nb loop
    v_seat := v_seat + 1;
    v_team := case v_me.mode when 'coop' then 1 when 'relay' then case when v_t1 <= v_t2 then 1 else 2 end else v_seat end;
    if v_team = 1 then v_t1 := v_t1 + 1; else v_t2 := v_t2 + 1; end if;
    v_pers := public._bot_persona(v_avg) || jsonb_build_object('user_id', v_botids[i]);
    v_perss := v_perss || jsonb_build_array(v_pers);
    v_spec := jsonb_build_object('user_id', v_botids[i], 'seat', v_seat, 'team', v_team, 'bot', true, 'level', v_pers->'level',
                                 'deck', 'auto', 'poker', 'auto', 'mazo', '[]'::jsonb);
    v_specs := v_specs || jsonb_build_array(v_spec);
  end loop;
  insert into public.rooms (code, mode, host, rules, bet, status, max_players, vs_bot)
    values (public._gen_room_code(), v_me.mode, v_ids[1], v_rules, 0, 'playing', v_size, v_nb > 0) returning id into v_room;
  for v_spec in select * from jsonb_array_elements(v_specs) loop
    insert into public.room_members (room_id, user_id, team, seat, ready)
      values (v_room, (v_spec->>'user_id')::uuid, (v_spec->>'team')::int, (v_spec->>'seat')::int, true);
  end loop;
  insert into public.matches (room_id, mode, state, version, bot)
    values (v_room, v_me.mode, jsonb_build_object('init', false, 'rules', v_rules, 'specs', v_specs), 0,
            case when v_nb > 0 then jsonb_build_object('group', true, 'bots', v_perss) else null end)
    returning id into v_match;
  update public.match_queue q set matched_room = v_room, matched_match = v_match where q.user_id = any(v_ids[1:v_h]);
  insert into public.presence as p (user_id, "where", room_id, updated_at)
    select u, 'match', v_room, now() from unnest(v_ids[1:v_h]) u
    on conflict (user_id) do update set "where" = 'match', room_id = v_room, updated_at = now();
end $$;

-- _queue_try_match: duelo y clasificatoria como siempre (0042); los demás modos, la cola de grupo
alter function public._queue_try_match(uuid) rename to _queue_try_match_duelo;
create or replace function public._queue_try_match(p_user uuid) returns void
language plpgsql volatile security definer set search_path = public, extensions as $$
declare v_mode text;
begin
  select q.mode into v_mode from public.match_queue q where q.user_id = p_user;
  if v_mode is null then return; end if;
  if v_mode in ('duel', 'ranked') then perform public._queue_try_match_duelo(p_user);
  else perform public._gqueue_try_match(p_user); end if;
end $$;

-- _queue_status: a la espera, en los modos de grupo también cuántos hay y cuántos hacen falta
alter function public._queue_status(uuid) rename to _queue_status_base;
create or replace function public._queue_status(p_user uuid) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_out  jsonb := public._queue_status_base(p_user);
  v_mode text;
  v_cfg  jsonb;
begin
  if v_out->>'status' <> 'waiting' then return v_out; end if;
  v_mode := v_out->>'mode';
  v_cfg := public._cfg('gqueue') -> v_mode;
  if v_cfg is null then return v_out; end if;
  return v_out || jsonb_build_object('group', true, 'min', (v_cfg->>'min')::int, 'fill', (v_cfg->>'fill')::int,
    'players', (select count(*) from public.match_queue q where q.mode = v_mode and q.matched_room is null));
end $$;

-- queue_join: ahora también coop, relay y ffa (mismo contrato). Errores: como siempre + invalid_mode.
create or replace function public.queue_join(mode text, rating integer default null) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_me   uuid := public._uid();
  v_mode text := lower(btrim(coalesce(queue_join.mode, '')));
  v_rate integer;
begin
  if v_mode not in ('duel', 'ranked', 'coop', 'relay', 'ffa') then raise exception 'invalid_mode'; end if;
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

-- 4) match_commit (0027) con partidas de grupo con bots: sin oro ni Elo; victorias/derrotas de las personas a bot_wins/bot_losses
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
  v_bot    uuid;
  v_human  uuid;
  v_fac    double precision;
  v_hr     integer;
  v_br     integer;
  v_hwin   boolean;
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
    if v_room.vs_bot and jsonb_typeof(v_m.bot) = 'object' and v_m.bot ? 'bots' then
      -- grupo con bots: nada de oro ni Elo; solo cuentan las personas, y a bot_wins / bot_losses
      foreach v_u in array v_win loop
        if exists (select 1 from public.profiles p where p.id = v_u and not p.is_bot) then
          update public.stats_online s
             set data = s.data || jsonb_build_object('bot_wins', coalesce((s.data->>'bot_wins')::int, 0) + 1) where s.user_id = v_u;
        end if;
      end loop;
      foreach v_u in array v_los loop
        if exists (select 1 from public.profiles p where p.id = v_u and not p.is_bot) then
          update public.stats_online s
             set data = s.data || jsonb_build_object('bot_losses', coalesce((s.data->>'bot_losses')::int, 0) + 1) where s.user_id = v_u;
        end if;
      end loop;
    elsif v_room.vs_bot then
      -- contra un bot: nada de oro, ni victorias/derrotas oficiales; Elo solo si ranked_elo_factor > 0 (y solo al jugador)
      v_bot := (v_m.bot->>'user_id')::uuid;
      select m.user_id into v_human from public.room_members m where m.room_id = v_room.id and m.user_id is distinct from v_bot limit 1;
      if v_human is not null and coalesce(array_length(v_win, 1), 0) > 0 then
        v_hwin := v_human = any(v_win);
        update public.stats_online s
           set data = s.data || jsonb_build_object(
                 case when v_hwin then 'bot_wins' else 'bot_losses' end,
                 coalesce((s.data->>(case when v_hwin then 'bot_wins' else 'bot_losses' end))::int, 0) + 1)
         where s.user_id = v_human;
        v_fac := least(1, greatest(0, coalesce((public._cfg('bots')->>'ranked_elo_factor')::double precision, 0)));
        if v_room.mode = 'ranked' and v_fac > 0 then
          v_k := coalesce((public._cfg('elo')->>'k')::int, 32);
          select s.rating into v_hr from public.stats_online s where s.user_id = v_human for update;
          v_br := coalesce((v_m.bot->>'rating')::int, v_hr);
          v_ea := 1.0 / (1.0 + power(10.0, (v_br - v_hr) / 400.0));
          v_d := round(v_k * v_fac * (case when v_hwin then 1.0 - v_ea else v_ea end))::int;
          if not v_hwin then v_d := -v_d; end if;
          update public.stats_online s set rating = greatest(0, s.rating + v_d) where s.user_id = v_human;
          v_rate := jsonb_build_object('delta', abs(v_d), 'vs_bot', true,
            case when v_hwin then 'winner' else 'loser' end,
            jsonb_build_object('user_id', v_human, 'before', v_hr, 'after', greatest(0, v_hr + v_d),
                               'league_before', public._league_of(v_hr), 'league_after', public._league_of(greatest(0, v_hr + v_d))));
        end if;
      end if;
    else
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
  end if;
  if v_fin then
    v_res := jsonb_build_object('reason', coalesce(p_result->>'reason', 'normal'), 'winners', coalesce(p_result->'winners', '[]'::jsonb),
                                'losers', coalesce(p_result->'losers', '[]'::jsonb), 'detail', p_result->'detail',
                                'mode', v_room.mode, 'bet', case when v_room.vs_bot then 0 else v_room.bet end,
                                'payout', v_pay, 'rating', v_rate, 'at', now());
    if v_room.vs_bot then v_res := v_res || jsonb_build_object('vs_bot', true); end if;
    update public.matches m set result = v_res where m.id = p_match;
  end if;
  return jsonb_build_object('version', v_m.version + 1, 'finished', v_fin, 'payout', v_pay, 'rating', v_rate);
end $$;

revoke all on function public._bot_users(integer), public._gqueue_try_match(uuid), public._queue_try_match(uuid),
  public._queue_try_match_duelo(uuid), public._queue_status(uuid), public._queue_status_base(uuid) from public, anon, authenticated;
revoke all on function public.queue_join(text, integer) from public, anon, authenticated;
grant execute on function public.queue_join(text, integer) to authenticated;
revoke all on function public.match_commit(uuid, integer, jsonb, uuid, timestamptz, jsonb, jsonb) from public, anon, authenticated;
grant execute on function public.match_commit(uuid, integer, jsonb, uuid, timestamptz, jsonb, jsonb) to service_role;
