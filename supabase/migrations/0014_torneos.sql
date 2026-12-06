-- Vesperal Online · 0014 · Torneos: configuración, inscripción abierta, presentación a la partida, cierre por
-- incomparecencia, jugadores eliminados y reparto del bote.
--
-- RPC del cliente: tournament_create, tournament_set_config, tournament_list_open, tournament_join, tournament_start,
--   tournament_checkin, tournament_get, tournament_mine
-- Solo servicio (Edge Function `tournament`): tournament_match_close, tournament_set_out, tournament_complete
-- Cambia `_prepare_enter` (un eliminado de un torneo en curso queda libre para entrar en otras salas).
-- Errores nuevos: invalid_config, tournament_not_found, not_in_match, match_finished
--
-- Cuota (apuesta): sigue siendo `rooms.bet`; se bloquea en `escrow` al empezar (room_start) y el bote lo reparte
-- `tournament_complete` (todo al campeón o 60/30/10 en el podio, según `tournament_config.payout`).

-- ---------------------------------------------------------------------------------------------
-- Tablas
-- ---------------------------------------------------------------------------------------------
create table public.tournament_config (
  room_id      uuid primary key references public.rooms (id) on delete cascade,
  title        text not null default '' check (char_length(title) <= 24),
  is_public    boolean not null default true,                       -- aparece en la lista de torneos abiertos
  show_seconds integer not null default 180 check (show_seconds between 60 and 900),   -- plazo para presentarse a cada partida
  max_forfeits integer not null default 2 check (max_forfeits between 1 and 5),        -- faltas antes de quedar fuera
  payout       text not null default 'winner' check (payout in ('winner', 'podium')),
  created_at   timestamptz not null default now()
);
alter table public.tournament_config enable row level security;
create policy tournament_config_select on public.tournament_config for select to authenticated
  using (is_public or public._is_room_member(room_id, auth.uid()));

-- Quien entra en su partida de torneo se «presenta»; si pasa el plazo sin presentarse, pierde la partida.
create table public.tournament_checkins (
  match_id uuid not null references public.matches (id) on delete cascade,
  user_id  uuid not null references auth.users (id) on delete cascade,
  at       timestamptz not null default now(),
  primary key (match_id, user_id)
);
alter table public.tournament_checkins enable row level security;     -- sin permisos para authenticated: solo RPC y servicio

-- Eliminados o retirados: ya no cuentan como «en partida» aunque la sala del torneo siga en curso.
create table public.tournament_out (
  room_id uuid not null references public.rooms (id) on delete cascade,
  user_id uuid not null references auth.users (id) on delete cascade,
  at      timestamptz not null default now(),
  primary key (room_id, user_id)
);
alter table public.tournament_out enable row level security;
create policy tournament_out_select on public.tournament_out for select to authenticated
  using (public._is_room_member(room_id, auth.uid()));

-- las tablas nuevas no quedan abiertas por los permisos por defecto: el cliente solo lee (con RLS); el resto, por RPC
revoke all on public.tournament_config, public.tournament_checkins, public.tournament_out from public, anon, authenticated;
grant select on public.tournament_config, public.tournament_out to authenticated;
grant select, insert, update, delete on public.tournament_config, public.tournament_checkins, public.tournament_out to service_role;

-- ---------------------------------------------------------------------------------------------
-- _prepare_enter: los eliminados de un torneo no cuentan como «en partida»
-- ---------------------------------------------------------------------------------------------
create or replace function public._prepare_enter(p_user uuid) returns void
language plpgsql volatile security definer set search_path = public, extensions as $$
declare v_r record;
begin
  if exists (select 1 from public.room_members m join public.rooms r on r.id = m.room_id
              where m.user_id = p_user and r.status = 'playing'
                and not exists (select 1 from public.tournament_out o where o.room_id = r.id and o.user_id = p_user)) then
    raise exception 'already_in_match';
  end if;
  for v_r in select m.room_id from public.room_members m join public.rooms r on r.id = m.room_id
              where m.user_id = p_user and r.status in ('lobby', 'finished') loop
    perform public._room_leave_internal(v_r.room_id, p_user);
  end loop;
  delete from public.match_queue q where q.user_id = p_user;
