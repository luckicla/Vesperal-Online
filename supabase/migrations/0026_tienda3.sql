-- Vesperal Online · 0026 · Tienda 3: catálogo ampliado, categorías nuevas, destacados y temporadas
--
-- Se aplica DESPUÉS de 0023 (tienda 2) y 0024 (cosméticos en perfiles) y fusiona con ellas: nada de lo que ya había cambia de id
-- ni de precio (`on conflict do nothing`). Cambia el cliente (escena online_shop, ahora una tira horizontal por secciones).
--
-- Categorías nuevas (kind): poker_back (dorso de las cartas de póker), foil_style (estilo de foil por defecto de tus cartas:
-- foil | holo | poly | eclipse, los 4 de cardfx), nameplate (placa de nombre), entry_fx (efecto de entrada a la partida),
-- win_fx (efecto de victoria; los dos se componen con los efectos de ui/fx.lua) y phrase (frase de sala, solo texto).
-- Todas se compran con buy_item / buy_offer, se equipan con equip_cosmetic y se ven en get_cosmetics / get_profile / friends_list /
-- room_state (el objeto `cosmetics` de _cosmetics_json lleva ahora 11 claves).
--   profiles gana poker_back_item, foil_style_item, nameplate_item, entry_fx_item, win_fx_item, phrase_item.
--   equip_cosmetic(kind, item_id) acepta los 11 tipos: frame, title, card_back, emblem, background + los 6 nuevos.
--
-- get_shop() (rehecha) añade `featured` (3 ids destacados de la semana, deterministas: uno de marcos/fondos/placas, uno de dorsos/
-- foil y uno de efectos/emblemas/títulos, rareza >= 3) y `season` ({key, month}: invierno | primavera | verano | otono). Los
-- objetos con data.months solo se pueden comprar esos meses UTC (si no: not_available; `available` = false).
-- Rotación (determinista por fecha, como en 0023): ahora 4 ofertas del día (1 sobre + 3 sin sobre) y 4 de la semana. Los sobres
-- ya no salen en ofertas de cosméticos: el cliente los enseña solo como cartel hacia el Bazar. Lo ya publicado hoy no cambia.
-- Precios (oro del juego: una expedición da unas 150-500, tope 1500; 5000 al día): comunes 40-150, raros 150-300, míticos
-- 300-650, arcanos 800-1400; los lotes valen el 75 % de la suma de sus partes y se descuenta lo que ya tengas.

-- ---------------------------------------------------------------------------------------------
-- Esquema
-- ---------------------------------------------------------------------------------------------
do $$
declare v_con text;
begin
  for v_con in select c.conname from pg_constraint c
                where c.conrelid = 'public.shop_items'::regclass and c.contype = 'c' and pg_get_constraintdef(c.oid) like '%kind%' loop
    execute format('alter table public.shop_items drop constraint %I', v_con);
  end loop;
end $$;
alter table public.shop_items add constraint shop_items_kind_check
  check (kind in ('pack', 'deck', 'poker_deck', 'card_back', 'frame', 'title', 'emblem', 'background', 'bundle',
                  'poker_back', 'foil_style', 'nameplate', 'entry_fx', 'win_fx', 'phrase'));

alter table public.profiles
  add column if not exists poker_back_item text,
  add column if not exists foil_style_item text,
  add column if not exists nameplate_item  text,
  add column if not exists entry_fx_item   text,
  add column if not exists win_fx_item     text,
  add column if not exists phrase_item     text;

