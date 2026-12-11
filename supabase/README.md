# Servidor de Vesperal Online (Supabase)

Implementa la fase 1 del contrato [ONLINE.md](../ONLINE.md): base de datos con RLS, funciones RPC (`security definer`) y dos Edge Functions (`match`, `tournament`). Aquí no hay ninguna clave: los secretos van en GitHub Actions.

```
supabase/
  config.toml                 CLI de Supabase (local y enlace)
  migrations/0001..0008, 0016..0026_*.sql tablas, RLS, Storage, RPC por tema
  seed.sql                    objetos de la tienda con los precios del juego (generado)
  functions/match/            partidas (poll / act)
  functions/tournament/       torneos (advance)
  functions/_shared/          cliente, auth, motor Lua (wasmoon) y registro de modos
  functions/_shared/lua/      json.lua, headless.lua, coop_headless.lua, ffa_headless.lua (a mano) + game/ y bundle.ts (generados,
                              no se suben) + fallback/game/ (copia de logic/coop.lua, logic/ffa.lua y data/coop.lua: sync-lua.sh
                              la usa solo si el checkout del juego aún no los trae; borrar cuando estén en main del juego)
  tests/                      pruebas con un Postgres normal y el motor Lua
../scripts/sync-lua.sh        copia las reglas del juego (luckicla/Vesperial)
../scripts/gen-catalog.lua    genera el catálogo de cartas y el seed desde los datos del juego
../scripts/test-headless.lua  juega duelos de prueba con el motor Lua
../.github/workflows/supabase.yml
```

## Desplegar

1. Crear el proyecto en Supabase y, en el repo, añadir los secretos `SUPABASE_URL`, `SUPABASE_ANON_KEY` (publishable), `SUPABASE_SERVICE_ROLE_KEY` (secret, `sb_secret_...`), `SUPABASE_ACCESS_TOKEN`, `SUPABASE_PROJECT_REF` y `SUPABASE_DB_PASSWORD` (opcional `VESPERAL_REPO_TOKEN` si luckicla/Vesperial es privado).
2. Push a `main` que toque `supabase/**` (o `workflow_dispatch`): el workflow clona luckicla/Vesperial, ejecuta `scripts/sync-lua.sh`, prueba el motor Lua, aplica las migraciones con `supabase db push --include-seed`, despliega las funciones con `--no-verify-jwt`, guarda la clave secreta como secreto `SB_SECRET_KEY` y deja Auth como pide el proyecto (`scripts/auth-config.sh`: redirección `http://localhost:51735/callback`, GitHub desactivado, **sin confirmación de correo** y contraseña mínima 8, para las cuentas con nombre de usuario).
3. Prueba real: lanzar a mano el workflow `Smoke` (`scripts/smoke.mjs`: cuentas, amigos, sala y duelo) y `Smoke modos` (`scripts/smoke-modos.mjs`: duelo con apuesta, ranked con Elo, cooperativo, relevos con rotación, FFA, torneo single_elim, tienda y cosméticos; entrada opcional `only` = lista de modos). Deja al menos 5 minutos entre ejecuciones (límites de GoTrue). En el panel, si se desea, `pg_cron` (Database > Extensions): las migraciones programan solas `maintenance()` cada 5 minutos y la rotación de la tienda a las 00:05 UTC cuando existe. Sin `pg_cron`, `get_shop()` crea la rotación del día al vuelo y `select public.maintenance()` se puede lanzar a mano o desde otra tarea.

En local: `scripts/sync-lua.sh <checkout de luckicla/Vesperial>`, `supabase start`, `supabase db reset` (aplica migraciones y seed) y `supabase functions serve`.

Cuando el juego cambie cartas: `lua scripts/gen-catalog.lua <game/> migration > supabase/migrations/00NN_catalogo.sql`. Cuando cambien los precios o sobres: editar `shop_items` (el seed usa `on conflict do nothing` y no pisa lo que edite un administrador).

## Pruebas (sin Supabase, sin Deno)

```
# Motor Lua: duelos completos entre mazos del juego, con el estado pasando por JSON entre cada acción
lua scripts/test-headless.lua <game/> 30          # texlua, lua5.3 o lua5.4

# SQL: base nueva `vtest` + simulación de auth/storage + todas las migraciones + recorrido de RPC y RLS
PGHOST=... PGPORT=... PGUSER=postgres supabase/tests/run_sql_tests.sh
# SQL: migración 0040 (foil por carta, Tienda solo estética) sobre datos de antes: reembolsos, estilos de los foils viejos
PGHOST=... PGPORT=... PGUSER=postgres supabase/tests/foil_migracion_sql.sh

# Trueques (0038) e invitaciones después de una partida (0039): base `vtest_trueques` (run_sql_tests.sh también la lanza)
PGHOST=... PGPORT=... PGUSER=postgres supabase/tests/trueques_sql.sh

# Torneos: lógica pura de los cinco formatos 4-32 jugadores (Node 22, sin Deno ni base de datos)
tsc -p supabase/tests/tsconfig.functions.json      # tipos de TODAS las Edge Functions (antes: scripts/sync-lua.sh <juego>)
node --test supabase/tests/bracket.test.ts
# Torneos: la Edge Function `tournament` entera contra una base de datos falsa en memoria
node --import ./supabase/tests/fakes/register.mjs --test supabase/tests/tournament_fn.test.ts
tsc -p supabase/tests/tsconfig.json                # tipos (tsc --strict)
# Torneos: SQL de la migración 0022 (config, lista abierta, inscripción, cuota/escrow, check-in, cierre, eliminados, bote)
PGHOST=... PGPORT=... PGUSER=postgres supabase/tests/run_torneos_sql.sh

# SQL + Lua juntos: un duelo ranked completo contra las migraciones reales (init, act con versión, cierre, Elo)
PGHOST=... PGPORT=... PGUSER=postgres python3 supabase/tests/integration_match.py <game/>

# Cliente de partida (juego) con `love` simulado: graba partidas del motor real y las reproduce en la escena match_duel
# (los dos lados, reconexión, reproducción rápida), comprobando que el tablero del cliente coincide con la vista del servidor
GAME=<game/> scripts/client-replay/run.sh
# FFA: partidas completas de 3, 5 y 8 jugadores por JSON (privacidad, bote, ranking, desconexión, rendición, errores)
texlua scripts/test-ffa.lua <game/> 3 [semilla]
# FFA: cliente del juego (api.lua + net.lua reales, servidor falso con el motor FFA): consultas, acciones, 409, eventos sin repetir
texlua scripts/test-ffa-client.lua <game/>
# FFA con las migraciones reales: 3 y 5 jugadores, bote, estadísticas, reembolso al abandonar y limpieza de normas
PGHOST=... PGPORT=... PGUSER=postgres supabase/tests/run_ffa_tests.sh <game/>
```
Los eventos y vistas que salen del motor no pueden llevar tablas compartidas: el codec de `json.lua` las codificaría como `{"$ref":n}`,
que el cliente no entiende (`scripts/test-headless.lua` lo comprueba).
Las Edge Functions (TypeScript/Deno) se revisaron con `tsc --strict` contra declaraciones de prueba; **no se han ejecutado en Deno**. Lo primero al desplegar: una petición `poll` a una partida real (carga de `wasmoon`).

