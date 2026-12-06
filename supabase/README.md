# Servidor de Vesperal Online (Supabase)

Implementa la fase 1 del contrato [ONLINE.md](../ONLINE.md): base de datos con RLS, funciones RPC (`security definer`) y dos Edge Functions (`match`, `tournament`). Aquí no hay ninguna clave: los secretos van en GitHub Actions.

```
supabase/
  config.toml                 CLI de Supabase (local y enlace)
  migrations/0001..0007_*.sql tablas, RLS, Storage, RPC por tema
  seed.sql                    objetos de la tienda con los precios del juego (generado)
  functions/match/            partidas (poll / act)
  functions/tournament/       torneos (advance)
  functions/_shared/          cliente, auth, motor Lua (wasmoon) y registro de modos
  functions/_shared/lua/      json.lua y headless.lua (a mano) + game/ y bundle.ts (generados, no se suben)
  tests/                      pruebas con un Postgres normal y el motor Lua
../scripts/sync-lua.sh        copia las reglas del juego (luckicla/Vesperal)
../scripts/gen-catalog.lua    genera el catálogo de cartas y el seed desde los datos del juego
../scripts/test-headless.lua  juega duelos de prueba con el motor Lua
../.github/workflows/supabase.yml
```

## Desplegar

1. Crear el proyecto en Supabase y, en el repo, añadir los secretos `SUPABASE_URL`, `SUPABASE_ANON_KEY` (publishable), `SUPABASE_SERVICE_ROLE_KEY` (secret, `sb_secret_...`), `SUPABASE_ACCESS_TOKEN`, `SUPABASE_PROJECT_REF` y `SUPABASE_DB_PASSWORD` (opcional `VESPERAL_REPO_TOKEN` si luckicla/Vesperal es privado).
2. Push a `main` que toque `supabase/**` (o `workflow_dispatch`): el workflow clona luckicla/Vesperal, ejecuta `scripts/sync-lua.sh`, prueba el motor Lua, aplica las migraciones con `supabase db push --include-seed`, despliega las funciones con `--no-verify-jwt`, guarda la clave secreta como secreto `SB_SECRET_KEY` y deja Auth solo con correo (`scripts/auth-config.sh`: redirección `http://localhost:51735/callback`, GitHub desactivado).
3. Prueba real: lanzar a mano el workflow `Smoke` (`scripts/smoke.mjs`). En el panel, si se desea, `pg_cron` (Database > Extensions): las migraciones programan solas `maintenance()` cada 5 minutos y la rotación de la tienda a las 00:05 UTC cuando existe. Sin `pg_cron`, `get_shop()` crea la rotación del día al vuelo y `select public.maintenance()` se puede lanzar a mano o desde otra tarea.

En local: `scripts/sync-lua.sh <checkout de luckicla/Vesperal>`, `supabase start`, `supabase db reset` (aplica migraciones y seed) y `supabase functions serve`.

Cuando el juego cambie cartas: `lua scripts/gen-catalog.lua <game/> migration > supabase/migrations/00NN_catalogo.sql`. Cuando cambien los precios o sobres: editar `shop_items` (el seed usa `on conflict do nothing` y no pisa lo que edite un administrador).

## Pruebas (sin Supabase, sin Deno)

```
# Motor Lua: duelos completos entre mazos del juego, con el estado pasando por JSON entre cada acción
lua scripts/test-headless.lua <game/> 30          # texlua, lua5.3 o lua5.4

# SQL: base nueva `vtest` + simulación de auth/storage + todas las migraciones + recorrido de RPC y RLS
PGHOST=... PGPORT=... PGUSER=postgres supabase/tests/run_sql_tests.sh

# Torneos: lógica pura de los cinco formatos 4-32 jugadores (Node 22, sin Deno ni base de datos)
node --test supabase/tests/bracket.test.ts
# Torneos: la Edge Function `tournament` entera contra una base de datos falsa en memoria
node --import ./supabase/tests/fakes/register.mjs --test supabase/tests/tournament_fn.test.ts
tsc -p supabase/tests/tsconfig.json                # tipos (tsc --strict)
# Torneos: SQL de la migración 0014 (config, lista abierta, inscripción, cuota/escrow, check-in, cierre, eliminados, bote)
PGHOST=... PGPORT=... PGUSER=postgres supabase/tests/run_torneos_sql.sh

# SQL + Lua juntos: un duelo ranked completo contra las migraciones reales (init, act con versión, cierre, Elo)
PGHOST=... PGPORT=... PGUSER=postgres python3 supabase/tests/integration_match.py <game/>
```
Las Edge Functions (TypeScript/Deno) se revisaron con `tsc --strict` contra declaraciones de prueba; **no se han ejecutado en Deno**. Lo primero al desplegar: una petición `poll` a una partida real (carga de `wasmoon`).

