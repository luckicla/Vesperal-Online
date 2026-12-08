-- Vesperal Online · 0037 · Mazo y baraja de póker de cada jugador en la sala
-- Cada miembro de una sala previa elige SU mazo y SU baraja de póker sin salir de la sala: su mazo online guardado o un
-- mazo TEMPORAL solo para esa partida (no se guarda en sus mazos), y cualquiera de sus barajas de póker compradas.
-- Lo elegido vive en room_members.loadout y es lo que usa _member_spec al empezar (duelo, cooperativo, relevos, todos
-- contra todos y torneos, incluidas las partidas hijas del torneo). Las normas del anfitrión mandan: con «Mazo: Aleatorio»
-- o una baraja de póker fijada no se puede elegir (deck_locked / poker_locked) y lo elegido antes se ignora.
--
--   room_members.loadout  jsonb  null = lo guardado (mazos online). {mazo?: [card_id...], temp?: true, poker?: id}
--
-- RPC nueva:     room_set_loadout(room_id, loadout)  -> estado de la sala. loadout null o {} = volver a lo guardado.
-- Cambiadas:     _member_spec(user, rules) busca el loadout del jugador en su sala (o en la sala del torneo) y llama a la
--                nueva _member_spec(user, rules, loadout); _room_state_json añade members[].loadout (público: tipo, cartas,
--                baraja de póker y si cumple las normas; nunca las cartas de los demás) y my_loadout (el tuyo, entero).
-- Errores nuevos: deck_locked, poker_locked. Reutiliza: not_member, room_not_lobby, invalid_data, data_too_large,
--                 deck_invalid (tamaño 10-17, carta inexistente o más copias de las que tienes, máx. 3), deck_rarity, not_owned.

alter table public.room_members add column if not exists loadout jsonb;
alter table public.room_members drop constraint if exists room_members_loadout_object;
alter table public.room_members add constraint room_members_loadout_object
  check (loadout is null or jsonb_typeof(loadout) = 'object');

-- Comprueba un mazo para una partida online: 10 a 17 cartas, todas del catálogo, nunca más copias de las que tienes en tu
-- colección (máx. 3) y ninguna por encima de la rareza máxima de la sala. Lanza deck_invalid / deck_rarity.
create or replace function public._check_room_mazo(p_user uuid, p_cards jsonb, p_maxr integer) returns void
language plpgsql stable security definer set search_path = public, extensions as $$
declare v_bad integer;
begin
  if p_cards is null or jsonb_typeof(p_cards) <> 'array' or jsonb_array_length(p_cards) not between 10 and 17 then
    raise exception 'deck_invalid';
  end if;
  if exists (select 1 from jsonb_array_elements(p_cards) e where jsonb_typeof(e) <> 'string') then raise exception 'deck_invalid'; end if;
  select count(*) into v_bad from (
    select x.id, count(*) as n from jsonb_array_elements_text(p_cards) as x(id) group by x.id) t
    left join public.card_catalog c on c.id = t.id and c.collectible
    left join public.collections k on k.user_id = p_user and k.card_id = t.id
   where c.id is null or t.n > least(3, coalesce(k.count, 0));
  if v_bad > 0 then raise exception 'deck_invalid'; end if;
  select count(*) into v_bad
    from jsonb_array_elements_text(p_cards) as x(id)
    join public.card_catalog c on c.id = x.id
   where c.rarity > coalesce(p_maxr, 4);
  if v_bad > 0 then raise exception 'deck_rarity'; end if;
end $$;

-- ¿Es tuya esta baraja de póker? (la clásica la tiene todo el mundo; las demás, compradas: de la cuenta)
create or replace function public._owns_poker(p_user uuid, p_id text) returns boolean
language sql stable security definer set search_path = public, extensions as $$
  select p_id = 'clasica' or coalesce((select (i.decks->'pokerDecks'->>p_id)::boolean from public.inventory i where i.user_id = p_user), false)
$$;

-- _member_spec(user, rules, loadout): como en 0025, pero el mazo y la baraja de póker pueden venir de lo elegido en la sala.
-- loadout.mazo solo cuenta con la norma «own» (con «random» se reparte uno al azar); loadout.poker solo con «poker_deck: own».
create or replace function public._member_spec(p_user uuid, p_rules jsonb, p_loadout jsonb) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_row     public.inventory%rowtype;
  v_inv     jsonb;
  v_on      jsonb;
  v_lo      jsonb := case when jsonb_typeof(p_loadout) = 'object' then p_loadout else '{}'::jsonb end;
  v_rule    text := coalesce(p_rules->>'deck_rule', 'own');
  v_maxr    integer := coalesce((p_rules->>'max_rarity')::int, 4);
  v_mazo    jsonb;
  v_deck    text;
  v_poker   text;
  v_pk_rule text := coalesce(p_rules->>'poker_deck', 'own');
  v_spec    jsonb;
