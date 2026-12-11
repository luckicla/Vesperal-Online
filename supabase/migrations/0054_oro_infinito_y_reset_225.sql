-- Vesperal Online · 0054 · Oro infinito del modo depuración (sin regalar oro) + reset del oro de todas las cuentas a 225
--
-- 1) ORO INFINITO. Hasta ahora el modo depuración (10 toques en la gema de Opciones > Perfil) pedía debug_refill_gold(), que
--    SUBÍA el saldo real a 999999 y ahí se quedaba. Ahora el modo es un interruptor del servidor y no toca el saldo:
--      * debug_gold_set(true)   activa: guarda en wallets.debug_prev el saldo de ese momento. Si ya estaba activo no hace nada
--                               (no se pisa el saldo guardado).
--      * debug_gold_set(false)  desactiva: el saldo vuelve a ser el de antes de activar, nunca más (least(saldo, guardado):
--                               si entretanto se perdió oro en un trueque o una apuesta, no se «recupera»). Si no estaba
--                               activo no hace nada.
--    Mientras está activo, _gold_add NO resta las compras (buy_pack, buy_item, buy_bundle) y NO suma el oro de repetidas de
--    los sobres (pack_dupes): si se sumara, el oro «regalado» por las repetidas de sobres gratis se podría pasar a otra cuenta
--    con un trueque o una apuesta. Apuestas, trueques, recompensas, etc. siguen con el saldo real y sus comprobaciones.
--    El cliente solo puede pedir activar o desactivar; el saldo lo calcula siempre el servidor. Quién puede: _is_dev_account
--    (0030/0031: server_config.debug_gold_everyone = true por defecto; para cerrarlo a las cuentas de desarrollo:
--    update server_config set value = 'false' where key = 'debug_gold_everyone').
--    debug_refill_gold() se conserva solo para los clientes antiguos: ahora equivale a activar el infinito y NO sube el saldo.
--    No se toca nada de lo ya comprado ni conseguido (colecciones, inventario, libro de oro anterior).
--
-- 2) RESET A 225, UNA SOLA VEZ. Pone el oro de todas las cuentas en 225 (apunte 'reset_225' en gold_ledger, solo en las que
--    cambian) y baja el tope de oro de import_local_profile a 225 para que un cliente con un oro local viejo no lo suba
--    después. Marca server_config.gold_reset_225: si la migración se vuelve a aplicar no repite nada.
--
-- Todo es idempotente (add column if not exists, create or replace, marca de una sola vez).

alter table public.wallets add column if not exists debug_prev bigint;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'wallets_debug_prev_check' and conrelid = 'public.wallets'::regclass) then
    alter table public.wallets add constraint wallets_debug_prev_check check (debug_prev is null or debug_prev >= 0);
  end if;
end $$;

-- Suma (o resta) oro de forma atómica y lo anota en el libro. Falla si quedara en negativo.
-- Nuevo (0054): con el modo infinito activo, las compras no restan y las repetidas de sobre no suman (saldo intacto).
create or replace function public._gold_add(p_user uuid, p_delta bigint, p_reason text, p_ref text default null)
returns bigint
language plpgsql volatile security definer set search_path = public, extensions as $$
declare v_new bigint; v_prev bigint; v_gold bigint;
begin
  if (p_delta < 0 and p_reason in ('buy_pack', 'buy_item', 'buy_bundle')) or (p_delta > 0 and p_reason = 'pack_dupes') then
    -- se bloquea el monedero: una compra a la vez que activar/desactivar queda ordenada antes o después, nunca a medias
    select w.gold, w.debug_prev into v_gold, v_prev from public.wallets w where w.user_id = p_user for update;
    if found and v_prev is not null then
      insert into public.gold_ledger (user_id, delta, balance, reason, ref)
      values (p_user, 0, v_gold, 'debug_free:' || p_reason, p_ref);
      return v_gold;
    end if;
  end if;
  update public.wallets set gold = gold + p_delta
   where user_id = p_user and gold + p_delta >= 0
   returning gold into v_new;
  if not found then
    if exists (select 1 from public.wallets where user_id = p_user) then raise exception 'insufficient_gold'; end if;
    raise exception 'wallet_missing';
  end if;
  if p_delta <> 0 then
    insert into public.gold_ledger (user_id, delta, balance, reason, ref) values (p_user, p_delta, v_new, p_reason, p_ref);
  end if;
  return v_new;
