-- Vesperal Online · 0027 · Rivales automáticos (bots) en la cola de emparejamiento
--
-- Si nadie aparece en la cola de clasificatoria o de partida rápida de duelo en `bots.after_s` segundos (25 por defecto),
-- queue_poll empareja al jugador con un BOT: una cuenta interna del servidor (sin contraseña, sin correo real, bloqueada)
-- con un personaje distinto en cada partida (nombre creíble al azar, retrato del juego al azar y puntuación cercana a la
-- del jugador). Los turnos del bot los juega la Edge Function `match` con las reglas del juego (headless.lua:
-- H.bot_action) y un pequeño retardo entre jugada y jugada.
--
-- Decisiones (server_config 'bots'):
--   * Solo la cola (duel y ranked): el cooperativo, los relevos, el todos contra todos y los torneos van por sala con
--     amigos o código, no por cola, así que nunca reciben bots.
--   * Elo: una partida contra un bot NO mueve la puntuación (`ranked_elo_factor` = 0; con un valor entre 0 y 1 la
--     movería con ese factor del K normal, solo al jugador). Tampoco cuenta en victorias / derrotas de stats_online
--     (la clasificación sigue siendo solo entre personas): se apunta aparte en stats_online.data.bot_wins / bot_losses.
--   * Oro: las partidas de la cola no llevan apuesta (bet = 0) y el bot nunca entra en salas, así que no hay oro en juego.
--     match_commit no reparte nada en una sala contra bot aunque alguien cambiara la apuesta a mano.
--   * Marca en el servidor: rooms.vs_bot = true y matches.bot = personaje {user_id, name, username, avatar, rating, level,
--     wins, losses}. El resultado (matches.result) lleva vs_bot = true. La Edge Function `match` pone el personaje en el
--     contexto (nombre, retrato del juego en `avatar_art`, puntuación y liga) en lugar de la cuenta interna.
--
-- Si la cuenta interna no se puede crear (permisos de auth.users), la migración no falla: deja `bots.enabled` = false.

alter table public.rooms   add column if not exists vs_bot boolean not null default false;
alter table public.matches add column if not exists bot jsonb;
alter table public.profiles add column if not exists is_bot boolean not null default false;
grant select (vs_bot) on public.rooms to authenticated;

