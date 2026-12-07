-- Vesperal Online · 0036 · La Casa de Eclipse: gran ampliación de «cartas sombrías» y Sobre de las sombras
--
--   * card_catalog: las 51 cartas nuevas de Eclipse (s4_51 ... s4_101) del juego (game/data/cards.lua), generado con
--     `lua scripts/gen-catalog.lua <game/> catalog`. Sin esto, sync/mazos online/sobres no las conocen. is_foil = destacadas
--     (C.isFeaturedFoil: ahora también La Reina Velada y El Ojo que no duerme, que busca el sobre prismático).
--   * pack:sombras: sobre que solo trae cartas de la Casa de Eclipse (data.only_suit = 4), como el cliente (K.packs, onlySuit).
--   * buy_pack: igual que en 0032, más el filtro `only_suit` (si el sobre lo lleva, solo salen cartas de ese palo).
-- Las reglas de las cartas no van aquí: la Edge Function `match` copia las reglas Lua del juego (scripts/sync-lua.sh).

insert into public.card_catalog (id, name, type, suit, rarity, set_id, cost, is_foil, is_full, collectible) values
  ('s1_1', 'Fósforo', 'unit', 1, 1, null, 1, false, false, true),
  ('s1_2', 'Carbón vivo', 'unit', 1, 1, null, 2, false, false, true),
  ('s1_3', 'Pájaro de ceniza', 'unit', 1, 1, null, 3, false, false, true),
  ('s1_4', 'Horno errante', 'unit', 1, 2, null, 5, false, false, true),
  ('s1_5', 'Pira de cristal', 'spell', 1, 2, null, 2, false, false, true),
  ('s1_6', 'Corona de lava', 'spell', 1, 3, null, 5, false, true, true),
  ('s1_7', 'El Mago', 'unit', 1, 4, null, 3, true, false, true),
  ('s1_8', 'La Fuerza', 'unit', 1, 4, null, 4, false, false, true),
  ('s1_9', 'La Torre', 'spell', 1, 4, null, 10, false, false, true),
  ('s1_10', 'El Sol', 'unit', 1, 4, null, 7, false, true, true),
  ('s2_1', 'Gota de azogue', 'unit', 2, 1, null, 1, false, false, true),
  ('s2_2', 'Concha errante', 'unit', 2, 1, null, 2, false, false, true),
  ('s2_3', 'Mar de vidrio', 'spell', 2, 1, null, 2, false, false, true),
  ('s2_4', 'Guardia de sal', 'unit', 2, 2, null, 3, false, false, true),
  ('s2_5', 'Templo sumergido', 'spell', 2, 2, null, 3, false, false, true),
  ('s2_6', 'Leviatán lunar', 'unit', 2, 3, null, 7, false, false, true),
  ('s2_7', 'La Sacerdotisa', 'unit', 2, 4, null, 2, true, false, true),
  ('s2_8', 'El Carro', 'unit', 2, 4, null, 5, false, false, true),
  ('s2_9', 'La Templanza', 'spell', 2, 4, null, 4, false, false, true),
  ('s2_10', 'La Luna', 'spell', 2, 4, null, 6, false, true, true),
  ('s3_1', 'Brote de plata', 'unit', 3, 1, null, 1, false, false, true),
  ('s3_2', 'Seta de rocío', 'unit', 3, 1, null, 2, false, false, true),
  ('s3_3', 'Hada de la hojarasca', 'unit', 3, 1, null, 2, false, false, true),
  ('s3_4', 'Ciervo de espinas', 'unit', 3, 2, null, 4, false, false, true),
  ('s3_5', 'Rosal de obsidiana', 'spell', 3, 2, null, 3, false, false, true),
  ('s3_6', 'Corazón del bosque', 'unit', 3, 3, null, 6, false, true, true),
  ('s3_7', 'La Emperatriz', 'unit', 3, 4, null, 4, true, false, true),
  ('s3_8', 'El Ermitaño', 'unit', 3, 4, null, 3, false, false, true),
  ('s3_9', 'La Estrella', 'spell', 3, 4, null, 3, false, false, true),
  ('s3_10', 'El Mundo', 'unit', 3, 4, null, 8, false, true, true),
  ('s4_1', 'Sombra breve', 'unit', 4, 1, null, 1, false, false, true),
  ('s4_2', 'Llave de niebla', 'spell', 4, 1, null, 0, false, false, true),
  ('s4_3', 'Espejo ciego', 'spell', 4, 1, null, 3, false, false, true),
  ('s4_4', 'Umbral vacío', 'unit', 4, 2, null, 3, false, false, true),
  ('s4_5', 'Ojo de la noche', 'spell', 4, 2, null, 3, false, false, true),
  ('s4_6', 'Devorasol', 'unit', 4, 3, null, 7, false, false, true),
  ('s4_7', 'El Loco', 'unit', 4, 4, null, 1, true, false, true),
  ('s4_8', 'La Rueda', 'spell', 4, 4, null, 1, false, false, true),
  ('s4_9', 'La Muerte', 'spell', 4, 4, null, 5, false, false, true),
  ('s4_10', 'El Juicio', 'unit', 4, 4, null, 6, false, true, true),
  ('s1_11', 'Salamandra forjadora', 'unit', 1, 1, null, 2, false, false, true),
  ('s1_12', 'Gnomo pirómano', 'unit', 1, 2, null, 3, false, false, true),
  ('s1_13', 'Coloso de magma', 'unit', 1, 3, null, 6, true, false, true),
  ('s1_14', 'Lluvia de brasas', 'spell', 1, 1, null, 3, false, false, true),
  ('s1_15', 'Furia del volcán', 'spell', 1, 2, null, 2, false, false, true),
  ('s1_16', 'Brasero eterno', 'artifact', 1, 1, null, 2, false, false, true),
  ('s1_17', 'Corona de llamas', 'artifact', 1, 3, null, 4, false, true, true),
  ('s1_18', 'Espada flamígera', 'equip', 1, 1, null, 2, false, false, true),
  ('s1_19', 'Guantelete de ceniza', 'equip', 1, 2, null, 3, false, false, true),
  ('s1_20', 'Fénix del alba', 'unit', 1, 4, null, 5, true, false, true),
  ('s2_11', 'Tortuga de coral', 'unit', 2, 1, null, 2, false, false, true),
  ('s2_12', 'Sirena de bruma', 'unit', 2, 2, null, 3, false, false, true),
  ('s2_13', 'Leviatán dormido', 'unit', 2, 3, null, 7, false, true, true),
  ('s2_14', 'Marea creciente', 'spell', 2, 2, null, 2, false, false, true),
  ('s2_15', 'Torbellino', 'spell', 2, 1, null, 1, false, false, true),
  ('s2_16', 'Faro de sal', 'artifact', 2, 1, null, 3, false, false, true),
  ('s2_17', 'Concha del oráculo', 'artifact', 2, 2, null, 2, false, false, true),
  ('s2_18', 'Escudo de nácar', 'equip', 2, 1, null, 1, false, false, true),
  ('s2_19', 'Tridente abisal', 'equip', 2, 2, null, 3, false, false, true),
  ('s2_20', 'Kraken de las profundidades', 'unit', 2, 4, null, 6, true, false, true),
  ('s3_11', 'Erizo espinado', 'unit', 3, 1, null, 1, false, false, true),
  ('s3_12', 'Druida de musgo', 'unit', 3, 2, null, 3, false, false, true),
  ('s3_13', 'Treant milenario', 'unit', 3, 3, null, 6, false, true, true),
  ('s3_14', 'Floración', 'spell', 3, 1, null, 3, false, false, true),
  ('s3_15', 'Semillero', 'spell', 3, 1, null, 2, false, false, true),
  ('s3_16', 'Árbol de la vida', 'artifact', 3, 1, null, 3, false, false, true),
  ('s3_17', 'Raíz madre', 'artifact', 3, 3, null, 4, false, false, true),
  ('s3_18', 'Capa de hiedra', 'equip', 3, 1, null, 2, false, false, true),
  ('s3_19', 'Colmillo de jabalí', 'equip', 3, 2, null, 2, false, false, true),
  ('s3_20', 'Gran Ent guardián', 'unit', 3, 4, null, 5, true, false, true),
  ('s4_11', 'Búho de medianoche', 'unit', 4, 1, null, 2, false, false, true),
  ('s4_12', 'Bruja del velo', 'unit', 4, 2, null, 3, false, false, true),
  ('s4_13', 'Devorador de estrellas', 'unit', 4, 3, null, 6, true, false, true),
  ('s4_14', 'Pacto sombrío', 'spell', 4, 1, null, 1, false, false, true),
  ('s4_15', 'Ejecución', 'spell', 4, 2, null, 2, false, false, true),
  ('s4_16', 'Reloj de luna', 'artifact', 4, 3, null, 3, false, true, true),
  ('s4_17', 'Cáliz de sombras', 'artifact', 4, 2, null, 2, false, false, true),
  ('s4_18', 'Velo de humo', 'equip', 4, 1, null, 1, false, false, true),
  ('s4_19', 'Daga del eclipse', 'equip', 4, 2, null, 3, false, false, true),
  ('s4_20', 'Señor de la noche', 'unit', 4, 4, null, 7, true, false, true),
  ('s1_21', 'Pira final', 'spell', 1, 2, null, 1, false, false, true),
  ('s2_21', 'Oráculo de espuma', 'spell', 2, 2, null, 0, false, false, true),
  ('s3_21', 'Semilla del mundo', 'spell', 3, 3, null, 2, false, false, true),
  ('s4_21', 'Trueque del destino', 'spell', 4, 1, null, 0, false, false, true),
  ('s1_22', 'Rayo súbito', 'spell', 1, 1, null, 2, false, false, true),
  ('s2_22', 'Contracorriente', 'spell', 2, 1, null, 1, false, false, true),
  ('s3_22', 'Raíz trampa', 'spell', 3, 1, null, 2, false, false, true),
  ('s4_22', 'Golpe de sombra', 'spell', 4, 2, null, 3, false, false, true),
  ('s1_23', 'Jinete de magma', 'unit', 1, 2, null, 4, false, false, true),
  ('s1_24', 'Dragón de la aurora', 'unit', 1, 3, null, 6, false, false, true),
  ('s2_24', 'Tiburón de vidrio', 'unit', 2, 1, null, 3, false, false, true),
  ('s3_24', 'Lobo de zarzas', 'unit', 3, 2, null, 3, false, false, true),
  ('s4_24', 'Asesina del velo', 'unit', 4, 2, null, 4, false, false, true),
  ('s4_25', 'Caballero sin sombra', 'unit', 4, 3, null, 5, false, false, true),
  ('s1_25', 'Escudero de ceniza', 'reinforce', 1, 1, null, 1, false, false, true),
  ('s2_25', 'Gota de reserva', 'reinforce', 2, 1, null, 1, false, false, true),
  ('s3_25', 'Retoño guardián', 'reinforce', 3, 1, null, 1, false, false, true),
  ('s4_27', 'Eco de la sombra', 'reinforce', 4, 2, null, 2, false, false, true),
  ('s1_26', 'Guardia del Sol', 'reinforce', 1, 3, null, 3, false, false, true),
  ('s1_27', 'Ariete de magma', 'unit', 1, 2, null, 4, false, false, true),
  ('s3_26', 'Jabalí de zarzas', 'unit', 3, 1, null, 3, false, false, true),
  ('s2_26', 'Martillo de marea', 'equip', 2, 2, null, 2, false, false, true),
  ('s1_31', 'Brasa del abismo', 'unit', 1, 1, 'abismo', 2, false, false, true),
  ('s1_32', 'Furia volcánica', 'unit', 1, 1, 'abismo', 3, false, false, true),
  ('s1_33', 'Señor de las brasas hundidas', 'unit', 1, 3, 'abismo', 6, false, false, true),
  ('s2_31', 'Medusa abisal', 'unit', 2, 1, 'abismo', 2, false, false, true),
  ('s2_32', 'Kraken dormido', 'unit', 2, 2, 'abismo', 5, false, false, true),
  ('s2_33', 'Profeta de las fosas', 'spell', 2, 2, 'abismo', 2, false, false, true),
  ('s3_31', 'Raíz ahogada', 'unit', 3, 1, 'abismo', 1, false, false, true),
  ('s3_32', 'Bestia de coral', 'unit', 3, 2, 'abismo', 4, false, false, true),
  ('s4_31', 'Acechador sin rostro', 'unit', 4, 2, 'abismo', 3, false, false, true),
  ('s4_32', 'Sombra del pozo', 'unit', 4, 1, 'abismo', 2, false, false, true),
  ('s4_33', 'La Fosa', 'unit', 4, 4, 'abismo', 7, false, false, true),
  ('s4_34', 'Llamada del abismo', 'spell', 4, 1, 'abismo', 2, false, false, true),
  ('s4_26', 'Sombra rencorosa', 'unit', 4, 2, null, 2, false, false, true),
  ('s4_23', 'Hurto del alma', 'spell', 4, 3, null, 7, false, true, true),
  ('s1_41', 'Cicatrices de alas', 'equip', 1, 2, null, 2, false, false, true),
  ('s1_42', 'Siniestro total', 'unit', 1, 2, null, 4, false, false, true),
  ('s1_43', 'Rey Calabaza', 'unit', 1, 3, null, 6, false, false, true),
  ('s2_41', 'Dama de la Gran Ola', 'unit', 2, 4, null, 6, false, false, true),
  ('s2_42', 'Último vals', 'unit', 2, 3, null, 3, false, false, true),
  ('s2_43', 'Mirada fija', 'spell', 2, 1, null, 2, false, false, true),
  ('s3_41', 'Durmiente de flores', 'unit', 3, 2, null, 4, false, false, true),
  ('s3_42', 'Cuervo tuerto', 'unit', 3, 3, null, 4, false, false, true),
  ('s3_43', 'Unicornio de la última luz', 'unit', 3, 4, null, 6, false, false, true),
  ('s4_41', 'Tejedora de pesadillas', 'unit', 4, 3, null, 4, false, false, true),
  ('s4_42', 'Ramo de despedida', 'spell', 4, 2, null, 1, false, false, true),
  ('s4_43', 'Catador de ultratumba', 'artifact', 4, 2, null, 3, false, false, true),
  ('s4_51', 'Polilla de medianoche', 'unit', 4, 1, null, 1, false, false, true),
  ('s4_52', 'Vidente de la penumbra', 'unit', 4, 1, null, 2, false, false, true),
  ('s4_53', 'Novicia del velo', 'unit', 4, 1, null, 2, false, false, true),
  ('s4_54', 'Gato de luna nueva', 'unit', 4, 1, null, 2, false, false, true),
  ('s4_55', 'Murciélago del eclipse', 'unit', 4, 1, null, 3, false, false, true),
  ('s4_56', 'Luciérnaga negra', 'unit', 4, 1, null, 1, false, false, true),
  ('s4_57', 'Doble sombrío', 'reinforce', 4, 1, null, 1, false, false, true),
  ('s4_58', 'Lectura de posos', 'spell', 4, 1, null, 0, false, false, true),
  ('s4_59', 'Marca de la luna', 'spell', 4, 1, null, 1, false, false, true),
  ('s4_60', 'Silencio de la vela', 'spell', 4, 1, null, 2, false, false, true),
  ('s4_61', 'Velo protector', 'spell', 4, 1, null, 1, false, false, true),
  ('s4_62', 'Recuerdo de sombra', 'spell', 4, 1, null, 2, false, false, true),
  ('s4_63', 'Pacto de medianoche', 'spell', 4, 1, null, 1, false, false, true),
  ('s4_64', 'Luna de sangre', 'spell', 4, 1, null, 2, false, false, true),
  ('s4_65', 'Ladrón de velas', 'unit', 4, 2, null, 3, false, false, true),
  ('s4_66', 'Danzante de la penumbra', 'unit', 4, 2, null, 3, false, false, true),
  ('s4_67', 'Oráculo menguante', 'unit', 4, 2, null, 4, false, false, true),
  ('s4_68', 'Monja del silencio', 'unit', 4, 2, null, 3, false, false, true),
  ('s4_69', 'Devoradora de sombras', 'unit', 4, 2, null, 3, false, false, true),
  ('s4_70', 'Pesadilla', 'spell', 4, 2, null, 2, false, false, true),
  ('s4_71', 'Destierro lunar', 'spell', 4, 2, null, 4, false, false, true),
  ('s4_72', 'Reflejo en el lago negro', 'spell', 4, 2, null, 3, false, false, true),
  ('s4_73', 'Luna creciente', 'spell', 4, 2, null, 3, false, false, true),
  ('s4_74', 'Eco del vacío', 'spell', 4, 2, null, 1, false, false, true),
  ('s4_75', 'Paso entre sombras', 'spell', 4, 2, null, 1, false, false, true),
  ('s4_76', 'Emboscada nocturna', 'spell', 4, 2, null, 3, false, false, true),
  ('s4_77', 'Ritual de la luna nueva', 'spell', 4, 2, null, 1, false, false, true),
  ('s4_78', 'Bibliotecaria sin rostro', 'unit', 4, 2, null, 4, false, false, true),
  ('s4_79', 'Acechador de Vesper', 'unit', 4, 2, null, 4, false, false, true),
  ('s4_80', 'Mensajera de la Reina', 'unit', 4, 2, null, 3, false, false, true),
  ('s4_81', 'Trato del Fiador', 'spell', 4, 2, null, 0, false, false, true),
  ('s4_82', 'Reunión de sombras', 'unit', 4, 2, null, 4, false, false, true),
  ('s4_83', 'Hoja de luna negra', 'equip', 4, 2, null, 2, false, false, true),
  ('s4_84', 'Gemelos del eclipse', 'unit', 4, 2, null, 5, false, false, true),
  ('s4_85', 'Contraluz', 'spell', 4, 2, null, 2, false, false, true),
  ('s4_86', 'Respuesta sombría', 'spell', 4, 2, null, 3, false, false, true),
  ('s4_87', 'El croupier ciego', 'unit', 4, 3, null, 5, false, false, true),
  ('s4_88', 'El Tahúr sin sombra', 'unit', 4, 3, null, 4, false, false, true),
  ('s4_89', 'Cazadora de eclipses', 'unit', 4, 3, null, 5, false, false, true),
  ('s4_90', 'Sacerdotisa de la luna negra', 'unit', 4, 3, null, 5, false, false, true),
  ('s4_91', 'Eclipse menor', 'spell', 4, 3, null, 4, false, false, true),
  ('s4_92', 'Medianoche', 'spell', 4, 3, null, 4, false, false, true),
  ('s4_93', 'Devorador de lunas', 'unit', 4, 3, null, 6, false, false, true),
  ('s4_94', 'Nigromante del velo', 'unit', 4, 3, null, 5, false, false, true),
  ('s4_95', 'Espejo de obsidiana', 'artifact', 4, 3, null, 5, false, false, true),
  ('s4_96', 'Mil ojos', 'spell', 4, 3, null, 3, false, false, true),
  ('s4_97', 'La Reina Velada', 'unit', 4, 4, null, 8, true, false, true),
  ('s4_98', 'Eclipse total', 'spell', 4, 4, null, 8, false, false, true),
  ('s4_99', 'El Ojo que no duerme', 'unit', 4, 4, null, 7, true, false, true),
  ('s4_100', 'El Velo del mundo', 'artifact', 4, 4, null, 5, false, false, true),
  ('s4_101', 'La Sombra del Tahúr', 'unit', 4, 4, null, 6, false, false, true)
