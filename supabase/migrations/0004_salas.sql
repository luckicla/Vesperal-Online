-- Vesperal Online · 0004 · Salas, invitaciones, apuestas (escrow) y cierre de partidas
-- RPC del cliente: room_create, room_join, room_leave, room_set_ready, room_set_team, room_update_rules,
--   room_kick, room_start, room_state, invite_send, invite_respond, my_invites
-- Solo servicio (Edge Functions / tareas): match_commit, escrow_settle, escrow_refund, tournament_match_create, maintenance
-- Errores: not_authenticated, not_found, not_member, not_host, invalid_mode, invalid_max_players, invalid_bet,
--   invalid_rules, bet_too_high, insufficient_gold, already_in_match, room_full, room_not_lobby, wrong_code,
--   not_invited, mode_not_available, not_enough_players, too_many_players, odd_players, players_not_ready,
--   teams_unbalanced, deck_invalid, deck_rarity, deck_rule_not_supported, invalid_team, cannot_kick_host

-- ---------------------------------------------------------------------------------------------
-- Auxiliares de validación
-- ---------------------------------------------------------------------------------------------
create or replace function public._clamp_int(p_j jsonb, p_key text, p_def integer, p_lo integer, p_hi integer)
returns integer language plpgsql immutable as $$
begin
  if p_j is null or jsonb_typeof(p_j->p_key) is distinct from 'number' then return p_def; end if;
  return greatest(p_lo, least(p_hi, floor((p_j->>p_key)::numeric)::integer));
end $$;

create or replace function public._pick_text(p_j jsonb, p_key text, p_allowed text[], p_def text)
returns text language plpgsql immutable as $$
begin
  if p_j is null or p_j->p_key is null or jsonb_typeof(p_j->p_key) = 'null' then return p_def; end if;
  if jsonb_typeof(p_j->p_key) <> 'string' or not ((p_j->>p_key) = any (p_allowed)) then
    raise exception 'invalid_rules';
  end if;
  return p_j->>p_key;
end $$;

create or replace function public._pick_bool(p_j jsonb, p_key text, p_def boolean)
returns boolean language plpgsql immutable as $$
begin
  if p_j is null or p_j->p_key is null or jsonb_typeof(p_j->p_key) = 'null' then return p_def; end if;
  if jsonb_typeof(p_j->p_key) <> 'boolean' then raise exception 'invalid_rules'; end if;
  return (p_j->>p_key)::boolean;
end $$;

-- Límites de jugadores por modo: {min, max}
create or replace function public._mode_limits(p_mode text) returns int[]
language sql immutable as $$
  select case p_mode
    when 'duel' then array[2, 2] when 'ranked' then array[2, 2]
    when 'coop' then array[2, 4] when 'relay' then array[4, 12]
    when 'ffa' then array[3, 8]   when 'tournament' then array[4, 32]
  end
$$;

-- Normas (rooms.rules): conserva solo claves conocidas, con valores válidos y por defecto.
create or replace function public._rules_clean(p_mode text, p_rules jsonb, p_bet integer) returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare
  r   jsonb := case when jsonb_typeof(p_rules) = 'object' then p_rules else '{}'::jsonb end;
  ts  jsonb := public._cfg('turn_seconds');
  o   jsonb;
  v_pk text;
  v_names jsonb;
begin
  if p_mode = 'ranked' then
    -- normas fijas
    return jsonb_build_object('bet', 0, 'turn_seconds', 60, 'deck_rule', 'own', 'max_rarity', 4,
                              'poker_deck', 'own', 'allow_mods', false, 'best_of', 1);
  end if;
  v_pk := coalesce(r->>'poker_deck', 'own');
  if jsonb_typeof(r->'poker_deck') is distinct from 'string' and r->'poker_deck' is not null
     and jsonb_typeof(r->'poker_deck') <> 'null' then raise exception 'invalid_rules'; end if;
  if v_pk not in ('own', 'clasica') and not exists (select 1 from public.shop_items s where s.id = 'poker_deck:' || v_pk and s.kind = 'poker_deck') then
    raise exception 'invalid_rules';
  end if;
  o := jsonb_build_object(
    'bet', p_bet,
    'turn_seconds', public._clamp_int(r, 'turn_seconds', (ts->>'default')::int, (ts->>'min')::int, (ts->>'max')::int),
    'deck_rule', public._pick_text(r, 'deck_rule', array['own', 'random', 'draft'], 'own'),
    'max_rarity', public._clamp_int(r, 'max_rarity', 4, 1, 4),
    'poker_deck', v_pk,
    'allow_mods', public._pick_bool(r, 'allow_mods', true));
  if jsonb_typeof(r->'hp') = 'number' then
    o := o || jsonb_build_object('hp', public._clamp_int(r, 'hp', 40, 10, 200));
  end if;
  if p_mode = 'duel' then
    o := o || jsonb_build_object('best_of', public._clamp_int(r, 'best_of', 1, 1, 5));
    if (o->>'best_of')::int not in (1, 3, 5) then o := o || jsonb_build_object('best_of', 1); end if;
  elsif p_mode = 'coop' then
    o := o || jsonb_build_object(
      'acts', public._clamp_int(r, 'acts', 1, 1, 3),
      'difficulty', public._pick_text(r, 'difficulty', array['Aprendiz', 'Normal', 'Experto'], 'Normal'),
      'boss_set', left(coalesce(case when jsonb_typeof(r->'boss_set') = 'string' then r->>'boss_set' end, 'default'), 32));
  elsif p_mode = 'relay' then
    v_names := '[]'::jsonb;
    if jsonb_typeof(r->'team_names') = 'array' then
      select coalesce(jsonb_agg(left(t.v, 24)), '[]'::jsonb) into v_names
        from (select x.v from jsonb_array_elements_text(r->'team_names') with ordinality as x(v, n) order by x.n limit 8) t;
    end if;
    o := o || jsonb_build_object(
      'win', public._pick_text(r, 'win', array['team_hp', 'rounds', 'last_table'], 'team_hp'),
      'rounds', public._clamp_int(r, 'rounds', 5, 1, 20),
      'team_hp', public._clamp_int(r, 'team_hp', 80, 20, 400),
      'team_names', v_names);
  elsif p_mode = 'tournament' then
    o := o || jsonb_build_object(
      'format', public._pick_text(r, 'format', array['single_elim', 'double_elim', 'round_robin', 'swiss', 'groups_then_elim'], 'single_elim'),
      'seeding', public._pick_text(r, 'seeding', array['random', 'rating'], 'random'),
      'match_mode', 'duel',
      'best_of', public._clamp_int(r, 'best_of', 1, 1, 5));
    if (o->>'best_of')::int not in (1, 3, 5) then o := o || jsonb_build_object('best_of', 1); end if;
  end if;
  return o;
