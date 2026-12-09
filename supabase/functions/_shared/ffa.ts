// Modo `ffa` (todos contra todos, 3-8 jugadores): usa ffa_headless.lua, que ejecuta game/logic/ffa.lua.
// Reglas (resumen; el detalle está en game/logic/ffa.lua y en ONLINE.md):
//   * turnos en orden, cada acción lleva su rival (`foe` = id de usuario); eliminación a 0 de vida; clasificación = orden
//     inverso de eliminación; guardia (tope de vida que te pueden quitar entre dos turnos tuyos); muerte súbita desde la
//     ronda `sudden_round`; plazo de turno acotado por jugadores; desconexión: 3 plazos seguidos = eliminado;
//   * el bote se reparte por puesto (80 %) y por bajas (20 %): `state.payout_user` lo lee escrow_settle (migración 0021).
// deno-lint-ignore-file no-explicit-any
import { callFfa } from "./ffa_lua.ts";

// Lista de user_id del motor Lua. Una tabla vacía de Lua llega como {} (objeto), no como []: se normaliza aquí
// (match_commit hace jsonb_array_elements_text sobre winners/losers y un objeto lo rompe).
const ids = (x: unknown): string[] => (Array.isArray(x) ? x.filter((u) => typeof u === "string") : []);
import type { ModeHandler, Obj, StepEvent, StepResult } from "./types.ts";

function toStep(raw: Obj, state: Obj | undefined): StepResult {
  if (!raw.ok) return { ok: false, error: String(raw.error ?? "internal"), message: raw.message, events: [], turnUser: null, newTurn: false, finished: false };
  const events: StepEvent[] = [];
  for (const ev of (raw.events ?? []) as Obj[]) {
    events.push({ for_user: ev.for_user ?? null, data: { kind: String(ev.kind), data: ev.data ?? {} } });
  }
  const finished = raw.finished === true;
  const step: StepResult = {
    ok: true,
    state: raw.state ?? state,
    events,
    turnUser: finished ? null : (raw.turn_user ?? null),
    newTurn: raw.new_turn === true,
    finished,
    view: raw.view,
  };
  if (finished) {
    step.result = {
      winners: ids(raw.winners),
      losers: ids(raw.losers),
      reason: String(raw.reason ?? "normal"),
      detail: raw.result,
    };
  }
  return step;
}

export const ffaHandler: ModeHandler = {
  async init(state: Obj): Promise<StepResult> {
    const input = { specs: state.specs ?? [], rules: state.rules ?? {} };
    const raw = JSON.parse(await callFfa("new_match", JSON.stringify(input)));
    return toStep(raw, undefined);
  },

  async act(state: Obj, userId: string, action: Obj): Promise<StepResult> {
    const raw = JSON.parse(await callFfa("act", JSON.stringify(state), userId, JSON.stringify(action)));
    return toStep(raw, state);
  },

  // el bot de relleno de la partida rápida (0048) hace una acción con las reglas del juego (ffa_headless.lua: H.bot_act)
  async botAct(state: Obj, userId: string): Promise<StepResult> {
    const raw = JSON.parse(await callFfa("bot_act", JSON.stringify(state), userId));
    return toStep(raw, state);
  },

  async timeout(state: Obj): Promise<StepResult> {
    const raw = JSON.parse(await callFfa("timeout", JSON.stringify(state)));
    return toStep(raw, state);
  },

  async view(state: Obj, userId: string): Promise<Obj> {
    const raw = JSON.parse(await callFfa("view", JSON.stringify(state), userId));
    if (!raw.ok) throw new Error(String(raw.error ?? "view_failed"));
    return raw.view as Obj;
  },

  // Mismo cálculo que FFA.turnSeconds (game/logic/ffa.lua): el de las normas, acotado por jugadores (3-4: 90 s, 5-6: 60 s,
  // 7-8: 45 s); el jugador que ya dejó pasar un plazo juega con 20 s como mucho.
  turnSeconds(state: Obj): number {
    const rulesSecs = Number(state.rules?.turn_seconds);
    const base = Number.isFinite(rulesSecs) ? Math.min(300, Math.max(15, rulesSecs)) : 90;
    const n = Number(state.n) || (Array.isArray(state.specs) ? state.specs.length : 4);
    const cap = n <= 4 ? 90 : n <= 6 ? 60 : 45;
    let secs = Math.min(base, cap);
    const active = Number(state.active);
    const pl = Array.isArray(state.players) && Number.isInteger(active) ? state.players[active - 1] : undefined;
    if (pl && Number(pl.timeouts) >= 1) secs = Math.min(secs, 20);
    return secs;
  },
};
