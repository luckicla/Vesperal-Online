-- Vesperal Online · 0038 · Trueques entre jugadores (cartas y oro)
--
-- Desde el perfil de cualquier jugador (ficha, perfil completo, panel de amigos) se le propone un trueque: cartas tuyas que das,
-- cartas suyas que pides y oro de cada lado, todo combinable («mi foil por 5 cartas suyas», «3 cartas + 200 de oro por su mítica»).
-- El otro lo ve en su bandeja de trueques (y con un aviso en el panel de amigos) y puede aceptar, rechazar o contraofertar.
--
-- Seguridad (todo en el servidor; las tablas no se pueden leer ni escribir desde el cliente, solo por estas RPC):
--   * Una COPIA es (card_id, variante): 'normal', 'foil' o 'full' (full art). Como en el Álbum, collections.count son todas las copias
--     y foils / fullarts cuántas de ellas son foil / full art; las normales son count - foils - fullarts. Una foil NO es una normal.
--     Cada línea guarda además copy_id (hoy null) y attrs (atributos de la copia, p. ej. su estilo de foil) para cuando cada copia
--     tenga identidad propia: _trade_copy_attrs y _trade_move son los dos únicos puntos que habría que cambiar.
--   * Comerciable: carta del catálogo coleccionable, que no esté en trade.blocked_cards, y nunca las copias del regalo inicial
--     (starter_gift: esas copias normales se quedan siempre). Los bots no comercian; las cuentas con menos de trade.min_age_h horas
--     tampoco (ni proponer ni recibir). Quien te ha bloqueado (o a quien has bloqueado) no puede.
--   * Al CREAR se comprueba lo que das contra lo que te queda libre (lo que ya ofreces en otros trueques abiertos está reservado,
--     cartas y oro) y lo que pides contra lo que el otro tiene ahora. Al ACEPTAR se vuelve a comprobar todo con las filas bloqueadas
--     (cartera y colección de los dos, en orden de id para no cruzarse) y se hace el cambio en una sola transacción: o todo o nada.
--     El trueque se bloquea primero (for update): una segunda aceptación ve que ya no está abierto (trade_not_open).
--   * Caducan a las trade.ttl_h horas (72). Límites: trade.max_open abiertos propuestos por ti (5), uno abierto por pareja, trade.max_daily
--     propuestas al día (20), trade.max_lines líneas por lado (12), trade.max_qty copias por línea (5) y trade.max_gold de oro (100000).
--   * Las dos partes tienen que poner algo (no son regalos ni peticiones a cambio de nada).
--   * Registro: trade_log (creado, aceptado, rechazado, cancelado, contraoferta, caducado, fallido) y el oro en gold_ledger ('trade').
--
-- RPC (todas con sesión):
--   trade_collection(user_id uuid default null) -> {user_id, cards: [{card_id, variant, qty, attrs}], reserved?: [...]}
--       Solo lo COMERCIABLE de un jugador (nunca el resto de la colección, ni su oro, ni sus mazos). reserved solo en la tuya.
--   trade_create(to_user, give, want, give_gold, want_gold) -> trueque
--       give / want: [{card_id, variant ('normal'|'foil'|'full', o foil: true / full: true), qty}]
--   trade_counter(trade_id, give, want, give_gold, want_gold) -> trueque nuevo (el original queda 'countered')
--       give es lo que das TÚ (quien contraoferta) y want lo que pides al que propuso.
--   trade_respond(trade_id, accept boolean) -> trueque (accepted | declined)
--   trade_cancel(trade_id) -> trueque (cancelled)
--   my_trades(scope text default 'open', lim integer default 40) -> [trueque]   scope: open | history
--   trade_get(trade_id) -> trueque
--   Trueque: {id, status, mine (lo propuse yo), partner: {id, username, display_name, avatar_path, cosmetics}, from_user, to_user,
--            give: [...], want: [...], give_gold, want_gold, created_at, expires_at, decided_at, parent_id, fail_reason,
--            can_accept (abierto y a mí: ¿se podría hacer ahora?), problem (qué falta si no)}
--   give / want siempre desde el que PROPONE (from_user): give sale de from_user hacia to_user; want de to_user hacia from_user.
-- Errores nuevos: trade_disabled, trade_bot, trade_new_account, trade_target_new, trade_blocked, trade_self, trade_empty,
--   trade_too_many_lines, trade_bad_card, trade_not_tradeable, trade_card_unavailable (no te quedan libres), trade_they_lack
--   (el otro no tiene lo que pides), trade_limit_open, trade_limit_pair, trade_limit_daily, trade_gold_limit, trade_not_found,
--   trade_not_open, trade_expired, trade_not_yours, insufficient_gold (el de siempre).

