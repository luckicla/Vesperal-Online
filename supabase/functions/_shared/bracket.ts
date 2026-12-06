// Cuadros de torneo (lógica pura, sin base de datos): siembra y emparejamientos.
// Los formatos se registran en FORMATS. Hoy solo `single_elim`; el resto tienen la interfaz preparada.
import { HttpError } from "./cors.ts";

export interface BracketMatch {
  slot: number;                 // posición en la ronda (0, 1, 2...)
  a: string | null;             // jugador (null = hueco)
  b: string | null;
  match_id?: string | null;     // partida creada en `matches`
  winner?: string | null;
  status: "pending" | "playing" | "done" | "bye";
}

export interface BracketRound {
  round: number;
  matches: BracketMatch[];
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
}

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

function nextPow2(n: number): number {
  let p = 1;
  while (p < n) p *= 2;
  return p;
}

// Ronda 1 de eliminación simple: los mejores sembrados reciben «bye» si sobran huecos.
export function singleElimRound1(seeds: string[]): BracketRound {
  const size = Math.max(2, nextPow2(seeds.length));
  const order = seedOrder(size);
  const matches: BracketMatch[] = [];
  for (let i = 0; i < order.length; i += 2) {
    const a = seeds[order[i] - 1] ?? null;
    const b = seeds[order[i + 1] - 1] ?? null;
    const bye = a === null || b === null;
    matches.push({ slot: i / 2, a, b, status: bye ? "bye" : "pending", winner: bye ? (a ?? b) : null });
  }
  return { round: 1, matches };
}

// Siguiente ronda de eliminación simple a partir de los ganadores de la anterior (en orden de hueco).
export function singleElimNext(prev: BracketRound): BracketRound {
  const matches: BracketMatch[] = [];
  for (let i = 0; i < prev.matches.length; i += 2) {
    const a = prev.matches[i].winner ?? null;
    const b = prev.matches[i + 1]?.winner ?? null;
    const bye = a === null || b === null;
    matches.push({ slot: i / 2, a, b, status: bye ? "bye" : "pending", winner: bye ? (a ?? b) : null });
  }
  return { round: prev.round + 1, matches };
}

// Interfaz de un formato de torneo.
export interface TournamentFormat {
  // Primera ronda a partir de los jugadores ya sembrados.
  start(seeds: string[]): BracketRound;
  // Siguiente ronda cuando la actual está completa; null = el torneo ha terminado.
  next(bracket: Bracket): BracketRound | null;
  // Campeón cuando ha terminado.
  champion(bracket: Bracket): string | null;
}

const singleElim: TournamentFormat = {
  start: singleElimRound1,
  next(bracket) {
    const last = bracket.rounds[bracket.rounds.length - 1];
    if (last.matches.length <= 1) return null;
    return singleElimNext(last);
  },
  champion(bracket) {
    const last = bracket.rounds[bracket.rounds.length - 1];
    return last.matches.length === 1 ? (last.matches[0].winner ?? null) : null;
  },
};

// TODO(double_elim): cuadro de ganadores y de perdedores, con final y posible revancha.
// TODO(round_robin): todos contra todos; clasificación por victorias.
// TODO(swiss): rondas suizas emparejando por puntos; nº de rondas ≈ log2(jugadores).
// TODO(groups_then_elim): fase de grupos (round_robin) y luego eliminación simple con los mejores.
export const FORMATS: Record<string, TournamentFormat | undefined> = {
  single_elim: singleElim,
};

export function formatFor(name: string): TournamentFormat {
  const f = FORMATS[name];
  if (!f) throw new HttpError(501, "format_not_implemented", { format: name });
  return f;
}
