-- Vesperal Online · 0025 · Mazos propios de Vesperal Online
-- Decisión del usuario: el mazo de 17 cartas y la baraja elegida (héroe y póker) de Vesperal Online son PROPIOS y NO se
-- comparten con el juego normal. Colección, oro, ajustes, foto y las barajas COMPRADAS siguen siendo de la cuenta.
--
--   inventory.online_decks  jsonb  {mazo: [card_id...], deck: id, poker: id}   (null = aún no hay: se usa una copia del normal)
--   inventory.decks         el juego normal, como hasta ahora (mazo, barajas compradas, deck/poker). Sigue siendo su copia en la nube:
--                           save_inventory ya NO toca los mazos online, y los mazos online ya no se leen de aquí.
--
-- RPC: save_online_decks(decks) [nueva]; get_my_state() [añade inventory.online]; _member_spec(user, rules) [lee los
--      mazos online: es el único punto por el que pasan duelo, clasificatoria, cooperativo, relevos, todos contra todos
--      y torneos (room_join, room_start, queue_join, queue_poll, tournament_match_create)].
-- Errores nuevos: ninguno (invalid_data, data_too_large, invalid_deck, not_owned, not_found, como save_inventory).

alter table public.inventory add column if not exists online_decks jsonb;
alter table public.inventory drop constraint if exists inventory_online_decks_object;
alter table public.inventory add constraint inventory_online_decks_object
  check (online_decks is null or jsonb_typeof(online_decks) = 'object');

-- Las cuentas que ya existen empiezan con una COPIA del mazo y la baraja del juego normal; a partir de ahí son independientes.
update public.inventory i
   set online_decks = jsonb_strip_nulls(jsonb_build_object('mazo', i.decks->'mazo', 'deck', i.decks->'deck', 'poker', i.decks->'poker'))
 where i.online_decks is null;

-- Los mazos online de una cuenta: el guardado o, si aún no hay, una copia de los del juego normal.
create or replace function public._online_decks(p_inv public.inventory) returns jsonb
language sql immutable set search_path = public, extensions as $$
  select coalesce(p_inv.online_decks,
                  jsonb_strip_nulls(jsonb_build_object('mazo', p_inv.decks->'mazo', 'deck', p_inv.decks->'deck', 'poker', p_inv.decks->'poker')))
$$;
revoke all on function public._online_decks(public.inventory) from public, anon, authenticated;

-- get_my_state(): como en 0006, con los mazos online dentro de inventory (inventory.online; ausente si aún no hay).
create or replace function public.get_my_state() returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare
  v_me  uuid := public._uid();
  v_out jsonb;
begin
  select jsonb_build_object(
    'profile', jsonb_build_object('id', p.id, 'username', p.username::text, 'display_name', p.display_name,
                                  'avatar_path', p.avatar_path, 'frame_item', p.frame_item, 'title_item', p.title_item),
    'gold', coalesce((select w.gold from public.wallets w where w.user_id = v_me), 0),
    'collection', coalesce((select jsonb_agg(jsonb_build_object('card_id', k.card_id, 'count', k.count, 'foils', k.foils, 'fullarts', k.fullarts)
                                              order by k.card_id)
                              from public.collections k where k.user_id = v_me and (k.count > 0 or k.foils > 0 or k.fullarts > 0)), '[]'::jsonb),
    'inventory', (select jsonb_build_object('decks', i.decks, 'cosmetics', i.cosmetics, 'online', i.online_decks)
                    from public.inventory i where i.user_id = v_me),
    'settings', jsonb_build_object('data', coalesce((select s.data from public.settings s where s.user_id = v_me), '{}'::jsonb)),
    'stats', (select jsonb_build_object('rating', s.rating, 'wins', s.wins, 'losses', s.losses, 'league', public._league_of(s.rating))
                from public.stats_online s where s.user_id = v_me),
    'imported', p.imported_at is not null,
    'daily', public._offline_today(v_me),
    'server_time', now())
    into v_out
    from public.profiles p where p.id = v_me;
  if v_out is null then raise exception 'not_found'; end if;
  return v_out;
end $$;

-- save_online_decks(decks): guarda el mazo y la baraja elegidos para Vesperal Online. `decks` = {mazo: [card_id...], deck: id, poker: id}
-- (cada clave es opcional y solo se cambia lo que viene). Mismas reglas que save_inventory: máx. 17 cartas, máx. 3 copias y nunca más
-- que tu colección (compartida); la baraja y la baraja de póker deben ser tuyas (compradas, compartidas). Si aún no había mazos online,
-- se parte de una copia de los del juego normal. No toca los mazos del juego normal.
create or replace function public.save_online_decks(decks jsonb) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_me  uuid := public._uid();
  v_in  jsonb := save_online_decks.decks;
  v_inv public.inventory%rowtype;
  v_new jsonb;
  v_sel text;
