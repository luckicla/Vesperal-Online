-- Vesperal Online · 0005 · Tienda: catálogo de cartas, buy_pack, buy_item, get_shop y rotación diaria
-- RPC del cliente: buy_pack(pack_id), buy_item(item_id), get_shop()
-- Solo servicio: shop_rotate(day)
-- Errores: not_authenticated, item_not_found, not_available, wrong_kind, already_owned, insufficient_gold
--
-- Ids de la tienda (shop_items.id): `pack:<id del juego>`, `deck:<id>`, `poker_deck:<id>`, y los cosméticos
-- `card_back:*`, `frame:*`, `title:*`, `emblem:*`. buy_pack acepta también el id corto del juego («vela»).

insert into public.server_config (key, value) values
  -- oro que devuelve una carta repetida según su rareza (K.dupGold del juego)
  ('dup_gold', '[8, 18, 35, 50]')
on conflict (key) do nothing;

-- ---------------------------------------------------------------------------------------------
-- Catálogo de cartas (GENERADO: lua scripts/gen-catalog.lua <game/> catalog). Cambios futuros: migración nueva con
-- `gen-catalog.lua <game/> migration`.
-- ---------------------------------------------------------------------------------------------
insert into public.card_catalog (id, name, type, suit, rarity, set_id, cost, is_foil, is_full, collectible) values
  ('s1_1', 'Fósforo', 'unit', 1, 1, null, 1, false, false, true),
  ('s1_2', 'Carbón vivo', 'unit', 1, 1, null, 2, false, false, true),
  ('s1_3', 'Pájaro de ceniza', 'unit', 1, 1, null, 3, false, false, true),
  ('s1_4', 'Horno errante', 'unit', 1, 2, null, 5, false, false, true),
  ('s1_5', 'Pira de cristal', 'spell', 1, 2, null, 2, false, false, true),
  ('s1_6', 'Corona de lava', 'spell', 1, 3, null, 5, false, true, true),
  ('s1_7', 'El Mago', 'unit', 1, 4, null, 3, true, false, true),
  ('s1_8', 'La Fuerza', 'unit', 1, 4, null, 4, false, false, true),
  ('s1_9', 'La Torre', 'spell', 1, 4, null, 10, false, false, true),
  ('s1_10', 'El Sol', 'unit', 1, 4, null, 7, false, true, true),
  ('s2_1', 'Gota de azogue', 'unit', 2, 1, null, 1, false, false, true),
  ('s2_2', 'Concha errante', 'unit', 2, 1, null, 2, false, false, true),
  ('s2_3', 'Mar de vidrio', 'spell', 2, 1, null, 2, false, false, true),
  ('s2_4', 'Guardia de sal', 'unit', 2, 2, null, 3, false, false, true),
  ('s2_5', 'Templo sumergido', 'spell', 2, 2, null, 3, false, false, true),
  ('s2_6', 'Leviatán lunar', 'unit', 2, 3, null, 7, false, false, true),
  ('s2_7', 'La Sacerdotisa', 'unit', 2, 4, null, 2, true, false, true),
  ('s2_8', 'El Carro', 'unit', 2, 4, null, 5, false, false, true),
  ('s2_9', 'La Templanza', 'spell', 2, 4, null, 4, false, false, true),
  ('s2_10', 'La Luna', 'spell', 2, 4, null, 6, false, true, true),
  ('s3_1', 'Brote de plata', 'unit', 3, 1, null, 1, false, false, true),
  ('s3_2', 'Seta de rocío', 'unit', 3, 1, null, 2, false, false, true),
  ('s3_3', 'Hada de la hojarasca', 'unit', 3, 1, null, 2, false, false, true),
  ('s3_4', 'Ciervo de espinas', 'unit', 3, 2, null, 4, false, false, true),
  ('s3_5', 'Rosal de obsidiana', 'spell', 3, 2, null, 3, false, false, true),
  ('s3_6', 'Corazón del bosque', 'unit', 3, 3, null, 6, false, true, true),
  ('s3_7', 'La Emperatriz', 'unit', 3, 4, null, 4, true, false, true),
  ('s3_8', 'El Ermitaño', 'unit', 3, 4, null, 3, false, false, true),
  ('s3_9', 'La Estrella', 'spell', 3, 4, null, 3, false, false, true),
  ('s3_10', 'El Mundo', 'unit', 3, 4, null, 8, false, true, true),
  ('s4_1', 'Sombra breve', 'unit', 4, 1, null, 1, false, false, true),
  ('s4_2', 'Llave de niebla', 'spell', 4, 1, null, 0, false, false, true),
  ('s4_3', 'Espejo ciego', 'spell', 4, 1, null, 3, false, false, true),
  ('s4_4', 'Umbral vacío', 'unit', 4, 2, null, 3, false, false, true),
  ('s4_5', 'Ojo de la noche', 'spell', 4, 2, null, 3, false, false, true),
  ('s4_6', 'Devorasol', 'unit', 4, 3, null, 7, false, false, true),
  ('s4_7', 'El Loco', 'unit', 4, 4, null, 1, true, false, true),
  ('s4_8', 'La Rueda', 'spell', 4, 4, null, 1, false, false, true),
  ('s4_9', 'La Muerte', 'spell', 4, 4, null, 5, false, false, true),
  ('s4_10', 'El Juicio', 'unit', 4, 4, null, 6, false, true, true),
  ('s1_11', 'Salamandra forjadora', 'unit', 1, 1, null, 2, false, false, true),
  ('s1_12', 'Gnomo pirómano', 'unit', 1, 2, null, 3, false, false, true),
  ('s1_13', 'Coloso de magma', 'unit', 1, 3, null, 6, true, false, true),
  ('s1_14', 'Lluvia de brasas', 'spell', 1, 1, null, 3, false, false, true),
  ('s1_15', 'Furia del volcán', 'spell', 1, 2, null, 2, false, false, true),
  ('s1_16', 'Brasero eterno', 'artifact', 1, 1, null, 2, false, false, true),
  ('s1_17', 'Corona de llamas', 'artifact', 1, 3, null, 4, false, true, true),
  ('s1_18', 'Espada flamígera', 'equip', 1, 1, null, 2, false, false, true),
  ('s1_19', 'Guantelete de ceniza', 'equip', 1, 2, null, 3, false, false, true),
  ('s1_20', 'Fénix del alba', 'unit', 1, 4, null, 5, true, false, true),
  ('s2_11', 'Tortuga de coral', 'unit', 2, 1, null, 2, false, false, true),
  ('s2_12', 'Sirena de bruma', 'unit', 2, 2, null, 3, false, false, true),
  ('s2_13', 'Leviatán dormido', 'unit', 2, 3, null, 7, false, true, true),
  ('s2_14', 'Marea creciente', 'spell', 2, 2, null, 2, false, false, true),
  ('s2_15', 'Torbellino', 'spell', 2, 1, null, 1, false, false, true),
  ('s2_16', 'Faro de sal', 'artifact', 2, 1, null, 3, false, false, true),
  ('s2_17', 'Concha del oráculo', 'artifact', 2, 2, null, 2, false, false, true),
  ('s2_18', 'Escudo de nácar', 'equip', 2, 1, null, 1, false, false, true),
  ('s2_19', 'Tridente abisal', 'equip', 2, 2, null, 3, false, false, true),
  ('s2_20', 'Kraken de las profundidades', 'unit', 2, 4, null, 6, true, false, true),
  ('s3_11', 'Erizo espinado', 'unit', 3, 1, null, 1, false, false, true),
  ('s3_12', 'Druida de musgo', 'unit', 3, 2, null, 3, false, false, true),
  ('s3_13', 'Treant milenario', 'unit', 3, 3, null, 6, false, true, true),
  ('s3_14', 'Floración', 'spell', 3, 1, null, 3, false, false, true),
  ('s3_15', 'Semillero', 'spell', 3, 1, null, 2, false, false, true),
  ('s3_16', 'Árbol de la vida', 'artifact', 3, 1, null, 3, false, false, true),
  ('s3_17', 'Raíz madre', 'artifact', 3, 3, null, 4, false, false, true),
  ('s3_18', 'Capa de hiedra', 'equip', 3, 1, null, 2, false, false, true),
  ('s3_19', 'Colmillo de jabalí', 'equip', 3, 2, null, 2, false, false, true),
  ('s3_20', 'Gran Ent guardián', 'unit', 3, 4, null, 5, true, false, true),
  ('s4_11', 'Búho de medianoche', 'unit', 4, 1, null, 2, false, false, true),
  ('s4_12', 'Bruja del velo', 'unit', 4, 2, null, 3, false, false, true),
  ('s4_13', 'Devorador de estrellas', 'unit', 4, 3, null, 6, true, false, true),
  ('s4_14', 'Pacto sombrío', 'spell', 4, 1, null, 1, false, false, true),
  ('s4_15', 'Ejecución', 'spell', 4, 2, null, 2, false, false, true),
  ('s4_16', 'Reloj de luna', 'artifact', 4, 3, null, 3, false, true, true),
  ('s4_17', 'Cáliz de sombras', 'artifact', 4, 2, null, 2, false, false, true),
  ('s4_18', 'Velo de humo', 'equip', 4, 1, null, 1, false, false, true),
  ('s4_19', 'Daga del eclipse', 'equip', 4, 2, null, 3, false, false, true),
  ('s4_20', 'Señor de la noche', 'unit', 4, 4, null, 7, true, false, true),
  ('s1_21', 'Pira final', 'spell', 1, 2, null, 1, false, false, true),
  ('s2_21', 'Oráculo de espuma', 'spell', 2, 2, null, 0, false, false, true),
  ('s3_21', 'Semilla del mundo', 'spell', 3, 3, null, 2, false, false, true),
  ('s4_21', 'Trueque del destino', 'spell', 4, 1, null, 0, false, false, true),
  ('s1_22', 'Rayo súbito', 'spell', 1, 1, null, 2, false, false, true),
  ('s2_22', 'Contracorriente', 'spell', 2, 1, null, 1, false, false, true),
  ('s3_22', 'Raíz trampa', 'spell', 3, 1, null, 2, false, false, true),
  ('s4_22', 'Golpe de sombra', 'spell', 4, 2, null, 3, false, false, true),
  ('s1_23', 'Jinete de magma', 'unit', 1, 2, null, 4, false, false, true),
  ('s1_24', 'Dragón de la aurora', 'unit', 1, 3, null, 6, false, false, true),
  ('s2_24', 'Tiburón de vidrio', 'unit', 2, 1, null, 3, false, false, true),
  ('s3_24', 'Lobo de zarzas', 'unit', 3, 2, null, 3, false, false, true),
  ('s4_24', 'Asesina del velo', 'unit', 4, 2, null, 4, false, false, true),
  ('s4_25', 'Caballero sin sombra', 'unit', 4, 3, null, 5, false, false, true),
  ('s1_25', 'Escudero de ceniza', 'reinforce', 1, 1, null, 1, false, false, true),
  ('s2_25', 'Gota de reserva', 'reinforce', 2, 1, null, 1, false, false, true),
  ('s3_25', 'Retoño guardián', 'reinforce', 3, 1, null, 1, false, false, true),
  ('s4_27', 'Eco de la sombra', 'reinforce', 4, 2, null, 2, false, false, true),
  ('s1_26', 'Guardia del Sol', 'reinforce', 1, 3, null, 3, false, false, true),
  ('s1_27', 'Ariete de magma', 'unit', 1, 2, null, 4, false, false, true),
  ('s3_26', 'Jabalí de zarzas', 'unit', 3, 1, null, 3, false, false, true),
  ('s2_26', 'Martillo de marea', 'equip', 2, 2, null, 2, false, false, true),
  ('s1_31', 'Brasa del abismo', 'unit', 1, 1, 'abismo', 2, false, false, true),
  ('s1_32', 'Furia volcánica', 'unit', 1, 1, 'abismo', 3, false, false, true),
  ('s1_33', 'Señor de las brasas hundidas', 'unit', 1, 3, 'abismo', 6, false, false, true),
  ('s2_31', 'Medusa abisal', 'unit', 2, 1, 'abismo', 2, false, false, true),
  ('s2_32', 'Kraken dormido', 'unit', 2, 2, 'abismo', 5, false, false, true),
  ('s2_33', 'Profeta de las fosas', 'spell', 2, 2, 'abismo', 2, false, false, true),
  ('s3_31', 'Raíz ahogada', 'unit', 3, 1, 'abismo', 1, false, false, true),
  ('s3_32', 'Bestia de coral', 'unit', 3, 2, 'abismo', 4, false, false, true),
  ('s4_31', 'Acechador sin rostro', 'unit', 4, 2, 'abismo', 3, false, false, true),
  ('s4_32', 'Sombra del pozo', 'unit', 4, 1, 'abismo', 2, false, false, true),
  ('s4_33', 'La Fosa', 'unit', 4, 4, 'abismo', 7, false, false, true),
  ('s4_34', 'Llamada del abismo', 'spell', 4, 1, 'abismo', 2, false, false, true),
  ('s4_26', 'Sombra rencorosa', 'unit', 4, 2, null, 2, false, false, true),
  ('s4_23', 'Hurto del alma', 'spell', 4, 3, null, 7, false, true, true)
