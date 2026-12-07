-- Vesperal Online · 0029 · Relevos por reloj
--  * norma nueva del modo `relay`: rotate_seconds = segundos entre relevos. Cada `rotate_seconds` el servidor (Edge Function
--    `match`, _shared/relay_engine.ts) gira a TODOS a la vez, aunque estén a mitad de turno: nadie espera a nadie.
--    0 = el relevo clásico (giro cuando todas las mesas cumplen `round_turns`). Por defecto 25; si no es 0 se recorta a 15-90.
--  * `_rules_clean` se envuelve sin copiar su cuerpo (como 0020): la de 0021 (relevos + FFA) pasa a
--    `_rules_clean_prereloj` y esta solo añade rotate_seconds a `relay`.
-- Compatibilidad: las partidas ya empezadas guardan sus normas en matches.state y no tienen `rot_s`: siguen con el
-- relevo clásico hasta el final. Las salas previas que ya existían reciben rotate_seconds = 25 la próxima vez que se
-- limpien sus normas (room_update_rules); si empiezan sin tocarlas, el motor usa también 25 (norma ausente = 25).

do $$
begin
  if to_regprocedure('public._rules_clean_prereloj(text,jsonb,integer)') is null then
    alter function public._rules_clean(text, jsonb, integer) rename to _rules_clean_prereloj;
  end if;
end $$;

create or replace function public._rules_clean(p_mode text, p_rules jsonb, p_bet integer) returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare
  o jsonb := public._rules_clean_prereloj(p_mode, p_rules, p_bet);
  r jsonb := case when jsonb_typeof(p_rules) = 'object' then p_rules else '{}'::jsonb end;
  v integer;
begin
  if p_mode = 'relay' then
    v := public._clamp_int(r, 'rotate_seconds', 25, 0, 90);
    if v > 0 and v < 15 then v := 15; end if;
    o := o || jsonb_build_object('rotate_seconds', v);
  end if;
  return o;
end $$;

revoke all on function public._rules_clean(text, jsonb, integer) from public, anon, authenticated;
revoke all on function public._rules_clean_prereloj(text, jsonb, integer) from public, anon, authenticated;
grant execute on function public._rules_clean(text, jsonb, integer), public._rules_clean_prereloj(text, jsonb, integer) to service_role;