end $$;

-- ---------------------------------------------------------------------------------------------
-- Configuración propia del torneo (fuera de rooms.rules para no tocar la limpieza de normas de los demás modos)
-- ---------------------------------------------------------------------------------------------
create or replace function public._tournament_config_clean(p_cfg jsonb, p_base public.tournament_config default null)
returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare
  c jsonb := case when jsonb_typeof(p_cfg) = 'object' then p_cfg else '{}'::jsonb end;
  v_title text;
begin
  if jsonb_typeof(c->'title') is not null and jsonb_typeof(c->'title') not in ('string', 'null') then raise exception 'invalid_config'; end if;
  v_title := case when jsonb_typeof(c->'title') = 'string' then c->>'title' else coalesce(p_base.title, '') end;
  v_title := left(btrim(regexp_replace(v_title, '[[:cntrl:]]', '', 'g')), 24);
  return jsonb_build_object(
    'title', v_title,
    'is_public', public._pick_bool(c, 'public', coalesce(p_base.is_public, true)),
    'show_seconds', public._clamp_int(c, 'show_seconds', coalesce(p_base.show_seconds, 180), 60, 900),
    'max_forfeits', public._clamp_int(c, 'max_forfeits', coalesce(p_base.max_forfeits, 2), 1, 5),
    'payout', public._pick_text(c, 'payout', array['winner', 'podium'], coalesce(p_base.payout, 'winner')));
end $$;

create or replace function public._tournament_config_json(p_room uuid) returns jsonb
language sql stable security definer set search_path = public, extensions as $$
  select coalesce((select jsonb_build_object('title', c.title, 'public', c.is_public, 'show_seconds', c.show_seconds,
                                             'max_forfeits', c.max_forfeits, 'payout', c.payout)
                     from public.tournament_config c where c.room_id = p_room),
                  jsonb_build_object('title', '', 'public', false, 'show_seconds', 180, 'max_forfeits', 2, 'payout', 'winner'))
$$;

-- ---------------------------------------------------------------------------------------------
-- tournament_create(rules, bet, max_players, config): crea la sala del torneo y te mete como anfitrión.
--   rules = {format, seeding, best_of, turn_seconds, deck_rule, max_rarity, poker_deck, allow_mods, hp}
--   config = {title, public, show_seconds, max_forfeits, payout}
-- ---------------------------------------------------------------------------------------------
create or replace function public.tournament_create(
  rules jsonb default '{}'::jsonb, bet integer default 0, max_players integer default 16, config jsonb default '{}'::jsonb)
returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_me  uuid := public._uid();
  v_st  jsonb;
  v_id  uuid;
  v_cfg jsonb := public._tournament_config_clean(tournament_create.config);
begin
  v_st := public.room_create('tournament', tournament_create.rules, tournament_create.bet, tournament_create.max_players);
  v_id := (v_st->'room'->>'id')::uuid;
  insert into public.tournament_config (room_id, title, is_public, show_seconds, max_forfeits, payout)
    values (v_id, v_cfg->>'title', (v_cfg->>'is_public')::boolean, (v_cfg->>'show_seconds')::int,
            (v_cfg->>'max_forfeits')::int, v_cfg->>'payout');
  return v_st || jsonb_build_object('config', public._tournament_config_json(v_id));
end $$;

-- tournament_set_config(room_id, config): solo el anfitrión y solo en la sala previa.
create or replace function public.tournament_set_config(room_id uuid, config jsonb) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_me   uuid := public._uid();
  v_room public.rooms%rowtype;
  v_base public.tournament_config%rowtype;
  v_cfg  jsonb;