insert into public.server_config (key, value) values
  ('bots', '{"enabled": true, "after_s": 25, "modes": ["duel", "ranked"], "ranked_elo_factor": 0,
             "user_id": "b0000000-0000-4000-8000-00000000b075", "rating_spread": 60}'::jsonb),
  -- Nombres de personaje (como los que se ponen los jugadores: 3-16 letras, cifras, _ o -). A veces se les añade un sufijo.
  ('bot_names', '["Aldara", "Brisa", "Corvo", "Nerea", "Selvio", "Ysolde", "Kaelen", "Mirto", "Ulrica", "Tadeo", "Vesna",
    "Lucan", "Orfeo", "Iria", "Zuriel", "Elara", "Dorian", "Maelis", "Anwen", "Bruma", "Cirilo", "Darla", "Eneko", "Fiora",
    "Galen", "Hesper", "Ilean", "Jara", "Kiro", "Liora", "Maren", "Nilo", "Oriana", "Pirra", "Quillan", "Rhea", "Sabela",
    "Teodric", "Uxia", "Valen", "Wren", "Xandra", "Yago", "Zaida", "Ambar", "Belisa", "Caelum", "Duna", "Erebo", "Faelan",
    "Grisel", "Halia", "Isolda", "Joran", "Kalia", "Lirio", "Morgana", "Noctis", "Olwen", "Pavel", "Runa", "Soren", "Talia",
    "Umbra", "Vela", "Wilda", "Ximena", "Yrsa", "Zephyr", "Aitana", "Bastian", "Celeste", "Draven", "Elio", "Fenna",
    "LunaArcana", "Brasaviva", "Sombraluz", "ReyDeCopas", "Velatorio", "AsDeOros", "Zarzamora", "MareaAlta", "Polilla",
    "Farolera", "Cartomante", "Nocturna", "Ojodegato", "Tarotista", "Medianoche", "Mazo_Oscuro", "Escarcha", "Cuervo",
    "Ceniza", "Lucerna", "Arcanista", "Pleamar", "Eclipsa", "Grimorio", "Hechicera", "Bufon", "Juglar", "Alquimia",
    "Vesperina", "Rocio", "Astrolabio", "Candil", "Nebulosa", "Relicario"]'::jsonb),
  ('bot_name_suffixes', '["", "", "", "", "", "_", "x", "_x", "7", "9", "13", "21", "22", "77", "88", "99", "00", "01",
    "_93", "_04", "_vx", "_lv", "_rk", "_99", "_tt", "_oo", "2k", "_pro", "_mx", "_es"]'::jsonb),
  -- Retratos que ya existen en el juego (game/art/retratos). Ningún arte nuevo. jugador.png = «sin foto», como muchos jugadores.
  ('bot_avatars', '["art/retratos/jugador.png", "art/retratos/jugador.png", "art/retratos/jugador.png",
    "art/retratos/acolita.png", "art/retratos/cartografo.png", "art/retratos/cerrajero.png", "art/retratos/ciervo.png",
    "art/retratos/contrabandista.png", "art/retratos/farolera.png", "art/retratos/fenix.png", "art/retratos/guardia.png",
    "art/retratos/hada.png", "art/retratos/jardinero.png", "art/retratos/mercader.png", "art/retratos/nautilo.png",
    "art/retratos/polilla.png", "art/retratos/rosa.png", "art/retratos/golem.png", "art/retratos/reina.png"]'::jsonb)
on conflict (key) do nothing;

-- ---------------------------------------------------------------------------------------------
-- Cuenta interna del bot (una sola: cada partida le da un personaje distinto)
-- ---------------------------------------------------------------------------------------------
do $bot$
declare
  v_id   uuid := ((select value from public.server_config where key = 'bots')->>'user_id')::uuid;
  v_cols text := '';
  v_vals text := '';
  v_c    record;
begin
  if not exists (select 1 from auth.users u where u.id = v_id) then
    -- solo las columnas que existen (el auth.users de Supabase tiene muchas; el de las pruebas, pocas). Las de texto que
    -- Auth lee como cadenas no pueden quedar en NULL, y sin contraseña ni correo real nadie puede entrar con esta cuenta.
    for v_c in
      select c.column_name as n,
             case c.column_name
               when 'id' then quote_literal(v_id::text) || '::uuid'
               when 'instance_id' then quote_literal('00000000-0000-0000-0000-000000000000') || '::uuid'
               when 'aud' then quote_literal('authenticated')
               when 'role' then quote_literal('authenticated')
               when 'email' then quote_literal('bot@bots.vesperal.invalid')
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
      raise notice 'bots: no se pudo crear la cuenta interna (%). Los bots quedan desactivados.', sqlerrm;
      update public.server_config set value = value || '{"enabled": false}'::jsonb, updated_at = now() where key = 'bots';
      return;
    end;
  end if;
  -- (handle_new_user ya creó perfil, cartera, colección, estadísticas y presencia)
  update public.profiles p set is_bot = true, display_name = 'Rival' where p.id = v_id;
  -- presencia fija «en partida»: los clientes que vigilan al rival nunca lo ven desconectado
  insert into public.presence as pr (user_id, "where", detail, updated_at) values (v_id, 'match', 'bot', '2999-12-31T00:00:00Z')
    on conflict (user_id) do update set "where" = 'match', detail = 'bot', room_id = null, updated_at = '2999-12-31T00:00:00Z';
end $bot$;

