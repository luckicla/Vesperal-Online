-- 0047 · La colección de tu ordenador cuenta en tu cuenta.
-- Decisión de diseño: Vesperal no es competitivo con dinero real; se prefiere que nadie pierda cartas a protegerse de trampas.
-- * push_collection(cards): el cliente manda lo que tiene ([{card_id, count, foils, fullarts}]) y el servidor sube cada fila a
--   lo que diga el cliente si es mayor (nunca baja nada). Sin topes de rareza (la importación de 0006 dejaba fuera las
--   legendarias de más y por eso faltaban cartas en el online). Máx. 99 por carta.
-- * Topes de expediciones del juego normal mucho más altos (casi nunca recortan).
create or replace function public.push_collection(cards jsonb) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_me uuid := public._uid();
  v_n  integer := 0;
begin
  if v_me is null then raise exception 'no_session'; end if;
  if cards is null or jsonb_typeof(cards) <> 'array' then raise exception 'invalid_data'; end if;
  if jsonb_array_length(cards) > 2000 then raise exception 'data_too_large'; end if;
  with rows as (
    select c.id,
           least(case when (e->>'count') ~ '^[0-9]{1,6}$' then (e->>'count')::int else 0 end, 99) as n,
           least(case when (e->>'foils') ~ '^[0-9]{1,6}$' then (e->>'foils')::int else 0 end, 99) as f,
           least(case when (e->>'fullarts') ~ '^[0-9]{1,6}$' then (e->>'fullarts')::int else 0 end, 99) as fa
      from jsonb_array_elements(cards) e
      join public.card_catalog c on jsonb_typeof(e) = 'object' and c.id = e->>'card_id' and c.collectible
  ), up as (
    insert into public.collections as k (user_id, card_id, count, foils, fullarts)
      select v_me, r.id, r.n, least(r.f, r.n), least(r.fa, r.n) from rows r where r.n > 0
      on conflict (user_id, card_id) do update
        set count = greatest(k.count, excluded.count), foils = greatest(k.foils, excluded.foils),
            fullarts = greatest(k.fullarts, excluded.fullarts)
        where excluded.count > k.count or excluded.foils > k.foils or excluded.fullarts > k.fullarts
      returning 1
  )
  select count(*) into v_n from up;
  return jsonb_build_object('updated', v_n);
end $$;
revoke all on function public.push_collection(jsonb) from public, anon;
grant execute on function public.push_collection(jsonb) to authenticated;

update public.server_config
   set value = '{"gold_per_run": 5000, "cards_per_run": 60, "high_rarity_per_run": 60, "gold_per_day": 100000, "cards_per_day": 2000, "runs_per_day": 500}'::jsonb
 where key = 'offline_caps';
