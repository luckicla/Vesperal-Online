// Modo `duel` (y `ranked`, que es el mismo duelo con normas fijas): usa el motor Lua de headless.lua.
// deno-lint-ignore-file no-explicit-any
import { callLua } from "./lua.ts";
import type { ModeHandler, Obj, StepEvent, StepResult } from "./types.ts";

export const REACT_SECONDS = 12;   // = REACT_SECONDS de headless.lua

// Traduce la respuesta de Lua (eventos con `for_side`) a filas con el id del usuario.
function toStep(raw: Obj, state: Obj | undefined): StepResult {
  if (!raw.ok) return { ok: false, error: String(raw.error ?? "internal"), message: raw.message, events: [], turnUser: null, newTurn: false, finished: false };
  const players: Obj = (raw.state ?? state)?.players ?? {};
  const events: StepEvent[] = [];
  for (const ev of (raw.events ?? []) as Obj[]) {
    const forUser = ev.for_side ? (players[ev.for_side]?.user_id ?? null) : null;
    // `s` = cambios del tablero público en ese evento (instantánea): el cliente los aplica en orden mientras anima
    const data: StepEvent["data"] = { kind: String(ev.kind), data: ev.data ?? {} };
    if (ev.s) data.s = ev.s;
    events.push({ for_user: forUser, data });
  }
  const finished = raw.finished === true;
  const step: StepResult = {
    ok: true,
    state: raw.state,
    events,
    turnUser: finished ? null : (raw.turn_user ?? null),
    newTurn: raw.new_turn === true,
    finished,
    view: raw.view,
  };
  if (finished) {
    step.result = {
      winners: raw.winner_user ? [raw.winner_user] : [],
      losers: raw.loser_user ? [raw.loser_user] : [],
      reason: String(raw.result?.reason ?? "normal"),
      detail: raw.result,
    };
  }
  return step;
}

export const duelHandler: ModeHandler = {
  async init(state: Obj): Promise<StepResult> {
    const input = { specs: state.specs ?? [], rules: state.rules ?? {} };
    const raw = JSON.parse(await callLua("new_match", JSON.stringify(input)));
    return toStep(raw, undefined);
  },

  async act(state: Obj, userId: string, action: Obj): Promise<StepResult> {
    const raw = JSON.parse(await callLua("act", JSON.stringify(state), userId, JSON.stringify(action)));
    return toStep(raw, state);
  },

  // el bot de la cola (0027) hace una acción con las reglas del juego (headless.lua: H.bot_act)
  async botAct(state: Obj, userId: string): Promise<StepResult> {
    const raw = JSON.parse(await callLua("bot_act", JSON.stringify(state), userId));
    return toStep(raw, state);
  },

  async timeout(state: Obj): Promise<StepResult> {
    const raw = JSON.parse(await callLua("timeout", JSON.stringify(state)));
    return toStep(raw, state);
  },

  async view(state: Obj, userId: string): Promise<Obj> {
    const raw = JSON.parse(await callLua("view", JSON.stringify(state), userId));
    if (!raw.ok) throw new Error(String(raw.error ?? "view_failed"));
    return raw.view as Obj;
  },

  turnSeconds(state: Obj): number {
    // la ventana de instantáneos del turno rival es corta y fija
    if (state.react) return REACT_SECONDS;
    const n = Number(state.rules?.turn_seconds);
    return Number.isFinite(n) ? Math.min(300, Math.max(15, n)) : 90;
  },
};
