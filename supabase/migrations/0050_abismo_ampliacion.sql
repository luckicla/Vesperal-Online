-- Vesperal Online · 0050 · Ampliación de la colección «Ecos del Abismo» (set_id 'abismo')
--
--   * card_catalog: las 12 cartas nuevas de la colección (s1_34..s1_36, s2_34..s2_36, s3_33..s3_36, s4_35..s4_36) del juego
--     (game/data/cards.lua), filas generadas con `lua scripts/gen-catalog.lua <game/> catalog`. Sin esto, sync/mazos online/
--     sobres no las conocen. Ninguna es «destacada» (is_foil = C.isFeaturedFoil) ni full art de serie.
--   * pack:abismo no cambia: buy_pack (0040) ya filtra por `coalesce(set_id, '') = data->>'set'`, así que las nuevas salen
--     en el Sobre del Abismo y en ningún otro sobre.
-- Las reglas de las cartas no van aquí: la Edge Function `match` copia las reglas Lua del juego (scripts/sync-lua.sh).
-- Se puede repetir: `on conflict (id) do update` (como gen-catalog.lua).

insert into public.card_catalog (id, name, type, suit, rarity, set_id, cost, is_foil, is_full, collectible) values
  ('s1_34', 'Pavesa del fondo', 'unit', 1, 1, 'abismo', 2, false, false, true),
  ('s1_35', 'Toro de las simas', 'unit', 1, 2, 'abismo', 4, false, false, true),
  ('s1_36', 'Corazón de la sima', 'unit', 1, 3, 'abismo', 6, false, false, true),
  ('s2_34', 'Anguila de las fosas', 'unit', 2, 1, 'abismo', 3, false, false, true),
  ('s2_35', 'Ballena hundida', 'unit', 2, 2, 'abismo', 5, false, false, true),
  ('s2_36', 'La Gran Resaca', 'unit', 2, 4, 'abismo', 8, false, false, true),
  ('s3_33', 'Musgo de las simas', 'unit', 3, 1, 'abismo', 2, false, false, true),
  ('s3_34', 'Coral rencoroso', 'unit', 3, 1, 'abismo', 3, false, false, true),
  ('s3_35', 'Árbol hundido', 'unit', 3, 2, 'abismo', 3, false, false, true),
  ('s3_36', 'El Bosque Ahogado', 'unit', 3, 4, 'abismo', 7, false, false, true),
  ('s4_35', 'Ladrona de ecos', 'unit', 4, 2, 'abismo', 3, false, false, true),
  ('s4_36', 'Cazador de la sima', 'unit', 4, 3, 'abismo', 5, false, false, true)
on conflict (id) do update set name = excluded.name, type = excluded.type, suit = excluded.suit,
  rarity = excluded.rarity, set_id = excluded.set_id, cost = excluded.cost, is_foil = excluded.is_foil,
  is_full = excluded.is_full, collectible = excluded.collectible;