insert into public.server_config (key, value) values
  ('trade', '{"enabled": true, "ttl_h": 72, "max_open": 5, "max_pair": 1, "max_daily": 20, "min_age_h": 24, "max_lines": 12,
              "max_qty": 5, "max_gold": 100000, "protect_starter": true, "blocked_cards": []}')
on conflict (key) do nothing;

create table if not exists public.trades (
  id          uuid primary key default gen_random_uuid(),
  from_user   uuid not null references auth.users (id) on delete cascade,
  to_user     uuid not null references auth.users (id) on delete cascade,
  status      text not null default 'open'
              check (status in ('open', 'accepted', 'declined', 'cancelled', 'expired', 'countered', 'failed')),
  give_gold   bigint not null default 0 check (give_gold >= 0),
  want_gold   bigint not null default 0 check (want_gold >= 0),
  parent_id   uuid references public.trades (id) on delete set null,
  created_at  timestamptz not null default now(),
  expires_at  timestamptz not null,
  decided_at  timestamptz,
  fail_reason text,
  constraint trades_not_self check (from_user <> to_user)
);
create index if not exists trades_from_idx on public.trades (from_user, status);
create index if not exists trades_to_idx on public.trades (to_user, status);
create index if not exists trades_open_exp_idx on public.trades (expires_at) where status = 'open';

create table if not exists public.trade_items (
  id       bigint generated always as identity primary key,
  trade_id uuid not null references public.trades (id) on delete cascade,
  side     text not null check (side in ('give', 'want')),
  card_id  text not null,
  variant  text not null default 'normal' check (variant in ('normal', 'foil', 'full')),
  qty      integer not null check (qty between 1 and 99),
  copy_id  text,                                      -- identificador de copia (futuro); hoy null
  attrs    jsonb not null default '{}'::jsonb         -- atributos de la copia (estilo de foil...) en el momento de proponer
);
create index if not exists trade_items_trade_idx on public.trade_items (trade_id);

create table if not exists public.trade_log (
  id       bigint generated always as identity primary key,
  trade_id uuid references public.trades (id) on delete set null,
  user_id  uuid references auth.users (id) on delete set null,
  event    text not null,
  data     jsonb,
  at       timestamptz not null default now()
);
create index if not exists trade_log_trade_idx on public.trade_log (trade_id);

alter table public.trades      enable row level security;
alter table public.trade_items enable row level security;
alter table public.trade_log   enable row level security;
revoke all on public.trades, public.trade_items, public.trade_log from public, anon, authenticated;

-- ---------------------------------------------------------------------------------------------
-- Internas
-- ---------------------------------------------------------------------------------------------
create or replace function public._trade_cfg() returns jsonb
language sql stable security definer set search_path = public, extensions as $$
  select '{"enabled": true, "ttl_h": 72, "max_open": 5, "max_pair": 1, "max_daily": 20, "min_age_h": 24, "max_lines": 12,
           "max_qty": 5, "max_gold": 100000, "protect_starter": true, "blocked_cards": []}'::jsonb
         || coalesce(public._cfg('trade'), '{}'::jsonb)
$$;

-- ¿Puede comerciar este jugador? Lanza trade_bot / trade_new_account (o p_target: trade_target_new).
create or replace function public._trade_check_user(p_user uuid, p_target boolean) returns void
language plpgsql stable security definer set search_path = public, extensions as $$
declare
  v_p   public.profiles%rowtype;
  v_age integer := coalesce((public._trade_cfg()->>'min_age_h')::int, 24);
begin
  select * into v_p from public.profiles p where p.id = p_user;
  if not found then raise exception 'trade_not_found'; end if;
  if v_p.is_bot then raise exception 'trade_bot'; end if;
  if v_p.created_at > now() - make_interval(hours => v_age) then
    if p_target then raise exception 'trade_target_new'; else raise exception 'trade_new_account'; end if;
  end if;
end $$;

-- Atributos de UNA copia que viajan con ella (hoy ninguno: el estilo de foil es por carta en el cliente). Cuando haya estilo por
-- copia, esta función devuelve p. ej. {"style": "holo"} y _trade_move lo lleva a la colección del que la recibe.
create or replace function public._trade_copy_attrs(p_user uuid, p_card text, p_variant text) returns jsonb
language sql stable security definer set search_path = public, extensions as $$
  select '{}'::jsonb
$$;

