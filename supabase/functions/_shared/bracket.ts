// Cuadros de torneo (lógica pura, sin base de datos): siembra, emparejamientos, resultados y clasificaciones.
//
// Formatos: single_elim, double_elim, round_robin (liguilla), swiss y groups_then_elim.
// Todo el estado vive en un `Bracket` (JSON) que guarda `tournaments.bracket`:
//   - `rounds`: rondas en orden de creación. Cada ronda lleva `stage` (main | w | l | f | league | swiss | group | ko),
//     `round` (1.. dentro de su fase), `depth` (para puestos) y sus partidas.
//   - Cada partida lleva `id` estable, `a`/`b` (null = aún no se sabe), `a_src`/`b_src` (de dónde sale cada hueco:
//     ganador o perdedor de otra partida, puesto de un grupo, o hueco vacío) y `status`.
//   - Un hueco vacío (`void`) no es lo mismo que un hueco por decidir: el primero nunca tendrá jugador (byes).
// Las funciones son deterministas: `settle` propaga resultados, crea las rondas que faltan (suizo, eliminatoria tras los
// grupos) y calcula clasificaciones; el servidor solo añade el azar de la siembra y crea las partidas reales.
import { HttpError } from "./cors.ts";

export type Stage = "main" | "w" | "l" | "f" | "league" | "swiss" | "group" | "ko";
export type MatchStatus = "pending" | "playing" | "done" | "bye" | "void";

// De dónde sale un hueco de una partida
export type Src =
  | { k: "w" | "l"; m: string }          // ganador / perdedor de otra partida
  | { k: "grp"; g: number; r: number }   // puesto r (1 = primero) del grupo g
  | { k: "void" };                       // hueco que nunca tendrá jugador

export interface BracketMatch {
  id: string;
  slot: number;                 // posición en la ronda (0, 1, 2...)
  a: string | null;             // jugador (null = hueco o por decidir)
  b: string | null;
  a_src?: Src;
  b_src?: Src;
  group?: number;               // fase de grupos
  reset?: boolean;              // segunda final de la eliminatoria doble (solo si gana el de perdedores)
  match_id?: string | null;     // partida creada en `matches`
  winner?: string | null;
  loser?: string | null;
  status: MatchStatus;
  score?: { a: number; b: number } | null;   // partidas ganadas de la serie
  reason?: string | null;       // normal | bye | walkover | no_show | timeout | both_absent | abandoned | withdrawn
  started_at?: string | null;
  show_by?: string | null;      // plazo para presentarse
}

export interface BracketRound {
  id?: string;
  stage?: Stage;
  round: number;
  depth?: number;
  matches: BracketMatch[];
}

export interface Opts {
  best_of: number;              // 1, 3 o 5
  show_seconds: number;         // plazo para presentarse a cada partida
  max_forfeits: number;         // faltas (no presentado o abandono) antes de quedar fuera del torneo
  swiss_rounds?: number;
  groups?: number;              // nº de grupos
  group_sizes?: number[];
  advance?: number[];           // clasificados por grupo
}

export interface TableRow {
  user_id: string;
  rank: number;
  played: number;
  wins: number;
  losses: number;
  points: number;
  gw: number;                   // partidas ganadas dentro de las series
  gl: number;
  buch: number;                 // suma de puntos de los rivales (desempate)
  seed: number;
  bye?: boolean;
  forfeits?: number;
  dropped?: boolean;
}

export interface Placement {
  user_id: string;
  place: number;
}

export interface Bracket {
  format: string;
  seeding: string;
  players: string[];            // todos los participantes (orden de asiento)
  seeds?: string[];             // por orden de siembra (1 = mejor)
  rounds: BracketRound[];
  champion?: string | null;
  rev?: number;                 // control de concurrencia de `advance`
  advancing_at?: string | null;
  opts?: Opts;
  dropped?: string[];           // fuera del torneo (cada partida que les quede se pierde sin jugarse)
  forfeits?: Record<string, number>;
  groups?: string[][];          // miembros de cada grupo (groups_then_elim)
  swiss_total?: number;
  tables?: { league?: TableRow[]; swiss?: TableRow[]; groups?: TableRow[][] };
  placements?: Placement[];
  finished_at?: string | null;
}

export const FORMAT_NAMES = ["single_elim", "double_elim", "round_robin", "swiss", "groups_then_elim"] as const;
export const DEFAULT_OPTS: Opts = { best_of: 1, show_seconds: 180, max_forfeits: 2 };

// ---------------------------------------------------------------------------------------------
// Siembra
// ---------------------------------------------------------------------------------------------

// Mezcla Fisher-Yates con azar criptográfico
export function shuffle<T>(list: T[]): T[] {
  const a = [...list];
  const buf = new Uint32Array(1);
  for (let i = a.length - 1; i > 0; i--) {
    crypto.getRandomValues(buf);
    const j = buf[0] % (i + 1);
    [a[i], a[j]] = [a[j], a[i]];
  }
  return a;
}

// Orden de siembra: `random` mezcla; `rating` ordena por puntuación (de más a menos) y rompe empates al azar.
export function seedPlayers(players: string[], seeding: string, ratings: Record<string, number>): string[] {
  const mixed = shuffle(players);
  if (seeding !== "rating") return mixed;
  return mixed.sort((x, y) => (ratings[y] ?? 1000) - (ratings[x] ?? 1000));   // el sort es estable: el empate queda mezclado
}

// Posiciones del cuadro estándar: con 8 -> [1,8,4,5,2,7,3,6]. Los emparejamientos son posiciones contiguas.
export function seedOrder(size: number): number[] {
  let order = [1];
  while (order.length < size) {
    const total = order.length * 2;
    order = order.flatMap((s) => [s, total + 1 - s]);
  }
  return order;
}

