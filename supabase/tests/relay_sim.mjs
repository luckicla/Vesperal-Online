// Simulaciones del modo relay con el motor Lua real (texlua) y el motor de relevos (relay_engine.ts), sin Deno ni Supabase.
// Uso: node --experimental-strip-types supabase/tests/relay_sim.mjs <game/> [semilla] [partidas por escenario]
// Comprueba, para 4, 6, 8, 10 y 12 jugadores (SIZES=4,6 para elegir) y cada condición de victoria (team_hp, rounds, last_table): que la partida termina,
// que cada ronda es una permutación válida, que nadie repite rival con 4 jugadores, que el estado sobrevive al paso por
// jsonb (claves reordenadas), que los plazos y los jugadores inactivos no bloquean y que el resultado es coherente.
import { spawn } from "node:child_process";
import { createInterface } from "node:readline";
import { fileURLToPath } from "node:url";
import { dirname, join } from "node:path";
import assert from "node:assert/strict";
import { createRelayHandler } from "../functions/_shared/relay_engine.ts";
import { VERSUS_INTRO_S } from "../functions/_shared/intro.ts";

const here = dirname(fileURLToPath(import.meta.url));
const ROOT = join(here, "..", "..");
const GAME = process.argv[2] ?? "/home/claude/vesperal/game";
const SEED0 = Number(process.argv[3] ?? 1);
const REPS = Number(process.argv[4] ?? 2);

// ---- Lua ----------------------------------------------------------------------------------------------
const proc = spawn("texlua", [join(here, "relay_lua_server.lua"), GAME, ROOT], { stdio: ["pipe", "pipe", "inherit"] });
const rl = createInterface({ input: proc.stdout });
const waiting = [];
rl.on("line", (l) => { const w = waiting.shift(); if (w) w(l); });
let prng = 12345;
const rand = () => { prng = (prng * 1664525 + 1013904223) >>> 0; return prng / 4294967296; };
let luaCalls = 0;
const lua = (fn, a = "", b = "") => {
  luaCalls++;
  return new Promise((res) => { waiting.push(res); proc.stdin.write(`${fn}\t${a}\t${b}\t${Math.floor(rand() * 4e9)}\n`); });
};
// act llega como (estado, usuario, acción): se manda «usuario\x01acción» como espera H.act
const luaCall = (fn, ...args) => {
  if (fn === "act") return lua("act", args[0], args[1] + "\x01" + args[2]);
  return lua(fn, args[0], args[1] ?? "");
};
const DECKS = JSON.parse(await lua("decks"));
const deckIds = Object.keys(DECKS);

// jsonb no conserva el orden de las claves: se simula ordenándolas
const jsonb = (o) => JSON.parse(JSON.stringify(o, (k, v) => (v && typeof v === "object" && !Array.isArray(v) ? Object.fromEntries(Object.keys(v).sort().map((x) => [x, v[x]])) : v)));

// ---- reloj y azar del motor ----------------------------------------------------------------------------------
let clock = 1_700_000_000_000;
let engRand = 7;
const deps = { lua: luaCall, now: () => clock, random: () => { engRand = (engRand * 1103515245 + 12345) >>> 0; return engRand / 4294967296; } };

function specsFor(nPlayers, win, rules) {
  const per = nPlayers / 2;
  const specs = [];
  for (let i = 0; i < nPlayers; i++) {
    const deck = deckIds[Math.floor(rand() * deckIds.length)];
    specs.push({ user_id: `u${i + 1}`, seat: i + 1, team: i < per ? 1 : 2, deck, poker: "clasica", mazo: DECKS[deck] });
  }
  return specs;
}