end $$;

create or replace function public._gen_room_code() returns text
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_alpha constant text := 'ABCDEFGHJKLMNPQRSTUVWXYZ';   -- sin I ni O
  v_code text; i int; tries int := 0;
begin
  loop
    v_code := '';
    for i in 1..6 loop v_code := v_code || substr(v_alpha, public._rand_int(24), 1); end loop;
    exit when not exists (select 1 from public.rooms r where r.code = v_code);
    tries := tries + 1;
    if tries > 20 then raise exception 'code_generation_failed'; end if;
  end loop;
  return v_code;
end $$;

-- ---------------------------------------------------------------------------------------------
-- Mazos de los jugadores (instantánea al empezar)
-- ---------------------------------------------------------------------------------------------
-- Mazo aleatorio de 17 cartas distintas (norma deck_rule = random): 9 criaturas, 5 hechizos y 3 más.
create or replace function public._random_mazo(p_max_rarity integer) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare v jsonb;
begin
  with u as (
    select c.id from public.card_catalog c
     where c.collectible and c.set_id is null and c.rarity <= p_max_rarity and c.type in ('unit', 'reinforce') and c.cost <= 5
     order by public._rand() limit 9),
  s as (
    select c.id from public.card_catalog c
     where c.collectible and c.set_id is null and c.rarity <= p_max_rarity and c.type = 'spell'
     order by public._rand() limit 5),
  o as (
    select c.id from public.card_catalog c
     where c.collectible and c.set_id is null and c.rarity <= p_max_rarity
       and c.id not in (select id from u) and c.id not in (select id from s)
     order by public._rand() limit 3)
  select to_jsonb(array(select id from u union all select id from s union all select id from o)) into v;
  return v;
end $$;

-- ¿Es válido el mazo del jugador para estas normas? Devuelve la instantánea (spec) o lanza el error.
-- spec: {user_id, deck, poker, mazo:[card_id], hp?}
create or replace function public._member_spec(p_user uuid, p_rules jsonb) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_inv     jsonb;
  v_rule    text := coalesce(p_rules->>'deck_rule', 'own');
  v_maxr    integer := coalesce((p_rules->>'max_rarity')::int, 4);
  v_mazo    jsonb;
  v_deck    text;
  v_poker   text;
  v_pk_rule text := coalesce(p_rules->>'poker_deck', 'own');
  v_bad     integer;
  v_spec    jsonb;
begin
  select i.decks into v_inv from public.inventory i where i.user_id = p_user;
  if v_inv is null then raise exception 'deck_invalid'; end if;
  if v_rule = 'draft' then raise exception 'deck_rule_not_supported'; end if;
  if v_rule = 'random' then
    v_mazo := public._random_mazo(v_maxr);
  else
    v_mazo := coalesce(v_inv->'mazo', '[]'::jsonb);
    if jsonb_typeof(v_mazo) <> 'array' or jsonb_array_length(v_mazo) not between 10 and 17 then raise exception 'deck_invalid'; end if;
    -- cada carta existe, y no hay más copias (máx. 3) que las que posee
    select count(*) into v_bad from (
      select x.id, count(*) as n
        from jsonb_array_elements_text(v_mazo) as x(id)
       group by x.id) t
      left join public.card_catalog c on c.id = t.id and c.collectible
      left join public.collections k on k.user_id = p_user and k.card_id = t.id
     where c.id is null or t.n > least(3, coalesce(k.count, 0));
    if v_bad > 0 then raise exception 'deck_invalid'; end if;
    select count(*) into v_bad
      from jsonb_array_elements_text(v_mazo) as x(id)
      join public.card_catalog c on c.id = x.id
     where c.rarity > v_maxr;
    if v_bad > 0 then raise exception 'deck_rarity'; end if;
  end if;
  -- baraja de la mesa (vida y ventaja): la elegida si la posee; si no, la inicial
  v_deck := coalesce(v_inv->>'deck', 'starter');
  if v_deck <> 'starter' and not coalesce((v_inv->'decks'->>v_deck)::boolean, false) then v_deck := 'starter'; end if;
  -- baraja de póker: la propia o la fijada por la norma
  if v_pk_rule = 'own' then
    v_poker := coalesce(v_inv->>'poker', 'clasica');
    if v_poker <> 'clasica' and not coalesce((v_inv->'pokerDecks'->>v_poker)::boolean, false) then v_poker := 'clasica'; end if;
  else
    v_poker := v_pk_rule;
  end if;
  v_spec := jsonb_build_object('user_id', p_user, 'deck', v_deck, 'poker', v_poker, 'mazo', v_mazo);
  if p_rules ? 'hp' then v_spec := v_spec || jsonb_build_object('hp', (p_rules->>'hp')::int); end if;
  return v_spec;
