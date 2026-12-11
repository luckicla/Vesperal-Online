-- Vesperal Online · 0052 · Cartas nuevas (120), regla de foils por sobre, cartas «solo offline» y BlackCard (Jester)
--
--   * card_catalog: columnas `offline_only` (cartas que solo existen en Vesperal offline: fichas, Bote... `offlineOnly=true`
--     en game/data/cards.lua) y `black` (BlackCard, `black=true`: el Jester, rareza 3, sin nombre de rareza). Las 120 cartas nuevas
--     del juego: s1_101..s1_133, s2_101..s2_134, s3_101..s3_134, s4_201..s4_218 y s4_jester. Filas generadas con
--       texlua scripts/gen-catalog.lua <game/> catalog
--     y filtradas a esos ids (el resto del catálogo ya está en 0005/0036/0050/0051 y no cambia). 16 llevan offline_only
--     (s1_113, s1_114, s1_121, s1_131, s2_112..s2_115, s2_129, s3_105, s3_107, s3_122, s3_126, s4_210, s4_212, s4_216).
--     Las fichas (t_hormiga, t_hidra) no son cartas coleccionables y no entran en el catálogo.
--   * buy_pack (0040) con la regla de foils del cliente (game/scenes/bazaar.lua, rollPack): foil POR SOBRE y no por carta.
--     `data->>'foil'` es la probabilidad de que el sobre traiga foil (3 % por defecto; 30 % arcanos y prismático); si trae,
--     15 % de que sean 2 (máximo 2); el sobre de foils (`all_foil`) trae todo foil. Las BlackCard tienen sorteo aparte:
--     solo en sobres con guarantee >= 2 o sin comunes posibles (odds[0] = 0), ~1/400 por carta, foil 1/20 de esas, y nunca
--     entran en el sorteo normal ni en el sobre prismático (`special`). Las offline_only no salen NUNCA en un sobre online.
--     Los sobres arcano y prismático del servidor pasan de 0.03 / 0.5 a 0.30 (solo si siguen con el valor de serie).
--   * Online no se usan las offline_only: _mazo_copies_allowed (0044) devuelve 0 para ellas, así que no valen en ningún mazo
--     online (save_online_decks / _clean_mazo las quita y las lista en `dropped`, _validate_mazo y _check_room_mazo las rechazan,
--     las comunes de serie de 0044 tampoco las cuentan), _random_mazo (0004) no las elige, y no se pueden cambiar
--     (_trade_tradeable las da por no comerciables y _trade_lines lanza trade_not_tradeable). Quien ya las tiene en su
--     colección (se sincroniza desde el juego normal) las conserva: solo es el uso online lo que se bloquea.
-- Las reglas de las cartas no van aquí: la Edge Function `match` copia las reglas Lua del juego (scripts/sync-lua.sh).
-- Se puede repetir: `add column if not exists`, `on conflict (id) do update` y `create or replace`.

alter table public.card_catalog add column if not exists offline_only boolean not null default false;
alter table public.card_catalog add column if not exists black boolean not null default false;

