// Prueba de punta a punta contra el proyecto real de Supabase (la lanza .github/workflows/smoke.yml).
// Crea dos usuarios de prueba (API admin, correo confirmado), inicia sesión con la clave publishable, recorre las RPC
// y las Edge Functions y, pase lo que pase, borra los usuarios al final.
// Entorno: SUPABASE_URL, SUPABASE_ANON_KEY (publishable, sb_publishable_...), SUPABASE_SERVICE_ROLE_KEY (secret, sb_secret_...).
// El log NO imprime claves ni tokens: todo lo sensible se enmascara con ::add-mask:: y solo se escriben resúmenes.
import { randomBytes } from "node:crypto";

const URL_ = (process.env.SUPABASE_URL || "").replace(/\/+$/, "");
const PUB = process.env.SUPABASE_ANON_KEY || "";
const SEC = process.env.SUPABASE_SERVICE_ROLE_KEY || "";
if (!URL_ || !PUB || !SEC) { console.error("Faltan SUPABASE_URL, SUPABASE_ANON_KEY o SUPABASE_SERVICE_ROLE_KEY"); process.exit(2); }

const mask = (v) => { if (v) console.log(`::add-mask::${v}`); return v; };
[PUB, SEC].forEach(mask);
const UA = "vesperal-smoke/1";

let failures = 0;
const step = (name) => console.log(`\n== ${name}`);
function check(ok, what, extra) {
  if (ok) console.log(`  ok   ${what}`);
  else { failures++; console.log(`  FALLO ${what}${extra !== undefined ? " -> " + extra : ""}`); }
  return ok;
}

async function http(method, path, { key, token, body } = {}) {
  const headers = { "User-Agent": UA };
  if (key) headers.apikey = key;                       // las claves sb_... solo van en `apikey`
  if (token) headers.Authorization = `Bearer ${token}`; // aquí solo el access_token de un usuario
  if (body !== undefined) headers["Content-Type"] = "application/json";
  const res = await fetch(URL_ + path, { method, headers, body: body === undefined ? undefined : JSON.stringify(body) });
  const text = await res.text();
  let data = null;
  try { data = text ? JSON.parse(text) : null; } catch { data = { raw: text.slice(0, 200) }; }
  return { status: res.status, data };
}

const admin = (method, path, body) => http(method, path, { key: SEC, body });
const rpc = (u, name, args = {}) => http("POST", `/rest/v1/rpc/${name}`, { key: PUB, token: u.token, body: args });
const fn = (u, name, body) => http("POST", `/functions/v1/${name}`, { key: PUB, token: u.token, body });
const errOf = (r) => (r.data && (r.data.message || r.data.error || r.data.msg || r.data.error_description)) || `HTTP ${r.status}`;

const tag = randomBytes(4).toString("hex");
const users = ["a", "b"].map((k) => ({
  k, email: `smoke-${tag}-${k}@example.com`, password: mask(randomBytes(18).toString("base64url") + "aA1!"),
  name: `smk${tag}${k}`, id: null, token: null,
}));
const [A, B] = users;

async function cleanup() {
  step("Limpieza: borrar usuarios de prueba");
  for (const u of users) {
    if (!u.id) continue;
    const r = await admin("DELETE", `/auth/v1/admin/users/${u.id}`);
    check(r.status === 200, `usuario ${u.k} borrado`, errOf(r));
    const p = await http("GET", `/rest/v1/profiles?id=eq.${u.id}&select=id`, { key: SEC });
    check(p.status === 200 && Array.isArray(p.data) && p.data.length === 0, `perfil de ${u.k} borrado en cascada`, JSON.stringify(p.data).slice(0, 100));
  }
  // por si algún alta quedó a medias
  const list = await admin("GET", "/auth/v1/admin/users?per_page=200");
  const left = (list.data?.users || []).filter((x) => (x.email || "").startsWith(`smoke-${tag}-`));
  for (const x of left) await admin("DELETE", `/auth/v1/admin/users/${x.id}`);
  check(left.length === 0, "sin restos de usuarios de prueba", left.length);
}

