# Vesperal Online: contrato común (v1)

Este documento manda sobre todo lo demás. Lo siguen el servidor (`supabase/` en este repo), el juego (`game/online/` en luckicla/Vesperal) y el launcher (luckicla/Vesperal-Launcher). Si algo no está aquí, se pregunta antes de inventarlo.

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
- **Combate autoritativo:** la Edge Function `match` ejecuta en el servidor el mismo `game/logic/fight.lua` y `game/data/*.lua` del juego, con `npm:wasmoon` (Lua 5.4 en WebAssembly) y un modo sin animaciones (`F.headless = true`: `E.emit` acumula eventos y `E.wait` no espera). El despliegue copia esos archivos desde luckicla/Vesperal a `supabase/functions/_shared/lua/`.

## 2. Sesión

- **Escritorio:** se inicia sesión en el launcher (solo con correo: contraseña, registro y enlace mágico; no hay GitHub ni ningún otro OAuth). El launcher guarda la sesión cifrada (`safeStorage`) y la renueva sola. Al lanzar un juego crea `vesperal-session-<pid>.json` en la carpeta temporal del sistema, con permisos de solo usuario y este contenido: `{access_token, refresh_token, expires_at, user:{id, username}, url, anon_key}` (`anon_key` guarda la clave publishable). Pasa la ruta en la variable de entorno `VESPERAL_SESSION_FILE`. El juego la lee al arrancar, la borra y renueva el token él mismo con `refresh_token`.
- **Sin launcher (Android o el juego abierto suelto):** pantalla de inicio de sesión dentro del juego (correo y contraseña). Si no hay sesión, el normal funciona igual que siempre sin conexión.
- **Configuración pública:** `game/online/config.lua` (juego) y `launcher/lib/online-config.js` (launcher) con la misma `URL` y la clave **publishable** (`sb_publishable_...`, equivale a la antigua anon y es pública). Proyecto: `https://lrexctfwxiuebrnzwyha.supabase.co` (ref `lrexctfwxiuebrnzwyha`, West EU, plan Free).
- **Claves nuevas (no son JWT):** la publishable y la secret (`sb_secret_...`) van **solo en la cabecera `apikey`**. En `Authorization: Bearer` va únicamente el `access_token` del usuario (esto vale para `/auth/v1`, `/rest/v1/rpc/*` y `/functions/v1/*`); sin sesión, la petición lleva solo `apikey`. La secret **nunca** va al launcher ni al juego: solo la usan las Edge Functions (como secreto `SB_SECRET_KEY`) y los workflows de GitHub Actions.
- **Edge Functions:** se despliegan con `--no-verify-jwt` (`verify_jwt = false` en `supabase/config.toml`) porque la puerta de enlace no acepta las claves nuevas; cada función valida al usuario con su `access_token` (`auth.getUser`) y responde 401 `not_authenticated` si falta o no es válido.
- **Autenticación:** solo correo (contraseña, registro y enlace mágico). GitHub y cualquier otro OAuth están quitados del código y desactivados en el proyecto. Redirección permitida para el enlace mágico: `http://localhost:51735/callback` (el launcher la escucha). El plan Free envía pocos correos por hora con el SMTP de Supabase.
- **Despliegue (GitHub Actions, sin acceso directo al proyecto):** en luckicla/Vesperal-Online, `supabase.yml` (push a `main` que toque `supabase/**` o `scripts/**`, o a mano) hace `supabase link`, `db push --include-seed`, `functions deploy --no-verify-jwt`, guarda `SB_SECRET_KEY` y deja Auth como arriba (`scripts/auth-config.sh`); `smoke.yml` (a mano) prueba el proyecto real de punta a punta con usuarios de prueba que borra al final. Secretos: Online `SUPABASE_URL`, `SUPABASE_ANON_KEY`, `SUPABASE_SERVICE_ROLE_KEY`, `SUPABASE_DB_PASSWORD`, `SUPABASE_PROJECT_REF`, `SUPABASE_ACCESS_TOKEN`; Launcher `SUPABASE_URL`, `SUPABASE_ANON_KEY`, `SUPABASE_PROJECT_REF`. Los valores nunca se escriben en código, logs ni commits.

## 3. Datos (tablas)

Todas con RLS. "Lectura propia" significa `auth.uid() = user_id`.