export function nextPow2(n: number): number {
  let p = 1;
  while (p < n) p *= 2;
  return p;
}

function log2(n: number): number {
  return Math.round(Math.log2(n));
}

// Ronda 1 de eliminación simple (API anterior, se conserva): los mejores sembrados reciben «bye» si sobran huecos.
export function singleElimRound1(seeds: string[]): BracketRound {
  const size = Math.max(2, nextPow2(seeds.length));
  const order = seedOrder(size);
  const matches: BracketMatch[] = [];
  for (let i = 0; i < order.length; i += 2) {
    const a = seeds[order[i] - 1] ?? null;
    const b = seeds[order[i + 1] - 1] ?? null;
    const bye = a === null || b === null;
    matches.push({ id: `M1-${i / 2}`, slot: i / 2, a, b, status: bye ? "bye" : "pending", winner: bye ? (a ?? b) : null });
  }
  return { round: 1, matches };
}

// Siguiente ronda de eliminación simple a partir de los ganadores de la anterior (API anterior, se conserva).
export function singleElimNext(prev: BracketRound): BracketRound {
  const matches: BracketMatch[] = [];
  for (let i = 0; i < prev.matches.length; i += 2) {
    const a = prev.matches[i].winner ?? null;
    const b = prev.matches[i + 1]?.winner ?? null;
    const bye = a === null || b === null;
    matches.push({ id: `M${prev.round + 1}-${i / 2}`, slot: i / 2, a, b, status: bye ? "bye" : "pending", winner: bye ? (a ?? b) : null });
  }
  return { round: prev.round + 1, matches };
}

// ---------------------------------------------------------------------------------------------
// Ayudantes
// ---------------------------------------------------------------------------------------------

const ELIM_STAGES: Stage[] = ["main", "w", "l", "f", "ko"];
const GATED_STAGES: Stage[] = ["league", "swiss", "group"];      // las partidas de una ronda no empiezan hasta acabar la anterior

function isElim(stage: Stage | undefined): boolean {
  return stage !== undefined && ELIM_STAGES.includes(stage);
}

function finished(m: BracketMatch): boolean {
  return m.status === "done" || m.status === "bye" || m.status === "void";
}

function mk(id: string, slot: number, a: string | null, b: string | null, extra: Partial<BracketMatch> = {}): BracketMatch {
  const m: BracketMatch = { id, slot, a, b, status: "pending", winner: null, loser: null, match_id: null };
  for (const [k, v] of Object.entries(extra)) if (v !== undefined) (m as unknown as Record<string, unknown>)[k] = v;   // sin claves undefined (se guarda como JSON)
  return m;
}

function opts(b: Bracket): Opts {
  return { ...DEFAULT_OPTS, ...(b.opts ?? {}) };
}

function seedIndex(b: Bracket): Map<string, number> {
  const m = new Map<string, number>();
  (b.seeds ?? b.players).forEach((p, i) => m.set(p, i));
  return m;
}

function allMatches(b: Bracket): BracketMatch[] {
  return b.rounds.flatMap((r) => r.matches);
}

function indexMatches(b: Bracket): Map<string, BracketMatch> {
  const m = new Map<string, BracketMatch>();
  for (const r of b.rounds) for (const x of r.matches) m.set(x.id, x);
  return m;
}

export function findMatch(b: Bracket, id: string): BracketMatch | undefined {
  return indexMatches(b).get(id);
}

function stageOf(b: Bracket, m: BracketMatch): Stage | undefined {
  for (const r of b.rounds) if (r.matches.includes(m)) return r.stage;
  return undefined;
}

// Victorias necesarias de una serie al mejor de N
export function winsNeeded(bestOf: number): number {
  return (Math.max(1, bestOf) + 1) >> 1;
}

function fullScore(b: Bracket, aWins: boolean): { a: number; b: number } {
  const n = winsNeeded(opts(b).best_of);
  return aWins ? { a: n, b: 0 } : { a: 0, b: n };
}

// ---------------------------------------------------------------------------------------------
// Constructores de cada formato (solo estructura)
// ---------------------------------------------------------------------------------------------

function eliminationRounds(seeds: (string | null)[], stage: Stage, prefix: string, size: number, depthOf: (r: number) => number): BracketRound[] {
  const order = seedOrder(size);
  const k = log2(size);
  const rounds: BracketRound[] = [];
  const first: BracketMatch[] = [];
  for (let i = 0; i < size / 2; i++) {
    const a = seeds[order[2 * i] - 1] ?? null;
    const bb = seeds[order[2 * i + 1] - 1] ?? null;
    first.push(mk(`${prefix}1-${i}`, i, a, bb, {
      a_src: a === null ? { k: "void" } : undefined,
      b_src: bb === null ? { k: "void" } : undefined,
    }));
  }
  rounds.push({ id: `${prefix}1`, stage, round: 1, depth: depthOf(1), matches: first });
  for (let r = 2; r <= k; r++) {
    const ms: BracketMatch[] = [];
    for (let i = 0; i < size / 2 ** r; i++) {
      ms.push(mk(`${prefix}${r}-${i}`, i, null, null, {
        a_src: { k: "w", m: `${prefix}${r - 1}-${2 * i}` },
        b_src: { k: "w", m: `${prefix}${r - 1}-${2 * i + 1}` },
      }));
    }
    rounds.push({ id: `${prefix}${r}`, stage, round: r, depth: depthOf(r), matches: ms });
  }
  return rounds;
}

function buildSingle(b: Bracket, seeds: string[]): void {
  const size = Math.max(2, nextPow2(seeds.length));
  b.rounds = eliminationRounds(seeds, "main", "M", size, (r) => r);
}

