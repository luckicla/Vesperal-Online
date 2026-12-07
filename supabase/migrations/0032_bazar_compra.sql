-- Vesperal Online · 0032 · El Bazar: todos los sobres se pueden comprar
--
-- Causa (reproducida en Postgres local con los mismos ids que envía el cliente):
--   * El cliente vende 7 sobres (game/data/content.lua: vela, forja, eclipse, abismo, prisma, arcano y foil), pero el servidor solo
--     tenía 6 (seed.sql): `pack:foil` no existía, así que buy_pack('foil') / open_pack_online('pack:foil') lanzaban item_not_found.
--     Y el cliente (buyError) escondía cualquier código tras «No se pudo comprar ahora. Inténtalo de nuevo.».
--   * Si el seed no se aplicó (el CLI lo marca «Seed files are up to date» y no lo repite), el catálogo de sobres quedaría vacío:
--     por eso los sobres se dan de alta aquí, en una migración (no pisa precios editados por un administrador).
--   * El cliente deja que salga foil en CUALQUIER carta (3 %, C.isFoil); el servidor solo en las 10 «destacadas» (card_catalog.is_foil)
--     y con 5 %: ahora buy_pack saca foil en cualquier carta con la probabilidad `foil` del sobre y `data.all_foil` (sobre de foils)
--     hace foil todas las cartas. `special` (prismático) sigue buscando las destacadas (is_foil) o con full art.

insert into public.shop_items (id, kind, price, data, art) values
  ('pack:vela', 'pack', 60, '{"count": 4, "foil": 0.03, "full": 0.04, "guarantee": 2, "name": "Sobre de vela", "odds": [0, 0.9, 0.08, 0.02], "suit": 1, "text": "4 cartas Raras o mejores"}'::jsonb, 's1_7'),
  ('pack:forja', 'pack', 100, '{"count": 4, "foil": 0.03, "full": 0.04, "name": "Sobre de la forja", "odds": [0.5, 0.39, 0.09, 0.02], "suit": 3, "text": "4 artefactos y equipos", "types": ["artifact", "equip"]}'::jsonb, 's1_4'),
  ('pack:eclipse', 'pack', 120, '{"count": 5, "foil": 0.03, "full": 0.04, "guarantee": 3, "name": "Sobre de eclipse", "odds": [0, 0.72, 0.2, 0.08], "suit": 4, "text": "5 cartas · al menos 1 Mítica o Arcano"}'::jsonb, 's4_6'),
  ('pack:abismo', 'pack', 150, '{"count": 4, "foil": 0.03, "full": 0.04, "guarantee": 2, "name": "Sobre del Abismo", "odds": [0.5, 0.37, 0.1, 0.03], "set": "abismo", "suit": 2, "text": "4 cartas de la colección Ecos del Abismo (solo aquí)"}'::jsonb, 's4_10'),
  ('pack:prisma', 'pack', 160, '{"count": 4, "foil": 0.5, "full": 0.45, "guarantee": 3, "name": "Sobre prismático", "odds": [0, 0.7, 0.22, 0.08], "special": 0.6, "suit": 4, "text": "4 cartas · foils y full art mucho más fáciles"}'::jsonb, 's4_10'),
  ('pack:foil', 'pack', 180, '{"all_foil": true, "count": 3, "foil": 1, "full": 0.04, "name": "Sobre de foils", "odds": [0, 0.7, 0.22, 0.08], "suit": 4, "text": "3 cartas · todas foil"}'::jsonb, 's4_7'),
  ('pack:arcano', 'pack', 200, '{"count": 3, "foil": 0.03, "full": 0.04, "guarantee": 4, "name": "Sobre de arcanos", "odds": [0, 0, 0, 1], "suit": 2, "text": "3 cartas · todas Arcano"}'::jsonb, 's4_8')
on conflict (id) do nothing;

-- Servidores que ya tenían los sobres con el 5 % de foil del seed antiguo: ahora el 3 % del cliente (solo si no los tocó nadie)
update public.shop_items set data = data || '{"foil": 0.03}'::jsonb
 where kind = 'pack' and id in ('pack:vela', 'pack:forja', 'pack:eclipse', 'pack:abismo', 'pack:arcano') and (data->>'foil')::numeric = 0.05;
