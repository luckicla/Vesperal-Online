// Prueba de extremo a extremo de la Edge Function `tournament` con una base de datos falsa en memoria (fakes/fake_supabase.ts):
// siembra, creación de partidas, resultados, incomparecencias, retiradas, fallos a medias, reparto del bote y jugadores eliminados.
// Ejecutar: node --import ./supabase/tests/fakes/register.mjs --test supabase/tests/tournament_fn.test.ts
// deno-lint-ignore-file no-explicit-any
import { test } from "node:test";
import assert from "node:assert/strict";
import { DB, resetDb, type Row } from "./fakes/fake_supabase.ts";

// ---- entorno de Deno simulado -----------------------------------------------------------------
let handler: ((r: Request) => Promise<Response>) | null = null;
(globalThis as any).Deno = {
  env: { get: (k: string) => (k === "SUPABASE_URL" ? "http://fake" : k === "SB_SECRET_KEY" ? "fake-secret" : undefined) },
  serve: (h: (r: Request) => Promise<Response>) => { handler = h; },
};
await import("../functions/tournament/index.ts");
assert.ok(handler, "la función no registró su manejador");

const uuid = (n: number) => `00000000-0000-4000-8000-${String(n).padStart(12, "0")}`;
const ROOM = uuid(900), TID = uuid(901);
let childSeq = 1000;

async function call(user: string, body: Record<string, unknown>): Promise<any> {
  const res = await handler!(new Request("http://fake/tournament", {
    method: "POST", headers: { Authorization: `Bearer ${user}`, "content-type": "application/json" }, body: JSON.stringify(body),
  }));
  const j = await res.json();
  return { status: res.status, ...j };
}
const advance = (user: string) => call(user, { op: "advance", tournament_id: TID });

interface World { users: string[]; bad: Set<string>; completed: any[]; }

function world(n: number, format: string, o: { bet?: number; best_of?: number; show_seconds?: number; payout?: string; max_forfeits?: number; seeding?: string } = {}): World {
  resetDb();
  const bet = o.bet ?? 10;
  const users = Array.from({ length: n }, (_, i) => uuid(i + 1));
  const w: World = { users, bad: new Set(), completed: [] };
  const T = DB.tables;
  T.rooms = [{ id: ROOM, rules: { best_of: o.best_of ?? 1, format, seeding: o.seeding ?? "rating" }, bet, status: "playing" }];
  T.room_members = users.map((u, i) => ({ room_id: ROOM, user_id: u, seat: i + 1 }));
  T.tournaments = [{ id: TID, room_id: ROOM, format, seeding: o.seeding ?? "rating", round: 0,
                     bracket: { players: users, rounds: [], rev: 0 } }];
  T.tournament_config = [{ room_id: ROOM, title: "t", show_seconds: o.show_seconds ?? 600, max_forfeits: o.max_forfeits ?? 2, payout: o.payout ?? "winner" }];
  T.stats_online = users.map((u, i) => ({ user_id: u, rating: 1000 + ((i * 37) % 11) * 10 }));
  T.wallets = users.map((u) => ({ user_id: u, gold: 1000 - bet }));
  T.escrow = bet > 0 ? users.map((u) => ({ room_id: ROOM, user_id: u, amount: bet })) : [];
  T.matches = []; T.presence = []; T.tournament_checkins = []; T.tournament_out = [];

  DB.rpcs.tournament_match_create = ({ p_a, p_b }) => {
    if (w.bad.has(p_a) || w.bad.has(p_b)) throw new Error("deck_invalid");
    const id = uuid(childSeq++), room = uuid(childSeq++);
    T.rooms.push({ id: room, rules: {}, bet: 0, status: "playing" });
    T.room_members.push({ room_id: room, user_id: p_a, seat: 1 }, { room_id: room, user_id: p_b, seat: 2 });
    T.matches.push({ id, room_id: room, mode: "duel", state: { init: false, players: { p: { user_id: p_a }, e: { user_id: p_b } } }, finished: false });
    return id;
  };
  DB.rpcs._member_spec = ({ p_user }) => { if (w.bad.has(p_user)) throw new Error("deck_invalid"); return {}; };
  DB.rpcs.tournament_match_close = ({ p_match, p_winner, p_reason }) => {
    const m = T.matches.find((x: Row) => x.id === p_match);
    if (!m) throw new Error("match_not_found");
    if (m.finished) return { already: true };
    m.finished = true;
    m.state = { ...m.state, over: true, winner_user: p_winner, result: { reason: p_reason, wins: { p: 0, e: 0 } } };
    return { winner: p_winner };
  };
  DB.rpcs.tournament_set_out = ({ p_room, p_users }) => {
    for (const u of p_users) if (!T.tournament_out.some((r: Row) => r.user_id === u)) T.tournament_out.push({ room_id: p_room, user_id: u });
    return 0;
  };
  DB.rpcs.tournament_complete = ({ p_room, p_users, p_pcts, p_champion }) => {
    const pot = T.escrow.filter((e: Row) => e.room_id === p_room).reduce((s: number, e: Row) => s + e.amount, 0);
    const room = T.rooms.find((r: Row) => r.id === p_room)!;
    const first = room.status !== "finished";
    T.escrow = T.escrow.filter((e: Row) => e.room_id !== p_room);
    const amts = p_pcts.map((p: number) => Math.floor((pot * p) / 100));
    if (amts.length) amts[0] += pot - amts.reduce((s: number, a: number) => s + a, 0);
    p_users.forEach((u: string, i: number) => { T.wallets.find((x: Row) => x.user_id === u)!.gold += amts[i]; });
    room.status = "finished";
    if (first) w.completed.push({ users: p_users, pcts: p_pcts, champion: p_champion, pot });
    return { pot };
  };
  return w;
}

