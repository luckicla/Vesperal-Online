-- Vesperal Online · 0006 · Sincronización con el juego normal
-- RPC: get_my_state(), save_settings(data), save_inventory(decks), submit_offline_run(run_id, rewards),
--      import_local_profile(data) [extra], equip_cosmetic(kind, item_id) [extra]
-- Errores: not_authenticated, invalid_data, data_too_large, invalid_deck, not_owned, invalid_run_id, daily_run_limit,
--   already_imported, invalid_kind

-- Resumen del uso de topes de hoy (UTC) para submit_offline_run.
create or replace function public._offline_today(p_user uuid) returns jsonb
language sql stable security definer set search_path = public, extensions as $$
  select jsonb_build_object(
    'gold_used', coalesce(sum((o.rewards->>'gold')::bigint), 0),
    'cards_used', coalesce(sum((o.rewards->>'cards_n')::bigint), 0),
    'runs_used', count(*),
    'gold_cap', (public._cfg('offline_caps')->>'gold_per_day')::int,
    'cards_cap', (public._cfg('offline_caps')->>'cards_per_day')::int,
    'runs_cap', (public._cfg('offline_caps')->>'runs_per_day')::int)
  from public.offline_runs o
  where o.user_id = p_user and o.at >= date_trunc('day', now() at time zone 'utc') at time zone 'utc'
$$;
revoke all on function public._offline_today(uuid) from public, anon, authenticated;

-- get_my_state(): todo lo del jugador de golpe. Los mapas colección/foils/fullarts son como en el perfil del juego
-- ({card_id: copias}).
create or replace function public.get_my_state() returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare
  v_me  uuid := public._uid();
  v_out jsonb;
begin
  select jsonb_build_object(
    'user', jsonb_build_object('id', p.id, 'username', p.username::text, 'display_name', p.display_name,
                               'avatar_path', p.avatar_path, 'frame_item', p.frame_item, 'title_item', p.title_item),
    'gold', coalesce((select w.gold from public.wallets w where w.user_id = v_me), 0),
    'collection', coalesce((select jsonb_object_agg(k.card_id, k.count) from public.collections k where k.user_id = v_me and k.count > 0), '{}'::jsonb),
    'foils', coalesce((select jsonb_object_agg(k.card_id, k.foils) from public.collections k where k.user_id = v_me and k.foils > 0), '{}'::jsonb),
    'fullarts', coalesce((select jsonb_object_agg(k.card_id, k.fullarts) from public.collections k where k.user_id = v_me and k.fullarts > 0), '{}'::jsonb),
    'inventory', (select jsonb_build_object('decks', i.decks, 'cosmetics', i.cosmetics) from public.inventory i where i.user_id = v_me),
    'settings', coalesce((select s.data from public.settings s where s.user_id = v_me), '{}'::jsonb),
    'stats', (select jsonb_build_object('rating', s.rating, 'wins', s.wins, 'losses', s.losses,
                                         'league', public._league_of(s.rating), 'data', s.data - 'imported_at')
                from public.stats_online s where s.user_id = v_me),
    'imported', coalesce((select (s.data->>'imported')::boolean from public.stats_online s where s.user_id = v_me), false),
    'daily', public._offline_today(v_me),
    'server_time', now())
    into v_out
    from public.profiles p where p.id = v_me;
  if v_out is null then raise exception 'not_found'; end if;
  return v_out;
end $$;

-- save_settings(data): guarda las opciones del juego (objeto JSON de hasta 16 KB; sustituye a las anteriores).
create or replace function public.save_settings(data jsonb) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare v_me uuid := public._uid();
begin
  if save_settings.data is null or jsonb_typeof(save_settings.data) <> 'object' then raise exception 'invalid_data'; end if;
  if octet_length(save_settings.data::text) > 16384 then raise exception 'data_too_large'; end if;
  insert into public.settings as s (user_id, data) values (v_me, save_settings.data)
    on conflict (user_id) do update set data = excluded.data;
  return jsonb_build_object('ok', true);
end $$;