-- ---------------------------------------------------------------------------------------------
-- Catálogo nuevo (los precios y `active` los puede cambiar un administrador: `do nothing` no los pisa)
-- data: {name, text, rarity 1-4, suit 1-4 (opcional), since (fecha de alta: el cliente pone «Nuevo» 3 semanas), offer (false = nunca
-- en oferta), months (meses UTC en que se vende) y season (lotes de temporada), items (lotes)}
-- ---------------------------------------------------------------------------------------------
insert into public.shop_items (id, kind, price, data, art) values
  ('frame:laurel', 'frame', 240, '{"name": "Marco de laurel", "text": "Hojas de laurel para quien gana con calma.", "rarity": 2, "since": "2026-12-07"}'::jsonb, null),
  ('frame:hierro', 'frame', 240, '{"name": "Marco de hierro forjado", "text": "Remaches y hierro negro recién salido de la forja.", "rarity": 2, "since": "2026-12-07"}'::jsonb, null),
  ('frame:escarcha', 'frame', 260, '{"name": "Marco de escarcha", "text": "Cristales de hielo en cada esquina.", "rarity": 2, "suit": 2, "since": "2026-12-07"}'::jsonb, null),
  ('frame:hiedra', 'frame', 260, '{"name": "Marco de hiedra", "text": "Hiedra que trepa por tu retrato.", "rarity": 2, "suit": 3, "since": "2026-12-07"}'::jsonb, null),
  ('frame:dados', 'frame', 280, '{"name": "Marco de dados", "text": "Seis caras y ninguna trampa.", "rarity": 2, "since": "2026-12-07"}'::jsonb, null),
  ('frame:calaveras', 'frame', 420, '{"name": "Marco de calaveras", "text": "Pequeñas calaveras que sonríen.", "rarity": 3, "since": "2026-12-07"}'::jsonb, null),
  ('frame:luna_creciente', 'frame', 440, '{"name": "Marco de luna creciente", "text": "Una luna que crece alrededor de ti.", "rarity": 3, "suit": 4, "since": "2026-12-07"}'::jsonb, null),
  ('frame:corona_espinas', 'frame', 520, '{"name": "Marco de corona de espinas", "text": "La corona pesa, pero luce.", "rarity": 3, "suit": 3, "since": "2026-12-07"}'::jsonb, null),
  ('frame:color_real', 'frame', 500, '{"name": "Marco de color real", "text": "Cinco cartas del mismo palo, en oro.", "rarity": 3, "since": "2026-12-07"}'::jsonb, null),
  ('frame:tinta', 'frame', 460, '{"name": "Marco de tinta", "text": "Trazos de tinta que se mueven solos.", "rarity": 3, "since": "2026-12-07"}'::jsonb, null),
  ('frame:fenix', 'frame', 1100, '{"name": "Marco del fénix", "text": "Alas de fuego que renacen cada partida.", "rarity": 4, "suit": 1, "since": "2026-12-07"}'::jsonb, null),
  ('frame:eclipse_total', 'frame', 1300, '{"name": "Marco del eclipse total", "text": "El sol se apaga y tu retrato brilla.", "rarity": 4, "suit": 4, "since": "2026-12-07"}'::jsonb, null),
  ('title:recien_llegado', 'title', 60, '{"name": "Recién llegado", "text": "Todo el mundo empieza en la puerta.", "rarity": 1, "since": "2026-12-07", "offer": false}'::jsonb, null),
  ('title:jugador_mesa', 'title', 80, '{"name": "Jugador de mesa", "text": "Siempre hay un sitio libre.", "rarity": 1, "since": "2026-12-07", "offer": false}'::jsonb, null),
  ('title:amante_cartas', 'title', 100, '{"name": "Amante de las cartas", "text": "Una baraja en cada bolsillo.", "rarity": 1, "since": "2026-12-07", "offer": false}'::jsonb, null),
  ('title:coleccionista', 'title', 180, '{"name": "Coleccionista", "text": "Un hueco más en el álbum.", "rarity": 2, "since": "2026-12-07"}'::jsonb, null),
  ('title:cara_poker', 'title', 200, '{"name": "Cara de póker", "text": "Nadie sabe lo que llevas.", "rarity": 2, "since": "2026-12-07"}'::jsonb, null),
  ('title:rey_farol', 'title', 240, '{"name": "Rey del farol", "text": "Con dos cartas y mucha calma.", "rarity": 2, "since": "2026-12-07"}'::jsonb, null),
  ('title:mercader_sombras', 'title', 240, '{"name": "Mercader de sombras", "text": "Vendes lo que nadie quiere ver.", "rarity": 2, "suit": 4, "since": "2026-12-07"}'::jsonb, null),
  ('title:ultimo_farolero', 'title', 220, '{"name": "Último farolero", "text": "Mantienes la luz cuando todos se van.", "rarity": 2, "since": "2026-12-07"}'::jsonb, null),
  ('title:domador_foil', 'title', 400, '{"name": "Domador de foils", "text": "Brillas más que tus cartas.", "rarity": 3, "since": "2026-12-07"}'::jsonb, null),
  ('title:cazador_miticas', 'title', 420, '{"name": "Cazador de míticas", "text": "Las raras te huyen.", "rarity": 3, "since": "2026-12-07"}'::jsonb, null),
  ('title:full_ases', 'title', 380, '{"name": "Full de ases", "text": "Tres ases y una pareja que sobra.", "rarity": 3, "since": "2026-12-07"}'::jsonb, null),
  ('title:escalera_real', 'title', 520, '{"name": "Escalera real", "text": "De la Jota al As sin respirar.", "rarity": 3, "since": "2026-12-07"}'::jsonb, null),
  ('title:llama_eterna', 'title', 320, '{"name": "Llama eterna", "text": "Lo que arde en ti no se apaga.", "rarity": 3, "suit": 1, "since": "2026-12-07"}'::jsonb, null),
  ('title:el_ahogado', 'title', 320, '{"name": "El ahogado", "text": "Has vuelto del fondo del mar.", "rarity": 3, "suit": 2, "since": "2026-12-07"}'::jsonb, null),
  ('title:bruja_zarza', 'title', 320, '{"name": "Bruja de la zarza", "text": "Las espinas hablan en tu favor.", "rarity": 3, "suit": 3, "since": "2026-12-07"}'::jsonb, null),
  ('title:dama_luna_negra', 'title', 320, '{"name": "Dama de la luna negra", "text": "Solo sales cuando no hay luz.", "rarity": 3, "suit": 4, "since": "2026-12-07"}'::jsonb, null),
  ('title:maestro_baraja', 'title', 900, '{"name": "Maestro de la baraja", "text": "Conoces cada carta por el tacto.", "rarity": 4, "since": "2026-12-07"}'::jsonb, null),
  ('title:oraculo_mesa', 'title', 1000, '{"name": "Oráculo de la mesa", "text": "Ves la baza antes de que se juegue.", "rarity": 4, "since": "2026-12-07"}'::jsonb, null),
  ('title:leyenda_vesperal', 'title', 1400, '{"name": "Leyenda de Vesperal", "text": "Se cuentan historias de tus partidas.", "rarity": 4, "since": "2026-12-07"}'::jsonb, null),
  ('card_back:vela', 'card_back', 150, '{"name": "Dorso de vela", "text": "Una vela sola en la oscuridad.", "rarity": 1, "suit": 1, "since": "2026-12-07"}'::jsonb, null),
  ('card_back:ojo', 'card_back', 480, '{"name": "Dorso del ojo", "text": "Un ojo que nunca parpadea.", "rarity": 3, "suit": 4, "since": "2026-12-07"}'::jsonb, null),
  ('card_back:luna_tarot', 'card_back', 520, '{"name": "Dorso de tarot lunar", "text": "Fases de luna sobre azul noche.", "rarity": 3, "suit": 4, "since": "2026-12-07"}'::jsonb, null),
  ('card_back:calavera', 'card_back', 260, '{"name": "Dorso de calavera", "text": "Un aviso en cada carta.", "rarity": 2, "since": "2026-12-07"}'::jsonb, null),
  ('card_back:cartomante', 'card_back', 450, '{"name": "Dorso de la cartomante", "text": "Manos, velas y un ojo.", "rarity": 3, "since": "2026-12-07"}'::jsonb, null),
  ('card_back:rosa_vientos', 'card_back', 280, '{"name": "Dorso de rosa de los vientos", "text": "Siempre sabes dónde estás.", "rarity": 2, "suit": 2, "since": "2026-12-07"}'::jsonb, null),
  ('card_back:hielo', 'card_back', 280, '{"name": "Dorso de hielo", "text": "Escarcha sobre filigrana.", "rarity": 2, "suit": 2, "since": "2026-12-07"}'::jsonb, null),
  ('card_back:bosque', 'card_back', 280, '{"name": "Dorso del bosque", "text": "Árboles negros bajo la luna.", "rarity": 2, "suit": 3, "since": "2026-12-07"}'::jsonb, null),
  ('card_back:fenix', 'card_back', 900, '{"name": "Dorso del fénix", "text": "Renacer es lo tuyo.", "rarity": 4, "suit": 1, "since": "2026-12-07"}'::jsonb, null),
  ('card_back:abismo', 'card_back', 500, '{"name": "Dorso del abismo", "text": "Ecos desde el fondo del mar.", "rarity": 3, "suit": 2, "since": "2026-12-07"}'::jsonb, null),
  ('card_back:vesper', 'card_back', 250, '{"name": "Dorso de Vesper", "text": "El reverso clásico de la baraja.", "rarity": 2, "since": "2026-12-07"}'::jsonb, null),
  ('card_back:reloj', 'card_back', 460, '{"name": "Dorso del reloj de arena", "text": "El tiempo corre de tu lado.", "rarity": 3, "suit": 4, "since": "2026-12-07"}'::jsonb, null),
  ('poker_back:clasica', 'poker_back', 120, '{"name": "Dorso clásico de póker", "text": "Rojo y crema, como en el casino.", "rarity": 1, "since": "2026-12-07"}'::jsonb, null),
  ('poker_back:dorada', 'poker_back', 240, '{"name": "Dorso de la baraja dorada", "text": "El reverso de los Ases y Reyes dorados.", "rarity": 2, "suit": 1, "since": "2026-12-07"}'::jsonb, null),
  ('poker_back:hierro', 'poker_back', 240, '{"name": "Dorso de la baraja de hierro", "text": "Remaches y acero oscuro.", "rarity": 2, "suit": 3, "since": "2026-12-07"}'::jsonb, null),
  ('poker_back:bufon', 'poker_back', 260, '{"name": "Dorso de la baraja del bufón", "text": "Cascabeles y rombos.", "rarity": 2, "suit": 4, "since": "2026-12-07"}'::jsonb, null),
  ('poker_back:cristal', 'poker_back', 420, '{"name": "Dorso de la baraja de cristal", "text": "Frágil y deslumbrante.", "rarity": 3, "suit": 2, "since": "2026-12-07"}'::jsonb, null),
  ('poker_back:sangre', 'poker_back', 420, '{"name": "Dorso de la baraja de sangre", "text": "Rubíes y terciopelo.", "rarity": 3, "suit": 1, "since": "2026-12-07"}'::jsonb, null),
  ('poker_back:arcanos', 'poker_back', 440, '{"name": "Dorso de la baraja arcana", "text": "Símbolos que giran.", "rarity": 3, "suit": 4, "since": "2026-12-07"}'::jsonb, null),
  ('poker_back:ases_negros', 'poker_back', 260, '{"name": "Dorso de ases negros", "text": "Cuatro ases de sombra.", "rarity": 2, "suit": 4, "since": "2026-12-07"}'::jsonb, null),
  ('poker_back:fichas', 'poker_back', 140, '{"name": "Dorso de fichas", "text": "Pila de fichas de la casa.", "rarity": 1, "since": "2026-12-07"}'::jsonb, null),
  ('poker_back:cuatro_palos', 'poker_back', 450, '{"name": "Dorso de los cuatro palos", "text": "Ascuas, marea, zarza y eclipse.", "rarity": 3, "since": "2026-12-07"}'::jsonb, null),
  ('poker_back:comodin', 'poker_back', 480, '{"name": "Dorso del comodín", "text": "Un comodín que lo cambia todo.", "rarity": 3, "suit": 4, "since": "2026-12-07"}'::jsonb, null),
  ('poker_back:mesa_verde', 'poker_back', 140, '{"name": "Dorso de tapete verde", "text": "Fieltro y silencio.", "rarity": 1, "since": "2026-12-07"}'::jsonb, null),
  ('poker_back:real', 'poker_back', 900, '{"name": "Dorso real", "text": "Para una escalera real.", "rarity": 4, "since": "2026-12-07"}'::jsonb, null),
  ('emblem:corazon', 'emblem', 100, '{"name": "Emblema de corazón", "text": "Para quien juega con el corazón.", "rarity": 1, "since": "2026-12-07"}'::jsonb, null),
  ('emblem:escudo', 'emblem', 100, '{"name": "Emblema de escudo", "text": "Siempre cubierto.", "rarity": 1, "since": "2026-12-07"}'::jsonb, null),
  ('emblem:espada', 'emblem', 100, '{"name": "Emblema de espada", "text": "Corta y directa.", "rarity": 1, "since": "2026-12-07"}'::jsonb, null),
  ('emblem:espadas', 'emblem', 160, '{"name": "Emblema de espadas cruzadas", "text": "Duelista de pro.", "rarity": 2, "since": "2026-12-07"}'::jsonb, null),
  ('emblem:mana', 'emblem', 120, '{"name": "Emblema de maná", "text": "Una gota de maná morado.", "rarity": 1, "suit": 4, "since": "2026-12-07"}'::jsonb, null),
  ('emblem:ficha', 'emblem', 120, '{"name": "Emblema de ficha", "text": "La ficha de la casa.", "rarity": 1, "since": "2026-12-07"}'::jsonb, null),
  ('emblem:moneda', 'emblem', 100, '{"name": "Emblema de moneda", "text": "Oro que brilla.", "rarity": 1, "since": "2026-12-07"}'::jsonb, null),
  ('emblem:cofre', 'emblem', 180, '{"name": "Emblema de cofre", "text": "Lo mejor se guarda cerrado.", "rarity": 2, "since": "2026-12-07"}'::jsonb, null),
  ('emblem:libro', 'emblem', 160, '{"name": "Emblema de libro", "text": "Una historia por contar.", "rarity": 2, "since": "2026-12-07"}'::jsonb, null),
  ('emblem:luna', 'emblem', 180, '{"name": "Emblema de luna", "text": "La luna siempre mira.", "rarity": 2, "suit": 4, "since": "2026-12-07"}'::jsonb, null),
  ('emblem:carta', 'emblem', 100, '{"name": "Emblema de carta", "text": "Una carta bajo la manga.", "rarity": 1, "since": "2026-12-07"}'::jsonb, null),
  ('emblem:mazo', 'emblem', 100, '{"name": "Emblema de mazo", "text": "Cuarenta cartas y una idea.", "rarity": 1, "since": "2026-12-07"}'::jsonb, null),
  ('emblem:dado', 'emblem', 110, '{"name": "Emblema de dado", "text": "La suerte, en seis caras.", "rarity": 1, "since": "2026-12-07"}'::jsonb, null),
  ('emblem:cubilete', 'emblem', 170, '{"name": "Emblema de cubilete", "text": "Agita antes de tirar.", "rarity": 2, "since": "2026-12-07"}'::jsonb, null),
  ('emblem:comodin', 'emblem', 180, '{"name": "Emblema de comodín", "text": "Vale por cualquier carta.", "rarity": 2, "suit": 4, "since": "2026-12-07"}'::jsonb, null),
  ('emblem:farol', 'emblem', 110, '{"name": "Emblema de farol", "text": "Una luz para el camino.", "rarity": 1, "suit": 1, "since": "2026-12-07"}'::jsonb, null),
  ('emblem:reloj', 'emblem', 110, '{"name": "Emblema de reloj", "text": "El tiempo es oro.", "rarity": 1, "since": "2026-12-07"}'::jsonb, null),
  ('emblem:pluma', 'emblem', 110, '{"name": "Emblema de pluma", "text": "Firma tus victorias.", "rarity": 1, "since": "2026-12-07"}'::jsonb, null),
  ('emblem:sello', 'emblem', 170, '{"name": "Emblema de sello", "text": "Lacrado con cera roja.", "rarity": 2, "since": "2026-12-07"}'::jsonb, null),
  ('emblem:grimorio', 'emblem', 190, '{"name": "Emblema de grimorio", "text": "Páginas que susurran.", "rarity": 2, "suit": 4, "since": "2026-12-07"}'::jsonb, null),
  ('emblem:caliz', 'emblem', 180, '{"name": "Emblema de cáliz", "text": "Brindis por el vencedor.", "rarity": 2, "since": "2026-12-07"}'::jsonb, null),
  ('emblem:lente', 'emblem', 170, '{"name": "Emblema de lente", "text": "Nada se te escapa.", "rarity": 2, "since": "2026-12-07"}'::jsonb, null),
  ('emblem:estandarte', 'emblem', 170, '{"name": "Emblema de estandarte", "text": "Tu bandera en la mesa.", "rarity": 2, "since": "2026-12-07"}'::jsonb, null),
  ('emblem:cascabel', 'emblem', 170, '{"name": "Emblema de cascabel", "text": "Suena antes de llegar.", "rarity": 2, "since": "2026-12-07"}'::jsonb, null),
  ('emblem:balanza', 'emblem', 120, '{"name": "Emblema de balanza", "text": "Todo tiene su precio.", "rarity": 1, "since": "2026-12-07"}'::jsonb, null),
  ('emblem:semilla', 'emblem', 110, '{"name": "Emblema de semilla", "text": "Algo va a crecer.", "rarity": 1, "suit": 3, "since": "2026-12-07"}'::jsonb, null),
  ('emblem:sal', 'emblem', 110, '{"name": "Emblema de sal", "text": "Un puñado de mar.", "rarity": 1, "suit": 2, "since": "2026-12-07"}'::jsonb, null),
  ('emblem:brasa', 'emblem', 110, '{"name": "Emblema de brasa", "text": "Una brasa que aguanta.", "rarity": 1, "suit": 1, "since": "2026-12-07"}'::jsonb, null),
  ('emblem:cuerno', 'emblem', 330, '{"name": "Emblema de cuerno", "text": "Llama a la mesa.", "rarity": 3, "since": "2026-12-07"}'::jsonb, null),
  ('emblem:centinela', 'emblem', 320, '{"name": "Emblema de centinela", "text": "Nunca baja la guardia.", "rarity": 3, "since": "2026-12-07"}'::jsonb, null),
  ('emblem:venda', 'emblem', 340, '{"name": "Emblema de venda", "text": "Juegas a ciegas y ganas.", "rarity": 3, "suit": 4, "since": "2026-12-07"}'::jsonb, null),
  ('emblem:pagina', 'emblem', 330, '{"name": "Emblema de página", "text": "La página que falta.", "rarity": 3, "since": "2026-12-07"}'::jsonb, null),
  ('emblem:gema', 'emblem', 190, '{"name": "Emblema de gema", "text": "Una piedra que vale una baza.", "rarity": 2, "since": "2026-12-07"}'::jsonb, null),
  ('emblem:flor', 'emblem', 120, '{"name": "Emblema de flor", "text": "Una flor entre espinas.", "rarity": 1, "suit": 3, "since": "2026-12-07"}'::jsonb, null),
  ('background:campo_duelo', 'background', 300, '{"name": "Campo de duelo", "text": "Donde se decide todo.", "rarity": 2, "since": "2026-12-07"}'::jsonb, null),
  ('background:mapa_expedicion', 'background', 300, '{"name": "Mapa de la expedición", "text": "El camino que aún no has andado.", "rarity": 2, "since": "2026-12-07"}'::jsonb, null),
  ('background:hoguera', 'background', 320, '{"name": "Hoguera del descanso", "text": "Calor y silencio.", "rarity": 2, "suit": 1, "since": "2026-12-07"}'::jsonb, null),
  ('background:antesala', 'background', 320, '{"name": "Antesala de la expedición", "text": "Todo listo para partir.", "rarity": 2, "since": "2026-12-07"}'::jsonb, null),
  ('background:apertura', 'background', 380, '{"name": "La sala de aperturas", "text": "Donde se rompen los sellos.", "rarity": 3, "since": "2026-12-07"}'::jsonb, null),
  ('background:fin_camino', 'background', 320, '{"name": "Fin del camino", "text": "Cuentas hechas y oro en la mesa.", "rarity": 2, "since": "2026-12-07"}'::jsonb, null),
  ('background:sala_guia', 'background', 300, '{"name": "Sala de la guía", "text": "Libros, velas y una voz amiga.", "rarity": 2, "since": "2026-12-07"}'::jsonb, null),
  ('background:taller', 'background', 280, '{"name": "El taller", "text": "Herramientas, frascos y engranajes.", "rarity": 1, "since": "2026-12-07"}'::jsonb, null),
  ('background:hoguera_noche', 'background', 400, '{"name": "Hoguera en la noche", "text": "Una hoguera en el camino.", "rarity": 3, "suit": 1, "since": "2026-12-07"}'::jsonb, null),
  ('background:mesa_poker', 'background', 420, '{"name": "Mesa de póker", "text": "Fieltro, fichas y una sola lámpara.", "rarity": 3, "since": "2026-12-07"}'::jsonb, null),
  ('background:taberna_tahures', 'background', 420, '{"name": "Taberna de tahúres", "text": "Humo, risas y cartas marcadas.", "rarity": 3, "since": "2026-12-07"}'::jsonb, null),
  ('background:cripta', 'background', 440, '{"name": "La cripta", "text": "Ahí abajo también se juega.", "rarity": 3, "suit": 4, "since": "2026-12-07"}'::jsonb, null),
  ('background:faro', 'background', 340, '{"name": "El faro", "text": "Una luz para los que juegan de noche.", "rarity": 2, "suit": 2, "since": "2026-12-07"}'::jsonb, null),
  ('background:biblioteca_prohibida', 'background', 460, '{"name": "Biblioteca prohibida", "text": "Los libros susurran tu nombre.", "rarity": 3, "suit": 4, "since": "2026-12-07"}'::jsonb, null),
  ('background:salon_trono', 'background', 900, '{"name": "Salón del trono", "text": "Para quien manda en la mesa.", "rarity": 4, "since": "2026-12-07"}'::jsonb, null),
  ('background:mercado_nocturno', 'background', 340, '{"name": "Mercado nocturno", "text": "Faroles, puestos y secretos.", "rarity": 2, "since": "2026-12-07"}'::jsonb, null),
  ('background:mar_estrellas', 'background', 1000, '{"name": "Mar de estrellas", "text": "Un océano que es cielo.", "rarity": 4, "suit": 2, "since": "2026-12-07"}'::jsonb, null),
  ('nameplate:madera', 'nameplate', 120, '{"name": "Placa de madera", "text": "Madera de taberna con clavos.", "rarity": 1, "since": "2026-12-07"}'::jsonb, null),
  ('nameplate:hierro', 'nameplate', 140, '{"name": "Placa de hierro", "text": "Acero sin adornos.", "rarity": 1, "since": "2026-12-07"}'::jsonb, null),
  ('nameplate:pergamino', 'nameplate', 140, '{"name": "Placa de pergamino", "text": "Papel viejo y letra firme.", "rarity": 1, "since": "2026-12-07"}'::jsonb, null),
  ('nameplate:oro', 'nameplate', 260, '{"name": "Placa de oro", "text": "Filigrana dorada y reflejos.", "rarity": 2, "since": "2026-12-07"}'::jsonb, null),
  ('nameplate:brasas', 'nameplate', 280, '{"name": "Placa de brasas", "text": "Ceniza caliente con vetas rojas.", "rarity": 2, "suit": 1, "since": "2026-12-07"}'::jsonb, null),
  ('nameplate:marea', 'nameplate', 280, '{"name": "Placa de marea", "text": "Nácar y espuma.", "rarity": 2, "suit": 2, "since": "2026-12-07"}'::jsonb, null),
  ('nameplate:zarza', 'nameplate', 280, '{"name": "Placa de zarza", "text": "Madera, espinas y flores.", "rarity": 2, "suit": 3, "since": "2026-12-07"}'::jsonb, null),
  ('nameplate:eclipse', 'nameplate', 280, '{"name": "Placa de eclipse", "text": "Una luna negra con corona.", "rarity": 2, "suit": 4, "since": "2026-12-07"}'::jsonb, null),
  ('nameplate:cartomante', 'nameplate', 440, '{"name": "Placa de la cartomante", "text": "Cartas y velas encendidas.", "rarity": 3, "since": "2026-12-07"}'::jsonb, null),
  ('nameplate:vidriera', 'nameplate', 420, '{"name": "Placa de vidriera", "text": "Luz de colores sobre tu nombre.", "rarity": 3, "since": "2026-12-07"}'::jsonb, null),
  ('nameplate:arcana', 'nameplate', 800, '{"name": "Placa arcana", "text": "Símbolos que giran.", "rarity": 4, "suit": 4, "since": "2026-12-07"}'::jsonb, null),
  ('nameplate:corona', 'nameplate', 900, '{"name": "Placa de la corona", "text": "Para quien manda.", "rarity": 4, "since": "2026-12-07"}'::jsonb, null),
  ('foil_style:foil', 'foil_style', 350, '{"name": "Foil clásico", "text": "Tus cartas con foil, sin estilo propio, brillan como el foil de siempre.", "rarity": 2, "suit": 1, "since": "2026-12-07"}'::jsonb, null),
  ('foil_style:holo', 'foil_style', 550, '{"name": "Foil holográfico", "text": "Tus cartas con foil, sin estilo propio, brillan en holograma.", "rarity": 3, "suit": 2, "since": "2026-12-07"}'::jsonb, null),
  ('foil_style:poly', 'foil_style', 600, '{"name": "Foil polícromo", "text": "Tus cartas con foil, sin estilo propio, brillan en todos los colores.", "rarity": 3, "suit": 3, "since": "2026-12-07"}'::jsonb, null),
  ('foil_style:eclipse', 'foil_style', 900, '{"name": "Foil de eclipse", "text": "Tus cartas con foil, sin estilo propio, brillan con polvo de estrellas.", "rarity": 4, "suit": 4, "since": "2026-12-07"}'::jsonb, null),
  ('entry_fx:brasas', 'entry_fx', 300, '{"name": "Entrada de brasas", "text": "Una lluvia de brasas al empezar la partida.", "rarity": 2, "suit": 1, "since": "2026-12-07"}'::jsonb, null),
  ('entry_fx:marea', 'entry_fx', 300, '{"name": "Entrada de marea", "text": "Ondas de agua que se abren al empezar la partida.", "rarity": 2, "suit": 2, "since": "2026-12-07"}'::jsonb, null),
  ('entry_fx:zarza', 'entry_fx', 300, '{"name": "Entrada de zarzas", "text": "Hojas y chispas verdes que llegan a tu sitio.", "rarity": 2, "suit": 3, "since": "2026-12-07"}'::jsonb, null),
  ('entry_fx:eclipse', 'entry_fx', 550, '{"name": "Entrada de eclipse", "text": "La sala se oscurece y la luz vuelve a ti.", "rarity": 3, "suit": 4, "since": "2026-12-07"}'::jsonb, null),
  ('entry_fx:rayo', 'entry_fx', 600, '{"name": "Entrada con rayo", "text": "Un rayo cae en tu sitio.", "rarity": 3, "since": "2026-12-07"}'::jsonb, null),
  ('entry_fx:estrellas', 'entry_fx', 520, '{"name": "Lluvia de estrellas", "text": "Estrellas doradas al sentarte a la mesa.", "rarity": 3, "since": "2026-12-07"}'::jsonb, null),
  ('win_fx:confeti', 'win_fx', 300, '{"name": "Lluvia de confeti", "text": "Confeti de colores al ganar.", "rarity": 2, "since": "2026-12-07"}'::jsonb, null),
  ('win_fx:ondas', 'win_fx', 340, '{"name": "Ondas de la marea", "text": "Anillos de agua que se expanden al ganar.", "rarity": 2, "suit": 2, "since": "2026-12-07"}'::jsonb, null),
  ('win_fx:fuegos', 'win_fx', 500, '{"name": "Fuegos artificiales", "text": "Estallidos dorados y rojos al ganar.", "rarity": 3, "suit": 1, "since": "2026-12-07"}'::jsonb, null),
  ('win_fx:corona_brasas', 'win_fx', 520, '{"name": "Corona de brasas", "text": "Un anillo de brasas se cierra sobre ti al ganar.", "rarity": 3, "suit": 1, "since": "2026-12-07"}'::jsonb, null),
  ('win_fx:tormenta', 'win_fx', 560, '{"name": "Tormenta de rayos", "text": "Rayos y temblor al ganar.", "rarity": 3, "since": "2026-12-07"}'::jsonb, null),
  ('win_fx:eclipse_final', 'win_fx', 900, '{"name": "Eclipse final", "text": "La pantalla se oscurece y estalla la luz al ganar.", "rarity": 4, "suit": 4, "since": "2026-12-07"}'::jsonb, null),
  ('phrase:buena_baza', 'phrase', 40, '{"name": "¡Buena baza!", "text": "Se muestra bajo tu nombre en tu perfil.", "rarity": 1, "since": "2026-12-07", "offer": false}'::jsonb, null),
  ('phrase:que_gane_mejor', 'phrase', 40, '{"name": "¡Que gane el mejor!", "text": "Se muestra bajo tu nombre en tu perfil.", "rarity": 1, "since": "2026-12-07", "offer": false}'::jsonb, null),
  ('phrase:baraja_cuidado', 'phrase', 40, '{"name": "Barajad con cuidado.", "text": "Se muestra bajo tu nombre en tu perfil.", "rarity": 1, "since": "2026-12-07", "offer": false}'::jsonb, null),
  ('phrase:suerte_buscas', 'phrase', 50, '{"name": "La suerte es de quien la busca.", "text": "Se muestra bajo tu nombre en tu perfil.", "rarity": 1, "since": "2026-12-07", "offer": false}'::jsonb, null),
  ('phrase:hoy_afortunado', 'phrase', 50, '{"name": "Hoy me siento afortunado.", "text": "Se muestra bajo tu nombre en tu perfil.", "rarity": 1, "since": "2026-12-07", "offer": false}'::jsonb, null),
  ('phrase:solo_baza', 'phrase', 50, '{"name": "No me mires así, es solo una baza.", "text": "Se muestra bajo tu nombre en tu perfil.", "rarity": 1, "since": "2026-12-07", "offer": false}'::jsonb, null),
  ('phrase:cartas_no_mienten', 'phrase', 50, '{"name": "Las cartas no mienten.", "text": "Se muestra bajo tu nombre en tu perfil.", "rarity": 1, "since": "2026-12-07", "offer": false}'::jsonb, null),
  ('phrase:una_mas', 'phrase', 50, '{"name": "Una más y me voy a dormir.", "text": "Se muestra bajo tu nombre en tu perfil.", "rarity": 1, "since": "2026-12-07", "offer": false}'::jsonb, null),
  ('phrase:espectaculo', 'phrase', 60, '{"name": "Que empiece el espectáculo.", "text": "Se muestra bajo tu nombre en tu perfil.", "rarity": 1, "since": "2026-12-07", "offer": false}'::jsonb, null),
  ('phrase:as_manga', 'phrase', 70, '{"name": "Tengo un as en la manga.", "text": "Se muestra bajo tu nombre en tu perfil.", "rarity": 2, "since": "2026-12-07", "offer": false}'::jsonb, null),
  ('phrase:cuidado_eclipse', 'phrase', 70, '{"name": "Cuidado con el eclipse.", "text": "Se muestra bajo tu nombre en tu perfil.", "rarity": 2, "since": "2026-12-07", "offer": false}'::jsonb, null),
  ('phrase:casa_invita', 'phrase', 80, '{"name": "La casa invita... a perder.", "text": "Se muestra bajo tu nombre en tu perfil.", "rarity": 2, "since": "2026-12-07", "offer": false}'::jsonb, null),
  ('phrase:brindo', 'phrase', 50, '{"name": "Brindo por una buena partida.", "text": "Se muestra bajo tu nombre en tu perfil.", "rarity": 1, "since": "2026-12-07", "offer": false}'::jsonb, null),
  ('phrase:todo_cartas', 'phrase', 50, '{"name": "Todo está en las cartas.", "text": "Se muestra bajo tu nombre en tu perfil.", "rarity": 1, "since": "2026-12-07", "offer": false}'::jsonb, null),
  ('phrase:mazo_habla', 'phrase', 60, '{"name": "Mi mazo habla por mí.", "text": "Se muestra bajo tu nombre en tu perfil.", "rarity": 1, "since": "2026-12-07", "offer": false}'::jsonb, null),
  ('phrase:comodin', 'phrase', 70, '{"name": "Nunca subestimes a un comodín.", "text": "Se muestra bajo tu nombre en tu perfil.", "rarity": 2, "since": "2026-12-07", "offer": false}'::jsonb, null),
  ('phrase:noche_corta', 'phrase', 50, '{"name": "A jugar, que la noche es corta.", "text": "Se muestra bajo tu nombre en tu perfil.", "rarity": 1, "since": "2026-12-07", "offer": false}'::jsonb, null),
  ('phrase:rie_ultimo', 'phrase', 80, '{"name": "El que ríe el último, sube la apuesta.", "text": "Se muestra bajo tu nombre en tu perfil.", "rarity": 2, "since": "2026-12-07", "offer": false}'::jsonb, null),
  ('phrase:arda_mesa', 'phrase', 80, '{"name": "Que arda la mesa.", "text": "Se muestra bajo tu nombre en tu perfil.", "rarity": 2, "since": "2026-12-07", "offer": false}'::jsonb, null),
  ('phrase:sin_piedad', 'phrase', 80, '{"name": "Sin prisa, sin piedad.", "text": "Se muestra bajo tu nombre en tu perfil.", "rarity": 2, "since": "2026-12-07", "offer": false}'::jsonb, null),
  ('phrase:flores', 'phrase', 50, '{"name": "Flores para el vencedor.", "text": "Se muestra bajo tu nombre en tu perfil.", "rarity": 1, "since": "2026-12-07", "offer": false}'::jsonb, null),
  ('phrase:respira', 'phrase', 60, '{"name": "Respira. Baraja. Gana.", "text": "Se muestra bajo tu nombre en tu perfil.", "rarity": 1, "since": "2026-12-07", "offer": false}'::jsonb, null),
  ('phrase:baza_mia', 'phrase', 40, '{"name": "Esta baza es mía.", "text": "Se muestra bajo tu nombre en tu perfil.", "rarity": 1, "since": "2026-12-07", "offer": false}'::jsonb, null),
  ('phrase:gracias_partida', 'phrase', 40, '{"name": "Gracias por la partida.", "text": "Se muestra bajo tu nombre en tu perfil.", "rarity": 1, "since": "2026-12-07", "offer": false}'::jsonb, null),
  ('bundle:poker_noche', 'bundle', 1230, '{"name": "Noche de póker", "text": "Dorsos de póker, marco de color real, ficha, título y mesa verde.", "rarity": 3, "since": "2026-12-07", "items": ["poker_back:ases_negros", "poker_back:fichas", "frame:color_real", "emblem:ficha", "title:cara_poker", "background:mesa_poker"]}'::jsonb, null),
  ('bundle:foil_total', 'bundle', 2100, '{"name": "Colección de foils", "text": "Los cuatro estilos de foil y el título de domador.", "rarity": 4, "since": "2026-12-07", "items": ["foil_style:foil", "foil_style:holo", "foil_style:poly", "foil_style:eclipse", "title:domador_foil"]}'::jsonb, null),
  ('bundle:espectaculo', 'bundle', 1640, '{"name": "Gran espectáculo", "text": "Entradas y victorias con rayos, estrellas y fuegos.", "rarity": 3, "since": "2026-12-07", "items": ["entry_fx:rayo", "entry_fx:estrellas", "win_fx:fuegos", "win_fx:tormenta"]}'::jsonb, null),
  ('bundle:cartomante', 'bundle', 1620, '{"name": "Cartomante completa", "text": "Marco, dorso, placa, título, lente y biblioteca.", "rarity": 3, "since": "2026-12-07", "items": ["frame:cartomante", "card_back:cartomante", "nameplate:cartomante", "title:cartomante", "emblem:lente", "background:biblioteca"]}'::jsonb, null),
  ('bundle:fenix', 'bundle', 2360, '{"name": "Lote del fénix", "text": "Marco, dorso, título y corona de brasas del fénix.", "rarity": 4, "suit": 1, "since": "2026-12-07", "items": ["frame:fenix", "card_back:fenix", "title:llama_eterna", "win_fx:corona_brasas", "entry_fx:brasas"]}'::jsonb, null),
  ('bundle:principiante', 'bundle', 270, '{"name": "Primeros pasos", "text": "Un título, un emblema, una placa y una frase para estrenar perfil.", "rarity": 1, "since": "2026-12-07", "items": ["title:recien_llegado", "emblem:carta", "nameplate:madera", "phrase:buena_baza", "phrase:gracias_partida"]}'::jsonb, null),
  ('bundle:coleccionista', 'bundle', 1060, '{"name": "Lote del coleccionista", "text": "Título, emblemas, placa de oro y el cofre del tesoro.", "rarity": 3, "since": "2026-12-07", "items": ["title:coleccionista", "emblem:libro", "emblem:cofre", "emblem:gema", "nameplate:oro", "background:tesoro"]}'::jsonb, null),
  ('bundle:invierno', 'bundle', 950, '{"name": "Paquete de invierno", "text": "Solo de diciembre a febrero: escarcha, hielo y ondas de la marea.", "rarity": 3, "suit": 2, "since": "2026-12-07", "months": [12, 1, 2], "season": "invierno", "items": ["frame:escarcha", "card_back:hielo", "nameplate:marea", "emblem:sal", "win_fx:ondas"]}'::jsonb, null),
  ('bundle:primavera', 'bundle', 930, '{"name": "Paquete de primavera", "text": "Solo de marzo a mayo: hiedra, bosque y flores.", "rarity": 3, "suit": 3, "since": "2026-12-07", "months": [3, 4, 5], "season": "primavera", "items": ["frame:hiedra", "card_back:bosque", "nameplate:zarza", "emblem:flor", "entry_fx:zarza"]}'::jsonb, null),
  ('bundle:verano', 'bundle', 960, '{"name": "Paquete de verano", "text": "Solo de junio a agosto: laurel, velas y fuegos artificiales.", "rarity": 3, "suit": 1, "since": "2026-12-07", "months": [6, 7, 8], "season": "verano", "items": ["frame:laurel", "card_back:vela", "nameplate:brasas", "emblem:farol", "win_fx:fuegos"]}'::jsonb, null),
  ('bundle:otono', 'bundle', 910, '{"name": "Paquete de otoño", "text": "Solo de septiembre a noviembre: tinta, rosa de los vientos y semillas.", "rarity": 3, "suit": 3, "since": "2026-12-07", "months": [9, 10, 11], "season": "otono", "items": ["frame:tinta", "card_back:rosa_vientos", "nameplate:pergamino", "emblem:semilla", "title:ultimo_farolero"]}'::jsonb, null)
