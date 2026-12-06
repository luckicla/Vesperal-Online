-- Vesperal Online · 0019 · Modo cooperativo (expedición conjunta de 2 a 4 jugadores).
-- 1) Activa `coop` en server_config.modes_enabled (añade, no reemplaza: otros modos activan el suyo igual).
-- 2) Topes del oro de las expediciones cooperativas (server_config.coop_caps).
-- 3) Al terminar una partida `coop`, el servidor paga a cada jugador el oro calculado por el motor
--    (state.result.rewards.<user_id>.gold), con tope por partida y por día. Es un trigger sobre `matches`: el motor
--    Lua no toca la base de datos y match_commit no cambia.

update public.server_config
   set value = value || '"coop"'::jsonb
 where key = 'modes_enabled' and not (value ? 'coop');

insert into public.server_config (key, value) values
  ('coop_caps', '{"gold_per_match": 1200, "gold_per_day": 3000}')
on conflict (key) do nothing;

create or replace function public._coop_rewards() returns trigger
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_caps    jsonb := public._cfg('coop_caps');
  v_cap_m   bigint := coalesce((v_caps->>'gold_per_match')::bigint, 1200);
  v_cap_d   bigint := coalesce((v_caps->>'gold_per_day')::bigint, 3000);
  v_r       record;
  v_user    uuid;
  v_gold    bigint;
  v_today   bigint;
begin
  if new.mode <> 'coop' or not new.finished or old.finished then return new; end if;
  for v_r in select e.key as uid, e.value as val
               from jsonb_each(coalesce(new.state->'result'->'rewards', '{}'::jsonb)) e loop
    begin
      v_user := v_r.uid::uuid;
    exception when others then continue;      -- clave que no es un uuid: se ignora
    end;
    if jsonb_typeof(v_r.val->'gold') is distinct from 'number' then continue; end if;
    -- solo a quien está en la sala y tiene monedero
    if not public._is_room_member(new.room_id, v_user) then continue; end if;
    if not exists (select 1 from public.wallets w where w.user_id = v_user) then continue; end if;
    v_gold := least(greatest((v_r.val->>'gold')::bigint, 0), v_cap_m);
    select coalesce(sum(g.delta), 0) into v_today
      from public.gold_ledger g
     where g.user_id = v_user and g.reason = 'coop_reward'
       and g.at >= (date_trunc('day', now() at time zone 'utc') at time zone 'utc');
    v_gold := least(v_gold, greatest(0, v_cap_d - v_today));
    if v_gold > 0 then
      perform public._gold_add(v_user, v_gold, 'coop_reward', new.id::text);
    end if;
  end loop;
  return new;
end $$;

revoke all on function public._coop_rewards() from public, anon, authenticated;

drop trigger if exists matches_coop_rewards on public.matches;
create trigger matches_coop_rewards
  after update of finished on public.matches
  for each row
  when (new.finished and not old.finished and new.mode = 'coop')
  execute function public._coop_rewards();