-- Valida un mazo (lista de cartas) contra la colección de p_user. Devuelve la lista limpia o lanza invalid_deck.
create or replace function public._validate_mazo(p_user uuid, p_mazo jsonb) returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare v_bad integer;
begin
  if jsonb_typeof(p_mazo) <> 'array' or jsonb_array_length(p_mazo) > 17 then raise exception 'invalid_deck'; end if;
  if exists (select 1 from jsonb_array_elements(p_mazo) e where jsonb_typeof(e) <> 'string') then raise exception 'invalid_deck'; end if;
  select count(*) into v_bad from (
    select x.id, count(*) as n from jsonb_array_elements_text(p_mazo) as x(id) group by x.id) t
    left join public.card_catalog c on c.id = t.id and c.collectible
    left join public.collections k on k.user_id = p_user and k.card_id = t.id
   where c.id is null or t.n > least(3, coalesce(k.count, 0));
  if v_bad > 0 then raise exception 'invalid_deck'; end if;
  return p_mazo;
end $$;
revoke all on function public._validate_mazo(uuid, jsonb) from public, anon, authenticated;

-- save_inventory(decks): guarda el mazo y las barajas elegidas. `decks` = {mazo: [card_id...], deck: id, poker: id}.
-- Se valida contra lo que posees: máx. 17 cartas, máx. 3 copias y nunca más que tu colección; la baraja y la baraja de
-- póker elegidas deben ser tuyas. Las barajas compradas (`decks`, `pokerDecks`) NO se pueden cambiar desde aquí
-- (solo buy_item / import_local_profile): si vienen en el JSON se ignoran.
create or replace function public.save_inventory(decks jsonb) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_me  uuid := public._uid();
  v_in  jsonb := save_inventory.decks;
  v_inv public.inventory%rowtype;
  v_new jsonb;
  v_sel text;
begin
  if v_in is null or jsonb_typeof(v_in) <> 'object' then raise exception 'invalid_data'; end if;
  if octet_length(v_in::text) > 32768 then raise exception 'data_too_large'; end if;
  select * into v_inv from public.inventory i where i.user_id = v_me for update;
  if not found then raise exception 'not_found'; end if;
  v_new := v_inv.decks;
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
  update public.inventory i set decks = v_new where i.user_id = v_me;
  return v_new;
end $$;

-- submit_offline_run(run_id, rewards): el servidor aplica la recompensa de una expedición del juego normal con topes.
--   rewards = {"gold": n, "cards": {"s1_4": 1, ...}}   (cartas NUEVAS del álbum; el resto de claves se ignora)
--   Topes (server_config.offline_caps): por expedición 1500 de oro, 12 cartas nuevas (máx. 4 de rareza >= 3);
--   por día UTC 5000 de oro, 40 cartas nuevas y 30 expediciones. Lo que pase del tope se recorta (no se rechaza).
--   Un run_id repetido se descarta (devuelve lo ya aplicado con duplicate = true). Solo entran cartas del catálogo,
--   sin colección especial (las del Abismo solo salen en sobres) y que aún no tengas (1 copia).
-- Devuelve {run_id, duplicate, applied: {gold, cards: [ids]}, clamped, gold, daily}.
create or replace function public.submit_offline_run(run_id text, rewards jsonb) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_me     uuid := public._uid();
  v_run    text := btrim(coalesce(submit_offline_run.run_id, ''));
  v_rw     jsonb := submit_offline_run.rewards;
  v_caps   jsonb := public._cfg('offline_caps');
  v_today  jsonb;
  v_req_g  numeric;
  v_gold   bigint;
  v_left_g bigint;
  v_left_c bigint;
  v_cards  text[] := '{}';
  v_clamp  boolean := false;
  v_high   integer := 0;
  v_row    record;
  v_got    boolean;
  v_prev   jsonb;
  v_bal    bigint;
