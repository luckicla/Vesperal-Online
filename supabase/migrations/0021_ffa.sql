-- Vesperal Online · 0021 · Modo «todos contra todos» (FFA, 3-8 jugadores)
--  * activa `ffa` en server_config.modes_enabled (room_start y queue lo dejan empezar);
--  * normas propias del modo en _rules_clean: guard_pct, bounty, target y sudden_round (la versión final reúne relevos y FFA);
--  * reparto del bote por puesto y por bajas (escrow_settle): el motor guarda en matches.state.payout_user los puntos
--    básicos (sobre 10000) de cada jugador; el resto del redondeo va al primero. Las partidas abandonadas siguen
--    devolviendo las apuestas (sin ganadores, como antes);
--  * estadísticas online del modo en stats_online.data->'ffa' (partidas, victorias, bajas, podios).
-- El juego de FFA (game/logic/ffa.lua) se ejecuta en la Edge Function `match` (supabase/functions/_shared/ffa.ts).

-- 1) modo activo
update public.server_config
   set value = value || '"ffa"'::jsonb
 where key = 'modes_enabled' and jsonb_typeof(value) = 'array' and not (value ? 'ffa');

-- 2) normas del modo. `_rules_clean` queda con TODAS las normas propias de los modos (relevos de 0020 y FFA):
--    envuelve la original de 0004, que 0020 conservó como `_rules_clean_prerelay`, sin volver a renombrar.
create or replace function public._rules_clean(p_mode text, p_rules jsonb, p_bet integer) returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare
  o jsonb := public._rules_clean_prerelay(p_mode, p_rules, p_bet);
  r jsonb := case when jsonb_typeof(p_rules) = 'object' then p_rules else '{}'::jsonb end;
begin
  if p_mode = 'relay' then
    -- relevos (0020): turnos por silla y ronda (1-4) y tipo de rotación
    o := o || jsonb_build_object(
      'round_turns', public._clamp_int(r, 'round_turns', 2, 1, 4),
      'rotation', public._pick_text(r, 'rotation', array['auto', 'fixed', 'random'], 'auto'));
  elsif p_mode = 'ffa' then
    -- guard_pct: % de la vida máxima que te pueden quitar entre dos turnos tuyos (20-100; 100 = sin protección)
    -- bounty: el que elimina cura y roba cartas; target: `free` (eliges rival cada vez) o `ring` (siempre el siguiente)
    -- sudden_round: ronda desde la que baja la vida de todos (4-30); sin valor, el motor la elige según jugadores
    o := o || jsonb_build_object(
      'guard_pct', public._clamp_int(r, 'guard_pct', 40, 20, 100),
      'bounty', public._pick_bool(r, 'bounty', true),
      'target', public._pick_text(r, 'target', array['free', 'ring'], 'free'));
    if jsonb_typeof(r->'sudden_round') = 'number' then
      o := o || jsonb_build_object('sudden_round', public._clamp_int(r, 'sudden_round', 8, 4, 30));
    end if;
  end if;
  return o;
end $$;
revoke all on function public._rules_clean(text, jsonb, integer) from public, anon, authenticated;
grant execute on function public._rules_clean(text, jsonb, integer) to service_role;

-- 3) reparto del bote (solo servicio, como antes). Sin ganadores = se devuelve lo apostado.
create or replace function public.escrow_settle(p_room uuid, p_winners uuid[]) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_rows  record;
  v_pot   bigint := 0;
  v_n     integer := coalesce(array_length(p_winners, 1), 0);
  v_share bigint;
  v_rest  bigint;
  i       integer;
  v_out   jsonb := '{}'::jsonb;
  v_members uuid[] := '{}';
  v_state jsonb;
  v_pay   jsonb;
  v_bp    bigint;
  v_paid  bigint := 0;
begin
  -- FFA terminado con clasificación: el motor deja state.payout_user (user_id -> puntos básicos sobre 10000)
  if v_n > 0 then
    select m.state into v_state from public.matches m join public.rooms r on r.id = m.room_id
     where m.room_id = p_room and r.mode = 'ffa' and m.finished order by m.created_at desc limit 1;
    if v_state is not null and jsonb_typeof(v_state->'payout_user') = 'object' and jsonb_typeof(v_state->'ranking') = 'array' then
      v_pay := v_state->'payout_user';
      -- estadísticas del modo
      update public.stats_online s set data = jsonb_set(coalesce(s.data, '{}'::jsonb), '{ffa}', jsonb_build_object(
          'games',   coalesce((s.data->'ffa'->>'games')::int, 0) + 1,
          'wins',    coalesce((s.data->'ffa'->>'wins')::int, 0) + case when x.place = 1 then 1 else 0 end,
          'kills',   coalesce((s.data->'ffa'->>'kills')::int, 0) + x.kills,
          'podiums', coalesce((s.data->'ffa'->>'podiums')::int, 0) + case when x.place <= 3 then 1 else 0 end), true)
        from (select (e->>'user_id')::uuid as user_id, (e->>'place')::int as place, coalesce((e->>'kills')::int, 0) as kills
                from jsonb_array_elements(v_state->'ranking') e) x
       where s.user_id = x.user_id;
    end if;
  end if;
  -- se borran las filas primero: llamarla dos veces no paga dos veces
  for v_rows in delete from public.escrow e where e.room_id = p_room returning e.user_id, e.amount loop
    v_pot := v_pot + v_rows.amount;
    v_members := v_members || v_rows.user_id;
    if v_n = 0 then
      perform public._gold_add(v_rows.user_id, v_rows.amount, 'bet_refund', p_room::text);
      v_out := v_out || jsonb_build_object(v_rows.user_id::text, v_rows.amount);
    end if;
  end loop;
  if v_n = 0 or v_pot = 0 then return jsonb_build_object('pot', v_pot, 'payout', v_out); end if;
  if v_pay is not null then
    -- por puesto y por bajas: cada uno cobra floor(bote x puntos / 10000); el resto, al primero
    for i in 1..coalesce(array_length(v_members, 1), 0) loop
      v_bp := coalesce((v_pay->>(v_members[i]::text))::bigint, 0);
      v_share := (v_pot * v_bp) / 10000;
      v_paid := v_paid + v_share;
      if v_share > 0 then v_out := v_out || jsonb_build_object(v_members[i]::text, v_share); end if;
    end loop;
    v_rest := v_pot - v_paid;
    if v_rest > 0 then
      v_out := v_out || jsonb_build_object(p_winners[1]::text, coalesce((v_out->>(p_winners[1]::text))::bigint, 0) + v_rest);
    end if;
    for v_rows in select k as user_id, v::bigint as amount from jsonb_each_text(v_out) t(k, v) loop
      perform public._gold_add(v_rows.user_id::uuid, v_rows.amount, 'bet_win', p_room::text);
    end loop;
    return jsonb_build_object('pot', v_pot, 'payout', v_out);
  end if;
  v_share := v_pot / v_n;
  v_rest  := v_pot - v_share * v_n;
  for i in 1..v_n loop
    perform public._gold_add(p_winners[i], v_share + case when i = 1 then v_rest else 0 end, 'bet_win', p_room::text);
    v_out := v_out || jsonb_build_object(p_winners[i]::text, v_share + case when i = 1 then v_rest else 0 end);
  end loop;
  return jsonb_build_object('pot', v_pot, 'payout', v_out);
end $$;