on conflict (id) do update set name = excluded.name, type = excluded.type, suit = excluded.suit,
  rarity = excluded.rarity, set_id = excluded.set_id, cost = excluded.cost, is_foil = excluded.is_foil,
  is_full = excluded.is_full, collectible = excluded.collectible;

-- ---------------------------------------------------------------------------------------------
-- Precios y ofertas
-- ---------------------------------------------------------------------------------------------
-- Descuento (%) de hoy para un objeto, según shop_rotation.items->'offers' = [{"id": "...", "percent": 20}]
create or replace function public._shop_percent(p_item text) returns integer
language sql stable security definer set search_path = public, extensions as $$
  select coalesce((
    select least(90, greatest(0, (o->>'percent')::int))
      from public.shop_rotation r
      cross join lateral jsonb_array_elements(case when jsonb_typeof(r.items->'offers') = 'array' then r.items->'offers' else '[]'::jsonb end) o
     where r.day = (now() at time zone 'utc')::date and o->>'id' = p_item
     limit 1), 0)
$$;

-- ¿Sale hoy en el escaparate o en las ofertas? (para objetos con data.limited = true)
create or replace function public._shop_listed(p_item text) returns boolean
language sql stable security definer set search_path = public, extensions as $$
  select exists (
    select 1 from public.shop_rotation r
     where r.day = (now() at time zone 'utc')::date
       and (r.items->'showcase' ? p_item
            or exists (select 1 from jsonb_array_elements(case when jsonb_typeof(r.items->'offers') = 'array' then r.items->'offers' else '[]'::jsonb end) o
                        where o->>'id' = p_item)))