## Errores

RPC: HTTP 400 `{"code":"P0001","message":"<codigo>"}`. Códigos frecuentes: `not_authenticated`, `insufficient_gold`, `not_found`, `not_member`, `not_host`, `already_in_match`, `room_full`, `room_not_lobby`, `players_not_ready`, `mode_not_available`, `deck_invalid`, `already_owned`, `daily_run_limit`, `already_imported`, `version_mismatch`. Edge Functions: `{ok:false, error:"<codigo>", ...}` con HTTP 400/401/403/404/409/501.

## Tablas y permisos

Las del contrato (sección 3) más internas: `server_config` (topes y modos activos), `card_catalog` (generado del juego), `gold_ledger` (todo movimiento de oro), `match_queue`. `anon` no puede nada; `authenticated` solo lee (RLS): lo propio, perfiles de todos, presencia de amigos y de quien comparte sala, salas y miembros de sus salas, `matches` **sin la columna `state`** (lleva la mano del rival), tienda y catálogo, y `stats_online` (rating/wins/losses) para la clasificación. `match_events` solo por la Edge Function. Todo lo demás es por RPC o clave de servicio. Las funciones de servicio (`match_commit`, `escrow_settle`, `escrow_refund`, `tournament_match_create`, `shop_rotate`, `maintenance`) solo las puede llamar `service_role`.

Storage: bucket público `avatars` (PNG, máx. 512 KB). Cada uno escribe solo el objeto `<uid>.png` (`profiles.avatar_path = 'avatars/<uid>.png'`, es decir bucket/objeto; URL pública: `<url>/storage/v1/object/public/avatars/<uid>.png`).

Al registrarse, un trigger crea perfil (nombre provisional `u_xxxxxxxx`, o el de `user_metadata.username` si es válido y está libre), monedero con 150 de oro, la colección de regalo del juego (`logic/mazo.lua` GIFT: 26 cartas, y el mazo inicial de 17), inventario (barajas `starter` y `clasica`), ajustes, estadísticas (rating 1000) y presencia.

## RPC