function buildDouble(b: Bracket, seeds: string[]): void {
  const size = Math.max(4, nextPow2(seeds.length));
  const k = log2(size);
  const rounds = eliminationRounds(seeds, "w", "W", size, () => 0);
  // cuadro de perdedores: 2(k-1) rondas
  for (let j = 1; j <= k - 1; j++) {
    const count = size / 2 ** (j + 1);
    // ronda impar: j = 1 recibe a los perdedores de W1; después, los ganadores de la ronda par anterior se enfrentan entre sí
    const odd: BracketMatch[] = [];
    for (let i = 0; i < count; i++) {
      const prev = j === 1 ? { k: "l" as const, id: "W1" } : { k: "w" as const, id: `L${2 * j - 2}` };
      odd.push(mk(`L${2 * j - 1}-${i}`, i, null, null, {
        a_src: { k: prev.k, m: `${prev.id}-${2 * i}` },
        b_src: { k: prev.k, m: `${prev.id}-${2 * i + 1}` },
      }));
    }
    rounds.push({ id: `L${2 * j - 1}`, stage: "l", round: 2 * j - 1, depth: 2 * j - 1, matches: odd });
    // ronda par: ganador de la impar contra el perdedor de W(j+1); el orden se invierte en las j impares para evitar revanchas
    const even: BracketMatch[] = [];
    for (let i = 0; i < count; i++) {
      const drop = j % 2 === 1 ? count - 1 - i : i;
      even.push(mk(`L${2 * j}-${i}`, i, null, null, {
        a_src: { k: "w", m: `L${2 * j - 1}-${i}` },
        b_src: { k: "l", m: `W${j + 1}-${drop}` },
      }));
    }
    rounds.push({ id: `L${2 * j}`, stage: "l", round: 2 * j, depth: 2 * j, matches: even });
  }
  rounds.push({ id: "F1", stage: "f", round: 1, depth: 2 * k - 1, matches: [
    mk("F1", 0, null, null, { a_src: { k: "w", m: `W${k}-0` }, b_src: { k: "w", m: `L${2 * k - 2}-0` } }),
  ] });
  rounds.push({ id: "F2", stage: "f", round: 2, depth: 2 * k, matches: [mk("F2", 0, null, null, { reset: true })] });
  b.rounds = rounds;
}

// Método del círculo: devuelve las rondas como parejas [a, b]; el que descansa no aparece.
export function circleRounds(players: string[]): [string, string][][] {
  const list: (string | null)[] = [...players];
  if (list.length % 2 === 1) list.push(null);
  const n = list.length;
  const rounds: [string, string][][] = [];
  for (let r = 0; r < n - 1; r++) {
    const pairs: [string, string][] = [];
    for (let i = 0; i < n / 2; i++) {
      const x = list[i], y = list[n - 1 - i];
      if (x !== null && y !== null) pairs.push(r % 2 === 0 ? [x, y] : [y, x]);
    }
    rounds.push(pairs);
    // gira todos menos el primero
    const last = list.pop() as string | null;
    list.splice(1, 0, last);
  }
  return rounds;
}

function buildLeague(b: Bracket, seeds: string[]): void {
  b.rounds = circleRounds(seeds).map((pairs, r) => ({
    id: `R${r + 1}`, stage: "league" as Stage, round: r + 1, depth: r + 1,
    matches: pairs.map(([x, y], i) => mk(`R${r + 1}-${i}`, i, x, y)),
  }));
}

// Número de grupos: potencia de 2 (2, 4 u 8) con grupos de 5 como mucho
export function groupCount(n: number): number {
  let g = 2;
  while (Math.ceil(n / g) > 5 && g < 8) g *= 2;
  return g;
}

// Reparto en serpiente: 1 -> A, 2 -> B, ..., y vuelta
export function snakeGroups(seeds: string[], g: number): string[][] {
  const groups: string[][] = Array.from({ length: g }, () => []);
  seeds.forEach((p, i) => {
    const row = Math.floor(i / g), col = i % g;
    groups[row % 2 === 0 ? col : g - 1 - col].push(p);
  });
  return groups;
}

function advancePerGroup(size: number): number {
  return size >= 3 ? 2 : Math.max(0, size - 1);
}

// Sembrado de la eliminatoria tras los grupos: primeros de grupo y luego segundos rotados para que el primer cruce
// nunca sea del mismo grupo (cuando se puede).
export function koSeeds(advance: number[]): { g: number; r: number }[] {
  const winners: { g: number; r: number }[] = [];
  const runners: { g: number; r: number }[] = [];
  advance.forEach((n, g) => {
    if (n >= 1) winners.push({ g, r: 1 });
    if (n >= 2) runners.push({ g, r: 2 });
  });
  const size = Math.max(2, nextPow2(winners.length + runners.length));
  const order = seedOrder(size);
  const clashes = (seeds: { g: number; r: number }[]): number => {
    let c = 0;
    for (let i = 0; i < order.length; i += 2) {
      const x = seeds[order[i] - 1], y = seeds[order[i + 1] - 1];
      if (x && y && x.g === y.g) c++;
    }
    return c;
  };
  let best: { g: number; r: number }[] | null = null;
  let bestC = Infinity;
  const m = runners.length;
  for (const rev of [false, true]) {
    for (let rot = 0; rot < Math.max(1, m); rot++) {
      const rr = runners.map((_, i) => runners[(i + rot) % m]);
      if (rev) rr.reverse();
      const cand = [...winners, ...rr];
      const c = clashes(cand);
      if (c < bestC) { bestC = c; best = cand; }
      if (c === 0) return cand;
    }
  }
  return best ?? winners;
}

