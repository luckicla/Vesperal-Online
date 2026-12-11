# Vesperal Online: contrato común (v1)

Este documento manda sobre todo lo demás. Lo siguen el servidor (`supabase/` en este repo), el juego (`game/online/` en luckicla/Vesperial) y el launcher (luckicla/Vesperal-Launcher). Si algo no está aquí, se pregunta antes de inventarlo.

## 0. Normas del proyecto

- **Estilo:** el del juego y nada más (fuentes, paneles, botones dorados, fondo de remolino, pixel art). Nada se solapa con nada, a 1280x720 lógicos y en móvil.
- **Sprites:** no se inventa ningún sprite, icono ni imagen. Se usan los que ya hay en `game/art/`. Si hace falta uno nuevo, se describe en el informe y el usuario lo pide a ChatGPT.
- **Animaciones:** suaves (interpolación, fundidos, nada brusco). Respetan `options.motion`.
- **Textos:** en español en el código y en inglés en `game/lang_en_online.lua`.
- **Oro:** solo moneda del juego, nunca dinero real.

## 1. Arquitectura

- **Un solo juego.** El código online vive dentro del juego normal (`game/online/`). La compilación "Vesperal Online" es el mismo juego con `ONLINE_BUILD = true` en `game/online/build.lua`, que lo hace arrancar en el menú online. El normal usa la misma capa para amigos, presencia y sincronización si hay sesión.
- **Red:** `game/online/net.lua` hace peticiones HTTPS con `lua-https` si existe (LÖVE 12). Si no, usa `curl` en un hilo (`love.thread`), igual que hacía el antiguo actualizador (escritorio con LÖVE 11.5). No hay websockets: se consulta cada 1 s en partida, cada 3 s en sala y cada 15 s para la presencia. Todas las llamadas son asíncronas y nunca bloquean el dibujado.
- **Servidor:** Supabase. Postgres con RLS, funciones RPC en SQL (`security definer`) para todo lo que toca oro, colección o partidas, y Edge Functions (Deno) para la lógica de partida.
- **Autoridad:** el servidor manda en oro, colección, sobres, tienda, apuestas y partidas. El cliente solo pide acciones; nunca escribe directamente en `wallets`, `collections` ni `matches`.
- **Combate autoritativo:** la Edge Function `match` ejecuta en el servidor el mismo `game/logic/fight.lua` y `game/data/*.lua` del juego, con `npm:wasmoon` (Lua 5.4 en WebAssembly) y un modo sin animaciones (`F.headless = true`: `E.emit` acumula eventos y `E.wait` no espera). El despliegue copia esos archivos desde luckicla/Vesperial a `supabase/functions/_shared/lua/`.

## 2. Sesión