insert into public.card_catalog (id, name, type, suit, rarity, set_id, cost, is_foil, is_full, collectible, offline_only, black) values
  ('s1_101', 'Rata de la arena', 'unit', 1, 1, null, 1, false, false, true, false, false),
  ('s1_102', 'Gladiadora novata', 'unit', 1, 1, null, 2, false, false, true, false, false),
  ('s1_103', 'Carnicero del foso', 'unit', 1, 2, null, 3, false, false, true, false, false),
  ('s1_104', 'Bestia del coliseo', 'unit', 1, 2, null, 4, false, false, true, false, false),
  ('s1_105', 'Verdugo carmesí', 'unit', 1, 3, null, 5, false, false, true, false, false),
  ('s1_106', 'Herrera aprendiz', 'unit', 1, 1, null, 1, false, false, true, false, false),
  ('s1_107', 'Escudero forjado', 'unit', 1, 1, null, 2, false, false, true, false, false),
  ('s1_108', 'Campeón del yunque', 'unit', 1, 3, null, 3, false, false, true, false, false),
  ('s1_109', 'Dragón de chatarra', 'unit', 1, 4, null, 10, false, false, true, false, false),
  ('s1_110', 'Titán del foso', 'unit', 1, 3, null, 9, false, false, true, false, false),
  ('s1_111', 'Crupier de brasas', 'unit', 1, 1, null, 2, false, false, true, false, false),
  ('s1_112', 'Jugador de dados', 'unit', 1, 2, null, 3, false, false, true, false, false),
  ('s1_113', 'Ruletista loco', 'unit', 1, 2, null, 4, false, false, true, true, false),
  ('s1_114', 'Señor del all-in', 'unit', 1, 3, null, 7, false, false, true, true, false),
  ('s1_115', 'Hermandad de la arena', 'unit', 1, 2, null, 5, false, false, true, false, false),
  ('s1_116', 'Tirada caliente', 'spell', 1, 2, null, 1, false, false, true, false, false),
  ('s1_117', 'Doble o nada', 'spell', 1, 3, null, 2, false, false, true, false, false),
  ('s1_118', 'Sed de sangre', 'spell', 1, 1, null, 2, false, false, true, false, false),
  ('s1_119', 'Forja exprés', 'spell', 1, 1, null, 1, false, false, true, false, false),
  ('s1_120', 'Baño de sangre', 'spell', 1, 3, null, 6, false, false, true, false, false),
  ('s1_121', 'Ficha ardiente', 'spell', 1, 1, null, 0, false, false, true, true, false),
  ('s1_122', 'Hacha melladora', 'equip', 1, 1, null, 2, false, false, true, false, false),
  ('s1_123', 'Yelmo de toro', 'equip', 1, 2, null, 3, false, false, true, false, false),
  ('s1_124', 'Grebas del yunque', 'equip', 1, 1, null, 1, false, false, true, false, false),
  ('s1_125', 'Martillo del coloso', 'equip', 1, 3, null, 5, false, false, true, false, false),
  ('s1_126', 'Dados trucados', 'equip', 1, 2, null, 2, false, false, true, false, false),
  ('s1_127', 'Pozo del coliseo', 'artifact', 1, 2, null, 3, false, false, true, false, false),
  ('s1_128', 'Fragua sin fin', 'artifact', 1, 3, null, 4, false, false, true, false, false),
  ('s1_129', 'Mesa de dados', 'artifact', 1, 1, null, 2, false, false, true, false, false),
  ('s1_130', 'Aprendiz de verdugo', 'reinforce', 1, 1, null, 1, false, false, true, false, false),
  ('s1_131', 'Guardaespaldas del casino', 'reinforce', 1, 2, null, 2, false, false, true, true, false),
  ('s1_132', 'Escudero de forja', 'reinforce', 1, 1, null, 1, false, false, true, false, false),
  ('s1_133', 'Brasa de reserva', 'reinforce', 1, 1, null, 2, false, false, true, false, false),
  ('s2_101', 'Coleccionista de conchas', 'unit', 2, 1, null, 4, false, false, true, false, false),
  ('s2_102', 'Bibliotecario de las mareas', 'unit', 2, 2, null, 5, false, false, true, false, false),
  ('s2_103', 'Archivero abisal', 'unit', 2, 3, null, 7, false, false, true, false, false),
  ('s2_104', 'Ballena acaparadora', 'unit', 2, 4, null, 10, false, false, true, false, false),
  ('s2_105', 'Cangrejo cargado', 'unit', 2, 1, null, 1, false, false, true, false, false),
  ('s2_106', 'Pulpo de los mil bolsillos', 'unit', 2, 2, null, 4, false, false, true, false, false),
  ('s2_107', 'Sirena avara', 'unit', 2, 2, null, 3, false, false, true, false, false),
  ('s2_108', 'Cantante de profundidades', 'unit', 2, 1, null, 2, false, false, true, false, false),
  ('s2_109', 'Muralla de coral', 'unit', 2, 1, null, 3, false, false, true, false, false),
  ('s2_110', 'Almirante de la flota', 'unit', 2, 3, null, 6, false, false, true, false, false),
  ('s2_111', 'Arrecife fortaleza', 'unit', 2, 3, null, 9, false, false, true, false, false),
  ('s2_112', 'El Padrino de la bahía', 'unit', 2, 4, null, 6, false, false, true, true, false),
  ('s2_113', 'Contable de la banca', 'unit', 2, 1, null, 2, false, false, true, true, false),
  ('s2_114', 'Prestamista', 'unit', 2, 2, null, 3, false, false, true, true, false),
  ('s2_115', 'Tiburón de casino', 'unit', 2, 2, null, 4, false, false, true, true, false),
  ('s2_116', 'Medusa de la buena suerte', 'unit', 2, 1, null, 1, false, false, true, false, false),
  ('s2_117', 'Marea de cartas', 'spell', 2, 1, null, 3, false, false, true, false, false),
  ('s2_118', 'Tsunami de papel', 'spell', 2, 3, null, 5, false, false, true, false, false),
  ('s2_119', 'Banco de peces', 'spell', 2, 2, null, 3, false, false, true, false, false),
  ('s2_120', 'La Banca siempre gana', 'spell', 2, 3, null, 4, false, false, true, false, false),
  ('s2_121', 'Contracorriente de memoria', 'spell', 2, 2, null, 2, false, false, true, false, false),
  ('s2_122', 'Mochila de náufrago', 'artifact', 2, 1, null, 2, false, false, true, false, false),
  ('s2_123', 'Cofre del fondo', 'artifact', 2, 2, null, 4, false, false, true, false, false),
  ('s2_124', 'Bolsillo del abismo', 'artifact', 2, 4, null, 6, false, false, true, false, false),
  ('s2_125', 'Estandarte desbordante', 'artifact', 2, 2, null, 3, false, false, true, false, false),
  ('s2_126', 'Ola de penuria', 'artifact', 2, 2, null, 2, false, false, true, false, false),
  ('s2_127', 'Mesa de blackjack', 'artifact', 2, 2, null, 3, false, false, true, false, false),
  ('s2_128', 'Ostra perlada', 'artifact', 2, 1, null, 1, false, false, true, false, false),
  ('s2_129', 'Concha de la fortuna', 'equip', 2, 1, null, 2, false, false, true, true, false),
  ('s2_130', 'Tridente del almirante', 'equip', 2, 2, null, 4, false, false, true, false, false),
  ('s2_131', 'Coral del eco', 'equip', 2, 1, null, 1, false, false, true, false, false),
  ('s2_132', 'Guardián del archivo', 'reinforce', 2, 2, null, 4, false, false, true, false, false),
  ('s2_133', 'Grumete', 'reinforce', 2, 1, null, 1, false, false, true, false, false),
  ('s2_134', 'Croupier de la marea', 'reinforce', 2, 2, null, 2, false, false, true, false, false),
  ('s3_101', 'Hormiga obrera', 'unit', 3, 1, null, 1, false, false, true, false, false),
  ('s3_102', 'Reina del hormiguero', 'unit', 3, 3, null, 5, false, false, true, false, false),
  ('s3_103', 'Espantapájaros', 'unit', 3, 1, null, 2, false, false, true, false, false),
  ('s3_104', 'Gran Matriarca', 'unit', 3, 2, null, 7, false, false, true, false, false),
  ('s3_105', 'Leprechaun tahúr', 'unit', 3, 2, null, 3, false, false, true, true, false),
  ('s3_106', 'Druida de la suerte', 'unit', 3, 1, null, 2, false, false, true, false, false),
  ('s3_107', 'Gnomo apostador', 'unit', 3, 1, null, 2, false, false, true, true, false),
  ('s3_108', 'Toro mecánico de feria', 'unit', 3, 2, null, 4, false, false, true, false, false),
  ('s3_109', 'Lobo alfa', 'unit', 3, 2, null, 4, false, false, true, false, false),
  ('s3_110', 'Planta carnívora', 'unit', 3, 2, null, 3, false, false, true, false, false),
  ('s3_111', 'Oso del roble', 'unit', 3, 1, null, 5, false, false, true, false, false),
  ('s3_112', 'Jardinera de bonsáis', 'unit', 3, 2, null, 2, false, false, true, false, false),
  ('s3_113', 'Seta de la ruina', 'unit', 3, 1, null, 1, false, false, true, false, false),
  ('s3_114', 'Sapo glotón', 'unit', 3, 1, null, 5, false, false, true, false, false),
  ('s3_115', 'Bruja del pantano', 'unit', 3, 2, null, 4, false, false, true, false, false),
  ('s3_116', 'Ent ancestral', 'unit', 3, 4, null, 10, false, false, true, false, false),
  ('s3_117', 'Hidra del pantano', 'unit', 3, 3, null, 8, false, false, true, false, false),
  ('s3_118', 'Semilla del gigante', 'spell', 3, 1, null, 1, false, false, true, false, false),
  ('s3_119', 'Cosecha', 'spell', 3, 2, null, 4, false, false, true, false, false),
  ('s3_120', 'Raíces entrelazadas', 'spell', 3, 1, null, 2, false, false, true, false, false),
  ('s3_121', 'Estampida', 'spell', 3, 3, null, 5, false, false, true, false, false),
  ('s3_122', 'Ruleta del bosque', 'spell', 3, 2, null, 2, false, false, true, true, false),
  ('s3_123', 'Lluvia de semillas', 'spell', 3, 1, null, 3, false, false, true, false, false),
  ('s3_124', 'Trébol de cuatro hojas', 'artifact', 3, 2, null, 2, false, false, true, false, false),
  ('s3_125', 'Jardín de la abundancia', 'artifact', 3, 2, null, 3, false, false, true, false, false),
  ('s3_126', 'Árbol de las monedas', 'artifact', 3, 3, null, 3, false, false, true, true, false),
  ('s3_127', 'Herradura dorada', 'equip', 3, 1, null, 1, false, false, true, false, false),
  ('s3_128', 'Armadura de corteza', 'equip', 3, 1, null, 2, false, false, true, false, false),
  ('s3_129', 'Garras de oso', 'equip', 3, 2, null, 3, false, false, true, false, false),
  ('s3_130', 'Corona de espinas negras', 'equip', 3, 3, null, 4, false, false, true, false, false),
  ('s3_131', 'Vid trepadora', 'reinforce', 3, 1, null, 1, false, false, true, false, false),
  ('s3_132', 'Guardabosques del lindero', 'reinforce', 3, 2, null, 2, false, false, true, false, false),
  ('s3_133', 'Dríada madre', 'reinforce', 3, 3, null, 3, false, false, true, false, false),
  ('s3_134', 'Cachorro leal', 'reinforce', 3, 1, null, 1, false, false, true, false, false),
  ('s4_201', 'Sombra apostadora', 'reinforce', 4, 1, null, 1, false, false, true, false, false),
  ('s4_202', 'Doble de la penumbra', 'reinforce', 4, 2, null, 2, false, false, true, false, false),
  ('s4_203', 'Guardián del pacto', 'reinforce', 4, 3, null, 3, false, false, true, false, false),
  ('s4_204', 'Espectro tesorero', 'reinforce', 4, 2, null, 4, false, false, true, false, false),
  ('s4_205', 'Cuervo mensajero', 'reinforce', 4, 1, null, 1, false, false, true, false, false),
  ('s4_206', 'Guante del tahúr', 'equip', 4, 1, null, 2, false, false, true, false, false),
  ('s4_207', 'Máscara de baile', 'equip', 4, 2, null, 2, false, false, true, false, false),
  ('s4_208', 'Anillo de las mil manos', 'equip', 4, 3, null, 4, false, false, true, false, false),
  ('s4_209', 'Monóculo de la casa', 'equip', 4, 1, null, 1, false, false, true, false, false),
  ('s4_210', 'Gemelos de oro', 'equip', 4, 2, null, 2, false, false, true, true, false),
  ('s4_211', 'Mesa clandestina', 'artifact', 4, 2, null, 3, false, false, true, false, false),
  ('s4_212', 'El Capo', 'unit', 4, 4, null, 8, false, false, true, true, false),
  ('s4_213', 'Ludópata del velo', 'unit', 4, 1, null, 2, false, false, true, false, false),
  ('s4_214', 'Contadora de cartas', 'unit', 4, 2, null, 3, false, false, true, false, false),
  ('s4_215', 'Croupier sin rostro', 'unit', 4, 4, null, 9, false, false, true, false, false),
  ('s4_216', 'Ruleta rusa', 'spell', 4, 3, null, 3, false, false, true, true, false),
  ('s4_217', 'Ojos de serpiente', 'spell', 4, 2, null, 1, false, false, true, false, false),
  ('s4_218', 'Noche de las manos', 'spell', 4, 3, null, 4, false, false, true, false, false),
  ('s4_jester', 'Jester', 'unit', 4, 3, null, 3, false, false, true, false, true)