begin
  if v_run !~ '^[A-Za-z0-9_:.-]{6,64}$' then raise exception 'invalid_run_id'; end if;
  if v_rw is null or jsonb_typeof(v_rw) <> 'object' then raise exception 'invalid_data'; end if;
  if octet_length(v_rw::text) > 8192 then raise exception 'data_too_large'; end if;
  -- el monedero se bloquea primero: dos envíos a la vez se atienden uno detrás de otro
  perform 1 from public.wallets w where w.user_id = v_me for update;

  insert into public.offline_runs as o (user_id, run_id, rewards) values (v_me, v_run, '{}'::jsonb)
    on conflict on constraint offline_runs_pkey do nothing returning true into v_got;
  if v_got is null then
    select o.rewards into v_prev from public.offline_runs o where o.user_id = v_me and o.run_id = v_run;
    return jsonb_build_object('run_id', v_run, 'duplicate', true,
      'applied', jsonb_build_object('gold', coalesce((v_prev->>'gold')::bigint, 0), 'cards', coalesce(v_prev->'cards', '[]'::jsonb)),
      'clamped', coalesce((v_prev->>'clamped')::boolean, false),
      'gold', (select w.gold from public.wallets w where w.user_id = v_me), 'daily', public._offline_today(v_me));
  end if;

  v_today := public._offline_today(v_me);
  -- esta fila (recién insertada) ya cuenta como una expedición de hoy
  if (v_today->>'runs_used')::int > (v_caps->>'runs_per_day')::int then raise exception 'daily_run_limit'; end if;
  v_left_g := greatest(0, (v_today->>'gold_cap')::bigint - (v_today->>'gold_used')::bigint);
  v_left_c := greatest(0, (v_today->>'cards_cap')::bigint - (v_today->>'cards_used')::bigint);

  -- oro
  v_req_g := case when jsonb_typeof(v_rw->'gold') = 'number' then floor((v_rw->>'gold')::numeric) else 0 end;
  if v_req_g < 0 then v_req_g := 0; end if;
  v_gold := least(v_req_g, (v_caps->>'gold_per_run')::numeric, v_left_g::numeric)::bigint;
  if v_gold < v_req_g then v_clamp := true; end if;

  -- cartas nuevas (por rareza ascendente: si hay que recortar, se quedan las comunes)
  if jsonb_typeof(v_rw->'cards') = 'object' then
    for v_row in
      select c.id, c.rarity from public.card_catalog c
        join jsonb_each_text(v_rw->'cards') e on e.key = c.id
       where c.collectible and c.set_id is null and e.value ~ '^[0-9]+$' and e.value::int > 0
         and not exists (select 1 from public.collections k where k.user_id = v_me and k.card_id = c.id and k.count > 0)
       order by c.rarity, c.id
    loop
      if array_length(v_cards, 1) >= (v_caps->>'cards_per_run')::int
         or coalesce(array_length(v_cards, 1), 0) >= v_left_c
         or (v_row.rarity >= 3 and v_high >= (v_caps->>'high_rarity_per_run')::int) then
        v_clamp := true;
        continue;
      end if;
      v_cards := v_cards || v_row.id;
      if v_row.rarity >= 3 then v_high := v_high + 1; end if;
    end loop;
  end if;

  if v_gold > 0 then v_bal := public._gold_add(v_me, v_gold, 'offline_run', v_run); end if;
  if array_length(v_cards, 1) > 0 then
    insert into public.collections as k (user_id, card_id, count)
      select v_me, id, 1 from unnest(v_cards) as id
      on conflict (user_id, card_id) do update set count = greatest(k.count, 1);
  end if;
  update public.offline_runs o
     set rewards = jsonb_build_object('gold', v_gold, 'cards', to_jsonb(v_cards), 'cards_n', coalesce(array_length(v_cards, 1), 0),
                                      'clamped', v_clamp, 'requested_gold', v_req_g)
   where o.user_id = v_me and o.run_id = v_run;
  return jsonb_build_object('run_id', v_run, 'duplicate', false,
    'applied', jsonb_build_object('gold', v_gold, 'cards', to_jsonb(v_cards)), 'clamped', v_clamp,
    'gold', (select w.gold from public.wallets w where w.user_id = v_me), 'daily', public._offline_today(v_me));
end $$;

