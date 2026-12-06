-- Vesperal Online · 0015 · Tienda 2: cosméticos de perfil, ofertas rotativas deterministas, lotes y compra autoritativa
--
-- RPC del cliente (todas security definer, solo `authenticated`):
--   get_shop()                           (rehecha) escaparate de hoy: objetos con precio de hoy y si ya los tienes, ofertas del día y
--                                         de la semana con su fin (cuenta atrás), lotes y carteles
--   buy_offer(offer_id, expected_price)  compra una oferta activa o un lote con oro (autoritativa). `expected_price` (opcional) es el
--                                         precio que el cliente enseña: si cambió (p. ej. cambió el día) devuelve price_changed
--   open_pack_online(pack_id, expected_price)  abre un sobre en el servidor (envoltorio de buy_pack con la misma guarda de precio;
--                                         el reparto usa las probabilidades de game/data/content.lua guardadas en shop_items.data)
--   buy_item(item_id)                    (rehecha) igual que antes; rechaza lotes y cuenta ofertas del día
--   equip_cosmetic(kind, item_id)        (rehecha) frame | title | card_back | emblem | background; item_id null = quitar
--   get_cosmetics(user_ids)              cosméticos EQUIPADOS de hasta 50 jugadores (perfil público); no incluye a quien te bloqueó
-- Solo servicio: shop_rotate(day)
-- Errores nuevos: not_in_offer, price_changed, invalid_data
--
-- Ofertas: DETERMINISTAS por fecha UTC (md5 de la fecha + id), sin tareas programadas:
--   del día: 3 (un sobre, un cosmético y uno cualquiera) con 15-35 % · de la semana (lunes UTC): 3 (baraja o baraja de póker y dos
--   cosméticos) con 30-50 %. La rotación del día se guarda en shop_rotation la primera vez que se pide (si cambia el catálogo
--   durante el día, lo ya publicado no cambia). Los lotes (kind 'bundle') llevan precio propio y descuentan lo que ya tienes.
-- Ids de cosméticos: frame:*, title:*, card_back:*, emblem:*, background:*. Arte del cliente: game/art/cosmeticos/<tipo>/<id>.png.

-- ---------------------------------------------------------------------------------------------
-- Esquema
-- ---------------------------------------------------------------------------------------------
do $$
declare v_con text;
begin
  for v_con in select c.conname from pg_constraint c
                where c.conrelid = 'public.shop_items'::regclass and c.contype = 'c' and pg_get_constraintdef(c.oid) like '%kind%' loop
    execute format('alter table public.shop_items drop constraint %I', v_con);
  end loop;
end $$;
alter table public.shop_items add constraint shop_items_kind_check
  check (kind in ('pack', 'deck', 'poker_deck', 'card_back', 'frame', 'title', 'emblem', 'background', 'bundle'));

-- Cosméticos equipados visibles para todos (profiles ya es legible por cualquier usuario con sesión; solo se escriben por RPC:
-- el permiso de UPDATE del cliente sigue limitado a display_name y avatar_path).
alter table public.profiles
  add column if not exists emblem_item     text,
  add column if not exists card_back_item  text,
  add column if not exists background_item text;
update public.profiles p
   set emblem_item     = nullif(i.cosmetics->'equipped'->>'emblem', ''),
       card_back_item  = nullif(i.cosmetics->'equipped'->>'card_back', '')
  from public.inventory i
 where i.user_id = p.id and (i.cosmetics->'equipped' ? 'emblem' or i.cosmetics->'equipped' ? 'card_back');

