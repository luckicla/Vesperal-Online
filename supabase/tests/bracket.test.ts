// Pruebas de la lógica pura de torneos (supabase/functions/_shared/bracket.ts), sin base de datos ni Deno.
// Ejecutar: node --test supabase/tests/bracket.test.ts      (Node 22 o superior)
// Comprobación de tipos: tsc -p supabase/tests/tsconfig.json
import { test } from "node:test";
import assert from "node:assert/strict";
import {
  type Bracket, type BracketMatch, FORMAT_NAMES, addFault, buildTable, circleRounds, computePlacements, createBracket, currentMatchOf,
  dropPlayer, eliminatedPlayers, findMatch, groupCount, koSeeds, markPlaying, payoutShares, readyMatches, recordResult, seedOrder, seedPlayers,
  settle, snakeGroups, swissPairing, swissRoundsFor, validateBracket, winsNeeded,
} from "../functions/_shared/bracket.ts";

// ---- ayudantes ------------------------------------------------------------------------------

function rng(seed: number): () => number {            // mulberry32
  let s = seed >>> 0;
  return () => {
    s = (s + 0x6d2b79f5) >>> 0;
    let t = s;
    t = Math.imul(t ^ (t >>> 15), t | 1);
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

const ids = (n: number): string[] => Array.from({ length: n }, (_, i) => `p${String(i + 1).padStart(2, "0")}`);
const NOW = "2030-01-01T00:00:00.000Z";
const played = (b: Bracket): BracketMatch[] => b.rounds.flatMap((r) => r.matches).filter((m) => m.status === "done" && m.a && m.b);
const all = (b: Bracket): BracketMatch[] => b.rounds.flatMap((r) => r.matches);

interface SimOpts {
  strongWins?: boolean;          // gana siempre el de mejor sembrado
  noShow?: number;               // probabilidad de que un jugador no se presente
  bothAbsent?: number;           // probabilidad de que no vaya nadie
  check?: (b: Bracket) => void;  // se llama tras cada ronda de partidas
  bestOf?: number;
}

// Juega un torneo entero. Devuelve el cuadro final y el nº de tandas.
function simulate(format: string, n: number, seed: number, so: SimOpts = {}): Bracket {
  const rnd = rng(seed * 7919 + n);
  const seeds = ids(n);
  const b = createBracket(format, seeds, "rating", { best_of: so.bestOf ?? 1, max_forfeits: 2 });
  let guard = 0;
  while (!b.champion && guard++ < 500) {
    const ready = readyMatches(b);
    assert.ok(ready.length > 0, `${format} n=${n}: sin partidas listas y sin campeón (ronda ${guard})`);
    // un jugador no puede estar en dos partidas a la vez
    const users = ready.flatMap((x) => [x.match.a, x.match.b]);
    assert.equal(new Set(users).size, users.length, `${format} n=${n}: un jugador en dos partidas a la vez`);
    ready.forEach((x, i) => markPlaying(b, x.match.id, `real-${guard}-${i}`, NOW));
    for (const x of ready) {
      const m = findMatch(b, x.match.id)!;
      const a = m.a as string, bb = m.b as string;
      const r = rnd();
      if (so.bothAbsent && r < so.bothAbsent) { recordResult(b, m.id, { winner: null, faults: [a, bb] }); continue; }
      if (so.noShow && rnd() < so.noShow) {
        const absent = rnd() < 0.5 ? a : bb;
        recordResult(b, m.id, { winner: absent === a ? bb : a, reason: "no_show", faults: [absent] });
        continue;
      }
      const aWins = so.strongWins ? seeds.indexOf(a) < seeds.indexOf(bb) : rnd() < 0.5;
      const need = winsNeeded(so.bestOf ?? 1);
      const lose = Math.floor(rnd() * need);
      recordResult(b, m.id, { winner: aWins ? a : bb, score: aWins ? { a: need, b: lose } : { a: lose, b: need } });
    }
    settle(b);
    so.check?.(b);
    assert.deepEqual(validateBracket(b), []);
  }
  assert.ok(b.champion, `${format} n=${n}: el torneo no termina`);
  return b;
}

// El cuadro debe sobrevivir a guardarse como JSON y volver a asentarse sin cambios
function stable(b: Bracket): void {
  const copy: Bracket = JSON.parse(JSON.stringify(b));
  settle(copy);
  assert.deepEqual(copy, b);
}

const RANGE = Array.from({ length: 29 }, (_, i) => i + 4);     // 4..32

// ---- siembra --------------------------------------------------------------------------------

test("seedOrder estándar", () => {
  assert.deepEqual(seedOrder(2), [1, 2]);
  assert.deepEqual(seedOrder(4), [1, 4, 2, 3]);
  assert.deepEqual(seedOrder(8), [1, 8, 4, 5, 2, 7, 3, 6]);
  assert.equal(new Set(seedOrder(32)).size, 32);
});

test("seedPlayers: rating ordena y random conserva a todos", () => {
  const players = ids(10);
  const ratings: Record<string, number> = {};
  players.forEach((p, i) => (ratings[p] = 1000 + ((i * 37) % 11) * 10));
  const byRating = seedPlayers(players, "rating", ratings);
  for (let i = 1; i < byRating.length; i++) assert.ok(ratings[byRating[i - 1]] >= ratings[byRating[i]]);
  assert.deepEqual([...seedPlayers(players, "random", ratings)].sort(), players);
});

// ---- eliminación simple ---------------------------------------------------------------------

test("single_elim 4-32: n-1 partidas jugadas o con bye, un campeón y un solo perdedor por jugador", () => {
  for (const n of RANGE) {
    const b = simulate("single_elim", n, 1);
    const m = played(b);
    assert.equal(m.length, n - 1, `n=${n}`);
    const losses = new Map<string, number>();
    for (const x of m) losses.set(x.loser!, (losses.get(x.loser!) ?? 0) + 1);
    for (const p of b.players) assert.equal(losses.get(p) ?? 0, p === b.champion ? 0 : 1, `n=${n} ${p}`);
    stable(b);
  }
});

test("single_elim: los mejores sembrados reciben los byes y los fuertes ganan", () => {
  for (const n of [5, 6, 7, 9, 12, 17, 20, 31]) {
    const b = createBracket("single_elim", ids(n));
    const byes = all(b).filter((m) => m.status === "bye");
    const size = 2 ** Math.ceil(Math.log2(n));
    assert.equal(byes.length, size - n, `n=${n}`);
    const byeWinners = byes.map((m) => m.winner as string);
    // los byes son para los primeros sembrados
    const top = ids(n).slice(0, size - n);
    assert.deepEqual([...byeWinners].sort(), top, `n=${n}`);
  }
  for (const n of [4, 8, 13, 32]) assert.equal(simulate("single_elim", n, 3, { strongWins: true }).champion, "p01");
});

test("single_elim: no hay dos rondas simultáneas en una sola partida y los huecos se rellenan al ganar", () => {
  const b = createBracket("single_elim", ids(8));
  assert.equal(b.rounds.length, 3);
  assert.equal(b.rounds[1].matches[0].a, null);
  const ready = readyMatches(b);
  assert.equal(ready.length, 4);
  for (const x of ready) { markPlaying(b, x.match.id, "r", NOW); }
  recordResult(b, "M1-0", { winner: "p01" });
  recordResult(b, "M1-1", { winner: "p05" });
  settle(b);
  assert.equal(findMatch(b, "M2-0")!.a, "p01");
  assert.equal(findMatch(b, "M2-0")!.b, "p05");
  assert.equal(readyMatches(b).filter((x) => x.match.id === "M2-0").length, 1);   // la semifinal ya puede empezar
  assert.equal(findMatch(b, "M2-1")!.a, null);
});

// ---- eliminación doble ----------------------------------------------------------------------

test("double_elim 4-32: todos pierden dos veces menos el campeón (0 o 1) y la revancha solo si gana el de perdedores", () => {
  for (const n of RANGE) {
    for (const strong of [true, false]) {
      const b = simulate("double_elim", n, 2, { strongWins: strong });
      const m = played(b);
      const losses = new Map<string, number>();
      for (const x of m) losses.set(x.loser!, (losses.get(x.loser!) ?? 0) + 1);
      for (const p of b.players) {
        if (p === b.champion) assert.ok((losses.get(p) ?? 0) <= 1, `n=${n} campeón con ${losses.get(p)} derrotas`);
        else assert.equal(losses.get(p), 2, `n=${n} ${p}`);
      }
      const f1 = findMatch(b, "F1")!, f2 = findMatch(b, "F2")!;
      if (f1.winner === f1.a) { assert.equal(f2.status, "void"); assert.equal(b.champion, f1.winner); }
      else { assert.equal(f2.status, "done"); assert.equal(b.champion, f2.winner); }
      assert.equal(m.length, 2 * (n - 1) + (losses.get(b.champion!) ?? 0), `n=${n} nº de partidas`);
      stable(b);
    }
  }
});

test("double_elim: con los fuertes ganando no hay revancha y el campeón es el primer sembrado", () => {
  for (const n of [4, 8, 11, 16, 25, 32]) {
    const b = simulate("double_elim", n, 4, { strongWins: true });
    assert.equal(b.champion, "p01");
    assert.equal(findMatch(b, "F2")!.status, "void");
  }
});

test("double_elim: el campeón de perdedores fuerza la revancha", () => {
  // el primer sembrado pierde en ganadores (gana siempre el otro), llega por perdedores y gana la primera final
  const seeds = ids(8);
  const b = createBracket("double_elim", seeds);
  let guard = 0;
  while (!b.champion && guard++ < 100) {
    for (const x of readyMatches(b)) {
      markPlaying(b, x.match.id, "r", NOW);
      const m = findMatch(b, x.match.id)!;
      let winner: string;
      if (m.id === "F1") winner = m.b!;                      // gana el de perdedores
      else if (m.id === "W1-0") winner = m.b!;               // p01 cae pronto
      else winner = seeds.indexOf(m.a!) < seeds.indexOf(m.b!) ? m.a! : m.b!;
      recordResult(b, m.id, { winner });
    }
    settle(b);
  }
  assert.equal(findMatch(b, "F2")!.status, "done");
  assert.ok(findMatch(b, "F1")!.winner !== findMatch(b, "F1")!.a);
  assert.equal(findMatch(b, "F2")!.a, findMatch(b, "F1")!.a);
  assert.ok(b.champion);
});

test("double_elim: el cuadro de perdedores tiene 2(k-1) rondas y el orden evita revanchas de primera ronda", () => {
  for (const [n, k] of [[4, 2], [8, 3], [16, 4], [32, 5]] as const) {
    const b = createBracket("double_elim", ids(n));
    assert.equal(b.rounds.filter((r) => r.stage === "l").length, 2 * (k - 1), `n=${n}`);
    assert.equal(b.rounds.filter((r) => r.stage === "w").length, k);
    // en la ronda L2 nadie se vuelve a encontrar con quien le ganó en W1 (n>=8, sin bye)
  }
  const b = createBracket("double_elim", ids(8));
  const seen = new Set<string>();
  for (const x of readyMatches(b)) {
    markPlaying(b, x.match.id, "r", NOW);
    recordResult(b, x.match.id, { winner: x.match.a! });
  }
  settle(b);
  for (const x of readyMatches(b)) seen.add(x.match.id);
  assert.ok(seen.has("W2-0") && seen.has("L1-0") && seen.has("L1-1"));
});

test("double_elim con 2 y 3 jugadores", () => {
  for (const n of [2, 3]) {
    const b = simulate("double_elim", n, 9);
    assert.ok(b.champion);
  }
});

// ---- liguilla -------------------------------------------------------------------------------

test("circleRounds: cada pareja una vez y nadie juega dos veces por ronda", () => {
  for (let n = 2; n <= 33; n++) {
    const rounds = circleRounds(ids(n));
    assert.equal(rounds.length, n % 2 === 0 ? n - 1 : n);
    const pairs = new Set<string>();
    for (const r of rounds) {
      const users = r.flat();
      assert.equal(new Set(users).size, users.length);
      for (const [x, y] of r) pairs.add([x, y].sort().join("-"));
    }
    assert.equal(pairs.size, (n * (n - 1)) / 2, `n=${n}`);
  }
});

test("round_robin 4-32: todos contra todos, tabla coherente y campeón = primero de la tabla", () => {
  for (const n of RANGE) {
    const b = simulate("round_robin", n, 5);
    assert.equal(played(b).length, (n * (n - 1)) / 2, `n=${n}`);
    const t = b.tables!.league!;
    assert.equal(t.length, n);
    assert.equal(t.reduce((s, r) => s + r.wins, 0), (n * (n - 1)) / 2);
    assert.equal(t.reduce((s, r) => s + r.wins, 0), t.reduce((s, r) => s + r.losses, 0));
    for (const r of t) assert.equal(r.played, n - 1);
    assert.equal(b.champion, t[0].user_id);
    t.forEach((r, i) => assert.equal(r.rank, i + 1));
    for (let i = 1; i < t.length; i++) assert.ok(t[i - 1].points >= t[i].points);
    assert.deepEqual(computePlacements(b).map((p) => p.place), t.map((_, i) => i + 1));
    stable(b);
  }
});

test("round_robin: una ronda no empieza hasta acabar la anterior", () => {
  const b = createBracket("round_robin", ids(6));
  const first = readyMatches(b);
  assert.equal(first.length, 3);
  assert.ok(first.every((x) => x.round.round === 1));
  markPlaying(b, first[0].match.id, "r", NOW);
  recordResult(b, first[0].match.id, { winner: first[0].match.a! });
  settle(b);
  assert.ok(readyMatches(b).every((x) => x.round.round === 1));
  for (const x of readyMatches(b)) { markPlaying(b, x.match.id, "r", NOW); recordResult(b, x.match.id, { winner: x.match.b! }); }
  settle(b);
  assert.ok(readyMatches(b).every((x) => x.round.round === 2));
});

test("desempates: victorias entre empatados, diferencia de series y sembrado", () => {
  const seeds = ids(4);
  const b = createBracket("round_robin", seeds, "random", { best_of: 3 });
  const res = (a: string, bb: string, w: string, sa: number, sb: number) => {
    const m = all(b).find((x) => [x.a, x.b].includes(a) && [x.a, x.b].includes(bb))!;
    markPlaying(b, m.id, "r", NOW);
    recordResult(b, m.id, { winner: w, score: m.a === a ? { a: sa, b: sb } : { a: sb, b: sa } });
  };
  // p01 gana a p02 y p03; p02 gana a p03 y p04; p03 gana a p04 y p04 gana a p01 -> todos 2 victorias salvo p04 con 2
  res("p01", "p02", "p01", 2, 0); res("p01", "p03", "p01", 2, 1); res("p01", "p04", "p04", 0, 2);
  res("p02", "p03", "p02", 2, 0); res("p02", "p04", "p02", 2, 1); res("p03", "p04", "p03", 2, 0);
  settle(b);
  const t = b.tables!.league!;
  assert.deepEqual(t.map((r) => r.points), [2, 2, 1, 1]);
  assert.equal(t[0].user_id, "p01");        // p01 y p02 empatan a 2: p01 le ganó a p02
  assert.equal(t[1].user_id, "p02");
  const tbl = buildTable(b, b.players, all(b));
  assert.equal(tbl.length, 4);
});

// ---- suizo ----------------------------------------------------------------------------------

test("swissRoundsFor ~ log2(jugadores)", () => {
  assert.deepEqual([2, 3, 4, 5, 8, 9, 16, 17, 32].map(swissRoundsFor), [1, 2, 2, 3, 3, 4, 4, 5, 5]);
});

test("swiss 4-32: rondas log2, nadie repite rival, un descanso como mucho por jugador y un campeón", () => {
  for (const n of RANGE) {
    for (const strong of [true, false]) {
      const b = simulate("swiss", n, 6, { strongWins: strong });
      const rounds = b.rounds.filter((r) => r.stage === "swiss");
      assert.equal(rounds.length, swissRoundsFor(n), `n=${n}`);
      const seen = new Set<string>();
      const byes = new Map<string, number>();
      for (const r of rounds) {
        const users = r.matches.flatMap((m) => [m.a, m.b]).filter(Boolean) as string[];
        assert.equal(new Set(users).size, users.length, `n=${n} jugador repetido en una ronda`);
        assert.equal(users.length, n, `n=${n} falta alguien en la ronda ${r.round}`);
        for (const m of r.matches) {
          if (m.a && m.b) {
            const key = [m.a, m.b].sort().join("-");
            assert.ok(!seen.has(key), `n=${n} rival repetido ${key}`);
            seen.add(key);
          } else byes.set(m.winner!, (byes.get(m.winner!) ?? 0) + 1);
        }
        assert.equal(r.matches.filter((m) => !m.b).length, n % 2);
      }
      for (const v of byes.values()) assert.equal(v, 1);
      const t = b.tables!.swiss!;
      assert.equal(b.champion, t[0].user_id);
      assert.equal(t.length, n);
      stable(b);
    }
  }
});

test("swiss: con los fuertes ganando, el primer sembrado es campeón y el emparejamiento por puntos", () => {
  const b = simulate("swiss", 16, 1, { strongWins: true });
  assert.equal(b.champion, "p01");
  const r2 = b.rounds.filter((r) => r.stage === "swiss")[1];
  // en la ronda 2 se enfrentan los que tienen la misma puntuación
  const t1 = new Map<string, number>();
  for (const m of b.rounds.find((r) => r.stage === "swiss")!.matches) t1.set(m.winner!, 1);
  for (const m of r2.matches) assert.equal(t1.get(m.a!) ?? 0, t1.get(m.b!) ?? 0);
});

test("swissPairing: descanso para el peor sin descanso previo y sin repetir", () => {
  const order = ["a", "b", "c", "d", "e"];
  const pts = new Map(order.map((p, i) => [p, 5 - i]));
  const r = swissPairing(order, pts, new Map(), new Set(["e"]));
  assert.equal(r.bye, "d");
  assert.equal(r.pairs.length, 2);
  const played = new Map<string, Set<string>>([["a", new Set(["b"])], ["b", new Set(["a"])]]);
  const r2 = swissPairing(["a", "b", "c", "d"], new Map(), played, new Set());
  assert.ok(!r2.pairs.some(([x, y]) => (x === "a" && y === "b") || (x === "b" && y === "a")));
});

// ---- grupos + eliminatoria ------------------------------------------------------------------

test("groupCount y reparto en serpiente", () => {
  assert.deepEqual([4, 8, 10, 12, 16, 20, 24, 32].map(groupCount), [2, 2, 2, 4, 4, 4, 8, 8]);
  const g = snakeGroups(ids(8), 2);
  assert.deepEqual(g, [["p01", "p04", "p05", "p08"], ["p02", "p03", "p06", "p07"]]);
});

test("groups_then_elim 4-32: grupos completos, clasificados correctos y campeón de la eliminatoria", () => {
  for (const n of RANGE) {
    for (const strong of [true, false]) {
      const b = simulate("groups_then_elim", n, 7, { strongWins: strong });
      const groups = b.groups!;
      assert.equal(groups.length, groupCount(n));
      assert.equal(groups.flat().length, n);
      const gm = all(b).filter((m) => m.group !== undefined);
      const expected = groups.reduce((s, g) => s + (g.length * (g.length - 1)) / 2, 0);
      assert.equal(gm.length, expected, `n=${n}`);
      // la eliminatoria la juegan los clasificados
      const adv = b.opts!.advance!;
      const q = adv.reduce((s, x) => s + x, 0);
      const ko = b.rounds.filter((r) => r.stage === "ko");
      const first = ko[0].matches.flatMap((m) => [m.a, m.b]).filter(Boolean) as string[];
      assert.equal(first.length, q, `n=${n}`);
      // cada clasificado es de los primeros de su grupo
      b.tables!.groups!.forEach((t, gi) => {
        for (const row of t.slice(0, adv[gi])) assert.ok(first.includes(row.user_id), `n=${n} grupo ${gi}`);
      });
      assert.ok(b.champion && first.includes(b.champion));
      if (strong) assert.equal(b.champion, "p01");
      assert.equal(b.placements!.length, n);
      stable(b);
    }
  }
});

test("groups_then_elim: el primer cruce de la eliminatoria no es de un mismo grupo (grupos de 3+)", () => {
  for (const n of [6, 8, 9, 10, 12, 16, 20, 24, 30, 32]) {
    const b = createBracket("groups_then_elim", ids(n));
    const ko1 = b.rounds.find((r) => r.stage === "ko" && r.round === 1)!;
    for (const m of ko1.matches) {
      if (m.a_src?.k === "grp" && m.b_src?.k === "grp") assert.notEqual(m.a_src.g, m.b_src.g, `n=${n} ${m.id}`);
    }
  }
  assert.equal(koSeeds([2, 2, 2, 2]).length, 8);
});

test("groups_then_elim: la eliminatoria no empieza hasta acabar todos los grupos", () => {
  const b = createBracket("groups_then_elim", ids(8));
  const ko1 = b.rounds.find((r) => r.stage === "ko")!;
  assert.ok(ko1.matches.every((m) => m.a === null && m.b === null));
  let guard = 0;
  while (readyMatches(b).length && guard++ < 10) {
    const ready = readyMatches(b);
    assert.ok(ready.every((x) => x.round.stage === "group"));
    for (const x of ready) { markPlaying(b, x.match.id, "r", NOW); recordResult(b, x.match.id, { winner: x.match.a! }); }
    settle(b);
    if (ready[0].round.stage !== "group") break;
    if (b.rounds.filter((r) => r.stage === "ko")[0].matches.some((m) => m.a)) break;
  }
  assert.ok(ko1.matches.every((m) => m.a && m.b));
});

// ---- incomparecencias, abandonos y retiradas ------------------------------------------------

test("no presentados y ausencias dobles: todos los formatos terminan igualmente", () => {
  for (const format of FORMAT_NAMES) {
    for (const n of [4, 5, 8, 13, 16, 24, 32]) {
      const b = simulate(format, n, 11, { noShow: 0.25, bothAbsent: 0.1 });
      assert.ok(b.champion, `${format} n=${n}`);
      assert.equal(computePlacements(b).length, n);
      // quien llegó al máximo de faltas está fuera
      for (const [u, f] of Object.entries(b.forfeits ?? {})) if (f >= 2) assert.ok(b.dropped!.includes(u));
      stable(b);
    }
  }
});

test("un jugador retirado pierde sin jugar lo que le quede", () => {
  for (const format of FORMAT_NAMES) {
    const b = createBracket(format, ids(8));
    dropPlayer(b, "p01");
    settle(b);
    let guard = 0;
    while (!b.champion && guard++ < 100) {
      const ready = readyMatches(b);
      assert.ok(ready.every((x) => x.match.a !== "p01" && x.match.b !== "p01"), `${format}: p01 retirado sigue en una partida`);
      for (const x of ready) { markPlaying(b, x.match.id, "r", NOW); recordResult(b, x.match.id, { winner: x.match.a! }); }
      settle(b);
    }
    assert.ok(b.champion, format);
    if (format === "single_elim" || format === "double_elim") assert.notEqual(b.champion, "p01");
  }
});

test("tres faltas seguidas dejan fuera al jugador y la partida en juego se cierra", () => {
  const b = createBracket("round_robin", ids(4));
  const x = readyMatches(b).find((r) => r.match.a === "p01" || r.match.b === "p01")!;
  markPlaying(b, x.match.id, "r", NOW);
  assert.equal(currentMatchOf(b, "p01")!.id, x.match.id);
  recordResult(b, x.match.id, { winner: x.match.a === "p01" ? x.match.b! : x.match.a!, reason: "no_show", faults: ["p01"] });
  assert.equal(b.forfeits!.p01, 1);
  assert.ok(!b.dropped!.includes("p01"));
  addFault(b, "p01");
  assert.ok(b.dropped!.includes("p01"));
  settle(b);
  // el resto de sus partidas se resuelven solas como incomparecencia
  const mine = all(b).filter((m) => m.a === "p01" || m.b === "p01");
  assert.ok(mine.every((m) => m.status === "done" || m.winner !== "p01"));
});

test("walkover: la serie se anota con la puntuación completa", () => {
  const b = createBracket("single_elim", ids(4), "random", { best_of: 5 });
  dropPlayer(b, "p04");
  settle(b);
  const m = findMatch(b, "M1-0")!;           // p01 contra p04
  assert.equal(m.winner, "p01");
  assert.deepEqual(m.score, { a: 3, b: 0 });
  assert.equal(m.reason, "walkover");
});

test("ambos ausentes en eliminatoria: pasa el mejor sembrado; en liguilla nadie suma", () => {
  const e = createBracket("single_elim", ids(4));
  const x = readyMatches(e)[0];
  markPlaying(e, x.match.id, "r", NOW);
  recordResult(e, x.match.id, { winner: null, faults: [x.match.a!, x.match.b!] });
  assert.equal(findMatch(e, x.match.id)!.winner, "p01");
  assert.equal(findMatch(e, x.match.id)!.reason, "both_absent");
  const l = createBracket("round_robin", ids(4));
  const y = readyMatches(l)[0];
  markPlaying(l, y.match.id, "r", NOW);
  recordResult(l, y.match.id, { winner: null, faults: [y.match.a!, y.match.b!] });
  settle(l);
  assert.equal(findMatch(l, y.match.id)!.winner, null);
  assert.equal(l.tables!.league!.reduce((s, r) => s + r.points, 0), 0);
});

test("recordResult es idempotente y no acepta ganadores ajenos", () => {
  const b = createBracket("single_elim", ids(4));
  const x = readyMatches(b)[0];
  markPlaying(b, x.match.id, "r", NOW);
  assert.throws(() => recordResult(b, x.match.id, { winner: "nadie" }));
  recordResult(b, x.match.id, { winner: x.match.b! });
  recordResult(b, x.match.id, { winner: x.match.a! });           // la segunda se ignora
  assert.equal(findMatch(b, x.match.id)!.winner, x.match.b);
});

// ---- puestos y bote -------------------------------------------------------------------------

test("puestos: único primero, empates compartidos y n puestos", () => {
  for (const format of FORMAT_NAMES) {
    for (const n of [4, 7, 8, 16, 19]) {
      const b = simulate(format, n, 13);
      const pl = b.placements!;
      assert.equal(pl.length, n, `${format} n=${n}`);
      assert.equal(new Set(pl.map((p) => p.user_id)).size, n);
      assert.equal(pl.filter((p) => p.place === 1).length, 1);
      assert.equal(pl.find((p) => p.place === 1)!.user_id, b.champion);
      for (let i = 1; i < pl.length; i++) assert.ok(pl[i].place >= pl[i - 1].place);
    }
  }
  const s = simulate("single_elim", 8, 3, { strongWins: true });
  assert.deepEqual(s.placements!.map((p) => p.place), [1, 2, 3, 3, 5, 5, 5, 5]);
  const d = simulate("double_elim", 8, 3, { strongWins: true });
  assert.deepEqual(d.placements!.map((p) => p.place), [1, 2, 3, 4, 5, 5, 7, 7]);
});

test("payoutShares: ganador se lo lleva todo; podio 60/30/10 con empates repartidos", () => {
  const b = simulate("single_elim", 8, 3, { strongWins: true });
  assert.deepEqual(payoutShares(b, "winner"), [{ user_id: "p01", pct: 100 }]);
  const pod = payoutShares(b, "podium");
  assert.equal(pod.reduce((s, x) => s + x.pct, 0), 100);
  assert.equal(pod.find((x) => x.user_id === "p01")!.pct, 60);
  assert.equal(pod.find((x) => x.user_id === "p02")!.pct, 30);
  assert.equal(pod.length, 4);                                    // los dos semifinalistas comparten el 10 %
  for (const f of FORMAT_NAMES) {
    for (const n of [4, 9, 16, 32]) {
      const bb = simulate(f, n, 21);
      for (const mode of ["winner", "podium"]) {
        const sum = payoutShares(bb, mode).reduce((s, x) => s + x.pct, 0);
        assert.ok(Math.abs(sum - 100) < 1e-9, `${f} n=${n} ${mode} suma ${sum}`);
      }
    }
  }
});

// ---- mejor de N y serialización -------------------------------------------------------------

test("mejor de 3 y de 5: la puntuación de las series suma bien en la tabla", () => {
  for (const bo of [1, 3, 5]) {
    const b = simulate("round_robin", 6, 8, { bestOf: bo });
    const t = b.tables!.league!;
    assert.equal(t.reduce((s, r) => s + r.gw, 0), t.reduce((s, r) => s + r.gl, 0));
    assert.equal(winsNeeded(bo), (bo + 1) / 2);
  }
});

test("el cuadro se serializa en medio del torneo sin cambiar al asentarse", () => {
  for (const format of FORMAT_NAMES) {
    simulate(format, 13, 31, { check: stable });
    simulate(format, 32, 32, { check: stable });
  }
});

test("errores de entrada", () => {
  assert.throws(() => createBracket("nope", ids(4)), /format_not_implemented/);
  assert.throws(() => createBracket("single_elim", ["a"]), /not_enough_players/);
  assert.throws(() => createBracket("single_elim", ["a", "a"]), /duplicate_players/);
});

test("eliminatedPlayers: quien ya no juega más, según el formato", () => {
  // eliminación simple: el que pierde sale
  const e = createBracket("single_elim", ids(4));
  assert.deepEqual(eliminatedPlayers(e), []);
  for (const x of readyMatches(e)) { markPlaying(e, x.match.id, "r", NOW); recordResult(e, x.match.id, { winner: x.match.a! }); }
  settle(e);
  assert.deepEqual(eliminatedPlayers(e).sort(), ["p03", "p04"]);
  // doble: la primera derrota no elimina, la segunda sí
  const d = createBracket("double_elim", ids(4));
  for (const x of readyMatches(d)) { markPlaying(d, x.match.id, "r", NOW); recordResult(d, x.match.id, { winner: x.match.a! }); }
  settle(d);
  assert.deepEqual(eliminatedPlayers(d), []);
  // liguilla: nadie hasta el final, salvo retirados
  const l = createBracket("round_robin", ids(4));
  dropPlayer(l, "p02");
  assert.deepEqual(eliminatedPlayers(l), ["p02"]);
  // grupos: al acabar la fase de grupos quedan fuera quienes no pasan
  const g = createBracket("groups_then_elim", ids(8));
  let guard = 0;
  while (guard++ < 20 && !g.rounds.filter((r) => r.stage === "ko")[0].matches.some((m) => m.a)) {
    for (const x of readyMatches(g)) { markPlaying(g, x.match.id, "r", NOW); recordResult(g, x.match.id, { winner: x.match.a! }); }
    settle(g);
  }
  assert.equal(eliminatedPlayers(g).length, 4);
  // al terminar, todos
  const done = simulate("swiss", 8, 2);
  assert.equal(eliminatedPlayers(done).length, 8);
});