on conflict (id) do update set name = excluded.name, type = excluded.type, suit = excluded.suit,
  rarity = excluded.rarity, set_id = excluded.set_id, cost = excluded.cost, is_foil = excluded.is_foil,
  is_full = excluded.is_full, collectible = excluded.collectible, offline_only = excluded.offline_only, black = excluded.black;

-- ---------------------------------------------------------------------------------------------
-- Sobres arcano y prismático: 30 % de foil por sobre (solo si aún llevan el valor de serie anterior)
-- ---------------------------------------------------------------------------------------------
update public.shop_items s set data = jsonb_set(s.data, '{foil}', '0.3'::jsonb)
 where s.id in ('pack:arcano', 'pack:prisma') and (s.data->>'foil')::numeric in (0.03, 0.5);

-- ---------------------------------------------------------------------------------------------
-- Mazos online: las offline_only no valen
-- ---------------------------------------------------------------------------------------------
create or replace function public._mazo_copies_allowed(p_user uuid, p_card text) returns integer
language sql stable security definer set search_path = public, extensions as $$
  select least(3, greatest(
           coalesce((select k.count from public.collections k where k.user_id = p_user and k.card_id = p_card), 0),
           case when c.rarity = 1 and c.set_id is null then 3 else 0 end))
    from public.card_catalog c where c.id = p_card and c.collectible and not c.offline_only