begin
  select * into v_row from public.inventory i where i.user_id = p_user;
  if not found then raise exception 'deck_invalid'; end if;
  v_inv := v_row.decks;                       -- barajas compradas (de la cuenta)
  v_on  := public._online_decks(v_row);       -- mazo y barajas guardados para Vesperal Online
  if v_rule = 'draft' then raise exception 'deck_rule_not_supported'; end if;
  if v_rule = 'random' then
    v_mazo := public._random_mazo(v_maxr);
  else
    -- el elegido en la sala (temporal) o, si no hay, el mazo online guardado; los dos con las mismas comprobaciones
    if jsonb_typeof(v_lo->'mazo') = 'array' then v_mazo := v_lo->'mazo';
    else v_mazo := coalesce(v_on->'mazo', '[]'::jsonb); end if;
    perform public._check_room_mazo(p_user, v_mazo, v_maxr);
  end if;
  -- baraja de la mesa (vida y ventaja): la elegida para online si la posee; si no, la inicial
  v_deck := coalesce(v_on->>'deck', 'starter');
  if v_deck <> 'starter' and not coalesce((v_inv->'decks'->>v_deck)::boolean, false) then v_deck := 'starter'; end if;
  -- baraja de póker: la elegida en la sala, la guardada para online o la fijada por la norma
  if v_pk_rule = 'own' then
    v_poker := coalesce(case when jsonb_typeof(v_lo->'poker') = 'string' then v_lo->>'poker' end, v_on->>'poker', 'clasica');
    if not public._owns_poker(p_user, v_poker) then v_poker := 'clasica'; end if;
  else
    v_poker := v_pk_rule;
  end if;
  v_spec := jsonb_build_object('user_id', p_user, 'deck', v_deck, 'poker', v_poker, 'mazo', v_mazo);
  if p_rules ? 'hp' then v_spec := v_spec || jsonb_build_object('hp', (p_rules->>'hp')::int); end if;
  return v_spec;
end $$;

-- Lo elegido por un jugador para la partida que se está preparando: en una partida hija de torneo, lo de la sala del torneo;
-- si no, lo de la sala en la que está (la previa antes que una en juego; nunca una partida hija de torneo). null = lo guardado.
-- (Un jugador solo puede estar en una sala previa o en una partida a la vez: _prepare_enter.)
create or replace function public._member_loadout(p_user uuid, p_rules jsonb) returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare v jsonb;
begin
  if jsonb_typeof(p_rules->'tournament_room') = 'string' then
    select m.loadout into v from public.room_members m
     where m.room_id = (p_rules->>'tournament_room')::uuid and m.user_id = p_user;
    return v;
  end if;
  select m.loadout into v
    from public.room_members m join public.rooms r on r.id = m.room_id
   where m.user_id = p_user and r.status in ('lobby', 'playing') and not (r.rules ? 'tournament_room')
   order by (r.status = 'lobby') desc, m.joined_at desc
   limit 1;
  return v;
end $$;

-- _member_spec(user, rules): la de siempre (room_set_ready, room_start, cola, bots, torneos...), ahora con lo elegido en la sala.
create or replace function public._member_spec(p_user uuid, p_rules jsonb) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
begin
  return public._member_spec(p_user, p_rules, public._member_loadout(p_user, p_rules));
end $$;

-- Lo que ven todos de lo elegido por un miembro: tipo (saved = su mazo online, temp = temporal, random = lo fija la norma),
-- número de cartas, baraja de póker, si mazo y póker los fija el anfitrión y si su mazo cumple las normas (ok).
create or replace function public._loadout_public(p_user uuid, p_rules jsonb, p_loadout jsonb) returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare
  v_lo    jsonb := case when jsonb_typeof(p_loadout) = 'object' then p_loadout else '{}'::jsonb end;
  v_rule  text := coalesce(p_rules->>'deck_rule', 'own');
  v_pk    text := coalesce(p_rules->>'poker_deck', 'own');
  v_on    jsonb;
  v_cards jsonb;
  v_kind  text;
  v_poker text;
  v_ok    boolean := true;
