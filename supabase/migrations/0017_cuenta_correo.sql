-- Vesperal Online · 0017 · Añadir (o cambiar) el correo de una cuenta con nombre de usuario
--
-- Supabase Auth no deja usar `PUT /auth/v1/user {email}` en cuentas con correo interno: el cambio de correo valida y
-- trata de escribir también al correo actual (<nombre>@u.vesperal.invalid) y responde 400 «Email address ... is invalid».
-- Por eso el cambio va por esta RPC, que pide la contraseña (así una sesión robada no puede cambiar el correo y recuperar
-- la cuenta) y deja el nuevo correo como correo de acceso de Auth, listo para recuperar la contraseña.
-- El correo no se verifica (mailer_autoconfirm); el nombre sigue sirviendo para entrar (login_email).
--
-- set_account_email(email, password) → {ok: true, email} | {ok: false, reason: 'invalid_credentials' | 'locked'}
-- (los fallos de contraseña se devuelven, no se lanzan: una excepción deshace el contador de intentos)
-- Errores: not_authenticated, invalid_email, email_taken

create or replace function public.set_account_email(email text, password text) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions, auth as $$
declare
  v_uid   uuid := public._uid();
  v_e     text := lower(btrim(coalesce(set_account_email.email, '')));
  v_pw    text := coalesce(set_account_email.password, '');
  v_key   text := 'u:' || v_uid::text;
  v_fails integer;
  v_hash  text;
begin
  if char_length(v_e) > 254 or v_e !~ '^[^[:space:]@]{1,64}@[^[:space:]@]+\.[^[:space:]@]{2,}$'
     or public._internal_local(v_e) is not null then
    raise exception 'invalid_email';
  end if;
  delete from public.login_throttle t where t.since < now() - interval '15 minutes';
  select t.fails into v_fails from public.login_throttle t where t.name = v_key;
  if coalesce(v_fails, 0) >= 8 then return jsonb_build_object('ok', false, 'reason', 'locked'); end if;
  select nullif(u.encrypted_password, '') into v_hash from auth.users u where u.id = v_uid;
  if char_length(v_pw) > 128 or v_hash is null or crypt(v_pw, v_hash) <> v_hash then
    insert into public.login_throttle (name, fails) values (v_key, 1)
      on conflict on constraint login_throttle_pkey do update set fails = public.login_throttle.fails + 1;
    return jsonb_build_object('ok', false, 'reason', 'invalid_credentials');
  end if;
  delete from public.login_throttle t where t.name = v_key;
  if exists (select 1 from auth.users u where lower(u.email) = v_e and u.id <> v_uid) then
    raise exception 'email_taken';
  end if;
  update auth.users u set email = v_e, email_confirmed_at = coalesce(u.email_confirmed_at, now()), updated_at = now()
   where u.id = v_uid;
  update auth.identities i set identity_data = coalesce(i.identity_data, '{}'::jsonb) || jsonb_build_object('email', v_e), updated_at = now()
   where i.user_id = v_uid and i.provider = 'email';
  return jsonb_build_object('ok', true, 'email', v_e);
end $$;

revoke all on function public.set_account_email(text, text) from public, anon, authenticated;
grant execute on function public.set_account_email(text, text) to authenticated;
