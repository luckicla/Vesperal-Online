// Prueba de punta a punta de los MODOS contra el proyecto real (la lanza .github/workflows/smoke-modos.yml a mano).
// Crea cuatro usuarios de prueba con la API admin (correo confirmado), inicia sesión con la clave publishable y juega:
//   duelo completo con apuesta hasta la rendición · ranked (cola de dos, partida y Elo) · cooperativo de 2 (voto de ruta,
//   unas acciones y abandono) · relevos de 4 (una rotación completa) · todos contra todos de 3 (acciones y rendiciones) ·
//   tienda (get_shop, buy_offer, equip_cosmetic, open_pack_online) y perfil/amigos/sala con cosméticos · mazos online propios
//   (no se comparten con el juego normal y el duelo los usa) · torneo
//   single_elim de 4 (inscripción, primera ronda, avance y final).
// Pase lo que pase, borra los usuarios de prueba al final (sus salas, partidas y monederos caen en cascada).
// Entorno: SUPABASE_URL, SUPABASE_ANON_KEY (publishable), SUPABASE_SERVICE_ROLE_KEY (secret, solo alta/baja y oro de prueba).
// El log NO imprime claves ni tokens (se enmascaran con ::add-mask::) ni datos personales: solo resúmenes.
// Ejecútalo como mucho una vez cada 5 minutos (límites de GoTrue en altas e inicios de sesión).
import { randomBytes } from "node:crypto";

const URL_ = (process.env.SUPABASE_URL || "").replace(/\/+$/, "");
const PUB = process.env.SUPABASE_ANON_KEY || "";
const SEC = process.env.SUPABASE_SERVICE_ROLE_KEY || "";
if (!URL_ || !PUB || !SEC) { console.error("Faltan SUPABASE_URL, SUPABASE_ANON_KEY o SUPABASE_SERVICE_ROLE_KEY"); process.exit(2); }
const ONLY = (process.env.SMOKE_ONLY || "").split(",").map((s) => s.trim()).filter(Boolean);   // p. ej. "duel,shop"
const want = (k) => !ONLY.length || ONLY.includes(k);

const mask = (v) => { if (v) console.log(`::add-mask::${v}`); return v; };
[PUB, SEC].forEach(mask);
const UA = "vesperal-smoke-modos/1";

let failures = 0;
const step = (name) => console.log(`\n== ${name}`);
function check(ok, what, extra) {
  if (ok) console.log(`  ok   ${what}`);
  else { failures++; console.log(`  FALLO ${what}${extra !== undefined ? " -> " + String(extra).slice(0, 300) : ""}`); }
  return ok;
}
const info = (t) => console.log(`  info ${t}`);
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

async function http(method, path, { key, token, body } = {}) {
  const headers = { "User-Agent": UA };
  if (key) headers.apikey = key;
  if (token) headers.Authorization = `Bearer ${token}`;
  if (body !== undefined) headers["Content-Type"] = "application/json";
  for (let attempt = 0; ; attempt++) {
    const res = await fetch(URL_ + path, { method, headers, body: body === undefined ? undefined : JSON.stringify(body) });
    const text = await res.text();
    let data = null;
    try { data = text ? JSON.parse(text) : null; } catch { data = { raw: text.slice(0, 200) }; }
    // 502/503/504 de la pasarela (arranque en frío de la función): un reintento corto
    if ((res.status === 502 || res.status === 503 || res.status === 504) && attempt < 2) { await sleep(1500); continue; }
    return { status: res.status, data };
  }
}
const admin = (method, path, body) => http(method, path, { key: SEC, body });
const rpc = (u, name, args = {}) => http("POST", `/rest/v1/rpc/${name}`, { key: PUB, token: u.token, body: args });
const fn = (u, name, body) => http("POST", `/functions/v1/${name}`, { key: PUB, token: u.token, body });
const errOf = (r) => (r.data && (r.data.message || r.data.error || r.data.msg || r.data.error_description)) || `HTTP ${r.status}`;
const codeOf = (r) => (r.data && (r.data.error || r.data.message)) || "";

const tag = randomBytes(4).toString("hex");
const users = ["a", "b", "c", "d"].map((k) => ({
  k, email: `smoke-${tag}-${k}@example.com`, password: mask(randomBytes(18).toString("base64url") + "aA1!"),
  name: `smm${tag}${k}`, id: null, token: null,
}));
const [A, B, C, D] = users;
const byId = (id) => users.find((u) => u.id === id);

async function cleanup() {
  step("Limpieza: borrar usuarios de prueba");
  for (const u of users) {
    if (!u.id) continue;
    // si quedó en una cola o una sala en juego, el borrado en cascada se lo lleva igual
    const r = await admin("DELETE", `/auth/v1/admin/users/${u.id}`);
    check(r.status === 200, `usuario ${u.k} borrado`, errOf(r));
  }
  const list = await admin("GET", "/auth/v1/admin/users?per_page=1000");
  const left = (list.data?.users || []).filter((x) => (x.email || "").toLowerCase().startsWith(`smoke-${tag}-`));
  for (const x of left) await admin("DELETE", `/auth/v1/admin/users/${x.id}`);
  check(left.length === 0, "sin restos de usuarios de prueba", left.length);
  const pf = await http("GET", `/rest/v1/profiles?username=like.smm${tag}*&select=id`, { key: SEC });
  check(pf.status === 200 && Array.isArray(pf.data) && pf.data.length === 0, "sin perfiles de prueba", JSON.stringify(pf.data).slice(0, 100));
}

// ---------------------------------------------------------------------------------------------------------------
// Partidas (Edge Function `match`)
// ---------------------------------------------------------------------------------------------------------------
class Match {
  constructor(id, players) { this.id = id; this.players = players; this.version = null; this.view = {}; this.meta = null; this.last = {}; }
  async poll(u, since = 0) {
    const r = await fn(u, "match", { op: "poll", match_id: this.id, since });
    if (r.status === 200 && r.data?.ok) { this.version = r.data.match.version; this.meta = r.data.match; this.view[u.id] = r.data.view; }
    return r;
  }
  // act con reintento tras version_mismatch (otro jugador movió antes), como hace el cliente
  async act(u, action) {
    for (let i = 0; i < 4; i++) {
      if (this.version === null) await this.poll(u);
      const r = await fn(u, "match", { op: "act", match_id: this.id, version: this.version, action });
      if (r.status === 200 && r.data?.ok) { this.version = r.data.match.version; this.meta = r.data.match; this.view[u.id] = r.data.view; return r; }
      if (r.status === 409 && codeOf(r) === "version_mismatch") { this.version = r.data?.match?.version ?? null; continue; }
      if (r.data?.match) { this.version = r.data.match.version; this.meta = r.data.match; }
      if (r.data?.view) this.view[u.id] = r.data.view;
      return r;
    }
    return { status: 409, data: { error: "version_mismatch" } };
  }
}