-- ---------------------------------------------------------------------------------------------
-- Catálogo de cosméticos y lotes (los precios y `active` los puede cambiar un administrador: `do nothing` no los pisa).
-- data: {name, text, rarity 1-4, suit 1-4 (opcional), color (títulos), items (lotes)}
-- ---------------------------------------------------------------------------------------------
insert into public.shop_items (id, kind, price, data, art) values
  -- Marcos de avatar
  ('frame:brasas',     'frame', 250, '{"name": "Marco de brasas", "text": "Un borde de ascuas que no se apaga.", "rarity": 2, "suit": 1}', null),
  ('frame:espuma',     'frame', 250, '{"name": "Marco de espuma", "text": "Olas de sal alrededor de tu retrato.", "rarity": 2, "suit": 2}', null),
  ('frame:espinas',    'frame', 250, '{"name": "Marco de espinas", "text": "Zarzas con flores de plata.", "rarity": 2, "suit": 3}', null),
  ('frame:umbral',     'frame', 250, '{"name": "Marco del umbral", "text": "Un marco de sombra y luna.", "rarity": 2, "suit": 4}', null),
  ('frame:oro_viejo',  'frame', 400, '{"name": "Marco de oro viejo", "text": "Filigrana dorada de una baraja antigua.", "rarity": 3}', null),
  ('frame:vidriera',   'frame', 400, '{"name": "Marco de vidriera", "text": "Cristales de colores que atrapan la luz.", "rarity": 3}', null),
  ('frame:cartomante', 'frame', 600, '{"name": "Marco de la cartomante", "text": "Cartas, velas y un ojo que lo ve todo.", "rarity": 3}', null),
  ('frame:arcano',     'frame', 900, '{"name": "Marco arcano", "text": "Los veintidós arcanos giran a tu alrededor.", "rarity": 4}', null),
  -- Títulos (solo texto, bajo el nombre)
  ('title:aprendiz_velas',  'title',  80, '{"name": "Aprendiz de velas", "text": "Todos empezamos encendiendo una vela.", "rarity": 1}', null),
  ('title:cartomante',      'title', 150, '{"name": "Cartomante", "text": "Lees el futuro en cada baza.", "rarity": 2}', null),
  ('title:tahur',           'title', 200, '{"name": "Tahúr de medianoche", "text": "La suerte juega mejor de noche.", "rarity": 2}', null),
  ('title:guardian_umbral', 'title', 250, '{"name": "Guardián del umbral", "text": "Nadie pasa sin que lo notes.", "rarity": 2, "suit": 4}', null),
  ('title:senor_brasas',    'title', 300, '{"name": "Señor de las brasas", "text": "El fuego te obedece.", "rarity": 3, "suit": 1}', null),
  ('title:voz_marea',       'title', 300, '{"name": "Voz de la marea", "text": "El mar habla por ti.", "rarity": 3, "suit": 2}', null),
  ('title:hijo_zarza',      'title', 300, '{"name": "Hijo de la zarza", "text": "Creces donde nadie lo espera.", "rarity": 3, "suit": 3}', null),
  ('title:sombra_eclipse',  'title', 300, '{"name": "Sombra del eclipse", "text": "Apareces cuando se apaga la luz.", "rarity": 3, "suit": 4}', null),
  ('title:loco_fortuna',    'title', 400, '{"name": "El Loco afortunado", "text": "Caes de pie, siempre.", "rarity": 3}', null),
  ('title:arcano_mayor',    'title', 600, '{"name": "Arcano mayor", "text": "Una carta que cambia la partida.", "rarity": 4}', null),
  -- Dorsos de carta
  ('card_back:brasas',        'card_back', 300, '{"name": "Dorso de brasas", "text": "Ascuas sobre ceniza oscura.", "rarity": 2, "suit": 1}', null),
  ('card_back:marea',         'card_back', 300, '{"name": "Dorso de marea", "text": "Nácar y espuma.", "rarity": 2, "suit": 2}', null),
  ('card_back:zarza',         'card_back', 300, '{"name": "Dorso de zarza", "text": "Hojas y espinas entrelazadas.", "rarity": 2, "suit": 3}', null),
  ('card_back:eclipse',       'card_back', 300, '{"name": "Dorso de eclipse", "text": "Una luna negra con corona de luz.", "rarity": 2, "suit": 4}', null),
  ('card_back:tarot_dorado',  'card_back', 500, '{"name": "Dorso de tarot dorado", "text": "El reverso de una baraja de oro.", "rarity": 3}', null),
  ('card_back:constelaciones','card_back', 700, '{"name": "Dorso de constelaciones", "text": "Un cielo entero en una carta.", "rarity": 4}', null),
  -- Emblemas (junto al nombre)
  ('emblem:llama',      'emblem', 120, '{"name": "Emblema de llama", "text": "El palo de Ascuas.", "rarity": 1, "suit": 1}', null),
  ('emblem:gota',       'emblem', 120, '{"name": "Emblema de gota", "text": "El palo de Marea.", "rarity": 1, "suit": 2}', null),
  ('emblem:hoja',       'emblem', 120, '{"name": "Emblema de hoja", "text": "El palo de Zarza.", "rarity": 1, "suit": 3}', null),
  ('emblem:luna_negra', 'emblem', 120, '{"name": "Emblema de luna negra", "text": "El palo de Eclipse.", "rarity": 1, "suit": 4}', null),
  ('emblem:yunque',     'emblem', 160, '{"name": "Emblema de yunque", "text": "Para quien lo forja todo.", "rarity": 2}', null),
  ('emblem:calavera',   'emblem', 200, '{"name": "Emblema de calavera", "text": "Un aviso para tus rivales.", "rarity": 2}', null),
  ('emblem:estrella',   'emblem', 200, '{"name": "Emblema de estrella", "text": "Una estrella de cuatro puntas.", "rarity": 2}', null),
  ('emblem:corona',     'emblem', 300, '{"name": "Emblema de corona", "text": "Para quien manda en la mesa.", "rarity": 3}', null),
  -- Fondos de perfil
  ('background:tienda_velas',   'background', 300, '{"name": "Tienda de velas", "text": "El puesto del mercader a la luz de las lámparas.", "rarity": 2}', null),
  ('background:carro_gitano',   'background', 300, '{"name": "Carro del bosque", "text": "Un carromato bajo la luna.", "rarity": 2}', null),
  ('background:torre_luna',     'background', 350, '{"name": "Torre de la luna", "text": "Escaleras de caracol y estandartes.", "rarity": 3}', null),
  ('background:biblioteca',     'background', 350, '{"name": "Biblioteca de los sillones", "text": "Libros, velas y un globo antiguo.", "rarity": 3}', null),
  ('background:archivo_marino', 'background', 400, '{"name": "Archivo sumergido", "text": "Una biblioteca bajo el agua.", "rarity": 3}', null),
  ('background:tesoro',         'background', 450, '{"name": "Cofre del tesoro", "text": "Oro, cartas y un cofre abierto.", "rarity": 3}', null),
  -- Lotes: precio propio (se descuenta lo que ya tengas)
  ('bundle:brasas',  'bundle',  700, '{"name": "Lote de las brasas",  "text": "Marco, dorso, emblema y título de Ascuas.", "rarity": 3, "suit": 1,
                                       "items": ["frame:brasas", "card_back:brasas", "emblem:llama", "title:senor_brasas"]}', null),
  ('bundle:marea',   'bundle',  700, '{"name": "Lote de la marea",   "text": "Marco, dorso, emblema y título de Marea.", "rarity": 3, "suit": 2,
                                       "items": ["frame:espuma", "card_back:marea", "emblem:gota", "title:voz_marea"]}', null),
  ('bundle:zarza',   'bundle',  700, '{"name": "Lote de la zarza",   "text": "Marco, dorso, emblema y título de Zarza.", "rarity": 3, "suit": 3,
                                       "items": ["frame:espinas", "card_back:zarza", "emblem:hoja", "title:hijo_zarza"]}', null),
  ('bundle:eclipse', 'bundle',  700, '{"name": "Lote del eclipse",   "text": "Marco, dorso, emblema y título de Eclipse.", "rarity": 3, "suit": 4,
                                       "items": ["frame:umbral", "card_back:eclipse", "emblem:luna_negra", "title:sombra_eclipse"]}', null),
  ('bundle:arcano',  'bundle', 1900, '{"name": "Lote del arcano mayor", "text": "Marco, dorso, título, emblema y fondo de leyenda.", "rarity": 4,
                                       "items": ["frame:arcano", "card_back:constelaciones", "title:arcano_mayor", "emblem:corona", "background:torre_luna"]}', null)
