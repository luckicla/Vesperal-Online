-- Vesperal Online · 0040 · Foil por carta y Tienda solo estética
--
-- 1) FOIL POR CARTA. Los estilos de foil dejan de ser un cosmético (foil_style:*, que se compraba en la Tienda y pintaba todas
--    tus cartas foil igual): ahora CADA COPIA FOIL tiene su propio estilo, sorteado en el servidor al conseguirla, entre 8
--    estilos (los 4 de antes y 4 nuevos). Cuanto más bonito, más raro. Pesos (por mil, iguales que game/data/foilstyles.lua):
--        foil 340 · gold 220 · holo 160 · frost 110 · poly 80 · aurora 50 · glass 30 · eclipse 10
--    * foil_styles: catálogo de estilos (id, rank 1..8, tier 1..5, weight). _foil_style_roll() sortea uno.
--    * foil_copies: una fila por copia foil (user_id, card_id, style). La cuadra SIEMPRE el disparador _foil_sync de
--      collections: si collections.foils sube (sobres, importación, recompensas, trueques...) se sortean los estilos que
--      falten; si baja, se quitan primero las copias de estilo más común. Así ninguna RPC (ni de otras migraciones) puede
--      dejar un foil sin estilo, y el cliente nunca elige el estilo.
--    * Migración de datos: a cada foil que ya existía se le sortea un estilo con los mismos pesos.
--    * buy_pack (y open_pack_online, que lo envuelve) devuelve `foil_style` en cada carta foil (null si no lo es) y deja la
--      copia foil de estilo más raro al final del sobre.
--    * get_foil_styles(): {styles: {card_id: [estilo, ...]}} (de más raro a más común) para el álbum y las vistas.
-- 2) TIENDA SOLO ESTÉTICA. Nada que dé ventaja en la partida se vende en la Tienda:
--    * Estilos de foil (foil_style:*) y el lote «Colección de foils» (bundle:foil_total): fuera del catálogo. Se DEVUELVE el
--      oro pagado por ellos (todo el lote; el título «Domador de foils» que traía se conserva) y se quitan del inventario.
--    * Mazos de duelo (deck:*): dan cartas y ventaja pasiva → ya no se venden; son de TODOS gratis (como ya hacía el cliente:
--      «los mazos de fantasía ya no se compran»). Se conceden a todas las cuentas (y a las nuevas, disparador de inventory) y se
--      DEVUELVE el oro a quien los compró.
--    * Barajas de póker (poker_deck:*, con efectos y multiplicadores): salen de la Tienda (ofertas, rotación) pero se siguen
--      comprando en el Bazar (buy_item), que es la economía base del juego junto a los sobres. Quien las tiene las conserva.
--    * La rotación (ofertas del día y de la semana), los destacados y el lote de la semana solo eligen cosméticos; la
--      rotación ya publicada de esta semana se rehace.
--    * _buy_core / buy_offer rechazan (not_available) lo retirado; equip_cosmetic y _grant_item ya no aceptan foil_style.
-- Reembolsos: una sola vez (motivo `refund_retired` en gold_ledger, ref = id del objeto); si la migración se repitiera no se
-- devuelve dos veces.

-- ---------------------------------------------------------------------------------------------
-- Estilos de foil
-- ---------------------------------------------------------------------------------------------
create table if not exists public.foil_styles (
  id     text primary key,
  name   text not null,
  rank   integer not null unique,          -- 1 el más común .. 8 el más raro
  tier   integer not null check (tier between 1 and 5),
  weight integer not null check (weight >= 0)
);
insert into public.foil_styles (id, name, rank, tier, weight) values
  ('foil',    'Foil',        1, 1, 340),
  ('gold',    'Pan de oro',  2, 1, 220),
  ('holo',    'Holográfico', 3, 2, 160),
  ('frost',   'Escarcha',    4, 2, 110),
  ('poly',    'Polícromo',   5, 3, 80),
  ('aurora',  'Aurora',      6, 3, 50),
  ('glass',   'Vidriera',    7, 4, 30),
  ('eclipse', 'Eclipse',     8, 5, 10)
on conflict (id) do nothing;

create table if not exists public.foil_copies (
  id          bigint generated always as identity primary key,
  user_id     uuid not null references auth.users (id) on delete cascade,
  card_id     text not null,
  style       text not null references public.foil_styles (id),
  obtained_at timestamptz not null default now()
);
create index if not exists foil_copies_user_card_idx on public.foil_copies (user_id, card_id);