$$;

create or replace function public._shop_price(p_item public.shop_items) returns integer
language sql stable security definer set search_path = public, extensions as $$
  select (p_item.price * (100 - public._shop_percent(p_item.id)) / 100)::integer
$$;

-- ---------------------------------------------------------------------------------------------
-- buy_pack(pack_id): el servidor tira el sobre. Replica rollPack de game/scenes/bazaar.lua:
--   * rareza por `odds`; la última carta sube +1 de rareza con un 20 %; `guarantee` asegura al menos esa rareza
--   * sin repetir cartas dentro del sobre; con cartas que no tienes, el 70 % de las veces sale una nueva
--   * `special` (prisma): busca a propósito cartas con versión foil / full art
--   * foil y full art con las probabilidades `foil` y `full` del sobre
--   * una carta repetida devuelve oro (dup_gold por rareza); las cartas se ordenan de menos a más especial
-- Devuelve {pack, price, cards:[{id,new,gold,foil,full,rarity}], gold_back, gold}.
-- ---------------------------------------------------------------------------------------------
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
    v_foil := coalesce((select c.is_foil from public.card_catalog c where c.id = v_pick), false) and public._rand() < v_pfoil;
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

-- ---------------------------------------------------------------------------------------------
-- buy_item(item_id): baraja, baraja de póker o cosmético (los sobres van por buy_pack).
-- Devuelve {item, price, gold}.
-- ---------------------------------------------------------------------------------------------
create or replace function public.buy_item(item_id text) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_me    uuid := public._uid();
  v_item  public.shop_items%rowtype;
  v_key   text;
  v_inv   public.inventory%rowtype;
  v_price integer;
  v_bal   bigint;