end $$;

-- ---------------------------------------------------------------------------------------------
-- Estado de la sala (lo que ve un miembro)
-- ---------------------------------------------------------------------------------------------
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

-- ---------------------------------------------------------------------------------------------
-- Entrar y salir (internos)
-- ---------------------------------------------------------------------------------------------
create or replace function public._room_leave_internal(p_room uuid, p_user uuid) returns void
language plpgsql volatile security definer set search_path = public, extensions as $$
declare v_host uuid; v_new uuid;
begin
  delete from public.room_members m where m.room_id = p_room and m.user_id = p_user;
  update public.presence p set room_id = null,
         "where" = case when p."where" in ('lobby', 'match') then 'online' else p."where" end
   where p.user_id = p_user and p.room_id = p_room;
  select r.host into v_host from public.rooms r where r.id = p_room for update;
  if not found then return; end if;
  if not exists (select 1 from public.room_members m where m.room_id = p_room) then
    delete from public.rooms r where r.id = p_room;
    return;
  end if;
  if v_host = p_user then
    select m.user_id into v_new from public.room_members m where m.room_id = p_room order by m.joined_at, m.seat limit 1;
    update public.rooms r set host = v_new where r.id = p_room;
    update public.room_members m set ready = true where m.room_id = p_room and m.user_id = v_new;
  end if;
end $$;

-- Antes de entrar en una sala nueva: si estás en otra partida, error; si estás en otra sala previa, sales.
create or replace function public._prepare_enter(p_user uuid) returns void
language plpgsql volatile security definer set search_path = public, extensions as $$
declare v_r record;
begin
  if exists (select 1 from public.room_members m join public.rooms r on r.id = m.room_id
              where m.user_id = p_user and r.status = 'playing') then
    raise exception 'already_in_match';
  end if;
  for v_r in select m.room_id from public.room_members m join public.rooms r on r.id = m.room_id
              where m.user_id = p_user and r.status in ('lobby', 'finished') loop
    perform public._room_leave_internal(v_r.room_id, p_user);
  end loop;
  delete from public.match_queue q where q.user_id = p_user;
end $$;

create or replace function public._room_add_member(p_room uuid, p_user uuid, p_ready boolean) returns void
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_room public.rooms%rowtype;
  v_seat integer;
  v_team integer;
begin
  select * into v_room from public.rooms r where r.id = p_room;
  select s into v_seat from generate_series(1, v_room.max_players) s
   where s not in (select m.seat from public.room_members m where m.room_id = p_room) order by s limit 1;
  if v_seat is null then raise exception 'room_full'; end if;
  v_team := case v_room.mode
    when 'coop' then 1
    when 'relay' then
      case when (select count(*) from public.room_members m where m.room_id = p_room and m.team = 1)
              <= (select count(*) from public.room_members m where m.room_id = p_room and m.team = 2) then 1 else 2 end
    else v_seat end;
  insert into public.room_members (room_id, user_id, team, seat, ready) values (p_room, p_user, v_team, v_seat, p_ready);
  insert into public.presence as p (user_id, "where", room_id, updated_at) values (p_user, 'lobby', p_room, now())
    on conflict (user_id) do update set "where" = 'lobby', room_id = p_room, updated_at = now();
end $$;

-- ---------------------------------------------------------------------------------------------
-- RPC de salas
-- ---------------------------------------------------------------------------------------------
-- room_create(mode, rules, bet, max_players): crea una sala y te mete dentro como anfitrión.
create or replace function public.room_create(mode text, rules jsonb default '{}'::jsonb, bet integer default 0, max_players integer default null)
returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_me    uuid := public._uid();
  v_mode  text := lower(btrim(coalesce(room_create.mode, '')));
  v_lim   int[];
  v_max   integer;
  v_bet   integer := coalesce(room_create.bet, 0);
  v_cfg   integer := (public._cfg('max_bet'))::text::integer;
  v_rules jsonb;
  v_id    uuid;
begin
  v_lim := public._mode_limits(v_mode);
  if v_lim is null then raise exception 'invalid_mode'; end if;
  v_max := coalesce(room_create.max_players, v_lim[2]);
  if v_max < v_lim[1] or v_max > v_lim[2] then raise exception 'invalid_max_players'; end if;
  if v_mode = 'relay' and v_max % 2 <> 0 then raise exception 'invalid_max_players'; end if;
  if v_mode = 'ranked' then v_bet := 0; end if;
  if v_bet < 0 then raise exception 'invalid_bet'; end if;
  if v_bet > v_cfg then raise exception 'bet_too_high'; end if;
  if v_bet > 0 and (select w.gold from public.wallets w where w.user_id = v_me) < v_bet then raise exception 'insufficient_gold'; end if;
  v_rules := public._rules_clean(v_mode, room_create.rules, v_bet);
  perform public._prepare_enter(v_me);
  insert into public.rooms (code, mode, host, rules, bet, status, max_players)
    values (public._gen_room_code(), v_mode, v_me, v_rules, v_bet, 'lobby', v_max)
    returning id into v_id;
  perform public._room_add_member(v_id, v_me, true);
  return public._room_state_json(v_id, v_me);