const openKids = () => (DB.tables.matches as Row[]).filter((m) => !m.finished);
function bracketOf(): any { return (DB.tables.tournaments as Row[])[0].bracket; }

// Termina una partida abierta: gana `winner`, con marcador y motivo
function finishKid(kid: Row, winner: string, reason = "normal", bestOf = 1): void {
  const a = kid.state.players.p.user_id;
  const need = (bestOf + 1) >> 1;
  kid.finished = true;
  kid.state = { ...kid.state, over: true, winner_user: winner,
                result: { reason, wins: winner === a ? { p: need, e: need - 1 } : { p: need - 1, e: need } } };
}

function rnd(seed: number): () => number {
  let s = seed >>> 0;
  return () => { s = (s + 0x6d2b79f5) >>> 0; let t = s; t = Math.imul(t ^ (t >>> 15), t | 1); t ^= t + Math.imul(t ^ (t >>> 7), t | 61); return ((t ^ (t >>> 14)) >>> 0) / 4294967296; };
}

// Juega el torneo entero llamando a `advance` desde miembros al azar.
async function playAll(w: World, seed: number, bestOf = 1): Promise<any> {
  const r = rnd(seed);
  let last: any = null;
  for (let step = 0; step < 600; step++) {
    const caller = w.users[Math.floor(r() * w.users.length)];
    last = await advance(caller);
    assert.equal(last.ok, true, JSON.stringify(last));
    if (last.tournament.finished) return last.tournament;
    const kids = openKids();
    // un jugador no puede estar en dos partidas abiertas a la vez
    const seen = new Set<string>();
    for (const k of kids) {
      for (const u of [k.state.players.p.user_id, k.state.players.e.user_id]) {
        assert.ok(!seen.has(u), "jugador en dos partidas abiertas");
        seen.add(u);
      }
    }
    assert.ok(kids.length > 0, "no hay partidas abiertas y el torneo no ha terminado");
    for (const k of kids) {
      const a = k.state.players.p.user_id, b = k.state.players.e.user_id;
      const roll = r();
      if (roll < 0.08) finishKid(k, r() < 0.5 ? a : b, "timeout", bestOf);
      else finishKid(k, r() < 0.5 ? a : b, "normal", bestOf);
    }
  }
  throw new Error("el torneo no termina");
}

const FORMATS = ["single_elim", "double_elim", "round_robin", "swiss", "groups_then_elim"];