// Acción de duelo para la vista `v` (headless.lua): primera carta jugable (con su objetivo), si no la baza, si no pasar.
function duelAction(v, { play = true } = {}) {
  const o = v?.options;
  if (!o) return null;
  if (o.react) return { type: "react_pass" };
  if (play) {
    for (const h of o.hand || []) if (h.playable && h.targets?.length) {
      const t = h.targets[0];
      return { type: "play", index: h.index, uid: h.uid, ...(t.none ? {} : { target: t }) };
    }
    if (o.poker?.canPlay) return { type: "poker_play" };
  }
  return { type: "end_turn" };
}

// Juega `turns` turnos completos de un duelo 1 contra 1 (las dos sillas) con cartas de verdad.
async function playDuelTurns(m, pair, turns, label) {
  let ends = 0, acts = 0, plays = 0, rejected = 0;
  for (let guard = 0; guard < 160 && ends < turns; guard++) {
    const turnUser = m.meta?.turn_user;
    const u = byId(turnUser);
    if (!u || m.meta?.finished) break;
    await m.poll(u, -1);
    const v = m.view[u.id];
    const a = duelAction(v, { play: acts % 4 !== 3 });
    if (!a) { await sleep(500); await m.poll(pair[0], -1); continue; }
    const r = await m.act(u, a);
    acts++;
    if (r.status !== 200) {
      // la vista podía estar un paso por detrás (otro jugador o un plazo movieron el turno): se resincroniza y se sigue
      rejected++;
      info(`${label}: rechazada ${errOf(r)} (se resincroniza)`);
      if (rejected > 4) { check(false, `${label}: demasiadas acciones rechazadas`, `${r.status} ${errOf(r)}`); return { ends, acts, plays }; }
      for (const p of pair) await m.poll(p, -1);
      continue;
    }
    if (a.type === "play" || a.type === "poker_play") plays++;
    if (a.type === "end_turn") ends++;
  }
  info(`${label}: ${acts} acciones (${plays} cartas o bazas, ${ends} fines de turno, ${rejected} rechazadas y repetidas como pasar)`);
  return { ends, acts, plays };
}

// Si un modo falla a medias, sus jugadores se quedan «en partida» y el resto de modos no podría crear salas: se cierran
// con la clave de servicio las salas en juego de ESTOS usuarios de prueba (solo de ellos) y se avisa en el log.
async function release(list, label) {
  const ids = list.map((u) => u.id).filter(Boolean);
  if (!ids.length) return;
  const mem = await http("GET", `/rest/v1/room_members?user_id=in.(${ids.join(",")})&select=room_id`, { key: SEC });
  const rooms = [...new Set((mem.data || []).map((x) => x.room_id))];
  if (!rooms.length) return;
  const rr = await http("GET", `/rest/v1/rooms?id=in.(${rooms.join(",")})&status=eq.playing&select=id`, { key: SEC });
  const playing = (rr.data || []).map((x) => x.id);
  if (!playing.length) return;
  await admin("PATCH", `/rest/v1/matches?room_id=in.(${playing.join(",")})&finished=eq.false`, { finished: true });
  await admin("PATCH", `/rest/v1/rooms?id=in.(${playing.join(",")})`, { status: "finished" });
  info(`${label}: se cierran ${playing.length} sala(s) en juego que dejó el modo (solo usuarios de prueba)`);
}

async function roomWith(host, guests, mode, rules, bet, max, teams) {
  let r = await rpc(host, "room_create", { mode, rules, bet, max_players: max });
  const room = r.data?.room;
  if (!check(r.status === 200 && room?.id, `room_create ${mode}`, errOf(r))) return null;
  for (const g of guests) {
    r = await rpc(g, "room_join", { code_or_id: room.code });
    check(r.status === 200, `room_join ${g.k}`, errOf(r));
  }
  if (teams) for (const [u, t] of teams) {
    r = await rpc(u, "room_set_team", { room_id: room.id, team: t });
    check(r.status === 200, `room_set_team ${u.k} -> ${t}`, errOf(r));
  }
  for (const g of guests) {
    r = await rpc(g, "room_set_ready", { room_id: room.id, ready: true });
    check(r.status === 200, `room_set_ready ${g.k}`, errOf(r));
  }
  r = await rpc(host, "room_start", { room_id: room.id });
  if (!check(r.status === 200 && (r.data?.match_id || r.data?.my_match_id), `room_start ${mode}`, errOf(r))) return null;
  return { room, matchId: r.data.match_id || r.data.my_match_id, state: r.data };
}

// ---------------------------------------------------------------------------------------------------------------
async function setup() {
  step("Crear 4 usuarios de prueba (API admin) e iniciar sesión (publishable)");
  for (const u of users) {
    const r = await admin("POST", "/auth/v1/admin/users", { email: u.email, password: u.password, email_confirm: true });
    if (!check(r.status === 200 && r.data?.id, `usuario ${u.k} creado`, errOf(r))) throw new Error("no se pudo crear el usuario");
    u.id = r.data.id;
  }
  for (const u of users) {
    const r = await http("POST", "/auth/v1/token?grant_type=password", { key: PUB, body: { email: u.email, password: u.password } });
    if (!check(r.status === 200 && r.data?.access_token, `sesión de ${u.k}`, errOf(r))) throw new Error("sin sesión");
    u.token = mask(r.data.access_token);
    mask(r.data.refresh_token);
    const c = await rpc(u, "claim_username", { name: u.name });
    check(c.status === 200, `claim_username ${u.k}`, errOf(c));
  }
}

