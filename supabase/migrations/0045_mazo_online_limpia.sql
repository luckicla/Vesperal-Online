-- 0045 · save_online_decks ya no rechaza el mazo entero por una carta: guarda las que valen y devuelve en `dropped` las
-- que ha quitado (no las tienes, o más copias de las que tienes). Antes un solo fallo tiraba todo el guardado, el cliente lo
-- perdía en silencio y al reiniciar volvía el mazo viejo (3 cartas), y la sala decía que tenías 2 o 3 cartas.
create or replace function public._clean_mazo(p_user uuid, p_mazo jsonb) returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare
  v_keep jsonb := '[]'::jsonb;
  v_drop jsonb := '[]'::jsonb;
  v_used jsonb := '{}'::jsonb;
  v_id   text;
  v_n    integer;
  e      jsonb;
begin
  if p_mazo is null or jsonb_typeof(p_mazo) <> 'array' then raise exception 'invalid_deck'; end if;
  for e in select * from jsonb_array_elements(p_mazo) loop
    if jsonb_typeof(e) <> 'string' then continue; end if;
    v_id := e #>> '{}';
    v_n := coalesce((v_used->>v_id)::int, 0) + 1;
    if jsonb_array_length(v_keep) < 17 and v_n <= coalesce(public._mazo_copies_allowed(p_user, v_id), 0) then
      v_keep := v_keep || to_jsonb(v_id);
      v_used := jsonb_set(v_used, array[v_id], to_jsonb(v_n), true);
    else
      v_drop := v_drop || to_jsonb(v_id);
    end if;
  end loop;
  return jsonb_build_object('mazo', v_keep, 'dropped', v_drop);
end $$;
revoke all on function public._clean_mazo(uuid, jsonb) from public, anon, authenticated;

create or replace function public.save_online_decks(decks jsonb) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_me    uuid := public._uid();
  v_in    jsonb := save_online_decks.decks;
  v_inv   public.inventory%rowtype;
  v_new   jsonb;
  v_sel   text;
  v_clean jsonb;
  v_drop  jsonb := '[]'::jsonb;
begin
  if v_in is null or jsonb_typeof(v_in) <> 'object' then raise exception 'invalid_data'; end if;
  if octet_length(v_in::text) > 32768 then raise exception 'data_too_large'; end if;
  select * into v_inv from public.inventory i where i.user_id = v_me for update;
  if not found then raise exception 'not_found'; end if;
  v_new := public._online_decks(v_inv);
  if v_in ? 'mazo' then
    v_clean := public._clean_mazo(v_me, v_in->'mazo');
    v_new := jsonb_set(v_new, '{mazo}', v_clean->'mazo', true);
    v_drop := v_clean->'dropped';
  end if;
  if v_in ? 'deck' then
    v_sel := v_in->>'deck';
    if jsonb_typeof(v_in->'deck') <> 'string' or (v_sel <> 'starter' and not coalesce((v_inv.decks->'decks'->>v_sel)::boolean, false)) then
      raise exception 'not_owned';
    end if;
    v_new := jsonb_set(v_new, '{deck}', to_jsonb(v_sel), true);
  end if;
  if v_in ? 'poker' then
    v_sel := v_in->>'poker';
    if jsonb_typeof(v_in->'poker') <> 'string' or (v_sel <> 'clasica' and not coalesce((v_inv.decks->'pokerDecks'->>v_sel)::boolean, false)) then
      raise exception 'not_owned';
    end if;
    v_new := jsonb_set(v_new, '{poker}', to_jsonb(v_sel), true);
  end if;
  update public.inventory i set online_decks = v_new where i.user_id = v_me;
  return v_new || jsonb_build_object('dropped', v_drop);
end $$;
revoke all on function public.save_online_decks(jsonb) from public, anon, authenticated;
grant execute on function public.save_online_decks(jsonb) to authenticated;