test("todos los formatos 4-32: de la siembra al campeón, bote repartido y eliminados liberados", async () => {
  for (const format of FORMATS) {
    for (const n of [4, 5, 8, 9, 13, 16, 23, 32]) {
      const w = world(n, format, { bet: 10, best_of: n % 2 ? 3 : 1 });
      const t = await playAll(w, n * 31 + format.length, n % 2 ? 3 : 1);
      assert.ok(t.champion, `${format} n=${n}`);
      assert.equal(t.bracket.placements.length, n);
      assert.equal((DB.tables.rooms as Row[])[0].status, "finished");
      assert.equal(w.completed.length, 1, `${format} n=${n}: el cierre debe ocurrir una sola vez`);
      assert.equal(w.completed[0].champion, t.champion);
      // el oro se conserva: lo apostado vuelve entero a los ganadores
      const total = (DB.tables.wallets as Row[]).reduce((s, x) => s + x.gold, 0);
      assert.equal(total, n * 1000, `${format} n=${n}: el oro no cuadra`);
      assert.equal((DB.tables.escrow as Row[]).length, 0);
      // todos quedan marcados como fuera al terminar
      assert.equal((DB.tables.tournament_out as Row[]).length, n);
      // pedir avance de nuevo no cambia nada ni paga otra vez
      const again = await advance(w.users[0]);
      assert.equal(again.tournament.finished, true);
      assert.equal(w.completed.length, 1);
      // ningún hijo se quedó abierto
      assert.equal(openKids().length, 0, `${format} n=${n}`);
    }
  }
});

test("podio 60/30/10: el bote se reparte según los puestos", async () => {
  const w = world(8, "single_elim", { bet: 100, payout: "podium", seeding: "rating" });
  const t = await playAll(w, 5);
  const c = w.completed[0];
  assert.equal(c.pot, 800);
  assert.equal(c.pcts.reduce((s: number, x: number) => s + x, 0), 100);
  assert.equal(c.users[0], t.champion);
  assert.equal(c.pcts[0], 60);
});

test("siembra por rating: el primer sembrado es el de más puntuación", async () => {
  const w = world(8, "single_elim", { seeding: "rating" });
  const first = await advance(w.users[0]);
  const seeds: string[] = first.tournament.bracket.seeds;
  const rating = (u: string) => (DB.tables.stats_online as Row[]).find((x) => x.user_id === u)!.rating;
  for (let i = 1; i < seeds.length; i++) assert.ok(rating(seeds[i - 1]) >= rating(seeds[i]));
  assert.equal(first.tournament.round, 1);
  assert.equal(openKids().length, 4);
});

test("sin ser miembro no se puede avanzar y los ids se validan", async () => {
  const w = world(4, "single_elim");
  assert.equal((await advance(uuid(777))).error, "not_member");
  assert.equal((await call(w.users[0], { op: "advance", tournament_id: "x" })).error, "invalid_tournament_id");
  assert.equal((await call(w.users[0], { op: "nada" })).error, "invalid_op");
  const res = await handler!(new Request("http://fake/t", { method: "POST", body: "{}" }));
  assert.equal(res.status, 401);
});

test("reserva: un avance en curso no lo repite otro", async () => {
  const w = world(4, "single_elim");
  (DB.tables.tournaments as Row[])[0].bracket.advancing_at = new Date().toISOString();
  const r = await advance(w.users[1]);
  assert.equal(r.ok, true);
  assert.equal(openKids().length, 0);
  assert.equal(r.tournament.bracket.rounds.length, 0);
});

test("reserva vencida: se retoma", async () => {
  const w = world(4, "single_elim");
  (DB.tables.tournaments as Row[])[0].bracket.advancing_at = new Date(Date.now() - 60_000).toISOString();
  const r = await advance(w.users[1]);
  assert.equal(openKids().length, 2);
  assert.equal(r.tournament.bracket.advancing_at, null);
});

