// Bot de la cola (migración 0027): cuándo juega y cómo se presenta.
//   * matches.bot = personaje {user_id, name, username, avatar, rating, level, wins, losses} (lo crea _queue_match_bot).
//   * Sus turnos los juega `match/index.ts` al atender las consultas del jugador (no hay tareas programadas): cuando el
//     turno pasa al bot se guarda en el estado `bot_at` (hora a partir de la cual puede hacer su siguiente acción) y cada
//     consulta posterior hace como mucho UNA acción del bot si ya llegó esa hora. Así el rival «piensa» un poco antes de
//     cada carta y el cliente anima cada jugada por separado, como con una persona.
// deno-lint-ignore-file no-explicit-any
import type { MatchRow, Obj, StepResult } from "./types.ts";
import { VERSUS_INTRO_S } from "./intro.ts";

// Retardos en milisegundos [mínimo, máximo] (al azar en ese intervalo).
export const BOT_DELAYS: Record<string, [number, number]> = {
  // primer turno de la partida: la carga de la mesa y la presentación «VS» (intro.ts), y luego 4-6,5 s «pensando»
  first: [4000 + VERSUS_INTRO_S * 1000, 6500 + VERSUS_INTRO_S * 1000],
  start: [2600, 4800],    // empieza su turno
  step: [1100, 2600],     // entre una acción y la siguiente dentro de su turno
  react: [1500, 3200],    // ventana de instantáneos en el turno del jugador
};
export type BotDelayKind = keyof typeof BOT_DELAYS;

export function botDelayMs(kind: BotDelayKind, rnd: () => number = Math.random): number {
  const [lo, hi] = BOT_DELAYS[kind] ?? BOT_DELAYS.step;
  return Math.round(lo + (hi - lo) * rnd());
}

export function botUser(m: Pick<MatchRow, "bot">): string | null {
  const id = m.bot && typeof m.bot === "object" ? (m.bot as Obj).user_id : null;
  return typeof id === "string" && id.length > 0 ? id : null;
}

// Partidas de grupo con bots de relleno (migración 0048): matches.bot = {group: true, bots: [personaje, ...]}.
export function botPersonas(m: Pick<MatchRow, "bot">): Obj[] {
  const list = m.bot && typeof m.bot === "object" ? (m.bot as Obj).bots : null;
  return Array.isArray(list) ? (list as Obj[]).filter((x) => x && typeof x.user_id === "string") : [];
}

// ¿Es este usuario un bot de la partida (el del duelo o uno de los de grupo)?
export function isBotId(m: Pick<MatchRow, "bot">, userId: string | null | undefined): boolean {
  if (!userId) return false;
  if (botUser(m) === userId) return true;
  return botPersonas(m).some((b) => b.user_id === userId);
}

// Personaje del bot `userId` (el único del duelo, o el suyo en una partida de grupo).
export function botPersona(m: Pick<MatchRow, "bot">, userId: string): Obj | null {
  if (botUser(m) === userId) return m.bot as Obj;
  return botPersonas(m).find((b) => b.user_id === userId) ?? null;
}

// ¿Le toca al bot de esta partida?
export function isBotTurn(m: MatchRow): boolean {
  return !m.finished && m.state?.init !== false && isBotId(m, m.turn_user);
}

// Quién actúa ahora entre los bots (y a qué hora puede): el modo lo dice con `botNext` (relevos: varias mesas a la vez); si no,
// el bot que tiene el turno. null = ninguno.
export function botNext(m: MatchRow, handler: { botNext?(state: Obj): { user: string; at: number } | null }, now: number = Date.now()): string | null {
  if (m.finished || m.state?.init === false || !m.bot) return null;
  if (handler.botNext) {
    const x = handler.botNext(m.state);
    return x && x.at <= now ? x.user : null;
  }
  return botDue(m, now) ? m.turn_user : null;
}

// ¿Puede el bot hacer ya su siguiente acción?
export function botDue(m: MatchRow, now: number = Date.now()): boolean {
  if (!isBotTurn(m)) return false;
  const at = Date.parse(String(m.state?.bot_at ?? ""));
  return !Number.isFinite(at) || at <= now;
}

// Antes de guardar un paso: si el turno queda en manos del bot, se apunta cuándo puede actuar (en el propio estado).
export function scheduleBot(m: MatchRow, step: StepResult, now: number = Date.now(), rnd: () => number = Math.random): void {
  if (!m.bot || !step.state || step.finished || !isBotId(m, step.turnUser)) return;
  let kind: BotDelayKind = "step";
  if (m.state?.init === false) kind = "first";
  else if (step.state.react && step.newTurn) kind = "react";
  else if (step.newTurn || (m.state?.react && !step.state.react)) kind = "start";
  step.state.bot_at = new Date(now + botDelayMs(kind, rnd)).toISOString();
}

// Ficha del contexto de la partida para el bot: el personaje en lugar de la cuenta interna (el cliente lo pinta como a
// cualquier rival: nombre, retrato del juego en `avatar_art`, puntuación y liga).
export function botContextPlayer(base: Obj, persona: Obj, leagueOf: (rating: number) => string): Obj {
  const rating = Number(persona.rating ?? base.rating ?? 1000);
  return {
    ...base,
    username: persona.username ?? base.username ?? null,
    display_name: persona.name ?? base.display_name ?? null,
    avatar_path: null,
    avatar_art: typeof persona.avatar === "string" ? persona.avatar : null,
    frame_item: null, title_item: null, emblem_item: null, card_back_item: null, background_item: null,
    rating,
    wins: Number(persona.wins ?? 0),
    losses: Number(persona.losses ?? 0),
    league: leagueOf(rating),
  };
}