on conflict (id) do nothing;

-- ---------------------------------------------------------------------------------------------
-- Cosméticos equipados: 11 tipos
-- ---------------------------------------------------------------------------------------------
create or replace function public._cosmetics_json(p_user uuid) returns jsonb
language sql stable security definer set search_path = public, extensions as $$
  select jsonb_build_object('frame', p.frame_item, 'title', p.title_item, 'card_back', p.card_back_item,
                            'emblem', p.emblem_item, 'background', p.background_item,
                            'poker_back', p.poker_back_item, 'foil_style', p.foil_style_item, 'nameplate', p.nameplate_item,
                            'entry_fx', p.entry_fx_item, 'win_fx', p.win_fx_item, 'phrase', p.phrase_item)
    from public.profiles p where p.id = p_user
$$;

create or replace function public.equip_cosmetic(kind text, item_id text default null) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_me   uuid := public._uid();
  v_kind text := lower(btrim(coalesce(equip_cosmetic.kind, '')));
  v_item text := nullif(btrim(coalesce(equip_cosmetic.item_id, '')), '');
  v_inv  public.inventory%rowtype;
begin
  if v_kind not in ('frame', 'title', 'card_back', 'emblem', 'background',
                    'poker_back', 'foil_style', 'nameplate', 'entry_fx', 'win_fx', 'phrase') then
    raise exception 'invalid_kind';
  end if;
  select * into v_inv from public.inventory i where i.user_id = v_me for update;
  if not found then raise exception 'not_found'; end if;
  if v_item is not null and (left(v_item, length(v_kind) + 1) <> v_kind || ':'
      or not coalesce((v_inv.cosmetics->'owned'->v_kind->>v_item)::boolean, false)) then
    raise exception 'not_owned';
  end if;
  -- el nombre de la columna sale de la lista de arriba (nunca del cliente)
  execute format('update public.profiles p set %I = $1 where p.id = $2', v_kind || '_item') using v_item, v_me;
  update public.inventory i
     set cosmetics = jsonb_set(jsonb_set(i.cosmetics, '{equipped}', coalesce(i.cosmetics->'equipped', '{}'::jsonb), true),
                               array['equipped', v_kind], coalesce(to_jsonb(v_item), 'null'::jsonb), true)
   where i.user_id = v_me;
  return jsonb_build_object('kind', v_kind, 'item', v_item, 'equipped', public._cosmetics_json(v_me));