end $$;

-- room_join(code_or_id): por código de 6 letras, o por id si te han invitado o un amigo tuyo está dentro.
create or replace function public.room_join(code_or_id text) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_me   uuid := public._uid();
  v_in   text := btrim(coalesce(room_join.code_or_id, ''));
  v_room public.rooms%rowtype;
begin
  if v_in ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    select * into v_room from public.rooms r where r.id = v_in::uuid for update;
    if not found then raise exception 'not_found'; end if;
    if not public._is_room_member(v_room.id, v_me)
       and not exists (select 1 from public.invites i
                        where i.room_id = v_room.id and i.to_user = v_me and i.status = 'pending'
                          and i.created_at > now() - make_interval(secs => (public._cfg('invite_ttl_s'))::text::int))
       and not exists (select 1 from public.room_members m
                        where m.room_id = v_room.id and public._are_friends(v_me, m.user_id)) then
      raise exception 'not_invited';
    end if;
  else
    if upper(v_in) !~ '^[A-Z]{6}$' then raise exception 'wrong_code'; end if;
    select * into v_room from public.rooms r where r.code = upper(v_in) for update;
    if not found then raise exception 'wrong_code'; end if;
  end if;
  if public._is_room_member(v_room.id, v_me) then
    return public._room_state_json(v_room.id, v_me);        -- ya estabas dentro
  end if;
  if v_room.status <> 'lobby' then raise exception 'room_not_lobby'; end if;
  if (select count(*) from public.room_members m where m.room_id = v_room.id) >= v_room.max_players then raise exception 'room_full'; end if;
  if v_room.bet > 0 and (select w.gold from public.wallets w where w.user_id = v_me) < v_room.bet then raise exception 'insufficient_gold'; end if;
  perform public._prepare_enter(v_me);
  perform public._room_add_member(v_room.id, v_me, false);
  update public.invites i set status = 'accepted' where i.room_id = v_room.id and i.to_user = v_me and i.status = 'pending';
  return public._room_state_json(v_room.id, v_me);
end $$;

-- room_leave(room_id): sales de la sala. Si eras el anfitrión, pasa al miembro más antiguo.
create or replace function public.room_leave(room_id uuid) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_me   uuid := public._uid();
  v_room public.rooms%rowtype;
begin
  select * into v_room from public.rooms r where r.id = room_leave.room_id for update;
  if not found or not public._is_room_member(v_room.id, v_me) then raise exception 'not_member'; end if;
  if v_room.status = 'playing' then raise exception 'already_in_match'; end if;
  perform public._room_leave_internal(v_room.id, v_me);
  return jsonb_build_object('left', true);
end $$;

-- room_set_ready(room_id, ready)
create or replace function public.room_set_ready(room_id uuid, ready boolean) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_me   uuid := public._uid();
  v_room public.rooms%rowtype;
  v_want boolean := coalesce(room_set_ready.ready, false);
begin
  select * into v_room from public.rooms r where r.id = room_set_ready.room_id for update;
  if not found or not public._is_room_member(v_room.id, v_me) then raise exception 'not_member'; end if;
  if v_room.status <> 'lobby' then raise exception 'room_not_lobby'; end if;
  if v_want then
    if v_room.bet > 0 and (select w.gold from public.wallets w where w.user_id = v_me) < v_room.bet then raise exception 'insufficient_gold'; end if;
    perform public._member_spec(v_me, v_room.rules);     -- lanza deck_invalid / deck_rarity si el mazo no vale
  end if;
  update public.room_members m set ready = v_want where m.room_id = v_room.id and m.user_id = v_me;
  return public._room_state_json(v_room.id, v_me);
end $$;

-- room_set_team(room_id, team)
create or replace function public.room_set_team(room_id uuid, team integer) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_me   uuid := public._uid();
  v_room public.rooms%rowtype;
  v_team integer := room_set_team.team;
begin
  select * into v_room from public.rooms r where r.id = room_set_team.room_id for update;
  if not found or not public._is_room_member(v_room.id, v_me) then raise exception 'not_member'; end if;
  if v_room.status <> 'lobby' then raise exception 'room_not_lobby'; end if;
  if v_team is null or v_team < 1 or v_team > (case when v_room.mode = 'relay' then 2 else v_room.max_players end) then
    raise exception 'invalid_team';
  end if;
  if v_room.mode = 'relay'
     and (select count(*) from public.room_members m where m.room_id = v_room.id and m.team = v_team and m.user_id <> v_me) >= v_room.max_players / 2 then
    raise exception 'invalid_team';
  end if;
  update public.room_members m set team = v_team where m.room_id = v_room.id and m.user_id = v_me;
  return public._room_state_json(v_room.id, v_me);
end $$;

