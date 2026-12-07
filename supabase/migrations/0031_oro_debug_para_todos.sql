-- 0031 · Oro de depuración para todos.
-- Decisión de diseño: el modo depuración del juego (10 toques en la gema de Opciones > Perfil) rellena el oro de CUALQUIER
-- cuenta, no solo las de desarrollo. Se controla con server_config.debug_gold_everyone (true por defecto). Para volver a
-- limitarlo a las cuentas de dev_usernames / dev_user_ids (0030):
--   update server_config set value = 'false' where key = 'debug_gold_everyone';

insert into public.server_config (key, value) values ('debug_gold_everyone', 'true')
on conflict (key) do update set value = excluded.value;

create or replace function public._is_dev_account(p_user uuid) returns boolean
language sql stable security definer set search_path = public, extensions as $$
  select p_user is not null and (
    coalesce(public._cfg('debug_gold_everyone'), 'false'::jsonb) = 'true'::jsonb
    or exists (select 1 from jsonb_array_elements_text(coalesce(public._cfg('dev_user_ids'), '[]'::jsonb)) i
             where i = p_user::text)
    or exists (select 1 from public.profiles p
                join jsonb_array_elements_text(coalesce(public._cfg('dev_usernames'), '[]'::jsonb)) n
                  on lower(n) = lower(p.username::text)
               where p.id = p_user)
  )
$$;

revoke all on function public._is_dev_account(uuid) from public, anon, authenticated;