on conflict (id) do nothing;

-- ---------------------------------------------------------------------------------------------
-- Rotación determinista
-- ---------------------------------------------------------------------------------------------
-- Siguiente candidato (orden por md5 de semilla + id) entre los objetos en oferta posible de esos tipos.
create or replace function public._shop_pick(p_seed text, p_kinds text[], p_exclude text[]) returns text
language sql stable security definer set search_path = public, extensions as $$
  select s.id from public.shop_items s
   where s.kind = any (p_kinds) and s.price > 0
     and coalesce(s.data->>'active', 'true') <> 'false' and coalesce(s.data->>'offer', 'true') <> 'false'
     and not (s.id = any (p_exclude))
   order by md5(p_seed || s.id), s.id
   limit 1
$$;

-- Descuento: base + 0, 5, 10, 15 o 20 puntos según md5(semilla + id).
create or replace function public._shop_pct(p_seed text, p_id text, p_base integer) returns integer
language sql immutable as $$
  select p_base + 5 * (get_byte(decode(substr(md5(p_seed || p_id), 1, 2), 'hex'), 0) % 5)
$$;

-- Calcula la rotación de un día (sin guardarla). Es función pura del catálogo y de la fecha.
create or replace function public._shop_compute(p_day date) returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare
  v_week   date := date_trunc('week', p_day::timestamp)::date;
  v_wk     jsonb;
  v_daily  jsonb := '[]'::jsonb;
  v_ids    text[] := '{}';
  v_id     text;
  v_cos    text[] := array['frame', 'title', 'card_back', 'emblem', 'background'];
  v_kinds  text[];
  v_bundle text;
  v_seed   text;
  i integer;
