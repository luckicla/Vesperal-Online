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
  const rules = { win, rounds: opts.rounds ?? 4, round_turns: opts.round_turns ?? 2, team_hp: opts.team_hp ?? 80, turn_seconds: 60, rotation: opts.rotation ?? "auto" };
  const label = `${nPlayers}j/${win}`;
  const specs = specsFor(nPlayers, win, rules);
  const h = createRelayHandler(deps);
  const afk = new Set(opts.afk ?? []);
  let step = await h.init({ init: false, rules, specs });
  assert(step.ok, `${label}: init falló ${step.error} ${step.message}`);
  let state = jsonb(step.state);
  let matchDeadline = clock + (h.turnSeconds(state) + 20) * 1000;
  const info = { rounds: 1, actions: 0, timeouts: 0, rotations: 0, maxState: 0, closed: 0, events: step.events.length, benched: 0 };
  const rivals = new Map();            // ronda -> pares de rivales (solo mesas abiertas)
  const record = (s) => {
    const pairs = new Set(s.tables.filter((t) => t.open).map((t) => t.duel.players.p.user_id + "|" + t.duel.players.e.user_id));
    rivals.set(s.round, pairs);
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
    const prevRound = state.round;
    state = jsonb(out.state);
    info.events += out.events.length;
    info.maxState = Math.max(info.maxState, JSON.stringify(state).length);
    matchDeadline = clock + h.turnSeconds(state) * 1000;
    checkInvariants(h, state, label + " r" + state.round);
    if (state.round !== prevRound) {
      info.rotations++;
      record(state);
      // con 4 jugadores y 2 mesas abiertas: nadie repite rival
      const prev = rivals.get(prevRound), cur = rivals.get(state.round);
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
  const rules = { win: "team_hp", rounds: 1, round_turns: 1, team_hp: 80, turn_seconds: 60 };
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
  const rules2 = { win: "rounds", rounds: 3, round_turns: 1, turn_seconds: 60 };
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
    }
  }
}
console.table(rows.map((r) => ({ jug: r.jugadores, win: r.victoria, afk: r.afk, rondas: r.rounds, acciones: r.actions, timeouts: r.timeouts, rotac: r.rotations, caidas: r.closed, ganador: r.winner, motivo: r.reason, estado_kb: Math.round(r.maxState / 1024), eventos: r.events })));
console.log(`OK: ${total} partidas, ${luaCalls} llamadas a Lua`);
proc.kill();