// bot sencillo (como supabase/tests/integration_match.py)
function choose(view) {
  const o = view.options;
  if (!o) return { type: "end_turn" };
  if (o.react) {
    // ventana de instantáneos del turno rival: lanza alguno o deja pasar
    const inst = o.hand.filter((h) => h.playable);
    if (!inst.length || rand() < 0.5) return { type: "react_pass" };
    const h = inst[Math.floor(rand() * inst.length)];
    const t = h.targets[Math.floor(rand() * h.targets.length)];
    return { type: "play", index: h.index, uid: h.uid, ...(t.none ? {} : { target: t }) };
  }
  const acts = [];
  for (const h of o.hand) if (h.playable) {
    const t = h.targets[Math.floor(rand() * h.targets.length)];
    acts.push({ type: "play", index: h.index, uid: h.uid, ...(t.none ? {} : { target: t }) });
  }
  if (o.poker.canPlay && rand() < 0.7) acts.push({ type: "poker_play" });
  if (!acts.length || rand() < 0.15) return { type: "end_turn" };
  return acts[Math.floor(rand() * acts.length)];
}

function checkInvariants(h, s, label) {
  const seen = new Set();
  const open = s.tables.filter((t) => t.open);
  for (const t of s.tables) {
    assert(!(t.open && t.done && t.pub.react), `${label}: mesa ${t.idx} hecha con la ventana de instantáneos abierta`);
    for (const side of ["p", "e"]) {
      const u = t.duel.players[side].user_id;
      if (t.open) { assert(!seen.has(u), `${label}: ${u} sentado dos veces`); seen.add(u); }
    }
  }
  for (let team = 0; team < 2; team++) {
    assert.equal(s.rings[team].length, s.n, `${label}: anillo de tamaño ${s.rings[team].length}`);
    assert.equal(new Set(s.rings[team]).size, s.n, `${label}: repetidos en el anillo`);
    open.forEach((t, i) => {
      assert.equal(s.rings[team][i], t.duel.players[team === 0 ? "p" : "e"].user_id, `${label}: anillo desalineado (equipo ${team + 1}, mesa ${t.idx})`);
    });
  }
}