- **Escritorio:** se inicia sesión en el launcher: **nombre de usuario y contraseña** (sin correo), o correo y contraseña / enlace mágico para quien use un correo; no hay GitHub ni ningún otro OAuth. El launcher guarda la sesión cifrada (`safeStorage`) y la renueva sola. Al lanzar un juego crea `vesperal-session-<pid>.json` en la carpeta temporal del sistema, con permisos de solo usuario y este contenido: `{access_token, refresh_token, expires_at, user:{id, username}, url, anon_key}` (`anon_key` guarda la clave publishable). Pasa la ruta en la variable de entorno `VESPERAL_SESSION_FILE`. El juego la lee al arrancar, la borra y renueva el token él mismo con `refresh_token`.
- **Sin launcher (Android o el juego abierto suelto):** pantalla de inicio de sesión dentro del juego (pestañas Entrar con nombre o correo y Crear cuenta con nombre y contraseña). Si no hay sesión, el normal funciona igual que siempre sin conexión.
- **Configuración pública:** `game/online/config.lua` (juego) y `launcher/lib/online-config.js` (launcher) con la misma `URL` y la clave **publishable** (`sb_publishable_...`, equivale a la antigua anon y es pública). Proyecto: `https://lrexctfwxiuebrnzwyha.supabase.co` (ref `lrexctfwxiuebrnzwyha`, West EU, plan Free).
- **Claves nuevas (no son JWT):** la publishable y la secret (`sb_secret_...`) van **solo en la cabecera `apikey`**. En `Authorization: Bearer` va únicamente el `access_token` del usuario (esto vale para `/auth/v1`, `/rest/v1/rpc/*` y `/functions/v1/*`); sin sesión, la petición lleva solo `apikey`. La secret **nunca** va al launcher ni al juego: solo la usan las Edge Functions (como secreto `SB_SECRET_KEY`) y los workflows de GitHub Actions.
- **Edge Functions:** se despliegan con `--no-verify-jwt` (`verify_jwt = false` en `supabase/config.toml`) porque la puerta de enlace no acepta las claves nuevas; cada función valida al usuario con su `access_token` (`auth.getUser`) y responde 401 `not_authenticated` si falta o no es válido.
- **Autenticación:** nombre de usuario y contraseña, con correo opcional. GitHub y cualquier otro OAuth están quitados del código y desactivados en el proyecto.
  - **Cuenta con nombre.** Supabase Auth exige correo o teléfono, así que la cuenta usa un **correo interno derivado del nombre**: `<nombre en minúsculas>@u.vesperal.invalid` (dominio `.invalid`: nunca se envía nada). Lo calculan los clientes (`nombre.trim().toLowerCase()`); el dominio también está en `server_config.internal_email_domain`.
  - **Registro:** `POST /auth/v1/signup` con ese correo, la contraseña (mínimo 8) y `data: {username: "<nombre como lo escribió>"}`. El trigger `handle_new_user` reclama el nombre en `profiles` en el mismo alta: nombre = parte local del correo (3-16, `a-z 0-9 _ -`, al menos una letra o cifra; único sin distinguir mayúsculas; reservados: admin, vesperal, moderador, soporte, etc.; `u_xxxxxxxx` también); `display_name` conserva las mayúsculas escritas. Si no vale o está ocupado, el alta **falla entera** (Auth responde 500 `Database error saving new user`, sin detalle: el cliente vuelve a preguntar a `username_available` para decir el motivo). Con el alta hay sesión inmediata.
  - **Entrar:** «nombre o correo» + contraseña. Si lo escrito no lleva `@`, se convierte al correo interno y se hace `POST /auth/v1/token?grant_type=password`. Si falla y era un nombre, el cliente llama a `login_email(name, password)`, que devuelve el correo real de la cuenta **solo si la contraseña es correcta** (cuenta que añadió correo o cambió de nombre), y repite el inicio de sesión con él. Esto mantiene el nombre válido para entrar tras añadir un correo.
  - **Correo opcional:** RPC `set_account_email(email, password)` con la sesión (pide la contraseña: una sesión robada no puede cambiar el correo y recuperar la cuenta; 8 fallos bloquean 15 min). No se usa `PUT /auth/v1/user`: Auth lo rechaza en cuentas con correo interno (`Email address ... is invalid`, porque valida también el correo actual). Sustituye al interno como correo de acceso de Auth; solo sirve para **recuperar la contraseña** (`POST /auth/v1/recover`) y para el enlace mágico. Una cuenta sin correo real **no puede recuperar la contraseña** (no hay a dónde enviar nada): los clientes lo dicen claramente. Para que los correos de recuperación y de enlace mágico lleguen a cualquiera hace falta SMTP propio en Supabase (el SMTP por defecto solo entrega a miembros del equipo y con tope bajo). Nadie puede ponerse un correo interno ajeno (trigger `guard_internal_email`).
  - **Seguridad:** `mailer_autoconfirm` está activo para todos (los correos internos no se pueden confirmar y Supabase no deja activarlo solo para algunos), así que **el correo que se añade no se verifica**: vale para recuperar, pero una errata lo deja inútil, y alguien podría poner el correo de otra persona en su cuenta (solo recibiría esa persona los mensajes). Contraseña mínima 8. `username_available(name)` es lo único que dice si un nombre existe. `login_email` bloquea 15 min un nombre tras 8 fallos seguidos. Límites de Auth de Supabase (altas e inicios de sesión por IP) sin tocar. Redirección permitida para el enlace mágico: `http://localhost:51735/callback` (el launcher la escucha). El plan Free envía pocos correos por hora con el SMTP de Supabase.