-- El sobre de foils, si ya existía sin sus probabilidades
update public.shop_items set data = data || '{"all_foil": true, "foil": 1}'::jsonb
 where id = 'pack:foil' and coalesce((data->>'all_foil')::boolean, false) = false;

-- buy_pack(pack_id): igual que en 0005 (acepta «foil» o «pack:foil»), con `all_foil` y foil en cualquier carta.
create or replace function public.buy_pack(pack_id text) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_me      uuid := public._uid();
  v_id      text := btrim(coalesce(buy_pack.pack_id, ''));
  v_item    public.shop_items%rowtype;
  v_d       jsonb;
  v_count   integer;
  v_odds    jsonb;
  v_n_odds  integer;
  v_guar    integer;
  v_types   text[];
  v_set     text;
  v_special double precision;
  v_pfoil   double precision;
  v_pfull   double precision;
  v_allfoil boolean;
  v_price   integer;
  v_bal     bigint;
  v_cards   jsonb := '[]'::jsonb;
  v_seen    text[] := '{}';
  v_dup     jsonb := public._cfg('dup_gold');
  v_back    bigint := 0;
  i integer; j integer;
  x double precision; acc double precision;
  rar integer; best integer;
  v_pool text[]; v_unowned text[]; v_all text[]; v_sp text[];
  v_pick text; v_foil boolean; v_full boolean;
  v_c integer; v_f integer; v_fa integer; v_new boolean; v_nv boolean; v_gold integer; v_rar integer;