-- Cuenta del bot si los bots están activos (null si no).
create or replace function public._bot_user() returns uuid
language sql stable security definer set search_path = public, extensions as $$
  select case when coalesce((c.value->>'enabled')::boolean, false)
                   and exists (select 1 from public.profiles p where p.id = (c.value->>'user_id')::uuid)
              then (c.value->>'user_id')::uuid end
    from public.server_config c where c.key = 'bots'
$$;

-- Personaje para una partida: nombre (que no sea el de un jugador real), retrato del juego, puntuación cercana a la del
-- jugador, nivel de juego (1-3, según esa puntuación) y un historial creíble.
create or replace function public._bot_persona(p_rating integer) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_names  jsonb := coalesce(public._cfg('bot_names'), '["Rival"]'::jsonb);
  v_suf    jsonb := coalesce(public._cfg('bot_name_suffixes'), '[""]'::jsonb);
  v_avs    jsonb := coalesce(public._cfg('bot_avatars'), '["art/retratos/jugador.png"]'::jsonb);
  v_spread integer := coalesce((public._cfg('bots')->>'rating_spread')::int, 60);
  v_name   text;
  v_try    integer := 0;
  v_rate   integer;
  v_lvl    integer;
  v_games  integer;
  v_wins   integer;
begin
  loop
    v_name := (v_names->>(public._rand_int(jsonb_array_length(v_names)) - 1))
           || (v_suf->>(public._rand_int(jsonb_array_length(v_suf)) - 1));
    v_name := left(regexp_replace(v_name, '[^A-Za-z0-9_-]', '', 'g'), 16);
    if char_length(v_name) < 3 then v_name := v_name || 'xx'; end if;
    v_try := v_try + 1;
    exit when v_try > 12 or not exists (select 1 from public.profiles p where p.username = lower(v_name));
  end loop;
  v_rate := greatest(0, coalesce(p_rating, 1000) + public._rand_int(2 * v_spread + 1) - v_spread - 1);
  v_lvl := case when v_rate < 1100 then 1 when v_rate < 1400 then 2 else 3 end;
  v_games := 8 + public._rand_int(140);
  v_wins := greatest(0, least(v_games, round(v_games * (0.38 + 0.0002 * (v_rate - 1000)) + public._rand_int(9) - 5)::int));
  return jsonb_build_object('user_id', public._bot_user(), 'name', v_name, 'username', lower(v_name),
                            'avatar', v_avs->>(public._rand_int(jsonb_array_length(v_avs)) - 1),
                            'rating', v_rate, 'level', v_lvl, 'wins', v_wins, 'losses', v_games - v_wins);
end $$;

-- Empareja a p_user con un bot (la cola ya comprobó que lleva esperando lo suficiente). Crea sala y partida como
-- _queue_try_match, con la sala marcada (vs_bot) y el personaje en matches.bot.
-- El mazo del bot lo elige el motor (headless.lua) según el nivel: spec {bot = true, level, deck = "auto"}.
create or replace function public._queue_match_bot(p_user uuid) returns boolean
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_bot   uuid := public._bot_user();
  v_me    public.match_queue%rowtype;
  v_rules jsonb;
  v_spec  jsonb;
  v_bspec jsonb;
  v_pers  jsonb;
  v_room  uuid;
  v_match uuid;
