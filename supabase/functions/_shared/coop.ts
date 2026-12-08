// Modo `coop`: expedición conjunta de 2 a 4 jugadores (mapa por actos, votación de ruta, combates con vida común,
// jefes reforzados con doble línea y fases, botín por turnos). Las reglas viven en game/logic/coop.lua (copiado por
// scripts/sync-lua.sh) y las ejecuta el adaptador coop_headless.lua con el motor Lua de wasmoon.
//
// Acciones (action.type):
//   mapa:     vote {row}
//   combate:  play {index, uid?, target?} · undo {uid?} · poker_swap {idx} · poker_play · poker_revert · pass {index, to} · end_turn
//   botín:    loot_card {index (0 = ninguna)} · loot_relic {id?} (por turnos)
//   hoguera:  rest_do {option, card?} · rest_pick {index}
//   mercader: buy {kind: card|relic|poker|heal|remove, index?, card?} · shop_done
//   suceso:   event_vote {index} · event_sub {index} · event_continue
//   siempre:  resume (volver tras una ausencia) · abandon
// deno-lint-ignore-file no-explicit-any
import { callLuaIn } from "./lua.ts";

// Lista de user_id del motor Lua. Una tabla vacía de Lua llega como {} (objeto), no como []: se normaliza aquí
// (match_commit hace jsonb_array_elements_text sobre winners/losers y un objeto lo rompe).
const ids = (x: unknown): string[] => (Array.isArray(x) ? x.filter((u) => typeof u === "string") : []);
import type { ModeHandler, Obj, StepEvent, StepResult } from "./types.ts";

const MOD = "coop_headless";

function fail(raw: Obj): StepResult {
  return { ok: false, error: String(raw.error ?? "internal"), message: raw.message, events: [], turnUser: null, newTurn: false, finished: false };
}

// Traduce la respuesta de Lua. Todos los eventos del cooperativo son públicos (se ven las mesas de los compañeros):
// for_user = null. El dueño de la mesa va dentro de data.tbl.
function toStep(raw: Obj): StepResult {
  if (!raw.ok) return fail(raw);
  const events: StepEvent[] = [];
  for (const ev of (raw.events ?? []) as Obj[]) {
    events.push({ for_user: null, data: { kind: String(ev.kind), data: ev.data ?? {} } });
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
    const r = (raw.result ?? {}) as Obj;
    step.result = {
      winners: ids(r.winners),
      losers: ids(r.losers),
      reason: String(r.reason ?? "normal"),
      detail: r,
    };
  }
  return step;
}

export const coopHandler: ModeHandler = {
  async init(state: Obj): Promise<StepResult> {
    const input = { specs: state.specs ?? [], rules: state.rules ?? {} };
    const raw = JSON.parse(await callLuaIn(MOD, "new_match", JSON.stringify(input)));
    return toStep(raw);
  },

  async act(state: Obj, userId: string, action: Obj): Promise<StepResult> {
    const raw = JSON.parse(await callLuaIn(MOD, "act", JSON.stringify(state), userId, JSON.stringify(action)));
    return toStep(raw);
  },

  async timeout(state: Obj): Promise<StepResult> {
    const raw = JSON.parse(await callLuaIn(MOD, "timeout", JSON.stringify(state)));
    return toStep(raw);
  },

  async view(state: Obj, userId: string): Promise<Obj> {
    const raw = JSON.parse(await callLuaIn(MOD, "view", JSON.stringify(state), userId));
    if (!raw.ok) throw new Error(String(raw.error ?? "view_failed"));
    return raw.view as Obj;
  },

  // Cada fase de la expedición tiene su plazo (mapa 45 s, botín 60 s, mercader 90 s, hoguera 45 s, suceso 60 s;
  // en combate, turn_seconds de la sala). Lo fija el motor en state.phase_seconds.
  turnSeconds(state: Obj): number {
    const n = Number(state.phase_seconds);
    return Number.isFinite(n) ? Math.min(300, Math.max(15, n)) : 60;
  },
};