async function duel() {
  step("Duelo completo con apuesta de 20 hasta la rendición");
  const g = await roomWith(A, [B], "duel", { best_of: 1, turn_seconds: 120 }, 20, 2);
  if (!g) return;
  const m = new Match(g.matchId, [A, B]);
  let r = await m.poll(A, 0);
  check(r.status === 200 && r.data?.view && r.data?.context?.players?.length === 2, "poll inicial de A con contexto (jugadores)", `${r.status} ${errOf(r)}`);
  const ctxP = r.data?.context?.players?.[0] || {};
  check("emblem_item" in ctxP && "card_back_item" in ctxP && "background_item" in ctxP, "el contexto de la partida lleva los cosméticos nuevos", Object.keys(ctxP).join());
  r = await m.poll(B, 0);
  check(r.status === 200, "poll inicial de B", errOf(r));
  const res = await playDuelTurns(m, [A, B], 6, "duelo");
  check(res.ends >= 4, "se juegan varios turnos completos", res.ends);
  r = await m.poll(B, -1);
  check(!r.data?.match?.finished, "la partida sigue en juego antes de rendirse", r.data?.match?.finished);
  r = await m.act(B, { type: "surrender" });
  check(r.status === 200 && r.data?.match?.finished === true, "rendición de B termina la partida", `${r.status} ${errOf(r)}`);
  r = await m.poll(A, 0);
  const result = r.data?.match?.result || r.data?.result;
  check(r.status === 200 && r.data?.match?.finished, "poll de A: partida terminada", errOf(r));
  const mr = await rpc(A, "match_result", { match_id: m.id });
  const rs = mr.data?.result;
  check(mr.status === 200 && rs?.winners?.[0] === A.id && rs?.reason, "match_result: gana A", JSON.stringify(rs || mr.data).slice(0, 200));
  check(Number(rs?.payout?.payout?.[A.id] ?? 0) === 40, "A cobra el bote (2 x 20)", JSON.stringify(rs?.payout));
  if (result) info(`resultado: ${result.reason}`);
  const st = await rpc(B, "get_my_state");
  check(st.status === 200 && st.data?.stats?.losses >= 1, "B suma una derrota", JSON.stringify(st.data?.stats));
}

// Mazos online propios (0025): el mazo de Vesperal Online no se comparte con el del juego normal y las partidas usan el online.
async function decks() {
  step("Mazos online: propios (no se comparten con el juego normal) y el duelo usa el mazo online");
  let r = await rpc(A, "get_my_state");
  const normal = r.data?.inventory?.decks?.mazo || [];
  check(r.status === 200 && normal.length >= 10, "A parte con un mazo del juego normal", normal.length);
  const online = normal.slice(0, 12);
  r = await rpc(A, "save_online_decks", { decks: { mazo: online } });
  check(r.status === 200 && r.data?.mazo?.length === 12, "save_online_decks: A guarda 12 cartas para Vesperal Online", `${r.status} ${errOf(r)}`);
  r = await rpc(A, "get_my_state");
  check(r.data?.inventory?.online?.mazo?.length === 12 && r.data?.inventory?.decks?.mazo?.length === normal.length,
    "get_my_state: inventory.online tiene 12 y el del juego normal sigue igual", `${r.data?.inventory?.online?.mazo?.length} / ${r.data?.inventory?.decks?.mazo?.length}`);
  r = await rpc(A, "save_inventory", { decks: { mazo: normal.slice(0, 14) } });
  check(r.status === 200, "save_inventory: A cambia el mazo del juego normal (14)", `${r.status} ${errOf(r)}`);
  r = await rpc(A, "get_my_state");
  check(r.data?.inventory?.online?.mazo?.length === 12 && r.data?.inventory?.decks?.mazo?.length === 14,
    "cambiar el normal (14) no toca el online (12)", `${r.data?.inventory?.online?.mazo?.length} / ${r.data?.inventory?.decks?.mazo?.length}`);
  r = await rpc(A, "save_online_decks", { decks: { mazo: [normal[0], normal[0], normal[0], normal[0]] } });
  check(r.status >= 400 && /invalid_deck/.test(errOf(r)), "mazo online con 4 copias: invalid_deck", `${r.status} ${errOf(r)}`);
  r = await rpc(A, "save_online_decks", { decks: { poker: "cristal" } });
  check(r.status >= 400 && /not_owned/.test(errOf(r)), "baraja de póker que no es tuya: not_owned", `${r.status} ${errOf(r)}`);
  // RLS: cada uno ve solo lo suyo
  const mine = await http("GET", `/rest/v1/inventory?user_id=eq.${A.id}&select=online_decks`, { key: PUB, token: A.token });
  check(mine.status === 200 && mine.data?.[0]?.online_decks?.mazo?.length === 12, "RLS: A lee sus mazos online", `${mine.status}`);
  const other = await http("GET", `/rest/v1/inventory?user_id=eq.${A.id}&select=online_decks`, { key: PUB, token: B.token });
  check(other.status === 200 && Array.isArray(other.data) && other.data.length === 0, "RLS: B no ve los mazos online de A", JSON.stringify(other.data).slice(0, 80));
  // mazo online demasiado corto: no vale para jugar online, aunque el normal sí
  r = await rpc(A, "save_online_decks", { decks: { mazo: online.slice(0, 9) } });
  check(r.status === 200, "A deja su mazo online en 9 cartas", `${r.status} ${errOf(r)}`);
  r = await rpc(A, "queue_join", { mode: "ranked" });
  check(r.status >= 400 && /deck_invalid/.test(errOf(r)), "ranked con el mazo online corto: deck_invalid (el normal de 14 vale)", `${r.status} ${errOf(r)}`);
  await rpc(A, "queue_leave");
  r = await rpc(A, "save_online_decks", { decks: { mazo: online } });
  check(r.status === 200 && r.data?.mazo?.length === 12, "A vuelve a 12 cartas online", `${r.status} ${errOf(r)}`);
  // el duelo usa el mazo online (instantánea de room_start, leída con la clave de servicio)
  const g = await roomWith(A, [B], "duel", { best_of: 1, turn_seconds: 120 }, 0, 2);
  if (!g) return;
  const ms = await http("GET", `/rest/v1/matches?id=eq.${g.matchId}&select=state`, { key: SEC });
  const specs = ms.data?.[0]?.state?.specs || [];
  const sa = specs.find((x) => x.user_id === A.id), sb = specs.find((x) => x.user_id === B.id);
  check(!!sa && !!sb, "la partida guarda el mazo de cada jugador", `${ms.status} ${specs.length}`);
  check(JSON.stringify(sa?.mazo) === JSON.stringify(online), "el duelo usa el MAZO ONLINE de A (12 cartas), no el del juego normal (14)", `${sa?.mazo?.length}`);
  const bn = (await rpc(B, "get_my_state")).data?.inventory?.decks?.mazo || [];
  check(JSON.stringify(sb?.mazo) === JSON.stringify(bn), "B, que aún no guardó mazos online, juega con una copia del suyo", `${sb?.mazo?.length}/${bn.length}`);
  const m = new Match(g.matchId, [A, B]);
  r = await m.poll(A, 0);
  check(r.status === 200 && r.data?.view, "poll de la partida con el mazo online", `${r.status} ${errOf(r)}`);
  r = await m.act(B, { type: "surrender" });
  check(r.status === 200 && r.data?.match?.finished === true, "B se rinde y termina el duelo", `${r.status} ${errOf(r)}`);
}

