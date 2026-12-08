-- 0041 · Los trueques conservan el estilo de cada foil.
-- Antes _trade_move (0038) cambiaba solo los contadores de collections: el disparador de 0040 quitaba a quien da su foil
-- de estilo más común y sorteaba uno nuevo para quien recibe. Ahora se mueven las filas de foil_copies de verdad: si la
-- línea del trueque indica estilo (attrs.style) se mueve esa copia; si no, la de estilo más común (lo mismo que antes
-- perdía quien daba). Como las filas ya cuadran con los contadores, el disparador no sortea ni borra nada.
create or replace function public._trade_move(p_from uuid, p_to uuid, p_card text, p_variant text, p_qty integer, p_attrs jsonb)
returns void
language plpgsql volatile security definer set search_path = public, extensions as $$
declare v_f integer := case when p_variant = 'foil' then p_qty else 0 end;
        v_u integer := case when p_variant = 'full' then p_qty else 0 end;
        v_style text := nullif(p_attrs ->> 'style', '');
        v_moved integer;
begin
  if v_f > 0 then
    with pick as (
      select f.id from public.foil_copies f join public.foil_styles s on s.id = f.style
       where f.user_id = p_from and f.card_id = p_card
       order by (v_style is not null and f.style = v_style) desc, s.rank, f.id desc
       limit v_f
       for update of f
    )
    update public.foil_copies f set user_id = p_to, obtained_at = now() from pick where f.id = pick.id;
    get diagnostics v_moved = row_count;
    if v_moved < v_f then raise exception 'trade_card_unavailable'; end if;
  end if;
  update public.collections k set count = k.count - p_qty, foils = k.foils - v_f, fullarts = k.fullarts - v_u
   where k.user_id = p_from and k.card_id = p_card and k.count >= p_qty and k.foils >= v_f and k.fullarts >= v_u;
  if not found then raise exception 'trade_card_unavailable'; end if;
  insert into public.collections as k (user_id, card_id, count, foils, fullarts) values (p_to, p_card, p_qty, v_f, v_u)
    on conflict (user_id, card_id) do update
      set count = k.count + excluded.count, foils = k.foils + excluded.foils, fullarts = k.fullarts + excluded.fullarts;
end $$;
revoke all on function public._trade_move(uuid, uuid, text, text, integer, jsonb) from public, anon, authenticated;
