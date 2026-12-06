-- Vesperal Online · 0016 · Cuenta con nombre de usuario y contraseña (el correo es opcional)
--
-- Supabase Auth necesita un correo, así que la cuenta usa un correo INTERNO derivado del nombre:
--   <nombre en minúsculas>@u.vesperal.invalid   (dominio .invalid: nunca se puede enviar nada)
-- El cliente lo calcula; el servidor lo valida: el alta con un correo interno reclama el nombre en `profiles`
-- en el mismo alta (trigger handle_new_user) y falla limpio si es inválido, reservado o está ocupado.
-- Si la cuenta añade luego un correo real (auth update user), el nombre sigue sirviendo para entrar (login_email).
--
-- Errores: invalid_username, username_reserved, username_taken, username_fixed, invalid_email
-- Requiere (auth-config.sh): mailer_autoconfirm = true (los correos internos no se pueden confirmar).

insert into public.server_config (key, value) values
  ('internal_email_domain', '"u.vesperal.invalid"')
on conflict (key) do nothing;

-- Nombres reservados (se comparan sin '_' ni '-': a_d_m_i_n también cae).
update public.server_config set value = '["admin", "administrator", "administrador", "root", "system", "sistema", "vesperal", "moderator", "moderador", "mod", "staff", "support", "soporte", "null", "undefined", "anonymous", "anonimo", "server", "servidor", "owner", "gm", "dev"]'::jsonb,
       updated_at = now()
 where key = 'reserved_usernames';

-- Formato del nombre: 3-16, a-z 0-9 _ - (con al menos una letra o cifra). Siempre en minúsculas.
alter table public.profiles drop constraint if exists profiles_username_format;
alter table public.profiles add constraint profiles_username_format
  check (username::text ~ '^[a-z0-9_-]{3,16}$' and username::text ~ '[a-z0-9]');