async function ranked() {
  step("Ranked: cola de dos usuarios, partida y Elo");
  const before = {};
  for (const u of [C, D]) { const p = await rpc(A, "get_profile", { user_id: u.id }); before[u.k] = p.data?.stats?.rating; }
  let r = await rpc(C, "queue_join", { mode: "ranked" });
  check(r.status === 200 && (r.data?.status === "waiting" || r.data?.status === "matched"), "C entra en la cola ranked", `${r.status} ${errOf(r)}`);
  r = await rpc(D, "queue_join", { mode: "ranked" });
  check(r.status === 200, "D entra en la cola ranked", `${r.status} ${errOf(r)}`);
  let matchId = r.data?.match_id || null;
  for (let i = 0; i < 20 && !matchId; i++) {
    await sleep(1000);
    const q = await rpc(C, "queue_poll");
    if (q.data?.status === "matched") matchId = q.data.match_id;
  }
  if (!check(!!matchId, "la cola empareja a C y D y crea la partida", matchId)) return;
  const q2 = await rpc(D, "my_active_match");
  check(q2.status === 200 && q2.data?.match_id === matchId, "D tiene la misma partida activa (my_active_match)", JSON.stringify(q2.data).slice(0, 120));
  const m = new Match(matchId, [C, D]);
  r = await m.poll(C, 0);
  check(r.status === 200 && r.data?.context?.room?.mode === "ranked", "poll de la partida ranked", `${r.status} ${errOf(r)}`);
  await m.poll(D, 0);
  await playDuelTurns(m, [C, D], 2, "ranked");
  r = await m.act(D, { type: "surrender" });
  check(r.status === 200 && r.data?.match?.finished, "D se rinde", `${r.status} ${errOf(r)}`);
  const mr = await rpc(C, "match_result", { match_id: matchId });
  const rate = mr.data?.result?.rating;
  check(mr.status === 200 && rate?.delta > 0 && rate?.winner?.user_id === C.id, "resultado con Elo (delta > 0, gana C)", JSON.stringify(rate).slice(0, 200));
  const pc = await rpc(A, "get_profile", { user_id: C.id });
  const pd = await rpc(A, "get_profile", { user_id: D.id });
  check(pc.data?.stats?.rating === before.c + (rate?.delta ?? 0), "la puntuación de C sube", `${before.c} -> ${pc.data?.stats?.rating}`);
  check(pd.data?.stats?.rating === Math.max(0, before.d - (rate?.delta ?? 0)), "la puntuación de D baja", `${before.d} -> ${pd.data?.stats?.rating}`);
  check(!!pc.data?.stats?.league, "perfil con liga", pc.data?.stats?.league);
}

async function coop() {
  step("Cooperativo de 2: voto de ruta, unas acciones y abandono");
  const g = await roomWith(A, [B], "coop", { difficulty: "Aprendiz", acts: 1, turn_seconds: 120 }, 0, 2);
  if (!g) return;
  const m = new Match(g.matchId, [A, B]);
  let r = await m.poll(A, 0);
  let v = r.data?.view;
  check(r.status === 200 && v?.mode === "coop" && v?.order?.length === 2, "poll coop: expedición de 2", `${r.status} ${errOf(r)} ${v?.mode}`);
  check(v?.phase === "map" && Array.isArray(v?.map?.reachable) && v.map.reachable.length > 0, "fase de mapa con nodos alcanzables", `${v?.phase}`);
  await m.poll(B, 0);
  const row = v?.map?.reachable?.[0];
  for (const u of [A, B]) {
    r = await m.act(u, { type: "vote", row });
    check(r.status === 200, `voto de ruta de ${u.k}`, `${r.status} ${errOf(r)}`);
  }
  r = await m.poll(A, -1);
  v = r.data?.view;
  info(`fase tras votar: ${v?.phase}`);
  check(v?.phase && v.phase !== "map", "la ruta se decide y la expedición avanza", v?.phase);
  let acts = 0;
  if (v?.phase === "fight") {
    for (const u of [A, B]) {
      const fv = m.view[u.id]?.fight || (await m.poll(u, -1), m.view[u.id]?.fight);
      const hand = fv?.options?.hand || fv?.me?.options?.hand || [];
      const h = hand.find((x) => x.playable && x.targets?.length);
      if (h) {
        const t = h.targets[0];
        r = await m.act(u, { type: "play", index: h.index, uid: h.uid, ...(t.none ? {} : { target: t }) });
        if (r.status === 200) acts++;
      }
      r = await m.act(u, { type: "end_turn" });
      check(r.status === 200, `fin de turno de ${u.k} en el combate`, `${r.status} ${errOf(r)}`);
      if (r.status === 200) acts++;
    }
  }
  info(`acciones de combate aceptadas: ${acts}`);
  r = await m.act(B, { type: "abandon" });
  check(r.status === 200 && !r.data?.match?.finished, "B abandona y la expedición sigue para A", `${r.status} ${errOf(r)} fin=${r.data?.match?.finished}`);
  r = await m.poll(A, -1);
  const me = (r.data?.view?.team || []).find?.((x) => x.user_id === B.id) || null;
  if (me) check(me.abandoned === true || me.away === true, "A ve a B fuera de la expedición", JSON.stringify(me).slice(0, 120));
  r = await m.act(A, { type: "abandon" });
  check(r.status === 200 && r.data?.match?.finished === true, "A abandona también: expedición terminada", `${r.status} ${errOf(r)}`);
  const mr = await rpc(A, "match_result", { match_id: m.id });
  check(mr.status === 200 && mr.data?.finished === true, "match_result del cooperativo", JSON.stringify(mr.data).slice(0, 160));
}