- **Despliegue (GitHub Actions, sin acceso directo al proyecto):** en luckicla/Vesperal-Online, `supabase.yml` (push a `main` que toque `supabase/**` o `scripts/**`, o a mano) hace `supabase link`, `db push --include-seed`, `functions deploy --no-verify-jwt`, guarda `SB_SECRET_KEY` y deja Auth como arriba (`scripts/auth-config.sh`: sin confirmación de correo, contraseña mínima 8); `smoke.yml` (a mano) prueba el proyecto real de punta a punta con usuarios de prueba que borra al final. Secretos: Online `SUPABASE_URL`, `SUPABASE_ANON_KEY`, `SUPABASE_SERVICE_ROLE_KEY`, `SUPABASE_DB_PASSWORD`, `SUPABASE_PROJECT_REF`, `SUPABASE_ACCESS_TOKEN`; Launcher `SUPABASE_URL`, `SUPABASE_ANON_KEY`, `SUPABASE_PROJECT_REF`. Los valores nunca se escriben en código, logs ni commits.

## 3. Datos (tablas)

Todas con RLS. "Lectura propia" significa `auth.uid() = user_id`.

| Tabla | Campos clave | Quién escribe |
|---|---|---|
| `profiles` | `id` (= auth uid), `username` (único, citext, 3-16, `a-z0-9_-`, siempre en minúsculas), `display_name`, `avatar_path` (Storage `avatars/<uid>.png`), `frame_item`, `title_item`, `created_at` | el propio usuario (salvo cosméticos, por RPC) |
| `presence` | `user_id`, `where` (`launcher`/`offline`/`online`/`lobby`/`match`), `detail`, `room_id`, `updated_at` | RPC `heartbeat` |
| `wallets` | `user_id`, `gold` | solo RPC |
| `collections` | `user_id`, `card_id`, `count`, `foils`, `fullarts` | solo RPC |
| `foil_copies` (0040) | `user_id`, `card_id`, `style` (una fila por copia foil; estilos en `foil_styles`) | solo RPC (disparador de `collections`) |
| `inventory` | `user_id`, `decks` (jsonb: barajas compradas, mazo y barajas elegidas **del juego normal**), `online_decks` (jsonb `{mazo, deck, poker}`: mazo y barajas elegidas **de Vesperal Online**, propios, 0025), `cosmetics` (jsonb) | RPC (`save_inventory` y `save_online_decks` validan contra lo que posees) |
| `settings` | `user_id`, `data` (jsonb con las opciones del juego) | el propio usuario |
| `stats_online` | `user_id`, `rating`, `wins`, `losses`, `data` (jsonb) | solo servidor. Las estadísticas offline **no** se suben |
| `friendships` | `a`, `b` (a < b), `status` (`pending`/`accepted`/`blocked`), `requested_by` | RPC |
| `rooms` | `id`, `code` (6 letras), `mode`, `host`, `rules` (jsonb), `bet`, `status` (`lobby`/`playing`/`finished`), `max_players`, `created_at` | RPC |
| `room_members` | `room_id`, `user_id`, `team`, `seat`, `ready`, `joined_at` | RPC |
| `invites` | `id`, `from_user`, `to_user`, `room_id`, `status`, `created_at` | RPC |
| `matches` | `id`, `room_id`, `mode`, `state` (jsonb autoritativo), `version`, `turn_user`, `deadline`, `finished` | Edge Function `match` |
| `match_events` | `match_id`, `seq`, `for_user` (null = todos), `data` (jsonb) | Edge Function `match` |
| `tournaments` | `id`, `room_id`, `format`, `seeding`, `bracket` (jsonb), `round` | Edge Function `tournament` |
| `escrow` | `room_id`, `user_id`, `amount` | RPC (apuestas) |
| `shop_items` | `id`, `kind` (`pack`/`deck`/`poker_deck`/`bundle`/`card_back`/`frame`/`title`/`emblem`/`background`/`poker_back`/`nameplate`/`entry_fx`/`win_fx`/`phrase`), `price`, `data`, `art` | administrador |
| `shop_rotation` | `day`, `items` (jsonb: escaparate, ofertas, carteles) | tarea programada |
| `offline_runs` | `user_id`, `run_id`, `rewards`, `at` | RPC `submit_offline_run` |

## 4. RPC (las llama el cliente con `POST /rest/v1/rpc/<nombre>`)