## Errores

RPC: HTTP 400 `{"code":"P0001","message":"<codigo>"}`. Códigos frecuentes: `not_authenticated`, `insufficient_gold`, `not_found`, `not_member`, `not_host`, `already_in_match`, `room_full`, `room_not_lobby`, `players_not_ready`, `mode_not_available`, `deck_invalid`, `already_owned`, `daily_run_limit`, `already_imported`, `version_mismatch`; de cuenta: `invalid_username`, `username_reserved`, `username_taken`, `username_fixed`, `invalid_email`, `email_taken`. Edge Functions: `{ok:false, error:"<codigo>", ...}` con HTTP 400/401/403/404/409/501.

## Tablas y permisos

Las del contrato (sección 3) más internas: `server_config` (topes y modos activos), `card_catalog` (generado del juego), `gold_ledger` (todo movimiento de oro), `match_queue`. `anon` no puede nada; `authenticated` solo lee (RLS): lo propio, perfiles de todos, presencia de amigos y de quien comparte sala, salas y miembros de sus salas, `matches` **sin la columna `state`** (lleva la mano del rival), tienda y catálogo, y `stats_online` (rating/wins/losses) para la clasificación. `match_events` solo por la Edge Function. Todo lo demás es por RPC o clave de servicio. Las funciones de servicio (`match_commit`, `escrow_settle`, `escrow_refund`, `tournament_match_create`, `shop_rotate`, `maintenance`) solo las puede llamar `service_role`.

Storage: bucket público `avatars` (PNG, máx. 512 KB). Cada uno escribe solo el objeto `<uid>.png` (`profiles.avatar_path = 'avatars/<uid>.png'`, es decir bucket/objeto; URL pública: `<url>/storage/v1/object/public/avatars/<uid>.png`).

Al registrarse, un trigger crea perfil (con un correo interno `<nombre>@u.vesperal.invalid`, el nombre sale del correo y si no vale o está ocupado el alta falla entera; con un correo real, nombre provisional `u_xxxxxxxx`, o el de `user_metadata.username` si es válido y está libre), monedero con 150 de oro, la colección de regalo del juego (`logic/mazo.lua` GIFT: 26 cartas, y el mazo inicial de 17), inventario (barajas `starter` y `clasica`), ajustes, estadísticas (rating 1000) y presencia.

## RPC