begin
  -- semana: se reutiliza la ya publicada (aunque el catálogo haya cambiado entre días)
  select r.items->'weekly' into v_wk from public.shop_rotation r where r.day = v_week and r.items ? 'weekly';
  if v_wk is null then
    v_wk := '[]'::jsonb;
    v_seed := 'w:' || v_week::text || ':';
    for i in 1..3 loop
      v_kinds := case when i = 1 then array['deck', 'poker_deck'] else v_cos end;
      v_id := public._shop_pick(v_seed, v_kinds, v_ids);
      if v_id is not null then
        v_ids := v_ids || v_id;
        v_wk := v_wk || jsonb_build_array(jsonb_build_object('id', v_id, 'percent', public._shop_pct(v_seed, v_id, 30)));
      end if;
    end loop;
  else
    select coalesce(array_agg(e->>'id'), '{}') into v_ids from jsonb_array_elements(v_wk) e;
  end if;
  -- día
  v_seed := 'd:' || p_day::text || ':';
  for i in 1..3 loop
    v_kinds := case when i = 1 then array['pack'] when i = 2 then v_cos
                    else array['pack', 'deck', 'poker_deck', 'frame', 'title', 'card_back', 'emblem', 'background'] end;
    v_id := public._shop_pick(v_seed, v_kinds, v_ids);
    if v_id is not null then
      v_ids := v_ids || v_id;
      v_daily := v_daily || jsonb_build_array(jsonb_build_object('id', v_id, 'percent', public._shop_pct(v_seed, v_id, 15)));
    end if;
  end loop;
  -- lote destacado de la semana
  select s.id into v_bundle from public.shop_items s
   where s.kind = 'bundle' and coalesce(s.data->>'active', 'true') <> 'false'
   order by md5('b:' || v_week::text || s.id), s.id limit 1;
  return jsonb_build_object(
    'day', p_day, 'week', v_week,
    'daily', v_daily, 'weekly', v_wk,
    'offers', (select coalesce(jsonb_agg(e || jsonb_build_object('scope', 'daily')), '[]'::jsonb) from jsonb_array_elements(v_daily) e)
           || (select coalesce(jsonb_agg(e || jsonb_build_object('scope', 'weekly')), '[]'::jsonb) from jsonb_array_elements(v_wk) e),
    'showcase', (select coalesce(jsonb_agg(e->>'id'), '[]'::jsonb) from jsonb_array_elements(v_daily || v_wk) e),
    'bundle', v_bundle,
    'banners', jsonb_build_array(
      jsonb_build_object('id', 'daily', 'kind', 'daily', 'ends_at', ((p_day + 1)::timestamp at time zone 'utc')),
      jsonb_build_object('id', 'bundle', 'kind', 'bundle', 'target', v_bundle, 'ends_at', ((v_week + 7)::timestamp at time zone 'utc')),
      jsonb_build_object('id', 'weekly', 'kind', 'weekly', 'ends_at', ((v_week + 7)::timestamp at time zone 'utc')),
      jsonb_build_object('id', 'pack', 'kind', 'pack', 'target', v_daily->0->>'id', 'ends_at', ((p_day + 1)::timestamp at time zone 'utc')),
      jsonb_build_object('id', 'cosmetics', 'kind', 'cosmetics')),
    'daily_ends', ((p_day + 1)::timestamp at time zone 'utc'),
    'weekly_ends', ((v_week + 7)::timestamp at time zone 'utc'));
end $$;

-- Rotación de un día: la guardada (formato nuevo) o, si aún no se guardó, la calculada.
create or replace function public._shop_rot(p_day date default null) returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare
  v_day date := coalesce(p_day, (now() at time zone 'utc')::date);
  v_row jsonb;
begin
  select r.items into v_row from public.shop_rotation r where r.day = v_day and r.items ? 'daily';
  return coalesce(v_row, public._shop_compute(v_day));
end $$;