alter table public.foil_styles enable row level security;
alter table public.foil_copies enable row level security;
grant select on public.foil_styles, public.foil_copies to authenticated;
drop policy if exists foil_styles_select on public.foil_styles;
create policy foil_styles_select on public.foil_styles for select to authenticated using (true);
drop policy if exists foil_copies_select_own on public.foil_copies;
create policy foil_copies_select_own on public.foil_copies for select to authenticated using (user_id = auth.uid());

-- Sortea un estilo con los pesos del catálogo.
create or replace function public._foil_style_roll() returns text
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_total integer;
  v_x     double precision;
  v_acc   integer := 0;
  r       record;
begin
  select coalesce(sum(s.weight), 0) into v_total from public.foil_styles s;
  if v_total <= 0 then return 'foil'; end if;
  v_x := public._rand() * v_total;
  for r in select s.id, s.weight from public.foil_styles s order by s.rank loop
    v_acc := v_acc + r.weight;
    if v_x < v_acc then return r.id; end if;
  end loop;
  return 'foil';
end $$;

-- Cuadra las copias con estilo de (user, card) con collections.foils.
create or replace function public._foil_sync_one(p_user uuid, p_card text, p_foils integer) returns void
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_have integer;
  v_want integer := greatest(0, coalesce(p_foils, 0));
begin
  select count(*) into v_have from public.foil_copies f where f.user_id = p_user and f.card_id = p_card;
  if v_have < v_want then
    insert into public.foil_copies (user_id, card_id, style)
      select p_user, p_card, public._foil_style_roll() from generate_series(1, v_want - v_have);
  elsif v_have > v_want then
    -- se pierden primero las copias de estilo más común (y, entre iguales, las más nuevas)
    delete from public.foil_copies f where f.id in (
      select f2.id from public.foil_copies f2 join public.foil_styles s on s.id = f2.style
       where f2.user_id = p_user and f2.card_id = p_card
       order by s.rank, f2.id desc
       limit v_have - v_want);
  end if;
end $$;

create or replace function public._foil_sync() returns trigger
language plpgsql volatile security definer set search_path = public, extensions as $$
begin
  if tg_op = 'DELETE' then
    delete from public.foil_copies f where f.user_id = old.user_id and f.card_id = old.card_id;
    return old;
  end if;
  perform public._foil_sync_one(new.user_id, new.card_id, new.foils);
  return new;
end $$;

-- Migración de datos: un estilo al azar (mismos pesos) para cada foil que ya existía.
insert into public.foil_copies (user_id, card_id, style)
  select k.user_id, k.card_id, public._foil_style_roll()
    from public.collections k
    cross join lateral generate_series(1, k.foils) g
   where k.foils > 0
     and not exists (select 1 from public.foil_copies f where f.user_id = k.user_id and f.card_id = k.card_id);

drop trigger if exists collections_foil_sync on public.collections;
create trigger collections_foil_sync
  after insert or update of foils or delete on public.collections
  for each row execute function public._foil_sync();

-- get_foil_styles(): estilo de cada copia foil de tus cartas, de más raro a más común.
create or replace function public.get_foil_styles() returns jsonb
language sql stable security definer set search_path = public, extensions as $$
  select jsonb_build_object('styles', coalesce((
    select jsonb_object_agg(x.card_id, x.styles) from (
      select f.card_id, jsonb_agg(f.style order by s.rank desc, f.id) as styles
        from public.foil_copies f join public.foil_styles s on s.id = f.style
       where f.user_id = public._uid()
       group by f.card_id) x), '{}'::jsonb))
$$;