-- Copias comerciables de una carta y variante (sin contar reservas).
create or replace function public._trade_tradeable(p_user uuid, p_card text, p_variant text) returns integer
language sql stable security definer set search_path = public, extensions as $$
  select case
    when not exists (select 1 from public.card_catalog c where c.id = p_card and c.collectible) then 0
    when (public._trade_cfg()->'blocked_cards') ? p_card then 0
    else greatest(0, coalesce((
      select case p_variant
        when 'foil' then least(k.foils, k.count)
        when 'full' then least(k.fullarts, greatest(0, k.count - least(k.foils, k.count)))
        else k.count - least(k.count, k.foils + k.fullarts)
             - case when coalesce((public._trade_cfg()->>'protect_starter')::boolean, true)
                    then coalesce((public._cfg('starter_gift')->>p_card)::int, 0) else 0 end
      end
      from public.collections k where k.user_id = p_user and k.card_id = p_card), 0))
  end
$$;

-- Lo que un jugador tiene comprometido en sus trueques abiertos propuestos por él (sin contar p_except).
create or replace function public._trade_reserved(p_user uuid, p_card text, p_variant text, p_except uuid) returns integer
language sql stable security definer set search_path = public, extensions as $$
  select coalesce(sum(i.qty), 0)::int
    from public.trades t join public.trade_items i on i.trade_id = t.id and i.side = 'give'
   where t.from_user = p_user and t.status = 'open' and t.expires_at > now()
     and (p_except is null or t.id <> p_except) and i.card_id = p_card and i.variant = p_variant
$$;
create or replace function public._trade_reserved_gold(p_user uuid, p_except uuid) returns bigint
language sql stable security definer set search_path = public, extensions as $$
  select coalesce(sum(t.give_gold), 0)::bigint from public.trades t
   where t.from_user = p_user and t.status = 'open' and t.expires_at > now() and (p_except is null or t.id <> p_except)
$$;

-- Normaliza una lista de líneas del cliente: [{card_id, variant, qty}] sin repetidas (se suman), con topes. Lanza los errores.
create or replace function public._trade_lines(p_lines jsonb) returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare
  v_cfg  jsonb := public._trade_cfg();
  v_e    jsonb;
  v_card text;
  v_var  text;
  v_qty  integer;
  v_map  jsonb := '{}'::jsonb;
  v_key  text;
  v_out  jsonb := '[]'::jsonb;
begin
  if p_lines is null or jsonb_typeof(p_lines) = 'null' then return '[]'::jsonb; end if;
  if jsonb_typeof(p_lines) <> 'array' then raise exception 'invalid_data'; end if;
  if jsonb_array_length(p_lines) > 60 then raise exception 'trade_too_many_lines'; end if;
  for v_e in select * from jsonb_array_elements(p_lines) loop
    if jsonb_typeof(v_e) <> 'object' then raise exception 'invalid_data'; end if;
    v_card := v_e->>'card_id';
    if v_card is null or v_card !~ '^[a-z0-9_]{1,24}$' then raise exception 'trade_bad_card'; end if;
    v_var := lower(coalesce(v_e->>'variant',
               case when (v_e->>'foil') = 'true' then 'foil' when (v_e->>'full') = 'true' then 'full' else 'normal' end));
    if v_var not in ('normal', 'foil', 'full') then raise exception 'invalid_data'; end if;
    if coalesce(v_e->>'qty', '1') !~ '^[0-9]{1,3}$' then raise exception 'invalid_data'; end if;
    v_qty := coalesce((v_e->>'qty')::int, 1);
    if v_qty < 1 then raise exception 'invalid_data'; end if;
    if not exists (select 1 from public.card_catalog c where c.id = v_card and c.collectible) then raise exception 'trade_bad_card'; end if;
    if (v_cfg->'blocked_cards') ? v_card then raise exception 'trade_not_tradeable'; end if;
    v_key := v_card || '|' || v_var;
    v_map := jsonb_set(v_map, array[v_key], to_jsonb(coalesce((v_map->>v_key)::int, 0) + v_qty));
  end loop;
  for v_key, v_e in select * from jsonb_each(v_map) loop
    if (v_e::text)::int > coalesce((v_cfg->>'max_qty')::int, 5) then raise exception 'trade_too_many_lines'; end if;
    v_out := v_out || jsonb_build_array(jsonb_build_object('card_id', split_part(v_key, '|', 1), 'variant', split_part(v_key, '|', 2),
                                                           'qty', (v_e::text)::int));
  end loop;
  if jsonb_array_length(v_out) > coalesce((v_cfg->>'max_lines')::int, 12) then raise exception 'trade_too_many_lines'; end if;
  return v_out;