async function main() {
  step("Clave publishable y secreta: comprobaciones de seguridad");
  let r = await http("POST", "/functions/v1/match", { key: PUB, body: { op: "poll" } });
  check(r.status === 401, "match sin sesion -> 401", r.status);
  r = await http("POST", "/functions/v1/match", { key: PUB, token: PUB, body: { op: "poll" } });
  check(r.status === 401, "match con la publishable como Bearer -> 401", r.status);
  r = await http("POST", "/rest/v1/rpc/get_my_state", { key: PUB, body: {} });
  check(r.status >= 400, "get_my_state sin sesion se rechaza", r.status);
  r = await http("POST", "/rest/v1/rpc/match_commit", { key: PUB, body: {} });
  check(r.status >= 400, "match_commit (solo servicio) no es accesible con la publishable", r.status);

  step("Crear usuarios de prueba (API admin, correo confirmado)");
  for (const u of users) {
    r = await admin("POST", "/auth/v1/admin/users", { email: u.email, password: u.password, email_confirm: true });
    if (!check(r.status === 200 && r.data?.id, `usuario ${u.k} creado`, errOf(r))) throw new Error("no se pudo crear el usuario");
    u.id = r.data.id;
  }

  step("Iniciar sesion con correo y contrasena (publishable)");
  for (const u of users) {
    r = await http("POST", "/auth/v1/token?grant_type=password", { key: PUB, body: { email: u.email, password: u.password } });
    if (!check(r.status === 200 && r.data?.access_token, `sesion de ${u.k}`, errOf(r))) throw new Error("sin sesion");
    u.token = mask(r.data.access_token);
    mask(r.data.refresh_token);
  }
  r = await http("GET", "/auth/v1/user", { key: PUB, token: A.token });
  check(r.status === 200 && r.data?.id === A.id, "GET /auth/v1/user con el access_token");

  step("get_my_state / import_local_profile / claim_username");
  r = await rpc(A, "get_my_state");
  check(r.status === 200 && r.data?.gold === 150, "get_my_state: 150 de oro iniciales", errOf(r) + " " + (r.data?.gold));
  const cards = (r.data?.collection || []).slice(0, 3).map((c) => c.card_id);
  check(cards.length > 0, "la cuenta nueva tiene coleccion de regalo", cards.length);
  const col = Object.fromEntries(cards.map((c) => [c, 3]));
  r = await rpc(A, "import_local_profile", { collection: col, gold: 200, decks: {} });
  check(r.status === 200, "import_local_profile", errOf(r));
  r = await rpc(A, "import_local_profile", { collection: col, gold: 200, decks: {} });
  check(r.status === 400 && /already_imported/.test(errOf(r)), "import_local_profile repetido -> already_imported", errOf(r));
  r = await rpc(A, "get_my_state");
  check(r.status === 200 && r.data?.gold >= 200 && r.data?.imported === true, "get_my_state tras importar (oro >= 200, imported)", `${r.data?.gold} ${r.data?.imported}`);
  for (const u of users) {
    r = await rpc(u, "claim_username", { name: u.name });
    check(r.status === 200, `claim_username ${u.k}`, errOf(r));
  }
  r = await rpc(B, "claim_username", { name: A.name });
  check(r.status === 400, "claim_username con nombre ocupado se rechaza", errOf(r));

  step("Buscar usuarios y amistad");
  r = await rpc(A, "search_users", { prefix: B.name.slice(0, 10), limit: 10 });
  check(r.status === 200 && Array.isArray(r.data) && r.data.some((x) => x.id === B.id), "search_users encuentra a B", errOf(r));
  r = await rpc(A, "friend_request", { user_id: B.id });
  check(r.status === 200, "friend_request A -> B", errOf(r));
  r = await rpc(B, "friend_respond", { user_id: A.id, accept: true });
  check(r.status === 200, "friend_respond B acepta", errOf(r));
  r = await rpc(A, "friends_list");
  check(r.status === 200 && Array.isArray(r.data) && r.data.some((x) => x.user_id === B.id && x.status === "accepted"), "friends_list de A incluye a B aceptado", errOf(r));

  step("Presencia");
  for (const u of users) {
    r = await rpc(u, "heartbeat", { where: "online", detail: "smoke" });
    check(r.status === 200, `heartbeat ${u.k}`, errOf(r));
  }
  r = await rpc(A, "friends_list");
  const pb = r.data?.find?.((x) => x.user_id === B.id)?.presence?.where;
  check(pb === "online", "A ve a B en linea", pb);

  step("Sala de duelo");
  r = await rpc(A, "room_create", { mode: "duel", rules: {}, bet: 0, max_players: 2 });
  const room = r.data?.room;
  if (!check(r.status === 200 && room?.id && room?.code, "room_create duel", errOf(r))) throw new Error("sin sala");
  r = await rpc(B, "room_join", { code_or_id: room.code });
  check(r.status === 200, "room_join de B por codigo", errOf(r));
  r = await rpc(B, "room_set_ready", { room_id: room.id, ready: true });
  check(r.status === 200, "room_set_ready B", errOf(r));
  r = await rpc(A, "room_start", { room_id: room.id });
  check(r.status === 200, "room_start", errOf(r));
  r = await rpc(A, "room_state", { room_id: room.id });
  const matchId = r.data?.match_id || r.data?.my_match_id;
  if (!check(r.status === 200 && matchId && r.data?.room?.status === "playing", "room_state: sala en juego con match_id", errOf(r))) throw new Error("sin partida");

  step("Edge Function match");
  r = await fn(A, "match", { op: "poll", match_id: matchId, since: 0 });
  check(r.status === 200 && r.data?.ok === true && r.data?.view, "poll de A (carga el motor Lua)", `${r.status} ${errOf(r)}`);
  const pr = r.data;
  const turnUser = pr?.match?.turn_user;
  check(turnUser === A.id || turnUser === B.id, "hay jugador en turno", turnUser);
  r = await fn(B, "match", { op: "poll", match_id: matchId, since: 0 });
  check(r.status === 200 && r.data?.ok === true, "poll de B", `${r.status} ${errOf(r)}`);
  const mover = turnUser === A.id ? A : B, other = mover === A ? B : A;
  r = await fn(mover, "match", { op: "act", match_id: matchId, version: pr?.match?.version, action: { type: "end_turn" } });
  check(r.status === 200 && r.data?.ok === true, "act end_turn del jugador en turno", `${r.status} ${errOf(r)}`);
  const v2 = r.data?.match?.version;
  check(Number.isInteger(v2) && v2 > pr?.match?.version, "la version avanza", `${pr?.match?.version} -> ${v2}`);
  r = await fn(mover, "match", { op: "act", match_id: matchId, version: pr?.match?.version, action: { type: "end_turn" } });
  check(r.status === 409, "act con version vieja -> 409 version_mismatch", `${r.status} ${errOf(r)}`);
  r = await fn(other, "match", { op: "poll", match_id: matchId, since: 0 });
  check(r.status === 200 && Array.isArray(r.data?.events) && r.data.events.length > 0, "poll del rival recibe eventos", `${r.status} ${errOf(r)}`);
  r = await fn(B, "match", { op: "act", match_id: matchId, version: r.data?.match?.version, action: { type: "surrender" } });
  check(r.status === 200 && r.data?.ok === true && r.data?.match?.finished === true, "rendicion de B termina la partida", `${r.status} ${errOf(r)}`);
  r = await fn(A, "match", { op: "poll", match_id: matchId, since: 0 });
  check(r.status === 200 && r.data?.match?.finished === true, "poll de A: partida terminada", `${r.status} ${errOf(r)}`);
  r = await rpc(A, "get_my_state");
  check(r.status === 200 && r.data?.stats?.wins === 1, "A suma una victoria", JSON.stringify(r.data?.stats));
}

let fatal = null;
try { await main(); } catch (e) { fatal = e; console.log(`\nINTERRUMPIDO: ${e.message}`); failures++; }
try { await cleanup(); } catch (e) { console.log(`\nLimpieza fallida: ${e.message}`); failures++; }
console.log(failures ? `\nRESULTADO: ${failures} fallo(s)` : "\nRESULTADO: todo correcto");
process.exit(failures ? 1 : 0);