begin
  if v_id !~ '^pack:' then v_id := 'pack:' || v_id; end if;
  select * into v_item from public.shop_items s where s.id = v_id;
  if not found then raise exception 'item_not_found'; end if;
  if v_item.kind <> 'pack' then raise exception 'wrong_kind'; end if;
  v_d := v_item.data;
  if v_d->>'active' = 'false' then raise exception 'not_available'; end if;
  if v_d->>'limited' = 'true' and not public._shop_listed(v_item.id) then raise exception 'not_available'; end if;

  v_count   := coalesce((v_d->>'count')::int, 0);
  v_odds    := v_d->'odds';
  if v_count < 1 or v_count > 12 or jsonb_typeof(v_odds) <> 'array' then raise exception 'not_available'; end if;
  v_n_odds  := jsonb_array_length(v_odds);
  v_guar    := (v_d->>'guarantee')::int;
  v_set     := coalesce(v_d->>'set', '');
  v_special := (v_d->>'special')::double precision;
  v_pfoil   := coalesce((v_d->>'foil')::double precision, 0.05);
  v_pfull   := coalesce((v_d->>'full')::double precision, 0.04);
  v_allfoil := coalesce((v_d->>'all_foil')::boolean, false);
  if v_allfoil then v_pfoil := 1; end if;
  if jsonb_typeof(v_d->'types') = 'array' then
    select array_agg(t) into v_types from jsonb_array_elements_text(v_d->'types') t;
  end if;

  -- se cobra primero (esto bloquea el monedero y serializa compras simultáneas)
  v_price := public._shop_price(v_item);
  v_bal := public._gold_add(v_me, -v_price, 'buy_pack', v_item.id);

  for i in 1..v_count loop
    -- rareza
    x := public._rand(); acc := 0; rar := 4;
    for j in 0..v_n_odds - 1 loop
      acc := acc + (v_odds->>j)::double precision;
      if x <= acc then rar := j + 1; exit; end if;
    end loop;
    if i = v_count and public._rand() < 0.2 then rar := least(4, rar + 1); end if;
    if i = v_count and v_guar is not null then
      select coalesce(max((e->>'rarity')::int), 0) into best from jsonb_array_elements(v_cards) e;
      if best < v_guar then rar := greatest(rar, v_guar); end if;
    end if;

    -- candidatas de esa rareza (sin repetir en el sobre) y cuáles aún no tienes
    select coalesce(array_agg(c.id order by c.id), '{}'),
           coalesce(array_agg(c.id order by c.id) filter (where coalesce(k.count, 0) = 0), '{}')
      into v_all, v_unowned
      from public.card_catalog c
      left join public.collections k on k.user_id = v_me and k.card_id = c.id
     where c.collectible and c.rarity = rar and not (c.id = any (v_seen))
       and (v_types is null or c.type = any (v_types)) and coalesce(c.set_id, '') = v_set;
    if coalesce(array_length(v_unowned, 1), 0) > 0 and public._rand() < 0.7 then v_pool := v_unowned; else v_pool := v_all; end if;
    if coalesce(array_length(v_pool, 1), 0) = 0 then
      -- cualquier rareza
      select coalesce(array_agg(c.id order by c.id), '{}') into v_pool
        from public.card_catalog c
       where c.collectible and not (c.id = any (v_seen)) and (v_types is null or c.type = any (v_types)) and coalesce(c.set_id, '') = v_set;
    end if;
    if coalesce(array_length(v_pool, 1), 0) = 0 then
      -- sobre con menos cartas distintas que `count`: se permiten repetidas
      select coalesce(array_agg(c.id order by c.id), '{}') into v_pool
        from public.card_catalog c
       where c.collectible and (v_types is null or c.type = any (v_types)) and coalesce(c.set_id, '') = v_set;
    end if;
    exit when coalesce(array_length(v_pool, 1), 0) = 0;
    -- el sobre prismático busca a propósito cartas con versión especial
    if v_special is not null and public._rand() < v_special then
      select coalesce(array_agg(c.id order by c.id), '{}') into v_sp
        from public.card_catalog c
       where c.collectible and (c.is_foil or c.is_full) and not (c.id = any (v_seen)) and coalesce(c.set_id, '') = v_set;
      if coalesce(array_length(v_sp, 1), 0) > 0 then v_pool := v_sp; end if;
    end if;

    v_pick := v_pool[public._rand_int(array_length(v_pool, 1))];
    v_seen := v_seen || v_pick;
    -- foil puede salir en cualquier carta coleccionable (como en el cliente, C.isFoil); is_foil solo marca las «destacadas» del prismático
    v_foil := v_allfoil or public._rand() < v_pfoil;
    v_full := coalesce((select c.is_full from public.card_catalog c where c.id = v_pick), false) and public._rand() < v_pfull;
    select c.rarity into v_rar from public.card_catalog c where c.id = v_pick;
    select coalesce(k.count, 0), coalesce(k.foils, 0), coalesce(k.fullarts, 0) into v_c, v_f, v_fa
      from (select 1) z left join public.collections k on k.user_id = v_me and k.card_id = v_pick;
    v_new := v_c = 0;
    v_nv  := (v_foil and v_f = 0) or (v_full and v_fa = 0);
    v_gold := case when v_new or v_nv then 0 else coalesce((v_dup->>(v_rar - 1))::int, 0) end;
    v_back := v_back + v_gold;
    insert into public.collections as k (user_id, card_id, count, foils, fullarts)
      values (v_me, v_pick, 1, case when v_foil then 1 else 0 end, case when v_full then 1 else 0 end)
      on conflict (user_id, card_id) do update
        set count = k.count + 1, foils = k.foils + excluded.foils, fullarts = k.fullarts + excluded.fullarts;
    v_cards := v_cards || jsonb_build_array(jsonb_build_object(
      'id', v_pick, 'new', v_new or v_nv, 'gold', v_gold, 'foil', v_foil, 'full', v_full, 'rarity', v_rar,
      'w', v_rar * 10 + (case when v_full then 2 else 0 end) + (case when v_foil then 1 else 0 end)));
  end loop;

  if v_back > 0 then v_bal := public._gold_add(v_me, v_back, 'pack_dupes', v_item.id); end if;
  -- de menos a más especial: la última carta es siempre la mejor
  select coalesce(jsonb_agg(e.e - 'w' order by (e.e->>'w')::int, e.n), '[]'::jsonb) into v_cards
    from jsonb_array_elements(v_cards) with ordinality as e(e, n);
  return jsonb_build_object('pack', v_item.id, 'price', v_price, 'cards', v_cards, 'gold_back', v_back, 'gold', v_bal);
end $$;

revoke all on function public.buy_pack(text) from public, anon, authenticated;
grant execute on function public.buy_pack(text) to authenticated;