async function playMatch(nPlayers, win, opts = {}) {
  const rules = { win, rounds: opts.rounds ?? 4, round_turns: opts.round_turns ?? 2, team_hp: opts.team_hp ?? 80, turn_seconds: 60, rotation: opts.rotation ?? "auto",
                  rotate_seconds: opts.rotate ?? 0 };
  const label = `${nPlayers}j/${win}${opts.rotate ? "/reloj" + opts.rotate : ""}`;
  const specs = specsFor(nPlayers, win, rules);
  const h = createRelayHandler(deps);
  const afk = new Set(opts.afk ?? []);
  let step = await h.init({ init: false, rules, specs });
  assert(step.ok, `${label}: init falló ${step.error} ${step.message}`);
  let state = jsonb(step.state);
  let matchDeadline = h.deadlineAt(state) ?? clock + (h.turnSeconds(state) + 20) * 1000;
  const info = { rounds: 1, actions: 0, timeouts: 0, rotations: 0, maxState: 0, closed: 0, events: step.events.length, benched: 0 };
  const rivals = new Map();            // relevo -> pares de rivales (solo mesas abiertas)
  const relevo = (s) => s.relevo ?? s.round;
  const record = (s) => {
    const pairs = new Set(s.tables.filter((t) => t.open).map((t) => t.duel.players.p.user_id + "|" + t.duel.players.e.user_id));
    rivals.set(relevo(s), pairs);
  };
  record(state);
  let guard = 0;
  let out = step;
  while (!state.over) {
    assert(++guard < 6000, `${label}: demasiadas acciones`);
    clock += 1500;
    // ¿quién puede actuar? mesas abiertas, no hechas, con el turno de un jugador que no esté inactivo
    const cands = [];
    for (const t of state.tables) if (t.open && !t.done) {
      const side = t.pub.turn ?? t.pub.active; const u = t.duel.players[side].user_id;
      if (!afk.has(u)) cands.push({ t, side, u });
    }
    if (!cands.length || clock > matchDeadline) {
      // plazo vencido (o nadie puede actuar): el servidor procesa los timeouts
      if (clock <= matchDeadline) clock = matchDeadline + 100;
      out = await h.timeout(state);
      assert(out.ok, `${label}: timeout falló ${out.error}`);
      info.timeouts++;
    } else {
      const c = cands[Math.floor(rand() * cands.length)];
      const v = await h.view(state, c.u);
      assert(v.my && v.my.table === c.t.idx, `${label}: vista sin mi mesa`);
      assert.equal(v.my.can_act, true, `${label}: can_act`);
      const act = choose(v.my.view);
      out = await h.act(state, c.u, act);
      if (!out.ok) out = await h.act(state, c.u, { type: v.my.view.react ? "react_pass" : "end_turn" });
      assert(out.ok, `${label}: acción falló ${out.error}`);
      info.actions++;
    }
    const prevRound = relevo(state);
    const prevRot = state.rot_at;
    state = jsonb(out.state);
    info.events += out.events.length;
    info.maxState = Math.max(info.maxState, JSON.stringify(state).length);
    // como match/index.ts: el plazo exacto del modo (deadlineAt) o «ahora + turnSeconds»
    matchDeadline = h.deadlineAt(state) ?? clock + h.turnSeconds(state) * 1000;
    checkInvariants(h, state, label + " r" + state.round);
    if (opts.rotate) {
      // con el reloj: nadie espera (ninguna mesa abierta «hecha») y el relevo solo llega cuando vence rot_at
      assert(state.over || !state.tables.some((t) => t.open && t.done), `${label}: mesa en espera con relevo por reloj`);
      if (relevo(state) !== prevRound && !state.over) {
        assert(prevRot !== null && clock >= prevRot - 250, `${label}: giro antes de tiempo ${clock - prevRot} ${prevRound}->${relevo(state)}`);
        assert.equal(relevo(state), prevRound + 1, `${label}: relevos de uno en uno`);
        assert.equal(state.round, Math.floor((relevo(state) - 1) / 3) + 1, `${label}: ronda = relevos / 3`);
      }
      if (!state.over) assert(h.turnSeconds(state) <= Math.ceil((state.rot_at - clock) / 1000), `${label}: el plazo de la partida no cubre el relevo`);
    }
    if (relevo(state) !== prevRound) {
      info.rotations++;
      record(state);
      // con 4 jugadores y 2 mesas abiertas: nadie repite rival
      const prev = rivals.get(prevRound), cur = rivals.get(relevo(state));
      if (nPlayers === 4 && prev.size === 2 && cur.size === 2) for (const p of cur) assert(!prev.has(p), `${label}: repite rival ${p}`);
      // con 6+ y todas las mesas abiertas: ningún par repetido en la misma mesa (mismos dos en la misma silla)
      if (nPlayers > 4 && prev.size === state.n && cur.size === state.n) for (const p of cur) assert(!prev.has(p), `${label}: repite pareja ${p}`);
    }
    if (out.finished) break;
  }
  assert(state.over, `${label}: no terminó`);
  info.rounds = state.round;
  info.closed = state.tables.filter((t) => !t.open).length;
  const r = out.result;
  assert(r, `${label}: sin resultado`);
  const t1 = state.rings[0], t2 = state.rings[1];
  if (state.winner_team === 0) { assert.deepEqual(r.winners, []); assert.deepEqual(r.losers, []); }
  else {
    assert.deepEqual(r.winners.slice().sort(), (state.winner_team === 1 ? t1 : t2).slice().sort());
    assert.deepEqual(r.losers.slice().sort(), (state.winner_team === 1 ? t2 : t1).slice().sort());
  }
  // una vez terminada, la vista de cualquiera sigue funcionando y nadie puede actuar
  const vend = await h.view(state, specs[0].user_id);
  assert.equal(vend.over, true);
  const late = await h.act(state, specs[0].user_id, { type: "end_turn" });
  assert.equal(late.ok, false);
  info.winner = state.winner_team; info.reason = state.result.reason;
  return { info, state, out };
}