-- Guarda la rotación del día (idempotente; solo servicio). Sustituye a una rotación del formato antiguo (0005, aleatoria).
create or replace function public.shop_rotate(p_day date default null) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_day date := coalesce(p_day, (now() at time zone 'utc')::date);
begin
  insert into public.shop_rotation as r (day, items) values (v_day, public._shop_compute(v_day))
    on conflict (day) do update set items = excluded.items where not (r.items ? 'daily');
  return (select r.items from public.shop_rotation r where r.day = v_day);
end $$;

create or replace function public._shop_percent(p_item text) returns integer
language sql stable security definer set search_path = public, extensions as $$
  select coalesce((select least(90, greatest(0, (o->>'percent')::int))
                     from jsonb_array_elements(public._shop_rot(null)->'offers') o
                    where o->>'id' = p_item limit 1), 0)
$$;

create or replace function public._shop_listed(p_item text) returns boolean
language sql stable security definer set search_path = public, extensions as $$
  select (public._shop_rot(null)->'showcase') ? p_item
$$;

-- ---------------------------------------------------------------------------------------------
-- Propiedad y concesión de objetos
-- ---------------------------------------------------------------------------------------------
create or replace function public._owns_item(p_inv public.inventory, p_item public.shop_items) returns boolean
language sql stable security definer set search_path = public, extensions as $$
  select case p_item.kind
           when 'deck' then coalesce((p_inv.decks->'decks'->>split_part(p_item.id, ':', 2))::boolean, false)
           when 'poker_deck' then coalesce((p_inv.decks->'pokerDecks'->>split_part(p_item.id, ':', 2))::boolean, false)
           when 'pack' then false
           when 'bundle' then false
           else coalesce((p_inv.cosmetics->'owned'->p_item.kind->>p_item.id)::boolean, false) end
$$;

create or replace function public._grant_item(p_user uuid, p_item public.shop_items) returns void
language plpgsql volatile security definer set search_path = public, extensions as $$
declare v_key text := split_part(p_item.id, ':', 2);
begin
  if p_item.kind = 'deck' then
    update public.inventory i
       set decks = jsonb_set(i.decks, '{decks}', coalesce(i.decks->'decks', '{}'::jsonb) || jsonb_build_object(v_key, true), true)
     where i.user_id = p_user;
  elsif p_item.kind = 'poker_deck' then
    update public.inventory i
       set decks = jsonb_set(i.decks, '{pokerDecks}', coalesce(i.decks->'pokerDecks', '{}'::jsonb) || jsonb_build_object(v_key, true), true)
     where i.user_id = p_user;
  elsif p_item.kind in ('card_back', 'frame', 'title', 'emblem', 'background') then
    update public.inventory i
       set cosmetics = jsonb_set(
             jsonb_set(i.cosmetics, '{owned}', coalesce(i.cosmetics->'owned', '{}'::jsonb), true),
             array['owned', p_item.kind],
             coalesce(i.cosmetics->'owned'->p_item.kind, '{}'::jsonb) || jsonb_build_object(p_item.id, true), true)
     where i.user_id = p_user;
  else
    raise exception 'wrong_kind';
  end if;
end $$;

-- Precio de un lote para este jugador: precio del lote por la parte (en oro de catálogo) de lo que aún no tiene.
-- Devuelve {price, missing: [ids], contents: [{id, owned}]}; lanza not_available si falta algún objeto del lote.
create or replace function public._bundle_quote(p_inv public.inventory, p_item public.shop_items) returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare
  v_total   bigint := 0;
  v_missing bigint := 0;
  v_miss    jsonb := '[]'::jsonb;
  v_cont    jsonb := '[]'::jsonb;
  v_it      public.shop_items%rowtype;
  v_id      text;
  v_own     boolean;
begin
  if jsonb_typeof(p_item.data->'items') <> 'array' or jsonb_array_length(p_item.data->'items') = 0 then raise exception 'not_available'; end if;
  for v_id in select jsonb_array_elements_text(p_item.data->'items') loop
    select * into v_it from public.shop_items s where s.id = v_id and s.kind not in ('pack', 'bundle');
    if not found then raise exception 'not_available'; end if;
    v_own := public._owns_item(p_inv, v_it);
    v_total := v_total + v_it.price;
    if not v_own then v_missing := v_missing + v_it.price; v_miss := v_miss || to_jsonb(v_id); end if;
    v_cont := v_cont || jsonb_build_array(jsonb_build_object('id', v_id, 'owned', v_own));
  end loop;
  return jsonb_build_object(
    'price', case when v_total = 0 then p_item.price else round(p_item.price::numeric * v_missing / v_total)::integer end,
    'missing', v_miss, 'contents', v_cont);
end $$;