async function relay() {
  step("Relevos de 4 (2 contra 2): una rotación completa");
  const g = await roomWith(A, [B, C, D], "relay", { win: "team_hp", team_hp: 80, rounds: 3, round_turns: 1, turn_seconds: 90, rotate_seconds: 0 }, 0, 4,
    [[A, 1], [B, 2], [C, 1], [D, 2]]);
  if (!g) return;
  const m = new Match(g.matchId, users);
  let r;
  for (const u of users) {
    r = await m.poll(u, 0);
    check(r.status === 200 && r.data?.view?.mode === "relay", `poll relevos de ${u.k}`, `${r.status} ${errOf(r)}`);
  }
  const v0 = m.view[A.id];
  check(v0?.tables?.length === 2 && v0?.round === 1, "dos mesas y ronda 1", `${v0?.tables?.length} ${v0?.round}`);
  // rotate_seconds = 0: relevo clásico por turnos (el de por reloj lo prueban relay_sim.mjs y relay_integration.mjs)
  check(v0?.timed === false && v0?.relevo === 1, "relevo clásico (rotate_seconds 0)", `${v0?.timed} ${v0?.relevo}`);
  const seatBefore = Object.fromEntries(users.map((u) => [u.k, m.view[u.id]?.my?.table + ":" + m.view[u.id]?.my?.side]));
  let acts = 0, rotated = false;
  for (let guard = 0; guard < 80 && !rotated; guard++) {
    let moved = false;
    for (const u of users) {
      await m.poll(u, -1);
      const v = m.view[u.id];
      if (v?.round >= 2) { rotated = true; break; }
      if (!v?.my?.can_act) continue;
      const a = duelAction(v.my.view, { play: acts % 3 === 0 });
      if (!a) continue;
      r = await m.act(u, a);
      if (r.status !== 200) r = await m.act(u, { type: v.my.view?.options?.react ? "react_pass" : "end_turn" });
      if (r.status === 200) { acts++; moved = true; }
      else { check(false, `relevos: acción de ${u.k}`, `${r.status} ${errOf(r)}`); return; }
    }
    if (!moved && !rotated) await sleep(800);
  }
  check(rotated, "la ronda termina y los jugadores rotan", `acciones=${acts}`);
  for (const u of users) await m.poll(u, -1);     // vistas frescas de los cuatro tras girar
  const v1 = m.view[A.id];
  const seatAfter = Object.fromEntries(users.map((u) => [u.k, m.view[u.id]?.my?.table + ":" + m.view[u.id]?.my?.side]));
  info(`asientos ronda 1 ${JSON.stringify(seatBefore)} -> ronda 2 ${JSON.stringify(seatAfter)}`);
  check(JSON.stringify(seatBefore) !== JSON.stringify(seatAfter), "alguien cambia de mesa", "");
  check(v1?.rotation_log?.round === 2 && Array.isArray(v1?.rotation_log?.moves), "registro de rotación de la ronda 2", JSON.stringify(v1?.rotation_log).slice(0, 120));
  const inh = users.map((u) => m.view[u.id]?.my?.inherited).filter(Boolean);
  check(inh.length > 0, "algún jugador hereda la partida de un compañero", inh.length);
  r = await m.act(A, { type: "surrender" });
  check(r.status === 400 && codeOf(r) === "surrender_not_allowed", "en relevos no se puede rendir", `${r.status} ${codeOf(r)}`);
  return m;     // finishRelay la termina antes del torneo (los cuatro siguen «en partida» hasta entonces)
}

// Termina una partida de relevos jugando rápido (fin de turno o «no responder») hasta que acabe.
async function finishRelay(m) {
  let r, guard = 0;
  for (; guard < 400; guard++) {
    let any = false, over = false;
    for (const u of users) {
      await m.poll(u, -1);
      const v = m.view[u.id];
      if (v?.over || m.meta?.finished) { over = true; break; }
      if (!v?.my?.can_act) continue;
      r = await m.act(u, { type: v.my.view?.options?.react ? "react_pass" : "end_turn" });
      if (r.status === 200) any = true;
    }
    if (over) break;
    if (!any) await sleep(500);
  }
  check(m.meta?.finished === true, "la partida de relevos termina (rondas)", `iteraciones=${guard} ronda=${m.view[A.id]?.round}`);
  const mr = await rpc(A, "match_result", { match_id: m.id });
  info(`relevos: ${JSON.stringify(mr.data?.result?.reason)} ganadores=${(mr.data?.result?.winners || []).map((x) => byId(x)?.k).join("")}`);
}

async function ffa() {
  step("Todos contra todos de 3: acciones y rendiciones");
  const g = await roomWith(A, [B, C], "ffa", { guard_pct: 40, bounty: true, target: "free", turn_seconds: 90 }, 0, 3);
  if (!g) return;
  const trio = [A, B, C];
  const m = new Match(g.matchId, trio);
  let r;
  for (const u of trio) { r = await m.poll(u, 0); check(r.status === 200 && r.data?.view?.mode === "ffa", `poll ffa de ${u.k}`, `${r.status} ${errOf(r)}`); }
  const v = m.view[A.id];
  check(v?.n === 3 && v?.players?.length === 3, "tres jugadores con su mesa", `${v?.n}`);
  let acts = 0, ends = 0;
  for (let guard = 0; guard < 40 && ends < 4; guard++) {
    const u = byId(m.meta?.turn_user);
    if (!u) break;
    await m.poll(u, -1);
    const vv = m.view[u.id];
    const foes = (vv?.players || []).filter((p) => p.player !== vv.you && p.alive !== false).map((p) => p.player);
    const o = vv?.options;
    let a = { type: "end_turn" };
    const h = (o?.hand || []).find((x) => x.playable && x.targets?.length);
    if (h && acts % 2 === 0) { const t = h.targets[0]; a = { type: "play", index: h.index, uid: h.uid, foe: o.focus ?? foes[0], ...(t.none ? {} : { target: t }) }; }
    r = await m.act(u, a);
    if (r.status !== 200 && a.type !== "end_turn") r = await m.act(u, { type: "end_turn" }), a = { type: "end_turn" };
    if (!check(r.status === 200, `ffa: acción de ${u.k} (${a.type})`, `${r.status} ${errOf(r)}`)) return;
    acts++;
    if (a.type === "end_turn") ends++;
  }
  info(`ffa: ${acts} acciones, ${ends} fines de turno`);
  const notTurn = trio.find((u) => u.id !== m.meta?.turn_user);
  r = await m.act(notTurn, { type: "surrender" });
  check(r.status === 200 && !r.data?.match?.finished, `${notTurn.k} se rinde fuera de su turno (queda eliminado)`, `${r.status} ${errOf(r)}`);
  const rest = trio.filter((u) => u !== notTurn);
  r = await m.act(rest[1], { type: "surrender" });
  check(r.status === 200 && r.data?.match?.finished === true, `${rest[1].k} se rinde: gana ${rest[0].k}`, `${r.status} ${errOf(r)}`);
  const mr = await rpc(A, "match_result", { match_id: m.id });
  check(mr.status === 200 && mr.data?.result?.winners?.[0] === rest[0].id, "match_result del FFA con el ganador", JSON.stringify(mr.data?.result).slice(0, 160));
}