- **Cuenta:** `username_available(name)` y `login_email(name, password)` (las dos también sin sesión, solo con la publishable), `set_account_email(email, password)` (con sesión), `claim_username(name)` (las cuentas que aún usan el correo interno no pueden cambiar de nombre: `username_fixed`), `search_users(prefix, limit)` (autocompletado: devuelve `id, username, display_name, avatar_path`, la presencia y si ya sois amigos), `get_profile(user_id)`.
- **Datos:** `get_my_state()` (oro, colección, inventario, ajustes y cosméticos, todo junto), `save_settings(data)`, `save_inventory(decks)`, `buy_pack(pack_id)` (el servidor tira el sobre y devuelve las cartas), `buy_item(item_id)`, y la tienda (0015): `get_shop()`, `buy_offer(offer_id, expected_price)`, `open_pack_online(pack_id, expected_price)`, `equip_cosmetic(kind, item_id)`, `get_cosmetics(user_ids)`, `submit_offline_run(run_id, rewards)` (el servidor aplica tope de oro y cartas por expedición y por día, y descarta repetidos).
- **Amigos:** `friend_request(user_id)`, `friend_respond(user_id, accept)`, `friend_remove(user_id)`, `friends_list()` (con presencia y foto).
- **Presencia:** `heartbeat(where, detail, room_id)` (caduca a los 45 s).
- **Salas:** `room_create(mode, rules, bet, max_players)`, `room_join(code_or_id)`, `room_leave(room_id)`, `room_set_ready(room_id, ready)`, `room_set_team(room_id, team)`, `room_update_rules(room_id, rules, bet)` (solo el anfitrión), `room_set_loadout(room_id, loadout)` *(0037: tu mazo y tu baraja de póker para esa sala: `null` = lo guardado, `{mazo:[...]}` = mazo temporal, `{poker:id}`; errores `deck_locked`, `poker_locked`, `deck_invalid`, `deck_rarity`, `not_owned`)*, `room_kick(room_id, user_id)`, `room_start(room_id)` (bloquea las apuestas en `escrow` y crea la partida o el torneo), `room_state(room_id)`, `invite_send(user_id, room_id)`, `invite_respond(invite_id, accept)`, `my_invites()`.
- **Torneos (migración 0022):** `tournament_create(rules, bet, max_players, config)`, `tournament_set_config(room_id, config)`, `tournament_list_open("limit")`, `tournament_join(room_id)`, `tournament_start(room_id, kick_unready)`, `tournament_checkin(match_id)`, `tournament_get(tournament_id)`, `tournament_mine()`.
- **Emparejamiento:** `queue_join(mode, rating)`, `queue_leave()`, `queue_poll()`.
  - **Bots (0027):** si en la cola de `ranked` o `duel` no aparece nadie en un tiempo que depende de la gente conectada (0042: 7 s con el servidor vacío, hasta 24 s con mucha gente; `bots.wait`), `queue_poll` empareja con un rival automático: una cuenta interna con un personaje por partida (nombre creíble al azar, retrato que ya existe en `game/art/retratos/` y puntuación cercana). Para el cliente es una partida normal (`matched` con `room_id` y `match_id`); en el contexto de `match` el bot trae `display_name`, `username`, `avatar_path = null` y **`avatar_art`** (ruta del retrato del juego) con su puntuación y liga. Sus turnos los juega la Edge Function `match` con las reglas del juego (`H.bot_act`), una acción por consulta con 1-3 s de retardo (8-10,5 s en el primer turno, que incluye la presentación «VS»). **No mueve Elo** (`bots.ranked_elo_factor` = 0), no cuenta en victorias/derrotas de `stats_online` (va a `data.bot_wins`/`bot_losses`) y no hay oro en juego (la cola no lleva apuesta y el bot nunca entra en salas). En el servidor: `rooms.vs_bot`, `matches.bot` (personaje) y `result.vs_bot = true`. **Partida rápida de grupo (0048):** `queue_join('coop'|'relay'|'ffa')` con el mismo contrato; con `gqueue.<modo>.fill` personas (4) empieza al instante y, si no, tras la misma espera adaptativa se rellenan los huecos con bots (cuentas internas `bots.group_user_ids`, personajes en `matches.bot.bots`). La respuesta `waiting` añade `group, players, min, fill`; al emparejar el cliente pide `room_state` y abre la escena del modo. Coop: bots en piloto automático; FFA: `ffa_headless.bot_act`; relevos: `botNext/botAct` del motor (equipos equilibrados). Sin oro ni Elo; las victorias van a `bot_wins/bot_losses`. Torneos no tienen cola.