| RPC | Qué hace |
|---|---|
| `set_account_email(email, password)` *(0017)* | Añade o cambia el correo de la cuenta (el correo interno `<nombre>@u.vesperal.invalid` pasa a ser el real). Pide la contraseña; `{ok:false, reason:'invalid_credentials'\|'locked'}` si falla; `email_taken`, `invalid_email`. |
| `claim_username(name)` | Nombre único 3-16 `a-z0-9_-`; reservados prohibidos; cambio cada 7 días (el primero, libre). Las cuentas con correo interno no cambian de nombre (`username_fixed`) hasta que añaden un correo real. |
| `username_available(name)` *(0016, también `anon`)* | `{available, reason: null \| 'invalid' \| 'unavailable'}`: comprobación en vivo antes de registrar. No distingue ocupado de reservado ni da datos de nadie. |
| `login_email(name, password)` *(0016, también `anon`)* | `{ok: true, email}` solo si el nombre y la contraseña son correctos (para entrar por nombre cuando la cuenta ya tiene un correo real); si no, `{ok:false}` igual exista o no el nombre. 8 fallos seguidos bloquean el nombre 15 min (`reason: 'locked'`). |
| `search_users(prefix, "limit")` | Prefijo (mín. 2 letras, máx. 20) con índice; devuelve presencia y relación de amistad. Oculta a quien te ha bloqueado. |
| `get_profile(user_id)` | Perfil público con estadísticas, liga y presencia. |
| `leaderboard("limit","offset")` *(extra)* | Clasificación por rating. Ligas: Bronce <1100, Plata 1100, Oro 1300, Arcano 1500, Eclipse 1700. |
| `get_my_state()` | Oro, colección, inventario, ajustes, perfil y topes del día, de golpe. |
| `save_settings(data)` | Reemplaza los ajustes (objeto, máx. 16 KB). |
| `save_inventory(decks)` | (Juego normal.) Guarda `mazo` (máx. 17, ≤3 copias y nunca más de las que tienes), `deck` y `poker` (deben ser tuyos). Ignora cambios de barajas compradas. |
| `save_online_decks(decks)` *(0025)* | Como `save_inventory` pero para Vesperal Online: guarda `mazo`, `deck` y `poker` en `inventory.online_decks` (propios, no se comparten con el juego normal; se parte de una copia la primera vez). `get_my_state().inventory.online` los devuelve. Los usan todas las partidas online (`_member_spec`). |
| `room_set_loadout(room_id, loadout)` *(0037)* | Cada miembro de una sala previa elige SU mazo y SU baraja de póker: `null`/`{}` = lo guardado (mazos online), `{mazo:[card_id...]}` = mazo temporal solo para esa sala (no se guarda; 10-17 cartas, máx. 3 copias, nunca más de las que tienes y rareza máxima de la sala), `{poker:id}` = una baraja comprada o la clásica. Se guarda en `room_members.loadout` y `_member_spec` lo usa al empezar (también en las partidas hijas de torneo). Con la norma `deck_rule: random` o una `poker_deck` fijada: `deck_locked` / `poker_locked`. `room_state` añade `members[].loadout` (`kind` saved/temp/random, `size`, `poker`, `ok`, `deck_locked`, `poker_locked`; nunca las cartas) y `my_loadout`. |
| `debug_refill_gold()` *(0030)* | Solo cuentas de desarrollo (`server_config.dev_usernames` o `dev_user_ids`; los clientes no pueden leer ni cambiar la lista): sube el oro a 999999 (queda en `gold_ledger` con `debug_refill`) y devuelve `{gold, refilled}`. Otra cuenta: `not_allowed`. |
| `buy_pack(pack_id)` | Cobra y tira el sobre en el servidor con `rollPack` del juego (ver abajo). |
| `buy_item(item_id)` | Baraja, baraja de póker o cosmético; descuenta ofertas del día; `already_owned` si ya lo tienes. |
| `get_shop()` *(extra)* | Catálogo con precio de hoy, ofertas del día y de la semana, lotes, carteles, si ya los tienes y cuándo cambian (ONLINE.md §8). |
| `buy_offer(offer_id, expected_price)` *(0023)* | Compra una oferta activa o un lote. `not_in_offer`, `price_changed`, `already_owned`, `insufficient_gold`. |
| `open_pack_online(pack_id, expected_price)` *(0023)* | Abre un sobre (envoltorio de `buy_pack`) con guarda de precio. |
| `get_cosmetics(user_ids)` *(0023)* | Cosméticos equipados de hasta 50 jugadores (perfil público). |
| `equip_cosmetic(kind, item_id)` *(extra)* | Equipa `frame`, `title`, `card_back`, `emblem` o `background`; se guarda en `profiles` y se refleja en `inventory.cosmetics.equipped`. |
| `submit_offline_run(run_id, rewards)` | Aplica oro y cartas nuevas de una expedición con topes; un `run_id` repetido se descarta. |
| `import_local_profile(collection, gold, decks)` *(extra)* | Una vez por cuenta, con topes. |
| `friend_request` / `friend_respond` / `friend_remove` / `friends_list` | Amistades. Si el otro ya te había pedido, se acepta. Máx. 200 amigos y 50 solicitudes salientes. |
| `heartbeat("where", detail, room_id)` | Presencia (caduca a los 45 s). Devuelve `{server_time, invites}`. |
| `room_create / join / leave / set_ready / set_team / update_rules / kick / start / state` | Salas. Ver abajo. |
| `invite_send / invite_respond / my_invites` | Invitaciones a amigos (caducan a los 10 min). |
| `tournament_create(rules, bet, max_players, config)` *(0022)* | Crea la sala del torneo (`rules`: `format`, `seeding`, `best_of`, normas comunes; `config`: `title` ≤24, `public`, `show_seconds`, `max_forfeits`, `payout` = `winner`/`podium`). |
| `tournament_set_config(room_id, config)` / `tournament_list_open("limit")` / `tournament_join(room_id)` *(0022)* | Cambiar la config (anfitrión, sala previa), lista de torneos públicos con plazas, inscripción (público, o privado con invitación). |
| `tournament_start(room_id, kick_unready)` *(0022)* | Como `room_start`, quitando antes a quien no puede pagar la cuota o tiene mazo no válido. Devuelve `removed`. |
| `tournament_checkin(match_id)` / `tournament_get(tournament_id)` / `tournament_mine()` *(0022)* | Presentarse a la partida, vista completa del torneo (miembros y espectadores si es público), mis torneos abiertos. |
| `queue_join(mode, rating) / queue_leave / queue_poll` | Cola `ranked` o `duel`. `rating` se ignora: el servidor usa el real. Ventana ±100 que crece 25 por segundo hasta ±600. Sin nadie, rival automático tras una espera que depende de la gente conectada: 7 s con el servidor vacío, hasta 24 s con mucha gente (0027 + 0042, ver «Bots»). |

### Salas y apuestas

`room_create(mode, rules, bet, max_players)`: modos `duel`, `ranked`, `coop`, `relay`, `ffa`, `tournament` (límites 2, 2, 2-4, 4-12 pares, 3-8, 4-32). Las normas se limpian al guardar (claves desconocidas fuera, rangos): `bet`, `turn_seconds` (15-300, 90), `deck_rule` (`own`/`random`; `draft` se acepta pero `room_start` lo rechaza con `deck_rule_not_supported`), `max_rarity`, `poker_deck`, `hp`, `allow_mods`, más las de cada modo. `ranked` tiene normas fijas y sin apuesta. `room_join` por código (6 letras, sin I ni O) o por id si te han invitado o hay un amigo dentro. Estar en una sala previa y entrar en otra te saca de la primera; en una partida en curso, `already_in_match`.

`room_start` (solo anfitrión): todos listos, número de jugadores válido, mazos válidos para las normas, modo activo (`server_config.modes_enabled` = `duel`, `ranked`, `tournament`) y oro suficiente. Descuenta `bet` a cada uno y lo guarda en `escrow`; crea la partida con una instantánea de los mazos. **Reparto** (`match_commit` → `escrow_settle`): el bote entero a partes iguales entre los ganadores (el resto al primero); sin ganador (partida abortada), cada uno recupera lo suyo. El libro `gold_ledger` anota bloqueo, premio y devolución.

`match_commit` (solo servicio) guarda cada paso con control de versión, añade eventos y, al terminar, reparte el escrow, suma victorias/derrotas y, en `ranked`, aplica Elo (K=32, mínimo ±1).

### Cosméticos en perfiles, amigos y salas (0024)
`get_profile`, `friends_list` y `room_state` (y todo lo que devuelve el estado de sala) llevan, además de `frame_item` y `title_item`, `emblem_item`, `card_back_item`, `background_item` y `cosmetics` = `{frame, title, card_back, emblem, background}`. El contexto de `match` (`poll` con `since` 0) también lleva los tres campos nuevos por jugador.

### Tienda 2 (0023)