end $$;

create or replace function public._trade_log(p_trade uuid, p_user uuid, p_event text, p_data jsonb default null) returns void
language sql volatile security definer set search_path = public, extensions as $$
  insert into public.trade_log (trade_id, user_id, event, data) values (p_trade, p_user, p_event, p_data)
$$;

-- Caducan los abiertos vencidos (de todos o de un jugador).
create or replace function public._trade_expire(p_user uuid default null) returns integer
language plpgsql volatile security definer set search_path = public, extensions as $$
declare v_n integer := 0; v_id uuid;
begin
  for v_id in update public.trades t set status = 'expired', decided_at = now()
               where t.status = 'open' and t.expires_at <= now()
                 and (p_user is null or t.from_user = p_user or t.to_user = p_user)
               returning t.id loop
    perform public._trade_log(v_id, null, 'expired');
    v_n := v_n + 1;
  end loop;
  return v_n;
end $$;

-- Mueve qty copias de una variante de una carta (ya comprobadas) de un jugador a otro.
create or replace function public._trade_move(p_from uuid, p_to uuid, p_card text, p_variant text, p_qty integer, p_attrs jsonb)
returns void
language plpgsql volatile security definer set search_path = public, extensions as $$
declare v_f integer := case when p_variant = 'foil' then p_qty else 0 end;
        v_u integer := case when p_variant = 'full' then p_qty else 0 end;
begin
  update public.collections k set count = k.count - p_qty, foils = k.foils - v_f, fullarts = k.fullarts - v_u
   where k.user_id = p_from and k.card_id = p_card and k.count >= p_qty and k.foils >= v_f and k.fullarts >= v_u;
  if not found then raise exception 'trade_card_unavailable'; end if;
  insert into public.collections as k (user_id, card_id, count, foils, fullarts) values (p_to, p_card, p_qty, v_f, v_u)
    on conflict (user_id, card_id) do update
      set count = k.count + excluded.count, foils = k.foils + excluded.foils, fullarts = k.fullarts + excluded.fullarts;
  -- p_attrs: hoy sin uso (ver _trade_copy_attrs)
end $$;

-- Líneas de un trueque como JSON (con nombre, rareza y palo del catálogo para pintarlas sin más consultas).
create or replace function public._trade_items_json(p_trade uuid, p_side text) returns jsonb
language sql stable security definer set search_path = public, extensions as $$
  select coalesce(jsonb_agg(jsonb_build_object('card_id', i.card_id, 'variant', i.variant, 'qty', i.qty, 'copy_id', i.copy_id,
                                               'attrs', i.attrs, 'name', c.name, 'rarity', c.rarity, 'suit', c.suit)
                            order by c.rarity desc nulls last, i.card_id, i.variant), '[]'::jsonb)
    from public.trade_items i left join public.card_catalog c on c.id = i.card_id
   where i.trade_id = p_trade and i.side = p_side
$$;

-- ¿Qué falta para poder hacer el trueque ahora? null si nada. Desde el punto de vista de quien lo mira (p_viewer).
create or replace function public._trade_problem(p_trade uuid) returns text
language plpgsql stable security definer set search_path = public, extensions as $$
declare
  t public.trades%rowtype;
  i record;
begin
  select * into t from public.trades x where x.id = p_trade;
  if not found then return 'trade_not_found'; end if;
  for i in select * from public.trade_items x where x.trade_id = p_trade loop
    if i.side = 'give' and public._trade_tradeable(t.from_user, i.card_id, i.variant) < i.qty then return 'from_lacks_card'; end if;
    if i.side = 'want' and public._trade_tradeable(t.to_user, i.card_id, i.variant) < i.qty then return 'to_lacks_card'; end if;
  end loop;
  if t.give_gold > coalesce((select w.gold from public.wallets w where w.user_id = t.from_user), 0) then return 'from_lacks_gold'; end if;
  if t.want_gold > coalesce((select w.gold from public.wallets w where w.user_id = t.to_user), 0) then return 'to_lacks_gold'; end if;
  return null;
end $$;

create or replace function public._trade_json(p_trade uuid, p_viewer uuid) returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare
  t      public.trades%rowtype;
  v_part uuid;
  v_prob text;