function buildGroups(b: Bracket, seeds: string[]): void {
  const g = groupCount(seeds.length);
  const groups = snakeGroups(seeds, g);
  b.groups = groups;
  const o = opts(b);
  o.groups = g;
  o.group_sizes = groups.map((x) => x.length);
  o.advance = groups.map((x) => advancePerGroup(x.length));
  b.opts = o;
  const perGroup = groups.map((members) => circleRounds(members));
  const nr = Math.max(...perGroup.map((r) => r.length));
  const rounds: BracketRound[] = [];
  for (let r = 0; r < nr; r++) {
    const ms: BracketMatch[] = [];
    perGroup.forEach((gr, gi) => {
      (gr[r] ?? []).forEach(([x, y], i) => ms.push(mk(`G${gi}R${r + 1}-${i}`, ms.length, x, y, { group: gi })));
    });
    rounds.push({ id: `G${r + 1}`, stage: "group", round: r + 1, depth: 0, matches: ms });
  }
  // eliminatoria: estructura ya dibujada, con los huecos por rellenar al acabar los grupos
  const ks = koSeeds(o.advance);
  const size = Math.max(2, nextPow2(ks.length));
  const order = seedOrder(size);
  const kk = log2(size);
  const first: BracketMatch[] = [];
  for (let i = 0; i < size / 2; i++) {
    const sa = ks[order[2 * i] - 1], sb = ks[order[2 * i + 1] - 1];
    first.push(mk(`K1-${i}`, i, null, null, {
      a_src: sa ? { k: "grp", g: sa.g, r: sa.r } : { k: "void" },
      b_src: sb ? { k: "grp", g: sb.g, r: sb.r } : { k: "void" },
    }));
  }
  rounds.push({ id: "K1", stage: "ko", round: 1, depth: 1, matches: first });
  for (let r = 2; r <= kk; r++) {
    const ms: BracketMatch[] = [];
    for (let i = 0; i < size / 2 ** r; i++) {
      ms.push(mk(`K${r}-${i}`, i, null, null, {
        a_src: { k: "w", m: `K${r - 1}-${2 * i}` },
        b_src: { k: "w", m: `K${r - 1}-${2 * i + 1}` },
      }));
    }
    rounds.push({ id: `K${r}`, stage: "ko", round: r, depth: r, matches: ms });
  }
  b.rounds = rounds;
}

// ---------------------------------------------------------------------------------------------
// Clasificación (liguilla, suizo, grupos)
// ---------------------------------------------------------------------------------------------

export function buildTable(b: Bracket, players: string[], matches: BracketMatch[]): TableRow[] {
  const seed = seedIndex(b);
  const rows = new Map<string, TableRow>();
  for (const p of players) {
    rows.set(p, { user_id: p, rank: 0, played: 0, wins: 0, losses: 0, points: 0, gw: 0, gl: 0, buch: 0, seed: seed.get(p) ?? 999,
                  forfeits: b.forfeits?.[p] ?? 0, dropped: (b.dropped ?? []).includes(p) });
  }
  const opps = new Map<string, string[]>();
  const beat = new Map<string, Set<string>>();
  for (const p of players) { opps.set(p, []); beat.set(p, new Set()); }
  for (const m of matches) {
    if (m.status !== "done" && m.status !== "bye") continue;
    const ra = m.a ? rows.get(m.a) : undefined, rb = m.b ? rows.get(m.b) : undefined;
    if (m.status === "bye" || !m.a || !m.b) {
      const who = m.winner ? rows.get(m.winner) : undefined;     // descanso del suizo: cuenta como victoria
      if (who) { who.played++; who.wins++; who.points++; who.bye = true; }
      continue;
    }
    if (ra) ra.played++;
    if (rb) rb.played++;
    opps.get(m.a)?.push(m.b);
    opps.get(m.b)?.push(m.a);
    if (m.score) { if (ra) { ra.gw += m.score.a; ra.gl += m.score.b; } if (rb) { rb.gw += m.score.b; rb.gl += m.score.a; } }
    if (!m.winner) { if (ra) ra.losses++; if (rb) rb.losses++; continue; }
    const w = rows.get(m.winner), l = rows.get(m.winner === m.a ? m.b : m.a);
    if (w) { w.wins++; w.points++; }
    if (l) l.losses++;
    beat.get(m.winner)?.add(m.winner === m.a ? m.b : m.a);
  }
  for (const r of rows.values()) r.buch = (opps.get(r.user_id) ?? []).reduce((s, o) => s + (rows.get(o)?.points ?? 0), 0);
  // desempate: puntos; victorias entre los empatados; diferencia de partidas; Buchholz; sembrado
  const h2h = new Map<string, number>();
  const byPoints = new Map<number, TableRow[]>();
  for (const r of rows.values()) byPoints.set(r.points, [...(byPoints.get(r.points) ?? []), r]);
  for (const cluster of byPoints.values()) {
    for (const r of cluster) {
      h2h.set(r.user_id, cluster.filter((o) => o !== r && beat.get(r.user_id)?.has(o.user_id)).length);
    }
  }
  const sorted = [...rows.values()].sort((x, y) =>
    (y.points - x.points) || ((h2h.get(y.user_id) ?? 0) - (h2h.get(x.user_id) ?? 0)) ||
    ((y.gw - y.gl) - (x.gw - x.gl)) || (y.buch - x.buch) || (x.seed - y.seed));
  sorted.forEach((r, i) => { r.rank = i + 1; });
  return sorted;
}

function stageMatches(b: Bracket, stage: Stage): BracketMatch[] {
  return b.rounds.filter((r) => r.stage === stage).flatMap((r) => r.matches);
}

export function standingsTables(b: Bracket): NonNullable<Bracket["tables"]> {
  const t: NonNullable<Bracket["tables"]> = {};
  if (b.format === "round_robin") t.league = buildTable(b, b.players, stageMatches(b, "league"));
  else if (b.format === "swiss") t.swiss = buildTable(b, b.players, stageMatches(b, "swiss"));
  else if (b.format === "groups_then_elim" && b.groups) {
    const gm = stageMatches(b, "group");
    t.groups = b.groups.map((members, gi) => buildTable(b, members, gm.filter((m) => m.group === gi)));
  }
  return t;
}