Catálogo de 43 objetos con `on conflict do nothing`: 8 marcos, 10 títulos, 6 dorsos, 8 emblemas, 6 fondos y 5 lotes. Rotación determinista por fecha UTC
(`_shop_compute(day)`; la primera de cada día se guarda en `shop_rotation` y se reutiliza; `shop_rotate(day)` es solo de servicio): 3 ofertas del día (un sobre,
un cosmético y uno cualquiera, 15-35 %) y 3 de la semana (baraja o baraja de póker y dos cosméticos, 30-50 %, a partir del lunes UTC). Los lotes llevan precio propio y
descuentan lo que el jugador ya tiene. Toda compra pasa por `_buy_core` (bloquea monedero y luego inventario, cobra con `_gold_add` y entrega); el cliente nunca decide el
precio, solo enseña `expected_price`. `profiles` gana `emblem_item`, `card_back_item` y `background_item` (legibles por todos; solo se escriben por RPC). `get_profile`, `friends_list` y
`room_state` no se han tocado: `public._cosmetics_json(user_id)` devuelve los cinco equipados para que quien las mantenga los añada.

### Tienda 3 (0026)

Catálogo grande sobre el de 0023/0024 (`on conflict do nothing`: 159 objetos y 11 lotes más): marcos (20), títulos (29), dorsos de carta (18), emblemas (42), fondos (23), **dorsos de póker** (`poker_back:*`, 13),
**estilos de foil por defecto** de las cartas (`foil_style:*`; retirados en 0040: ahora cada copia foil tiene el suyo), **placas de nombre** (`nameplate:*`, 12), **efectos de entrada** (`entry_fx:*`, 6) y de **victoria** (`win_fx:*`, 6;
solo recetas del motor de efectos del juego, sin arte nuevo), **frases de sala** (`phrase:*`, 24, texto bajo el nombre), barajas de póker, mazos y **lotes de temporada** (`data.season` = invierno/primavera/verano/otono, `data.months`).
`profiles` gana `poker_back_item`, `foil_style_item`, `nameplate_item`, `entry_fx_item`, `win_fx_item` y `phrase_item`; `_cosmetics_json(user)` devuelve 11 claves y `equip_cosmetic(kind, id)` acepta los 11 tipos (columna elegida de una lista cerrada; comprueba que lo tienes).
`_shop_in_season(data)` / `_shop_season_key(mes)`: un objeto de temporada se ve siempre pero solo se compra en sus meses (`not_available` fuera de ellos; `available=false` en `get_shop`). Rotación: 4 ofertas del día (1 sobre + 3 que no son sobre, 15-35 %) y 4 de la semana
(baraja/baraja de póker y cosméticos, 30-50 %), deterministas por fecha UTC y filtradas por temporada. `get_shop()` añade `featured` (3 destacados de la semana, deterministas) y `season` `{key, month}`. Los precios guardan la proporción del oro del juego (un duelo da 10 y una victoria de expedición 120-180): frases 40-80, emblemas 100-340, títulos 60-1400 según rareza, efectos de entrada y victoria 300-900, marcos 240-1300, fondos 280-1000, dorsos 120-900.

### Foil por carta y Tienda solo estética (0040)

- **Un estilo por copia foil**, sorteado en el servidor al conseguirla entre 8 estilos (`foil_styles`, los efectos de `ui/cardfx.lua`; pesos por mil iguales que `game/data/foilstyles.lua`):
  `foil` 340 (Común) · `gold` Pan de oro 220 (Común) · `holo` 160 (Poco común) · `frost` Escarcha 110 (Poco común) · `poly` 80 (Raro) · `aurora` 50 (Raro) · `glass` Vidriera 30 (Épico) · `eclipse` 10 (Legendario).
  `foil_copies` (una fila por copia: `user_id`, `card_id`, `style`) la cuadra el disparador `collections_foil_sync` con `collections.foils` (sube: sortea con `_foil_style_roll()`; baja: se pierden primero las de estilo más común; se borra la carta: fuera sus copias), así cualquier RPC que toque `foils` (sobres, importación, recompensas, trueques) deja cada foil con su estilo y el cliente nunca lo elige. Los foils que ya existían recibieron uno al azar con los mismos pesos.
  `buy_pack` / `open_pack_online` devuelven `foil_style` en cada carta (null si no es foil; la copia foil más rara, al final) y `get_foil_styles()` → `{styles: {card_id: [estilo, ...]}}` (de más raro a más común). Los clientes solo pueden leer sus `foil_copies` (RLS), nunca escribirlas.
- **Tienda solo estética.** Los estilos de foil (`foil_style:*`) y el lote `bundle:foil_total` salen del catálogo (y de inventarios, de lo equipado y de `equip_cosmetic`); los **mazos de duelo** (`deck:*`) ya no se venden: son de todas las cuentas (se concedieron y el disparador `inventory_all_decks` se los da a las nuevas); las **barajas de póker** (con efectos) no salen nunca en la Tienda (rotación, ofertas, destacados, lotes) pero se siguen comprando en el **Bazar** con `buy_item`, como los sobres. `_buy_core`/`buy_offer` responden `not_available` a lo retirado.
- **Lo ya comprado:** se devolvió el oro pagado por estilos de foil, por el lote de foils (entero; el título «Domador de foils» se conserva) y por mazos de duelo (`gold_ledger.reason = 'refund_retired'`, `ref` = objeto; una sola vez aunque se repita la migración). Las barajas de póker compradas se conservan.

### `buy_pack`

Replica `rollPack` de `game/scenes/bazaar.lua` con los datos de `K.packs` (guardados en `shop_items.data`): rareza por `odds`; la última carta sube +1 de rareza con un 20 %; `guarantee` asegura esa rareza o mejor; sin repetir carta en el sobre; con cartas sin tener, el 70 % de las veces elige entre ellas; `special` (prisma) busca cartas con versión foil/full; foil y full con las probabilidades del sobre (`.05`/`.04` por defecto); repetida = oro (`dup_gold` 8/18/35/50 por rareza); ordena de menos a más especial. Azar: `pgcrypto`. El oro se cobra antes de tirar (bloquea el monedero: compras simultáneas se serializan).

### Topes de `submit_offline_run` (`server_config.offline_caps`)

Una expedición completa del juego da del orden de 400-800 de oro (hasta ~1000 con Experto y bote del infinito), y unas pocas cartas nuevas, por eso:

| Tope | Valor |
|---|---|
| Oro por expedición | 1500 |
| Cartas nuevas por expedición | 12 (máx. 4 de rareza Mítica o Arcano) |
| Oro por día (UTC) | 5000 |
| Cartas nuevas por día | 40 |
| Expediciones por día | 30 (la 31ª da `daily_run_limit`) |

Lo que pasa de tope se recorta (`clamped: true`), no se rechaza. Solo cartas del catálogo, sin colección especial y que aún no tengas (1 copia). Si hay que recortar cartas, se quedan las de menor rareza. Tope de `import_local_profile` (`import_caps`): 5000 de oro, 3 copias, 1 foil/full por carta, 80 cartas distintas (máx. 20 de rareza ≥3).

## Edge Functions

Con el token del usuario (`Authorization: Bearer <access_token>`) y la clave publishable en `apikey`. Se despliegan con `verify_jwt = false` (las claves nuevas no son JWT): la propia función valida al usuario (`authUser`) y usa la clave secreta (`SB_SECRET_KEY`) solo por dentro. Formatos en ONLINE.md §8.

**`match`**: `poll` y `act` (ver ONLINE.md). Se valida el token, la pertenencia a la sala y la versión (`version_mismatch` 409 devuelve la vista actual para resincronizar). La primera llamada crea el estado inicial (azar del servidor decide quién empieza). Cada turno tiene plazo (`turn_seconds`, +20 s el primer turno); si vence, el siguiente `poll`/`act` de cualquiera de los dos lo procesa: el jugador pierde el turno (con la penalización de baza sin usar del juego) y a los **3 plazos seguidos pierde el duelo**. `best_of` 1/3/5: series en la misma partida, empieza el otro cada duelo. `ranked` es el mismo motor. Partidas abandonadas se cierran a los 15 min del plazo (`maintenance`, devuelve el bote).
La vista nunca lleva la mano, el mazo ni la mano de póker del rival. Los eventos `draw` y `hand_swap` se guardan dos veces (completo para el dueño, sin `inst` para el rival).
Motor: `_shared/lua/headless.lua` ejecuta `logic/fight.lua` del juego tal cual (sin modificarlo) con `F.setEnv` (emit acumula, wait guarda la pausa). **Diferencias con el juego en solitario**: no hay reliquias; el segundo en jugar cada duelo empieza con **5 cartas en la mano en vez de 4** (compensa el tempo del primero: ataca y juega su baza antes; se eligió carta y no maná porque el maná ya lo da la baza de póker y un punto extra en el turno 2 se nota demasiado); y hay **ventana de instantáneos en el turno rival**, como en el juego normal (ver abajo).

**Eventos para animar** (el cliente los reproduce con los mismos efectos del combate local, ver `game/online/README.md`): cada fila de `match_events` lleva `{kind, data, s}`. `s` son los cambios del tablero público (vida, escudo, maná, carriles `"1".."4"` con la criatura o `false`, artefactos `arts`, contadores de manos y mazos, `g.round` y `g.active`) respecto al evento anterior, tomados en el momento en que el motor emitió el evento. `wait` es una pausa del motor (`data.t` segundos) con su `s`. `priv` (solo para su dueño) es `{hand, phand, revert}`: su mano, su mano de póker y si puede volver atrás. `game_start` abre cada duelo de la serie con todo el tablero (el cliente lo vacía antes de aplicarlo). `poker_play` lleva `cards` (la baza que se juega, visible para los dos). `react_start`/`react_end`: ventana de instantáneos. Las vistas (`view.sides.*.lanes`) usan la misma forma `"1".."4"` -> criatura o `false`, nunca claves numéricas.

**Ventana de instantáneos**: al terminar su turno, antes de que ataquen sus criaturas, si el rival puede lanzar algún instantáneo (maná y objetivo válido) se abre una ventana (`view.react = {side, ender}`, `view.turn` = a quién se espera, `options.react = true`, plazo fijo de 12 s en `matches.deadline`). El rival lanza instantáneos (`play`) o pasa (`{type:"react_pass"}`); si ya no le queda ninguno se cierra sola; si vence el plazo se cierra sin penalización. Mientras dura, el que terminó el turno no puede actuar (`not_your_turn`) y el que responde solo puede lanzar instantáneos (`react_instants_only`, `react_only`). Rendirse vale siempre.

**Resultado**: al terminar, `match_commit` guarda en `matches.result` `{reason, winners, losers, detail:{wins, games}, mode, bet, payout, rating:{delta, winner:{user_id, before, after, league_before, league_after}, loser:{...}}}`. `poll` lo devuelve en `match.result` y `match_result(match_id)` por RPC. `my_active_match()` da la partida sin terminar del jugador (para reconectar). `poll` con `since: -1` solo resincroniza (devuelve `last_seq` y la vista); la primera llamada (`since <= 0`) añade `context: {room:{id, code, mode, rules, bet}, players:[{user_id, seat, team, username, display_name, avatar_path, frame_item, title_item, rating, wins, losses, league}]}`.