end $$;

-- ---------------------------------------------------------------------------------------------
-- Temporadas y destacados
-- ---------------------------------------------------------------------------------------------
-- ¿Se vende ahora? Sin data.months siempre; con months (meses UTC 1-12) solo esos meses.
create or replace function public._shop_in_season(p_data jsonb) returns boolean
language sql stable security definer set search_path = public, extensions as $$
  select case when jsonb_typeof(p_data->'months') = 'array'
              then exists (select 1 from jsonb_array_elements_text(p_data->'months') m
                            where m ~ '^[0-9]+$' and m::int = extract(month from (now() at time zone 'utc'))::int)
              else true end
$$;

create or replace function public._shop_season_key(p_month integer) returns text
language sql immutable as $$
  select case when p_month in (12, 1, 2) then 'invierno' when p_month in (3, 4, 5) then 'primavera'
              when p_month in (6, 7, 8) then 'verano' else 'otono' end
$$;

-- Tres destacados de la semana (deterministas por fecha): uno visual (marco, fondo o placa), uno de cartas (dorso o foil) y uno
-- de efectos, emblemas o títulos; siempre de rareza 3 o 4, sin repetir y en temporada.
create or replace function public._shop_featured(p_day date) returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare
  v_week date := date_trunc('week', p_day::timestamp)::date;
  v_out  jsonb := '[]'::jsonb;
  v_ids  text[] := '{}';
  v_id   text;
  v_grp  text[];
  v_groups text[] := array['frame,background,nameplate', 'card_back,poker_back,foil_style', 'entry_fx,win_fx,emblem,title'];
  g text;