// ---------------------------------------------------------------------------------------------
// Suizo
// ---------------------------------------------------------------------------------------------

export function swissRoundsFor(n: number): number {
  return Math.max(1, Math.min(n - 1, Math.ceil(Math.log2(Math.max(2, n)))));
}

// Empareja `pool` (ya ordenado de mejor a peor) sin repetir rival. Devuelve las parejas y quién descansa.
export function swissPairing(
  order: string[], points: Map<string, number>, played: Map<string, Set<string>>, hadBye: Set<string>,
): { pairs: [string, string][]; bye: string | null } {
  const list = [...order];
  let bye: string | null = null;
  if (list.length % 2 === 1) {
    // descansa el peor clasificado que aún no haya descansado
    for (let i = list.length - 1; i >= 0; i--) {
      if (!hadBye.has(list[i])) { bye = list[i]; break; }
    }
    if (bye === null) bye = list[list.length - 1];
    list.splice(list.indexOf(bye), 1);
  }
  const rank = new Map(list.map((p, i) => [p, i]));
  const pts = (p: string) => points.get(p) ?? 0;
  // candidatos de `p`: primero la «diapositiva» de su grupo de puntos (primero contra la mitad), luego los demás por cercanía
  const candidates = (p: string, rest: string[]): string[] => {
    const same = rest.filter((o) => pts(o) === pts(p));
    const ideal = Math.max(0, Math.floor((same.length + 1) / 2) - 1);
    const ordered = [...same.slice(ideal), ...same.slice(0, ideal).reverse()];
    const others = rest.filter((o) => pts(o) !== pts(p))
      .sort((x, y) => Math.abs(pts(x) - pts(p)) - Math.abs(pts(y) - pts(p)) || (rank.get(x) ?? 0) - (rank.get(y) ?? 0));
    return [...ordered, ...others];
  };
  let budget = 200_000;
  const solve = (items: string[], allowRepeat: boolean): [string, string][] | null => {
    if (items.length === 0) return [];
    if (budget-- < 0) return null;
    const p = items[0];
    const rest = items.slice(1);
    for (const c of candidates(p, rest)) {
      if (!allowRepeat && played.get(p)?.has(c)) continue;
      const sub = solve(rest.filter((x) => x !== c), allowRepeat);
      if (sub) return [[p, c], ...sub];
    }
    return null;
  };
  let pairs = solve(list, false);
  if (!pairs) {
    budget = 200_000;
    pairs = solve(list, true);
  }
  if (!pairs) {                                    // último recurso (no debería ocurrir): por orden
    pairs = [];
    for (let i = 0; i + 1 < list.length; i += 2) pairs.push([list[i], list[i + 1]]);
  }
  return { pairs, bye };
}

function swissNextRound(b: Bracket): boolean {
  const rounds = b.rounds.filter((r) => r.stage === "swiss");
  const total = b.swiss_total ?? swissRoundsFor(b.players.length);
  if (rounds.length >= total) return false;
  if (rounds.length > 0 && !rounds[rounds.length - 1].matches.every(finished)) return false;
  const dropped = new Set(b.dropped ?? []);
  const seed = seedIndex(b);
  const sm = stageMatches(b, "swiss");
  const table = buildTable(b, b.players, sm);
  const points = new Map(table.map((r) => [r.user_id, r.points]));
  const played = new Map<string, Set<string>>();
  const hadBye = new Set<string>();
  for (const m of sm) {
    if (m.a && m.b) {
      if (!played.has(m.a)) played.set(m.a, new Set());
      if (!played.has(m.b)) played.set(m.b, new Set());
      played.get(m.a)!.add(m.b);
      played.get(m.b)!.add(m.a);
    } else if (m.winner) hadBye.add(m.winner);
  }
  // orden de mejor a peor: la tabla actual (en la primera ronda, el sembrado)
  const pool = table.filter((r) => !dropped.has(r.user_id)).map((r) => r.user_id);
  if (rounds.length === 0) pool.sort((x, y) => (seed.get(x) ?? 0) - (seed.get(y) ?? 0));
  if (pool.length < 2) {
    // casi nadie sigue: se da por acabado el suizo
    b.swiss_total = rounds.length;
    return true;
  }
  const { pairs, bye } = swissPairing(pool, points, played, hadBye);
  const r = rounds.length + 1;
  const ms: BracketMatch[] = pairs.map(([x, y], i) => mk(`S${r}-${i}`, i, x, y));
  if (bye) {
    ms.push(mk(`S${r}-${ms.length}`, ms.length, bye, null, { b_src: { k: "void" }, status: "bye", winner: bye, reason: "bye" }));
  }
  b.rounds.push({ id: `S${r}`, stage: "swiss", round: r, depth: r, matches: ms });
  return true;
}

// ---------------------------------------------------------------------------------------------
// Resolución de huecos, byes, abandonos y avance
// ---------------------------------------------------------------------------------------------

type SrcValue = { st: "wait" } | { st: "void" } | { st: "ok"; id: string };

function srcValue(idx: Map<string, BracketMatch>, src: Src | undefined): SrcValue {
  if (!src) return { st: "wait" };
  if (src.k === "void") return { st: "void" };
  if (src.k === "grp") return { st: "wait" };           // lo rellena la fase de grupos
  const m = idx.get(src.m);
  if (!m) return { st: "wait" };
  if (m.status === "void") return { st: "void" };
  if (m.status !== "done" && m.status !== "bye") return { st: "wait" };
  const v = src.k === "w" ? m.winner : m.loser;
  return v ? { st: "ok", id: v } : { st: "void" };
}