**Edge Functions** (`POST /functions/v1/<nombre>` con el token del usuario):
- `match`, con dos acciones:
  - `{op:"poll", match_id, since}` devuelve los eventos nuevos y la vista del estado para ese jugador (sin ver la mano del rival).
  - `{op:"act", match_id, version, action}` aplica la acción con las reglas del juego, guarda, añade eventos y reparte el oro al terminar.
- `tournament`: `{op:"advance", tournament_id}` recoge resultados, aplica incomparecencias y empareja lo que toque; `{op:"withdraw", tournament_id}` retira al jugador.

## 5. Modos y normas (`rooms.rules`)

Comunes a todos los modos: `bet` (0 = sin apuesta; se reparte al ganador o al equipo ganador), `turn_seconds`, `deck_rule` (`own`/`random`/`draft`), `max_rarity`, `poker_deck` (`own`/`clasica`/…), `hp`, `allow_mods` (false en clasificatoria).

- `duel`: 1 contra 1. `best_of` (1/3/5).
- `ranked`: 1 contra 1 con puntuación Elo (`stats_online.rating`), ligas Bronce, Plata, Oro, Arcano y Eclipse, y normas fijas.
- `coop`: 2-4 jugadores contra una expedición (mapa compartido; en cada lugar se vota a dónde ir).
  - Mesa común contra el jefe, con los carriles de cada jugador.
  - Pasar carta: 1 por turno a un compañero.
  - Cartas en pareja: efecto extra si un compañero juega una del mismo palo ese turno.
  - Póker compartido: se juntan las manos y se eligen entre todos las 5 mejores.
  - Botín por turnos de elección.
  - **Jefes del cooperativo**, más duros que los del normal:
    - **Doble línea:** dos filas de carriles; la de atrás protege y refuerza a la de delante.
    - Más maná por turno y más vida, que escalan con el número de jugadores.
    - Varias fases con habilidades propias (invocar, castigar al que más daño hace, robar una carta del póker compartido…).
    - Una baza de póker propia más fuerte.
  - Normas: `acts` (1-3), `difficulty`, `boss_set`.
- `relay`: equipos (mínimo 4 jugadores, en número par), con tantas mesas como parejas de rivales.
  - Tras cada ronda, todos los de un equipo giran a la mesa de la derecha y siguen la partida que dejó su compañero (su mazo, su vida, su mesa y su póker).
  - Con 4 jugadores el giro es fijo y siempre cambias de rival; con más, es aleatorio.
  - Normas: `win` (`team_hp`/`rounds`/`last_table`), `rounds`, `team_hp`, `team_names`, `round_turns` (turnos por silla y ronda, 1-4, 2 por defecto), `rotation` (`auto`/`fixed`/`random`) y `rotate_seconds` (0029: relevo por reloj; cada 25 s por defecto, 15-90, el servidor gira a todos a la vez aunque estén a mitad de turno; 0 = el relevo clásico por turnos). Formatos de la vista y de los eventos: `supabase/README.md`, «Modo `relay`».
- `ffa`: todos contra todos (3-8 jugadores, carriles compartidos).
  - Normas: `win` (`team_hp`/`rounds`/`last_table`), `rounds`, `team_hp`, `team_names`.
- `ffa`: todos contra todos (3-8 jugadores). Cada uno tiene su propia mesa de 4 carriles y juega por turnos en un orden al azar que no cambia; en su turno elige A QUIÉN apunta (sus hechizos, su baza y el ataque de sus criaturas van contra ese rival; el carril N se enfrenta al carril N del rival). Se elimina a 0 de vida; gana el último en pie.
  - **Guardia** (contra «todos a por el mismo»): entre dos turnos de un jugador, los rivales no pueden quitarle más de `guard_pct` % de su vida máxima con golpes al héroe (lo que pasa se disipa; las criaturas sí caen sin tope). La ronda 1 es de calentamiento (nadie daña héroes) y con dos jugadores en pie no hay guardia.
  - **Muerte súbita**: pasada la ronda `sudden_round` (automática: 8 con 3-4 jugadores, 7 con 5-6, 6 con 7-8), al empezar cada ronda todos pierden a la vez 2 x (ronda - `sudden_round`) de vida (sin escudo).
  - **Bote**: 20 % por bajas y 80 % por puesto (tabla por número de jugadores en `ffa.lua`, `M.LADDER`); el servidor lo reparte en `escrow_settle` (el resto, al primero). **Desconexión**: cada plazo de turno vencido pasa el turno; tres seguidos eliminan. Rendirse elimina al instante y vale fuera de turno.
  - Normas: `guard_pct` (20-100, 40), `bounty` (bool, true: quien elimina se cura 20 % y roba 2), `target` (`free` | `ring`: siempre el siguiente jugador en pie), `sudden_round` (4-30, opcional).