begin
  foreach g in array v_groups loop
    v_grp := string_to_array(g, ',');
    select s.id into v_id from public.shop_items s
     where s.kind = any (v_grp) and s.price > 0 and coalesce((s.data->>'rarity')::int, 1) >= 3
       and coalesce(s.data->>'active', 'true') <> 'false' and public._shop_in_season(s.data)
       and not (s.id = any (v_ids))
     order by md5('f:' || v_week::text || s.id), s.id
     limit 1;
    if v_id is not null then v_ids := v_ids || v_id; v_out := v_out || to_jsonb(v_id); end if;
  end loop;
  return v_out;
end $$;

-- Siguiente candidato de la rotación (como en 0023, pero sin objetos fuera de temporada ni lotes)
create or replace function public._shop_pick(p_seed text, p_kinds text[], p_exclude text[]) returns text
language sql stable security definer set search_path = public, extensions as $$
  select s.id from public.shop_items s
   where s.kind = any (p_kinds) and s.price > 0
     and coalesce(s.data->>'active', 'true') <> 'false' and coalesce(s.data->>'offer', 'true') <> 'false'
     and public._shop_in_season(s.data)
     and not (s.id = any (p_exclude))
   order by md5(p_seed || s.id), s.id
   limit 1
$$;

-- Rotación de un día (función pura del catálogo y de la fecha): 4 ofertas del día (1 sobre + 3 sin sobre) y 4 de la semana
create or replace function public._shop_compute(p_day date) returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare
  v_week   date := date_trunc('week', p_day::timestamp)::date;
  v_wk     jsonb;
  v_daily  jsonb := '[]'::jsonb;
  v_ids    text[] := '{}';
  v_id     text;
  v_cos    text[] := array['frame', 'title', 'card_back', 'emblem', 'background', 'poker_back', 'foil_style', 'nameplate', 'entry_fx', 'win_fx'];
  v_kinds  text[];
  v_bundle text;
  v_seed   text;
  i integer;