-- room_update_rules(room_id, rules, bet): solo el anfitrión. Quita el «listo» a los demás.
create or replace function public.room_update_rules(room_id uuid, rules jsonb, bet integer default null) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_me   uuid := public._uid();
  v_room public.rooms%rowtype;
  v_bet  integer;
  v_cfg  integer := (public._cfg('max_bet'))::text::integer;
  v_rules jsonb;
begin
  select * into v_room from public.rooms r where r.id = room_update_rules.room_id for update;
  if not found or not public._is_room_member(v_room.id, v_me) then raise exception 'not_member'; end if;
  if v_room.host <> v_me then raise exception 'not_host'; end if;
  if v_room.status <> 'lobby' then raise exception 'room_not_lobby'; end if;
  v_bet := case when v_room.mode = 'ranked' then 0
                else coalesce(room_update_rules.bet, case when jsonb_typeof(room_update_rules.rules->'bet') = 'number' then (room_update_rules.rules->>'bet')::int end, v_room.bet) end;
  if v_bet < 0 then raise exception 'invalid_bet'; end if;
  if v_bet > v_cfg then raise exception 'bet_too_high'; end if;
  if v_bet > 0 and (select w.gold from public.wallets w where w.user_id = v_me) < v_bet then raise exception 'insufficient_gold'; end if;
  v_rules := public._rules_clean(v_room.mode, room_update_rules.rules, v_bet);
  update public.rooms r set rules = v_rules, bet = v_bet where r.id = v_room.id;
  update public.room_members m set ready = false where m.room_id = v_room.id and m.user_id <> v_room.host;
  return public._room_state_json(v_room.id, v_me);
end $$;

-- room_kick(room_id, user_id): el anfitrión expulsa a un jugador (solo en la sala previa).
create or replace function public.room_kick(room_id uuid, user_id uuid) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_me   uuid := public._uid();
  v_room public.rooms%rowtype;
begin
  select * into v_room from public.rooms r where r.id = room_kick.room_id for update;
  if not found or not public._is_room_member(v_room.id, v_me) then raise exception 'not_member'; end if;
  if v_room.host <> v_me then raise exception 'not_host'; end if;
  if v_room.status <> 'lobby' then raise exception 'room_not_lobby'; end if;
  if room_kick.user_id = v_me then raise exception 'cannot_kick_host'; end if;
  if not public._is_room_member(v_room.id, room_kick.user_id) then raise exception 'not_found'; end if;
  perform public._room_leave_internal(v_room.id, room_kick.user_id);
  return public._room_state_json(v_room.id, v_me);
end $$;

-- room_state(room_id): sala, miembros, partida/torneo actual y bote.
create or replace function public.room_state(room_id uuid) returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare v_me uuid := public._uid();
begin
  if not public._is_room_member(room_state.room_id, v_me) then raise exception 'not_member'; end if;
  return public._room_state_json(room_state.room_id, v_me);
end $$;

-- room_start(room_id): comprueba todo, bloquea las apuestas en `escrow` y crea la partida (o el torneo).
-- Devuelve el estado de la sala (con match_id o tournament_id).
create or replace function public.room_start(room_id uuid) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_me     uuid := public._uid();
  v_room   public.rooms%rowtype;
  v_lim    int[];
  v_n      integer;
  v_m      record;
  v_specs  jsonb := '[]'::jsonb;
  v_spec   jsonb;
  v_match  uuid;
  v_t1     integer;
  v_t2     integer;
begin
  select * into v_room from public.rooms r where r.id = room_start.room_id for update;
  if not found or not public._is_room_member(v_room.id, v_me) then raise exception 'not_member'; end if;
  if v_room.host <> v_me then raise exception 'not_host'; end if;
  if v_room.status <> 'lobby' then raise exception 'room_not_lobby'; end if;
  if not (public._cfg('modes_enabled') ? v_room.mode) then raise exception 'mode_not_available'; end if;
  v_lim := public._mode_limits(v_room.mode);
  select count(*) into v_n from public.room_members m where m.room_id = v_room.id;
  if v_n < v_lim[1] then raise exception 'not_enough_players'; end if;
  if v_n > v_lim[2] then raise exception 'too_many_players'; end if;
  if v_room.mode in ('relay') and v_n % 2 <> 0 then raise exception 'odd_players'; end if;
  if exists (select 1 from public.room_members m where m.room_id = v_room.id and m.user_id <> v_room.host and not m.ready) then
    raise exception 'players_not_ready';
  end if;
  if v_room.mode = 'relay' then
    select count(*) filter (where m.team = 1), count(*) filter (where m.team = 2) into v_t1, v_t2
      from public.room_members m where m.room_id = v_room.id;
    if v_t1 <> v_t2 then raise exception 'teams_unbalanced'; end if;
  end if;
  -- apuestas: todos deben poder pagarlas; se bloquean en escrow
  for v_m in select m.user_id, m.seat, m.team from public.room_members m where m.room_id = v_room.id order by m.seat loop
    if v_room.bet > 0 and (select w.gold from public.wallets w where w.user_id = v_m.user_id) < v_room.bet then
      raise exception 'insufficient_gold';
    end if;
    if v_room.mode <> 'tournament' then
      v_spec := public._member_spec(v_m.user_id, v_room.rules) || jsonb_build_object('seat', v_m.seat, 'team', v_m.team);
      v_specs := v_specs || jsonb_build_array(v_spec);
    else
      perform public._member_spec(v_m.user_id, v_room.rules);          -- solo comprueba que el mazo vale
    end if;
  end loop;
  if v_room.bet > 0 then
    for v_m in select m.user_id from public.room_members m where m.room_id = v_room.id loop
      perform public._gold_add(v_m.user_id, -v_room.bet, 'bet_lock', v_room.id::text);
      insert into public.escrow (room_id, user_id, amount) values (v_room.id, v_m.user_id, v_room.bet);
    end loop;
  end if;
  update public.rooms r set status = 'playing' where r.id = v_room.id;
  update public.room_members m set ready = true where m.room_id = v_room.id;
  update public.presence p set "where" = 'match', room_id = v_room.id, updated_at = now()
   where p.user_id in (select m.user_id from public.room_members m where m.room_id = v_room.id);
  if v_room.mode = 'tournament' then
    insert into public.tournaments (room_id, format, seeding, bracket, round)
      values (v_room.id, v_room.rules->>'format', v_room.rules->>'seeding',
              jsonb_build_object('players', (select jsonb_agg(m.user_id order by m.seat) from public.room_members m where m.room_id = v_room.id),
                                 'rounds', '[]'::jsonb, 'rev', 0), 0);
  else
    insert into public.matches (room_id, mode, state, version)
      values (v_room.id, v_room.mode,
              jsonb_build_object('init', false, 'rules', v_room.rules, 'specs', v_specs), 0)
      returning id into v_match;
  end if;
  return public._room_state_json(v_room.id, v_me);