test("no presentado: pierde quien no entró; si no entra ninguno, pasa el mejor sembrado", async () => {
  const w = world(4, "single_elim", { show_seconds: 60 });
  const first = await advance(w.users[0]);
  const ms = first.tournament.bracket.rounds[0].matches;
  assert.equal(openKids().length, 2);
  // se vence el plazo de las dos partidas
  const br = bracketOf();
  for (const m of br.rounds[0].matches) m.show_by = new Date(Date.now() - 1000).toISOString();
  // en la primera entra solo `b`; en la segunda no entra nadie
  (DB.tables.tournament_checkins as Row[]).push({ match_id: ms[0].match_id, user_id: ms[0].b });
  const r = await advance(w.users[0]);
  const done = r.tournament.bracket.rounds[0].matches;
  assert.equal(done[0].status, "done");
  assert.equal(done[0].winner, ms[0].b);
  assert.equal(done[0].reason, "no_show");
  assert.equal(done[1].reason, "both_absent");
  assert.equal(done[1].winner, r.tournament.bracket.seeds.find((s: string) => s === ms[1].a || s === ms[1].b));
  assert.equal(r.tournament.bracket.forfeits[ms[0].a], 1);
  // las partidas hijas se cerraron
  assert.equal(openKids().filter((k) => k.id === ms[0].match_id || k.id === ms[1].match_id).length, 0);
  // la siguiente ronda ya está creada
  assert.equal(r.tournament.bracket.rounds[1].matches[0].status, "playing");
});

test("presentarse por presencia también cuenta", async () => {
  const w = world(4, "single_elim", { show_seconds: 60 });
  const first = await advance(w.users[0]);
  const m = first.tournament.bracket.rounds[0].matches[0];
  const kid = (DB.tables.matches as Row[]).find((x) => x.id === m.match_id)!;
  bracketOf().rounds[0].matches.forEach((x: any) => { x.show_by = new Date(Date.now() - 1000).toISOString(); });
  (DB.tables.presence as Row[]).push({ user_id: m.a, room_id: kid.room_id, where: "match", updated_at: new Date().toISOString() });
  (DB.tables.presence as Row[]).push({ user_id: m.b, room_id: kid.room_id, where: "match", updated_at: new Date(Date.now() - 3600_000).toISOString() });   // latido viejo
  const r = await advance(w.users[0]);
  const x = r.tournament.bracket.rounds[0].matches[0];
  assert.equal(x.winner, m.a);
  assert.equal(x.reason, "no_show");
});

test("dos faltas dejan fuera al jugador en una liguilla y se resuelven solas sus partidas", async () => {
  const w = world(4, "round_robin", { show_seconds: 60, max_forfeits: 2 });
  let t = (await advance(w.users[0])).tournament;
  const victim = t.bracket.seeds[3];
  let guard = 0;
  while (!t.finished && guard++ < 50) {
    const br = bracketOf();
    // el plazo vence y el `victim` nunca aparece; los demás entran en sus partidas
    for (const r of br.rounds) for (const m of r.matches) if (m.status === "playing") {
      m.show_by = new Date(Date.now() - 1000).toISOString();
      for (const u of [m.a, m.b]) if (u !== victim && !(DB.tables.tournament_checkins as Row[]).some((c) => c.match_id === m.match_id && c.user_id === u)) {
        (DB.tables.tournament_checkins as Row[]).push({ match_id: m.match_id, user_id: u });
      }
    }
    t = (await advance(w.users[0])).tournament;
    // los presentes juegan: termina cada partida abierta
    for (const k of openKids()) {
      if (k.state.players.p.user_id !== victim && k.state.players.e.user_id !== victim) finishKid(k, k.state.players.p.user_id);
    }
    if (t.bracket.dropped?.includes(victim)) break;
  }
  assert.ok(t.bracket.dropped.includes(victim), "el jugador ausente debe quedar fuera " + JSON.stringify([t.bracket.forfeits, guard, t.finished, t.bracket.rounds.map((r: any) => r.matches.map((m: any) => m.status + ":" + (m.reason ?? "")))]));
  assert.ok((DB.tables.tournament_out as Row[]).some((o) => o.user_id === victim));
  // sigue hasta el final sin él
  t = await playAll(w, 3);
  assert.ok(t.champion);
  const mine = t.bracket.rounds.flatMap((r: any) => r.matches).filter((m: any) => m.a === victim || m.b === victim);
  assert.ok(mine.every((m: any) => m.winner !== victim));
});

