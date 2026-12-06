// Prueba de punta a punta contra el proyecto real de Supabase (la lanza .github/workflows/smoke.yml).
// Crea dos usuarios de prueba (API admin, correo confirmado), inicia sesión con la clave publishable, recorre las RPC
// y las Edge Functions; después prueba las cuentas con NOMBRE DE USUARIO y contraseña (registro con la publishable,
// entrar por nombre y en mayúsculas, nombre repetido o inválido, username_available, añadir un correo real) y, pase lo
// que pase, borra todos los usuarios de prueba al final.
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

// --- cuentas con nombre de usuario (el cliente deriva este correo interno del nombre; ver ONLINE.md §2)
const INTERNAL = "u.vesperal.invalid";
const internalEmail = (name) => `${name.trim().toLowerCase()}@${INTERNAL}`;
const accounts = [];            // cuentas creadas con el alta pública (se borran al final)
const attempted = new Set();    // correos internos de altas que deben fallar: no puede quedar ningún usuario
const signup = (email, password, username) =>
  http("POST", "/auth/v1/signup", { key: PUB, body: { email, password, data: username === undefined ? {} : { username } } });
const login = (email, password) => http("POST", "/auth/v1/token?grant_type=password", { key: PUB, body: { email, password } });
const anonRpc = (name, args = {}) => http("POST", `/rest/v1/rpc/${name}`, { key: PUB, body: args });

async function cleanup() {
  step("Limpieza: borrar usuarios de prueba");
  for (const u of users) {
    if (!u.id) continue;
    const r = await admin("DELETE", `/auth/v1/admin/users/${u.id}`);
    check(r.status === 200, `usuario ${u.k} borrado`, errOf(r));
    const p = await http("GET", `/rest/v1/profiles?id=eq.${u.id}&select=id`, { key: SEC });
    check(p.status === 200 && Array.isArray(p.data) && p.data.length === 0, `perfil de ${u.k} borrado en cascada`, JSON.stringify(p.data).slice(0, 100));
  }
  for (const u of accounts) {
    if (!u.id) continue;
    const r = await admin("DELETE", `/auth/v1/admin/users/${u.id}`);
    check(r.status === 200, `cuenta ${u.k} borrada`, errOf(r));
    const p = await http("GET", `/rest/v1/profiles?id=eq.${u.id}&select=id`, { key: SEC });
    check(p.status === 200 && Array.isArray(p.data) && p.data.length === 0, `perfil de ${u.k} borrado en cascada`, JSON.stringify(p.data).slice(0, 100));
  }
  // por si algún alta quedó a medias (o un alta que debía fallar creó algo)
  const list = await admin("GET", "/auth/v1/admin/users?per_page=1000");
  const mine = (e) => e.startsWith(`smoke-${tag}-`) || attempted.has(e);
  const left = (list.data?.users || []).filter((x) => mine((x.email || "").toLowerCase()));
  for (const x of left) await admin("DELETE", `/auth/v1/admin/users/${x.id}`);
  check(left.length === 0, "sin restos de usuarios de prueba", left.length);
  const pf = await http("GET", `/rest/v1/profiles?username=like.smk${tag}*&select=id`, { key: SEC });
  check(pf.status === 200 && Array.isArray(pf.data) && pf.data.length === 0, "sin perfiles de prueba por nombre", JSON.stringify(pf.data).slice(0, 100));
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

  await accountFlow();
}