- `tournament`: 4-32 jugadores.
  - `format`: `single_elim`, `double_elim`, `round_robin`, `swiss` o `groups_then_elim`.
  - `seeding`: `random` o `rating`.
  - `match_mode`: `duel`, con su `best_of`.
  - Configuración propia (`tournament_config`, fuera de `rules`): `title` (24), `public` (sale en la lista de abiertos), `show_seconds` (plazo para presentarse a cada partida, 60-900), `max_forfeits` (faltas antes de quedar fuera, 1-5) y `payout` (`winner` o `podium` 60/30/10).
  - Cuota = `bet` por jugador (escrow al empezar). Sin presentarse a tiempo se pierde la partida; con `max_forfeits` faltas quedas fuera.

## 6. Pantallas (en `game/online/scenes/`) y quién las hace

- `online_menu`: botón JUGAR grande, accesos a Amigos, Tienda, Bazar, Perfil, Clasificación y Torneos.
- `modes`: elegir modo, con su descripción y normas por defecto. Crear o buscar sala, y entrar por código.
- `lobby`: sala previa común a todos los modos.
  - Modo y normas: el anfitrión las edita, los demás las ven.
  - Jugadores con foto, equipo, listo; apuesta y chat rápido (frases fijas).
  - Invitar amigos, código para compartir y cuenta atrás al empezar.
- `friends`: panel de amigos, accesible desde el menú principal del normal y del online.
  - Buscador con autocompletado mientras escribes; solicitudes entrantes y salientes.
  - Lista con foto y estado en directo (en el launcher, jugando al normal, online, en sala, en partida).
  - Botones Invitar, Unirse a su partida, Perfil y Quitar; avisos de invitación con Aceptar o Rechazar.
- `shop`: Tienda online en horizontal, llamativa (carteles, ofertas del día, cosméticos de perfil, dorsos, marcos y títulos). El Bazar de siempre sigue siendo la tienda del juego, y con sesión compra a través del servidor.
- `profile`: foto (se sube a Storage), marco, título y estadísticas online.
- Partidas: reutilizan `scenes/combat.lua` con un "conductor" de red (`game/online/driver.lua`). Las acciones se envían al servidor y los eventos que vuelven se animan como los del combate local.

## 7. Sincronización con el normal

- Con sesión, al abrir el juego: `get_my_state()` sustituye oro, colección, inventario, ajustes y foto del perfil local por los del servidor. Las estadísticas offline se quedan en local.
- **Mazos propios de Vesperal Online (0025):** el mazo de 17 cartas y la baraja elegida (héroe y póker) de Vesperal Online NO se comparten con el juego normal (colección, oro, ajustes, foto y barajas compradas sí). El juego normal sigue con `save_inventory` / `inventory.decks.mazo`; Vesperal Online usa `save_online_decks(decks)` y lee `get_my_state().inventory.online` (`{mazo, deck, poker}`; ausente hasta que se guardan: el cliente hace una copia del mazo actual la primera vez y la sube). Todas las partidas online (duelo, clasificatoria, cooperativo, relevos, todos contra todos y torneos) usan el mazo ONLINE: pasan por `_member_spec`, que lee `online_decks` (y, si una cuenta aún no tiene, una copia de las del juego normal).
- Comprar en el Bazar con sesión: `buy_pack` o `buy_item` en el servidor.
- Al terminar una expedición del normal con sesión: `submit_offline_run`, y el servidor decide cuánto se acepta.
- La primera vez que se inicia sesión con un perfil local, el servidor toma lo local con los mismos topes, una sola vez.
- Sin conexión, el normal sigue funcionando y guarda en una cola lo pendiente de enviar.
- **Oro infinito del modo depuración (0030/0031, cambiado en 0054):** con el modo depuración del juego y sesión, el cliente llama a `debug_gold_set(true/false)` (solo activar/desactivar; el saldo lo calcula el servidor). Al activar guarda `wallets.debug_prev` (si ya estaba activo no lo pisa); mientras está activo `_gold_add` no resta las compras (`buy_pack`, `buy_item`, `buy_bundle`) ni suma las repetidas (`pack_dupes`); al desactivar el saldo vuelve a `least(saldo, debug_prev)`. Quién puede activarlo: `_is_dev_account` (0031: todas las cuentas mientras `debug_gold_everyone` sea `true`; para limitarlo a `dev_usernames`/`dev_user_ids`, ponerlo en `false`). `debug_refill_gold()` queda solo para clientes antiguos y ya no sube el saldo. La 0054 también puso el oro de todas las cuentas a 225 una sola vez (marca `server_config.gold_reset_225`, apunte `reset_225` en `gold_ledger`) y bajó el tope de oro de `import_local_profile` a 225.