begin
  select public._online_decks(i) into v_on from public.inventory i where i.user_id = p_user;
  v_on := coalesce(v_on, '{}'::jsonb);
  if v_rule = 'random' then v_kind := 'random';
  elsif jsonb_typeof(v_lo->'mazo') = 'array' then v_kind := 'temp'; v_cards := v_lo->'mazo';
  else v_kind := 'saved'; v_cards := coalesce(v_on->'mazo', '[]'::jsonb); end if;
  if v_pk = 'own' then
    v_poker := coalesce(case when jsonb_typeof(v_lo->'poker') = 'string' then v_lo->>'poker' end, v_on->>'poker', 'clasica');
    if not public._owns_poker(p_user, v_poker) then v_poker := 'clasica'; end if;
  else
    v_poker := v_pk;
  end if;
  if v_kind <> 'random' then
    begin
      perform public._check_room_mazo(p_user, v_cards, coalesce((p_rules->>'max_rarity')::int, 4));
    exception when others then v_ok := false;
    end;
  end if;
  return jsonb_build_object('kind', v_kind,
                            'size', case when v_kind = 'random' then 17 else jsonb_array_length(v_cards) end,
                            'poker', v_poker, 'ok', v_ok,
                            'deck_locked', v_rule <> 'own', 'poker_locked', v_pk <> 'own');
end $$;

-- room_set_loadout(room_id, loadout): eliges tu mazo y tu baraja de póker para esta sala.
--   null / {}                     vuelves a lo guardado (tu mazo online y tu baraja de póker online)
--   {mazo: [card_id...]}          mazo temporal solo para esta partida (no se guarda): mismas reglas que la sala
--   {poker: id}                   una de tus barajas de póker (o la clásica)
-- Se pueden mandar las dos claves a la vez; la que no viene, vuelve a lo guardado. Solo en la sala previa.
create or replace function public.room_set_loadout(room_id uuid, loadout jsonb default null) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_me    uuid := public._uid();
  v_room  public.rooms%rowtype;
  v_in    jsonb := room_set_loadout.loadout;
  v_clean jsonb := '{}'::jsonb;
  v_sel   text;
begin
  select * into v_room from public.rooms r where r.id = room_set_loadout.room_id for update;
  if not found or not public._is_room_member(v_room.id, v_me) then raise exception 'not_member'; end if;
  if v_room.status <> 'lobby' then raise exception 'room_not_lobby'; end if;
  if v_in is not null and jsonb_typeof(v_in) <> 'null' then
    if jsonb_typeof(v_in) <> 'object' then raise exception 'invalid_data'; end if;
    if octet_length(v_in::text) > 4096 then raise exception 'data_too_large'; end if;
    if v_in ? 'mazo' and jsonb_typeof(v_in->'mazo') <> 'null' then
      if coalesce(v_room.rules->>'deck_rule', 'own') <> 'own' then raise exception 'deck_locked'; end if;
      -- un mazo temporal no puede usar cartas que no tienes ni saltarse las normas de la sala
      perform public._check_room_mazo(v_me, v_in->'mazo', coalesce((v_room.rules->>'max_rarity')::int, 4));
      v_clean := v_clean || jsonb_build_object('mazo', v_in->'mazo', 'temp', true);
    end if;
    if v_in ? 'poker' and jsonb_typeof(v_in->'poker') <> 'null' then
      if coalesce(v_room.rules->>'poker_deck', 'own') <> 'own' then raise exception 'poker_locked'; end if;
      if jsonb_typeof(v_in->'poker') <> 'string' then raise exception 'invalid_data'; end if;
      v_sel := v_in->>'poker';
      if not public._owns_poker(v_me, v_sel) then raise exception 'not_owned'; end if;
      v_clean := v_clean || jsonb_build_object('poker', v_sel);
    end if;
  end if;
  update public.room_members m set loadout = case when v_clean = '{}'::jsonb then null else v_clean end
   where m.room_id = v_room.id and m.user_id = v_me;
  return public._room_state_json(v_room.id, v_me);
end $$;

-- _room_state_json: como en 0024, con members[].loadout (público) y my_loadout (lo tuyo, entero, para volver a la sala).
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
                  'loadout', public._loadout_public(m.user_id, r.rules, m.loadout),
                  'presence', public._presence_json(m.user_id)) order by m.seat), '[]'::jsonb)
                  from public.room_members m join public.profiles p on p.id = m.user_id
                 where m.room_id = r.id),
    'my_loadout', (select m.loadout from public.room_members m where m.room_id = r.id and m.user_id = p_user),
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

revoke all on function public._check_room_mazo(uuid, jsonb, integer), public._owns_poker(uuid, text),
  public._member_spec(uuid, jsonb, jsonb), public._member_spec(uuid, jsonb), public._member_loadout(uuid, jsonb),
  public._loadout_public(uuid, jsonb, jsonb), public._room_state_json(uuid, uuid)
  from public, anon, authenticated;
revoke all on function public.room_set_loadout(uuid, jsonb) from public, anon, authenticated;
grant execute on function public.room_set_loadout(uuid, jsonb) to authenticated;