// ---- casos concretos ---------------------------------------------------------------------------------------------
async function unitTests() {
  const rules = { win: "team_hp", rounds: 1, round_turns: 1, team_hp: 80, turn_seconds: 60, rotate_seconds: 0 };
  const specs = specsFor(4, "team_hp", rules);
  const h = createRelayHandler(deps);
  let st = await h.init({ init: false, rules, specs });
  assert(st.ok);
  let s = jsonb(st.state);
  // 1. cada vista no filtra información oculta del rival ni de otras mesas
  for (const sp of specs) {
    const v = await h.view(s, sp.user_id);
    assert(v.my, "sentado");
    const foe = v.my.side === "p" ? "e" : "p";
    assert.equal(v.my.view.sides[foe].hand, undefined, "mano del rival filtrada");
    assert.equal(v.my.view.sides[foe].poker.hand, undefined, "póker del rival filtrado");
    const txt = JSON.stringify(v.tables);
    assert(!/"hand"/.test(txt) && !/"deck":\[/.test(txt) && !/"poker":/.test(txt), "mesas públicas sin mano/mazo");
    assert(v.my.view.sides[v.my.side].hand.length > 0, "mi mano visible");
  }
  // 2. ajenos y turno ajeno
  const stranger = await h.act(s, "otro", { type: "end_turn" });
  assert.equal(stranger.error, "not_a_player");
  const t0 = s.tables[0];
  const waiter = t0.duel.players[t0.pub.active === "p" ? "e" : "p"].user_id;
  const wrong = await h.act(s, waiter, { type: "end_turn" });
  assert.equal(wrong.ok, false); assert.equal(wrong.error, "not_your_turn");
  const rend = await h.act(s, t0.duel.players.p.user_id, { type: "surrender" });
  assert.equal(rend.error, "surrender_not_allowed");
  // 3. empate: todos pasan sin jugar una ronda de un turno; la vida es igual -> sin ganador y apuestas devueltas
  let guard = 0, last = st;
  while (!s.over) {
    assert(++guard < 40);
    const t = s.tables.find((x) => x.open && !x.done);
    const u = t.duel.players[t.pub.turn ?? t.pub.active].user_id;
    const before = s;
    last = await h.act(s, u, { type: t.pub.react ? "react_pass" : "end_turn" });
    assert(last.ok, last.error);
    assert.equal(JSON.stringify(before.round), JSON.stringify(s.round));       // la acción no muta el estado de entrada
    s = jsonb(last.state);
  }
  assert.equal(s.winner_team, 0, "empate");
  assert.deepEqual(last.result.winners, []); assert.deepEqual(last.result.losers, []);
  assert.equal(last.finished, true);
  // 4. mesa que espera: tras jugar su cupo, el jugador no puede actuar hasta la rotación
  const rules2 = { win: "rounds", rounds: 3, round_turns: 1, turn_seconds: 60, rotate_seconds: 0 };
  let s2 = jsonb((await h.init({ init: false, rules: rules2, specs })).state);
  const tA = s2.tables[0];
  let r = null;
  for (let i = 0; i < 6 && !s2.tables[0].done; i++) {   // los dos de la mesa 0 terminan su turno; la mesa 1 aún no
    const p0 = s2.tables[0].pub;                       // (con ventana de instantáneos, el rival deja pasar)
    const u = tA.duel.players[p0.turn ?? p0.active].user_id;
    r = await h.act(s2, u, { type: p0.react ? "react_pass" : "end_turn" }); assert(r.ok); s2 = jsonb(r.state);
  }
  assert.equal(s2.tables[0].done, true);
  assert.equal(s2.round, 1);
  const late = await h.act(s2, s2.tables[0].duel.players.p.user_id, { type: "end_turn" });
  assert.equal(late.error, "table_waiting");
  // 5. plazo: avanza el reloj y el servidor pasa el turno de la mesa 1 (la última), que cierra la ronda y gira
  clock += 400_000;
  const to0 = await h.timeout(s2);                  // la silla que jugaba pierde el turno; falta el de la otra silla
  assert(to0.ok); assert.equal(jsonb(to0.state).round, 1);
  assert.equal(h.turnSeconds(jsonb(to0.state)) >= 1, true);
  // (si se abre una ventana de instantáneos, su plazo también vence: se cierra sin penalización)
  let to = to0, kindsAll = to0.events.map((e) => e.data.kind);
  for (let i = 0; i < 4 && jsonb(to.state).round === 1; i++) {
    clock += 400_000;
    to = await h.timeout(jsonb(to.state));
    assert(to.ok);
    kindsAll = kindsAll.concat(to.events.map((e) => e.data.kind));
  }
  const s3 = jsonb(to.state);
  assert.equal(s3.round, 2, "la ronda terminó y rotó");
  assert.equal(s3.rotation_log.round, 2);
  const kinds = kindsAll;
  assert(kinds.includes("rotate") && kinds.includes("round_end") && kinds.includes("round_start") && kinds.includes("timeout"));
  // el heredero ve el aviso de «heredas esta partida»
  const mv = s3.rotation_log.moves.find((m) => m.from_user && m.from_user !== m.user_id);
  const vv = await h.view(s3, mv.user_id);
  assert(vv.my.inherited && vv.my.inherited.from_user === mv.from_user, "aviso de herencia");
  // 6. equipos mal formados
  const bad = await h.init({ init: false, rules, specs: specs.slice(0, 3) });
  assert.equal(bad.ok, false);
  console.log("casos concretos: OK (vista sin fugas, turnos ajenos, rendición, empate, mesa en espera, plazo, herencia)");
}
await unitTests();

// ---- relevo por reloj (rotate_seconds) -----------------------------------------------------------------------------
async function clockTests() {
  const h = createRelayHandler(deps);
  const rules = { win: "rounds", rounds: 2, round_turns: 2, team_hp: 80, turn_seconds: 60, rotate_seconds: 20 };
  const specs = specsFor(4, "rounds", rules);
  const t0 = clock;
  let st = await h.init({ init: false, rules, specs });
  assert(st.ok);
  let s = jsonb(st.state);
  assert.equal(s.rot_s, 20);
  assert.equal(s.rot_at, t0 + (20 + VERSUS_INTRO_S + 20) * 1000, "primer relevo: margen de carga + presentación VS + intervalo");
  const v0 = await h.view(s, specs[0].user_id);
  assert.equal(v0.timed, true); assert.equal(v0.relevo, 1); assert.equal(v0.rot_every, 20); assert.equal(v0.relevos_per_round, 3);
  assert.equal(v0.rot_in, 40 + VERSUS_INTRO_S);
  assert(h.turnSeconds(s) <= 40 + VERSUS_INTRO_S, "el plazo de la partida llega como mucho al relevo");
  // normas: ausente = 25 s; 0 = clásico; fuera de rango se recorta
  const def = jsonb((await h.init({ init: false, rules: { win: "team_hp" }, specs })).state);
  assert.equal(def.rot_s, 25);
  const off = jsonb((await h.init({ init: false, rules: { rotate_seconds: 0 }, specs })).state);
  assert.equal(off.rot_s, 0); assert.equal(off.rot_at, null);
  assert.equal((await h.view(off, specs[0].user_id)).timed, false);
  assert.equal(jsonb((await h.init({ init: false, rules: { rotate_seconds: 3 }, specs })).state).rot_s, 15);
  assert.equal(jsonb((await h.init({ init: false, rules: { rotate_seconds: 999 }, specs })).state).rot_s, 90);

  // 1. a mitad de turno: el activo de la mesa 0 juega una carta (o el póker) sin terminar su turno
  const t = s.tables[0];
  const actSide = t.pub.active;
  const actor = t.duel.players[actSide].user_id;
  const va = await h.view(s, actor);
  const pl = va.my.view.options.hand.find((x) => x.playable);
  if (pl) {
    const tg = pl.targets[0];
    const r = await h.act(s, actor, { type: "play", index: pl.index, uid: pl.uid, relevo: 1, ...(tg.none ? {} : { target: tg }) });
    assert(r.ok, "jugada a mitad de turno: " + r.error);
    s = jsonb(r.state);
  }
  // nadie espera a nadie: aunque una mesa termine varios turnos, no queda «hecha»
  for (let i = 0; i < 6; i++) {
    const tb = s.tables[1];
    const u = tb.duel.players[tb.pub.turn ?? tb.pub.active].user_id;
    const r = await h.act(s, u, { type: tb.pub.react ? "react_pass" : "end_turn" });
    assert(r.ok, r.error); s = jsonb(r.state);
  }
  assert.equal(s.tables[1].done, false, "con reloj ninguna mesa espera");
  assert.equal(s.relevo, 1, "las acciones no giran");
  const handBefore = JSON.stringify(s.tables[0].duel.f ?? null);
  const turnBefore = s.tables[0].pub.active;
  // 2. justo cuando vence el reloj (sin que nadie haya sondeado): la acción se descarta
  clock = s.rot_at + 10;
  const late = await h.act(s, s.tables[0].duel.players[s.tables[0].pub.turn].user_id, { type: "end_turn", relevo: 1 });
  assert.equal(late.ok, false); assert.equal(late.error, "rotating");
  // 3. el servidor gira por tiempo
  const before = new Map();
  for (const tb of s.tables) for (const sd of ["p", "e"]) before.set(tb.duel.players[sd].user_id, `${tb.idx}${sd}`);
  const to = await h.timeout(s);
  assert(to.ok);
  const kinds = to.events.map((e) => e.data.kind);
  assert(kinds.includes("relevo_end") && kinds.includes("rotate"), "eventos del relevo: " + kinds.join(","));
  assert(!kinds.includes("round_end"), "el primer relevo no cierra ronda");
  s = jsonb(to.state);
  assert.equal(s.relevo, 2); assert.equal(s.round, 1);
  assert.equal(s.rot_at, clock + (2 + 20) * 1000, "siguiente relevo tras la animación");
  let moved = 0;
  for (const tb of s.tables) for (const sd of ["p", "e"]) if (before.get(tb.duel.players[sd].user_id) !== `${tb.idx}${sd}`) moved++;
  assert.equal(moved, 2, "con 4 jugadores se mueve un equipo entero (2 jugadores)");
  // la silla conserva su partida tal cual: el turno a medias sigue igual para quien llega
  assert.equal(JSON.stringify(s.tables[0].duel.f ?? null), handBefore, "la mesa no cambia al girar");
  assert.equal(s.tables[0].pub.active, turnBefore);
  const heir = s.rotation_log.moves.find((m) => m.from_user && m.from_user !== m.user_id);
  const vh = await h.view(s, heir.user_id);
  assert(vh.my.inherited && vh.my.inherited.relevo === 2, "aviso de herencia en el relevo");
  // 4. una acción preparada antes del giro (sello de relevo viejo) se descarta; con el sello nuevo vale
  const tb0 = s.tables[0];
  const now0 = tb0.duel.players[tb0.pub.turn ?? tb0.pub.active].user_id;
  const stale = await h.act(s, now0, { type: tb0.pub.react ? "react_pass" : "end_turn", relevo: 1 });
  assert.equal(stale.error, "rotated");
  const fresh = await h.act(s, now0, { type: tb0.pub.react ? "react_pass" : "end_turn", relevo: 2 });
  assert(fresh.ok, fresh.error); s = jsonb(fresh.state);
  // 5. inactividad: quien tiene el turno todo un relevo sin actuar suma un plazo
  const tb1 = s.tables[1];
  const idle = tb1.duel.players[tb1.pub.turn ?? tb1.pub.active].user_id;
  clock = s.rot_at + 10;
  s = jsonb((await h.timeout(s)).state);
  assert.equal(s.relevo, 3);
  assert((s.afk[idle] ?? 0) >= 1, "inactivo durante el relevo");
  // 6. tercer relevo: cierra la ronda (puntúa) y abre la 2
  clock = s.rot_at + 10;
  const r3 = await h.timeout(s);
  const k3 = r3.events.map((e) => e.data.kind);
  assert(k3.includes("round_end") && k3.includes("round_start"), "fin de ronda cada 3 relevos");
  s = jsonb(r3.state);
  assert.equal(s.round, 2); assert.equal(s.relevo, 4);
  // 7. con rounds = 2, al sexto relevo termina la partida
  for (let i = 0; i < 3 && !s.over; i++) { clock = s.rot_at + 10; s = jsonb((await h.timeout(s)).state); }
  assert.equal(s.over, true, "tope de rondas con reloj");
  assert.equal(s.rot_at, null);
  assert.equal((await h.view(s, specs[0].user_id)).rot_in, null);

  // 8. compatibilidad: un estado de antes (sin rot_s, rot_at, relevo ni acted) sigue con el relevo clásico
  const oldRules = { win: "rounds", rounds: 3, round_turns: 1, turn_seconds: 60 };
  let old = jsonb((await h.init({ init: false, rules: { ...oldRules, rotate_seconds: 0 }, specs })).state);
  for (const k of ["rot_s", "rot_at", "relevo", "acted"]) delete old[k];
  delete old.rules.rotate_seconds;
  const vo = await h.view(old, specs[0].user_id);
  assert.equal(vo.timed, false); assert.equal(vo.relevo, 1);
  let guard = 0;
  while (old.round === 1) {
    assert(++guard < 30);
    const tb = old.tables.find((x) => x.open && !x.done);
    const u = tb.duel.players[tb.pub.turn ?? tb.pub.active].user_id;
    const r = await h.act(old, u, { type: tb.pub.react ? "react_pass" : "end_turn" });   // cliente antiguo: sin sello
    assert(r.ok, r.error); old = jsonb(r.state);
  }
  assert.equal(old.round, 2); assert.equal(old.relevo, 2, "el relevo sigue a la ronda en el clásico");
  assert.equal(old.rot_s, undefined);
  console.log("relevo por reloj: OK (normas, a mitad de turno, acción tardía, giro por tiempo, sello, inactividad, rondas, fin, estados antiguos)");
}
await clockTests();

const rows = [];
let total = 0;
for (const n of (process.env.SIZES ? process.env.SIZES.split(",").map(Number) : [4, 6, 8, 10, 12])) {
  for (const win of ["team_hp", "rounds", "last_table"]) {
    for (let rep = 0; rep < REPS; rep++) {
      prng = SEED0 * 7919 + n * 131 + rep * 17 + win.length; engRand = prng + 3;
      const opts = {};
      if (rep === 1) opts.afk = [`u${n / 2}`, `u${n}`];               // dos jugadores inactivos
      if (win === "last_table" || win === "team_hp") opts.rounds = rep === 0 ? 12 : 6;
      const { info } = await playMatch(n, win, opts);
      rows.push({ jugadores: n, victoria: win, afk: rep === 1, ...info });
      total++;
      // la misma partida con relevo por reloj (cada 20 s)
      const timedRun = await playMatch(n, win, { ...opts, rotate: 20 });
      rows.push({ jugadores: n, victoria: win + "/reloj", afk: rep === 1, ...timedRun.info });
      total++;
    }
  }
}
console.table(rows.map((r) => ({ jug: r.jugadores, win: r.victoria, afk: r.afk, rondas: r.rounds, acciones: r.actions, timeouts: r.timeouts, rotac: r.rotations, caidas: r.closed, ganador: r.winner, motivo: r.reason, estado_kb: Math.round(r.maxState / 1024), eventos: r.events })));
console.log(`OK: ${total} partidas, ${luaCalls} llamadas a Lua`);
proc.kill();
