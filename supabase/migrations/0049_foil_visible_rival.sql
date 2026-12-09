-- 0049 · Los acabados de tus cartas (foil con su estilo y full art) los ve tambien tu rival / tus companeros.
-- Hasta ahora el servidor no mandaba nada de eso y el cliente dibujaba las cartas ajenas siempre «normales».
--   * _cos_of(user): {card_id: {"foil": estilo, "full": true}} con lo que ese jugador TIENE de verdad (collections.foils /
--     fullarts y, para el estilo, el mas raro de sus foil_copies, que es el que el cliente muestra por defecto). Sale de la base,
--     nunca del cliente, asi que no se puede inventar un foil (el estilo es siempre un id de foil_styles).
--   * _member_spec(user, rules, loadout) añade ese mapa a la spec como `cos` (campo opcional: los motores viejos lo ignoran
--     y los nuevos lo exponen en las vistas). El resto de la funcion es la de 0037 sin cambios.
create or replace function public._cos_of(p_user uuid) returns jsonb
language sql stable security definer set search_path = public, extensions as $$
  select coalesce(jsonb_object_agg(t.card_id, t.v), '{}'::jsonb)
    from (
      select c.card_id,
             (case when s.style is not null then jsonb_build_object('foil', s.style)
                   when c.foils > 0 then jsonb_build_object('foil', 'foil') else '{}'::jsonb end)
             || (case when c.fullarts > 0 then jsonb_build_object('full', true) else '{}'::jsonb end) as v
        from public.collections c
        left join lateral (
          select f.style from public.foil_copies f join public.foil_styles fs on fs.id = f.style
           where f.user_id = c.user_id and f.card_id = c.card_id
           order by fs.rank desc limit 1) s on true
       where c.user_id = p_user and (c.foils > 0 or c.fullarts > 0)
       order by c.card_id
       limit 300
    ) t
$$;
revoke all on function public._cos_of(uuid) from public, anon, authenticated;

create or replace function public._member_spec(p_user uuid, p_rules jsonb, p_loadout jsonb) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_row     public.inventory%rowtype;
  v_inv     jsonb;
  v_on      jsonb;
  v_lo      jsonb := case when jsonb_typeof(p_loadout) = 'object' then p_loadout else '{}'::jsonb end;
  v_rule    text := coalesce(p_rules->>'deck_rule', 'own');
  v_maxr    integer := coalesce((p_rules->>'max_rarity')::int, 4);
  v_mazo    jsonb;
  v_deck    text;
  v_poker   text;
  v_pk_rule text := coalesce(p_rules->>'poker_deck', 'own');
  v_spec    jsonb;
  v_cos     jsonb;
begin
  select * into v_row from public.inventory i where i.user_id = p_user;
  if not found then raise exception 'deck_invalid'; end if;
  v_inv := v_row.decks;
  v_on  := public._online_decks(v_row);
  if v_rule = 'draft' then raise exception 'deck_rule_not_supported'; end if;
  if v_rule = 'random' then
    v_mazo := public._random_mazo(v_maxr);
  else
    if jsonb_typeof(v_lo->'mazo') = 'array' then v_mazo := v_lo->'mazo';
    else v_mazo := coalesce(v_on->'mazo', '[]'::jsonb); end if;
    perform public._check_room_mazo(p_user, v_mazo, v_maxr);
  end if;
  v_deck := coalesce(v_on->>'deck', 'starter');
  if v_deck <> 'starter' and not coalesce((v_inv->'decks'->>v_deck)::boolean, false) then v_deck := 'starter'; end if;
  if v_pk_rule = 'own' then
    v_poker := coalesce(case when jsonb_typeof(v_lo->'poker') = 'string' then v_lo->>'poker' end, v_on->>'poker', 'clasica');
    if not public._owns_poker(p_user, v_poker) then v_poker := 'clasica'; end if;
  else
    v_poker := v_pk_rule;
  end if;
  v_spec := jsonb_build_object('user_id', p_user, 'deck', v_deck, 'poker', v_poker, 'mazo', v_mazo);
  v_cos := public._cos_of(p_user);
  if v_cos <> '{}'::jsonb then v_spec := v_spec || jsonb_build_object('cos', v_cos); end if;
  if p_rules ? 'hp' then v_spec := v_spec || jsonb_build_object('hp', (p_rules->>'hp')::int); end if;
  return v_spec;
end $$;