async function shop() {
  step("Tienda: get_shop, buy_offer, equip_cosmetic, open_pack_online");
  let r = await admin("PATCH", `/rest/v1/wallets?user_id=eq.${A.id}`, { gold: 6000 });
  check(r.status >= 200 && r.status < 300, "oro de prueba para A (servicio)", `${r.status} ${errOf(r)}`);
  r = await rpc(A, "get_shop");
  const s = r.data;
  check(r.status === 200 && Array.isArray(s?.items) && s.items.length > 0, "get_shop con escaparate", `${r.status} ${errOf(r)}`);
  check(Array.isArray(s?.daily) && Array.isArray(s?.weekly) && s?.daily_ends && s?.weekly_ends, "ofertas del día y de la semana con su fin", "");
  const items = Object.fromEntries((s?.items || []).map((i) => [i.id, i]));
  const COS = ["frame", "title", "card_back", "emblem", "background", "poker_back", "foil_style", "nameplate", "entry_fx", "win_fx", "phrase"];
  const offers = [...(s?.daily || []), ...(s?.weekly || [])].filter((o) => !o.owned && items[o.id]);
  let bought = null;
  const offer = offers.find((o) => COS.includes(items[o.id].kind)) || offers.find((o) => items[o.id].kind !== "bundle") || offers[0];
  if (check(!!offer, "hay alguna oferta disponible", offers.length)) {
    r = await rpc(A, "buy_offer", { offer_id: offer.id, expected_price: offer.price_today });
    check(r.status === 200, `buy_offer ${items[offer.id].kind} con descuento ${offer.percent}%`, `${r.status} ${errOf(r)}`);
    if (r.status === 200 && COS.includes(items[offer.id].kind)) bought = items[offer.id];
    const again = await rpc(A, "buy_offer", { offer_id: offer.id, expected_price: offer.price_today });
    if (items[offer.id].kind !== "pack") check(again.status === 400, "comprar la misma oferta otra vez se rechaza", `${again.status} ${errOf(again)}`);
    const wrong = await rpc(A, "buy_offer", { offer_id: offer.id, expected_price: (offer.price_today || 0) + 7 });
    check(wrong.status === 400, "precio esperado distinto -> rechazo", `${wrong.status} ${errOf(wrong)}`);
  }
  if (!bought) {
    const cos = (s?.items || []).find((i) => COS.includes(i.kind) && !i.owned && i.available && !(s.daily || []).some((o) => o.id === i.id) && !(s.weekly || []).some((o) => o.id === i.id));
    if (cos) {
      r = await rpc(A, "buy_item", { item_id: cos.id });
      if (check(r.status === 200, `buy_item cosmético ${cos.kind}`, `${r.status} ${errOf(r)}`)) bought = cos;
    }
  }
  if (check(!!bought, "A tiene un cosmético comprado", "")) {
    r = await rpc(A, "equip_cosmetic", { kind: bought.kind, item_id: bought.id });
    check(r.status === 200 && r.data?.equipped?.[bought.kind] === bought.id, `equip_cosmetic ${bought.kind}`, `${r.status} ${errOf(r)}`);
    r = await rpc(B, "equip_cosmetic", { kind: bought.kind, item_id: bought.id });
    check(r.status === 400 && /not_owned/.test(errOf(r)), "B no puede equiparse lo que no tiene", `${r.status} ${errOf(r)}`);
  }
  // Tienda 3 (0026): destacados, temporada, categorías nuevas y objetos fuera de temporada
  check(Array.isArray(s?.featured) && s.featured.length === 3 && s.featured.every((id) => items[id]), "get_shop: 3 destacados de la semana", JSON.stringify(s?.featured));
  check(["invierno", "primavera", "verano", "otono"].includes(s?.season?.key), "get_shop: temporada actual", JSON.stringify(s?.season));
  const NEWK = ["poker_back", "foil_style", "nameplate", "entry_fx", "win_fx", "phrase"];
  check(NEWK.every((k) => (s?.items || []).some((i) => i.kind === k)), "el catálogo trae las categorías nuevas", NEWK.filter((k) => !(s?.items || []).some((i) => i.kind === k)).join());
  const cheap = (s?.items || []).filter((i) => i.kind === "phrase" && !i.owned && i.available).sort((a, b) => a.price - b.price)[0];
  if (check(!!cheap, "hay una frase de sala a la venta", "")) {
    r = await rpc(A, "buy_item", { item_id: cheap.id });
    check(r.status === 200, `buy_item ${cheap.id} (categoría nueva)`, `${r.status} ${errOf(r)}`);
    r = await rpc(A, "equip_cosmetic", { kind: "phrase", item_id: cheap.id });
    check(r.status === 200 && r.data?.equipped?.phrase === cheap.id, "equip_cosmetic phrase", `${r.status} ${errOf(r)}`);
    r = await rpc(B, "equip_cosmetic", { kind: "phrase", item_id: cheap.id });
    check(r.status === 400 && /not_owned/.test(errOf(r)), "B no puede equiparse la frase", `${r.status} ${errOf(r)}`);
    r = await rpc(A, "equip_cosmetic", { kind: "frame", item_id: cheap.id });
    check(r.status === 400, "equip_cosmetic con un tipo que no es del objeto se rechaza", `${r.status} ${errOf(r)}`);
    r = await rpc(A, "equip_cosmetic", { kind: "phrase", item_id: null });
    check(r.status === 200 && !r.data?.equipped?.phrase, "equip_cosmetic phrase null (quitar)", `${r.status} ${errOf(r)}`);
  }
  const closed = (s?.items || []).find((i) => i.available === false && !i.owned && i.kind === "bundle");
  if (closed) {
    r = await rpc(A, "buy_offer", { offer_id: closed.id, expected_price: closed.price_today });
    check(r.status === 400 && /not_available/.test(errOf(r)), `lote de temporada ${closed.id} fuera de temporada se rechaza`, `${r.status} ${errOf(r)}`);
  }
  const pack = (s?.items || []).find((i) => i.kind === "pack" && i.available);
  if (check(!!pack, "hay un sobre en el escaparate", "")) {
    r = await rpc(A, "open_pack_online", { pack_id: pack.id, expected_price: pack.price_today });
    const cards = r.data?.cards || r.data?.pack?.cards || [];
    check(r.status === 200 && cards.length > 0, `open_pack_online ${pack.id}: ${cards.length} cartas`, `${r.status} ${errOf(r)}`);
  }

  step("Perfil, amigos y sala con los cosméticos equipados");
  r = await rpc(B, "get_profile", { user_id: A.id });
  const p = r.data || {};
  check(r.status === 200 && "emblem_item" in p && "card_back_item" in p && "background_item" in p && p.cosmetics, "get_profile lleva los campos de cosméticos", Object.keys(p).join());
  if (bought) check(p.cosmetics?.[bought.kind] === bought.id, "get_profile muestra lo equipado", JSON.stringify(p.cosmetics));
  r = await rpc(A, "friend_request", { user_id: B.id });
  check(r.status === 200, "friend_request A -> B", errOf(r));
  r = await rpc(B, "friend_respond", { user_id: A.id, accept: true });
  check(r.status === 200, "B acepta", errOf(r));
  r = await rpc(B, "friends_list");
  const fa = (r.data || []).find?.((x) => x.user_id === A.id);
  check(r.status === 200 && fa && fa.cosmetics && "emblem_item" in fa, "friends_list lleva los cosméticos", JSON.stringify(fa || {}).slice(0, 160));
  if (bought && fa) check(fa.cosmetics?.[bought.kind] === bought.id, "friends_list muestra lo equipado", JSON.stringify(fa.cosmetics));
  r = await rpc(A, "room_create", { mode: "duel", rules: {}, bet: 0, max_players: 2 });
  const room = r.data?.room;
  if (room) {
    await rpc(B, "room_join", { code_or_id: room.code });
    r = await rpc(B, "room_state", { room_id: room.id });
    const ma = (r.data?.members || []).find((x) => x.user_id === A.id);
    check(r.status === 200 && ma?.cosmetics && "background_item" in ma, "room_state: miembros con cosméticos", JSON.stringify(ma || {}).slice(0, 160));
    if (bought && ma) check(ma.cosmetics?.[bought.kind] === bought.id, "room_state muestra lo equipado", JSON.stringify(ma.cosmetics));
    await rpc(B, "room_leave", { room_id: room.id });
    await rpc(A, "room_leave", { room_id: room.id });
  }
  r = await rpc(B, "get_cosmetics", { user_ids: [A.id, B.id] });
  check(r.status === 200 && r.data?.[A.id], "get_cosmetics de dos jugadores", errOf(r));
}