begin
  select * into v_item from public.shop_items s where s.id = btrim(coalesce(buy_item.item_id, ''));
  if not found then raise exception 'item_not_found'; end if;
  if v_item.kind = 'pack' then raise exception 'wrong_kind'; end if;
  if v_item.data->>'active' = 'false' then raise exception 'not_available'; end if;
  if v_item.data->>'limited' = 'true' and not public._shop_listed(v_item.id) then raise exception 'not_available'; end if;
  v_key := split_part(v_item.id, ':', 2);
  select * into v_inv from public.inventory i where i.user_id = v_me for update;
  if not found then raise exception 'not_available'; end if;
  -- ¿ya lo tienes?
  if v_item.kind = 'deck' and coalesce((v_inv.decks->'decks'->>v_key)::boolean, false) then raise exception 'already_owned'; end if;
  if v_item.kind = 'poker_deck' and coalesce((v_inv.decks->'pokerDecks'->>v_key)::boolean, false) then raise exception 'already_owned'; end if;
  if v_item.kind in ('card_back', 'frame', 'title', 'emblem')
     and coalesce((v_inv.cosmetics->'owned'->v_item.kind->>v_item.id)::boolean, false) then raise exception 'already_owned'; end if;

  v_price := public._shop_price(v_item);
  v_bal := public._gold_add(v_me, -v_price, 'buy_item', v_item.id);

  if v_item.kind = 'deck' then
    update public.inventory i
       set decks = jsonb_set(i.decks, '{decks}', coalesce(i.decks->'decks', '{}'::jsonb) || jsonb_build_object(v_key, true), true)
     where i.user_id = v_me;
  elsif v_item.kind = 'poker_deck' then
    update public.inventory i
       set decks = jsonb_set(i.decks, '{pokerDecks}', coalesce(i.decks->'pokerDecks', '{}'::jsonb) || jsonb_build_object(v_key, true), true)
     where i.user_id = v_me;
  else
    update public.inventory i
       set cosmetics = jsonb_set(
             jsonb_set(i.cosmetics, '{owned}', coalesce(i.cosmetics->'owned', '{}'::jsonb), true),
             array['owned', v_item.kind],
             coalesce(i.cosmetics->'owned'->v_item.kind, '{}'::jsonb) || jsonb_build_object(v_item.id, true), true)
     where i.user_id = v_me;
  end if;
  return jsonb_build_object('item', v_item.id, 'price', v_price, 'gold', v_bal);