on conflict (id) do update set name = excluded.name, type = excluded.type, suit = excluded.suit,
  rarity = excluded.rarity, set_id = excluded.set_id, cost = excluded.cost, is_foil = excluded.is_foil,
  is_full = excluded.is_full, collectible = excluded.collectible;

insert into public.shop_items (id, kind, price, data, art) values
  ('pack:sombras', 'pack', 130, '{"count": 5, "foil": 0.03, "full": 0.04, "guarantee": 2, "name": "Sobre de las sombras", "odds": [0.45, 0.4, 0.11, 0.04], "only_suit": 4, "suit": 4, "text": "5 cartas de la Casa de Eclipse · al menos 1 Rara"}'::jsonb, 's4_41')
on conflict (id) do nothing;

-- buy_pack(pack_id): el de 0032 con `only_suit` (sobre de una sola Casa).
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
  v_price   integer;
  v_bal     bigint;
  v_cards   jsonb := '[]'::jsonb;
  v_seen    text[] := '{}';
  v_dup     jsonb := public._cfg('dup_gold');
  v_back    bigint := 0;
  i integer; j integer;
  x double precision; acc double precision;
  rar integer; best integer;
  v_pool text[]; v_unowned text[]; v_all text[]; v_sp text[];
  v_pick text; v_foil boolean; v_full boolean;
  v_c integer; v_f integer; v_fa integer; v_new boolean; v_nv boolean; v_gold integer; v_rar integer;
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
  v_pfoil   := coalesce((v_d->>'foil')::double precision, 0.05);
  v_pfull   := coalesce((v_d->>'full')::double precision, 0.04);
  v_allfoil := coalesce((v_d->>'all_foil')::boolean, false);
  if v_allfoil then v_pfoil := 1; end if;
  if jsonb_typeof(v_d->'types') = 'array' then
    select array_agg(t) into v_types from jsonb_array_elements_text(v_d->'types') t;
  end if;

  -- se cobra primero (esto bloquea el monedero y serializa compras simultáneas)
  v_price := public._shop_price(v_item);
  v_bal := public._gold_add(v_me, -v_price, 'buy_pack', v_item.id);

  for i in 1..v_count loop
    -- rareza
    x := public._rand(); acc := 0; rar := 4;
    for j in 0..v_n_odds - 1 loop
      acc := acc + (v_odds->>j)::double precision;
      if x <= acc then rar := j + 1; exit; end if;
    end loop;
    if i = v_count and public._rand() < 0.2 then rar := least(4, rar + 1); end if;
    if i = v_count and v_guar is not null then
      select coalesce(max((e->>'rarity')::int), 0) into best from jsonb_array_elements(v_cards) e;
      if best < v_guar then rar := greatest(rar, v_guar); end if;
    end if;

    -- candidatas de esa rareza (sin repetir en el sobre) y cuáles aún no tienes
    select coalesce(array_agg(c.id order by c.id), '{}'),
           coalesce(array_agg(c.id order by c.id) filter (where coalesce(k.count, 0) = 0), '{}')
      into v_all, v_unowned
      from public.card_catalog c
      left join public.collections k on k.user_id = v_me and k.card_id = c.id
     where c.collectible and c.rarity = rar and not (c.id = any (v_seen))
       and (v_types is null or c.type = any (v_types)) and coalesce(c.set_id, '') = v_set and (v_only is null or c.suit = v_only);
    if coalesce(array_length(v_unowned, 1), 0) > 0 and public._rand() < 0.7 then v_pool := v_unowned; else v_pool := v_all; end if;
    if coalesce(array_length(v_pool, 1), 0) = 0 then
      -- cualquier rareza
      select coalesce(array_agg(c.id order by c.id), '{}') into v_pool
        from public.card_catalog c
       where c.collectible and not (c.id = any (v_seen)) and (v_types is null or c.type = any (v_types)) and coalesce(c.set_id, '') = v_set and (v_only is null or c.suit = v_only);
    end if;
    if coalesce(array_length(v_pool, 1), 0) = 0 then
      -- sobre con menos cartas distintas que `count`: se permiten repetidas
      select coalesce(array_agg(c.id order by c.id), '{}') into v_pool
        from public.card_catalog c
       where c.collectible and (v_types is null or c.type = any (v_types)) and coalesce(c.set_id, '') = v_set and (v_only is null or c.suit = v_only);
    end if;
    exit when coalesce(array_length(v_pool, 1), 0) = 0;
    -- el sobre prismático busca a propósito cartas con versión especial
    if v_special is not null and public._rand() < v_special then
      select coalesce(array_agg(c.id order by c.id), '{}') into v_sp
        from public.card_catalog c
       where c.collectible and (c.is_foil or c.is_full) and not (c.id = any (v_seen)) and coalesce(c.set_id, '') = v_set and (v_only is null or c.suit = v_only);
      if coalesce(array_length(v_sp, 1), 0) > 0 then v_pool := v_sp; end if;
    end if;

    v_pick := v_pool[public._rand_int(array_length(v_pool, 1))];
    v_seen := v_seen || v_pick;
    -- foil puede salir en cualquier carta coleccionable (como en el cliente, C.isFoil); is_foil solo marca las «destacadas» del prismático
    v_foil := v_allfoil or public._rand() < v_pfoil;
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
    v_cards := v_cards || jsonb_build_array(jsonb_build_object(
      'id', v_pick, 'new', v_new or v_nv, 'gold', v_gold, 'foil', v_foil, 'full', v_full, 'rarity', v_rar,
      'w', v_rar * 10 + (case when v_full then 2 else 0 end) + (case when v_foil then 1 else 0 end)));
  end loop;

  if v_back > 0 then v_bal := public._gold_add(v_me, v_back, 'pack_dupes', v_item.id); end if;
  -- de menos a más especial: la última carta es siempre la mejor
  select coalesce(jsonb_agg(e.e - 'w' order by (e.e->>'w')::int, e.n), '[]'::jsonb) into v_cards
    from jsonb_array_elements(v_cards) with ordinality as e(e, n);
  return jsonb_build_object('pack', v_item.id, 'price', v_price, 'cards', v_cards, 'gold_back', v_back, 'gold', v_bal);
end $$;
revoke all on function public.buy_pack(text) from public, anon, authenticated;
grant execute on function public.buy_pack(text) to authenticated;