| RPC | Qué hace |
|---|---|
| `claim_username(name)` | Nombre único 3-16 `a-z0-9_`; reservados prohibidos; cambio cada 7 días (el primero, libre). |
| `search_users(prefix, "limit")` | Prefijo (mín. 2 letras, máx. 20) con índice; devuelve presencia y relación de amistad. Oculta a quien te ha bloqueado. |
| `get_profile(user_id)` | Perfil público con estadísticas, liga y presencia. |
| `leaderboard("limit","offset")` *(extra)* | Clasificación por rating. Ligas: Bronce <1100, Plata 1100, Oro 1300, Arcano 1500, Eclipse 1700. |
| `get_my_state()` | Oro, colección, inventario, ajustes, perfil y topes del día, de golpe. |
| `save_settings(data)` | Reemplaza los ajustes (objeto, máx. 16 KB). |
| `save_inventory(decks)` | Guarda `mazo` (máx. 17, ≤3 copias y nunca más de las que tienes), `deck` y `poker` (deben ser tuyos). Ignora cambios de barajas compradas. |
| `buy_pack(pack_id)` | Cobra y tira el sobre en el servidor con `rollPack` del juego (ver abajo). |
| `buy_item(item_id)` | Baraja, baraja de póker o cosmético; descuenta ofertas del día; `already_owned` si ya lo tienes. |
| `get_shop()` *(extra)* | Objetos con precio de hoy, si ya los tienes, y rotación del día. |
| `equip_cosmetic(kind, item_id)` *(extra)* | Equipa `frame`/`title` (en `profiles`) o `card_back`/`emblem` (en `inventory.cosmetics.equipped`). |
| `submit_offline_run(run_id, rewards)` | Aplica oro y cartas nuevas de una expedición con topes; un `run_id` repetido se descarta. |
| `import_local_profile(collection, gold, decks)` *(extra)* | Una vez por cuenta, con topes. |
| `friend_request` / `friend_respond` / `friend_remove` / `friends_list` | Amistades. Si el otro ya te había pedido, se acepta. Máx. 200 amigos y 50 solicitudes salientes. |
| `heartbeat("where", detail, room_id)` | Presencia (caduca a los 45 s). Devuelve `{server_time, invites}`. |
| `room_create / join / leave / set_ready / set_team / update_rules / kick / start / state` | Salas. Ver abajo. |
| `invite_send / invite_respond / my_invites` | Invitaciones a amigos (caducan a los 10 min). |
| `tournament_create(rules, bet, max_players, config)` *(0014)* | Crea la sala del torneo (`rules`: `format`, `seeding`, `best_of`, normas comunes; `config`: `title` ≤24, `public`, `show_seconds`, `max_forfeits`, `payout` = `winner`/`podium`). |
| `tournament_set_config(room_id, config)` / `tournament_list_open("limit")` / `tournament_join(room_id)` *(0014)* | Cambiar la config (anfitrión, sala previa), lista de torneos públicos con plazas, inscripción (público, o privado con invitación). |
| `tournament_start(room_id, kick_unready)` *(0014)* | Como `room_start`, quitando antes a quien no puede pagar la cuota o tiene mazo no válido. Devuelve `removed`. |
| `tournament_checkin(match_id)` / `tournament_get(tournament_id)` / `tournament_mine()` *(0014)* | Presentarse a la partida, vista completa del torneo (miembros y espectadores si es público), mis torneos abiertos. |
| `queue_join(mode, rating) / queue_leave / queue_poll` | Cola `ranked` o `duel`. `rating` se ignora: el servidor usa el real. Ventana ±100 que crece 25 por segundo hasta ±600. |

### Salas y apuestas

`room_create(mode, rules, bet, max_players)`: modos `duel`, `ranked`, `coop`, `relay`, `ffa`, `tournament` (límites 2, 2, 2-4, 4-12 pares, 3-8, 4-32). Las normas se limpian al guardar (claves desconocidas fuera, rangos): `bet`, `turn_seconds` (15-300, 90), `deck_rule` (`own`/`random`; `draft` se acepta pero `room_start` lo rechaza con `deck_rule_not_supported`), `max_rarity`, `poker_deck`, `hp`, `allow_mods`, más las de cada modo. `ranked` tiene normas fijas y sin apuesta. `room_join` por código (6 letras, sin I ni O) o por id si te han invitado o hay un amigo dentro. Estar en una sala previa y entrar en otra te saca de la primera; en una partida en curso, `already_in_match`.

`room_start` (solo anfitrión): todos listos, número de jugadores válido, mazos válidos para las normas, modo activo (`server_config.modes_enabled` = `duel`, `ranked`, `tournament`) y oro suficiente. Descuenta `bet` a cada uno y lo guarda en `escrow`; crea la partida con una instantánea de los mazos. **Reparto** (`match_commit` → `escrow_settle`): el bote entero a partes iguales entre los ganadores (el resto al primero); sin ganador (partida abortada), cada uno recupera lo suyo. El libro `gold_ledger` anota bloqueo, premio y devolución.

`match_commit` (solo servicio) guarda cada paso con control de versión, añade eventos y, al terminar, reparte el escrow, suma victorias/derrotas y, en `ranked`, aplica Elo (K=32, mínimo ±1).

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
Motor: `_shared/lua/headless.lua` ejecuta `logic/fight.lua` del juego tal cual (sin modificarlo) con `F.setEnv` (emit acumula, wait no espera). **Diferencias con el juego en solitario**: el segundo en jugar no recibe compensación; las cartas instantáneas solo se juegan en el propio turno (TODO: ventana de reacción en el turno del rival); no hay reliquias.
Modos `coop`, `relay` y `ffa`: `_shared/modes.ts` ya tiene el registro y la interfaz `ModeHandler` (`init/act/timeout/view/turnSeconds`); devuelven 501 `mode_not_implemented`, y `room_start` los rechaza hasta que se añadan a `server_config.modes_enabled`.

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