// Foto de perfil (bucket avatars): cada uno escribe solo su <uid>.png (PNG, 512 KB como mucho); los demás la leen.
function tinyPng() {
  // PNG válido de 1x1 (el contenido da igual: el bucket solo mira tipo y tamaño)
  return Buffer.from("89504e470d0a1a0a0000000d4948445200000001000000010806000000" +
    "1f15c4890000000d49444154789c6360f80f0000010100005c2a2e5c0000000049454e44ae426082", "hex");
}
async function storage(method, u, name, body, type = "image/png") {
  const headers = { "User-Agent": UA, apikey: PUB, Authorization: `Bearer ${u.token}` };
  if (body) { headers["Content-Type"] = type; headers["x-upsert"] = "true"; }
  const res = await fetch(`${URL_}/storage/v1/object${method === "GET" ? "/authenticated" : ""}/avatars/${name}`, { method, headers, body });
  const buf = Buffer.from(await res.arrayBuffer());
  return { status: res.status, buf };
}
async function avatar() {
  step("Foto de perfil: subir, leer desde otro usuario, permisos y borrar");
  const png = tinyPng();
  let r = await storage("POST", A, `${A.id}.png`, png);
  check(r.status === 200, "A sube su foto (<uid>.png)", `${r.status} ${r.buf.toString().slice(0, 120)}`);
  let p = await http("PATCH", `/rest/v1/profiles?id=eq.${A.id}`, { key: PUB, token: A.token, body: { avatar_path: `avatars/${A.id}.png` } });
  check(p.status >= 200 && p.status < 300, "A guarda avatar_path en su perfil", `${p.status} ${errOf(p)}`);
  p = await http("PATCH", `/rest/v1/profiles?id=eq.${A.id}`, { key: PUB, token: A.token, body: { avatar_path: `avatars/${B.id}.png` } });
  check(p.status >= 400, "avatar_path con la foto de otro se rechaza", p.status);
  r = await rpc(B, "get_profile", { user_id: A.id });
  check(r.data?.avatar_path === `avatars/${A.id}.png`, "B ve el avatar_path de A en su perfil", r.data?.avatar_path);
  r = await storage("GET", B, `${A.id}.png`);
  check(r.status === 200 && r.buf.subarray(1, 4).toString() === "PNG", "B descarga la foto de A", r.status);
  r = await storage("POST", B, `${A.id}.png`, png);
  check(r.status >= 400, "B no puede escribir la foto de A", r.status);
  r = await storage("POST", B, `otro-${B.id}.png`, png);
  check(r.status >= 400, "nadie escribe fuera de su <uid>.png", r.status);
  r = await storage("POST", B, `${B.id}.png`, Buffer.from("hola"), "text/plain");
  check(r.status >= 400, "solo imágenes PNG", r.status);
  r = await storage("POST", B, `${B.id}.png`, Buffer.concat([png, Buffer.alloc(600 * 1024)]));
  check(r.status >= 400, "más de 512 KB se rechaza", r.status);
  r = await storage("DELETE", B, `${A.id}.png`);
  const still = await storage("GET", A, `${A.id}.png`);
  check(still.status === 200, "B no puede borrar la foto de A", `${r.status} -> ${still.status}`);
  p = await http("PATCH", `/rest/v1/profiles?id=eq.${A.id}`, { key: PUB, token: A.token, body: { avatar_path: null } });
  check(p.status >= 200 && p.status < 300, "A quita avatar_path", p.status);
  r = await storage("DELETE", A, `${A.id}.png`);
  check(r.status === 200, "A borra su foto", r.status);
  // (la descarga puede servirse de caché un rato: se mira la lista del bucket)
  const ls = await http("POST", "/storage/v1/object/list/avatars", { key: PUB, token: B.token, body: { prefix: "", search: A.id, limit: 10 } });
  check(ls.status === 200 && Array.isArray(ls.data) && !ls.data.some((o) => o.name === `${A.id}.png`), "la foto borrada ya no está en el bucket", `${ls.status} ${JSON.stringify(ls.data).slice(0, 120)}`);
}