function higherSeed(b: Bracket, x: string | null, y: string | null): string | null {
  if (!x) return y;
  if (!y) return x;
  const s = seedIndex(b);
  return (s.get(x) ?? 999) <= (s.get(y) ?? 999) ? x : y;
}

// Rellena huecos, resuelve byes y victorias por incomparecencia. Devuelve true si cambió algo.
function resolvePending(b: Bracket, idx: Map<string, BracketMatch>): boolean {
  let changed = false;
  const dropped = new Set(b.dropped ?? []);
  for (const r of b.rounds) {
    for (const m of r.matches) {
      if (m.status !== "pending") continue;
      let aVoid = m.a_src?.k === "void", bVoid = m.b_src?.k === "void";
      if (m.reset) {
        const f1 = idx.get("F1");
        if (!f1 || (f1.status !== "done" && f1.status !== "bye")) continue;
        if (f1.winner === f1.a) { m.status = "void"; changed = true; continue; }     // gana el cuadro de ganadores: no hay revancha
        if (m.a !== f1.a || m.b !== f1.b) { m.a = f1.a; m.b = f1.b; changed = true; }
      } else {
        if (m.a === null && m.a_src && !aVoid) {
          const v = srcValue(idx, m.a_src);
          if (v.st === "ok") { m.a = v.id; changed = true; } else if (v.st === "void") aVoid = true;
        }
        if (m.b === null && m.b_src && !bVoid) {
          const v = srcValue(idx, m.b_src);
          if (v.st === "ok") { m.b = v.id; changed = true; } else if (v.st === "void") bVoid = true;
        }
      }
      if (m.a === null && aVoid && m.b === null && bVoid) { m.status = "void"; changed = true; continue; }
      if (m.a === null && aVoid && m.b !== null) {
        m.status = "bye"; m.winner = m.b; m.loser = null; m.reason = "bye"; changed = true; continue;
      }
      if (m.b === null && bVoid && m.a !== null) {
        m.status = "bye"; m.winner = m.a; m.loser = null; m.reason = "bye"; changed = true; continue;
      }
      if (m.a !== null && m.b !== null && (dropped.has(m.a) || dropped.has(m.b))) {
        const da = dropped.has(m.a), db = dropped.has(m.b);
        m.status = "done"; m.reason = "walkover";
        if (da && db) {
          m.reason = "both_absent";
          m.winner = isElim(r.stage) ? higherSeed(b, m.a, m.b) : null;
        } else m.winner = da ? m.b : m.a;
        if (m.winner) { m.loser = m.winner === m.a ? m.b : m.a; m.score = fullScore(b, m.winner === m.a); }
        changed = true;
      }
    }
  }
  return changed;
}

// Tras los grupos: rellena la primera ronda de la eliminatoria con los clasificados
function fillKo(b: Bracket): boolean {
  if (b.format !== "groups_then_elim" || !b.groups) return false;
  const gm = stageMatches(b, "group");
  if (!gm.every(finished)) return false;
  const first = b.rounds.find((r) => r.stage === "ko" && r.round === 1);
  if (!first) return false;
  const tables = b.groups.map((members, gi) => buildTable(b, members, gm.filter((m) => m.group === gi)));
  let changed = false;
  for (const m of first.matches) {
    if (m.status !== "pending") continue;
    for (const side of ["a", "b"] as const) {
      const src = side === "a" ? m.a_src : m.b_src;
      if (src?.k === "grp" && m[side] === null) {
        const row = tables[src.g]?.[src.r - 1];
        if (row) { m[side] = row.user_id; changed = true; }
      }
    }
  }
  return changed;
}

// Quién ha quedado por encima en una final que se juega al mejor de series: la clasificación final
function computeChampion(b: Bracket): string | null {
  const idx = indexMatches(b);
  switch (b.format) {
    case "single_elim": {
      const last = b.rounds[b.rounds.length - 1];
      const m = last?.matches[0];
      return m && (m.status === "done" || m.status === "bye") ? (m.winner ?? null) : null;
    }
    case "double_elim": {
      const f1 = idx.get("F1"), f2 = idx.get("F2");
      if (!f1 || !f2) return null;
      if (f2.status === "done") return f2.winner ?? null;
      if ((f1.status === "done" || f1.status === "bye") && f2.status === "void") return f1.winner ?? null;
      return null;
    }
    case "round_robin": {
      const lm = stageMatches(b, "league");
      return lm.length && lm.every(finished) ? (buildTable(b, b.players, lm)[0]?.user_id ?? null) : null;
    }
    case "swiss": {
      const rounds = b.rounds.filter((r) => r.stage === "swiss");
      const total = b.swiss_total ?? swissRoundsFor(b.players.length);
      if (rounds.length < total || !rounds.every((r) => r.matches.every(finished))) return null;
      return buildTable(b, b.players, stageMatches(b, "swiss"))[0]?.user_id ?? null;
    }
    case "groups_then_elim": {
      const ko = b.rounds.filter((r) => r.stage === "ko");
      const m = ko[ko.length - 1]?.matches[0];
      return m && (m.status === "done" || m.status === "bye") ? (m.winner ?? null) : null;
    }
  }
  return null;
}

// Profundidad a la que cada jugador quedó eliminado de una eliminatoria (los de más profundidad llegaron más lejos).
function eliminationDepths(b: Bracket): Map<string, number> {
  const idx = indexMatches(b);
  const reset = idx.get("F2");
  const out = new Map<string, number>();
  for (const r of b.rounds) {
    if (!isElim(r.stage) || r.stage === "w") continue;
    for (const m of r.matches) {
      if (m.status !== "done" || !m.loser) continue;
      if (b.format === "double_elim" && m.id === "F1" && reset && reset.status !== "void") continue;   // aún juega la revancha
      out.set(m.loser, Math.max(out.get(m.loser) ?? -1, (r.depth ?? 0) + (r.stage === "ko" ? 1000 : 0)));
    }
  }
  return out;
}