create or replace function public._internal_domain() returns text
language sql stable security definer set search_path = public, extensions as $$
  select lower(coalesce(public._cfg('internal_email_domain') #>> '{}', 'u.vesperal.invalid'))
$$;

-- Parte local del correo si es interno (null si no lo es).
create or replace function public._internal_local(p_email text) returns text
language sql stable security definer set search_path = public, extensions as $$
  select case when right(lower(coalesce(p_email, '')), length(public._internal_domain()) + 1) = '@' || public._internal_domain()
              then left(lower(p_email), length(p_email) - length(public._internal_domain()) - 1) end
$$;

-- Comprobación del nombre (ya en minúsculas): null si vale, o el código de error.
create or replace function public._username_error(p_name text) returns text
language sql stable security definer set search_path = public, extensions as $$
  select case
    when p_name is null or p_name !~ '^[a-z0-9_-]{3,16}$' or p_name !~ '[a-z0-9]' then 'invalid_username'
    when p_name ~ '^u_[0-9a-f]{8}$'
      or regexp_replace(p_name, '[_-]', '', 'g') in (select jsonb_array_elements_text(public._cfg('reserved_usernames')))
      then 'username_reserved'
  end
$$;

-- ---------------------------------------------------------------------------------------------
-- Alta de cuenta (sustituye a la de 0001): con correo interno el nombre se reclama aquí mismo.
-- ---------------------------------------------------------------------------------------------
create or replace function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = public, extensions as $$
declare
  v_name   text;
  v_disp   text;
  v_local  text := public._internal_local(new.email);
  v_err    text;
  v_try    int := 0;
  v_gold   bigint := coalesce((public._cfg('starter_gold'))::text::bigint, 150);
  v_gift   jsonb := coalesce(public._cfg('starter_gift'), '{}'::jsonb);
  v_mazo   jsonb := coalesce(public._cfg('starter_mazo'), '[]'::jsonb);
  v_start  int   := coalesce((public._cfg('elo')->>'start')::int, 1000);
begin
  if v_local is not null then
    -- cuenta con nombre: el nombre sale del correo interno; si no vale o está ocupado, el alta falla entera
    v_name := v_local;
    v_err := public._username_error(v_name);
    if v_err is not null then raise exception '%', v_err; end if;
    if exists (select 1 from public.profiles where username = v_name) then raise exception 'username_taken'; end if;
    -- el nombre se muestra como lo escribió la persona (mayúsculas incluidas) si coincide con el del correo
    v_disp := case when lower(coalesce(new.raw_user_meta_data->>'username', '')) = v_name
                   then new.raw_user_meta_data->>'username' else v_name end;
    begin
      insert into public.profiles (id, username, display_name) values (new.id, v_name, v_disp);
    exception when unique_violation then
      raise exception 'username_taken';
    end;
  else
    -- cuenta con correo real: nombre pedido en user_metadata.username (opcional) o uno provisional u_xxxxxxxx
    v_name := lower(coalesce(new.raw_user_meta_data->>'username', ''));
    if public._username_error(v_name) is not null
       or exists (select 1 from public.profiles where username = v_name) then
      v_name := null;
    end if;
    loop
      if v_name is null then
        v_name := 'u_' || substr(encode(gen_random_bytes(4), 'hex'), 1, 8);
      end if;
      begin
        insert into public.profiles (id, username, display_name) values (new.id, v_name, v_name);
        exit;
      exception when unique_violation then
        v_try := v_try + 1;
        v_name := null;
        if v_try > 8 then raise; end if;
      end;
    end loop;
  end if;

  insert into public.wallets (user_id, gold) values (new.id, v_gold);
  if v_gold > 0 then
    insert into public.gold_ledger (user_id, delta, balance, reason) values (new.id, v_gold, v_gold, 'signup');
  end if;
  insert into public.collections (user_id, card_id, count)
    select new.id, k, v::int from jsonb_each_text(v_gift) as t(k, v);
  insert into public.inventory (user_id, decks, cosmetics) values (
    new.id,
    jsonb_build_object('decks', jsonb_build_object('starter', true),
                       'pokerDecks', jsonb_build_object('clasica', true),
                       'mazo', v_mazo, 'deck', 'starter', 'poker', 'clasica'),
    jsonb_build_object('owned', jsonb_build_object('frame', '{}'::jsonb, 'title', '{}'::jsonb,
                                                   'card_back', '{}'::jsonb, 'emblem', '{}'::jsonb),
                       'equipped', '{}'::jsonb));
  insert into public.settings (user_id, data) values (new.id, '{}'::jsonb);
  insert into public.stats_online (user_id, rating) values (new.id, v_start);
  insert into public.presence (user_id, "where") values (new.id, 'offline');
  return new;
end $$;
revoke all on function public.handle_new_user() from public, anon, authenticated;

-- Nadie puede ponerse a mano un correo interno que no sea el de su propio nombre
-- (evitaría que otra persona se registrara con ese nombre, o suplantaría el acceso por nombre).
create or replace function public.guard_internal_email() returns trigger
language plpgsql security definer set search_path = public, extensions as $$
declare v_local text := public._internal_local(new.email);
begin
  if v_local is not null and new.email is distinct from old.email
     and v_local is distinct from (select p.username::text from public.profiles p where p.id = new.id) then
    raise exception 'invalid_email';
  end if;
  return new;
end $$;
revoke all on function public.guard_internal_email() from public, anon, authenticated;
drop trigger if exists guard_internal_email on auth.users;
create trigger guard_internal_email
  before update of email on auth.users
  for each row execute function public.guard_internal_email();

-- ---------------------------------------------------------------------------------------------
-- username_available(name): comprobación en vivo antes de registrar (sin sesión).
-- Solo dice si se puede usar; no distingue «ocupado» de «reservado» ni devuelve ningún dato de nadie.
-- → {available: bool, reason: null | 'invalid' | 'unavailable'}
-- ---------------------------------------------------------------------------------------------
create or replace function public.username_available(name text) returns jsonb
language plpgsql stable security definer set search_path = public, extensions, auth as $$
declare
  v text := lower(btrim(coalesce(username_available.name, '')));
  e text := public._username_error(v);
begin
  if e = 'invalid_username' then return jsonb_build_object('available', false, 'reason', 'invalid'); end if;
  if e is not null
     or exists (select 1 from public.profiles p where p.username = v)
     or exists (select 1 from auth.users u where lower(u.email) = v || '@' || public._internal_domain()) then
    return jsonb_build_object('available', false, 'reason', 'unavailable');
  end if;
  return jsonb_build_object('available', true, 'reason', null);
end $$;

-- ---------------------------------------------------------------------------------------------
-- login_email(name, password): para entrar por nombre cuando el correo de la cuenta ya no es el interno
-- (añadió un correo real o cambió de nombre). Devuelve el correo SOLO si la contraseña es correcta; el inicio de
-- sesión real lo sigue haciendo Supabase Auth con ese correo. Respuesta igual para nombre inexistente y para
-- contraseña errónea. Bloqueo de 15 min tras 8 fallos seguidos por nombre (cuenten o no con cuenta).
-- → {ok: true, email} | {ok: false, reason: null | 'locked'}
-- ---------------------------------------------------------------------------------------------
create table if not exists public.login_throttle (
  name  text primary key,
  fails integer not null default 0,
  since timestamptz not null default now()
);
create index if not exists login_throttle_since on public.login_throttle (since);
alter table public.login_throttle enable row level security;
revoke all on public.login_throttle from anon, authenticated;

create or replace function public.login_email(name text, password text) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions, auth as $$
declare
  v_name  text := lower(btrim(coalesce(login_email.name, '')));
  v_pw    text := coalesce(login_email.password, '');
  v_fails integer;
  v_email text;
  v_hash  text;
  v_ok    boolean;
  -- hash bcrypt de relleno: se hace siempre el mismo trabajo exista o no el nombre
  c_dummy constant text := '$2a$10$HSSU5agIjzK8XvE4bSBH1uXftPZgZf6sqHEbialtCy3oVHh53x4tO';
begin
  if v_name = '' or char_length(v_name) > 16 or char_length(v_pw) > 128 then
    return jsonb_build_object('ok', false, 'reason', null);
  end if;
  delete from public.login_throttle t where t.since < now() - interval '15 minutes';
  select t.fails into v_fails from public.login_throttle t where t.name = v_name;
  if coalesce(v_fails, 0) >= 8 then
    return jsonb_build_object('ok', false, 'reason', 'locked');
  end if;
  select u.email, nullif(u.encrypted_password, '') into v_email, v_hash
    from public.profiles p join auth.users u on u.id = p.id
   where p.username = v_name;
  v_ok := v_email is not null and v_hash is not null and crypt(v_pw, v_hash) = v_hash;
  if v_hash is null then perform crypt(v_pw, c_dummy); end if;
  if v_ok then
    delete from public.login_throttle t where t.name = v_name;
    return jsonb_build_object('ok', true, 'email', v_email);
  end if;
  insert into public.login_throttle (name, fails) values (v_name, 1)
    on conflict on constraint login_throttle_pkey do update set fails = public.login_throttle.fails + 1;
  return jsonb_build_object('ok', false, 'reason', null);
end $$;

-- ---------------------------------------------------------------------------------------------
-- claim_username (sustituye a la de 0002): mismo formato (ahora con '-'), y las cuentas que aún usan el correo
-- interno no pueden cambiar de nombre (el correo interno lo lleva dentro; al añadir un correo real ya pueden).
-- ---------------------------------------------------------------------------------------------
create or replace function public.claim_username(name text) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions, auth as $$
declare
  v_uid  uuid := public._uid();
  v_new  text := lower(btrim(coalesce(claim_username.name, '')));
  v_cur  public.profiles%rowtype;
  v_err  text;
begin
  v_err := public._username_error(v_new);
  if v_err = 'invalid_username' then raise exception 'invalid_username'; end if;
  if v_err is not null then raise exception 'username_reserved'; end if;
  select * into v_cur from public.profiles p where p.id = v_uid for update;
  if not found then raise exception 'not_found'; end if;
  if v_cur.username::text = v_new then
    return jsonb_build_object('id', v_uid, 'username', v_cur.username::text);
  end if;
  if exists (select 1 from auth.users u where u.id = v_uid and public._internal_local(u.email) is not null) then
    raise exception 'username_fixed';
  end if;
  if v_cur.username::text !~ '^u_[0-9a-f]{8}$' and v_cur.username_changed_at is not null
     and v_cur.username_changed_at > now() - interval '7 days' then
    raise exception 'username_cooldown';
  end if;
  begin
    update public.profiles p
       set username = v_new,
           username_changed_at = now(),
           display_name = case when p.display_name is null or p.display_name = p.username::text then v_new else p.display_name end
     where p.id = v_uid;
  exception when unique_violation then
    raise exception 'username_taken';
  end;
  return jsonb_build_object('id', v_uid, 'username', v_new);
end $$;

revoke all on function public._internal_domain(), public._internal_local(text), public._username_error(text)
  from public, anon, authenticated;
revoke all on function public.username_available(text), public.login_email(text, text) from public, anon, authenticated;
grant execute on function public.username_available(text), public.login_email(text, text) to anon, authenticated;
revoke all on function public.claim_username(text) from public, anon, authenticated;
grant execute on function public.claim_username(text) to authenticated;