$$;
revoke all on function public._mazo_copies_allowed(uuid, text) from public, anon, authenticated;

-- _validate_mazo la dejó 0044 sobre _mazo_copies_allowed; 0006/0025 la usan para el mazo guardado y 0045 (_clean_mazo) también.

-- Mazo aleatorio (0004): ni offline_only ni BlackCard.
create or replace function public._random_mazo(p_max_rarity integer) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare v jsonb;
begin
  with u as (
    select c.id from public.card_catalog c
     where c.collectible and not c.offline_only and not c.black and c.set_id is null and c.rarity <= p_max_rarity
       and c.type in ('unit', 'reinforce') and c.cost <= 5
     order by public._rand() limit 9),
  s as (
    select c.id from public.card_catalog c
     where c.collectible and not c.offline_only and not c.black and c.set_id is null and c.rarity <= p_max_rarity and c.type = 'spell'
     order by public._rand() limit 5),
  o as (
    select c.id from public.card_catalog c
     where c.collectible and not c.offline_only and not c.black and c.set_id is null and c.rarity <= p_max_rarity
       and c.id not in (select id from u) and c.id not in (select id from s)
     order by public._rand() limit 3)
  select to_jsonb(array(select id from u union all select id from s union all select id from o)) into v;
  return v;
end $$;
revoke all on function public._random_mazo(integer) from public, anon, authenticated;

