-- Vesperal Online · 0042 · El rival automático llega antes cuando hay poca gente
--
-- Hasta ahora (0027) el bot llegaba tras `bots.after_s` = 25 s fijos, y con el servidor casi vacío esa espera se hacía
-- eterna para nada: no iba a aparecer nadie. Ahora la espera depende de cuánta gente hay:
--
--   carga  = w_online · (en el menú online) + w_lobby · (en una sala) + w_match · (en una partida)        [presencia reciente]
--          + w_queue_same · (otros en la MISMA cola) + w_queue_other · (otros en la otra cola)
--   espera = min_s + (max_s - min_s) · min(1, carga / full_load) ^ curve
--
-- Con los valores por defecto (min_s 7, max_s 24, full_load 30, curve 0,75):
--   * sola en el servidor ............................. 7 s
--   * 3 personas por el menú .......................... ~10 s
--   * alguien más en tu cola (fuera de tu rango) ...... ~13 s
--   * 10 en el menú y 4 jugando ....................... ~16 s
--   * 30 de carga o más (mucha gente) ................. 24 s
-- Cuenta solo la presencia de Vesperal Online (online / lobby / match) de los últimos `presence_ttl_s` segundos, nunca a
-- quien espera ni a la cuenta del bot (su presencia «en partida» es fija). La cola misma pesa mucho más que el menú: si
-- hay otra persona esperando, merece la pena darle algo más de margen para que se crucen.
--
-- Configuración: server_config 'bots'.wait = {enabled, min_s, max_s, full_load, curve, w_online, w_lobby, w_match,
-- w_queue_same, w_queue_other}. Con wait.enabled = false (o sin `wait`) se vuelve al tiempo fijo `after_s`.
-- Ejemplo: update server_config set value = jsonb_set(value, '{wait,min_s}', '5') where key = 'bots';
-- El cliente no cambia: la cola solo enseña el tiempo que llevas esperando (el bot no se anuncia).

insert into public.server_config (key, value) values ('bots', '{}'::jsonb) on conflict (key) do nothing;
update public.server_config
   set value = value || jsonb_build_object('wait',
         jsonb_build_object('enabled', true, 'min_s', 7, 'max_s', 24, 'full_load', 30, 'curve', 0.75,
                            'w_online', 1, 'w_lobby', 0.5, 'w_match', 0.6, 'w_queue_same', 8, 'w_queue_other', 3)
         || coalesce(value->'wait', '{}'::jsonb)),
       updated_at = now()
 where key = 'bots';

-- las consultas de carga miran la presencia reciente
create index if not exists presence_updated_idx on public.presence (updated_at);

-- Carga del servidor vista desde quien espera (para la espera del bot): suma ponderada de la gente conectada y en cola.
create or replace function public._bot_load(p_user uuid, p_mode text) returns numeric
language plpgsql stable security definer set search_path = public, extensions as $$
declare
  v_w    jsonb := coalesce(public._cfg('bots')->'wait', '{}'::jsonb);
  v_ttl  integer := coalesce((public._cfg('presence_ttl_s'))::text::int, 45);
  v_qto  integer := coalesce((public._cfg('queue')->>'timeout_s')::int, 300);
  v_on   numeric; v_lob numeric; v_mat numeric; v_qs numeric; v_qo numeric;
begin
  select count(*) filter (where p."where" = 'online'),
         count(*) filter (where p."where" = 'lobby'),
         count(*) filter (where p."where" = 'match')
    into v_on, v_lob, v_mat
    from public.presence p
    join public.profiles pr on pr.id = p.user_id
   where p.user_id <> p_user and not pr.is_bot
     and p.updated_at > now() - make_interval(secs => v_ttl)
     and p.updated_at <= now() + interval '1 minute'           -- (presencias «fijas» con fecha futura: fuera)
     and p."where" in ('online', 'lobby', 'match')
     -- quien está en una cola se cuenta abajo, con su propio peso
     and not exists (select 1 from public.match_queue q where q.user_id = p.user_id and q.matched_room is null);
  select count(*) filter (where q.mode = p_mode), count(*) filter (where q.mode <> p_mode)
    into v_qs, v_qo
    from public.match_queue q
   where q.user_id <> p_user and q.matched_room is null
     and q.joined_at > now() - make_interval(secs => v_qto);
  return coalesce((v_w->>'w_online')::numeric, 1) * v_on
       + coalesce((v_w->>'w_lobby')::numeric, 0.5) * v_lob
       + coalesce((v_w->>'w_match')::numeric, 0.6) * v_mat
       + coalesce((v_w->>'w_queue_same')::numeric, 8) * v_qs
       + coalesce((v_w->>'w_queue_other')::numeric, 3) * v_qo;
end $$;

-- Segundos que p_user debe llevar en la cola de p_mode antes de que llegue un bot.
create or replace function public._bot_wait_s(p_user uuid, p_mode text) returns numeric
language plpgsql stable security definer set search_path = public, extensions as $$
declare
  v_b    jsonb := coalesce(public._cfg('bots'), '{}'::jsonb);
  v_w    jsonb := v_b->'wait';
  v_min  numeric; v_max numeric; v_full numeric; v_curve numeric; v_k numeric;