### Modo `coop` (expedición conjunta, 2-4 jugadores)
Motor en `game/logic/coop.lua` (datos en `game/data/coop.lua`), ejecutado por `_shared/lua/coop_headless.lua` y `_shared/coop.ts` (`coopHandler`; `lua.ts` ganó `callLuaIn` para elegir el script). Migración `0019_coop.sql`: activa `coop` en `modes_enabled`, crea `server_config.coop_caps` (`gold_per_match` 1200, `gold_per_day` 3000) y un trigger sobre `matches` que, al cerrarse una partida `coop`, paga a cada jugador `state.result.rewards.<uid>.gold` con esos topes.
- **Fases**: `map` (voto de ruta) -> `fight` / `loot` / `rest` / `shop` / `event` -> `end`. Todas con plazo de servidor (`rules.turn_seconds` en combate).
- **Acciones** (`act`): `vote{row}`, `play{index,uid,target}`, `poker_swap{idx}`, `poker_play`, `poker_revert`, `pass{index,to,uid}`, `end_turn`, `loot_card{index}`, `loot_relic{id}`, `rest_do{option,card}`, `rest_pick{index}`, `buy{kind,index|card}`, `shop_done`, `event_vote{index}`, `event_sub{index}`, `event_continue`, `abandon`, `resume`.
- **Ruta**: cada uno vota un nodo de la siguiente columna; gana el más votado y el empate lo decide el azar del servidor. En sucesos, igual.
- **Combate**: una mesa por jugador (`logic/fight.lua` tal cual) contra un enemigo con **vida común** que escala con el número de jugadores; turnos simultáneos y cierre de turno al terminar todos o vencer el plazo. Cada turno se puede pasar una carta a un compañero y dos cartas del mismo palo en el turno dan bonus. Los jefes tienen doble línea de carriles, más maná y fases (marcas de vida, cambio de habilidades). Si un jugador cae, el enemigo gana +1/+1 en las demás mesas; si el equipo gana el combate, el caído se levanta con un tercio de vida.
- **Recompensas**: oro igual para todos los que siguen (10 por duelo, 25 por élite, 60 por jefe, +120 por victoria y +15 % por cada compañero; +30 % en Experto; si perdéis conserváis el 40 %; tope 1200; quien abandona no cobra); el botín de reliquias se reparte por orden (quien menos daño hizo elige primero); cartas y tienda son individuales (fichas propias).
- **Reconexión y ausentes**: la partida no depende de la conexión; `poll` devuelve siempre la vista actual. Quien deja pasar dos plazos seguidos queda en piloto automático (el servidor juega su mesa) hasta que vuelve; `abandon` lo saca con apuesta devuelta y sin recompensa, `resume` lo recoge.
- **Pruebas**: `lua scripts/test-coop.lua <game/>` (motor, simulaciones de 2, 3 y 4 jugadores con estado por JSON), `lua scripts/test-coop-edge.lua <game/>` (flujo del handler) y `supabase/tests/coop_sql.sh` (23 comprobaciones de la migración y el trigger).

**Modo `relay`** (`_shared/relay.ts` + `_shared/relay_engine.ts`, activado por la migración 0020). Dos equipos iguales (2-6 por equipo, mínimo 4 jugadores) y una mesa 1 contra 1 por pareja; el estado de la partida guarda un duelo Lua por mesa (el equipo 1 siempre es el lado `p`, el 2 el lado `e`). Cada silla conserva su tablero, mano, maná, vida, mazo y póker: al girar cambia el jugador sentado, no la silla. Una ronda dura `round_turns` turnos por silla (1-4, por defecto 2); cada mesa va a su ritmo (`turns`, `done`) y cuando todas las abiertas terminan o vence su plazo se puntúa, se comprueba el final y se gira. Rotación (`rotation`): `auto` (con 2 mesas gira un equipo por ronda; con más, al azar), `fixed` (un equipo avanza un puesto y el otro retrocede) o `random` (saltos al azar, nadie se queda donde estaba). Los jugadores sin mesa (mesas caídas en `last_table`) esperan en el banquillo y entran al girar si queda silla libre.

**Relevo por reloj** (`rotate_seconds`, migración 0029; por defecto 25, 0 = clásico, si no 15-90). Nadie espera a nadie: el servidor guarda `rot_at` y, cuando vence (es un plazo más de la partida: `deadlineAt` del manejador da el instante exacto y `match/index.ts` lo usa como `matches.deadline`), gira a todos a la vez aunque estén a mitad de turno. La silla conserva su duelo tal cual (turno empezado, ventana de instantáneos, `pending_end`) y su plazo de turno se renueva con 2 s de margen para la animación; el siguiente relevo llega `2 + rotate_seconds` s después. Una ronda son 3 relevos (puntuación de `rounds` y tope `rounds`); las mesas nunca quedan `done` salvo al caer. Acciones: llevan `relevo` (número de giro en que se prepararon); si no coincide, `rotated`; si llegan con `rot_at` ya vencido, `rotating` (nada cambia). Inactividad: quien tiene el turno al menos el 60 % de min(`turn_seconds`, `rotate_seconds`) sin actuar en un relevo suma un plazo. Vista: además `timed`, `relevo`, `rot_every`, `rot_in` (s hasta el giro) y `relevos_per_round`; `rotation_log` e `inherited` llevan `relevo`. Eventos nuevos: `relevo_end` (`relevo`, `round`) antes de cada `rotate` (que ahora lleva `relevo` y `timed`). Compatibilidad: los estados de partidas empezadas antes no tienen `rot_s` y siguen con el relevo clásico; `relevo` ausente = `round`.
Condición de victoria (`win`): `team_hp` (la vida inicial `team_hp`, 20-400, se reparte entre los héroes; gana el equipo con más vida total al caer la última mesa o al llegar a `rounds`), `rounds` (cada ronda puntúa por vida restante de las mesas abiertas, gana quien más rondas gane; se corta en cuanto uno tiene mayoría; empate a rondas = decide la vida) o `last_table` (una mesa cae cuando un héroe muere; gana el equipo del último vencedor, o el de más vida de las mesas abiertas al llegar al tope de rondas). Empate total: sin ganadores, `escrow_settle` devuelve a cada uno su apuesta; con ganador el bote se reparte a partes iguales entre su equipo.
Plazos: cada mesa tiene el suyo (`turn_seconds`; +20 s al empezar y +8 s tras cada giro para la animación); el plazo de la partida es el de la mesa que antes vence. Quien deja pasar 2 plazos seguidos pasa a turnos de 6 s (`afk`). `surrender` no existe en este modo (`surrender_not_allowed`). **Ventana de instantáneos** (la del duelo, `headless.lua`): al terminar un turno, si el rival puede lanzar un instantáneo, la mesa espera su respuesta (`play` de un instantáneo o `react_pass`, plazo de 12 s que vence sin penalización); el turno solo cuenta para la ronda al cerrarse la ventana, así una mesa nunca queda hecha con la ventana abierta. `tables[i].turn` y `my.can_act` dicen de quién se espera la acción (`active` sigue siendo de quién es el turno).
Vista (`view`): `{v, mode:"relay", you, team, side, bench, over, winner_team, result, win, n, round, max_rounds, round_turns, rotation, rotation_log, rules, teams:[{team,name,hp,hp_open,rounds_won,members:[{user_id,table,side,bench,afk}],tables_alive}], tables:[{idx,open,done,winner,closed_round,active,turns,deadline_in,p:{user_id,afk,hp,max,mana,cap,shield,deck,deckCount,handCount,lanes[4],pokerUsed,...},e:{...}}], my:{table,side,can_act,frozen,inherited:{round,from_user,from_table,table}|null,view:<vista de duelo completa de tu mesa>}|null}`. Las mesas ajenas solo llevan el resumen público (nunca mano, mazo ni póker). Eventos de tu mesa: los del duelo con `data.table`; de la partida: `relay_start`, `round_end` (`points`, `hp`, `round_winner`, `round_wins`), `rotate` (`moves:[{user_id,team,side,to_table,from_table,from_user,bench}]`), `round_start`, `table_done`, `table_closed` y `match_end` (`winner_team`, `reason`: `team_hp`, `round_cap`, `rounds`, `rounds_clinched`, `rounds_tiebreak_hp`, `last_table`). Acciones: las del duelo (`play`, `poker_swap`, `poker_play`, `poker_revert`, `end_turn`) sobre tu mesa; si tu mesa ya cumplió su cupo, `table_waiting`.
Pruebas (sin Deno ni Supabase): `node --experimental-strip-types supabase/tests/relay_sim.mjs <game/> [semilla] [partidas]` (4 a 12 jugadores x 3 condiciones con el motor Lua real, estado pasando por jsonb, inactivos, plazos, resultado), `relay_integration.mjs` (SQL + motor: apuestas, escrow y reparto) y `supabase/tests/relay_sql_tests.sh` (normas, límites y equipos).