end $$;

-- ---------------------------------------------------------------------------------------------
-- Rotación diaria (escaparate, ofertas y carteles). Formato de shop_rotation.items:
--   {"showcase": ["pack:vela", ...], "offers": [{"id": "deck:ember", "percent": 20}], "banners": []}
-- ---------------------------------------------------------------------------------------------
create or replace function public.shop_rotate(p_day date default null) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_day  date := coalesce(p_day, (now() at time zone 'utc')::date);
  v_show jsonb;
  v_off  jsonb;
  v_items jsonb;
begin
  select coalesce(jsonb_agg(t.id), '[]'::jsonb) into v_show from (
    select s.id from public.shop_items s where coalesce(s.data->>'active', 'true') <> 'false'
     order by public._rand() limit 6) t;
  select coalesce(jsonb_agg(jsonb_build_object('id', t.id, 'percent', 10 + 5 * (public._rand_int(5) - 1))), '[]'::jsonb) into v_off from (
    select s.id from public.shop_items s where coalesce(s.data->>'active', 'true') <> 'false' and s.price > 0
     order by public._rand() limit 2) t;
  v_items := jsonb_build_object('showcase', v_show, 'offers', v_off, 'banners', '[]'::jsonb);
  insert into public.shop_rotation (day, items) values (v_day, v_items) on conflict (day) do nothing;
  return (select r.items from public.shop_rotation r where r.day = v_day);
end $$;

-- get_shop(): objetos activos con precio de hoy, si ya los tienes, y la rotación del día (se crea si falta).
create or replace function public.get_shop() returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_me  uuid := public._uid();
  v_rot jsonb;
  v_inv public.inventory%rowtype;
  v_out jsonb;
begin
  v_rot := public.shop_rotate(null);
  select * into v_inv from public.inventory i where i.user_id = v_me;
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', s.id, 'kind', s.kind, 'price', s.price, 'price_today', public._shop_price(s),
           'percent', public._shop_percent(s.id), 'data', s.data, 'art', s.art,
           'owned', case s.kind
                      when 'deck' then coalesce((v_inv.decks->'decks'->>split_part(s.id, ':', 2))::boolean, false)
                      when 'poker_deck' then coalesce((v_inv.decks->'pokerDecks'->>split_part(s.id, ':', 2))::boolean, false)
                      when 'pack' then false
                      else coalesce((v_inv.cosmetics->'owned'->s.kind->>s.id)::boolean, false) end,
           'available', coalesce(s.data->>'limited', 'false') <> 'true' or public._shop_listed(s.id))
         order by s.kind, s.price, s.id), '[]'::jsonb) into v_out
    from public.shop_items s
   where coalesce(s.data->>'active', 'true') <> 'false';
  return jsonb_build_object('day', (now() at time zone 'utc')::date, 'items', v_out, 'rotation', v_rot, 'server_time', now());
end $$;

revoke all on function public._shop_percent(text), public._shop_listed(text), public._shop_price(public.shop_items)
  from public, anon, authenticated;
revoke all on function public.buy_pack(text), public.buy_item(text), public.get_shop(), public.shop_rotate(date)
  from public, anon, authenticated;
grant execute on function public.buy_pack(text), public.buy_item(text), public.get_shop() to authenticated;
grant execute on function public.shop_rotate(date) to service_role;

-- Rotación a las 00:05 UTC, si pg_cron está disponible.
do $$
begin
  if exists (select 1 from pg_available_extensions where name = 'pg_cron') then
    create extension if not exists pg_cron;
    perform cron.schedule('vesperal-shop-rotate', '5 0 * * *', 'select public.shop_rotate(null)');
  end if;
exception when others then
  raise notice 'pg_cron no disponible: get_shop() crea la rotación del día al vuelo (%).', sqlerrm;
end $$;