begin
  if v_w is null or jsonb_typeof(v_w) <> 'object' or not coalesce((v_w->>'enabled')::boolean, true) then
    return coalesce((v_b->>'after_s')::numeric, 25);
  end if;
  v_min := greatest(0, coalesce((v_w->>'min_s')::numeric, 7));
  v_max := greatest(v_min, coalesce((v_w->>'max_s')::numeric, 24));
  v_full := greatest(0.001, coalesce((v_w->>'full_load')::numeric, 30));
  v_curve := greatest(0.05, coalesce((v_w->>'curve')::numeric, 0.75));
  v_k := least(1, greatest(0, public._bot_load(p_user, p_mode) / v_full));
  return round(v_min + (v_max - v_min) * power(v_k, v_curve), 1);
end $$;

-- _queue_try_match (0027) con la espera adaptativa: primero se busca una persona; si no hay y ya se esperó
-- _bot_wait_s(jugador, modo) segundos, un bot. Misma firma; solo cambia la condición del bot.
create or replace function public._queue_try_match(p_user uuid) returns void
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_cfg   jsonb := public._cfg('queue');
  v_bots  jsonb := coalesce(public._cfg('bots'), '{}'::jsonb);
  v_me    public.match_queue%rowtype;
  v_opp   public.match_queue%rowtype;
  v_wme   numeric;
  v_rules jsonb;
  v_room  uuid;
  v_match uuid;
  v_host  uuid;
  v_guest uuid;
  v_spec_h jsonb;
  v_spec_g jsonb;
begin
  select * into v_me from public.match_queue q where q.user_id = p_user for update;
  if not found or v_me.matched_room is not null then return; end if;
  v_wme := least((v_cfg->>'window_max')::numeric,
                 (v_cfg->>'window_base')::numeric + (v_cfg->>'window_per_sec')::numeric * extract(epoch from (now() - v_me.joined_at)));
  select * into v_opp from public.match_queue q
   where q.mode = v_me.mode and q.user_id <> p_user and q.matched_room is null
     and abs(q.rating - v_me.rating) <= greatest(v_wme,
           least((v_cfg->>'window_max')::numeric,
                 (v_cfg->>'window_base')::numeric + (v_cfg->>'window_per_sec')::numeric * extract(epoch from (now() - q.joined_at))))
   order by abs(q.rating - v_me.rating), q.joined_at
   limit 1 for update skip locked;
  if not found then
    -- nadie en la cola con quien emparejar: tras la espera adaptativa (_bot_wait_s), un bot
    if coalesce((v_bots->>'enabled')::boolean, false)
       and coalesce(v_bots->'modes', '[]'::jsonb) ? v_me.mode
       and extract(epoch from (now() - v_me.joined_at)) >= public._bot_wait_s(p_user, v_me.mode) then
      perform public._queue_match_bot(p_user);
    end if;
    return;
  end if;

  -- anfitrión = quien lleva más tiempo esperando
  if v_opp.joined_at < v_me.joined_at then v_host := v_opp.user_id; v_guest := v_me.user_id;
  else v_host := v_me.user_id; v_guest := v_opp.user_id; end if;
  v_rules := public._rules_clean(v_me.mode, '{}'::jsonb, 0);
  begin
    v_spec_h := public._member_spec(v_host, v_rules) || jsonb_build_object('seat', 1, 'team', 1);
    v_spec_g := public._member_spec(v_guest, v_rules) || jsonb_build_object('seat', 2, 'team', 2);
  exception when others then
    -- el mazo de alguno dejó de valer: sale de la cola (el otro sigue esperando)
    if p_user = v_host then
      delete from public.match_queue q where q.user_id = v_guest;
    else
      delete from public.match_queue q where q.user_id = v_host;
    end if;
    return;
  end;
  insert into public.rooms (code, mode, host, rules, bet, status, max_players)
    values (public._gen_room_code(), v_me.mode, v_host, v_rules, 0, 'playing', 2) returning id into v_room;
  insert into public.room_members (room_id, user_id, team, seat, ready)
    values (v_room, v_host, 1, 1, true), (v_room, v_guest, 2, 2, true);
  insert into public.matches (room_id, mode, state, version)
    values (v_room, v_me.mode, jsonb_build_object('init', false, 'rules', v_rules, 'specs', jsonb_build_array(v_spec_h, v_spec_g)), 0)
    returning id into v_match;
  update public.match_queue q set matched_room = v_room, matched_match = v_match where q.user_id in (v_host, v_guest);
  insert into public.presence as p (user_id, "where", room_id, updated_at)
    select u, 'match', v_room, now() from unnest(array[v_host, v_guest]) u
    on conflict (user_id) do update set "where" = 'match', room_id = v_room, updated_at = now();
end $$;

revoke all on function public._bot_load(uuid, text), public._bot_wait_s(uuid, text), public._queue_try_match(uuid)
  from public, anon, authenticated;