| Tabla | Campos clave | Quién escribe |
|---|---|---|
| `profiles` | `id` (= auth uid), `username` (único, citext, 3-16, `a-z0-9_`), `display_name`, `avatar_path` (Storage `avatars/<uid>.png`), `frame_item`, `title_item`, `created_at` | el propio usuario (salvo cosméticos, por RPC) |
| `presence` | `user_id`, `where` (`launcher`/`offline`/`online`/`lobby`/`match`), `detail`, `room_id`, `updated_at` | RPC `heartbeat` |
| `wallets` | `user_id`, `gold` | solo RPC |
| `collections` | `user_id`, `card_id`, `count`, `foils`, `fullarts` | solo RPC |
| `inventory` | `user_id`, `decks` (jsonb: barajas compradas, mazo, barajas de póker), `cosmetics` (jsonb) | RPC (`save_inventory` valida contra lo que posee) |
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
| `shop_items` | `id`, `kind` (`pack`/`deck`/`poker_deck`/`card_back`/`frame`/`title`/`emblem`), `price`, `data`, `art` | administrador |
| `shop_rotation` | `day`, `items` (jsonb: escaparate, ofertas, carteles) | tarea programada |
| `offline_runs` | `user_id`, `run_id`, `rewards`, `at` | RPC `submit_offline_run` |

## 4. RPC (las llama el cliente con `POST /rest/v1/rpc/<nombre>`)

- **Cuenta:** `claim_username(name)`, `search_users(prefix, limit)` (autocompletado: devuelve `id, username, display_name, avatar_path`, la presencia y si ya sois amigos), `get_profile(user_id)`.
- **Datos:** `get_my_state()` (oro, colección, inventario, ajustes y cosméticos, todo junto), `save_settings(data)`, `save_inventory(decks)`, `buy_pack(pack_id)` (el servidor tira el sobre y devuelve las cartas), `buy_item(item_id)`, y la tienda (0015): `get_shop()`, `buy_offer(offer_id, expected_price)`, `open_pack_online(pack_id, expected_price)`, `equip_cosmetic(kind, item_id)`, `get_cosmetics(user_ids)`, `submit_offline_run(run_id, rewards)` (el servidor aplica tope de oro y cartas por expedición y por día, y descarta repetidos).
- **Amigos:** `friend_request(user_id)`, `friend_respond(user_id, accept)`, `friend_remove(user_id)`, `friends_list()` (con presencia y foto).
- **Presencia:** `heartbeat(where, detail, room_id)` (caduca a los 45 s).
- **Salas:** `room_create(mode, rules, bet, max_players)`, `room_join(code_or_id)`, `room_leave(room_id)`, `room_set_ready(room_id, ready)`, `room_set_team(room_id, team)`, `room_update_rules(room_id, rules, bet)` (solo el anfitrión), `room_kick(room_id, user_id)`, `room_start(room_id)` (bloquea las apuestas en `escrow` y crea la partida o el torneo), `room_state(room_id)`, `invite_send(user_id, room_id)`, `invite_respond(invite_id, accept)`, `my_invites()`.
- **Emparejamiento:** `queue_join(mode, rating)`, `queue_leave()`, `queue_poll()`.

**Edge Functions** (`POST /functions/v1/<nombre>` con el token del usuario):
- `match`, con dos acciones:
  - `{op:"poll", match_id, since}` devuelve los eventos nuevos y la vista del estado para ese jugador (sin ver la mano del rival).
  - `{op:"act", match_id, version, action}` aplica la acción con las reglas del juego, guarda, añade eventos y reparte el oro al terminar.
- `tournament`: `{op:"advance", tournament_id}` empareja la siguiente ronda.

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
  - Normas: `win` (`team_hp`/`rounds`/`last_table`), `rounds`, `team_hp`, `team_names`.
- `ffa`: todos contra todos (3-8 jugadores, carriles compartidos).
- `tournament`: 4-32 jugadores.
  - `format`: `single_elim`, `double_elim`, `round_robin`, `swiss` o `groups_then_elim`.
  - `seeding`: `random` o `rating`.
  - `match_mode`: `duel`, con su `best_of`.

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
- Comprar en el Bazar con sesión: `buy_pack` o `buy_item` en el servidor.
- Al terminar una expedición del normal con sesión: `submit_offline_run`, y el servidor decide cuánto se acepta.
- La primera vez que se inicia sesión con un perfil local, el servidor toma lo local con los mismos topes, una sola vez.
- Sin conexión, el normal sigue funcionando y guarda en una cola lo pendiente de enviar.

## 8. Formatos (los fija el servidor; detalle y errores en `supabase/README.md`)

Todas las RPC devuelven `jsonb`; los errores llegan como HTTP 400 con `{"message": "<codigo>"}` (códigos cortos en inglés, p. ej. `insufficient_gold`). Las Edge Functions devuelven `{ok:false, error:"<codigo>"}`. Los parámetros se llaman exactamente como en la sección 4 (`"limit"`, `"where"`, `code_or_id`...).