begin
  select * into t from public.trades x where x.id = p_trade;
  if not found then return null; end if;
  v_part := case when t.from_user = p_viewer then t.to_user else t.from_user end;
  if t.status = 'open' then v_prob := public._trade_problem(t.id); end if;
  return jsonb_build_object(
    'id', t.id, 'status', t.status, 'mine', t.from_user = p_viewer, 'from_user', t.from_user, 'to_user', t.to_user,
    'partner', (select jsonb_build_object('id', p.id, 'username', p.username::text, 'display_name', p.display_name,
                                          'avatar_path', p.avatar_path, 'cosmetics', public._cosmetics_json(p.id))
                  from public.profiles p where p.id = v_part),
    'give', public._trade_items_json(t.id, 'give'), 'want', public._trade_items_json(t.id, 'want'),
    'give_gold', t.give_gold, 'want_gold', t.want_gold, 'created_at', t.created_at, 'expires_at', t.expires_at,
    'decided_at', t.decided_at, 'parent_id', t.parent_id, 'fail_reason', t.fail_reason,
    'problem', v_prob,
    'can_accept', t.status = 'open' and t.to_user = p_viewer and t.expires_at > now() and v_prob is null,
    'server_time', now());
end $$;

-- Crea un trueque de p_from a p_to (comprobaciones completas). p_parent: contraoferta de ese trueque.
create or replace function public._trade_create(p_from uuid, p_to uuid, p_give jsonb, p_want jsonb, p_give_gold bigint,
                                                p_want_gold bigint, p_parent uuid) returns uuid
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_cfg  jsonb := public._trade_cfg();
  v_give jsonb;
  v_want jsonb;
  v_gg   bigint := coalesce(p_give_gold, 0);
  v_wg   bigint := coalesce(p_want_gold, 0);
  v_e    jsonb;
  v_id   uuid;
  v_max  bigint := coalesce((v_cfg->>'max_gold')::bigint, 100000);
begin
  if not coalesce((v_cfg->>'enabled')::boolean, true) then raise exception 'trade_disabled'; end if;
  if p_to is null or p_to = p_from then raise exception 'trade_self'; end if;
  perform public._trade_check_user(p_from, false);
  if not exists (select 1 from public.profiles p where p.id = p_to) then raise exception 'trade_not_found'; end if;
  perform public._trade_check_user(p_to, true);
  if exists (select 1 from public.friendships f where f.a = least(p_from, p_to) and f.b = greatest(p_from, p_to) and f.status = 'blocked') then
    raise exception 'trade_blocked';
  end if;
  if v_gg < 0 or v_wg < 0 then raise exception 'invalid_data'; end if;
  if v_gg > v_max or v_wg > v_max then raise exception 'trade_gold_limit'; end if;
  v_give := public._trade_lines(p_give);
  v_want := public._trade_lines(p_want);
  if (jsonb_array_length(v_give) = 0 and v_gg = 0) or (jsonb_array_length(v_want) = 0 and v_wg = 0) then raise exception 'trade_empty'; end if;

  -- límites (los vencidos no cuentan)
  perform public._trade_expire(p_from);
  -- serializa las propuestas de un mismo jugador (límites y reservas exactos aunque lleguen dos a la vez)
  perform 1 from public.wallets w where w.user_id = p_from for update;
  if (select count(*) from public.trades t where t.from_user = p_from and t.status = 'open') >= coalesce((v_cfg->>'max_open')::int, 5) then
    raise exception 'trade_limit_open';
  end if;
  if (select count(*) from public.trades t where t.status = 'open'
        and ((t.from_user = p_from and t.to_user = p_to) or (t.from_user = p_to and t.to_user = p_from))) >= coalesce((v_cfg->>'max_pair')::int, 1) then
    raise exception 'trade_limit_pair';
  end if;
  if (select count(*) from public.trades t where t.from_user = p_from and t.created_at > now() - interval '1 day')
       >= coalesce((v_cfg->>'max_daily')::int, 20) then
    raise exception 'trade_limit_daily';
  end if;

  -- lo que das: libre (lo ya ofrecido en otros trueques abiertos está reservado)
  for v_e in select * from jsonb_array_elements(v_give) loop
    if public._trade_tradeable(p_from, v_e->>'card_id', v_e->>'variant')
       - public._trade_reserved(p_from, v_e->>'card_id', v_e->>'variant', null) < (v_e->>'qty')::int then
      raise exception 'trade_card_unavailable';
    end if;
  end loop;
  if v_gg > 0 and coalesce((select w.gold from public.wallets w where w.user_id = p_from), 0) - public._trade_reserved_gold(p_from, null) < v_gg then
    raise exception 'insufficient_gold';
  end if;
  -- lo que pides: que lo tenga ahora (comerciable)
  for v_e in select * from jsonb_array_elements(v_want) loop
    if public._trade_tradeable(p_to, v_e->>'card_id', v_e->>'variant') < (v_e->>'qty')::int then raise exception 'trade_they_lack'; end if;
  end loop;

  insert into public.trades (from_user, to_user, give_gold, want_gold, parent_id, expires_at)
    values (p_from, p_to, v_gg, v_wg, p_parent, now() + make_interval(hours => coalesce((v_cfg->>'ttl_h')::int, 72)))
    returning id into v_id;
  insert into public.trade_items (trade_id, side, card_id, variant, qty, attrs)
    select v_id, 'give', e->>'card_id', e->>'variant', (e->>'qty')::int, public._trade_copy_attrs(p_from, e->>'card_id', e->>'variant')
      from jsonb_array_elements(v_give) e;
  insert into public.trade_items (trade_id, side, card_id, variant, qty, attrs)
    select v_id, 'want', e->>'card_id', e->>'variant', (e->>'qty')::int, public._trade_copy_attrs(p_to, e->>'card_id', e->>'variant')
      from jsonb_array_elements(v_want) e;
  perform public._trade_log(v_id, p_from, case when p_parent is null then 'created' else 'countered' end,
                            jsonb_build_object('give', v_give, 'want', v_want, 'give_gold', v_gg, 'want_gold', v_wg, 'parent', p_parent));
  return v_id;
