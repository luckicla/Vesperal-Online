// Motor del modo `relay` (relevos por equipos). No sabe nada de Deno ni de Supabase: recibe el motor Lua del duelo
// (`headless.lua`) y el reloj por inyección, así se puede probar entero en Node (supabase/tests/relay_sim.mjs).
// `relay.ts` lo envuelve con el motor real (wasmoon) y lo registra en `modes.ts`.
//
// REGLAS (decididas con el usuario, ver ONLINE.md §5 y supabase/README.md):
//  * Dos equipos del mismo tamaño n (n = 2..6, es decir 4 a 12 jugadores) y n mesas de duelo 1 contra 1. Cada mesa tiene
//    dos SILLAS que viven con la partida: la silla `p` es del equipo 1 y la silla `e`, del equipo 2. La silla guarda
//    todo: héroe, vida, escudo, maná, mano, mazo, descarte, póker y tablero. Quien se sienta ahí lo hereda tal cual.
//  * Una RONDA son `round_turns` turnos por silla (por defecto 2; 1-4). Las mesas juegan a la vez, cada una con su
//    reloj de turno (`turn_seconds`); al cumplir su cupo una mesa espera a las demás. Cuando todas han terminado, los
//    jugadores ROTAN: cada uno pasa a la silla que dejó un compañero suyo y continúa esa partida (el turno que ya
//    estaba empezado: su carta robada y su póker repartido incluidos).
//  * RELEVO POR RELOJ (`rotate_seconds`, por defecto 25 s; 0 = el clásico de arriba): no se espera a nadie. Cada
//    `rotate_seconds` el SERVIDOR gira a todos a la vez (aunque estés a mitad de turno): la silla conserva su partida tal
//    cual (turno empezado, ventana de instantáneos y plazo incluidos) y el que llega la continúa. Una acción ya guardada
//    cuenta; una que llega cuando el reloj ya ha vencido se descarta (`rotating`) y una que se preparó en la mesa anterior
//    también (`rotated`: el cliente manda `relevo` con cada acción). No hay mesas «hechas»: solo esperan las caídas.
//    Una RONDA son RELEVOS_POR_RONDA relevos (para puntuar con win = rounds y para el tope `rounds`). Los estados de
//    partidas empezadas antes de esto no tienen `rot_s` y siguen con el relevo clásico hasta el final.
//    Inactividad: quien tiene el turno buena parte de un relevo sin hacer nada suma un plazo (como si se le agotara).
//  * Rotación: el equipo es un anillo ordenado. Con 4 jugadores (2 mesas) el giro es fijo y alterna: una ronda se
//    mueve el equipo 1 y la siguiente el 2, así SIEMPRE cambias de rival. Con 6 o más (3+ mesas), `rotation` = `auto`
//    sortea los saltos (distintos para cada equipo y nunca 0, así todos se mueven y nadie repite rival en la misma
//    mesa); `fixed` gira el equipo 1 una mesa a la derecha y el 2 a la izquierda; `random` es siempre el sorteo.
//  * Un duelo termina cuando un héroe llega a 0 de vida: esa mesa CAE (queda cerrada para siempre) y sus dos jugadores
//    pasan al banquillo (miran y vuelven a entrar al rotar, si quedan sillas libres). Los banquillos hacen que con
//    menos mesas siga habiendo relevo.
//  * Quién gana (`win`):
//      team_hp     cada héroe empieza con team_hp / n de vida (la vida del equipo es la suma de sus héroes). Gana quien
//                  tenga más vida total al caer la última mesa o al llegar a `rounds` rondas.
//      rounds      se juegan `rounds` rondas; en cada una gana el equipo que va por delante en más mesas (a igual
//                  número, el de más vida; si sigue igual, nadie). Gana quien más rondas sume (o quien las asegure
//                  antes de tiempo). Empate a rondas: decide la vida total.
//      last_table  gana el equipo que gana la última mesa en pie. Si se llega al tope de rondas, decide la vida de
//                  los héroes que sigan vivos.
//  * Empate total: sin ganadores, el servidor devuelve las apuestas (escrow_settle sin ganadores).
//  * Apuesta por equipo: cada jugador bloquea `bet`; el bote lo reparten a partes iguales todos los miembros del equipo
//    ganador (también los del banquillo).
//  * Inactividad: un turno agotado se pasa solo (sin perder la mesa). Quien acumula 2 plazos seguidos pasa a 6 s de plazo
//    para no frenar a los demás. Nadie puede rendirse por su cuenta.
//  * Concurrencia: varios jugadores actúan a la vez sobre la misma fila `matches` (control de versión). El cliente reintenta
//    tras `version_mismatch` con la versión que devuelve el servidor.
// deno-lint-ignore-file no-explicit-any
import { VERSUS_INTRO_S } from "./intro.ts";
import { botDelayMs } from "./bot.ts";
import type { ModeHandler, Obj, StepEvent, StepResult } from "./types.ts";

export type LuaCall = (fn: "new_match" | "act" | "timeout" | "view" | "bot_act", ...args: string[]) => Promise<string>;

export interface RelayDeps {
  lua: LuaCall;
  now(): number;          // ms
  random(): number;       // [0, 1)
}

type Side = "p" | "e";
const SIDES: Side[] = ["p", "e"];
const other = (s: Side): Side => (s === "p" ? "e" : "p");