// Quien ya no jugará más (eliminado, retirado, fuera de la eliminatoria o torneo acabado).
export function eliminatedPlayers(b: Bracket): string[] {
  const out = new Set<string>(b.dropped ?? []);
  if (b.champion) return [...b.players];
  if (b.format === "single_elim" || b.format === "double_elim" || b.format === "groups_then_elim") {
    for (const p of eliminationDepths(b).keys()) out.add(p);
  }
  if (b.format === "groups_then_elim") {
    const first = b.rounds.find((r) => r.stage === "ko" && r.round === 1);
    if (first && first.matches.every((m) => (m.a !== null || m.a_src?.k === "void") && (m.b !== null || m.b_src?.k === "void"))) {
      const inKo = new Set(first.matches.flatMap((m) => [m.a, m.b]).filter(Boolean) as string[]);
      for (const p of b.players) if (!inKo.has(p)) out.add(p);
    }
  }
  return [...out];
}

// Puestos finales (empates compartidos en las eliminatorias; tablas completas en liguilla y suizo)
export function computePlacements(b: Bracket): Placement[] {
  if (b.format === "round_robin" || b.format === "swiss") {
    const stage: Stage = b.format === "swiss" ? "swiss" : "league";
    return buildTable(b, b.players, stageMatches(b, stage)).map((r) => ({ user_id: r.user_id, place: r.rank }));
  }
  const out = eliminationDepths(b);
  const champion = b.champion ?? computeChampion(b);
  const seed = seedIndex(b);
  const ordered: [string, number][] = [];
  const rest: string[] = [];
  for (const p of b.players) {
    if (p === champion) ordered.push([p, Infinity]);
    else if (out.has(p)) ordered.push([p, out.get(p) as number]);
    else rest.push(p);
  }
  ordered.sort((x, y) => (y[1] - x[1]) || ((seed.get(x[0]) ?? 0) - (seed.get(y[0]) ?? 0)));
  const res: Placement[] = [];
  let place = 1;
  for (let i = 0; i < ordered.length;) {
    let j = i;
    while (j < ordered.length && ordered[j][1] === ordered[i][1]) j++;
    for (let k = i; k < j; k++) res.push({ user_id: ordered[k][0], place });
    place += j - i;
    i = j;
  }
  // quien no llegó a la eliminatoria (se quedó en grupos): después, por su puesto en el grupo
  if (rest.length) {
    const rows: TableRow[] = (b.tables?.groups ?? []).flat().filter((r) => rest.includes(r.user_id));
    rows.sort((x, y) => (x.rank - y.rank) || (y.points - x.points) || ((y.gw - y.gl) - (x.gw - x.gl)) || (x.seed - y.seed));
    const seen = new Set(rows.map((r) => r.user_id));
    const ids = [...rows.map((r) => r.user_id), ...rest.filter((p) => !seen.has(p))];
    for (const u of ids) res.push({ user_id: u, place: place++ });
  }
  return res;
}

// ---------------------------------------------------------------------------------------------
// API principal
// ---------------------------------------------------------------------------------------------

// Interfaz de un formato de torneo.
export interface TournamentFormat {
  // Construye las rondas a partir de los jugadores ya sembrados (b.seeds).
  build(b: Bracket): void;
  // Paso propio del formato tras propagar resultados (suizo: nueva ronda; grupos: rellenar eliminatoria). true = cambió.
  extend(b: Bracket): boolean;
}

const noExtend = () => false;

export const FORMATS: Record<string, TournamentFormat | undefined> = {
  single_elim: { build: (b) => buildSingle(b, b.seeds ?? []), extend: noExtend },
  double_elim: { build: (b) => buildDouble(b, b.seeds ?? []), extend: noExtend },
  round_robin: { build: (b) => buildLeague(b, b.seeds ?? []), extend: noExtend },
  swiss: {
    build: (b) => { b.swiss_total = swissRoundsFor((b.seeds ?? []).length); b.opts = { ...opts(b), swiss_rounds: b.swiss_total }; b.rounds = []; },
    extend: swissNextRound,
  },
  groups_then_elim: { build: (b) => buildGroups(b, b.seeds ?? []), extend: fillKo },
};

export function formatFor(name: string): TournamentFormat {
  const f = FORMATS[name];
  if (!f) throw new HttpError(501, "format_not_implemented", { format: name });
  return f;
}

// Crea un cuadro nuevo con los jugadores ya sembrados y lo deja listo (byes resueltos, primeras partidas pendientes).
export function createBracket(format: string, seeds: string[], seeding = "random", o: Partial<Opts> = {}): Bracket {
  const fmt = formatFor(format);
  if (seeds.length < 2) throw new HttpError(409, "not_enough_players");
  if (new Set(seeds).size !== seeds.length) throw new HttpError(400, "duplicate_players");
  const b: Bracket = {
    format, seeding, players: [...seeds], seeds: [...seeds], rounds: [], champion: null, rev: 0, advancing_at: null,
    opts: { ...DEFAULT_OPTS, ...o }, dropped: [], forfeits: {},
  };
  fmt.build(b);
  settle(b);
  return b;
}

// Propaga resultados y crea lo que falte hasta que no cambie nada. Idempotente.
export function settle(b: Bracket): void {
  const fmt = formatFor(b.format);
  b.dropped = b.dropped ?? [];
  b.forfeits = b.forfeits ?? {};
  for (let guard = 0; guard < 2000; guard++) {
    const idx = indexMatches(b);
    let changed = resolvePending(b, idx);
    if (fmt.extend(b)) changed = true;
    if (!changed) break;
  }
  b.tables = standingsTables(b);
  if (!b.champion) {
    const c = computeChampion(b);
    if (c) b.champion = c;
  }
  if (b.champion) b.placements = computePlacements(b);
}

