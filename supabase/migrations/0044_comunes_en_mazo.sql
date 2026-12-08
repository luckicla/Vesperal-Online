-- 0044 · Las cartas comunes de serie cuentan como tuyas en los mazos online.
-- El juego da todas las comunes de serie a todo el mundo desde el principio (logic/run.lua R.owned: rareza 1 y sin
-- colección especial), pero el servidor solo contaba las copias de collections: un mazo con comunes que nunca te
-- habían salido en un sobre daba «Tu mazo no es válido para esta partida». Ahora cada común de serie vale como 3 copias.
create or replace function public._mazo_copies_allowed(p_user uuid, p_card text) returns integer
language sql stable security definer set search_path = public, extensions as $$
  select least(3, greatest(
           coalesce((select k.count from public.collections k where k.user_id = p_user and k.card_id = p_card), 0),
           case when c.rarity = 1 and c.set_id is null then 3 else 0 end))
    from public.card_catalog c where c.id = p_card and c.collectible
$$;
revoke all on function public._mazo_copies_allowed(uuid, text) from public, anon, authenticated;

create or replace function public._check_room_mazo(p_user uuid, p_cards jsonb, p_maxr integer) returns void
language plpgsql stable security definer set search_path = public, extensions as $$
declare v_bad integer;
begin
  if p_cards is null or jsonb_typeof(p_cards) <> 'array' or jsonb_array_length(p_cards) not between 10 and 17 then
    raise exception 'deck_invalid';
  end if;
  if exists (select 1 from jsonb_array_elements(p_cards) e where jsonb_typeof(e) <> 'string') then raise exception 'deck_invalid'; end if;
  select count(*) into v_bad from (
    select x.id, count(*) as n from jsonb_array_elements_text(p_cards) as x(id) group by x.id) t
   where t.n > coalesce(public._mazo_copies_allowed(p_user, t.id), 0);
  if v_bad > 0 then raise exception 'deck_invalid'; end if;
  select count(*) into v_bad
    from jsonb_array_elements_text(p_cards) as x(id)
    join public.card_catalog c on c.id = x.id
   where c.rarity > coalesce(p_maxr, 4);
  if v_bad > 0 then raise exception 'deck_rarity'; end if;
end $$;
revoke all on function public._check_room_mazo(uuid, jsonb, integer) from public, anon, authenticated;

create or replace function public._validate_mazo(p_user uuid, p_mazo jsonb) returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare v_bad integer;
begin
  if jsonb_typeof(p_mazo) <> 'array' or jsonb_array_length(p_mazo) > 17 then raise exception 'invalid_deck'; end if;
  if exists (select 1 from jsonb_array_elements(p_mazo) e where jsonb_typeof(e) <> 'string') then raise exception 'invalid_deck'; end if;
  select count(*) into v_bad from (
    select x.id, count(*) as n from jsonb_array_elements_text(p_mazo) as x(id) group by x.id) t
   where t.n > coalesce(public._mazo_copies_allowed(p_user, t.id), 0);
  if v_bad > 0 then raise exception 'invalid_deck'; end if;
  return p_mazo;
end $$;
revoke all on function public._validate_mazo(uuid, jsonb) from public, anon, authenticated;