end $$;

-- ---------------------------------------------------------------------------------------------
-- RPC
-- ---------------------------------------------------------------------------------------------
-- Colección comerciable de un jugador (o la tuya): solo cartas que se pueden cambiar y cuántas. Nada más.
create or replace function public.trade_collection(user_id uuid default null) returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare
  v_me   uuid := public._uid();
  v_who  uuid := coalesce(trade_collection.user_id, v_me);
  v_bot  boolean;
  v_out  jsonb;
  v_res  jsonb := null;
begin
  select p.is_bot into v_bot from public.profiles p where p.id = v_who;
  if not found then raise exception 'not_found'; end if;
  if v_who <> v_me and exists (select 1 from public.friendships f
                                where f.a = least(v_me, v_who) and f.b = greatest(v_me, v_who) and f.status = 'blocked') then
    raise exception 'not_found';
  end if;
  if v_bot then return jsonb_build_object('user_id', v_who, 'cards', '[]'::jsonb, 'bot', true); end if;
  select coalesce(jsonb_agg(jsonb_build_object('card_id', x.card_id, 'variant', x.variant, 'qty', x.qty,
                                               'attrs', public._trade_copy_attrs(v_who, x.card_id, x.variant))
                            order by x.card_id, x.variant), '[]'::jsonb) into v_out
    from (select k.card_id, v.variant, public._trade_tradeable(v_who, k.card_id, v.variant) as qty
            from public.collections k cross join (values ('normal'), ('foil'), ('full')) v(variant)
           where k.user_id = v_who and k.count > 0) x
   where x.qty > 0;
  if v_who = v_me then
    select coalesce(jsonb_agg(jsonb_build_object('card_id', i.card_id, 'variant', i.variant, 'qty', i.qty)), '[]'::jsonb) into v_res
      from (select i.card_id, i.variant, sum(i.qty)::int as qty
              from public.trades t join public.trade_items i on i.trade_id = t.id and i.side = 'give'
             where t.from_user = v_me and t.status = 'open' and t.expires_at > now()
             group by i.card_id, i.variant) i;
    return jsonb_build_object('user_id', v_who, 'cards', v_out, 'reserved', v_res,
                              'reserved_gold', public._trade_reserved_gold(v_me, null));
  end if;
  return jsonb_build_object('user_id', v_who, 'cards', v_out);
end $$;

create or replace function public.trade_create(to_user uuid, give jsonb default '[]'::jsonb, want jsonb default '[]'::jsonb,
                                               give_gold bigint default 0, want_gold bigint default 0) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare v_me uuid := public._uid(); v_id uuid;
begin
  v_id := public._trade_create(v_me, trade_create.to_user, trade_create.give, trade_create.want,
                               trade_create.give_gold, trade_create.want_gold, null);
  return public._trade_json(v_id, v_me);
end $$;

create or replace function public.trade_counter(trade_id uuid, give jsonb default '[]'::jsonb, want jsonb default '[]'::jsonb,
                                                give_gold bigint default 0, want_gold bigint default 0) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_me uuid := public._uid();
  t    public.trades%rowtype;
  v_id uuid;