-- import_local_profile(data) [extra del contrato, sección 7]: la primera vez que inicias sesión con un perfil local,
-- el servidor toma lo local con topes, UNA sola vez por cuenta (devuelve already_imported después).
--   data = {gold, collection: {id: n}, foils: {id: n}, fullarts: {id: n}, decks: {id: true}, pokerDecks: {id: true},
--           mazo: [ids], options: {...}}   (el formato del perfil local del juego)
--   Topes (server_config.import_caps): 5000 de oro, 3 copias por carta, 1 foil y 1 full art por carta, 80 cartas
--   distintas (máx. 20 de rareza >= 3). Solo cuentan cartas del catálogo y barajas que existen en la tienda.
--   Nunca se quita nada de la cuenta: se queda con el máximo entre lo del servidor y lo local recortado.
create or replace function public.import_local_profile(data jsonb) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_me    uuid := public._uid();
  v_in    jsonb := import_local_profile.data;
  v_caps  jsonb := public._cfg('import_caps');
  v_stat  public.stats_online%rowtype;
  v_gold  bigint;
  v_cur   bigint;
  v_row   record;
  v_n     integer := 0;
  v_high  integer := 0;
  v_cards integer := 0;
  v_decks integer := 0;
  v_inv   public.inventory%rowtype;
  v_mazo  jsonb;
  v_okmazo jsonb;
begin
  if v_in is null or jsonb_typeof(v_in) <> 'object' then raise exception 'invalid_data'; end if;
  if octet_length(v_in::text) > 262144 then raise exception 'data_too_large'; end if;
  select * into v_stat from public.stats_online s where s.user_id = v_me for update;
  if not found then raise exception 'not_found'; end if;
  if coalesce((v_stat.data->>'imported')::boolean, false) then raise exception 'already_imported'; end if;

  -- oro
  v_gold := case when jsonb_typeof(v_in->'gold') = 'number' then least(greatest(floor((v_in->>'gold')::numeric), 0), (v_caps->>'gold')::numeric)::bigint else 0 end;
  select w.gold into v_cur from public.wallets w where w.user_id = v_me for update;
  if v_gold > v_cur then perform public._gold_add(v_me, v_gold - v_cur, 'import', null); end if;

  -- colección
  if jsonb_typeof(v_in->'collection') = 'object' then
    for v_row in
      select c.id, c.rarity,
             least(greatest(e.value::int, 0), (v_caps->>'count_per_card')::int) as n,
             case when jsonb_typeof(v_in->'foils') = 'object' and (v_in->'foils'->>c.id) ~ '^[0-9]+$' and c.is_foil
                  then least((v_in->'foils'->>c.id)::int, (v_caps->>'foils_per_card')::int) else 0 end as f,
             case when jsonb_typeof(v_in->'fullarts') = 'object' and (v_in->'fullarts'->>c.id) ~ '^[0-9]+$' and c.is_full
                  then least((v_in->'fullarts'->>c.id)::int, (v_caps->>'foils_per_card')::int) else 0 end as fa
        from public.card_catalog c
        join jsonb_each_text(v_in->'collection') e on e.key = c.id
       where c.collectible and e.value ~ '^[0-9]{1,6}$' and e.value::int > 0
       order by c.rarity, c.id
    loop
      exit when v_n >= (v_caps->>'distinct_cards')::int;
      if v_row.rarity >= 3 and v_high >= (v_caps->>'high_rarity_cards')::int then continue; end if;
      insert into public.collections as k (user_id, card_id, count, foils, fullarts)
        values (v_me, v_row.id, v_row.n, v_row.f, v_row.fa)
        on conflict (user_id, card_id) do update
          set count = greatest(k.count, excluded.count), foils = greatest(k.foils, excluded.foils),
              fullarts = greatest(k.fullarts, excluded.fullarts);
      v_n := v_n + 1;
      if v_row.rarity >= 3 then v_high := v_high + 1; end if;
    end loop;
  end if;
  v_cards := v_n;

  -- barajas (las gratuitas ya las tienes; solo se aceptan ids que existen en la tienda)
  select * into v_inv from public.inventory i where i.user_id = v_me for update;
  if jsonb_typeof(v_in->'decks') = 'object' then
    for v_row in select s.id from public.shop_items s
                  where s.kind = 'deck' and coalesce((v_in->'decks'->>split_part(s.id, ':', 2))::boolean, false) loop
      v_inv.decks := jsonb_set(v_inv.decks, '{decks}', coalesce(v_inv.decks->'decks', '{}'::jsonb) || jsonb_build_object(split_part(v_row.id, ':', 2), true), true);
      v_decks := v_decks + 1;
    end loop;
  end if;
  if jsonb_typeof(v_in->'pokerDecks') = 'object' then
    for v_row in select s.id from public.shop_items s
                  where s.kind = 'poker_deck' and coalesce((v_in->'pokerDecks'->>split_part(s.id, ':', 2))::boolean, false) loop
      v_inv.decks := jsonb_set(v_inv.decks, '{pokerDecks}', coalesce(v_inv.decks->'pokerDecks', '{}'::jsonb) || jsonb_build_object(split_part(v_row.id, ':', 2), true), true);
      v_decks := v_decks + 1;
    end loop;
  end if;
  -- mazo local: se queda si es válido con la colección ya importada; si no, el que había
  if jsonb_typeof(v_in->'mazo') = 'array' then
    begin
      v_okmazo := public._validate_mazo(v_me, v_in->'mazo');
      if jsonb_array_length(v_okmazo) >= 10 then v_inv.decks := jsonb_set(v_inv.decks, '{mazo}', v_okmazo, true); end if;
    exception when others then
      null;   -- mazo local no válido: se conserva el de la cuenta
    end;
  end if;
  update public.inventory i set decks = v_inv.decks where i.user_id = v_me;

  -- ajustes: solo si la cuenta aún no tiene
  if jsonb_typeof(v_in->'options') = 'object' and octet_length((v_in->'options')::text) <= 16384 then
    update public.settings s set data = v_in->'options' where s.user_id = v_me and s.data = '{}'::jsonb;
  end if;

  update public.stats_online s
     set data = s.data || jsonb_build_object('imported', true, 'imported_at', now()) where s.user_id = v_me;
  return jsonb_build_object('imported', true, 'gold', (select w.gold from public.wallets w where w.user_id = v_me),
                            'cards', v_cards, 'decks', v_decks);