-- buy_pack: el de 0036 con el estilo de cada copia foil (`foil_style`) y la copia foil más rara al final.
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
  v_only    integer;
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
  v_style   text;
  v_rank    integer;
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
  v_only    := nullif(v_d->>'only_suit', '')::int;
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
       and (v_types is null or c.type = any (v_types)) and coalesce(c.set_id, '') = v_set and (v_only is null or c.suit = v_only);
    if coalesce(array_length(v_unowned, 1), 0) > 0 and public._rand() < 0.7 then v_pool := v_unowned; else v_pool := v_all; end if;
    if coalesce(array_length(v_pool, 1), 0) = 0 then
      -- cualquier rareza
      select coalesce(array_agg(c.id order by c.id), '{}') into v_pool
        from public.card_catalog c
       where c.collectible and not (c.id = any (v_seen)) and (v_types is null or c.type = any (v_types)) and coalesce(c.set_id, '') = v_set and (v_only is null or c.suit = v_only);
    end if;
    if coalesce(array_length(v_pool, 1), 0) = 0 then
      -- sobre con menos cartas distintas que `count`: se permiten repetidas
      select coalesce(array_agg(c.id order by c.id), '{}') into v_pool
        from public.card_catalog c
       where c.collectible and (v_types is null or c.type = any (v_types)) and coalesce(c.set_id, '') = v_set and (v_only is null or c.suit = v_only);
    end if;
    exit when coalesce(array_length(v_pool, 1), 0) = 0;
    -- el sobre prismático busca a propósito cartas con versión especial
    if v_special is not null and public._rand() < v_special then
      select coalesce(array_agg(c.id order by c.id), '{}') into v_sp
        from public.card_catalog c
       where c.collectible and (c.is_foil or c.is_full) and not (c.id = any (v_seen)) and coalesce(c.set_id, '') = v_set and (v_only is null or c.suit = v_only);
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
    -- estilo de la copia foil nueva: lo acaba de sortear el disparador de collections (_foil_sync), es la última fila
    v_style := null; v_rank := 0;
    if v_foil then
      select f.style, s.rank into v_style, v_rank from public.foil_copies f join public.foil_styles s on s.id = f.style
       where f.user_id = v_me and f.card_id = v_pick order by f.id desc limit 1;
    end if;
    v_cards := v_cards || jsonb_build_array(jsonb_build_object(
      'id', v_pick, 'new', v_new or v_nv, 'gold', v_gold, 'foil', v_foil, 'full', v_full, 'rarity', v_rar,
      'foil_style', v_style,
      'w', v_rar * 100 + (case when v_full then 20 else 0 end) + (case when v_foil then 10 + coalesce(v_rank, 0) else 0 end)));
  end loop;

  if v_back > 0 then v_bal := public._gold_add(v_me, v_back, 'pack_dupes', v_item.id); end if;
  -- de menos a más especial: la última carta es siempre la mejor
  select coalesce(jsonb_agg(e.e - 'w' order by (e.e->>'w')::int, e.n), '[]'::jsonb) into v_cards
    from jsonb_array_elements(v_cards) with ordinality as e(e, n);
  return jsonb_build_object('pack', v_item.id, 'price', v_price, 'cards', v_cards, 'gold_back', v_back, 'gold', v_bal);
end $$;

-- ---------------------------------------------------------------------------------------------
-- Tienda solo estética
-- ---------------------------------------------------------------------------------------------
-- ¿Ya no se vende en la Tienda? Mazos de duelo, estilos de foil y lotes que lleven alguno de ellos (las barajas de póker no
-- están aquí: se siguen comprando en el Bazar con buy_item).
create or replace function public._shop_retired(p_item public.shop_items) returns boolean
language sql stable security definer set search_path = public, extensions as $$
  select p_item.kind in ('deck', 'foil_style')
      or (p_item.kind = 'bundle' and exists (
            select 1 from jsonb_array_elements_text(coalesce(p_item.data->'items', '[]'::jsonb)) i
             where split_part(i, ':', 1) in ('deck', 'poker_deck', 'foil_style')))
$$;

-- Ids de los mazos de duelo (los del catálogo y los del juego, por si el catálogo aún no los tiene).
create or replace function public._all_deck_keys() returns jsonb
language sql stable security definer set search_path = public, extensions as $$
  select coalesce(jsonb_object_agg(k, true), '{}'::jsonb) from (
    select split_part(s.id, ':', 2) as k from public.shop_items s where s.kind = 'deck'
    union select unnest(array['starter', 'ember', 'tide', 'thorn', 'eclipse'])) x
$$;

-- Cuentas nuevas: con todos los mazos de duelo.
create or replace function public._inventory_all_decks() returns trigger
language plpgsql volatile security definer set search_path = public, extensions as $$
begin
  new.decks := jsonb_set(coalesce(new.decks, '{}'::jsonb), '{decks}',
                         coalesce(new.decks->'decks', '{}'::jsonb) || public._all_deck_keys(), true);
  return new;
end $$;
drop trigger if exists inventory_all_decks on public.inventory;
create trigger inventory_all_decks before insert on public.inventory
  for each row execute function public._inventory_all_decks();