-- ---------------------------------------------------------------------------------------------
-- Trueques: las offline_only no se pueden cambiar
-- ---------------------------------------------------------------------------------------------
create or replace function public._trade_tradeable(p_user uuid, p_card text, p_variant text) returns integer
language sql stable security definer set search_path = public, extensions as $$
  select case
    when not exists (select 1 from public.card_catalog c where c.id = p_card and c.collectible and not c.offline_only) then 0
    when (public._trade_cfg()->'blocked_cards') ? p_card then 0
    else greatest(0, coalesce((
      select case p_variant
        when 'foil' then least(k.foils, k.count)
        when 'full' then least(k.fullarts, greatest(0, k.count - least(k.foils, k.count)))
        else k.count - least(k.count, k.foils + k.fullarts)
             - case when coalesce((public._trade_cfg()->>'protect_starter')::boolean, true)
                    then coalesce((public._cfg('starter_gift')->>p_card)::int, 0) else 0 end
      end
      from public.collections k where k.user_id = p_user and k.card_id = p_card), 0))
  end
$$;
revoke all on function public._trade_tradeable(uuid, text, text) from public, anon, authenticated;

create or replace function public._trade_lines(p_lines jsonb) returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare
  v_cfg  jsonb := public._trade_cfg();
  v_e    jsonb;
  v_card text;
  v_var  text;
  v_qty  integer;
  v_map  jsonb := '{}'::jsonb;
  v_key  text;
  v_out  jsonb := '[]'::jsonb;