end $$;

-- equip_cosmetic(kind, item_id) [extra]: equipa un cosmético que posees (item_id null = quitarlo).
--   kind: frame | title | card_back | emblem. frame y title se guardan en profiles.frame_item / title_item.
create or replace function public.equip_cosmetic(kind text, item_id text default null) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_me   uuid := public._uid();
  v_kind text := lower(btrim(coalesce(equip_cosmetic.kind, '')));
  v_item text := nullif(btrim(coalesce(equip_cosmetic.item_id, '')), '');
  v_inv  public.inventory%rowtype;
begin
  if v_kind not in ('frame', 'title', 'card_back', 'emblem') then raise exception 'invalid_kind'; end if;
  select * into v_inv from public.inventory i where i.user_id = v_me for update;
  if v_item is not null and not coalesce((v_inv.cosmetics->'owned'->v_kind->>v_item)::boolean, false) then
    raise exception 'not_owned';
  end if;
  if v_kind = 'frame' then
    update public.profiles p set frame_item = v_item where p.id = v_me;
  elsif v_kind = 'title' then
    update public.profiles p set title_item = v_item where p.id = v_me;
  else
    update public.inventory i
       set cosmetics = jsonb_set(jsonb_set(i.cosmetics, '{equipped}', coalesce(i.cosmetics->'equipped', '{}'::jsonb), true),
                                 array['equipped', v_kind], coalesce(to_jsonb(v_item), 'null'::jsonb), true)
     where i.user_id = v_me;
  end if;
  return jsonb_build_object('kind', v_kind, 'item', v_item);
end $$;

revoke all on function public.get_my_state(), public.save_settings(jsonb), public.save_inventory(jsonb),
  public.submit_offline_run(text, jsonb), public.import_local_profile(jsonb), public.equip_cosmetic(text, text)
  from public, anon, authenticated;
grant execute on function public.get_my_state(), public.save_settings(jsonb), public.save_inventory(jsonb),
  public.submit_offline_run(text, jsonb), public.import_local_profile(jsonb), public.equip_cosmetic(text, text)
  to authenticated;
