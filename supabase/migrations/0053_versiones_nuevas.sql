-- Vesperal Online · 0053 · Sobres: las versiones que no tenías cuentan como nuevas
--
--   * buy_pack (el de 0052, misma regla de foils y BlackCard): además del primer foil y del primer full art, cuentan como
--     nuevas (sin oro por repetida) la copia foil de un estilo que no tenías de esa carta y la versión normal de una carta
--     que solo tenías en foil o full art. Igual que rollPack del cliente (game/scenes/bazaar.lua).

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
  v_rare    boolean;
  v_price   integer;
  v_bal     bigint;
  v_cards   jsonb := '[]'::jsonb;
  v_seen    text[] := '{}';
  v_picks   text[] := '{}';
  v_pblack  boolean[] := '{}';
  v_foils   boolean[] := '{}';
  v_elig    integer[];
  v_dup     jsonb := public._cfg('dup_gold');
  v_back    bigint := 0;
  v_n       integer;
  i integer; j integer; ix integer; r integer;
  x double precision; acc double precision;
  rar integer; best integer;
  v_pool text[]; v_unowned text[]; v_all text[]; v_sp text[]; v_bp text[];
  v_pick text; v_foil boolean; v_full boolean; v_black boolean;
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
  -- probabilidad de que el SOBRE traiga foil (3 % normales; 30 % arcanos y prismático: data->>'foil')
  v_pfoil   := coalesce((v_d->>'foil')::double precision, 0.03);
  v_pfull   := coalesce((v_d->>'full')::double precision, 0.04);
  v_allfoil := coalesce((v_d->>'all_foil')::boolean, false);
  -- BlackCard: solo en sobres de rareza Rara o mejor (guarantee >= 2 o sin comunes posibles), como packRareOrBetter del cliente
  v_rare    := coalesce(v_guar, 0) >= 2 or (v_n_odds > 0 and (v_odds->>0)::double precision = 0);
  if jsonb_typeof(v_d->'types') = 'array' then
    select array_agg(t) into v_types from jsonb_array_elements_text(v_d->'types') t;
  end if;

  -- se cobra primero (esto bloquea el monedero y serializa compras simultáneas)
  v_price := public._shop_price(v_item);
  v_bal := public._gold_add(v_me, -v_price, 'buy_pack', v_item.id);

  -- 1) las cartas del sobre
  for i in 1..v_count loop
    -- rareza
    x := public._rand(); acc := 0; rar := 4;
    for j in 0..v_n_odds - 1 loop
      acc := acc + (v_odds->>j)::double precision;
      if x <= acc then rar := j + 1; exit; end if;
    end loop;
    if i = v_count and public._rand() < 0.2 then rar := least(4, rar + 1); end if;
    if i = v_count and v_guar is not null then
      select coalesce(max(c.rarity), 0) into best from public.card_catalog c where c.id = any (v_picks);
      if best < v_guar then rar := greatest(rar, v_guar); end if;
    end if;

    -- candidatas de esa rareza (sin repetir en el sobre, sin offline_only ni BlackCard) y cuáles aún no tienes
    select coalesce(array_agg(c.id order by c.id), '{}'),
           coalesce(array_agg(c.id order by c.id) filter (where coalesce(k.count, 0) = 0), '{}')
      into v_all, v_unowned
      from public.card_catalog c
      left join public.collections k on k.user_id = v_me and k.card_id = c.id
     where c.collectible and not c.offline_only and not c.black and c.rarity = rar and not (c.id = any (v_seen))
       and (v_types is null or c.type = any (v_types)) and coalesce(c.set_id, '') = v_set and (v_only is null or c.suit = v_only);
    if coalesce(array_length(v_unowned, 1), 0) > 0 and public._rand() < 0.7 then v_pool := v_unowned; else v_pool := v_all; end if;
    if coalesce(array_length(v_pool, 1), 0) = 0 then
      -- cualquier rareza
      select coalesce(array_agg(c.id order by c.id), '{}') into v_pool
        from public.card_catalog c
       where c.collectible and not c.offline_only and not c.black and not (c.id = any (v_seen))
         and (v_types is null or c.type = any (v_types)) and coalesce(c.set_id, '') = v_set and (v_only is null or c.suit = v_only);
    end if;
    if coalesce(array_length(v_pool, 1), 0) = 0 then
      -- sobre con menos cartas distintas que `count`: se permiten repetidas
      select coalesce(array_agg(c.id order by c.id), '{}') into v_pool
        from public.card_catalog c
       where c.collectible and not c.offline_only and not c.black
         and (v_types is null or c.type = any (v_types)) and coalesce(c.set_id, '') = v_set and (v_only is null or c.suit = v_only);
    end if;
    exit when coalesce(array_length(v_pool, 1), 0) = 0;
    -- el sobre prismático busca a propósito cartas con versión especial
    if v_special is not null and public._rand() < v_special then
      select coalesce(array_agg(c.id order by c.id), '{}') into v_sp
        from public.card_catalog c
       where c.collectible and not c.offline_only and not c.black and (c.is_foil or c.is_full) and not (c.id = any (v_seen))
         and coalesce(c.set_id, '') = v_set and (v_only is null or c.suit = v_only);
      if coalesce(array_length(v_sp, 1), 0) > 0 then v_pool := v_sp; end if;
    end if;

    v_pick := v_pool[public._rand_int(array_length(v_pool, 1))];
    v_black := false;
    -- sorteo aparte de las BlackCard (1 de cada 400 cartas, solo sobres Rara o mejor)
    if v_rare and public._rand() < 1.0 / 400 then
      select coalesce(array_agg(c.id order by c.id), '{}') into v_bp
        from public.card_catalog c
       where c.collectible and not c.offline_only and c.black and not (c.id = any (v_seen))
         and (v_types is null or c.type = any (v_types)) and coalesce(c.set_id, '') = v_set and (v_only is null or c.suit = v_only);
      if coalesce(array_length(v_bp, 1), 0) > 0 then
        v_pick := v_bp[public._rand_int(array_length(v_bp, 1))];
        v_black := true;
      end if;
    end if;
    v_seen := v_seen || v_pick;
    v_picks := v_picks || v_pick;
    v_pblack := v_pblack || v_black;
  end loop;

  -- 2) foils: por sobre (no por carta). Las BlackCard tienen su propio sorteo de foil (1 de cada 20).
  v_n := coalesce(array_length(v_picks, 1), 0);
  for ix in 1..v_n loop v_foils := v_foils || false; end loop;
  if v_allfoil then
    for ix in 1..v_n loop v_foils[ix] := true; end loop;
  else
    v_elig := '{}';
    for ix in 1..v_n loop if not v_pblack[ix] then v_elig := v_elig || ix; end if; end loop;
    if coalesce(array_length(v_elig, 1), 0) > 0 and public._rand() < v_pfoil then
      -- si trae foil, un 15 % de que sean dos (nunca más de dos)
      for j in 1..least(array_length(v_elig, 1), case when public._rand() < 0.15 then 2 else 1 end) loop
        r := public._rand_int(array_length(v_elig, 1));
        v_foils[v_elig[r]] := true;
        v_elig := v_elig[1:r - 1] || v_elig[r + 1:array_length(v_elig, 1)];
      end loop;
    end if;
    for ix in 1..v_n loop
      if v_pblack[ix] and public._rand() < 1.0 / 20 then v_foils[ix] := true; end if;
    end loop;
  end if;

  -- 3) se entregan
  for ix in 1..v_n loop
    v_pick := v_picks[ix];
    v_foil := v_foils[ix];
    v_full := coalesce((select c.is_full from public.card_catalog c where c.id = v_pick), false) and public._rand() < v_pfull;
    select c.rarity into v_rar from public.card_catalog c where c.id = v_pick;
    select coalesce(k.count, 0), coalesce(k.foils, 0), coalesce(k.fullarts, 0) into v_c, v_f, v_fa
      from (select 1) z left join public.collections k on k.user_id = v_me and k.card_id = v_pick;
    v_new := v_c = 0;
    -- también es nueva una versión que no tenías: el primer foil, el primer full art, un estilo de foil nuevo (se mira
    -- tras la entrega, cuando el disparador ya ha sorteado el estilo) o la versión normal de una carta que solo tenías
    -- en foil o full art
    v_nv  := (v_foil and v_f = 0) or (v_full and v_fa = 0)
          or (not v_new and not v_foil and not v_full and v_c - v_f - v_fa <= 0);
    insert into public.collections as k (user_id, card_id, count, foils, fullarts)
      values (v_me, v_pick, 1, case when v_foil then 1 else 0 end, case when v_full then 1 else 0 end)
      on conflict (user_id, card_id) do update
        set count = k.count + 1, foils = k.foils + excluded.foils, fullarts = k.fullarts + excluded.fullarts;
    -- estilo de la copia foil nueva: lo acaba de sortear el disparador de collections (_foil_sync), es la última fila
    v_style := null; v_rank := 0;
    if v_foil then
      select f.style, s.rank into v_style, v_rank from public.foil_copies f join public.foil_styles s on s.id = f.style
       where f.user_id = v_me and f.card_id = v_pick order by f.id desc limit 1;
      -- estilo que no tenías de esta carta: la copia recién entregada es la única con ese estilo
      if v_style is not null and (select count(*) from public.foil_copies f
            where f.user_id = v_me and f.card_id = v_pick and f.style = v_style) = 1 then
        v_nv := true;
      end if;
    end if;
    v_gold := case when v_new or v_nv then 0 else coalesce((v_dup->>(v_rar - 1))::int, 0) end;
    v_back := v_back + v_gold;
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
revoke all on function public.buy_pack(text) from public, anon, authenticated;
grant execute on function public.buy_pack(text) to authenticated;