end $$;

-- ---------------------------------------------------------------------------------------------
-- Invitaciones
-- ---------------------------------------------------------------------------------------------
-- invite_send(user_id, room_id): invita a un amigo a tu sala previa.
create or replace function public.invite_send(user_id uuid, room_id uuid) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_me   uuid := public._uid();
  v_to   uuid := invite_send.user_id;
  v_room public.rooms%rowtype;
  v_id   uuid;
begin
  select * into v_room from public.rooms r where r.id = invite_send.room_id for update;
  if not found or not public._is_room_member(v_room.id, v_me) then raise exception 'not_member'; end if;
  if v_room.status <> 'lobby' then raise exception 'room_not_lobby'; end if;
  if v_to is null or v_to = v_me or not public._are_friends(v_me, v_to) then raise exception 'invalid_user'; end if;
  if public._is_room_member(v_room.id, v_to) then raise exception 'already_member'; end if;
  if (select count(*) from public.invites i where i.room_id = v_room.id and i.status = 'pending') >= 30 then raise exception 'invite_limit'; end if;
  select i.id into v_id from public.invites i
   where i.room_id = v_room.id and i.to_user = v_to and i.status = 'pending' for update;
  if found then
    update public.invites i set created_at = now(), from_user = v_me where i.id = v_id;
  else
    insert into public.invites (from_user, to_user, room_id) values (v_me, v_to, v_room.id) returning id into v_id;
  end if;
  return jsonb_build_object('invite_id', v_id);
end $$;

-- invite_respond(invite_id, accept): al aceptar entras en la sala (devuelve su estado).
create or replace function public.invite_respond(invite_id uuid, accept boolean) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_me  uuid := public._uid();
  v_inv public.invites%rowtype;
begin
  select * into v_inv from public.invites i where i.id = invite_respond.invite_id for update;
  if not found or v_inv.to_user <> v_me then raise exception 'not_found'; end if;
  if v_inv.status <> 'pending'
     or v_inv.created_at <= now() - make_interval(secs => (public._cfg('invite_ttl_s'))::text::int) then
    update public.invites i set status = 'expired' where i.id = v_inv.id and i.status = 'pending';
    raise exception 'invite_expired';
  end if;
  if not coalesce(invite_respond.accept, false) then
    update public.invites i set status = 'declined' where i.id = v_inv.id;
    return jsonb_build_object('status', 'declined');
  end if;
  return public.room_join(v_inv.room_id::text);       -- marca la invitación como aceptada
end $$;

-- my_invites(): invitaciones pendientes y vigentes.
create or replace function public.my_invites() returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_me  uuid := public._uid();
  v_ttl integer := (public._cfg('invite_ttl_s'))::text::integer;
  v_out jsonb;
begin
  update public.invites i set status = 'expired'
   where i.to_user = v_me and i.status = 'pending' and i.created_at <= now() - make_interval(secs => v_ttl);
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', i.id, 'room_id', i.room_id, 'room_code', r.code, 'mode', r.mode, 'bet', r.bet,
           'created_at', i.created_at,
           'from', jsonb_build_object('user_id', p.id, 'username', p.username::text, 'display_name', p.display_name,
                                      'avatar_path', p.avatar_path)) order by i.created_at desc), '[]'::jsonb) into v_out
    from public.invites i
    join public.rooms r on r.id = i.room_id and r.status = 'lobby'
    join public.profiles p on p.id = i.from_user
   where i.to_user = v_me and i.status = 'pending';
  return v_out;
end $$;

-- ---------------------------------------------------------------------------------------------
-- Escrow y cierre de partida (solo servicio)
-- ---------------------------------------------------------------------------------------------
-- Reparte el bote entre los ganadores a partes iguales (el resto, al primero). Sin ganadores: devuelve las apuestas.
create or replace function public.escrow_settle(p_room uuid, p_winners uuid[]) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_rows  record;
  v_pot   bigint := 0;
  v_n     integer := coalesce(array_length(p_winners, 1), 0);
  v_share bigint;
  v_rest  bigint;
  i       integer;
  v_out   jsonb := '{}'::jsonb;
  v_members uuid[] := '{}';
