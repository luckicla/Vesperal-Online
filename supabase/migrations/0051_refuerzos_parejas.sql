-- Vesperal Online · 0051 · Refuerzos, parejas, equipos y artefactos: 78 cartas nuevas del set base
--
--   * card_catalog: las 78 cartas nuevas del juego (game/data/cards.lua): s1_44..s1_67, s2_44..s2_67, s3_44..s3_67 y
--     s4_102..s4_107. Filas generadas con
--       texlua scripts/gen-catalog.lua <game/> catalog
--     y filtradas a esos ids (el resto del catálogo ya está en 0005/0036/0050 y no cambia). Sin esto, sync/mazos online/sobres
--     no las conocen. Sin campo `set` en el juego: set_id = null (set base). Ninguna es «destacada» (is_foil = C.isFeaturedFoil)
--     ni full art de serie.
--   * Sobres: buy_pack (0040) filtra por `coalesce(set_id, '') = data->>'set'` y, si el sobre lo lleva, por `data->'types'`
--     y `only_suit`. Las nuevas salen solas en los sobres del set base (vela, eclipse, sombras si son de la Casa 4, arcano,
--     prismático...) y el sobre «forja» (types artifact/equip) las toma si son de esos tipos; en el del Abismo no salen. No hay
--     que tocar ningún pack:* ni buy_pack.
--   * Efecto colateral (igual que 0036): _random_mazo (0004, deck_rule = random) y las comunes de serie de 0044 (rareza 1 y
--     set_id null = 3 copias gratis, como R.owned del juego) las incluyen automáticamente.
--   * Compatibilidad: un cliente viejo que no conoce una carta la filtra con C.byId; esta migración no cambia ninguna RPC ni
--     firma. Las cartas nuevas solo aparecen en datos (colección, sobres, mazos) y el cliente viejo las ignora.
-- Las reglas de las cartas (behind, pair, pairBonus, onPairFall, equip.*...) no van aquí: la Edge Function `match` copia las
-- reglas Lua del juego (scripts/sync-lua.sh).
-- Se puede repetir: `on conflict (id) do update` (como gen-catalog.lua).