begin
  select * into t from public.trades x where x.id = trade_counter.trade_id for update;
  if not found or (t.to_user <> v_me and t.from_user <> v_me) then raise exception 'trade_not_found'; end if;
  if t.to_user <> v_me then raise exception 'trade_not_yours'; end if;
  if t.status <> 'open' then raise exception 'trade_not_open'; end if;
  if t.expires_at <= now() then
    update public.trades x set status = 'expired', decided_at = now() where x.id = t.id;
    perform public._trade_log(t.id, null, 'expired');
    return public._trade_json(t.id, v_me);
  end if;
  -- el original deja de estar abierto (así no cuenta para el límite de la pareja) y nace el nuevo en sentido contrario
  update public.trades x set status = 'countered', decided_at = now() where x.id = t.id;
  v_id := public._trade_create(v_me, t.from_user, trade_counter.give, trade_counter.want,
                               trade_counter.give_gold, trade_counter.want_gold, t.id);
  return public._trade_json(v_id, v_me);
end $$;

create or replace function public.trade_respond(trade_id uuid, accept boolean) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_me uuid := public._uid();
  t    public.trades%rowtype;
  i    record;
begin
  -- el trueque primero: dos aceptaciones a la vez se esperan y la segunda ya no lo ve abierto
  select * into t from public.trades x where x.id = trade_respond.trade_id for update;
  if not found or (t.to_user <> v_me and t.from_user <> v_me) then raise exception 'trade_not_found'; end if;
  if t.to_user <> v_me then raise exception 'trade_not_yours'; end if;
  if t.status <> 'open' then raise exception 'trade_not_open'; end if;
  if t.expires_at <= now() then
    update public.trades x set status = 'expired', decided_at = now() where x.id = t.id;
    perform public._trade_log(t.id, null, 'expired');
    return public._trade_json(t.id, v_me);
  end if;
  if not coalesce(trade_respond.accept, false) then
    update public.trades x set status = 'declined', decided_at = now() where x.id = t.id;
    perform public._trade_log(t.id, v_me, 'declined');
    return public._trade_json(t.id, v_me);
  end if;

  -- aceptar: los dos pueden comerciar todavía (bloqueos, bots) y nadie ha bloqueado a nadie
  perform public._trade_check_user(t.from_user, true);
  perform public._trade_check_user(t.to_user, false);
  if exists (select 1 from public.friendships f where f.a = least(t.from_user, t.to_user) and f.b = greatest(t.from_user, t.to_user)
                and f.status = 'blocked') then
    raise exception 'trade_blocked';
  end if;
  -- filas de los dos bloqueadas en orden de id: carteras y las cartas del trueque
  perform 1 from public.wallets w where w.user_id in (t.from_user, t.to_user) order by w.user_id for update;
  perform 1 from public.collections k
   where k.user_id in (t.from_user, t.to_user)
     and k.card_id in (select x.card_id from public.trade_items x where x.trade_id = t.id)
   order by k.user_id, k.card_id for update;
  -- se vuelve a comprobar TODO con las filas ya bloqueadas
  for i in select * from public.trade_items x where x.trade_id = t.id loop
    if i.side = 'give' and public._trade_tradeable(t.from_user, i.card_id, i.variant) < i.qty then raise exception 'trade_they_lack'; end if;
    if i.side = 'want' and public._trade_tradeable(t.to_user, i.card_id, i.variant) < i.qty then raise exception 'trade_card_unavailable'; end if;
  end loop;
  -- oro (cada _gold_add comprueba el saldo y deja apunte en gold_ledger)
  if t.give_gold > 0 then
    if coalesce((select w.gold from public.wallets w where w.user_id = t.from_user), 0) < t.give_gold then raise exception 'trade_they_lack'; end if;
    perform public._gold_add(t.from_user, -t.give_gold, 'trade', t.id::text);
    perform public._gold_add(t.to_user, t.give_gold, 'trade', t.id::text);
  end if;
  if t.want_gold > 0 then
    perform public._gold_add(t.to_user, -t.want_gold, 'trade', t.id::text);      -- insufficient_gold si no llega
    perform public._gold_add(t.from_user, t.want_gold, 'trade', t.id::text);
  end if;
  -- cartas
  for i in select * from public.trade_items x where x.trade_id = t.id order by x.id loop
    if i.side = 'give' then
      perform public._trade_move(t.from_user, t.to_user, i.card_id, i.variant, i.qty, public._trade_copy_attrs(t.from_user, i.card_id, i.variant));
    else
      perform public._trade_move(t.to_user, t.from_user, i.card_id, i.variant, i.qty, public._trade_copy_attrs(t.to_user, i.card_id, i.variant));
    end if;
  end loop;
  update public.trades x set status = 'accepted', decided_at = now() where x.id = t.id;
  perform public._trade_log(t.id, v_me, 'accepted');
  return public._trade_json(t.id, v_me);