async function tournament() {
  step("Torneo single_elim de 4: inscripción, primera ronda, avance y final");
  let r = await rpc(A, "tournament_create", { rules: { format: "single_elim", seeding: "random", best_of: 1, turn_seconds: 120 }, bet: 0, max_players: 4,
    config: { title: "Smoke " + tag.slice(0, 4), public: true, show_seconds: 300 } });
  const room = r.data?.room;
  if (!check(r.status === 200 && room?.id, "tournament_create", `${r.status} ${errOf(r)}`)) return;
  for (const u of [B, C, D]) {
    r = await rpc(u, "tournament_join", { room_id: room.id });
    check(r.status === 200, `tournament_join ${u.k}`, `${r.status} ${errOf(r)}`);
    r = await rpc(u, "room_set_ready", { room_id: room.id, ready: true });
    check(r.status === 200, `listo ${u.k}`, errOf(r));
  }
  r = await rpc(A, "tournament_start", { room_id: room.id, kick_unready: false });
  const tid = r.data?.tournament_id;
  if (!check(r.status === 200 && tid, "tournament_start", `${r.status} ${errOf(r)}`)) return;
  r = await fn(A, "tournament", { op: "advance", tournament_id: tid });
  let tv = r.data?.tournament;
  check(r.status === 200 && tv?.bracket?.rounds?.length === 2, "advance: cuadro de 2 rondas", `${r.status} ${errOf(r)}`);
  const firstRound = tv?.bracket?.rounds?.[0]?.matches || [];
  check(firstRound.length === 2 && firstRound.every((x) => x.match_id && x.status === "playing"), "primera ronda: dos partidas creadas", JSON.stringify(firstRound.map((x) => x.status)));
  // se juega cada partida de la primera ronda: presentarse, un par de turnos y el jugador «b» se rinde
  for (const bm of firstRound) {
    const a = byId(bm.a), b = byId(bm.b);
    if (!a || !b || !bm.match_id) continue;
    for (const u of [a, b]) { r = await rpc(u, "tournament_checkin", { match_id: bm.match_id }); check(r.status === 200, `presentación de ${u.k}`, `${r.status} ${errOf(r)}`); }
    const m = new Match(bm.match_id, [a, b]);
    r = await m.poll(a, 0);
    check(r.status === 200, `poll de la partida de torneo ${a.k}-${b.k}`, `${r.status} ${errOf(r)}`);
    await m.poll(b, 0);
    await playDuelTurns(m, [a, b], 2, `torneo ${a.k}-${b.k}`);
    r = await m.act(b, { type: "surrender" });
    check(r.status === 200 && r.data?.match?.finished, `${b.k} se rinde`, `${r.status} ${errOf(r)}`);
  }
  r = await fn(B, "tournament", { op: "advance", tournament_id: tid });
  tv = r.data?.tournament;
  const final = tv?.bracket?.rounds?.[1]?.matches?.[0];
  check(r.status === 200 && final?.a && final?.b && final?.match_id, "advance: los ganadores pasan a la final", `${r.status} ${errOf(r)} ${JSON.stringify(final || {}).slice(0, 120)}`);
  const winners = firstRound.map((x) => x.a).sort().join();
  check(final && [final.a, final.b].sort().join() === winners, "la final la juegan los dos ganadores", "");
  r = await rpc(C, "tournament_get", { tournament_id: tid });
  check(r.status === 200 && (r.data?.bracket || r.data?.tournament), "tournament_get (cuadro con perfiles)", `${r.status} ${errOf(r)}`);
  if (final?.match_id) {
    const a = byId(final.a), b = byId(final.b);
    for (const u of [a, b]) await rpc(u, "tournament_checkin", { match_id: final.match_id });
    const m = new Match(final.match_id, [a, b]);
    await m.poll(a, 0); await m.poll(b, 0);
    r = await m.act(b, { type: "surrender" });
    check(r.status === 200 && r.data?.match?.finished, "final: se rinde uno", `${r.status} ${errOf(r)}`);
    r = await fn(A, "tournament", { op: "advance", tournament_id: tid });
    check(r.status === 200 && r.data?.tournament?.champion === a.id && r.data?.tournament?.finished, `campeón: ${a.k}`, `${r.status} ${errOf(r)}`);
  }
}

async function main() {
  await setup();
  const run = async (k, f) => {
    if (!want(k)) return;
    try { await f(); } catch (e) { check(false, `${k}: excepción`, e.message); }
    await release(users, k);
  };
  await run("duel", duel);
  await run("decks", decks);
  await run("ranked", ranked);
  await run("coop", coop);
  await run("ffa", ffa);
  await run("shop", shop);
  await run("avatar", avatar);
  await run("relay", async () => { const m = await relay(); if (m) await finishRelay(m); });
  await run("tournament", tournament);
}

let fatal = null;
try { await main(); } catch (e) { fatal = e; console.log(`\nINTERRUMPIDO: ${e.message}`); failures++; }
try { await cleanup(); } catch (e) { console.log(`\nLimpieza fallida: ${e.message}`); failures++; }
console.log(failures ? `\nRESULTADO: ${failures} fallo(s)` : "\nRESULTADO: todo correcto");
process.exit(failures ? 1 : 0);