- **Ids de tienda** (`shop_items.id`): `pack:<id del juego>` (`pack:vela`), `deck:<id>` (`deck:ember`), `poker_deck:<id>` (`poker_deck:dorada`) y cosméticos `<kind>:<id>` (`frame:*`, `title:*`, `card_back:*`, `emblem:*`, `background:*`; los lotes, `bundle:*`). `buy_pack` acepta también el id corto del juego (`vela`).
- `get_my_state()` → `{gold, collection:[{card_id,count,foils,fullarts}], inventory:{decks:{decks:{id:true}, pokerDecks:{id:true}, mazo:[card_id], deck, poker}, cosmetics:{owned:{frame:{id:true},title,card_back,emblem}, equipped:{card_back,emblem}}}, settings:{data}, profile:{id,username,display_name,avatar_path,frame_item,title_item}, stats:{rating,wins,losses,league}, imported, daily, server_time}`.
- `buy_pack(pack_id)` → `{pack, price, cards:[{id,new,gold,foil,full,rarity}], gold_back, gold}` (`gold` = saldo tras la compra; las cartas ya vienen ordenadas, la mejor la última).
- `buy_item(item_id)` → `{item, price, gold, granted}` (no vale para sobres ni lotes: `wrong_kind`). `buy_offer(offer_id, expected_price)` → igual; compra algo que HOY está en oferta (`not_in_offer` si no) o un lote (precio propio menos lo que ya tienes); `price_changed` si el precio de ahora no es `expected_price`. `open_pack_online(pack_id, expected_price)` → como `buy_pack` (misma guarda de precio).
- `get_shop()` → `{day, items:[{id, kind, price, price_today, percent, scope:'daily'|'weekly'|null, data:{name,text,rarity,suit?,items?}, art, owned, available, contents?}], daily:[{id,percent,price,price_today,owned}], weekly:[...], bundles:[ids], bundle, banners:[{kind,...}], daily_ends, weekly_ends, server_time, rotation}`. Las ofertas son deterministas por fecha UTC (3 del día con 15-35 %, 3 de la semana con 30-50 %); lo publicado no cambia aunque cambie el catálogo.
- `equip_cosmetic(kind, item_id)` (`kind` = `frame|title|card_back|emblem|background`; `item_id` null = quitar) → `{kind, item, equipped:{frame,title,card_back,emblem,background}}`. `get_cosmetics(user_ids)` → `{user_id:{frame,title,card_back,emblem,background}}` (máx. 50; sin quien te bloqueó). Los equipados también están en `profiles` (`frame_item`, `title_item`, `emblem_item`, `card_back_item`, `background_item`) y la función `public._cosmetics_json(user_id)` los devuelve juntos para añadirlos a `get_profile`, `friends_list` o `room_state`.
- `save_inventory(decks)`: `decks = {mazo:[card_id], deck, poker}`. Las barajas compradas (`decks`, `pokerDecks`) solo las cambia el servidor. `save_settings(data)`: objeto de hasta 16 KB.
- `import_local_profile(collection, gold, decks)`: una sola vez por cuenta (`profiles.imported_at`). `collection` = `{card_id: copias}` o la lista de `get_my_state`; `decks` = `{decks:{id:true}, pokerDecks:{id:true}, mazo:[...]}`. Con topes (5000 de oro, 3 copias por carta, 80 cartas distintas).
- `submit_offline_run(run_id, rewards)`: `rewards = {gold, cards:{card_id:1}}` → `{run_id, duplicate, applied:{gold,cards}, clamped, gold, daily}`.
- `search_users(prefix, "limit")` → `[{id, username, display_name, avatar_path, presence, friendship, is_friend}]`. `friends_list()` → `[{user_id, username, display_name, avatar_path, status, direction, presence, joinable}]`. `presence` = `{where, detail, room_id, updated_at}` (`offline` si hace más de 45 s del último latido).
- `room_*`, `room_state` → `{room:{id,code,mode,host,rules,bet,status,max_players}, members:[{user_id,username,display_name,avatar_path,team,seat,ready,is_host,presence}], match_id, tournament_id, my_match_id, escrow_total, server_time}`. `room_start` pasa la sala a `playing` y crea `matches` (o `tournaments`).
- `queue_join/queue_poll/queue_leave` → `{status:'idle'|'waiting'|'matched', room_id, match_id}`.
- Edge `match`: `{op:"poll", match_id, since}` → `{ok, match, events:[{seq,kind,data}], last_seq, view}`; `{op:"act", match_id, version, action}` → igual. Acciones del duelo: `{type:"play",index,uid?,target?}`, `{type:"poker_swap",idx:[...]}`, `{type:"poker_play"}`, `{type:"poker_revert"}`, `{type:"end_turn"}`, `{type:"surrender"}`. Los lados son `"p"` y `"e"` (`view.you` dice cuál eres); `view.options` lista lo que puedes hacer ahora (cartas jugables con sus objetivos válidos).
- Edge `tournament`: `{op:"advance", tournament_id}` → `{ok, tournament:{id, room_id, format, seeding, round, finished, champion, bracket}}`.