begin
  select * into v_room from public.rooms r where r.id = tournament_set_config.room_id for update;
  if not found or v_room.mode <> 'tournament' or not public._is_room_member(v_room.id, v_me) then raise exception 'not_member'; end if;
  if v_room.host <> v_me then raise exception 'not_host'; end if;
  if v_room.status <> 'lobby' then raise exception 'room_not_lobby'; end if;
  select * into v_base from public.tournament_config c where c.room_id = v_room.id;
  v_cfg := public._tournament_config_clean(tournament_set_config.config, v_base);
  insert into public.tournament_config as c (room_id, title, is_public, show_seconds, max_forfeits, payout)
    values (v_room.id, v_cfg->>'title', (v_cfg->>'is_public')::boolean, (v_cfg->>'show_seconds')::int,
            (v_cfg->>'max_forfeits')::int, v_cfg->>'payout')
    on conflict on constraint tournament_config_pkey do update set title = excluded.title, is_public = excluded.is_public,
      show_seconds = excluded.show_seconds, max_forfeits = excluded.max_forfeits, payout = excluded.payout;
  return public._room_state_json(v_room.id, v_me) || jsonb_build_object('config', public._tournament_config_json(v_room.id));
end $$;

-- ---------------------------------------------------------------------------------------------
-- tournament_list_open("limit"): torneos públicos con plazas libres (sala previa).
-- ---------------------------------------------------------------------------------------------
create or replace function public.tournament_list_open("limit" integer default 30) returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare
  v_me  uuid := public._uid();
  v_lim integer := greatest(1, least(coalesce(tournament_list_open."limit", 30), 50));
  v     jsonb;
begin
  select coalesce(jsonb_agg(x.j order by x.joined desc, x.created_at desc), '[]'::jsonb) into v from (
    select (jsonb_build_object(
              'room_id', r.id, 'title', c.title, 'format', r.rules->>'format', 'seeding', r.rules->>'seeding',
              'best_of', (r.rules->>'best_of')::int, 'bet', r.bet, 'max_players', r.max_players,
              'players', (select count(*) from public.room_members m where m.room_id = r.id),
              'pot', r.bet * (select count(*) from public.room_members m where m.room_id = r.id),
              'payout', c.payout, 'show_seconds', c.show_seconds, 'created_at', r.created_at,
              'joined', exists (select 1 from public.room_members m where m.room_id = r.id and m.user_id = v_me),
              'host', jsonb_build_object('user_id', h.id, 'username', h.username::text, 'display_name', h.display_name,
                                         'avatar_path', h.avatar_path))) as j,
           exists (select 1 from public.room_members m where m.room_id = r.id and m.user_id = v_me) as joined,
           r.created_at
      from public.rooms r
      join public.tournament_config c on c.room_id = r.id
      join public.profiles h on h.id = r.host
     where r.mode = 'tournament' and r.status = 'lobby' and c.is_public
       and r.created_at > now() - interval '6 hours'
     order by r.created_at desc
     limit v_lim) x;
  return v;
end $$;

-- ---------------------------------------------------------------------------------------------
-- tournament_join(room_id): inscripción en un torneo abierto (o privado si te han invitado, como room_join).
-- ---------------------------------------------------------------------------------------------
create or replace function public.tournament_join(room_id uuid) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_me   uuid := public._uid();
  v_room public.rooms%rowtype;
  v_pub  boolean;
begin
  select * into v_room from public.rooms r where r.id = tournament_join.room_id for update;
  if not found or v_room.mode <> 'tournament' then raise exception 'not_found'; end if;
  select c.is_public into v_pub from public.tournament_config c where c.room_id = v_room.id;
  if public._is_room_member(v_room.id, v_me) then
    return public._room_state_json(v_room.id, v_me) || jsonb_build_object('config', public._tournament_config_json(v_room.id));
  end if;
  if not coalesce(v_pub, false) then
    -- privado: solo con invitación o con un amigo dentro (las mismas reglas que room_join)
    return public.room_join(v_room.id::text) || jsonb_build_object('config', public._tournament_config_json(v_room.id));
  end if;
  if v_room.status <> 'lobby' then raise exception 'room_not_lobby'; end if;
  if (select count(*) from public.room_members m where m.room_id = v_room.id) >= v_room.max_players then raise exception 'room_full'; end if;
  if v_room.bet > 0 and (select w.gold from public.wallets w where w.user_id = v_me) < v_room.bet then raise exception 'insufficient_gold'; end if;
  perform public._prepare_enter(v_me);
  perform public._room_add_member(v_room.id, v_me, false);
  update public.invites i set status = 'accepted' where i.room_id = v_room.id and i.to_user = v_me and i.status = 'pending';
  return public._room_state_json(v_room.id, v_me) || jsonb_build_object('config', public._tournament_config_json(v_room.id));