begin
  -- semana: se reutiliza la ya publicada (aunque el catálogo haya cambiado entre días)
  select r.items->'weekly' into v_wk from public.shop_rotation r where r.day = v_week and r.items ? 'weekly';
  if v_wk is null then
    v_wk := '[]'::jsonb;
    v_seed := 'w:' || v_week::text || ':';
    for i in 1..4 loop
      v_kinds := case when i = 1 then array['deck', 'poker_deck'] else v_cos end;
      v_id := public._shop_pick(v_seed, v_kinds, v_ids);
      if v_id is not null then
        v_ids := v_ids || v_id;
        v_wk := v_wk || jsonb_build_array(jsonb_build_object('id', v_id, 'percent', public._shop_pct(v_seed, v_id, 30)));
      end if;
    end loop;
  else
    select coalesce(array_agg(e->>'id'), '{}') into v_ids from jsonb_array_elements(v_wk) e;
  end if;
  -- día
  v_seed := 'd:' || p_day::text || ':';
  for i in 1..4 loop
    v_kinds := case when i = 1 then array['pack'] when i = 3 then array['deck', 'poker_deck'] || v_cos else v_cos end;
    v_id := public._shop_pick(v_seed, v_kinds, v_ids);
    if v_id is not null then
      v_ids := v_ids || v_id;
      v_daily := v_daily || jsonb_build_array(jsonb_build_object('id', v_id, 'percent', public._shop_pct(v_seed, v_id, 15)));
    end if;
  end loop;
  -- lote destacado de la semana (solo de los que se venden ahora)
  select s.id into v_bundle from public.shop_items s
   where s.kind = 'bundle' and coalesce(s.data->>'active', 'true') <> 'false' and public._shop_in_season(s.data)
   order by md5('b:' || v_week::text || s.id), s.id limit 1;
  return jsonb_build_object(
    'day', p_day, 'week', v_week,
    'daily', v_daily, 'weekly', v_wk,
    'offers', (select coalesce(jsonb_agg(e || jsonb_build_object('scope', 'daily')), '[]'::jsonb) from jsonb_array_elements(v_daily) e)
           || (select coalesce(jsonb_agg(e || jsonb_build_object('scope', 'weekly')), '[]'::jsonb) from jsonb_array_elements(v_wk) e),
    'showcase', (select coalesce(jsonb_agg(e->>'id'), '[]'::jsonb) from jsonb_array_elements(v_daily || v_wk) e),
    'bundle', v_bundle,
    'banners', jsonb_build_array(
      jsonb_build_object('id', 'daily', 'kind', 'daily', 'ends_at', ((p_day + 1)::timestamp at time zone 'utc')),
      jsonb_build_object('id', 'bundle', 'kind', 'bundle', 'target', v_bundle, 'ends_at', ((v_week + 7)::timestamp at time zone 'utc')),
      jsonb_build_object('id', 'weekly', 'kind', 'weekly', 'ends_at', ((v_week + 7)::timestamp at time zone 'utc')),
      jsonb_build_object('id', 'pack', 'kind', 'pack', 'target', v_daily->0->>'id', 'ends_at', ((p_day + 1)::timestamp at time zone 'utc')),
      jsonb_build_object('id', 'cosmetics', 'kind', 'cosmetics')),
    'daily_ends', ((p_day + 1)::timestamp at time zone 'utc'),
    'weekly_ends', ((v_week + 7)::timestamp at time zone 'utc'));