begin
  -- se borran las filas primero: llamarla dos veces no paga dos veces
  for v_rows in delete from public.escrow e where e.room_id = p_room returning e.user_id, e.amount loop
    v_pot := v_pot + v_rows.amount;
    v_members := v_members || v_rows.user_id;
    if v_n = 0 then
      perform public._gold_add(v_rows.user_id, v_rows.amount, 'bet_refund', p_room::text);
      v_out := v_out || jsonb_build_object(v_rows.user_id::text, v_rows.amount);
    end if;
  end loop;
  if v_n = 0 or v_pot = 0 then return jsonb_build_object('pot', v_pot, 'payout', v_out); end if;
  v_share := v_pot / v_n;
  v_rest  := v_pot - v_share * v_n;
  for i in 1..v_n loop
    perform public._gold_add(p_winners[i], v_share + case when i = 1 then v_rest else 0 end, 'bet_win', p_room::text);
    v_out := v_out || jsonb_build_object(p_winners[i]::text, v_share + case when i = 1 then v_rest else 0 end);
  end loop;
  return jsonb_build_object('pot', v_pot, 'payout', v_out);
end $$;

create or replace function public.escrow_refund(p_room uuid) returns jsonb
language sql volatile security definer set search_path = public, extensions as $$
  select public.escrow_settle(p_room, '{}'::uuid[])
$$;

-- match_commit: guarda un paso de la partida de forma atómica (control de versión), añade sus eventos y,
-- si la partida acaba (p_result no nulo), reparte el escrow, actualiza estadísticas y puntuación Elo.
--   p_events: [{"for_user": uuid|null, "data": {...}}]
--   p_result: {"winners": [uuid], "losers": [uuid], "reason": text}   (winners vacío = nadie gana: se devuelve el bote)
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
      v_rate := jsonb_build_object('winner', jsonb_build_object('user_id', v_win[1], 'before', v_ra, 'after', v_ra + v_d),
                                   'loser', jsonb_build_object('user_id', v_los[1], 'before', v_rb, 'after', greatest(0, v_rb - v_d)));
    end if;
  end if;
  return jsonb_build_object('version', v_m.version + 1, 'finished', v_fin, 'payout', v_pay, 'rating', v_rate);
end $$;

-- tournament_match_create: crea una partida de torneo (sala hija 1 contra 1 + partida) con los mazos de ahora.
create or replace function public.tournament_match_create(p_tournament uuid, p_a uuid, p_b uuid, p_info jsonb default '{}'::jsonb)
returns uuid
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_t     public.tournaments%rowtype;
  v_room  public.rooms%rowtype;
  v_rules jsonb;
  v_child uuid;
  v_match uuid;
begin
  select * into v_t from public.tournaments t where t.id = p_tournament for update;
  if not found then raise exception 'not_found'; end if;
  select * into v_room from public.rooms r where r.id = v_t.room_id;
  if not public._is_room_member(v_room.id, p_a) or not public._is_room_member(v_room.id, p_b) then raise exception 'not_member'; end if;
  v_rules := public._rules_clean('duel', jsonb_build_object(
      'deck_rule', v_room.rules->'deck_rule', 'max_rarity', v_room.rules->'max_rarity', 'poker_deck', v_room.rules->'poker_deck',
      'allow_mods', v_room.rules->'allow_mods', 'turn_seconds', v_room.rules->'turn_seconds',
      'hp', v_room.rules->'hp', 'best_of', v_room.rules->'best_of'), 0)
    || jsonb_build_object('tournament_room', v_room.id::text, 'tournament_id', v_t.id::text, 'info', coalesce(p_info, '{}'::jsonb));
  insert into public.rooms (code, mode, host, rules, bet, status, max_players)
    values (public._gen_room_code(), 'duel', p_a, v_rules, 0, 'playing', 2) returning id into v_child;
  insert into public.room_members (room_id, user_id, team, seat, ready) values (v_child, p_a, 1, 1, true), (v_child, p_b, 2, 2, true);
  insert into public.matches (room_id, mode, state, version)
    values (v_child, 'duel', jsonb_build_object('init', false, 'rules', v_rules, 'specs', jsonb_build_array(
        public._member_spec(p_a, v_rules) || jsonb_build_object('seat', 1, 'team', 1),
        public._member_spec(p_b, v_rules) || jsonb_build_object('seat', 2, 'team', 2))), 0)
    returning id into v_match;
  return v_match;
end $$;

-- Mantenimiento (llamar cada pocos minutos, p. ej. con pg_cron): cierra partidas abandonadas y devuelve su bote,
-- borra salas previas vacías o muertas, invitaciones caducadas, colas viejas y eventos de partidas ya terminadas.
create or replace function public.maintenance() returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_m record;
  v_n_m integer := 0;
  v_n_r integer := 0;