end $$;

-- ---------------------------------------------------------------------------------------------
-- tournament_start(room_id, kick_unready): como room_start, pero antes saca de la inscripción a quien ya no puede pagar la
-- cuota o tiene un mazo no válido (y, si se pide, a quien no esté listo), para que un solo jugador no bloquee el torneo.
-- Devuelve el estado de la sala y `removed: [{user_id, reason}]`. Si quedan menos de 4, error y no se quita a nadie.
-- ---------------------------------------------------------------------------------------------
create or replace function public.tournament_start(room_id uuid, kick_unready boolean default false) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_me      uuid := public._uid();
  v_room    public.rooms%rowtype;
  v_m       record;
  v_removed jsonb := '[]'::jsonb;
  v_why     text;
  v_left    integer;
  v_st      jsonb;
begin
  select * into v_room from public.rooms r where r.id = tournament_start.room_id for update;
  if not found or v_room.mode <> 'tournament' or not public._is_room_member(v_room.id, v_me) then raise exception 'not_member'; end if;
  if v_room.host <> v_me then raise exception 'not_host'; end if;
  if v_room.status <> 'lobby' then raise exception 'room_not_lobby'; end if;
  for v_m in select m.user_id, m.ready from public.room_members m where m.room_id = v_room.id and m.user_id <> v_room.host order by m.seat loop
    v_why := null;
    if v_room.bet > 0 and coalesce((select w.gold from public.wallets w where w.user_id = v_m.user_id), 0) < v_room.bet then
      v_why := 'insufficient_gold';
    elsif coalesce(tournament_start.kick_unready, false) and not v_m.ready then
      v_why := 'not_ready';
    else
      begin
        perform public._member_spec(v_m.user_id, v_room.rules);
      exception when others then
        v_why := 'deck_invalid';
      end;
    end if;
    if v_why is not null then
      perform public._room_leave_internal(v_room.id, v_m.user_id);
      v_removed := v_removed || jsonb_build_object('user_id', v_m.user_id, 'reason', v_why);
    end if;
  end loop;
  select count(*) into v_left from public.room_members m where m.room_id = v_room.id;
  if v_left < 4 then raise exception 'not_enough_players'; end if;
  v_st := public.room_start(v_room.id);
  return v_st || jsonb_build_object('removed', v_removed, 'config', public._tournament_config_json(v_room.id));
end $$;

-- ---------------------------------------------------------------------------------------------
-- tournament_checkin(match_id): «estoy aquí». Lo llama el cliente al entrar en su partida de torneo.
-- ---------------------------------------------------------------------------------------------
create or replace function public.tournament_checkin(match_id uuid) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_me uuid := public._uid();
  v_m  public.matches%rowtype;
begin
  select * into v_m from public.matches x where x.id = tournament_checkin.match_id;
  if not found or not public._is_room_member(v_m.room_id, v_me) then raise exception 'not_in_match'; end if;
  if v_m.finished then raise exception 'match_finished'; end if;
  insert into public.tournament_checkins (match_id, user_id) values (v_m.id, v_me) on conflict do nothing;
  return jsonb_build_object('ok', true, 'match_id', v_m.id);
end $$;

-- ---------------------------------------------------------------------------------------------
-- tournament_get(tournament_id): cuadro, jugadores con perfil y mi partida, todo de golpe. Lo ven los miembros y, si el torneo
-- es público, cualquiera (espectador). `stale` = conviene llamar a la Edge Function `tournament` (op advance).
-- ---------------------------------------------------------------------------------------------
create or replace function public.tournament_get(tournament_id uuid) returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare
  v_me    uuid := public._uid();
  v_t     public.tournaments%rowtype;
  v_room  public.rooms%rowtype;
  v_pub   boolean;
  v_member boolean;
  v_stale boolean;
  v_mine  jsonb;