export const WIN_MODES = ["team_hp", "rounds", "last_table"] as const;
const ROTATION_GRACE_S = 8;        // margen tras girar (la animación)
const FIRST_GRACE_S = 20 + VERSUS_INTRO_S;   // primer plazo: carga de la mesa + presentación «VS» (intro.ts)
const AFK_AFTER = 2;               // plazos seguidos
const AFK_TURN_S = 6;
const MAX_EVENTS_PER_STEP = 4000;
const REACT_S = 12;                // ventana de instantáneos del rival (headless.lua, REACT_SECONDS)
// relevo por reloj
export const ROT_DEFAULT_S = 25;   // si la sala no dice nada (partidas nuevas)
export const ROT_MIN_S = 15;
export const ROT_MAX_S = 90;
export const ROT_ANIM_S = 2;       // lo que dura la animación del giro: el reloj del siguiente relevo empieza después
export const RELEVOS_POR_RONDA = 3;
const IDLE_SHARE = 0.6;            // parte del relevo con el turno sin actuar que cuenta como plazo agotado

interface RTable {
  idx: number;
  duel: Obj;                       // estado de Lua del duelo (opaco; solo lo toca headless.lua)
  open: boolean;                   // false = el duelo terminó (la mesa cayó)
  done: boolean;                   // cumplió los turnos de la ronda y espera a las demás
  turns: { p: number; e: number }; // turnos terminados por silla en esta ronda
  bot_at?: number | null;          // ms: cuándo puede actuar el bot que tiene el turno en esta mesa (partida rápida, 0048)
  pending_end?: Side | null;       // terminó su turno y el rival tiene abierta la ventana de instantáneos (aún no cuenta)
  deadline: number | null;         // ms (reloj del turno de la mesa)
  turn_since?: number;             // ms: desde cuándo se espera a la silla que tiene el turno (inactividad por relevo)
  winner: Side | null;
  closed_round: number | null;
  pub: Obj;                        // resumen público (se refresca tras cada cambio)
}

interface RState {
  mode: "relay";
  v: 1;
  init: true;
  rules: Obj;
  win: string;
  n: number;                       // jugadores por equipo = mesas
  max_rounds: number;
  round_turns: number;
  turn_s: number;
  rotation: string;
  names: [string | null, string | null];
  rings: [string[], string[]];     // anillo de cada equipo: rings[t][i] está en la i-ésima mesa abierta; el resto, banquillo
  tables: RTable[];
  round: number;
  round_wins: [number, number];
  last_closed_team: 0 | 1 | 2;
  afk: Record<string, number>;
  rotation_log: Obj | null;
  rot_s?: number;                  // relevo por reloj: segundos entre giros (0 o ausente = relevo clásico por turnos)
  rot_at?: number | null;          // ms del próximo giro (relevo por reloj)
  relevo?: number;                 // giros hechos + 1 (ausente en estados antiguos: vale `round`)
  bots?: string[];                 // bots de relleno de la partida rápida (0048): juegan solos, una acción por consulta
  bot_at?: string | null;          // ISO: la hora más próxima a la que algún bot puede actuar (para el long-polling)
  acted?: Record<string, number>;  // quién ha actuado en este relevo
  over: boolean;
  winner_team: 0 | 1 | 2;
  result: Obj | null;
}

// ---------------------------------------------------------------------------------------------
// Utilidades
// ---------------------------------------------------------------------------------------------
function clampInt(v: unknown, lo: number, hi: number, def: number): number {
  const n = Number(v);
  if (!Number.isFinite(n)) return def;
  return Math.min(hi, Math.max(lo, Math.round(n)));
}

function fail(error: string, message?: string): StepResult {
  return { ok: false, error, message, events: [], turnUser: null, newTurn: false, finished: false };
}

// Los carriles del motor Lua llegan como array o como objeto con claves «#n»: se dejan en 4 huecos (unidad o false).
export function laneArray(lanes: any): any[] {
  const out: any[] = [false, false, false, false];
  if (Array.isArray(lanes)) {
    lanes.forEach((u, i) => { if (u && i < 4) out[i] = u; });
  } else if (lanes && typeof lanes === "object") {
    for (const k of Object.keys(lanes)) {
      const m = /^#?(\d+)$/.exec(k);
      if (m) { const i = Number(m[1]); if (i >= 1 && i <= 4 && lanes[k]) out[i - 1] = lanes[k]; }
    }
  }
  return out;
}

function tinyUnit(u: any): any {
  if (!u) return false;
  return { id: u.id, uid: u.uid, atk: u.atk, hp: u.hp, max: u.max, up: !!u.up, stun: !!u.stun, sick: !!u.sick, aegis: !!u.aegis };
}

// Parte de la vista de una silla que puede ver cualquiera (sin mano ni mazo).
function publicSide(sv: any, deck: string): Obj {
  return {
    hp: sv.hp, max: sv.max, shield: sv.shield, mana: sv.mana, cap: sv.cap, turns: sv.turns,
    handCount: sv.handCount, deckCount: sv.deckCount, deck,
    pokerUsed: !!sv.poker?.used,
    lanes: laneArray(sv.lanes).map(tinyUnit),
  };
}

function userOf(t: RTable, side: Side): string {
  return String(t.duel?.players?.[side]?.user_id ?? "");
}