## 8. Formatos (los fija el servidor; detalle y errores en `supabase/README.md`)

Todas las RPC devuelven `jsonb`; los errores llegan como HTTP 400 con `{"message": "<codigo>"}` (códigos cortos en inglés, p. ej. `insufficient_gold`). Las Edge Functions devuelven `{ok:false, error:"<codigo>"}`. Los parámetros se llaman exactamente como en la sección 4 (`"limit"`, `"where"`, `code_or_id`...).

- **Ids de tienda** (`shop_items.id`): `pack:<id del juego>` (`pack:vela`), `deck:<id>` (`deck:ember`), `poker_deck:<id>` (`poker_deck:dorada`) y cosméticos `<kind>:<id>` (`frame:*`, `title:*`, `card_back:*`, `emblem:*`, `background:*`, `poker_back:*`, `nameplate:*`, `entry_fx:*`, `win_fx:*`, `phrase:*`; los lotes, `bundle:*`). `buy_pack` acepta también el id corto del juego (`vela`).
- `get_my_state()` → `{gold, collection:[{card_id,count,foils,fullarts}], inventory:{decks:{decks:{id:true}, pokerDecks:{id:true}, mazo:[card_id], deck, poker}, cosmetics:{owned:{frame:{id:true},title,card_back,emblem}, equipped:{card_back,emblem}}}, settings:{data}, profile:{id,username,display_name,avatar_path,frame_item,title_item}, stats:{rating,wins,losses,league}, imported, daily, server_time}`.
- `buy_pack(pack_id)` → `{pack, price, cards:[{id,new,gold,foil,full,rarity,foil_style}], gold_back, gold}` (`gold` = saldo tras la compra; las cartas ya vienen ordenadas, la mejor la última; `foil_style` = estilo sorteado en el servidor para esa copia foil, null si no es foil).
- `get_foil_styles()` (0040) → `{styles: {card_id: [estilo, ...]}}`: el estilo de cada copia foil (foil, gold, holo, frost, poly, aurora, glass, eclipse), de más raro a más común. Los estilos de foil ya no son cosméticos ni se venden (la Tienda es solo estética: ver supabase/README.md, 0040).
- `buy_item(item_id)` → `{item, price, gold, granted}` (no vale para sobres ni lotes: `wrong_kind`). `buy_offer(offer_id, expected_price)` → igual; compra algo que HOY está en oferta (`not_in_offer` si no) o un lote (precio propio menos lo que ya tienes); `price_changed` si el precio de ahora no es `expected_price`. `open_pack_online(pack_id, expected_price)` → como `buy_pack` (misma guarda de precio).
- `get_shop()` → `{day, items:[{id, kind, price, price_today, percent, scope:'daily'|'weekly'|null, data:{name,text,rarity,suit?,items?}, art, owned, available, contents?}], daily:[{id,percent,price,price_today,owned}], weekly:[...], bundles:[ids], bundle, banners:[{kind,...}], featured:[ids], season:{key,month}, daily_ends, weekly_ends, server_time, rotation}`. Las ofertas son deterministas por fecha UTC (4 del día con 15-35 %: un sobre y tres cosméticos o barajas; 4 de la semana con 30-50 %); lo publicado no cambia aunque cambie el catálogo.
- `equip_cosmetic(kind, item_id)` (`kind` = `frame|title|card_back|emblem|background`; `item_id` null = quitar) → `{kind, item, equipped:{frame,title,card_back,emblem,background}}`. `get_cosmetics(user_ids)` → `{user_id:{frame,title,card_back,emblem,background}}` (máx. 50; sin quien te bloqueó). Los equipados también están en `profiles` (`frame_item`, `title_item`, `emblem_item`, `card_back_item`, `background_item`) y la función `public._cosmetics_json(user_id)` los devuelve juntos para añadirlos a `get_profile`, `friends_list` o `room_state`.
- **Perfil público (0035)** — lo ve todo el mundo (también sin sesión, con la clave publicable) y solo lleva datos públicos (nunca correo, oro, colección, ajustes ni inventario): `get_public_profile(user_id, username)` (por id o por nombre exacto; sin argumentos y con sesión, el propio) → `{id, username, display_name, avatar_path, created_at, is_bot, cosmetics:{frame,title,card_back,emblem,background,poker_back,nameplate,entry_fx,win_fx,phrase}, items:{<id equipado>:{id,kind,name,text,rarity,suit,style}}, stats:{rating,wins,losses,games,win_pct,league,rank}, friendship, is_friend, is_self, presence}` (`presence` solo la propia, de amigos o de quien comparte sala; null si no). `get_public_profiles(user_ids)` → `{user_id:{id,username,display_name,avatar_path,cosmetics,stats:{rating,league}}}` (máx. 50). `leaderboard` y `search_users` llevan `cosmetics` en cada fila; `get_profile` lleva `items` y `stats.rank` y ya no enseña la presencia de quien no es amigo ni comparte sala.
- `save_inventory(decks)`: `decks = {mazo:[card_id], deck, poker}`. Las barajas compradas (`decks`, `pokerDecks`) solo las cambia el servidor. `save_settings(data)`: objeto de hasta 16 KB.
- `import_local_profile(collection, gold, decks)`: una sola vez por cuenta (`profiles.imported_at`). `collection` = `{card_id: copias}` o la lista de `get_my_state`; `decks` = `{decks:{id:true}, pokerDecks:{id:true}, mazo:[...]}`. Con topes (5000 de oro, 3 copias por carta, 80 cartas distintas).
- `submit_offline_run(run_id, rewards)`: `rewards = {gold, cards:{card_id:1}}` → `{run_id, duplicate, applied:{gold,cards}, clamped, gold, daily}`.
- `search_users(prefix, "limit")` → `[{id, username, display_name, avatar_path, presence, friendship, is_friend}]`. `friends_list()` → `[{user_id, username, display_name, avatar_path, status, direction, presence, joinable}]`. `presence` = `{where, detail, room_id, updated_at}` (`offline` si hace más de 45 s del último latido).
- `room_*`, `room_state` → `{room:{id,code,mode,host,rules,bet,status,max_players}, members:[{user_id,username,display_name,avatar_path,team,seat,ready,is_host,loadout:{kind:saved|temp|random,size,poker,ok,deck_locked,poker_locked},presence}], my_loadout, match_id, tournament_id, my_match_id, escrow_total, server_time}`. `room_start` pasa la sala a `playing` y crea `matches` (o `tournaments`).
- `queue_join/queue_poll/queue_leave` → `{status:'idle'|'waiting'|'matched', room_id, match_id}`.
- Edge `match`: `{op:"poll", match_id, since}` → `{ok, match, events:[{seq,kind,data}], last_seq, view}`; `{op:"act", match_id, version, action}` → igual. Acciones del duelo: `{type:"play",index,uid?,target?}`, `{type:"poker_swap",idx:[...]}`, `{type:"poker_play"}`, `{type:"poker_revert"}`, `{type:"end_turn"}`, `{type:"surrender"}`. Los lados son `"p"` y `"e"` (`view.you` dice cuál eres); `view.options` lista lo que puedes hacer ahora (cartas jugables con sus objetivos válidos).
- Edge `tournament`: `{op:"advance", tournament_id}` → `{ok, tournament:{id, room_id, format, seeding, round, finished, champion, bracket}}`.