begin
  select * into v_t from public.tournaments t where t.id = tournament_get.tournament_id;
  if not found then raise exception 'tournament_not_found'; end if;
  select * into v_room from public.rooms r where r.id = v_t.room_id;
  select c.is_public into v_pub from public.tournament_config c where c.room_id = v_t.room_id;
  v_member := public._is_room_member(v_t.room_id, v_me);
  if not v_member and not coalesce(v_pub, false) then raise exception 'not_member'; end if;

  v_stale := v_t.round = 0 or exists (
    select 1
      from jsonb_array_elements(coalesce(v_t.bracket->'rounds', '[]'::jsonb)) r,
           jsonb_array_elements(r->'matches') m
      left join public.matches x on x.id = nullif(m->>'match_id', '')::uuid
     where m->>'status' = 'playing'
       and (coalesce(x.finished, true)
            or ((m->>'show_by')::timestamptz < now()
                and (select count(*) from public.tournament_checkins k where k.match_id = x.id) < 2)));

  select m into v_mine
    from jsonb_array_elements(coalesce(v_t.bracket->'rounds', '[]'::jsonb)) r,
         jsonb_array_elements(r->'matches') m
   where m->>'status' = 'playing' and (m->>'a' = v_me::text or m->>'b' = v_me::text)
   limit 1;

  return jsonb_build_object(
    'tournament', jsonb_build_object('id', v_t.id, 'room_id', v_t.room_id, 'format', v_t.format, 'seeding', v_t.seeding,
                                     'round', v_t.round, 'bracket', v_t.bracket,
                                     'finished', coalesce(v_t.bracket->>'champion', '') <> '', 'created_at', v_t.created_at),
    'room', jsonb_build_object('id', v_room.id, 'status', v_room.status, 'bet', v_room.bet, 'rules', v_room.rules,
                               'max_players', v_room.max_players, 'host', v_room.host, 'code', case when v_member then v_room.code end),
    'config', public._tournament_config_json(v_t.room_id),
    'players', (select coalesce(jsonb_agg(jsonb_build_object(
                  'user_id', p.id, 'username', p.username::text, 'display_name', p.display_name, 'avatar_path', p.avatar_path,
                  'frame_item', p.frame_item, 'title_item', p.title_item, 'rating', coalesce(s.rating, 1000),
                  'seed', nullif(coalesce((select i.ord::int from jsonb_array_elements_text(v_t.bracket->'seeds') with ordinality as i(v, ord)
                                            where i.v = p.id::text), 0), 0),
                  'out', exists (select 1 from public.tournament_out o where o.room_id = v_t.room_id and o.user_id = p.id)
                ) order by p.username), '[]'::jsonb)
                  from jsonb_array_elements_text(coalesce(v_t.bracket->'players', '[]'::jsonb)) pl(id)
                  join public.profiles p on p.id = pl.id::uuid
                  left join public.stats_online s on s.user_id = p.id),
    'my', case when v_mine is null then null else jsonb_build_object(
            'match_key', v_mine->>'id', 'match_id', v_mine->>'match_id', 'show_by', v_mine->>'show_by',
            'opponent', case when v_mine->>'a' = v_me::text then v_mine->>'b' else v_mine->>'a' end,
            'checked_in', exists (select 1 from public.tournament_checkins k
                                   where k.match_id = nullif(v_mine->>'match_id', '')::uuid and k.user_id = v_me)) end,
    'is_member', v_member,
    'escrow_total', (select coalesce(sum(e.amount), 0) from public.escrow e where e.room_id = v_t.room_id),
    'stale', v_stale,
    'server_time', now());
end $$;

-- tournament_mine(): mis torneos en la sala previa o en curso (para volver a entrar).
create or replace function public.tournament_mine() returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare v_me uuid := public._uid();
begin
  return (select coalesce(jsonb_agg(jsonb_build_object(
            'room_id', r.id, 'status', r.status, 'title', c.title, 'format', r.rules->>'format',
            'tournament_id', t.id, 'bet', r.bet, 'max_players', r.max_players, 'config', public._tournament_config_json(r.id),
            'players', (select count(*) from public.room_members x where x.room_id = r.id),
            'out', exists (select 1 from public.tournament_out o where o.room_id = r.id and o.user_id = v_me)
          ) order by r.created_at desc), '[]'::jsonb)
            from public.room_members m
            join public.rooms r on r.id = m.room_id
            left join public.tournament_config c on c.room_id = r.id
            left join public.tournaments t on t.room_id = r.id
           where m.user_id = v_me and r.mode = 'tournament' and r.status in ('lobby', 'playing'));