-- Núcleo de compra de un objeto de la tienda que no es un sobre (baraja, baraja de póker, cosmético o lote).
-- Bloquea monedero e inventario (en ese orden) y cobra el precio de hoy. expected: precio que enseñó el cliente (o null).
create or replace function public._buy_core(p_user uuid, p_item public.shop_items, p_expected integer) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_inv   public.inventory%rowtype;
  v_price integer;
  v_bal   bigint;
  v_quote jsonb;
  v_it    public.shop_items%rowtype;
  v_id    text;
  v_got   jsonb := '[]'::jsonb;
begin
  if p_item.kind = 'pack' then raise exception 'wrong_kind'; end if;
  if p_item.data->>'active' = 'false' then raise exception 'not_available'; end if;
  if p_item.data->>'limited' = 'true' and not public._shop_listed(p_item.id) then raise exception 'not_available'; end if;
  perform 1 from public.wallets w where w.user_id = p_user for update;
  select * into v_inv from public.inventory i where i.user_id = p_user for update;
  if not found then raise exception 'not_available'; end if;
  if p_item.kind = 'bundle' then
    v_quote := public._bundle_quote(v_inv, p_item);
    if jsonb_array_length(v_quote->'missing') = 0 then raise exception 'already_owned'; end if;
    v_price := (v_quote->>'price')::integer;
  else
    if public._owns_item(v_inv, p_item) then raise exception 'already_owned'; end if;
    v_price := public._shop_price(p_item);
  end if;
  if p_expected is not null and p_expected <> v_price then raise exception 'price_changed'; end if;
  v_bal := public._gold_add(p_user, -v_price, case when p_item.kind = 'bundle' then 'buy_bundle' else 'buy_item' end, p_item.id);
  if p_item.kind = 'bundle' then
    for v_id in select jsonb_array_elements_text(v_quote->'missing') loop
      select * into v_it from public.shop_items s where s.id = v_id;
      perform public._grant_item(p_user, v_it);
      v_got := v_got || to_jsonb(v_id);
    end loop;
    return jsonb_build_object('item', p_item.id, 'price', v_price, 'gold', v_bal, 'granted', v_got);
  end if;
  perform public._grant_item(p_user, p_item);
  return jsonb_build_object('item', p_item.id, 'price', v_price, 'gold', v_bal, 'granted', jsonb_build_array(p_item.id));
end $$;

-- ---------------------------------------------------------------------------------------------
-- Compras
-- ---------------------------------------------------------------------------------------------
-- buy_item(item_id): baraja, baraja de póker o cosmético (los sobres van por buy_pack/open_pack_online; los lotes por buy_offer).
-- Devuelve {item, price, gold, granted}.
create or replace function public.buy_item(item_id text) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_me   uuid := public._uid();
  v_item public.shop_items%rowtype;
begin
  select * into v_item from public.shop_items s where s.id = btrim(coalesce(buy_item.item_id, ''));
  if not found then raise exception 'item_not_found'; end if;
  if v_item.kind in ('pack', 'bundle') then raise exception 'wrong_kind'; end if;
  perform public.shop_rotate(null);
  return public._buy_core(v_me, v_item, null);
end $$;

-- buy_offer(offer_id, expected_price): compra un objeto que hoy está en oferta (del día o de la semana) o un lote.
-- Los sobres no pasan por aquí (wrong_kind): open_pack_online. `price_changed` si el precio de ahora no es expected_price.
create or replace function public.buy_offer(offer_id text, expected_price integer default null) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_me   uuid := public._uid();
  v_item public.shop_items%rowtype;
begin
  select * into v_item from public.shop_items s where s.id = btrim(coalesce(buy_offer.offer_id, ''));
  if not found then raise exception 'item_not_found'; end if;
  if v_item.kind = 'pack' then raise exception 'wrong_kind'; end if;
  perform public.shop_rotate(null);
  if v_item.kind <> 'bundle' and public._shop_percent(v_item.id) = 0 then raise exception 'not_in_offer'; end if;
  return public._buy_core(v_me, v_item, buy_offer.expected_price);
end $$;

-- open_pack_online(pack_id, expected_price): abre un sobre en el servidor (cobra, tira las cartas con las probabilidades
-- del sobre y las añade a la colección). Devuelve lo mismo que buy_pack.
create or replace function public.open_pack_online(pack_id text, expected_price integer default null) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_me   uuid := public._uid();
  v_id   text := btrim(coalesce(open_pack_online.pack_id, ''));
  v_item public.shop_items%rowtype;