end $$;

create or replace function public.trade_cancel(trade_id uuid) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_me uuid := public._uid();
  t    public.trades%rowtype;
begin
  select * into t from public.trades x where x.id = trade_cancel.trade_id for update;
  if not found or (t.to_user <> v_me and t.from_user <> v_me) then raise exception 'trade_not_found'; end if;
  if t.from_user <> v_me then raise exception 'trade_not_yours'; end if;
  if t.status <> 'open' then raise exception 'trade_not_open'; end if;
  update public.trades x set status = 'cancelled', decided_at = now() where x.id = t.id;
  perform public._trade_log(t.id, v_me, 'cancelled');
  return public._trade_json(t.id, v_me);
end $$;

create or replace function public.trade_get(trade_id uuid) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare v_me uuid := public._uid(); t public.trades%rowtype;
begin
  perform public._trade_expire(v_me);
  select * into t from public.trades x where x.id = trade_get.trade_id;
  if not found or (t.to_user <> v_me and t.from_user <> v_me) then raise exception 'trade_not_found'; end if;
  return public._trade_json(t.id, v_me);
end $$;

create or replace function public.my_trades(scope text default 'open', lim integer default 40) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_me  uuid := public._uid();
  v_lim integer := least(greatest(coalesce(my_trades.lim, 40), 1), 100);
  v_out jsonb;
begin
  perform public._trade_expire(v_me);
  if coalesce(my_trades.scope, 'open') = 'history' then
    select coalesce(jsonb_agg(public._trade_json(x.id, v_me) order by x.at desc), '[]'::jsonb) into v_out
      from (select t.id, coalesce(t.decided_at, t.created_at) as at from public.trades t
             where (t.from_user = v_me or t.to_user = v_me) and t.status <> 'open'
             order by coalesce(t.decided_at, t.created_at) desc limit v_lim) x;
  else
    select coalesce(jsonb_agg(public._trade_json(x.id, v_me) order by x.created_at desc), '[]'::jsonb) into v_out
      from (select t.id, t.created_at from public.trades t
             where (t.from_user = v_me or t.to_user = v_me) and t.status = 'open'
             order by t.created_at desc limit v_lim) x;
  end if;
  return v_out;
end $$;

-- Trueques abiertos que te han propuesto (para el aviso del panel de amigos y del menú).
create or replace function public._trade_incoming_count(p_user uuid) returns integer
language sql stable security definer set search_path = public, extensions as $$
  select count(*)::int from public.trades t where t.to_user = p_user and t.status = 'open' and t.expires_at > now()
$$;

revoke all on function public._trade_cfg(), public._trade_check_user(uuid, boolean), public._trade_copy_attrs(uuid, text, text),
  public._trade_tradeable(uuid, text, text), public._trade_reserved(uuid, text, text, uuid), public._trade_reserved_gold(uuid, uuid),
  public._trade_lines(jsonb), public._trade_log(uuid, uuid, text, jsonb), public._trade_expire(uuid),
  public._trade_move(uuid, uuid, text, text, integer, jsonb), public._trade_items_json(uuid, text), public._trade_problem(uuid),
  public._trade_json(uuid, uuid), public._trade_create(uuid, uuid, jsonb, jsonb, bigint, bigint, uuid),
  public._trade_incoming_count(uuid)
  from public, anon, authenticated;
revoke all on function public.trade_collection(uuid), public.trade_create(uuid, jsonb, jsonb, bigint, bigint),
  public.trade_counter(uuid, jsonb, jsonb, bigint, bigint), public.trade_respond(uuid, boolean), public.trade_cancel(uuid),
  public.trade_get(uuid), public.my_trades(text, integer)
  from public, anon, authenticated;
grant execute on function public.trade_collection(uuid), public.trade_create(uuid, jsonb, jsonb, bigint, bigint),
  public.trade_counter(uuid, jsonb, jsonb, bigint, bigint), public.trade_respond(uuid, boolean), public.trade_cancel(uuid),
  public.trade_get(uuid), public.my_trades(text, integer)
  to authenticated;

-- Mantenimiento: si hay pg_cron, los vencidos caducan solos cada 10 minutos (si no, al consultar).
do $$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.schedule('vesperal-trades-expire', '*/10 * * * *', 'select public._trade_expire(null)');
  end if;
exception when others then null;
end $$;