end $$;

-- ---------------------------------------------------------------------------------------------
-- Concesión y compra: los 6 tipos nuevos y la temporada
-- ---------------------------------------------------------------------------------------------
create or replace function public._grant_item(p_user uuid, p_item public.shop_items) returns void
language plpgsql volatile security definer set search_path = public, extensions as $$
declare v_key text := split_part(p_item.id, ':', 2);
begin
  if p_item.kind = 'deck' then
    update public.inventory i
       set decks = jsonb_set(i.decks, '{decks}', coalesce(i.decks->'decks', '{}'::jsonb) || jsonb_build_object(v_key, true), true)
     where i.user_id = p_user;
  elsif p_item.kind = 'poker_deck' then
    update public.inventory i
       set decks = jsonb_set(i.decks, '{pokerDecks}', coalesce(i.decks->'pokerDecks', '{}'::jsonb) || jsonb_build_object(v_key, true), true)
     where i.user_id = p_user;
  elsif p_item.kind in ('card_back', 'frame', 'title', 'emblem', 'background',
                        'poker_back', 'foil_style', 'nameplate', 'entry_fx', 'win_fx', 'phrase') then
    update public.inventory i
       set cosmetics = jsonb_set(
             jsonb_set(i.cosmetics, '{owned}', coalesce(i.cosmetics->'owned', '{}'::jsonb), true),
             array['owned', p_item.kind],
             coalesce(i.cosmetics->'owned'->p_item.kind, '{}'::jsonb) || jsonb_build_object(p_item.id, true), true)
     where i.user_id = p_user;
  else
    raise exception 'wrong_kind';
  end if;