function sideOfUser(t: RTable, userId: string): Side | null {
  if (userOf(t, "p") === userId) return "p";
  if (userOf(t, "e") === userId) return "e";
  return null;
}

function teamIdx(side: Side): 0 | 1 { return side === "p" ? 0 : 1; }

// Segundos entre relevos de las normas: ausente = ROT_DEFAULT_S, 0 (o menos) = clásico, el resto se recorta a 15-90.
export function rotSeconds(rules: Obj | null | undefined): number {
  const v = rules?.rotate_seconds;
  if (v === undefined || v === null) return ROT_DEFAULT_S;
  const n = Number(v);
  if (!Number.isFinite(n)) return ROT_DEFAULT_S;
  if (n <= 0) return 0;
  return clampInt(n, ROT_MIN_S, ROT_MAX_S, ROT_DEFAULT_S);
}

const timed = (s: RState): boolean => (s.rot_s ?? 0) > 0;
const relevoOf = (s: RState): number => s.relevo ?? s.round;

function heroHp(t: RTable, side: Side): number {
  return Math.max(0, Number(t.pub?.[side]?.hp ?? 0));
}

// ---------------------------------------------------------------------------------------------
// Motor
// ---------------------------------------------------------------------------------------------
export function createRelayHandler(deps: RelayDeps): ModeHandler & { engine: true } {
  const parse = (txt: string): Obj => JSON.parse(txt);

  const rnd = (n: number): number => Math.floor(deps.random() * n);       // 0..n-1
  function shuffle<T>(a: T[]): T[] {
    const b = a.slice();
    for (let i = b.length - 1; i > 0; i--) { const j = rnd(i + 1); [b[i], b[j]] = [b[j], b[i]]; }
    return b;
  }

  // Filas de match_events de un evento de una mesa: los públicos van a los dos ocupantes de esa mesa (no a todo el
  // mundo: cada cliente solo recibe lo de su mesa); los privados, solo a quien corresponden.
  function tableRows(t: RTable, evs: Obj[]): StepEvent[] {
    const rows: StepEvent[] = [];
    for (const ev of evs) {
      const data = { ...(ev.data && typeof ev.data === "object" && !Array.isArray(ev.data) ? ev.data : {}), table: t.idx };
      // `s` = cambios del tablero en ese evento (headless.lua): el cliente anima la mesa con el combate del juego
      const payload: { kind: string; data: unknown; s?: unknown } = { kind: String(ev.kind), data };
      if (ev.s && typeof ev.s === "object") payload.s = ev.s;
      if (ev.for_side === "p" || ev.for_side === "e") {
        rows.push({ for_user: userOf(t, ev.for_side as Side), data: payload });
      } else {
        rows.push({ for_user: userOf(t, "p"), data: payload });
        rows.push({ for_user: userOf(t, "e"), data: payload });
      }
    }
    return rows;
  }

  const pubRow = (kind: string, data: Obj): StepEvent => ({ for_user: null, data: { kind, data } });

  async function refreshPub(t: RTable): Promise<void> {
    const raw = parse(await deps.lua("view", JSON.stringify(t.duel), userOf(t, "p")));
    if (!raw.ok) throw new Error("view_failed:" + String(raw.error));
    const v = raw.view;
    const sp = t.duel?.specs?.p?.deck ?? "starter";
    const se = t.duel?.specs?.e?.deck ?? "starter";
    // turn = de quién se espera la acción (el activo o, en la ventana de instantáneos, el rival que responde)
    t.pub = { p: publicSide(v.sides.p, sp), e: publicSide(v.sides.e, se), active: v.active, turn: v.turn ?? v.active,
              react: !!v.react, over: !!v.over };
  }

  function afkSeconds(s: RState, userId: string): number {
    return (s.afk[userId] ?? 0) >= AFK_AFTER ? AFK_TURN_S : s.turn_s;
  }

  // Plazo del turno de la silla que juega ahora en esa mesa.
  function setDeadline(s: RState, t: RTable, extraS = 0): void {
    const side: Side = awaitedSide(t);
    const secs = t.pub?.react ? Math.min(REACT_S, afkSeconds(s, userOf(t, side))) : afkSeconds(s, userOf(t, side));
    t.deadline = deps.now() + (secs + extraS) * 1000;
    t.turn_since = deps.now() + extraS * 1000;
  }
  const awaitedSide = (t: RTable): Side => ((t.pub?.turn ?? t.pub?.active) === "e" ? "e" : "p");

  function bump(arr: string[], user: string): void {
    const i = arr.indexOf(user);
    if (i >= 0) { arr.splice(i, 1); arr.push(user); }
  }

  const openTables = (s: RState): RTable[] => s.tables.filter((t) => t.open);

  function teamHp(s: RState, team: 0 | 1, onlyOpen = false): number {
    let sum = 0;
    for (const t of s.tables) {
      if (onlyOpen && !t.open) continue;
      sum += heroHp(t, team === 0 ? "p" : "e");
    }
    return sum;
  }

  // ---- fin de ronda / rotación / fin de partida ------------------------------------------------------------
  function pickOffsets(s: RState): [number, number] {
    const n = s.n;
    let mode = s.rotation;
    if (mode === "auto") mode = n <= 2 ? "fixed" : "random";
    if (n <= 2) return relevoOf(s) % 2 === 1 ? [1, 0] : [0, 1];   // con 2 mesas se mueve un equipo cada relevo
    if (mode === "fixed") return [1, n - 1];
    const d1 = 1 + rnd(n - 1);
    let d2 = 1 + rnd(n - 2);
    if (d2 >= d1) d2++;
    return [d1, d2];
  }

  // newRound = el giro abre ronda nueva (siempre en el clásico; cada RELEVOS_POR_RONDA relevos con el reloj).
  function rotate(s: RState, events: StepEvent[], newRound = true): void {
    const open = openTables(s);
    const m = open.length;
    const before = new Map<string, number>();             // usuario -> mesa donde estaba sentado
    const prevOcc = new Map<string, string>();           // "mesa:silla" -> usuario que la ocupaba
    for (const t of open) for (const side of SIDES) {
      before.set(userOf(t, side), t.idx);
      prevOcc.set(`${t.idx}:${side}`, userOf(t, side));
    }
    const [d1, d2] = pickOffsets(s);
    const offs = [d1, d2];
    const moves: Obj[] = [];
    for (let team = 0; team < 2; team++) {
      const ring = s.rings[team];
      const d = offs[team] % ring.length;
      s.rings[team] = ring.slice(d).concat(ring.slice(0, d));
    }
    for (let i = 0; i < m; i++) {
      const t = open[i];
      for (const side of SIDES) {
        const user = s.rings[teamIdx(side)][i];
        t.duel.players[side].user_id = user;
        const fromTable = before.has(user) ? before.get(user)! : null;
        moves.push({ user_id: user, team: teamIdx(side) + 1, side, to_table: t.idx, from_table: fromTable,
                     from_user: prevOcc.get(`${t.idx}:${side}`) ?? null, bench: false });
      }
    }
    for (let team = 0; team < 2; team++) {
      for (let i = m; i < s.rings[team].length; i++) {
        const user = s.rings[team][i];
        moves.push({ user_id: user, team: team + 1, side: team === 0 ? "p" : "e", to_table: null,
                     from_table: before.has(user) ? before.get(user)! : null, from_user: null, bench: true });
      }
    }
    const cur = relevoOf(s);                              // antes de girar (estados antiguos: la ronda)
    if (newRound) s.round += 1;
    s.relevo = cur + 1;                                   // en el clásico sigue siendo igual a la ronda
    s.rotation_log = { round: s.round, relevo: s.relevo, moves };
    for (const t of open) {
      t.turns = { p: 0, e: 0 };
      t.done = false;
    }
    events.push(pubRow("rotate", { round: s.round, relevo: s.relevo, timed: timed(s), offsets: offs, moves }));
  }

  // Gana la mesa `t` el equipo (1|2) de la silla ganadora
  function tableTeam(t: RTable): 0 | 1 | 2 { return t.winner ? (t.winner === "p" ? 1 : 2) : 0; }

  // Puntos de la ronda (modo rounds): mesas en las que cada equipo va por delante
  function scoreRound(s: RState): Obj {
    const pts = [0, 0];
    const hp = [0, 0];
    for (const t of s.tables) {
      if (!t.open && t.closed_round !== s.round) continue;
      const a = heroHp(t, "p"), b = heroHp(t, "e");
      hp[0] += a; hp[1] += b;
      if (a > b) pts[0]++; else if (b > a) pts[1]++;
    }
    let winner = 0;
    if (pts[0] !== pts[1]) winner = pts[0] > pts[1] ? 1 : 2;
    else if (hp[0] !== hp[1]) winner = hp[0] > hp[1] ? 1 : 2;
    return { points: pts, hp, winner };
  }

  function decide(s: RState, reason: string): { team: 0 | 1 | 2; why: string } {
    const cmp = (a: number, b: number): 0 | 1 | 2 => (a === b ? 0 : a > b ? 1 : 2);
    const open = openTables(s).length;
    if (s.win === "last_table") {
      if (open === 0 && s.last_closed_team) return { team: s.last_closed_team, why: "last_table" };
      const byOpen = cmp(teamHp(s, 0, true), teamHp(s, 1, true));
      return { team: byOpen || cmp(teamHp(s, 0), teamHp(s, 1)), why: "round_cap" };
    }
    if (s.win === "rounds") {
      const byRounds = cmp(s.round_wins[0], s.round_wins[1]);
      if (byRounds) return { team: byRounds, why: reason === "clinched" ? "rounds_clinched" : "rounds" };
      return { team: cmp(teamHp(s, 0), teamHp(s, 1)), why: "rounds_tiebreak_hp" };
    }
    return { team: cmp(teamHp(s, 0), teamHp(s, 1)), why: reason === "all_closed" ? "team_hp" : "round_cap" };
  }

  function finish(s: RState, events: StepEvent[], team: 0 | 1 | 2, why: string): void {
    s.over = true;
    s.winner_team = team;
    s.rot_at = null;
    for (const t of s.tables) { t.deadline = null; t.done = true; }
    s.result = { winner_team: team, reason: why, round: s.round, round_wins: s.round_wins.slice(),
                 hp: [teamHp(s, 0), teamHp(s, 1)], draw: team === 0 };
    events.push(pubRow("match_end", { ...s.result }));
  }

  // Termina la ronda: puntúa, mira si acaba la partida y, si no, rota e inicia la siguiente.
  async function endRound(s: RState, events: StepEvent[]): Promise<void> {
    const sc = scoreRound(s);
    if (s.win === "rounds" && sc.winner) s.round_wins[sc.winner - 1]++;
    events.push(pubRow("round_end", {
      round: s.round, points: sc.points, hp: [teamHp(s, 0), teamHp(s, 1)], round_winner: sc.winner,
      round_wins: s.round_wins.slice(), open_tables: openTables(s).length,
    }));
    let verdict: { team: 0 | 1 | 2; why: string } | null = null;
    if (openTables(s).length === 0) verdict = decide(s, "all_closed");
    else if (s.win === "rounds" && Math.max(...s.round_wins) * 2 > s.max_rounds) verdict = decide(s, "clinched");
    else if (s.round >= s.max_rounds) verdict = decide(s, "round_cap");
    if (verdict) { finish(s, events, verdict.team, verdict.why); return; }
    rotate(s, events);
    await afterRotate(s);
    events.push(pubRow("round_start", { round: s.round, max_rounds: s.max_rounds }));
  }

  // Tras girar: vista pública de cada mesa y plazo nuevo para quien llega (con margen para la animación).
  async function afterRotate(s: RState): Promise<void> {
    const grace = timed(s) ? ROT_ANIM_S : ROTATION_GRACE_S;
    for (const t of openTables(s)) {
      await refreshPub(t);
      setDeadline(s, t, grace);
    }
    if (timed(s)) {
      s.rot_at = deps.now() + (ROT_ANIM_S + (s.rot_s ?? ROT_DEFAULT_S)) * 1000;
      s.acted = {};
    }
  }

  // Relevo por reloj: venció `rot_at`. Quien tuvo el turno buena parte del relevo sin actuar suma un plazo; después se
  // gira a todos (y, si toca, se cierra la ronda: puntuación, fin de partida o ronda nueva).
  async function clockRelevo(s: RState, events: StepEvent[]): Promise<void> {
    const now = deps.now();
    const idleMs = Math.min(s.turn_s, s.rot_s ?? ROT_DEFAULT_S) * IDLE_SHARE * 1000;
    for (const t of openTables(s)) {
      const u = userOf(t, awaitedSide(t));
      if (!s.acted?.[u] && now - (t.turn_since ?? now) >= idleMs) s.afk[u] = (s.afk[u] ?? 0) + 1;
    }
    events.push(pubRow("relevo_end", { relevo: relevoOf(s), round: s.round }));
    if (relevoOf(s) % RELEVOS_POR_RONDA === 0) { await endRound(s, events); return; }
    rotate(s, events, false);
    await afterRotate(s);
  }

  // ¿Han terminado todas las mesas abiertas? Entonces se cierra la ronda. Con el reloj solo se cierra antes de tiempo
  // si han caído todas (el giro lo hace clockRelevo).
  async function settle(s: RState, events: StepEvent[]): Promise<void> {
    if (s.over) return;
    const open = openTables(s);
    if (timed(s)) { if (open.length === 0) await endRound(s, events); return; }
    if (open.length === 0 || open.every((t) => t.done)) await endRound(s, events);
  }

  function closeTable(s: RState, t: RTable, out: Obj, events: StepEvent[]): void {
    const winner: Side = out.result?.winner === "e" ? "e" : "p";
    t.open = false;
    t.done = true;
    t.deadline = null;
    t.winner = winner;
    t.closed_round = s.round;
    s.last_closed_team = winner === "p" ? 1 : 2;
    // los dos ocupantes pasan al banquillo: al final de su anillo (mantiene alineados anillo y mesas abiertas)
    bump(s.rings[0], userOf(t, "p"));
    bump(s.rings[1], userOf(t, "e"));
    events.push(pubRow("table_closed", {
      table: t.idx, winner_side: winner, winner_team: winner === "p" ? 1 : 2,
      winner_user: userOf(t, winner), loser_user: userOf(t, other(winner)),
      reason: String(out.result?.reason ?? "normal"), round: s.round,
    }));
  }

  // Aplica el resultado de una acción de Lua en una mesa (acción de un jugador o plazo agotado).
  async function applyOutcome(s: RState, t: RTable, key: Side, actionType: string, out: Obj, events: StepEvent[]): Promise<void> {
    t.duel = out.state;
    events.push(...tableRows(t, out.events ?? []));
    if (out.finished) {
      await refreshPub(t);
      closeTable(s, t, out, events);
      return;
    }
    await refreshPub(t);
    // Un turno cuenta cuando de verdad pasa al rival: si al terminarlo se abre la ventana de instantáneos, se cuenta al
    // cerrarse (respuesta, «no responder» o plazo). Así una mesa nunca queda «hecha» con la ventana abierta.
    let ended: Side | null = null;
    if (actionType === "end_turn") {
      if (out.react) t.pending_end = key; else ended = key;
    } else if (t.pending_end && !out.react) {
      ended = t.pending_end;
      t.pending_end = null;
    }
    if (ended) {
      t.turns[ended] += 1;
      if (!timed(s) && t.turns.p >= s.round_turns && t.turns.e >= s.round_turns) {
        t.done = true;
        t.deadline = null;
        events.push(pubRow("table_done", { table: t.idx, round: s.round }));
        return;
      }
    }
    if (out.new_turn || ended || actionType === "end_turn") setDeadline(s, t);
  }

  // Bots de relleno: en cada mesa abierta donde le toque a un bot se apunta cuándo puede actuar (con retardo como en el duelo);
  // donde no, se borra. `s.bot_at` = la más próxima (el long-polling despierta entonces).
  function scheduleBots(s: RState): void {
    if (!s.bots || s.bots.length === 0) return;
    let min = Infinity;
    for (const t of s.tables) {
      const who = t.open && !t.done && !s.over ? userOf(t, awaitedSide(t)) : null;
      if (!who || !s.bots.includes(who)) { t.bot_at = null; continue; }
      if (t.bot_at == null) {
        const first = !t.turns || (t.turns.p + t.turns.e === 0 && s.round === 1 && relevoOf(s) === 1);
        t.bot_at = deps.now() + botDelayMs(first ? "first" : t.pub?.react ? "react" : "step", deps.random);
      }
      min = Math.min(min, t.bot_at);
    }
    s.bot_at = Number.isFinite(min) ? new Date(min).toISOString() : null;
  }

  function stepResult(s: RState, events: StepEvent[]): StepResult {
    scheduleBots(s);
    if (events.length > MAX_EVENTS_PER_STEP) events.length = MAX_EVENTS_PER_STEP;
    const res: StepResult = { ok: true, state: s as unknown as Obj, events, turnUser: null, newTurn: true, finished: s.over };
    if (s.over) {
      const winTeam = s.winner_team;
      const all = (team: 0 | 1) => s.rings[team].slice();
      res.result = {
        winners: winTeam === 0 ? [] : all(winTeam === 1 ? 0 : 1),
        losers: winTeam === 0 ? [] : all(winTeam === 1 ? 1 : 0),
        reason: String(s.result?.reason ?? "normal"),
        detail: s.result,
      };
    }
    return res;
  }

  // ---- vista ----------------------------------------------------------------------------------------------
  function deadlineIn(t: RTable): number | null {
    return t.deadline === null ? null : Math.max(0, Math.round((t.deadline - deps.now()) / 100) / 10);
  }

  function tableView(s: RState, t: RTable): Obj {
    return {
      idx: t.idx, open: t.open, done: t.done, winner: t.winner, closed_round: t.closed_round,
      active: t.pub?.active ?? "p", turn: t.pub?.turn ?? t.pub?.active ?? "p", react: !!t.pub?.react,
      turns: { ...t.turns }, deadline_in: deadlineIn(t),
      p: { user_id: userOf(t, "p"), afk: (s.afk[userOf(t, "p")] ?? 0) >= AFK_AFTER, ...t.pub.p },
      e: { user_id: userOf(t, "e"), afk: (s.afk[userOf(t, "e")] ?? 0) >= AFK_AFTER, ...t.pub.e },
    };
  }

  function seating(s: RState): Map<string, { table: number | null; side: Side }> {
    const map = new Map<string, { table: number | null; side: Side }>();
    for (const t of s.tables) {
      if (!t.open) continue;
      for (const side of SIDES) map.set(userOf(t, side), { table: t.idx, side });
    }
    for (let team = 0; team < 2; team++) {
      for (const u of s.rings[team]) if (!map.has(u)) map.set(u, { table: null, side: team === 0 ? "p" : "e" });
    }
    return map;
  }

  const handler = {
    engine: true as const,

    async init(state: Obj): Promise<StepResult> {
      const specs: Obj[] = Array.isArray(state.specs) ? state.specs : [];
      const rules: Obj = state.rules ?? {};
      const t1 = specs.filter((x) => Number(x.team) === 1).sort((a, b) => a.seat - b.seat);
      const t2 = shuffle(specs.filter((x) => Number(x.team) === 2).sort((a, b) => a.seat - b.seat));
      const n = t1.length;
      if (specs.length < 4 || n !== t2.length || n * 2 !== specs.length || n > 6) return fail("invalid_teams");
      const win = WIN_MODES.includes(rules.win) ? String(rules.win) : "team_hp";
      const teamHpRule = clampInt(rules.team_hp, 20, 400, 80);
      const heroHpEach = win === "team_hp" ? Math.max(5, Math.floor(teamHpRule / n)) : null;
      const names: [string | null, string | null] = [
        typeof rules.team_names?.[0] === "string" && rules.team_names[0] ? String(rules.team_names[0]) : null,
        typeof rules.team_names?.[1] === "string" && rules.team_names[1] ? String(rules.team_names[1]) : null,
      ];
      const s: RState = {
        mode: "relay", v: 1, init: true, rules, win, n,
        max_rounds: clampInt(rules.rounds, 1, 20, 5),
        round_turns: clampInt(rules.round_turns, 1, 4, 2),
        turn_s: clampInt(rules.turn_seconds, 15, 300, 90),
        rotation: ["auto", "fixed", "random"].includes(rules.rotation) ? String(rules.rotation) : "auto",
        names, rings: [t1.map((x) => String(x.user_id)), t2.map((x) => String(x.user_id))],
        tables: [], round: 1, round_wins: [0, 0], last_closed_team: 0, afk: {}, rotation_log: null,
        rot_s: rotSeconds(rules), rot_at: null, relevo: 1, acted: {},
        bots: specs.filter((x) => x.bot).map((x) => String(x.user_id)),
        over: false, winner_team: 0, result: null,
      };
      if (timed(s)) s.rot_at = deps.now() + (FIRST_GRACE_S + (s.rot_s ?? ROT_DEFAULT_S)) * 1000;
      const events: StepEvent[] = [];
      for (let i = 0; i < n; i++) {
        const a = { ...t1[i] }, b = { ...t2[i] };
        if (heroHpEach !== null) { a.hp = heroHpEach; b.hp = heroHpEach; }
        const raw = parse(await deps.lua("new_match", JSON.stringify({ specs: [a, b], rules: { best_of: 1 } })));
        if (!raw.ok) return fail(String(raw.error ?? "init_failed"), raw.message);
        const t: RTable = {
          idx: i, duel: raw.state, open: true, done: false, turns: { p: 0, e: 0 }, deadline: null,
          winner: null, closed_round: null, pub: {},
        };
        await refreshPub(t);
        setDeadline(s, t, FIRST_GRACE_S);
        s.tables.push(t);
        events.push(...tableRows(t, raw.events ?? []));
      }
      events.push(pubRow("relay_start", {
        win, tables: n, max_rounds: s.max_rounds, round_turns: s.round_turns, names,
        rot_every: s.rot_s ?? 0, relevos_per_round: timed(s) ? RELEVOS_POR_RONDA : 1,
        seats: s.tables.map((t) => ({ table: t.idx, p: userOf(t, "p"), e: userOf(t, "e") })),
      }));
      events.push(pubRow("round_start", { round: 1, max_rounds: s.max_rounds }));
      return stepResult(s, events);
    },

    async act(state: Obj, userId: string, action: Obj): Promise<StepResult> {
      const s = structuredClone(state) as unknown as RState;
      if (s.over) return fail("match_over");
      const seat = seating(s).get(userId);
      if (!seat) return fail("not_a_player");
      if (seat.table === null) return fail("not_seated", "Estás en el banquillo: espera a la rotación.");
      const t = s.tables[seat.table];
      const type = String(action.type ?? "");
      if (type === "surrender") return fail("surrender_not_allowed");
      if (!t.open) return fail("table_closed");
      if (t.done) return fail("table_waiting", "Tu mesa ya ha jugado esta ronda: espera a las demás.");
      // la acción se preparó en otra mesa (antes de un giro) o llega con el reloj del relevo ya vencido: se descarta
      const stamp = action.relevo;
      if (stamp !== undefined && stamp !== null && Number(stamp) !== relevoOf(s)) {
        return fail("rotated", "Ha habido relevo: esa acción era de tu mesa anterior.");
      }
      if (timed(s) && s.rot_at != null && deps.now() >= s.rot_at) return fail("rotating", "¡Relevo! Esa acción llegó tarde.");
      const clean: Obj = { ...action };
      delete clean.relevo;
      const out = parse(await deps.lua("act", JSON.stringify(t.duel), userId, JSON.stringify(clean)));
      if (!out.ok) return fail(String(out.error ?? "invalid_action"), out.message);
      s.afk[userId] = 0;
      if (timed(s)) (s.acted ??= {})[userId] = 1;
      const events: StepEvent[] = [];
      await applyOutcome(s, t, seat.side, type, out, events);
      await settle(s, events);
      return stepResult(s, events);
    },

    // Bots de relleno (0048): el siguiente que puede actuar (el de la mesa con la hora más temprana) y a qué hora.
    botNext(state: Obj): { user: string; at: number } | null {
      const s = state as unknown as RState;
      if (s.over || !s.bots || s.bots.length === 0) return null;
      let best: { user: string; at: number } | null = null;
      for (const t of s.tables) {
        if (!t.open || t.done) continue;
        const who = userOf(t, awaitedSide(t));
        if (!s.bots.includes(who)) continue;
        const at = typeof t.bot_at === "number" ? t.bot_at : 0;
        if (!best || at < best.at) best = { user: who, at };
      }
      return best;
    },

    // Una acción del bot `userId` en la mesa donde ahora le toca (headless.lua: bot_act).
    async botAct(state: Obj, userId: string): Promise<StepResult> {
      const s = structuredClone(state) as unknown as RState;
      if (s.over) return fail("match_over");
      const seat = seating(s).get(userId);
      if (!seat || seat.table === null) return fail("not_seated");
      const t = s.tables[seat.table];
      if (!t.open || t.done || awaitedSide(t) !== seat.side) return fail("not_your_turn");
      const out = parse(await deps.lua("bot_act", JSON.stringify(t.duel), userId));
      if (!out.ok) return fail(String(out.error ?? "bot_failed"), out.message);
      s.afk[userId] = 0;
      t.bot_at = null;
      const events: StepEvent[] = [];
      await applyOutcome(s, t, seat.side, String(out.bot_action?.type ?? "end_turn"), out, events);
      await settle(s, events);
      const res = stepResult(s, events);
      return res;
    },

    async timeout(state: Obj): Promise<StepResult> {
      const s = structuredClone(state) as unknown as RState;
      if (s.over) return stepResult(s, []);
      const events: StepEvent[] = [];
      const now = deps.now();
      const due = s.tables.filter((t) => t.open && !t.done && t.deadline !== null && t.deadline <= now + 1500);
      for (const t of due) {
        if (s.over || !t.open || t.done) continue;
        if (t.pub?.react) {
          // vence la ventana de instantáneos: se cierra sin penalización y ataca quien terminó el turno
          const out = parse(await deps.lua("timeout", JSON.stringify(t.duel)));
          if (!out.ok) { t.deadline = deps.now() + REACT_S * 1000; continue; }
          await applyOutcome(s, t, awaitedSide(t), "react_timeout", out, events);
          continue;
        }
        const key: Side = t.pub?.active === "e" ? "e" : "p";
        const user = userOf(t, key);
        s.afk[user] = (s.afk[user] ?? 0) + 1;
        events.push(...tableRows(t, [{ kind: "timeout", data: { side: key, user_id: user, count: s.afk[user] } }]));
        const out = parse(await deps.lua("act", JSON.stringify(t.duel), user, JSON.stringify({ type: "end_turn" })));
        if (!out.ok) {
          t.deadline = deps.now() + s.turn_s * 1000;     // no debería pasar: se vuelve a intentar más tarde
          continue;
        }
        await applyOutcome(s, t, key, "end_turn", out, events);
      }
      await settle(s, events);
      // relevo por reloj: lo decide el servidor (el cliente solo anima la cuenta atrás y el giro)
      if (!s.over && timed(s) && s.rot_at != null && s.rot_at <= deps.now() + 250) await clockRelevo(s, events);
      return stepResult(s, events);
    },

    async view(state: Obj, userId: string): Promise<Obj> {
      const s = state as unknown as RState;
      const seats = seating(s);
      const me = seats.get(userId);
      const team = me ? teamIdx(me.side) + 1 : 0;
      const names = s.names;
      const teams = [0, 1].map((ti) => {
        const members = s.rings[ti].map((u) => {
          const st = seats.get(u);
          return { user_id: u, table: st?.table ?? null, side: ti === 0 ? "p" : "e", bench: st?.table == null,
                   afk: (s.afk[u] ?? 0) >= AFK_AFTER };
        });
        return {
          team: ti + 1, name: names[ti], hp: teamHp(s, ti as 0 | 1), hp_open: teamHp(s, ti as 0 | 1, true),
          rounds_won: s.round_wins[ti], members,
          tables_alive: openTables(s).length,
        };
      });
      const tables = s.tables.map((t) => tableView(s, t));
      let my: Obj | null = null;
      if (me && me.table !== null) {
        const t = s.tables[me.table];
        const raw = parse(await deps.lua("view", JSON.stringify(t.duel), userId));
        if (!raw.ok) throw new Error("view_failed:" + String(raw.error));
        const v = raw.view;
        for (const sd of SIDES) if (v.sides?.[sd]) v.sides[sd].lanes = laneArray(v.sides[sd].lanes);
        const frozen = !t.open || t.done || s.over;
        if (frozen) delete v.options;
        let inherited: Obj | null = null;
        const log = s.rotation_log;
        if (log && (log.relevo ?? log.round) === relevoOf(s)) {
          const mv = (log.moves as Obj[]).find((x) => x.user_id === userId && x.to_table === me.table);
          if (mv && mv.from_user && mv.from_user !== userId) {
            inherited = { round: s.round, relevo: relevoOf(s), from_user: mv.from_user, from_table: mv.from_table, table: me.table };
          }
        }
        my = { table: me.table, side: me.side, can_act: !frozen && (v.turn ?? v.active) === me.side, frozen, inherited, view: v };
      }
      return {
        v: 1, mode: "relay", you: userId, team, side: me?.side ?? null, bench: !!me && me.table === null,
        over: s.over, winner_team: s.winner_team, result: s.result,
        win: s.win, n: s.n, round: s.round, max_rounds: s.max_rounds, round_turns: s.round_turns,
        // relevo por reloj: timed, cada cuántos segundos, cuánto falta (s, con décimas) y relevos por ronda
        timed: timed(s), relevo: relevoOf(s), rot_every: s.rot_s ?? 0, relevos_per_round: timed(s) ? RELEVOS_POR_RONDA : 1,
        rot_in: timed(s) && !s.over && s.rot_at != null ? Math.max(0, Math.round((s.rot_at - deps.now()) / 100) / 10) : null,
        rotation: s.rotation, rotation_log: s.rotation_log, rules: s.rules,
        teams, tables, my,
      };
    },

    // Plazo de la partida = el de la mesa que antes vence o el del próximo relevo (index.ts suma ese plazo a «ahora» tras cada paso).
    // Instante exacto del mismo plazo (index.ts lo prefiere: así el relevo no se retrasa por redondear a segundos).
    deadlineAt(state: Obj): number | null {
      const s = state as unknown as RState;
      if (s.over) return null;
      let min = Infinity;
      for (const t of s.tables) if (t.open && !t.done && t.deadline !== null) min = Math.min(min, t.deadline);
      if (timed(s) && s.rot_at != null) min = Math.min(min, s.rot_at);
      return Number.isFinite(min) ? min : null;
    },

    turnSeconds(state: Obj): number {
      const s = state as unknown as RState;
      const now = deps.now();
      let min = Infinity;
      for (const t of s.tables) if (t.open && !t.done && t.deadline !== null) min = Math.min(min, t.deadline);
      if (!s.over && timed(s) && s.rot_at != null) min = Math.min(min, s.rot_at);      // el próximo relevo también es un plazo
      if (!Number.isFinite(min)) return 60;
      return Math.max(1, Math.ceil((min - now) / 1000));
    },
  };
  return handler;
}