begin
  if v_id !~ '^pack:' then v_id := 'pack:' || v_id; end if;
  select * into v_item from public.shop_items s where s.id = v_id;
  if not found then raise exception 'item_not_found'; end if;
  if v_item.kind <> 'pack' then raise exception 'wrong_kind'; end if;
  perform public.shop_rotate(null);
  if open_pack_online.expected_price is not null and open_pack_online.expected_price <> public._shop_price(v_item) then
    raise exception 'price_changed';
  end if;
  return public.buy_pack(v_id);
end $$;

-- ---------------------------------------------------------------------------------------------
-- get_shop(): lo de hoy, de golpe
--   {day, items: [{id, kind, price, price_today, percent, scope, data, art, owned, available, contents?}],
--    rotation, daily: [{id, percent, price, price_today, owned}], weekly: [...], bundles: [ids], bundle, banners,
--    daily_ends, weekly_ends, server_time}
-- ---------------------------------------------------------------------------------------------
create or replace function public.get_shop() returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_me    uuid := public._uid();
  v_rot   jsonb;
  v_inv   public.inventory%rowtype;
  v_items jsonb;
  v_off   jsonb;
begin
  v_rot := public.shop_rotate(null);
  select * into v_inv from public.inventory i where i.user_id = v_me;
  select coalesce(jsonb_agg(x.j order by x.kind, x.price, x.id), '[]'::jsonb) into v_items from (
    select s.kind, s.price, s.id,
           jsonb_build_object(
             'id', s.id, 'kind', s.kind, 'price', s.price,
             'price_today', case when s.kind = 'bundle' then (q.quote->>'price')::int
                                 else (s.price * (100 - coalesce(o.pct, 0)) / 100)::int end,
             'percent', coalesce(o.pct, 0),
             'scope', o.scope,
             'data', s.data, 'art', s.art,
             'owned', case when s.kind = 'bundle' then jsonb_array_length(q.quote->'missing') = 0
                           else public._owns_item(v_inv, s) end,
             'available', coalesce(s.data->>'limited', 'false') <> 'true' or coalesce((v_rot->'showcase') ? s.id, false),
             'contents', q.quote->'contents') as j
      from public.shop_items s
      left join lateral (
        select least(90, greatest(0, (e->>'percent')::int)) as pct, e->>'scope' as scope
          from jsonb_array_elements(v_rot->'offers') e where e->>'id' = s.id limit 1) o on true
      left join lateral (
        select case when s.kind = 'bundle' then public._bundle_quote(v_inv, s) end as quote) q on true
     where coalesce(s.data->>'active', 'true') <> 'false') x;
  return jsonb_build_object(
    'day', v_rot->'day', 'items', v_items, 'rotation', v_rot,
    'daily', (select coalesce(jsonb_agg(t.j), '[]'::jsonb) from (
               select e.ord, jsonb_build_object('id', i->>'id', 'percent', i->'percent', 'price', i->'price',
                                           'price_today', i->'price_today', 'owned', i->'owned') as j
                 from jsonb_array_elements(v_rot->'daily') with ordinality as e(d, ord)
                 join lateral (select it as i from jsonb_array_elements(v_items) it where it->>'id' = e.d->>'id' limit 1) z on true
                order by e.ord) t),
    'weekly', (select coalesce(jsonb_agg(t.j), '[]'::jsonb) from (
               select e.ord, jsonb_build_object('id', i->>'id', 'percent', i->'percent', 'price', i->'price',
                                           'price_today', i->'price_today', 'owned', i->'owned') as j
                 from jsonb_array_elements(v_rot->'weekly') with ordinality as e(d, ord)
                 join lateral (select it as i from jsonb_array_elements(v_items) it where it->>'id' = e.d->>'id' limit 1) z on true
                order by e.ord) t),
    'bundles', (select coalesce(jsonb_agg(it->>'id'), '[]'::jsonb) from jsonb_array_elements(v_items) it where it->>'kind' = 'bundle'),
    'bundle', v_rot->'bundle',
    'banners', v_rot->'banners',
    'daily_ends', v_rot->'daily_ends',
    'weekly_ends', v_rot->'weekly_ends',
    'server_time', now());
end $$;

-- ---------------------------------------------------------------------------------------------
-- Equipar y ver los cosméticos de los demás
-- ---------------------------------------------------------------------------------------------
-- {frame, title, card_back, emblem, background} equipados de un jugador (null = nada). Interno.
create or replace function public._cosmetics_json(p_user uuid) returns jsonb
language sql stable security definer set search_path = public, extensions as $$
  select jsonb_build_object('frame', p.frame_item, 'title', p.title_item, 'card_back', p.card_back_item,
                            'emblem', p.emblem_item, 'background', p.background_item)
    from public.profiles p where p.id = p_user