begin
  if v_in is null or jsonb_typeof(v_in) <> 'object' then raise exception 'invalid_data'; end if;
  if octet_length(v_in::text) > 32768 then raise exception 'data_too_large'; end if;
  select * into v_inv from public.inventory i where i.user_id = v_me for update;
  if not found then raise exception 'not_found'; end if;
  v_new := public._online_decks(v_inv);
  if v_in ? 'mazo' then
    v_new := jsonb_set(v_new, '{mazo}', public._validate_mazo(v_me, v_in->'mazo'), true);
  end if;
  if v_in ? 'deck' then
    v_sel := v_in->>'deck';
    if jsonb_typeof(v_in->'deck') <> 'string' or (v_sel <> 'starter' and not coalesce((v_inv.decks->'decks'->>v_sel)::boolean, false)) then
      raise exception 'not_owned';
    end if;
    v_new := jsonb_set(v_new, '{deck}', to_jsonb(v_sel), true);
  end if;
  if v_in ? 'poker' then
    v_sel := v_in->>'poker';
    if jsonb_typeof(v_in->'poker') <> 'string' or (v_sel <> 'clasica' and not coalesce((v_inv.decks->'pokerDecks'->>v_sel)::boolean, false)) then
      raise exception 'not_owned';
    end if;
    v_new := jsonb_set(v_new, '{poker}', to_jsonb(v_sel), true);
  end if;
  update public.inventory i set online_decks = v_new where i.user_id = v_me;
  return v_new;
end $$;

revoke all on function public.save_online_decks(jsonb) from public, anon, authenticated;
grant execute on function public.save_online_decks(jsonb) to authenticated;

-- _member_spec(user, rules): como en 0004, pero el mazo (norma «own»), la baraja de la mesa y la baraja de póker salen de los mazos
-- ONLINE del jugador. La propiedad de las barajas (decks / pokerDecks) sigue siendo de la cuenta. Es el único punto por el que
-- pasan todas las partidas online, así que duelo, clasificatoria, cooperativo, relevos, todos contra todos y torneos usan el mazo online.
create or replace function public._member_spec(p_user uuid, p_rules jsonb) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_row     public.inventory%rowtype;
  v_inv     jsonb;
  v_on      jsonb;
  v_rule    text := coalesce(p_rules->>'deck_rule', 'own');
  v_maxr    integer := coalesce((p_rules->>'max_rarity')::int, 4);
  v_mazo    jsonb;
  v_deck    text;
  v_poker   text;
  v_pk_rule text := coalesce(p_rules->>'poker_deck', 'own');
  v_bad     integer;
  v_spec    jsonb;
begin
  select * into v_row from public.inventory i where i.user_id = p_user;
  if not found then raise exception 'deck_invalid'; end if;
  v_inv := v_row.decks;                       -- barajas compradas (de la cuenta)
  v_on  := public._online_decks(v_row);       -- mazo y barajas elegidos para Vesperal Online
  if v_rule = 'draft' then raise exception 'deck_rule_not_supported'; end if;
  if v_rule = 'random' then
    v_mazo := public._random_mazo(v_maxr);
  else
    v_mazo := coalesce(v_on->'mazo', '[]'::jsonb);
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
  -- baraja de la mesa (vida y ventaja): la elegida para online si la posee; si no, la inicial
  v_deck := coalesce(v_on->>'deck', 'starter');
  if v_deck <> 'starter' and not coalesce((v_inv->'decks'->>v_deck)::boolean, false) then v_deck := 'starter'; end if;
  -- baraja de póker: la propia (la elegida para online) o la fijada por la norma
  if v_pk_rule = 'own' then
    v_poker := coalesce(v_on->>'poker', 'clasica');
    if v_poker <> 'clasica' and not coalesce((v_inv->'pokerDecks'->>v_poker)::boolean, false) then v_poker := 'clasica'; end if;
  else
    v_poker := v_pk_rule;
  end if;
  v_spec := jsonb_build_object('user_id', p_user, 'deck', v_deck, 'poker', v_poker, 'mazo', v_mazo);
  if p_rules ? 'hp' then v_spec := v_spec || jsonb_build_object('hp', (p_rules->>'hp')::int); end if;
  return v_spec;
end $$;