begin
  -- partidas que nadie mueve desde hace 15 minutos (el plazo del turno ya pasó)
  for v_m in select m.id, m.room_id from public.matches m
              where not m.finished and m.deadline is not null and m.deadline < now() - interval '15 minutes' loop
    update public.matches m set finished = true, turn_user = null, deadline = null, version = m.version + 1 where m.id = v_m.id;
    update public.rooms r set status = 'finished' where r.id = v_m.room_id;
    perform public.escrow_refund(v_m.room_id);
    update public.presence p set "where" = 'online', room_id = null where p.room_id = v_m.room_id and p."where" = 'match';
    v_n_m := v_n_m + 1;
  end loop;
  -- partidas sin plazo que nunca llegaron a arrancar (nadie hizo poll) tras 30 minutos
  for v_m in select m.id, m.room_id from public.matches m
              where not m.finished and m.deadline is null and m.created_at < now() - interval '30 minutes' loop
    update public.matches m set finished = true, turn_user = null, version = m.version + 1 where m.id = v_m.id;
    update public.rooms r set status = 'finished' where r.id = v_m.room_id;
    perform public.escrow_refund(v_m.room_id);
    v_n_m := v_n_m + 1;
  end loop;
  -- torneos que llevan 12 horas sin terminar: se cierran y se devuelve el bote
  for v_m in select r.id as room_id from public.rooms r
              where r.mode = 'tournament' and r.status = 'playing' and r.created_at < now() - interval '12 hours' loop
    update public.rooms r set status = 'finished' where r.id = v_m.room_id;
    perform public.escrow_refund(v_m.room_id);
    update public.presence p set "where" = 'online', room_id = null where p.room_id = v_m.room_id;
  end loop;
  -- salas previas abandonadas: nadie del grupo ha dado señales de vida en 30 minutos
  delete from public.rooms r
   where r.status = 'lobby'
     and r.created_at < now() - interval '30 minutes'
     and not exists (select 1 from public.room_members m join public.presence p on p.user_id = m.user_id
                      where m.room_id = r.id and p.updated_at > now() - interval '30 minutes');
  get diagnostics v_n_r = row_count;
  delete from public.rooms r where r.status = 'finished' and r.created_at < now() - interval '2 days';
  update public.invites i set status = 'expired'
   where i.status = 'pending' and i.created_at < now() - make_interval(secs => (public._cfg('invite_ttl_s'))::text::int);
  delete from public.invites i where i.created_at < now() - interval '1 day' and i.status <> 'pending';
  delete from public.match_queue q
   where q.joined_at < now() - make_interval(secs => coalesce((public._cfg('queue')->>'timeout_s')::int, 300) + 60);
  delete from public.match_events e using public.matches m
   where m.id = e.match_id and m.finished and m.created_at < now() - interval '1 day';
  return jsonb_build_object('matches_closed', v_n_m, 'rooms_deleted', v_n_r);
end $$;

-- ---------------------------------------------------------------------------------------------
-- Permisos
-- ---------------------------------------------------------------------------------------------
revoke all on function
  public._clamp_int(jsonb, text, integer, integer, integer), public._pick_text(jsonb, text, text[], text),
  public._pick_bool(jsonb, text, boolean), public._mode_limits(text), public._rules_clean(text, jsonb, integer),
  public._gen_room_code(), public._random_mazo(integer), public._member_spec(uuid, jsonb),
  public._room_state_json(uuid, uuid), public._room_leave_internal(uuid, uuid), public._prepare_enter(uuid),
  public._room_add_member(uuid, uuid, boolean)
  from public, anon, authenticated;

revoke all on function
  public.room_create(text, jsonb, integer, integer), public.room_join(text), public.room_leave(uuid),
  public.room_set_ready(uuid, boolean), public.room_set_team(uuid, integer), public.room_update_rules(uuid, jsonb, integer),
  public.room_kick(uuid, uuid), public.room_start(uuid), public.room_state(uuid),
  public.invite_send(uuid, uuid), public.invite_respond(uuid, boolean), public.my_invites()
  from public, anon, authenticated;
grant execute on function
  public.room_create(text, jsonb, integer, integer), public.room_join(text), public.room_leave(uuid),
  public.room_set_ready(uuid, boolean), public.room_set_team(uuid, integer), public.room_update_rules(uuid, jsonb, integer),
  public.room_kick(uuid, uuid), public.room_start(uuid), public.room_state(uuid),
  public.invite_send(uuid, uuid), public.invite_respond(uuid, boolean), public.my_invites()
  to authenticated;

-- solo clave de servicio (Edge Functions)
revoke all on function
  public.escrow_settle(uuid, uuid[]), public.escrow_refund(uuid),
  public.match_commit(uuid, integer, jsonb, uuid, timestamptz, jsonb, jsonb),
  public.tournament_match_create(uuid, uuid, uuid, jsonb), public.maintenance()
  from public, anon, authenticated;
grant execute on function
  public.escrow_settle(uuid, uuid[]), public.escrow_refund(uuid),
  public.match_commit(uuid, integer, jsonb, uuid, timestamptz, jsonb, jsonb),
  public.tournament_match_create(uuid, uuid, uuid, jsonb), public.maintenance()
  to service_role;

-- Tarea programada cada 5 minutos, si pg_cron está disponible (en Supabase: Database > Extensions > pg_cron).
do $$
begin
  if exists (select 1 from pg_available_extensions where name = 'pg_cron') then
    create extension if not exists pg_cron;
    perform cron.schedule('vesperal-maintenance', '*/5 * * * *', 'select public.maintenance()');
  end if;
exception when others then
  raise notice 'pg_cron no disponible: programa public.maintenance() a mano (%).', sqlerrm;
end $$;