end $$;
revoke all on function public._gold_add(uuid, bigint, text, text) from public, anon, authenticated;

-- debug_gold_set(enabled) → {active, gold, changed} · Errores: not_authenticated, not_allowed, wallet_missing
create or replace function public.debug_gold_set(enabled boolean) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_uid  uuid := public._uid();
  v_gold bigint;
  v_prev bigint;
begin
  if v_uid is null then raise exception 'not_authenticated'; end if;
  if enabled is null then raise exception 'invalid_data'; end if;
  -- desactivar siempre se permite a quien lo tenga activo (aunque ya no sea cuenta de desarrollo); activar, solo a las permitidas
  if enabled and not public._is_dev_account(v_uid) then raise exception 'not_allowed'; end if;
  select w.gold, w.debug_prev into v_gold, v_prev from public.wallets w where w.user_id = v_uid for update;
  if not found then raise exception 'wallet_missing'; end if;
  if enabled then
    if v_prev is not null then
      return jsonb_build_object('active', true, 'gold', v_gold, 'changed', false);
    end if;
    update public.wallets set debug_prev = v_gold where user_id = v_uid;
    insert into public.gold_ledger (user_id, delta, balance, reason) values (v_uid, 0, v_gold, 'debug_on');
    return jsonb_build_object('active', true, 'gold', v_gold, 'changed', true);
  end if;
  if v_prev is null then
    return jsonb_build_object('active', false, 'gold', v_gold, 'changed', false);
  end if;
  update public.wallets set debug_prev = null where user_id = v_uid;
  if v_gold > v_prev then
    -- nunca más que antes de activar
    v_gold := public._gold_add(v_uid, v_prev - v_gold, 'debug_restore', null);
  else
    insert into public.gold_ledger (user_id, delta, balance, reason) values (v_uid, 0, v_gold, 'debug_off');
  end if;
  return jsonb_build_object('active', false, 'gold', v_gold, 'changed', true);
end $$;

revoke all on function public.debug_gold_set(boolean) from public, anon, authenticated;
grant execute on function public.debug_gold_set(boolean) to authenticated;

-- Clientes antiguos: antes subía el saldo a 999999. Ahora solo activa el infinito (no cambia el saldo).
create or replace function public.debug_refill_gold() returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare r jsonb;
begin
  r := public.debug_gold_set(true);
  return jsonb_build_object('gold', r->'gold', 'refilled', false, 'active', true);
end $$;

revoke all on function public.debug_refill_gold() from public, anon, authenticated;
grant execute on function public.debug_refill_gold() to authenticated;

-- Reset del oro de todas las cuentas a 225: una sola vez (marca gold_reset_225 en server_config).
do $$
declare v_n integer;
begin
  insert into public.server_config (key, value) values ('gold_reset_225', 'true') on conflict (key) do nothing;
  get diagnostics v_n = row_count;
  if v_n = 0 then return; end if;   -- ya aplicado
  with o as (select user_id, gold from public.wallets where gold <> 225 for update),
       u as (update public.wallets w set gold = 225, debug_prev = null from o where w.user_id = o.user_id returning w.user_id, o.gold as old_gold)
  insert into public.gold_ledger (user_id, delta, balance, reason, ref)
  select user_id, 225 - old_gold, 225, 'reset_225', null from u;
  -- el tope de oro de import_local_profile baja a 225: un oro local viejo no se sube después del reset
  update public.server_config set value = jsonb_set(value, '{gold}', '225'::jsonb), updated_at = now()
   where key = 'import_caps' and (value->>'gold')::bigint > 225;
end $$;
