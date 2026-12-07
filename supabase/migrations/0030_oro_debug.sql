-- Vesperal Online · 0030 · Oro de depuración solo para cuentas de desarrollo
--
-- En el juego, el modo depuración (10 toques en la gema de Opciones > Perfil) pone el oro local a 999999. En Vesperal Online el oro
-- lo guarda el servidor (wallets.gold), así que eso no servía para comprar. Ahora el servidor reconoce las cuentas de desarrollo y
-- SOLO a ellas les deja rellenar el oro con debug_refill_gold(). Cualquier otra cuenta recibe 'not_allowed' y su oro no cambia.
--
-- Cuentas de desarrollo (server_config, que los clientes no pueden leer ni escribir: ver 0001):
--   dev_usernames: nombres de usuario (en minúsculas). Cómodo, pero sigue al nombre: si la cuenta cambia de nombre deja de ser de
--                  desarrollo, y quien coja después ese nombre lo sería. Las cuentas con correo interno no pueden cambiar de nombre
--                  (username_fixed, 0016); las de correo real sí, así que si se cambia de nombre hay que quitarlo de aquí.
--   dev_user_ids:  ids (uuid) de auth.users. Más seguro (no cambia nunca): es lo recomendable para producción.
-- Se cambian a mano con la clave de servicio, p. ej.:
--   update server_config set value = value || '"otra_cuenta"'::jsonb where key = 'dev_usernames';
--
-- debug_refill_gold() → {gold, refilled} · Errores: not_authenticated, not_allowed, wallet_missing
--   Si el oro está por debajo de 999999 lo sube a 999999 con _gold_add (queda en gold_ledger con reason 'debug_refill', así se
--   puede ver y deshacer). Si ya está en 999999 o más no lo toca (refilled = false).

insert into public.server_config (key, value) values
  ('dev_usernames', '["luckicla"]'),
  ('dev_user_ids', '[]')
on conflict (key) do nothing;

-- ¿Es una cuenta de desarrollo? (privada: solo la usan las funciones del servidor)
create or replace function public._is_dev_account(p_user uuid) returns boolean
language sql stable security definer set search_path = public, extensions as $$
  select p_user is not null and (
    exists (select 1 from jsonb_array_elements_text(coalesce(public._cfg('dev_user_ids'), '[]'::jsonb)) i
             where i = p_user::text)
    or exists (select 1 from public.profiles p
                join jsonb_array_elements_text(coalesce(public._cfg('dev_usernames'), '[]'::jsonb)) n
                  on lower(n) = lower(p.username::text)
               where p.id = p_user)
  )
$$;

create or replace function public.debug_refill_gold() returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_uid  uuid := public._uid();
  v_top  constant bigint := 999999;
  v_gold bigint;
begin
  if not public._is_dev_account(v_uid) then raise exception 'not_allowed'; end if;
  -- bloquea el monedero para que dos llamadas a la vez no sumen dos veces
  select w.gold into v_gold from public.wallets w where w.user_id = v_uid for update;
  if not found then raise exception 'wallet_missing'; end if;
  if v_gold >= v_top then
    return jsonb_build_object('gold', v_gold, 'refilled', false);
  end if;
  v_gold := public._gold_add(v_uid, v_top - v_gold, 'debug_refill', null);
  return jsonb_build_object('gold', v_gold, 'refilled', true);
end $$;

revoke all on function public._is_dev_account(uuid) from public, anon, authenticated;
revoke all on function public.debug_refill_gold() from public, anon, authenticated;
grant execute on function public.debug_refill_gold() to authenticated;