begin
  if v_bot is null or v_bot = p_user then return false; end if;
  select * into v_me from public.match_queue q where q.user_id = p_user for update;
  if not found or v_me.matched_room is not null then return false; end if;
  v_rules := public._rules_clean(v_me.mode, '{}'::jsonb, 0);
  begin
    v_spec := public._member_spec(p_user, v_rules) || jsonb_build_object('seat', 1, 'team', 1);
  exception when others then
    delete from public.match_queue q where q.user_id = p_user;     -- su mazo dejó de valer
    return false;
  end;
  v_pers := public._bot_persona(v_me.rating);
  v_bspec := jsonb_build_object('user_id', v_bot, 'seat', 2, 'team', 2, 'bot', true, 'level', v_pers->'level',
                                'deck', 'auto', 'poker', 'auto', 'mazo', '[]'::jsonb);
  if v_rules ? 'hp' then v_bspec := v_bspec || jsonb_build_object('hp', (v_rules->>'hp')::int); end if;
  insert into public.rooms (code, mode, host, rules, bet, status, max_players, vs_bot)
    values (public._gen_room_code(), v_me.mode, p_user, v_rules, 0, 'playing', 2, true) returning id into v_room;
  insert into public.room_members (room_id, user_id, team, seat, ready)
    values (v_room, p_user, 1, 1, true), (v_room, v_bot, 2, 2, true);
  insert into public.matches (room_id, mode, state, version, bot)
    values (v_room, v_me.mode, jsonb_build_object('init', false, 'rules', v_rules, 'specs', jsonb_build_array(v_spec, v_bspec)), 0, v_pers)
    returning id into v_match;
  update public.match_queue q set matched_room = v_room, matched_match = v_match where q.user_id = p_user;
  insert into public.presence as p (user_id, "where", room_id, updated_at) values (p_user, 'match', v_room, now())
    on conflict (user_id) do update set "where" = 'match', room_id = v_room, updated_at = now();
  return true;
end $$;

-- _queue_try_match (0007) + bot: primero se busca una persona; si no hay y ya se esperó `bots.after_s`, un bot.
create or replace function public._queue_try_match(p_user uuid) returns void
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_cfg   jsonb := public._cfg('queue');
  v_bots  jsonb := coalesce(public._cfg('bots'), '{}'::jsonb);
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
  if not found then
    -- nadie en la cola: tras `after_s` segundos, un bot
    if coalesce((v_bots->>'enabled')::boolean, false)
       and coalesce(v_bots->'modes', '[]'::jsonb) ? v_me.mode
       and extract(epoch from (now() - v_me.joined_at)) >= coalesce((v_bots->>'after_s')::numeric, 25) then
      perform public._queue_match_bot(p_user);
    end if;
    return;
  end if;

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

-- ---------------------------------------------------------------------------------------------
-- match_commit (0018) + partidas contra bot: sin Elo (o con ranked_elo_factor), sin victorias/derrotas en
-- stats_online (van a data.bot_wins / bot_losses), sin reparto de apuesta y con vs_bot en el resultado.
-- Misma firma.
-- ---------------------------------------------------------------------------------------------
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
    if v_room.vs_bot then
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
    -- resultado para los clientes (lo sirve la Edge Function `match` y match_result): quién gana, por qué, Elo y premio
    v_res := jsonb_build_object('reason', coalesce(p_result->>'reason', 'normal'), 'winners', coalesce(p_result->'winners', '[]'::jsonb),
                                'losers', coalesce(p_result->'losers', '[]'::jsonb), 'detail', p_result->'detail',
                                'mode', v_room.mode, 'bet', case when v_room.vs_bot then 0 else v_room.bet end,
                                'payout', v_pay, 'rating', v_rate, 'at', now());
    if v_room.vs_bot then v_res := v_res || jsonb_build_object('vs_bot', true); end if;
    update public.matches m set result = v_res where m.id = p_match;
  end if;
  return jsonb_build_object('version', v_m.version + 1, 'finished', v_fin, 'payout', v_pay, 'rating', v_rate);
end $$;

revoke all on function public._bot_user(), public._bot_persona(integer), public._queue_match_bot(uuid),
  public._queue_try_match(uuid) from public, anon, authenticated;
revoke all on function public.match_commit(uuid, integer, jsonb, uuid, timestamptz, jsonb, jsonb) from public, anon, authenticated;
grant execute on function public.match_commit(uuid, integer, jsonb, uuid, timestamptz, jsonb, jsonb) to service_role;
