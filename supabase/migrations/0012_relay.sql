-- Vesperal Online · 0012 · Modo relevos (relay)
--  * activa `relay` en server_config.modes_enabled (room_start deja de rechazarlo con mode_not_available);
--  * normas propias del modo: round_turns (turnos por silla y ronda, 1-4, por defecto 2) y rotation (auto/fixed/random)
--    además de win, rounds, team_hp y team_names, que ya limpiaba 0004. `_rules_clean` se envuelve sin copiar su cuerpo:
--    la antigua pasa a `_rules_clean_prerelay` y solo cambia lo que toca a `relay`.
-- La partida la lleva la Edge Function `match` con supabase/functions/_shared/relay.ts. El escrow no cambia: cada jugador
-- bloquea `bet` en room_start y, al terminar, match_commit reparte el bote a partes iguales entre los miembros del equipo
-- ganador (empate: devuelve a cada uno lo suyo).

-- 1. Modo activo (añade «relay» sin tocar los demás, también si otros modos ya se activaron en otra migración)
update public.server_config
   set value = value || '"relay"'::jsonb, updated_at = now()
 where key = 'modes_enabled' and not (value ? 'relay');

-- 2. Normas del modo
do $$
begin
  if to_regprocedure('public._rules_clean_prerelay(text,jsonb,integer)') is null then
    alter function public._rules_clean(text, jsonb, integer) rename to _rules_clean_prerelay;
  end if;
end $$;

create or replace function public._rules_clean(p_mode text, p_rules jsonb, p_bet integer) returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare
  o jsonb := public._rules_clean_prerelay(p_mode, p_rules, p_bet);
  r jsonb := case when jsonb_typeof(p_rules) = 'object' then p_rules else '{}'::jsonb end;
begin
  if p_mode = 'relay' then
    o := o || jsonb_build_object(
      'round_turns', public._clamp_int(r, 'round_turns', 2, 1, 4),
      'rotation', public._pick_text(r, 'rotation', array['auto', 'fixed', 'random'], 'auto'));
  end if;
  return o;
end $$;

revoke all on function public._rules_clean(text, jsonb, integer) from public, anon, authenticated;
revoke all on function public._rules_clean_prerelay(text, jsonb, integer) from public, anon, authenticated;
grant execute on function public._rules_clean(text, jsonb, integer), public._rules_clean_prerelay(text, jsonb, integer) to service_role;