**Modo `ffa` (todos contra todos, 3-8)** (migración `0021_ffa.sql`, `_shared/ffa.ts`, `_shared/ffa_lua.ts`, `_shared/lua/ffa_headless.lua`, reglas en `game/logic/ffa.lua`): motor Lua propio (otra instancia de wasmoon: el entorno de eventos de `fight.lua` es una variable de módulo compartida con el duelo). Cada acción se ejecuta dentro de un «marco» de duelo normal (`p` = quien actúa, `e` = su rival) y los eventos se traducen a números de jugador (`view.you` es tu número; los lados son `1..n` en orden de asiento). Acciones: las del duelo más `foe` (número de jugador o `user_id`; si falta, el último apuntado) y `surrender` (vale fuera de turno): `{type:"play", index, uid?, target?, foe?}`, `poker_swap`, `poker_play`, `poker_revert`, `end_turn`, `focus`. Vista: `{v, mode, you, n, over, round, active, order, turns, rules, players[{player, user_id, seat, alive, place, kills, timeouts, focus, guard_cap, guard_left}], sides[{player, hp, max, shield, mana, cap, lanes[{lane,...}], artifacts, handCount, deckCount, discardCount, poker{...}; la mía además hand y poker.hand/result}], sudden, elim, options?, result?}`; `options.hand[i].targets` son los objetivos contra el rival apuntado (`by_foe` si cambian según el rival; `"p"` = tú, `"e"` = ese rival). Errores: `not_your_turn`, `invalid_foe`, `invalid_card`, `stale_action`, `illegal:<motivo>`, `unknown_action`, `eliminated`, `match_over`. Plazo de turno: 90 s con 3-4 jugadores, 60 con 5-6, 45 con 7-8 (20 s si el jugador viene fallando). Reparto del bote en `escrow_settle` (redefinida en la migración): lee `matches.state.payout_user` y `ranking`, paga `floor(bote x bp / 10000)` (el resto al primero) y suma `stats_online.data.ffa` (`games`, `wins`, `kills`, `podiums`); sin ganador (partida abandonada) se devuelve la apuesta como siempre. `_rules_clean` también está redefinida (envuelve a la anterior): `guard_pct`, `bounty`, `target`, `sudden_round`.

**`tournament`**: `advance` (idempotente, cualquier miembro) y `withdraw` (retirarse). Cinco formatos, todos en `_shared/bracket.ts` (lógica pura, probada sin base de datos):
- `single_elim`: cuadro con byes para los mejores sembrados. `double_elim`: cuadro de ganadores (W), de perdedores (L, 2(k-1) rondas) y gran final F1 con revancha F2 solo si gana el de perdedores.
- `round_robin` (liguilla, método del círculo, una ronda no empieza hasta acabar la anterior), `swiss` (ceil(log2 n) rondas, emparejado por puntos sin repetir rival, descanso para el peor sin descanso previo) y `groups_then_elim` (grupos de liguilla 2/4/8 de hasta 5 jugadores, reparto en serpiente, pasan 2 por grupo y eliminatoria cruzada sin primer cruce del mismo grupo).
- Desempates de las tablas: puntos (1 por victoria), victorias entre los empatados, diferencia de partidas de las series, Buchholz y sembrado.
- Siembra `random` o `rating`. Cada partida es una sala hija 1 contra 1 (`tournament_match_create`, con los mazos de ese momento) al mejor de `best_of`; en las eliminatorias cada partida se crea en cuanto se conocen sus dos jugadores.
- **Plazo para presentarse** (`tournament_config.show_seconds`, 60-900 s, 180 por defecto): el cliente llama a `tournament_checkin(match_id)` al entrar en su partida (o su latido de presencia lleva la sala hija). Vencido el plazo: pierde quien no entró; si no entra nadie, pasa el mejor sembrado en las eliminatorias y no suma nadie en las tablas. La partida hija se cierra con `tournament_match_close` (estado `over`, evento `match_end`).
- **Faltas**: no presentarse o perder por 3 plazos de turno (`result.reason = timeout`) suma una falta; con `max_forfeits` (2) quedas fuera: tus partidas pendientes se pierden sin jugarse. Una partida cerrada sin ganador por `maintenance()` da falta a los dos. `withdraw` te saca del torneo (pierdes la partida en juego y las siguientes). Si el mazo de alguien ya no vale al emparejar, pierde por incomparecencia.
- **Cuota y bote**: `rooms.bet` por jugador, bloqueada en `escrow` en `room_start`. Al acabar, `tournament_complete` reparte todo al campeón (`payout = winner`) o 60/30/10 entre el podio (`podium`, los empates comparten), suma `tournaments_played` y `tournaments_won` y cierra la sala; es idempotente. Antes de empezar, `tournament_start` saca de la inscripción a quien ya no pueda pagar la cuota o tenga un mazo no válido (y, si se pide, a quien no esté listo).
- Los eliminados y retirados se anotan en `tournament_out` y `_prepare_enter` ya no los cuenta como «en partida».
- Los clientes leen todo con la RPC `tournament_get` (cuadro, jugadores con perfil, mi partida, `stale` = conviene llamar a `advance`) y llaman a `advance` cuando `stale` sea true y cada ~20 s mientras tengan el cuadro abierto. Sin tarea programada, el torneo solo avanza mientras alguien lo mira; `maintenance()` lo cierra y devuelve el bote a las 12 horas.