// Partidas listas para crearse (con sus dos jugadores) y cuya ronda ya puede empezar.
export function readyMatches(b: Bracket): { round: BracketRound; match: BracketMatch }[] {
  const out: { round: BracketRound; match: BracketMatch }[] = [];
  const dropped = new Set(b.dropped ?? []);
  for (const r of b.rounds) {
    for (const m of r.matches) {
      if (m.status !== "pending" || !m.a || !m.b || dropped.has(m.a) || dropped.has(m.b)) continue;
      if (r.stage && GATED_STAGES.includes(r.stage)) {
        const before = b.rounds.filter((x) => x.stage === r.stage && x.round < r.round);
        if (!before.every((x) => x.matches.every(finished))) continue;
      }
      out.push({ round: r, match: m });
    }
  }
  return out;
}

// La partida se ha creado en `matches`.
export function markPlaying(b: Bracket, matchId: string, realId: string, nowIso: string): void {
  const m = findMatch(b, matchId);
  if (!m) throw new Error(`partida ${matchId} desconocida`);
  m.match_id = realId;
  m.status = "playing";
  m.started_at = nowIso;
  m.show_by = new Date(Date.parse(nowIso) + opts(b).show_seconds * 1000).toISOString();
}

export interface MatchResult {
  winner: string | null;                 // null = nadie (ambos ausentes)
  score?: { a: number; b: number } | null;
  reason?: string;
  faults?: string[];                     // quién suma una falta (no presentado o abandono)
}

// Registra el resultado de una partida y suma las faltas. En eliminatorias nunca queda sin ganador.
export function recordResult(b: Bracket, matchId: string, res: MatchResult): void {
  const m = findMatch(b, matchId);
  if (!m) throw new Error(`partida ${matchId} desconocida`);
  if (m.status === "done" || m.status === "bye" || m.status === "void") return;
  if (!m.a || !m.b) throw new Error(`partida ${matchId} sin jugadores`);
  const stage = stageOf(b, m);
  let winner = res.winner;
  let reason = res.reason ?? "normal";
  if (winner !== null && winner !== m.a && winner !== m.b) throw new Error("el ganador no juega esta partida");
  if (winner === null && isElim(stage)) {
    winner = higherSeed(b, m.a, m.b);
    reason = "both_absent";
  }
  m.winner = winner;
  m.loser = winner === null ? null : (winner === m.a ? m.b : m.a);
  m.status = "done";
  m.reason = reason;
  m.score = res.score ?? (winner ? fullScore(b, winner === m.a) : null);
  for (const u of res.faults ?? []) addFault(b, u);
}

export function addFault(b: Bracket, user: string): void {
  b.forfeits = b.forfeits ?? {};
  b.forfeits[user] = (b.forfeits[user] ?? 0) + 1;
  if (b.forfeits[user] >= opts(b).max_forfeits) dropPlayer(b, user);
}

// Deja a un jugador fuera del torneo: lo que le quede se pierde sin jugarse.
export function dropPlayer(b: Bracket, user: string): void {
  b.dropped = b.dropped ?? [];
  if (!b.dropped.includes(user)) b.dropped.push(user);
}

// Partida en juego de un jugador (si la tiene)
export function currentMatchOf(b: Bracket, user: string): BracketMatch | undefined {
  return allMatches(b).find((m) => m.status === "playing" && (m.a === user || m.b === user));
}

// Reparto del bote (porcentajes por puesto) según la norma `payout`: winner = todo al campeón; podium = 60/30/10.
export function payoutShares(b: Bracket, payout: string): { user_id: string; pct: number }[] {
  const placements = b.placements ?? computePlacements(b);
  if (payout !== "podium" || placements.length < 3) {
    const c = b.champion ?? placements.find((p) => p.place === 1)?.user_id;
    return c ? [{ user_id: c, pct: 100 }] : [];
  }
  const table = [60, 30, 10];
  const shares: { user_id: string; pct: number }[] = [];
  const byPlace = new Map<number, string[]>();
  for (const p of placements) byPlace.set(p.place, [...(byPlace.get(p.place) ?? []), p.user_id]);
  const places = [...byPlace.keys()].sort((x, y) => x - y);
  let slot = 0;                                   // posiciones del podio ya repartidas (0, 1, 2)
  for (const pl of places) {
    if (slot >= 3) break;
    const users = byPlace.get(pl) ?? [];
    let sum = 0;
    for (let k = 0; k < users.length && slot + k < 3; k++) sum += table[slot + k];
    for (const u of users) shares.push({ user_id: u, pct: sum / users.length });
    slot += users.length;
  }
  return shares;
}

// Comprobación de coherencia (la usan las pruebas): devuelve una lista de problemas.
export function validateBracket(b: Bracket): string[] {
  const errs: string[] = [];
  const ids = new Set<string>();
  const idx = indexMatches(b);
  for (const r of b.rounds) {
    for (const m of r.matches) {
      if (ids.has(m.id)) errs.push(`id repetido ${m.id}`);
      ids.add(m.id);
      for (const p of [m.a, m.b]) if (p && !b.players.includes(p)) errs.push(`jugador desconocido en ${m.id}`);
      if (m.a && m.a === m.b) errs.push(`${m.id}: se enfrenta a sí mismo`);
      if (m.status === "done" && m.winner && m.winner !== m.a && m.winner !== m.b) errs.push(`${m.id}: ganador ajeno`);
      for (const s of [m.a_src, m.b_src]) if (s && (s.k === "w" || s.k === "l") && !idx.has(s.m)) errs.push(`${m.id}: origen ${s.m} no existe`);
    }
  }
  return errs;
}