-- Reembolsos (una sola vez): estilos de foil, el lote de foils y mazos de duelo comprados con oro del servidor.
do $$
declare r record;
begin
  for r in
    select l.user_id, l.ref, (-sum(l.delta))::bigint as amount
      from public.gold_ledger l
     where ((l.reason = 'buy_item' and (l.ref like 'foil_style:%' or l.ref like 'deck:%'))
         or (l.reason = 'buy_bundle' and l.ref = 'bundle:foil_total'))
       and exists (select 1 from public.wallets w where w.user_id = l.user_id)
     group by l.user_id, l.ref
    having -sum(l.delta) > 0
  loop
    if not exists (select 1 from public.gold_ledger x where x.user_id = r.user_id and x.reason = 'refund_retired' and x.ref = r.ref) then
      perform public._gold_add(r.user_id, r.amount, 'refund_retired', r.ref);
    end if;
  end loop;
end $$;

-- Todas las cuentas: todos los mazos de duelo.
update public.inventory i
   set decks = jsonb_set(i.decks, '{decks}', coalesce(i.decks->'decks', '{}'::jsonb) || public._all_deck_keys(), true);

-- Fuera los estilos de foil: del inventario, de lo equipado y del catálogo (con su lote).
update public.inventory i
   set cosmetics = (i.cosmetics #- '{owned,foil_style}') #- '{equipped,foil_style}'
 where i.cosmetics->'owned' ? 'foil_style' or i.cosmetics->'equipped' ? 'foil_style';
update public.profiles p set foil_style_item = null where p.foil_style_item is not null;
delete from public.shop_items s where s.kind = 'foil_style' or s.id = 'bundle:foil_total';
do $$
declare v_con text;
begin
  for v_con in select c.conname from pg_constraint c
                where c.conrelid = 'public.shop_items'::regclass and c.contype = 'c' and pg_get_constraintdef(c.oid) like '%kind%' loop
    execute format('alter table public.shop_items drop constraint %I', v_con);
  end loop;
end $$;
alter table public.shop_items add constraint shop_items_kind_check
  check (kind in ('pack', 'deck', 'poker_deck', 'card_back', 'frame', 'title', 'emblem', 'background', 'bundle',
                  'poker_back', 'nameplate', 'entry_fx', 'win_fx', 'phrase'));

-- La rotación ya publicada (puede llevar mazos, barajas de póker o estilos de foil en oferta) se rehace desde esta semana.
delete from public.shop_rotation r where r.day >= date_trunc('week', (now() at time zone 'utc'))::date;

-- Rotación, destacados, compra y equipar sin lo retirado
create or replace function public._shop_featured(p_day date) returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare
  v_week date := date_trunc('week', p_day::timestamp)::date;
  v_out  jsonb := '[]'::jsonb;
  v_ids  text[] := '{}';
  v_id   text;
  v_grp  text[];
  v_groups text[] := array['frame,background,nameplate', 'card_back,poker_back', 'entry_fx,win_fx,emblem,title'];
  g text;
begin
  foreach g in array v_groups loop
    v_grp := string_to_array(g, ',');
    select s.id into v_id from public.shop_items s
     where s.kind = any (v_grp) and s.price > 0 and coalesce((s.data->>'rarity')::int, 1) >= 3
       and coalesce(s.data->>'active', 'true') <> 'false' and public._shop_in_season(s.data)
       and not (s.id = any (v_ids))
     order by md5('f:' || v_week::text || s.id), s.id
     limit 1;
    if v_id is not null then v_ids := v_ids || v_id; v_out := v_out || to_jsonb(v_id); end if;
  end loop;
  return v_out;
end $$;

create or replace function public._shop_compute(p_day date) returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare
  v_week   date := date_trunc('week', p_day::timestamp)::date;
  v_wk     jsonb;
  v_daily  jsonb := '[]'::jsonb;
  v_ids    text[] := '{}';
  v_id     text;
  v_cos    text[] := array['frame', 'title', 'card_back', 'emblem', 'background', 'poker_back', 'nameplate', 'entry_fx', 'win_fx'];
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
    for i in 1..4 loop
      v_kinds := v_cos;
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
  for i in 1..4 loop
    v_kinds := case when i = 1 then array['pack'] else v_cos end;
    v_id := public._shop_pick(v_seed, v_kinds, v_ids);
    if v_id is not null then
      v_ids := v_ids || v_id;
      v_daily := v_daily || jsonb_build_array(jsonb_build_object('id', v_id, 'percent', public._shop_pct(v_seed, v_id, 15)));
    end if;
  end loop;
  -- lote destacado de la semana (solo de los que se venden ahora)
  select s.id into v_bundle from public.shop_items s
   where s.kind = 'bundle' and coalesce(s.data->>'active', 'true') <> 'false' and public._shop_in_season(s.data)
     and not public._shop_retired(s)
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
  elsif p_item.kind in ('card_back', 'frame', 'title', 'emblem', 'background',
                        'poker_back', 'nameplate', 'entry_fx', 'win_fx', 'phrase') then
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
  -- (0040) lo que ya no se vende: mazos de duelo (son de todos), estilos de foil (cada copia foil tiene el suyo) y lotes que
  -- lleven algo de eso
  if public._shop_retired(p_item) then raise exception 'not_available'; end if;
  if p_item.data->>'active' = 'false' then raise exception 'not_available'; end if;
  if not public._shop_in_season(p_item.data) then raise exception 'not_available'; end if;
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

create or replace function public.buy_offer(offer_id text, expected_price integer default null) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_me   uuid := public._uid();
  v_item public.shop_items%rowtype;
begin
  select * into v_item from public.shop_items s where s.id = btrim(coalesce(buy_offer.offer_id, ''));
  if not found then raise exception 'item_not_found'; end if;
  if v_item.kind = 'pack' then raise exception 'wrong_kind'; end if;
  -- (0040) las barajas de póker se compran en el Bazar (buy_item), nunca en ofertas de la Tienda
  if v_item.kind = 'poker_deck' or public._shop_retired(v_item) then raise exception 'not_available'; end if;
  perform public.shop_rotate(null);
  if v_item.kind <> 'bundle' and public._shop_percent(v_item.id) = 0 then raise exception 'not_in_offer'; end if;
  return public._buy_core(v_me, v_item, buy_offer.expected_price);
end $$;

create or replace function public.equip_cosmetic(kind text, item_id text default null) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_me   uuid := public._uid();
  v_kind text := lower(btrim(coalesce(equip_cosmetic.kind, '')));
  v_item text := nullif(btrim(coalesce(equip_cosmetic.item_id, '')), '');
  v_inv  public.inventory%rowtype;
begin
  if v_kind not in ('frame', 'title', 'card_back', 'emblem', 'background',
                    'poker_back', 'nameplate', 'entry_fx', 'win_fx', 'phrase') then
    raise exception 'invalid_kind';
  end if;
  select * into v_inv from public.inventory i where i.user_id = v_me for update;
  if not found then raise exception 'not_found'; end if;
  if v_item is not null and (left(v_item, length(v_kind) + 1) <> v_kind || ':'
      or not coalesce((v_inv.cosmetics->'owned'->v_kind->>v_item)::boolean, false)) then
    raise exception 'not_owned';
  end if;
  -- el nombre de la columna sale de la lista de arriba (nunca del cliente)
  execute format('update public.profiles p set %I = $1 where p.id = $2', v_kind || '_item') using v_item, v_me;
  update public.inventory i
     set cosmetics = jsonb_set(jsonb_set(i.cosmetics, '{equipped}', coalesce(i.cosmetics->'equipped', '{}'::jsonb), true),
                               array['equipped', v_kind], coalesce(to_jsonb(v_item), 'null'::jsonb), true)
   where i.user_id = v_me;
  return jsonb_build_object('kind', v_kind, 'item', v_item, 'equipped', public._cosmetics_json(v_me));
end $$;


-- ---------------------------------------------------------------------------------------------
-- Permisos (lo interno, cerrado; lo del cliente, solo `authenticated`)
-- ---------------------------------------------------------------------------------------------
revoke all on function public._foil_style_roll(), public._foil_sync_one(uuid, text, integer), public._foil_sync(),
  public._shop_retired(public.shop_items), public._all_deck_keys(), public._inventory_all_decks(),
  public._shop_featured(date), public._shop_compute(date), public._grant_item(uuid, public.shop_items),
  public._buy_core(uuid, public.shop_items, integer)
  from public, anon, authenticated;
revoke all on function public.get_foil_styles(), public.buy_pack(text), public.buy_offer(text, integer),
  public.equip_cosmetic(text, text) from public, anon, authenticated;
grant execute on function public.get_foil_styles(), public.buy_pack(text), public.buy_offer(text, integer),
  public.equip_cosmetic(text, text) to authenticated;