end $$;

create or replace function public._buy_core(p_user uuid, p_item public.shop_items, p_expected integer) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_inv   public.inventory%rowtype;
  v_price integer;
  v_bal   bigint;
  v_quote jsonb;
  v_it    public.shop_items%rowtype;
  v_id    text;
  v_got   jsonb := '[]'::jsonb;
begin
  if p_item.kind = 'pack' then raise exception 'wrong_kind'; end if;
  if p_item.data->>'active' = 'false' then raise exception 'not_available'; end if;
  if not public._shop_in_season(p_item.data) then raise exception 'not_available'; end if;
  if p_item.data->>'limited' = 'true' and not public._shop_listed(p_item.id) then raise exception 'not_available'; end if;
  perform 1 from public.wallets w where w.user_id = p_user for update;
  select * into v_inv from public.inventory i where i.user_id = p_user for update;
  if not found then raise exception 'not_available'; end if;
  if p_item.kind = 'bundle' then
    v_quote := public._bundle_quote(v_inv, p_item);
    if jsonb_array_length(v_quote->'missing') = 0 then raise exception 'already_owned'; end if;
    v_price := (v_quote->>'price')::integer;
  else
    if public._owns_item(v_inv, p_item) then raise exception 'already_owned'; end if;
    v_price := public._shop_price(p_item);
  end if;
  if p_expected is not null and p_expected <> v_price then raise exception 'price_changed'; end if;
  v_bal := public._gold_add(p_user, -v_price, case when p_item.kind = 'bundle' then 'buy_bundle' else 'buy_item' end, p_item.id);
  if p_item.kind = 'bundle' then
    for v_id in select jsonb_array_elements_text(v_quote->'missing') loop
      select * into v_it from public.shop_items s where s.id = v_id;
      perform public._grant_item(p_user, v_it);
      v_got := v_got || to_jsonb(v_id);
    end loop;
    return jsonb_build_object('item', p_item.id, 'price', v_price, 'gold', v_bal, 'granted', v_got);
  end if;
  perform public._grant_item(p_user, p_item);
  return jsonb_build_object('item', p_item.id, 'price', v_price, 'gold', v_bal, 'granted', jsonb_build_array(p_item.id));
end $$;

-- ---------------------------------------------------------------------------------------------
-- get_shop(): igual que en 0023 más `featured`, `season` y `available` con la temporada
--   {day, items, rotation, daily, weekly, bundles, bundle, banners, featured: [ids], season: {key, month}, daily_ends, weekly_ends, server_time}
-- ---------------------------------------------------------------------------------------------
create or replace function public.get_shop() returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  v_me    uuid := public._uid();
  v_rot   jsonb;
  v_inv   public.inventory%rowtype;
  v_items jsonb;
begin
  v_rot := public.shop_rotate(null);
  select * into v_inv from public.inventory i where i.user_id = v_me;
  select coalesce(jsonb_agg(x.j order by x.kind, x.price, x.id), '[]'::jsonb) into v_items from (
    select s.kind, s.price, s.id,
           jsonb_build_object(
             'id', s.id, 'kind', s.kind, 'price', s.price,
             'price_today', case when s.kind = 'bundle' then (q.quote->>'price')::int
                                 else (s.price * (100 - coalesce(o.pct, 0)) / 100)::int end,
             'percent', coalesce(o.pct, 0),
             'scope', o.scope,
             'data', s.data, 'art', s.art,
             'owned', case when s.kind = 'bundle' then jsonb_array_length(q.quote->'missing') = 0
                           else public._owns_item(v_inv, s) end,
             'available', (coalesce(s.data->>'limited', 'false') <> 'true' or coalesce((v_rot->'showcase') ? s.id, false))
                          and public._shop_in_season(s.data),
             'contents', q.quote->'contents') as j
      from public.shop_items s
      left join lateral (
        select least(90, greatest(0, (e->>'percent')::int)) as pct, e->>'scope' as scope
          from jsonb_array_elements(v_rot->'offers') e where e->>'id' = s.id limit 1) o on true
      left join lateral (
        select case when s.kind = 'bundle' then public._bundle_quote(v_inv, s) end as quote) q on true
     where coalesce(s.data->>'active', 'true') <> 'false') x;
  return jsonb_build_object(
    'day', v_rot->'day', 'items', v_items, 'rotation', v_rot,
    'daily', (select coalesce(jsonb_agg(t.j), '[]'::jsonb) from (
               select e.ord, jsonb_build_object('id', i->>'id', 'percent', i->'percent', 'price', i->'price',
                                           'price_today', i->'price_today', 'owned', i->'owned') as j
                 from jsonb_array_elements(v_rot->'daily') with ordinality as e(d, ord)
                 join lateral (select it as i from jsonb_array_elements(v_items) it where it->>'id' = e.d->>'id' limit 1) z on true
                order by e.ord) t),
    'weekly', (select coalesce(jsonb_agg(t.j), '[]'::jsonb) from (
               select e.ord, jsonb_build_object('id', i->>'id', 'percent', i->'percent', 'price', i->'price',
                                           'price_today', i->'price_today', 'owned', i->'owned') as j
                 from jsonb_array_elements(v_rot->'weekly') with ordinality as e(d, ord)
                 join lateral (select it as i from jsonb_array_elements(v_items) it where it->>'id' = e.d->>'id' limit 1) z on true
                order by e.ord) t),
    'bundles', (select coalesce(jsonb_agg(it->>'id'), '[]'::jsonb) from jsonb_array_elements(v_items) it where it->>'kind' = 'bundle'),
    'bundle', v_rot->'bundle',
    'banners', v_rot->'banners',
    'featured', public._shop_featured((now() at time zone 'utc')::date),
    'season', jsonb_build_object('key', public._shop_season_key(extract(month from (now() at time zone 'utc'))::int),
                                 'month', extract(month from (now() at time zone 'utc'))::int),
    'daily_ends', v_rot->'daily_ends',
    'weekly_ends', v_rot->'weekly_ends',
    'server_time', now());
end $$;

-- ---------------------------------------------------------------------------------------------
-- Permisos (como en 0023: lo interno, cerrado; lo del cliente, solo `authenticated`)
-- ---------------------------------------------------------------------------------------------
revoke all on function public._shop_in_season(jsonb), public._shop_season_key(integer), public._shop_featured(date),
  public._shop_pick(text, text[], text[]), public._shop_compute(date), public._grant_item(uuid, public.shop_items),
  public._buy_core(uuid, public.shop_items, integer), public._cosmetics_json(uuid)
  from public, anon, authenticated;
revoke all on function public.get_shop(), public.equip_cosmetic(text, text) from public, anon, authenticated;
grant execute on function public.get_shop(), public.equip_cosmetic(text, text) to authenticated;