end $$;

-- ---------------------------------------------------------------------------------------------
-- Solo servicio
-- ---------------------------------------------------------------------------------------------
-- Cierra una partida de torneo sin jugarla (no presentado, retirada o ausencia de los dos): gana `p_winner`; si es null, nadie
-- gana. Deja el estado y un evento `match_end` que el duelo del cliente ya sabe mostrar.
create or replace function public.tournament_match_close(p_match uuid, p_winner uuid, p_reason text default 'no_show') returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_m     public.matches%rowtype;
  v_loser uuid;
  v_side  text;
  v_wins  jsonb;
  v_seq   bigint;
  v_need  integer;
begin
  select * into v_m from public.matches x where x.id = p_match for update;
  if not found then raise exception 'match_not_found'; end if;
  if v_m.finished then return jsonb_build_object('already', true); end if;
  if p_winner is not null then
    if not public._is_room_member(v_m.room_id, p_winner) then raise exception 'not_in_match'; end if;
    select m.user_id into v_loser from public.room_members m where m.room_id = v_m.room_id and m.user_id <> p_winner limit 1;
    v_side := case when v_m.state->'players'->'p'->>'user_id' = p_winner::text then 'p'
                   when v_m.state->'players'->'e'->>'user_id' = p_winner::text then 'e'
                   when (select m.seat from public.room_members m where m.room_id = v_m.room_id and m.user_id = p_winner) = 1 then 'p'
                   else 'e' end;
    v_need := (coalesce((v_m.state->'rules'->>'best_of')::int, 1) + 1) / 2;
    v_wins := jsonb_build_object('p', case when v_side = 'p' then v_need else 0 end, 'e', case when v_side = 'e' then v_need else 0 end);
  else
    v_wins := jsonb_build_object('p', 0, 'e', 0);
  end if;
  update public.matches x
     set finished = true, turn_user = null, deadline = null, version = x.version + 1,
         state = x.state || jsonb_build_object('over', true, 'winner_user', p_winner, 'loser_user', v_loser,
                   'result', jsonb_build_object('winner', v_side, 'reason', p_reason, 'wins', v_wins, 'games', 0))
   where x.id = v_m.id;
  select coalesce(max(e.seq), 0) + 1 into v_seq from public.match_events e where e.match_id = v_m.id;
  insert into public.match_events (match_id, seq, for_user, data)
    values (v_m.id, v_seq, null, jsonb_build_object('kind', 'match_end', 'data',
              jsonb_build_object('winner', v_side, 'reason', p_reason, 'wins', v_wins)));
  update public.rooms r set status = 'finished' where r.id = v_m.room_id;
  if p_winner is not null then
    update public.stats_online s set wins = s.wins + 1 where s.user_id = p_winner;
    update public.stats_online s set losses = s.losses + 1 where s.user_id = v_loser;
  end if;
  return jsonb_build_object('winner', p_winner, 'loser', v_loser);
end $$;

-- Marca como fuera del torneo a quien ya no juega más (idempotente).
create or replace function public.tournament_set_out(p_room uuid, p_users uuid[]) returns integer
language plpgsql volatile security definer set search_path = public, extensions as $$
declare v_n integer;
begin
  insert into public.tournament_out (room_id, user_id)
    select p_room, u from unnest(coalesce(p_users, '{}'::uuid[])) u
     where exists (select 1 from public.room_members m where m.room_id = p_room and m.user_id = u)
    on conflict do nothing;
  get diagnostics v_n = row_count;
  return v_n;
end $$;