// ---------------------------------------------------------------------------------------------------------------
async function accountFlow() {
  const pw = mask(randomBytes(12).toString("base64url") + "aA1");
  const pw2 = mask(randomBytes(12).toString("base64url") + "bB2");
  const typed = `Smk${tag}-Z`;                          // como lo escribe la persona (mayúsculas y guion)
  const lower = typed.toLowerCase();
  const C = { k: "cuenta", id: null, token: null, name: typed, email: internalEmail(typed), password: pw };
  accounts.push(C);
  let r;

  step("Cuentas con nombre: username_available (solo con la publishable, sin sesion)");
  r = await anonRpc("username_available", { name: typed });
  check(r.status === 200 && r.data?.available === true, "nombre libre -> available", `${r.status} ${errOf(r)}`);
  check(r.data && Object.keys(r.data).sort().join() === "available,reason", "la respuesta solo lleva available y reason", Object.keys(r.data || {}).join());
  r = await anonRpc("username_available", { name: "ab" });
  check(r.status === 200 && r.data?.available === false && r.data?.reason === "invalid", "nombre de 2 letras -> invalid", JSON.stringify(r.data));
  r = await anonRpc("username_available", { name: "mal nombre!" });
  check(r.status === 200 && r.data?.reason === "invalid", "nombre con espacio y simbolo -> invalid", JSON.stringify(r.data));
  r = await anonRpc("username_available", { name: "Admin" });
  check(r.status === 200 && r.data?.available === false && r.data?.reason === "unavailable", "nombre reservado -> unavailable", JSON.stringify(r.data));
  r = await anonRpc("username_available", { name: A.name });
  check(r.status === 200 && r.data?.available === false && r.data?.reason === "unavailable", "nombre ya usado -> unavailable", JSON.stringify(r.data));
  r = await http("POST", "/rest/v1/rpc/login_email", { key: PUB, body: { name: "nadie-" + tag, password: pw } });
  check(r.status === 200 && r.data?.ok === false && !("email" in (r.data || {})), "login_email de un nombre inexistente no da nada", JSON.stringify(r.data));

  step("Registro con nombre y contrasena (publishable, sin correo real)");
  attempted.add(internalEmail("x" + tag + "-corta"));
  r = await signup(internalEmail("x" + tag + "-corta"), "corta1", "x" + tag + "-corta");
  check(r.status >= 400 && r.status < 500, "contrasena de 6 caracteres rechazada (minimo 8)", `${r.status} ${errOf(r)}`);
  r = await signup(C.email, pw, typed);
  if (!check(r.status === 200 && r.data?.access_token, "alta con nombre: sesion inmediata (sin confirmar correo)", `${r.status} ${errOf(r)}`)) throw new Error("no se pudo crear la cuenta");
  C.id = r.data.user?.id || r.data.id;
  C.token = mask(r.data.access_token);
  mask(r.data.refresh_token);
  check(!!C.id, "el alta devuelve el usuario", JSON.stringify(Object.keys(r.data || {})));
  r = await rpc(C, "get_my_state");
  check(r.status === 200 && r.data?.profile?.username === lower, "el nombre queda reclamado en el alta (en minusculas)", `${r.data?.profile?.username}`);
  check(r.data?.profile?.display_name === typed, "se muestra como lo escribio (mayusculas incluidas)", `${r.data?.profile?.display_name}`);
  check(r.data?.gold === 150 && (r.data?.collection || []).length > 0, "cuenta nueva con 150 de oro y coleccion de regalo", `${r.data?.gold}`);
  r = await anonRpc("username_available", { name: typed.toUpperCase() });
  check(r.status === 200 && r.data?.available === false, "tras el alta el nombre ya no esta libre (da igual la caja)", JSON.stringify(r.data));

  step("Entrar con el nombre (el cliente lo convierte al correo interno)");
  r = await login(internalEmail(lower), pw);
  check(r.status === 200 && r.data?.access_token, "entrar con el nombre en minusculas", `${r.status} ${errOf(r)}`);
  mask(r.data?.access_token); mask(r.data?.refresh_token);
  r = await login(internalEmail(typed.toUpperCase()), pw);
  check(r.status === 200 && r.data?.access_token, "entrar con el nombre EN MAYUSCULAS", `${r.status} ${errOf(r)}`);
  mask(r.data?.access_token); mask(r.data?.refresh_token);
  r = await login(C.email, "contrasena-equivocada");
  check(r.status === 400 && /invalid/i.test(JSON.stringify(r.data)), "contrasena equivocada -> invalid_credentials", `${r.status} ${errOf(r)}`);
  r = await anonRpc("login_email", { name: typed.toUpperCase(), password: pw });
  check(r.status === 200 && r.data?.ok === true && r.data?.email === C.email, "login_email: nombre + contrasena correctos -> su correo", `${r.status} ${errOf(r)}`);
  r = await anonRpc("login_email", { name: lower, password: "contrasena-equivocada" });
  check(r.status === 200 && r.data?.ok === false && !("email" in (r.data || {})), "login_email con contrasena mala -> nada", JSON.stringify(r.data));

  step("Nombre repetido o invalido: el alta falla y no queda nada");
  const dup = await signup(internalEmail(typed.toUpperCase()), pw2, typed.toUpperCase());
  check(dup.status >= 400 && !dup.data?.access_token, "nombre repetido (otra caja) rechazado", `${dup.status} ${errOf(dup)}`);
  r = await login(C.email, pw2);
  check(r.status === 400, "el alta repetida no cambio la contrasena de la cuenta original", `${r.status}`);
  r = await login(C.email, pw);
  check(r.status === 200, "la cuenta original sigue entrando con su contrasena", `${r.status}`);
  mask(r.data?.access_token); mask(r.data?.refresh_token);
  for (const [bad, why] of [["ab", "demasiado corto"], ["admin", "reservado"], ["Vesperal", "reservado (marca)"], [`mal!${tag}`, "caracter no permitido"], ["x".repeat(17), "mas de 16 caracteres"]]) {
    attempted.add(internalEmail(bad));
    r = await signup(internalEmail(bad), pw, bad);
    check(r.status >= 400 && !r.data?.access_token, `nombre ${why} rechazado`, `${r.status} ${errOf(r)}`);
  }
  r = await http("GET", `/rest/v1/profiles?username=in.(ab,admin,vesperal)&select=id`, { key: SEC });
  check(r.status === 200 && Array.isArray(r.data) && r.data.length === 0, "no se creo ningun perfil con esos nombres", JSON.stringify(r.data).slice(0, 80));

  step("Nadie se pone el correo interno de otra persona");
  r = await http("PUT", "/auth/v1/user", { key: PUB, token: C.token, body: { email: internalEmail("otro-" + tag) } });
  check(r.status >= 400, "cambiar el correo a uno interno ajeno se rechaza", `${r.status} ${errOf(r)}`);

  step("Cuenta antigua (correo real): el nombre tambien sirve para entrar");
  r = await anonRpc("login_email", { name: A.name.toUpperCase(), password: A.password });
  check(r.status === 200 && r.data?.ok === true && r.data?.email === A.email, "login_email resuelve el correo real con nombre + contrasena", `${r.status} ${errOf(r)}`);

  step("Anadir un correo real despues (RPC set_account_email: Auth no deja cambiar un correo interno)");
  const real = `smoke-${tag}-real@example.com`;
  r = await http("PUT", "/auth/v1/user", { key: PUB, token: C.token, body: { email: real } });
  console.log(`  info PUT /auth/v1/user con un correo real desde una cuenta interna: HTTP ${r.status}`);
  r = await rpc(C, "set_account_email", { email: internalEmail("otro-" + tag), password: pw });
  check(r.status === 400 && /invalid_email/.test(errOf(r)), "set_account_email rechaza un correo interno", `${r.status} ${errOf(r)}`);
  r = await rpc(C, "set_account_email", { email: real, password: "contrasena-equivocada" });
  check(r.status === 200 && r.data?.ok === false && r.data?.reason === "invalid_credentials", "set_account_email con contrasena mala -> no cambia", `${r.status} ${JSON.stringify(r.data)}`);
  r = await http("POST", "/rest/v1/rpc/set_account_email", { key: PUB, body: { email: real, password: pw } });
  check(r.status >= 400, "set_account_email sin sesion se rechaza", r.status);
  r = await rpc(C, "set_account_email", { email: real, password: pw });
  check(r.status === 200 && r.data?.ok === true && r.data?.email === real, "set_account_email con la contrasena correcta", `${r.status} ${errOf(r)}`);
  r = await http("GET", "/auth/v1/user", { key: PUB, token: C.token });
  const now = r.data?.email;
  if (check(now === real, "el correo real queda como correo de la cuenta (sin confirmar por correo)", `email=${now === C.email ? "interno" : "otro"}`)) {
    r = await login(real, pw);
    check(r.status === 200, "entrar con el correo real", `${r.status} ${errOf(r)}`);
    mask(r.data?.access_token); mask(r.data?.refresh_token);
    r = await login(C.email, pw);
    check(r.status === 400, "el correo interno ya no entra (la cuenta usa el real)", `${r.status}`);
    r = await anonRpc("login_email", { name: typed.toUpperCase(), password: pw });
    check(r.status === 200 && r.data?.ok === true && r.data?.email === real, "el NOMBRE sigue sirviendo: login_email da el correo real", `${r.status} ${errOf(r)}`);
    r = await login(r.data?.email || real, pw);
    check(r.status === 200, "entrar con el correo que devuelve login_email", `${r.status} ${errOf(r)}`);
    mask(r.data?.access_token); mask(r.data?.refresh_token);
    r = await anonRpc("username_available", { name: typed });
    check(r.status === 200 && r.data?.available === false, "el nombre sigue reservado tras cambiar de correo", JSON.stringify(r.data));
    attempted.add(C.email);   // el correo interno quedo libre: no debe existir ningun usuario con el
  }
}

let fatal = null;
try { await main(); } catch (e) { fatal = e; console.log(`\nINTERRUMPIDO: ${e.message}`); failures++; }
try { await cleanup(); } catch (e) { console.log(`\nLimpieza fallida: ${e.message}`); failures++; }
console.log(failures ? `\nRESULTADO: ${failures} fallo(s)` : "\nRESULTADO: todo correcto");
process.exit(failures ? 1 : 0);