insert into public.card_catalog (id, name, type, suit, rarity, set_id, cost, is_foil, is_full, collectible) values
  ('s1_44', 'Herrero de ascuas', 'unit', 1, 1, null, 3, false, false, true),
  ('s1_45', 'Hija del herrero', 'reinforce', 1, 2, null, 1, false, false, true),
  ('s1_46', 'La Reina de ceniza', 'unit', 1, 4, null, 6, false, false, true),
  ('s1_47', 'Guardia de la Reina', 'reinforce', 1, 3, null, 2, false, false, true),
  ('s1_48', 'Aprendiz de fragua', 'reinforce', 1, 1, null, 1, false, false, true),
  ('s1_49', 'Corneta de brasas', 'reinforce', 1, 1, null, 1, false, false, true),
  ('s1_50', 'Atizador', 'reinforce', 1, 2, null, 2, false, false, true),
  ('s1_51', 'Escudera en llamas', 'reinforce', 1, 2, null, 2, false, false, true),
  ('s1_52', 'Heraldo del incendio', 'reinforce', 1, 2, null, 3, false, false, true),
  ('s1_53', 'Espuelas de brasa', 'equip', 1, 1, null, 1, false, false, true),
  ('s1_54', 'Antorcha del mensajero', 'equip', 1, 2, null, 2, false, false, true),
  ('s1_55', 'Hacha de la sima', 'equip', 1, 2, null, 3, false, false, true),
  ('s1_56', 'Guantes de herrero', 'equip', 1, 1, null, 2, false, false, true),
  ('s1_57', 'Brasa en el pecho', 'equip', 1, 1, null, 1, false, false, true),
  ('s1_58', 'Martillo del padre', 'equip', 1, 3, null, 4, false, false, true),
  ('s1_59', 'Fragua del sacrificio', 'artifact', 1, 2, null, 3, false, false, true),
  ('s1_60', 'Cuerno de la carga', 'artifact', 1, 3, null, 4, false, false, true),
  ('s1_61', 'Brasero de los caídos', 'artifact', 1, 1, null, 2, false, false, true),
  ('s1_62', 'Quemar las naves', 'spell', 1, 1, null, 1, false, false, true),
  ('s1_63', 'Ofrenda al fuego', 'spell', 1, 1, null, 1, false, false, true),
  ('s1_64', 'Sangre por tinta', 'spell', 1, 1, null, 1, false, false, true),
  ('s1_65', 'Golpe de forja', 'spell', 1, 2, null, 2, false, false, true),
  ('s1_66', 'Mensajero en llamas', 'unit', 1, 1, null, 2, false, false, true),
  ('s1_67', 'Tizón arrojado', 'spell', 1, 1, null, 1, false, false, true),
  ('s2_44', 'Farera ciega', 'unit', 2, 1, null, 3, false, false, true),
  ('s2_45', 'Lazarillo de la farera', 'reinforce', 2, 2, null, 1, false, false, true),
  ('s2_46', 'Capitán ahogado', 'unit', 2, 3, null, 5, false, false, true),
  ('s2_47', 'Grumete del capitán', 'reinforce', 2, 2, null, 1, false, false, true),
  ('s2_48', 'Vigía de la marea', 'reinforce', 2, 1, null, 1, false, false, true),
  ('s2_49', 'Escudero de espuma', 'reinforce', 2, 1, null, 1, false, false, true),
  ('s2_50', 'Remolino guardián', 'reinforce', 2, 1, null, 2, false, false, true),
  ('s2_51', 'Oráculo de la resaca', 'reinforce', 2, 2, null, 2, false, false, true),
  ('s2_52', 'Centinela de sal', 'reinforce', 2, 2, null, 3, false, false, true),
  ('s2_53', 'Perla del oráculo', 'equip', 2, 3, null, 3, false, false, true),
  ('s2_54', 'Arpón ballenero', 'equip', 2, 1, null, 2, false, false, true),
  ('s2_55', 'Caparazón de tortuga', 'equip', 2, 1, null, 2, false, false, true),
  ('s2_56', 'Brújula ahogada', 'equip', 2, 1, null, 1, false, false, true),
  ('s2_57', 'Ancla del capitán', 'equip', 2, 2, null, 3, false, false, true),
  ('s2_58', 'Corona de coral', 'equip', 2, 3, null, 4, false, false, true),
  ('s2_59', 'Caracola susurrante', 'artifact', 2, 2, null, 3, false, false, true),
  ('s2_60', 'Fanal de náufragos', 'artifact', 2, 1, null, 1, false, false, true),
  ('s2_61', 'El Ojo del faro', 'artifact', 2, 4, null, 5, false, false, true),
  ('s2_62', 'Mirar el horizonte', 'spell', 2, 1, null, 1, false, false, true),
  ('s2_63', 'Ola de retorno', 'spell', 2, 2, null, 2, false, false, true),
  ('s2_64', 'Botella al mar', 'spell', 2, 1, null, 1, false, false, true),
  ('s2_65', 'Trueque con la marea', 'spell', 2, 1, null, 1, false, false, true),
  ('s2_66', 'Pescadora de augurios', 'unit', 2, 1, null, 3, false, false, true),
  ('s2_67', 'Sueño del ahogado', 'spell', 2, 2, null, 2, false, false, true),
  ('s3_44', 'Loba de las zarzas', 'unit', 3, 1, null, 4, false, false, true),
  ('s3_45', 'Cría de loba', 'reinforce', 3, 2, null, 1, false, false, true),
  ('s3_46', 'Jardinera anciana', 'unit', 3, 1, null, 2, false, false, true),
  ('s3_47', 'Nieta de la jardinera', 'reinforce', 3, 2, null, 1, false, false, true),
  ('s3_48', 'Raíz vigilante', 'reinforce', 3, 2, null, 1, false, false, true),
  ('s3_49', 'Espino guardián', 'reinforce', 3, 1, null, 1, false, false, true),
  ('s3_50', 'Musgo nodriza', 'reinforce', 3, 1, null, 1, false, false, true),
  ('s3_51', 'Tejón de raíz', 'reinforce', 3, 1, null, 2, false, false, true),
  ('s3_52', 'Guardabosques', 'reinforce', 3, 3, null, 3, false, false, true),
  ('s3_53', 'Corona de espinas', 'equip', 3, 2, null, 3, false, false, true),
  ('s3_54', 'Semilla en el pecho', 'equip', 3, 1, null, 1, false, false, true),
  ('s3_55', 'Savia de roble', 'equip', 3, 2, null, 2, false, false, true),
  ('s3_56', 'Cuerno de alce', 'equip', 3, 1, null, 2, false, false, true),
  ('s3_57', 'Raíces heredadas', 'equip', 3, 1, null, 2, false, false, true),
  ('s3_58', 'Coraza de corteza', 'equip', 3, 3, null, 4, false, false, true),
  ('s3_59', 'Huerto de los nombres', 'artifact', 3, 3, null, 4, false, false, true),
  ('s3_60', 'Raíz que escucha', 'artifact', 3, 2, null, 2, false, false, true),
  ('s3_61', 'El Primer Árbol', 'artifact', 3, 4, null, 6, false, false, true),
  ('s3_62', 'Abono', 'spell', 3, 1, null, 1, false, false, true),
  ('s3_63', 'Ofrenda de raíces', 'spell', 3, 1, null, 1, false, false, true),
  ('s3_64', 'Espinas súbitas', 'spell', 3, 2, null, 1, false, false, true),
  ('s3_65', 'Brote de la memoria', 'unit', 3, 1, null, 1, false, false, true),
  ('s3_66', 'Haya de los susurros', 'unit', 3, 2, null, 4, false, false, true),
  ('s3_67', 'Viejo tejo', 'reinforce', 3, 1, null, 2, false, false, true),
  ('s4_102', 'La Tahúr vieja', 'unit', 4, 2, null, 4, false, false, true),
  ('s4_103', 'Aprendiz de la Tahúr', 'reinforce', 4, 2, null, 1, false, false, true),
  ('s4_104', 'Guante de carterista', 'equip', 4, 3, null, 3, false, false, true),
  ('s4_105', 'Capucha de la penumbra', 'equip', 4, 1, null, 1, false, false, true),
  ('s4_106', 'Candelabro del velatorio', 'artifact', 4, 1, null, 2, false, false, true),
  ('s4_107', 'Hurto a la luz de la luna', 'spell', 4, 1, null, 2, false, false, true)
on conflict (id) do update set name = excluded.name, type = excluded.type, suit = excluded.suit,
  rarity = excluded.rarity, set_id = excluded.set_id, cost = excluded.cost, is_foil = excluded.is_foil,
  is_full = excluded.is_full, collectible = excluded.collectible;