begin
  if p_lines is null or jsonb_typeof(p_lines) = 'null' then return '[]'::jsonb; end if;
  if jsonb_typeof(p_lines) <> 'array' then raise exception 'invalid_data'; end if;
  if jsonb_array_length(p_lines) > 60 then raise exception 'trade_too_many_lines'; end if;
  for v_e in select * from jsonb_array_elements(p_lines) loop
    if jsonb_typeof(v_e) <> 'object' then raise exception 'invalid_data'; end if;
    v_card := v_e->>'card_id';
    if v_card is null or v_card !~ '^[a-z0-9_]{1,24}$' then raise exception 'trade_bad_card'; end if;
    v_var := lower(coalesce(v_e->>'variant',
               case when (v_e->>'foil') = 'true' then 'foil' when (v_e->>'full') = 'true' then 'full' else 'normal' end));
    if v_var not in ('normal', 'foil', 'full') then raise exception 'invalid_data'; end if;
    if coalesce(v_e->>'qty', '1') !~ '^[0-9]{1,3}$' then raise exception 'invalid_data'; end if;
    v_qty := coalesce((v_e->>'qty')::int, 1);
    if v_qty < 1 then raise exception 'invalid_data'; end if;
    if not exists (select 1 from public.card_catalog c where c.id = v_card and c.collectible) then raise exception 'trade_bad_card'; end if;
    if (v_cfg->'blocked_cards') ? v_card then raise exception 'trade_not_tradeable'; end if;
    if exists (select 1 from public.card_catalog c where c.id = v_card and c.offline_only) then raise exception 'trade_not_tradeable'; end if;
    v_key := v_card || '|' || v_var;
    v_map := jsonb_set(v_map, array[v_key], to_jsonb(coalesce((v_map->>v_key)::int, 0) + v_qty));
  end loop;
  for v_key, v_e in select * from jsonb_each(v_map) loop
    if (v_e::text)::int > coalesce((v_cfg->>'max_qty')::int, 5) then raise exception 'trade_too_many_lines'; end if;
    v_out := v_out || jsonb_build_array(jsonb_build_object('card_id', split_part(v_key, '|', 1), 'variant', split_part(v_key, '|', 2),
                                                           'qty', (v_e::text)::int));
  end loop;
  if jsonb_array_length(v_out) > coalesce((v_cfg->>'max_lines')::int, 12) then raise exception 'trade_too_many_lines'; end if;
  return v_out;
end $$;

revoke all on function public._trade_lines(jsonb) from public, anon, authenticated;

-- ---------------------------------------------------------------------------------------------
-- buy_pack: foil por sobre, BlackCard aparte y sin offline_only (el de 0040 con la regla nueva)
-- ---------------------------------------------------------------------------------------------
-- Dos fases, como rollPack del cliente: 1) se sortean las cartas del sobre (sin foil); 2) se sortea el foil POR SOBRE entre las
-- que no son BlackCard; 3) se entregan (colección, oro por repetidas, estilo de cada copia foil).
create or replace function public.buy_pack(pack_id text) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_me      uuid := public._uid();
  v_id      text := btrim(coalesce(buy_pack.pack_id, ''));
  v_item    public.shop_items%rowtype;
  v_d       jsonb;
  v_count   integer;
  v_odds    jsonb;
  v_n_odds  integer;
  v_guar    integer;
  v_types   text[];
  v_set     text;
  v_only    integer;
  v_special double precision;
  v_pfoil   double precision;
  v_pfull   double precision;
  v_allfoil boolean;
  v_rare    boolean;
  v_price   integer;
  v_bal     bigint;
  v_cards   jsonb := '[]'::jsonb;
  v_seen    text[] := '{}';
  v_picks   text[] := '{}';
  v_pblack  boolean[] := '{}';
  v_foils   boolean[] := '{}';
  v_elig    integer[];
  v_dup     jsonb := public._cfg('dup_gold');
  v_back    bigint := 0;
  v_n       integer;
  i integer; j integer; ix integer; r integer;
  x double precision; acc double precision;
  rar integer; best integer;
  v_pool text[]; v_unowned text[]; v_all text[]; v_sp text[]; v_bp text[];
  v_pick text; v_foil boolean; v_full boolean; v_black boolean;
  v_c integer; v_f integer; v_fa integer; v_new boolean; v_nv boolean; v_gold integer; v_rar integer;
  v_style   text;
  v_rank    integer;