Cuadro (`tournaments.bracket`): `{format, seeding, players, seeds, opts, rounds:[{id, stage, round, depth, matches:[{id, slot, a, b, a_src, b_src, status, winner, loser, score:{a,b}, reason, match_id, started_at, show_by, group?, reset?}]}], tables, placements, champion, dropped, forfeits, groups?, swiss_total?, rev, advancing_at}`. `stage`: `main` (simple), `w`/`l`/`f` (doble), `league`, `swiss`, `group` + `ko`. `status`: `pending`, `playing`, `done`, `bye`, `void` (hueco que nunca tendrá jugador). `a_src`/`b_src` dicen de dónde sale cada hueco (`{k:"w"|"l", m:id}` ganador/perdedor de otra partida, `{k:"grp", g, r}` puesto de un grupo, `{k:"void"}`), así el cliente dibuja las líneas del cuadro antes de que se conozcan los jugadores. Los clientes ven su partida actual en `room_state(...).my_match_id` y en `tournament_get(...).my`.

## Bots de la cola (0027)

- **Cuándo:** `_queue_try_match` busca primero una persona; si no hay y el jugador lleva `_bot_wait_s(jugador, modo)` segundos en la cola de un modo de `bots.modes` (`duel`, `ranked`), `_queue_match_bot` crea la sala (`vs_bot = true`, apuesta 0) y la partida (`matches.bot` = personaje). Configuración en `server_config`: `bots` (`enabled`, `after_s` (espera fija si `wait.enabled = false`), `wait`, `modes`, `ranked_elo_factor`, `user_id`, `rating_spread`), `bot_names`, `bot_name_suffixes` y `bot_avatars` (retratos de `game/art/retratos/`).
- **Espera adaptativa (0042):** `carga = w_online·(en el menú) + w_lobby·(en salas) + w_match·(en partidas) + w_queue_same·(otros en tu cola) + w_queue_other·(en la otra cola)` con presencia de Vesperal Online de los últimos `presence_ttl_s` s (sin ti ni el bot); `espera = min_s + (max_s − min_s) · min(1, carga / full_load)^curve`. Por defecto `bots.wait = {enabled: true, min_s: 7, max_s: 24, full_load: 30, curve: 0.75, w_online: 1, w_lobby: 0.5, w_match: 0.6, w_queue_same: 8, w_queue_other: 3}`: sola 7 s, 3 en el menú ~10 s, otro en tu cola ~13 s, 10 en el menú y 4 jugando ~16 s, carga ≥ 30: 24 s. Funciones `_bot_load` y `_bot_wait_s` (solo servidor). El cliente no cambia: la cola enseña solo el tiempo.
- **Cuenta interna:** una sola (`bots.user_id`), creada por la migración en `auth.users` (correo `.invalid`, sin contraseña, bloqueada), con `profiles.is_bot`, nombre `u_xxxxxxxx`, presencia fija `match` y estadísticas a 0 (no sale en la clasificación). Si la migración no puede crearla, deja `bots.enabled = false` y la cola funciona como antes.
- **Personaje** (`_bot_persona(rating)`): `{user_id, name, username, avatar, rating (±rating_spread del jugador), level (1 < 1100 ≤ 2 < 1400 ≤ 3), wins, losses}`. La Edge Function `match` lo pone en `context.players` en lugar de la cuenta (con `avatar_art`).
- **Juego:** spec `{bot: true, level, deck: "auto", poker: "auto", mazo: []}`; `headless.lua` (`H.botSpec`) elige baraja según el nivel (1: Mesa lunar; 2: las cuatro básicas; 3: también Velo del eclipse y barajas de póker especiales) y usa el mazo de esa baraja del juego. `H.bot_act(state, user_id)` elige y aplica UNA acción (póker: un cambio si la mano es floja y la baza; cartas por `F.scorePlay` con ruido según el nivel; instantáneos en la ventana del rival si valen la pena; fin de turno) y responde como `act` más `bot_action`. La función `match` la llama al atender una consulta cuando `turn_user` es el bot y ya pasó `state.bot_at` (lo fija `scheduleBot` en cada `commit`: 8-10,5 s el primer turno (incluye la presentación «VS» del cliente, `_shared/intro.ts`), 2,6-4,8 s al empezar turno, 1,1-2,6 s entre acciones, 1,5-3,2 s en la ventana de instantáneos). Las acciones del jugador (`act`) no disparan al bot, así que rendirse en su turno nunca choca con una versión nueva.
- **Cierre** (`match_commit`): en una sala `vs_bot` no hay reparto de apuesta ni victorias/derrotas oficiales (se suman `stats_online.data.bot_wins` / `bot_losses` del jugador) ni Elo, salvo `ranked_elo_factor` > 0 (solo el jugador, K × factor contra la puntuación del personaje). `result.vs_bot = true`.
- **Pruebas:** `supabase/tests/bots_sql.sh` y `supabase/tests/bots_espera_sql.sh` (SQL), `scripts/test-bots.lua <game/>` (motor), `GAME=<game/> node --import ./supabase/tests/fakes/register_match.mjs --test supabase/tests/match_bot.test.ts` (Edge Function `match` con la base en memoria y el motor Lua en texlua) y el final de `scripts/test-bundle.lua`.

## Presentación «VS» (margen del primer plazo)

Todos los clientes enseñan ~3,75 s de presentación al empezar cada partida (fichas de los jugadores, «VS», cuenta atrás 3-2-1;
`game/online/versus.lua`) y no dejan jugar hasta que acaba. El servidor no espera a nadie: `_shared/intro.ts` (`VERSUS_INTRO_S = 4`) se
suma al margen del primer turno de `match/index.ts` (duelo, clasificatoria, torneos, cooperativo y todos contra todos: 20 + 4 s), al
primer plazo de cada mesa y al primer relevo por reloj de `relay_engine.ts` (20 + 4 s) y a la primera jugada del bot (`bot.ts`).