-- Cierra el torneo: reparte el bote (p_pcts[i] % para p_users[i]; el resto, al primero), cierra la sala, libera la presencia
-- y suma estadísticas (tournaments_played a todos, tournaments_won al campeón). Llamarla dos veces no paga dos veces.
create or replace function public.tournament_complete(p_room uuid, p_users uuid[], p_pcts numeric[], p_champion uuid) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_room   public.rooms%rowtype;
  v_pot    bigint := 0;
  v_row    record;
  v_n      integer := coalesce(array_length(p_users, 1), 0);
  v_amt    bigint;
  v_paid   bigint := 0;
  v_amts   bigint[] := '{}';
  v_out    jsonb := '{}'::jsonb;
  v_first  boolean;
  i        integer;
begin
  select * into v_room from public.rooms r where r.id = p_room for update;
  if not found then raise exception 'not_found'; end if;
  v_first := v_room.status <> 'finished';
  if v_n = 0 or coalesce(array_length(p_pcts, 1), 0) <> v_n then
    v_out := public.escrow_refund(p_room)->'payout';                 -- sin reparto válido: se devuelve el bote
  else
    for v_row in delete from public.escrow e where e.room_id = p_room returning e.amount loop
      v_pot := v_pot + v_row.amount;
    end loop;
    for i in 1..v_n loop
      v_amt := floor(v_pot * p_pcts[i] / 100.0);
      v_amts := v_amts || v_amt;
      v_paid := v_paid + v_amt;
    end loop;
    v_amts[1] := v_amts[1] + (v_pot - v_paid);
    if v_pot > 0 then
      for i in 1..v_n loop
        if v_amts[i] > 0 then
          perform public._gold_add(p_users[i], v_amts[i], 'bet_win', p_room::text);
          v_out := v_out || jsonb_build_object(p_users[i]::text, v_amts[i]);
        end if;
      end loop;
    end if;
  end if;
  update public.rooms r set status = 'finished' where r.id = p_room;
  update public.presence p set "where" = 'online', room_id = null
   where p.room_id = p_room and p."where" in ('match', 'lobby');
  if v_first then
    update public.stats_online s
       set data = jsonb_set(s.data, '{tournaments_played}', to_jsonb(coalesce((s.data->>'tournaments_played')::int, 0) + 1))
     where s.user_id in (select m.user_id from public.room_members m where m.room_id = p_room);
    if p_champion is not null then
      update public.stats_online s
         set data = jsonb_set(s.data, '{tournaments_won}', to_jsonb(coalesce((s.data->>'tournaments_won')::int, 0) + 1))
       where s.user_id = p_champion;
    end if;
  end if;
  return jsonb_build_object('pot', v_pot, 'payout', v_out);
end $$;

-- ---------------------------------------------------------------------------------------------
-- Permisos
-- ---------------------------------------------------------------------------------------------
revoke all on function
  public._tournament_config_clean(jsonb, public.tournament_config), public._tournament_config_json(uuid)
  from public, anon, authenticated;

revoke all on function
  public.tournament_create(jsonb, integer, integer, jsonb), public.tournament_set_config(uuid, jsonb),
  public.tournament_list_open(integer), public.tournament_join(uuid), public.tournament_start(uuid, boolean),
  public.tournament_checkin(uuid), public.tournament_get(uuid), public.tournament_mine()
  from public, anon, authenticated;
grant execute on function
  public.tournament_create(jsonb, integer, integer, jsonb), public.tournament_set_config(uuid, jsonb),
  public.tournament_list_open(integer), public.tournament_join(uuid), public.tournament_start(uuid, boolean),
  public.tournament_checkin(uuid), public.tournament_get(uuid), public.tournament_mine()
  to authenticated;

revoke all on function
  public.tournament_match_close(uuid, uuid, text), public.tournament_set_out(uuid, uuid[]),
  public.tournament_complete(uuid, uuid[], numeric[], uuid)
  from public, anon, authenticated;
grant execute on function
  public.tournament_match_close(uuid, uuid, text), public.tournament_set_out(uuid, uuid[]),
  public.tournament_complete(uuid, uuid[], numeric[], uuid)
  to service_role;
grant execute on function public._tournament_config_clean(jsonb, public.tournament_config), public._tournament_config_json(uuid)
  to service_role;