begin
  if v_id !~ '^pack:' then v_id := 'pack:' || v_id; end if;
  select * into v_item from public.shop_items s where s.id = v_id;
  if not found then raise exception 'item_not_found'; end if;
  if v_item.kind <> 'pack' then raise exception 'wrong_kind'; end if;
  v_d := v_item.data;
  if v_d->>'active' = 'false' then raise exception 'not_available'; end if;
  if v_d->>'limited' = 'true' and not public._shop_listed(v_item.id) then raise exception 'not_available'; end if;

  v_count   := coalesce((v_d->>'count')::int, 0);
  v_odds    := v_d->'odds';
  if v_count < 1 or v_count > 12 or jsonb_typeof(v_odds) <> 'array' then raise exception 'not_available'; end if;
  v_n_odds  := jsonb_array_length(v_odds);
  v_guar    := (v_d->>'guarantee')::int;
  v_set     := coalesce(v_d->>'set', '');
  v_only    := nullif(v_d->>'only_suit', '')::int;
  v_special := (v_d->>'special')::double precision;
  -- probabilidad de que el SOBRE traiga foil (3 % normales; 30 % arcanos y prismático: data->>'foil')
  v_pfoil   := coalesce((v_d->>'foil')::double precision, 0.03);
  v_pfull   := coalesce((v_d->>'full')::double precision, 0.04);
  v_allfoil := coalesce((v_d->>'all_foil')::boolean, false);
  -- BlackCard: solo en sobres de rareza Rara o mejor (guarantee >= 2 o sin comunes posibles), como packRareOrBetter del cliente
  v_rare    := coalesce(v_guar, 0) >= 2 or (v_n_odds > 0 and (v_odds->>0)::double precision = 0);
  if jsonb_typeof(v_d->'types') = 'array' then
    select array_agg(t) into v_types from jsonb_array_elements_text(v_d->'types') t;
  end if;

  -- se cobra primero (esto bloquea el monedero y serializa compras simultáneas)
  v_price := public._shop_price(v_item);
  v_bal := public._gold_add(v_me, -v_price, 'buy_pack', v_item.id);

  -- 1) las cartas del sobre
  for i in 1..v_count loop
    -- rareza
    x := public._rand(); acc := 0; rar := 4;
    for j in 0..v_n_odds - 1 loop
      acc := acc + (v_odds->>j)::double precision;
      if x <= acc then rar := j + 1; exit; end if;
    end loop;
    if i = v_count and public._rand() < 0.2 then rar := least(4, rar + 1); end if;
    if i = v_count and v_guar is not null then
      select coalesce(max(c.rarity), 0) into best from public.card_catalog c where c.id = any (v_picks);
      if best < v_guar then rar := greatest(rar, v_guar); end if;
    end if;

    -- candidatas de esa rareza (sin repetir en el sobre, sin offline_only ni BlackCard) y cuáles aún no tienes
    select coalesce(array_agg(c.id order by c.id), '{}'),
           coalesce(array_agg(c.id order by c.id) filter (where coalesce(k.count, 0) = 0), '{}')
      into v_all, v_unowned
      from public.card_catalog c
      left join public.collections k on k.user_id = v_me and k.card_id = c.id
     where c.collectible and not c.offline_only and not c.black and c.rarity = rar and not (c.id = any (v_seen))
       and (v_types is null or c.type = any (v_types)) and coalesce(c.set_id, '') = v_set and (v_only is null or c.suit = v_only);
    if coalesce(array_length(v_unowned, 1), 0) > 0 and public._rand() < 0.7 then v_pool := v_unowned; else v_pool := v_all; end if;
    if coalesce(array_length(v_pool, 1), 0) = 0 then
      -- cualquier rareza
      select coalesce(array_agg(c.id order by c.id), '{}') into v_pool
        from public.card_catalog c
       where c.collectible and not c.offline_only and not c.black and not (c.id = any (v_seen))
         and (v_types is null or c.type = any (v_types)) and coalesce(c.set_id, '') = v_set and (v_only is null or c.suit = v_only);
    end if;
    if coalesce(array_length(v_pool, 1), 0) = 0 then
      -- sobre con menos cartas distintas que `count`: se permiten repetidas
      select coalesce(array_agg(c.id order by c.id), '{}') into v_pool
        from public.card_catalog c
       where c.collectible and not c.offline_only and not c.black
         and (v_types is null or c.type = any (v_types)) and coalesce(c.set_id, '') = v_set and (v_only is null or c.suit = v_only);
    end if;
    exit when coalesce(array_length(v_pool, 1), 0) = 0;
    -- el sobre prismático busca a propósito cartas con versión especial
    if v_special is not null and public._rand() < v_special then
      select coalesce(array_agg(c.id order by c.id), '{}') into v_sp
        from public.card_catalog c
       where c.collectible and not c.offline_only and not c.black and (c.is_foil or c.is_full) and not (c.id = any (v_seen))
         and coalesce(c.set_id, '') = v_set and (v_only is null or c.suit = v_only);
      if coalesce(array_length(v_sp, 1), 0) > 0 then v_pool := v_sp; end if;
    end if;

    v_pick := v_pool[public._rand_int(array_length(v_pool, 1))];
    v_black := false;
    -- sorteo aparte de las BlackCard (1 de cada 400 cartas, solo sobres Rara o mejor)
    if v_rare and public._rand() < 1.0 / 400 then
      select coalesce(array_agg(c.id order by c.id), '{}') into v_bp
        from public.card_catalog c
       where c.collectible and not c.offline_only and c.black and not (c.id = any (v_seen))
         and (v_types is null or c.type = any (v_types)) and coalesce(c.set_id, '') = v_set and (v_only is null or c.suit = v_only);
      if coalesce(array_length(v_bp, 1), 0) > 0 then
        v_pick := v_bp[public._rand_int(array_length(v_bp, 1))];
        v_black := true;
      end if;
    end if;
    v_seen := v_seen || v_pick;
    v_picks := v_picks || v_pick;
    v_pblack := v_pblack || v_black;
  end loop;

  -- 2) foils: por sobre (no por carta). Las BlackCard tienen su propio sorteo de foil (1 de cada 20).
  v_n := coalesce(array_length(v_picks, 1), 0);
  for ix in 1..v_n loop v_foils := v_foils || false; end loop;
  if v_allfoil then
    for ix in 1..v_n loop v_foils[ix] := true; end loop;
  else
    v_elig := '{}';
    for ix in 1..v_n loop if not v_pblack[ix] then v_elig := v_elig || ix; end if; end loop;
    if coalesce(array_length(v_elig, 1), 0) > 0 and public._rand() < v_pfoil then
      -- si trae foil, un 15 % de que sean dos (nunca más de dos)
      for j in 1..least(array_length(v_elig, 1), case when public._rand() < 0.15 then 2 else 1 end) loop
        r := public._rand_int(array_length(v_elig, 1));
        v_foils[v_elig[r]] := true;
        v_elig := v_elig[1:r - 1] || v_elig[r + 1:array_length(v_elig, 1)];
      end loop;
    end if;
    for ix in 1..v_n loop
      if v_pblack[ix] and public._rand() < 1.0 / 20 then v_foils[ix] := true; end if;
    end loop;
  end if;

  -- 3) se entregan
  for ix in 1..v_n loop
    v_pick := v_picks[ix];
    v_foil := v_foils[ix];
    v_full := coalesce((select c.is_full from public.card_catalog c where c.id = v_pick), false) and public._rand() < v_pfull;
    select c.rarity into v_rar from public.card_catalog c where c.id = v_pick;
    select coalesce(k.count, 0), coalesce(k.foils, 0), coalesce(k.fullarts, 0) into v_c, v_f, v_fa
      from (select 1) z left join public.collections k on k.user_id = v_me and k.card_id = v_pick;
    v_new := v_c = 0;
    v_nv  := (v_foil and v_f = 0) or (v_full and v_fa = 0);
    v_gold := case when v_new or v_nv then 0 else coalesce((v_dup->>(v_rar - 1))::int, 0) end;
    v_back := v_back + v_gold;
    insert into public.collections as k (user_id, card_id, count, foils, fullarts)
      values (v_me, v_pick, 1, case when v_foil then 1 else 0 end, case when v_full then 1 else 0 end)
      on conflict (user_id, card_id) do update
        set count = k.count + 1, foils = k.foils + excluded.foils, fullarts = k.fullarts + excluded.fullarts;
    -- estilo de la copia foil nueva: lo acaba de sortear el disparador de collections (_foil_sync), es la última fila
    v_style := null; v_rank := 0;
    if v_foil then
      select f.style, s.rank into v_style, v_rank from public.foil_copies f join public.foil_styles s on s.id = f.style
       where f.user_id = v_me and f.card_id = v_pick order by f.id desc limit 1;
    end if;
    v_cards := v_cards || jsonb_build_array(jsonb_build_object(
      'id', v_pick, 'new', v_new or v_nv, 'gold', v_gold, 'foil', v_foil, 'full', v_full, 'rarity', v_rar,
      'foil_style', v_style,
      'w', v_rar * 100 + (case when v_full then 20 else 0 end) + (case when v_foil then 10 + coalesce(v_rank, 0) else 0 end)));
  end loop;

  if v_back > 0 then v_bal := public._gold_add(v_me, v_back, 'pack_dupes', v_item.id); end if;
  -- de menos a más especial: la última carta es siempre la mejor
  select coalesce(jsonb_agg(e.e - 'w' order by (e.e->>'w')::int, e.n), '[]'::jsonb) into v_cards
    from jsonb_array_elements(v_cards) with ordinality as e(e, n);
  return jsonb_build_object('pack', v_item.id, 'price', v_price, 'cards', v_cards, 'gold_back', v_back, 'gold', v_bal);
end $$;
revoke all on function public.buy_pack(text) from public, anon, authenticated;
grant execute on function public.buy_pack(text) to authenticated;