test("retirada: pierde la partida en juego y las siguientes; el torneo sigue", async () => {
  const w = world(8, "double_elim");
  const t0 = (await advance(w.users[0])).tournament;
  const quitter = t0.bracket.rounds[0].matches.find((m: any) => m.status === "playing").a;
  const r = await call(quitter, { op: "withdraw", tournament_id: TID });
  assert.equal(r.ok, true);
  assert.ok(r.tournament.bracket.dropped.includes(quitter));
  const mine = r.tournament.bracket.rounds[0].matches.find((m: any) => m.a === quitter || m.b === quitter);
  assert.equal(mine.reason, "withdrawn");
  assert.notEqual(mine.winner, quitter);
  assert.ok((DB.tables.tournament_out as Row[]).some((o) => o.user_id === quitter));
  const t = await playAll(w, 9);
  assert.ok(t.champion && t.champion !== quitter);
  assert.equal((DB.tables.wallets as Row[]).reduce((s, x) => s + x.gold, 0), 8 * 1000);
});

test("fallo a medias: lo creado se conserva y no se duplica al reintentar", async () => {
  const w = world(8, "single_elim");
  let created = 0;
  DB.failRpc = (fn) => (fn === "tournament_match_create" && ++created === 3 ? "boom" : null);
  const bad = await advance(w.users[0]);
  assert.equal(bad.ok, false);
  assert.equal(bad.status, 500);
  assert.equal(openKids().length, 2);                          // las dos primeras quedaron creadas
  const br = bracketOf();
  assert.equal(br.advancing_at, null);
  assert.equal(br.rounds[0].matches.filter((m: any) => m.status === "playing").length, 2);
  DB.failRpc = null;
  const ok = await advance(w.users[2]);
  assert.equal(ok.ok, true);
  assert.equal(openKids().length, 4);                          // las 4 de la primera ronda, sin repetir ninguna
  const ids = new Set(ok.tournament.bracket.rounds[0].matches.map((m: any) => m.match_id));
  assert.equal(ids.size, 4);
});

test("mazo no válido al emparejar: pierde por incomparecencia quien lo tenga", async () => {
  const w = world(4, "single_elim");
  const seeded = (await advance(w.users[0])).tournament;           // crea las dos partidas
  // vuelve a empezar con un jugador con mazo roto
  const w2 = world(4, "single_elim");
  w2.bad.add(w2.users[1]);
  const r = await advance(w2.users[0]);
  assert.equal(r.ok, true);
  const all = r.tournament.bracket.rounds.flatMap((x: any) => x.matches);
  const mine = all.find((m: any) => (m.a === w2.users[1] || m.b === w2.users[1]) && m.a && m.b);
  assert.equal(mine.reason, "no_show");
  assert.notEqual(mine.winner, w2.users[1]);
  assert.equal(r.tournament.bracket.forfeits[w2.users[1]], 1);
  void seeded;
});

test("partida cerrada por mantenimiento sin ganador: faltas para los dos", async () => {
  const w = world(4, "single_elim");
  const first = await advance(w.users[0]);
  const m = first.tournament.bracket.rounds[0].matches[0];
  const kid = (DB.tables.matches as Row[]).find((x) => x.id === m.match_id)!;
  kid.finished = true;                                          // cerrada sin `winner_user`
  const r = await advance(w.users[0]);
  const x = r.tournament.bracket.rounds[0].matches[0];
  assert.equal(x.reason, "both_absent");
  assert.equal(r.tournament.bracket.forfeits[m.a], 1);
  assert.equal(r.tournament.bracket.forfeits[m.b], 1);
});

test("marcador de la serie y motivo se guardan", async () => {
  const w = world(4, "round_robin", { best_of: 3 });
  const first = await advance(w.users[0]);
  const m = first.tournament.bracket.rounds[0].matches[0];
  const kid = (DB.tables.matches as Row[]).find((x) => x.id === m.match_id)!;
  finishKid(kid, m.a, "normal", 3);
  const r = await advance(w.users[0]);
  const x = r.tournament.bracket.rounds[0].matches[0];
  assert.equal(x.winner, m.a);
  assert.deepEqual(x.score, { a: 2, b: 1 });
  const row = r.tournament.bracket.tables.league.find((t: any) => t.user_id === m.a);
  assert.equal(row.wins, 1);
  assert.equal(row.gw, 2);
});

test("la config llega en la vista", async () => {
  const w = world(4, "swiss", { show_seconds: 123, payout: "podium" });
  const r = await advance(w.users[0]);
  assert.equal(r.tournament.config.show_seconds, 123);
  assert.equal(r.tournament.config.payout, "podium");
  assert.equal(r.tournament.bracket.opts.show_seconds, 123);
});