$$;

-- equip_cosmetic(kind, item_id): equipa un cosmético que posees (item_id null = quitarlo). Lo equipado queda en `profiles`
-- (visible para todos) y en inventory.cosmetics.equipped (lo que lee get_my_state).
create or replace function public.equip_cosmetic(kind text, item_id text default null) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_me   uuid := public._uid();
  v_kind text := lower(btrim(coalesce(equip_cosmetic.kind, '')));
  v_item text := nullif(btrim(coalesce(equip_cosmetic.item_id, '')), '');
  v_inv  public.inventory%rowtype;
begin
  if v_kind not in ('frame', 'title', 'card_back', 'emblem', 'background') then raise exception 'invalid_kind'; end if;
  select * into v_inv from public.inventory i where i.user_id = v_me for update;
  if not found then raise exception 'not_found'; end if;
  if v_item is not null and (left(v_item, length(v_kind) + 1) <> v_kind || ':'
      or not coalesce((v_inv.cosmetics->'owned'->v_kind->>v_item)::boolean, false)) then
    raise exception 'not_owned';
  end if;
  update public.profiles p
     set frame_item      = case when v_kind = 'frame' then v_item else p.frame_item end,
         title_item      = case when v_kind = 'title' then v_item else p.title_item end,
         card_back_item  = case when v_kind = 'card_back' then v_item else p.card_back_item end,
         emblem_item     = case when v_kind = 'emblem' then v_item else p.emblem_item end,
         background_item = case when v_kind = 'background' then v_item else p.background_item end
   where p.id = v_me;
  update public.inventory i
     set cosmetics = jsonb_set(jsonb_set(i.cosmetics, '{equipped}', coalesce(i.cosmetics->'equipped', '{}'::jsonb), true),
                               array['equipped', v_kind], coalesce(to_jsonb(v_item), 'null'::jsonb), true)
   where i.user_id = v_me;
  return jsonb_build_object('kind', v_kind, 'item', v_item, 'equipped', public._cosmetics_json(v_me));
end $$;

-- get_cosmetics(user_ids): {"<uid>": {frame, title, card_back, emblem, background}} de hasta 50 jugadores.
-- Perfil público: lo ve cualquier usuario con sesión; quien te ha bloqueado no aparece.
create or replace function public.get_cosmetics(user_ids jsonb) returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare
  v_me  uuid := public._uid();
  v_out jsonb := '{}'::jsonb;
  v_id  uuid;
  v_n   integer := 0;
begin
  if user_ids is null or jsonb_typeof(user_ids) <> 'array' then raise exception 'invalid_data'; end if;
  if jsonb_array_length(user_ids) > 50 then raise exception 'invalid_data'; end if;
  for v_id in select distinct x::uuid from jsonb_array_elements_text(user_ids) x where x ~ '^[0-9a-fA-F-]{36}$' loop
    if public._friendship_of(v_me, v_id) = 'blocked_by' then continue; end if;
    v_out := v_out || jsonb_build_object(v_id::text, coalesce(public._cosmetics_json(v_id), '{}'::jsonb));
  end loop;
  return v_out;
end $$;

-- ---------------------------------------------------------------------------------------------
-- Permisos
-- ---------------------------------------------------------------------------------------------
revoke all on function public._shop_pick(text, text[], text[]), public._shop_pct(text, text, integer), public._shop_compute(date),
  public._shop_rot(date), public._owns_item(public.inventory, public.shop_items), public._grant_item(uuid, public.shop_items),
  public._bundle_quote(public.inventory, public.shop_items), public._buy_core(uuid, public.shop_items, integer),
  public._cosmetics_json(uuid)
  from public, anon, authenticated;
revoke all on function public.buy_item(text), public.buy_offer(text, integer), public.open_pack_online(text, integer),
  public.get_shop(), public.equip_cosmetic(text, text), public.get_cosmetics(jsonb), public.shop_rotate(date)
  from public, anon, authenticated;
grant execute on function public.buy_item(text), public.buy_offer(text, integer), public.open_pack_online(text, integer),
  public.get_shop(), public.equip_cosmetic(text, text), public.get_cosmetics(jsonb) to authenticated;
grant execute on function public.shop_rotate(date) to service_role;
